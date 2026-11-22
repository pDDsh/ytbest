#!/bin/sh
# ytbest — автоматический подбор блока circular для Zapret2 (YouTube / googlevideo)
# Прогоняет список стратегий-кандидатов на нескольких узлах googlevideo через
# blockcheck2 (как TSPU test), считает попытки по каждой версии TLS, отдельно —
# с отпечатком браузера (utlscurl, uTLS Chrome), отбрасывает «мягкие» узлы и
# нерабочие строки и собирает готовый блок circular. Конфиг Zapret2 меняет только
# команда apply (с копией и откатом).
#
#   ytbest.sh start [-r ПОВТОРЫ] [-m both|curl|browser] [-n СТУПЕНЕЙ] [узел ...]
#   ytbest.sh status | stop | report | block
#   ytbest.sh check | fix | apply | undo   (1.2: быстрый цикл при новой блокировке)
#   ytbest.sh blocktest | watchdog on|off  (1.3)
#   ytbest status --json | backups | current | recover | cleanup-old, ключ -b  (1.4, пакет и LuCI)
#
# Узлы: аргументами или файлом /root/ytbest/nodes.txt (по одному в строке).
# Кандидаты: /root/ytbest/candidates.txt (одна стратегия на строку, # — комментарий).
# Итог: /root/ytbest/last_report.txt и /root/ytbest/last_block.txt (переживают перезагрузку).

VER=1.4.8
HELPER_VER=1.4.5
HELPER_RELEASE=$HELPER_VER
SELF=$(readlink -f "$0" 2>/dev/null); [ -n "$SELF" ] || SELF=$0
# 1.4: из пакета (.ipk/.apk) скрипт лежит в /usr/bin/ytbest, помощники — в /usr/libexec/ytbest,
# списки по умолчанию — в /usr/share/ytbest, данные — в /etc/ytbest. Ручная установка 1.3
# (/root/ytbest/ytbest.sh) работает по-старому. YTB_PKG=1|0 — принудительно (тесты).
LIBEXEC=${YTB_LIBEXEC:-/usr/libexec/ytbest}
SHARE=${YTB_SHARE:-/usr/share/ytbest}
OLDBASE=${YTB_OLDBASE:-/root/ytbest}
PKG=${YTB_PKG:-}
[ -n "$PKG" ] || { [ "$SELF" = /usr/bin/ytbest ] && PKG=1 || PKG=0; }
if [ "$PKG" = 1 ]; then
	BASE=${YTB_BASE:-/etc/ytbest}
	UTLS=${YTB_UTLS:-$LIBEXEC/utlscurl}
	SNIFF=${YTB_SNIFF:-$LIBEXEC/ytsniff}
else
	BASE=${YTB_BASE:-/root/ytbest}
	UTLS=${YTB_UTLS:-$BASE/utlscurl}
	SNIFF=${YTB_SNIFF:-$BASE/ytsniff}
fi
RUN=${YTB_RUN:-/tmp/ytbest}
# 1.4: пакет ytbest-helper необязателен — без него помощник живёт в памяти ($RUN/helper, см. helper_ensure)
HRAM=$RUN/helper; HMODE=disk
if [ "$PKG" = 1 ] && [ -z "$YTB_UTLS" ] && [ ! -x "$LIBEXEC/ytbest-helper" ]; then UTLS=$HRAM/utlscurl; SNIFF=$HRAM/ytsniff; HMODE=ram; fi
STATUS=$RUN/status
FLAG=$RUN/zapret2.was
ZDIR=${YTB_ZDIR:-/opt/zapret2}
BC=$ZDIR/blockcheck2.sh
ZINIT=${YTB_INIT:-/etc/init.d/zapret2}
FMT=2   # версия форматов данных (check.*, apply.state, counts.tsv, partial/meta)

# ---------------------------------------------------------------- настройки (1.4): /etc/config/ytbest
# Читаем сами (awk), без uci: так же работает в тестах и без пакета. Приоритет: YTB_* > uci > по умолчанию.
YCONF=${YTB_YCONF:-/etc/config/ytbest}
cfg() {
	# $1 секция $2 опция $3 по умолчанию. Значение — только безопасные символы.
	V=""
	[ -f "$YCONF" ] && V=$(awk -v S="$1" -v O="$2" '
		function unq(x) { sub(/^[[:space:]]+/, "", x); sub(/[[:space:]]+$/, "", x)
			q = substr(x, 1, 1); if ((q == "\047" || q == "\"") && substr(x, length(x), 1) == q) x = substr(x, 2, length(x) - 2); return x }
		$1 == "config" { cur = unq($3); next }
		cur == S && $1 == "option" && $2 == O { v = $0; sub(/^[[:space:]]*option[[:space:]]+[^[:space:]]+/, "", v); print unq(v); exit }' "$YCONF" 2>/dev/null \
		| tr -cd 'A-Za-z0-9_.,:/?=&%~@+* -')
	[ -n "$V" ] && echo "$V" || echo "$3"
}
num_in() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; [ "$1" -ge "$2" ] && [ "$1" -le "$3" ]; }
C_ATT=$(cfg main check_attempts 10); num_in "$C_ATT" 3 30 || C_ATT=10
C_APPLY=$(cfg main apply_attempts 12); num_in "$C_APPLY" 3 30 || C_APPLY=12
C_WEAK=$(cfg main weak_threshold 30); num_in "$C_WEAK" 10 90 || C_WEAK=30
C_SNSEC=$(cfg main sniff_seconds 120); num_in "$C_SNSEC" 30 900 || C_SNSEC=120
C_IFS=$(cfg main sniff_ifaces 'br-lan tailscale0' | tr -cd 'A-Za-z0-9_. -' | tr -s ' ' ','); [ -n "$C_IFS" ] || C_IFS=br-lan,tailscale0
C_SECT=$(cfg main zapret_section '' | tr -cd 'A-Za-z0-9_')
C_HL=$(cfg main hostlist list_hosts_youtube | tr -cd 'A-Za-z0-9_.-')
C_IMG=$(cfg main img_url '')
C_WIDE=$(cfg main wide_pool 0); [ "$C_WIDE" = 1 ] || C_WIDE=0
C_HURL=$(cfg main helper_url ''); case "$C_HURL" in https://*) ;; *) C_HURL="" ;; esac
case "$C_IMG" in https://*) ;; *) C_IMG="" ;; esac
[ -n "$C_IMG" ] && [ -z "$YTB_IMG_URL" ] && YTB_IMG_URL=$C_IMG

mkdir -p "$RUN" && chmod 700 "$RUN" 2>/dev/null
[ -d "$BASE" ] || { mkdir -p "$BASE" 2>/dev/null && chmod 700 "$BASE" 2>/dev/null; }

# Списки кандидатов: свой в $BASE (если правили), иначе — из пакета ($SHARE)
cand_src() { if [ -s "$BASE/$1" ]; then echo "$BASE/$1"; elif [ -s "$SHARE/$1" ]; then echo "$SHARE/$1"; else echo "$BASE/$1"; fi; }
CANDF=$(cand_src candidates.txt)
CANDX=$(cand_src candidates.extra.txt)
CANDW=$(cand_src candidates.wide.txt)   # 1.4: широкий набор (незнакомый провайдер)

# run.log: каждая задача начинает новый, прошлый — run.log.1 (оба меньше 256 КБ — лимит file.read rpcd)
rotate_log() {
	[ -f "$RUN/run.log" ] || return 0
	if [ "$(wc -c < "$RUN/run.log")" -gt 262144 ]; then tail -c 200000 "$RUN/run.log" > "$RUN/run.log.1"; else cp "$RUN/run.log" "$RUN/run.log.1"; fi
	: > "$RUN/run.log"
}

# ---------------------------------------------------------------- замок (1.3)
# Один замок на start/fix/apply/undo/blocktest/check --save: каталог $LOCKD (mkdir атомарен),
# внутри pid и что делается. flock не используем: его fd наследуют nfqws2 из «$ZINIT start»
# и держат замок вечно. Устаревший замок (процесс умер или pid занят чужим) снимается.
LOCKD=$RUN/lock.d
lock_pid() { cat "$LOCKD/pid" 2>/dev/null; }
is_ytb_pid() {
	case "$1" in ''|*[!0-9]*) return 1 ;; esac
	kill -0 "$1" 2>/dev/null || return 1
	[ -r "/proc/$1/cmdline" ] || return 0
	tr '\0' ' ' < "/proc/$1/cmdline" 2>/dev/null | grep -q ytbest
}
alive() { is_ytb_pid "$(lock_pid)"; }
lock_what() { cat "$LOCKD/what" 2>/dev/null; }
take_lock() {
	# $1 — что делаем (для сообщения второму процессу)
	k=0
	while [ $k -lt 2 ]; do
		if mkdir "$LOCKD" 2>/dev/null; then echo $$ > "$LOCKD/pid"; echo "$1" > "$LOCKD/what"; return 0; fi
		P=$(lock_pid)
		[ "$P" = "$$" ] && { echo "$1" > "$LOCKD/what"; return 0; }   # 1.4: замок уже наш (фоновая задача -b)
		[ -z "$P" ] && { sleep 1; P=$(lock_pid); }
		is_ytb_pid "$P" && return 1
		rm -rf "$LOCKD"   # устаревший замок
		k=$((k + 1))
	done
	return 1
}
handover_lock() { [ -d "$LOCKD" ] && echo $$ > "$LOCKD/pid"; }   # фоновая часть забирает замок себе
release_lock() { [ "$(lock_pid)" = "$$" ] && rm -rf "$LOCKD"; }
busy_msg() { echo "Сейчас нельзя: ytbest уже занят ($(lock_what), pid $(lock_pid)). Ход: ytbest status"; }

# ---------------------------------------------------------------- восстановление Zapret2 (1.3)
# Если подбор убит (kill -9, OOM, нехватка памяти), trap не срабатывает и Zapret2 остаётся
# выключенным. Любая команда ytbest (и сторож из cron) видит флаг без живого владельца и чинит.
own_bc_pids() {
	# blockcheck2, запущенные ytbest (их вывод идёт в $RUN), — не трогаем чужие (TSPU test, bcw)
	for p in $(pgrep -f '[b]lockcheck2.sh' 2>/dev/null); do
		case "$(readlink "/proc/$p/fd/1" 2>/dev/null)" in "$RUN"/*) echo "$p" ;; esac
	done
}
recover() {
	# $1=q — тихо (для cron)
	[ -f "$FLAG" ] || [ -f "$FLAG.busy" ] || return 0
	alive && return 0
	# замок: cron-сторож и команда пользователя не должны чинить одновременно (ревью Gemini 1.3)
	take_lock recover || return 0
	[ -f "$FLAG" ] || [ -f "$FLAG.busy" ] || { release_lock; return 0; }
	[ -f "$FLAG.busy" ] && [ ! -f "$FLAG" ] && mv "$FLAG.busy" "$FLAG" 2>/dev/null
	[ "$1" = q ] || echo "Подбор ytbest был прерван аварийно, Zapret2 остался выключен — запускаю его обратно."
	OB=$(own_bc_pids)
	[ -n "$OB" ] && { kill $OB 2>/dev/null; sleep 2; }
	# остатки (тестовый nfqws2, таблица inet zapret) убираем, только если чужого теста нет:
	# ни одного blockcheck2, ни bcw/TSPU test — иначе это их nfqws2 с exit_guard
	if ! pgrep -f '[b]lockcheck2.sh' >/dev/null 2>&1 && ! busy_other >/dev/null; then
		pkill -f '[e]xit_guard' 2>/dev/null
		nft list tables 2>/dev/null | grep -q 'inet zapret$' && nft delete table inet zapret 2>/dev/null
	fi
	restore_zapret
	release_lock
	echo "$(date '+%d.%m.%Y %H:%M:%S') восстановление: Zapret2 запущен после аварийного обрыва подбора" >> "$BASE/recover.log" 2>/dev/null
	case "$(head -1 "$STATUS" 2>/dev/null)" in state=running*|state=starting*|state=analyzing*) echo "state=stopped" > "$STATUS" ;; esac
	[ "$1" = q ] || { [ -f "$PART/meta" ] && echo "Найденное до обрыва сохранено: ytbest report partial"; }
	[ "$1" = q ] || echo "Zapret2: $(pgrep nfqws2 >/dev/null 2>&1 && echo работает || echo 'НЕ запустился — /etc/init.d/zapret2 start; logread | grep -i zapret')"
}

usage() {
	cat <<EOF
ytbest $VER — подбор блока circular для YouTube (Zapret2)
  ytbest.sh start [-r 5] [-m both|curl|browser] [-n 6] [узел ...]
  ytbest.sh status   — ход работы
  ytbest.sh stop     — остановить (Zapret2 будет запущен обратно)
  ytbest.sh report   — последний отчёт
  ytbest.sh block    — только готовый блок
  ytbest.sh selftest — проверка установки
  ytbest.sh nodes [сек]        — сам найти узлы googlevideo: слушает, куда ходит YouTube
                                 (смотрите YouTube на ПК/айфоне), пишет nodes.txt
  ytbest.sh auto [сек] [ключи start] — nodes, затем сразу start по найденным узлам
При новой блокировке (1.2):
  ytbest check [--save]  — жива ли стратегия: соединения при работающем Zapret2 (~30 с)
                           --save — запомнить результат как эталон «всё работает»
  ytbest fix [-s] [-t сек] [--iphone] — аварийный подбор 15–20 мин: слушает узлы (смотрите YouTube),
                           предпроверка, отбор трудных, кандидаты, перепроверка лидеров,
                           проверка блока целиком (новый против текущего). -s — без прослушки
                           --iphone — добавить поправку TLS для iPhone перед сравнением
  ytbest iphone            — подготовить отдельный вариант текущей стратегии для iPhone
  ytbest apply [-y] [-n] [файл] — вставить блок (по умолчанию last_block.txt) в Zapret2:
                           копия конфига, секция 'ytbest', старые YouTube-секции выключаются,
                           замер до/после, если хуже — сам откат. -y без вопроса, -n без замера
  ytbest undo            — вернуть конфиг, как был до apply
1.3:
  ytbest blocktest [-r 8] [-c] [файл] — только «блок целиком» (~3–5 мин, Zapret2 выключен):
                           новый блок (по умолчанию last_block.txt) против текущего из конфига
                           на www.youtube.com + 2 узлах; -c — только текущий. Итог: ytbest report blk
  ytbest watchdog on|off — сторож в cron: поднимет Zapret2, если подбор оборвался аварийно
  ytbest report partial  — если подбор оборвался (зависание, перезагрузка): блок из уже проверенного
1.4 (пакет .ipk, LuCI «Службы → YouTube (ytbest)»):
  -b у check / fix / apply / undo / nodes / blocktest — запустить фоном и сразу вернуться (ход: status)
  ytbest first [-t сек] [-b] — первый запуск с нуля (~40 мин): шаг 1 — блок для сайта www.youtube.com
                           и вставка; шаг 2 — по просьбе включить видео, подбор под узлы видео, вставка, эталон.
                           Работает, даже если YouTube не открывается совсем. Плюс широкий набор кандидатов.
  ytbest helper [status|get|clean] — помощник (utlscurl+ytsniff): без пакета ytbest-helper он скачивается
                           с GitHub в оперативную память (/tmp) со сверкой суммы; clean — освободить память
  ytbest status --json   — состояние одной строкой JSON (для LuCI)
  ytbest undo [-y] [ИМЯ] — откат к копии ИМЯ из ytbest backups (без имени — к копии до apply)
  ytbest backups         — резервные копии конфига Zapret2: имя, дата, причина
  ytbest current         — текущий блок из включённой YouTube-секции Zapret2
  ytbest recover [--start] — вернуть Zapret2 после аварии (--start: и просто запустить, если не работает)
  ytbest cleanup-old [--all] — после переноса в /etc/ytbest удалить старые файлы из /root/ytbest
Настройки: /etc/config/ytbest (uci). Данные: /etc/ytbest (пакет) или /root/ytbest (ручная установка).
Узлы — конкретные rrN---sn-....googlevideo.com (из IPvFoo / DevTools).
EOF
}

# ---------------------------------------------------------------- поиск узлов
# Адреса Google (собственные узлы googlevideo). Всё остальное с именем
# *.googlevideo.com — кэш провайдера (Google Global Cache): его не тестируем.
is_google_awk='function google(ip) { return ip ~ /^(74\.125|173\.194|209\.85|142\.25[01]|172\.217|172\.253|216\.58|216\.239|108\.177|64\.233|66\.102|66\.249|72\.14|192\.178)\./ || ip ~ /^(2a00:1450|2607:f8b0|2404:6800|2800:3f0):/ }'

do_nodes() {
	SEC=${1:-$C_SNSEC}
	case "$SEC" in ''|*[!0-9]*) echo "Время — число секунд 30..900"; return 1 ;; esac
	[ "$SEC" -ge 30 ] && [ "$SEC" -le 900 ] || { echo "Время — число секунд 30..900"; return 1; }
	helper_ensure || return 1
	[ -x "$SNIFF" ] || { echo "Нет $SNIFF"; return 1; }
	pgrep nfqws2 >/dev/null 2>&1 || echo "ВНИМАНИЕ: Zapret2 не запущен — YouTube может не грузиться, узлов будет мало."
	echo "Слушаю $SEC с. Сейчас смотрите YouTube на ПК и айфоне: несколько разных видео, 4K, шортсы."
	echo "(ничего не меняется — только читаются имена серверов из начала соединений)"
	"$SNIFF" -i "$C_IFS" -t "$SEC" -f googlevideo.com > "$RUN/sniff.tsv" 2> "$RUN/sniff.err"
	R=$?
	[ "$R" = 0 ] || { echo "Ошибка ytsniff: $(head -2 "$RUN/sniff.err")"; return 1; }
	if [ ! -s "$RUN/sniff.tsv" ]; then
		echo "Узлов googlevideo не замечено. Смотрели YouTube во время записи? Повторите: ytbest nodes"
		return 1
	fi
	echo
	echo "Соединений  Узел                                        Адрес              Чей"
	awk -F'\t' "$is_google_awk"'
		{ split($3, ips, ","); g = google(ips[1]) ? "Google" : "кэш провайдера (не тестируем)"
		  printf "%-11s %-43s %-18s %s\n", $1, $2, ips[1], g }' "$RUN/sniff.tsv"
	# один узел = одна часть sn-...: rr2---sn-x и rr4---sn-x — тот же сервер. Складываем
	# соединения по узлу, берём 4 разных узла Google; имя — самое нагруженное из rrN.
	# redirector.googlevideo.com и прочие не-rr имена — не видеоузлы, пропускаем.
	awk -F'\t' "$is_google_awk"'
		{ split($3, ips, ","); if (!google(ips[1])) next
		  h = $2; if (h !~ /^rr?[0-9]+---sn-/) next
		  sn = h; sub(/^rr?[0-9]+---/, "", sn)
		  tot[sn] += $1; if ($1 > best[sn]) { best[sn] = $1; name[sn] = h } }
		END { for (sn in tot) print tot[sn] "\t" name[sn] }' "$RUN/sniff.tsv" | sort -rn | cut -f2 > "$RUN/nodes.rank"
	head -4 "$RUN/nodes.rank" > "$RUN/nodes.new"
	if [ ! -s "$RUN/nodes.new" ]; then
		echo
		echo "Все замеченные узлы — кэш провайдера. Его тестировать не нужно; nodes.txt не изменён."
		return 1
	fi
	[ -f "$BASE/nodes.txt" ] && cp "$BASE/nodes.txt" "$BASE/nodes.prev.txt"
	{ echo "# найдено ytbest nodes $(date '+%d.%m.%Y %H:%M'), по числу соединений"; cat "$RUN/nodes.new"; } > "$BASE/nodes.txt"
	echo
	echo "В $BASE/nodes.txt записаны самые нагруженные узлы Google (разные sn-…) ($(wc -l < "$RUN/nodes.new") шт.; старый список — nodes.prev.txt):"
	sed 's/^/  /' "$RUN/nodes.new"
	return 0
}

# ---------------------------------------------------------------- проверки
busy_other() {
	pgrep -f '[t]spu-test _run' >/dev/null 2>&1 && { echo "идёт тест TSPU test"; return 0; }
	pgrep -f '[t]spu-test _validate' >/dev/null 2>&1 && { echo "идёт валидатор TSPU test"; return 0; }
	pgrep -f '[b]lockcheck2.sh' >/dev/null 2>&1 && { echo "уже работает blockcheck2"; return 0; }
	pgrep -f '[b]lockcheckw' >/dev/null 2>&1 && { echo "работает blockcheckw (bcw)"; return 0; }
	return 1
}

norm_candidates() {
	# $1 — исходный файл, $2 — результат. Одна стратегия на строку, CRLF и комментарии убраны.
	tr -d '\r' < "$1" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | grep -vE '^(#|$)' | tr -s ' ' | awk '!seen[$0]++' > "$2"
}

do_start() {
	REP=5; MODE=both; NR=6
	while [ $# -gt 0 ]; do
		case "$1" in
			-r) REP=$2; shift 2 ;;
			-m) MODE=$2; shift 2 ;;
			-n) NR=$2; shift 2 ;;
			-*) echo "Неизвестный ключ: $1"; usage; exit 1 ;;
			*) break ;;
		esac
	done
	case "$REP" in ''|*[!0-9]*) echo "Повторы — число 1..10"; exit 1 ;; esac
	[ "$REP" -ge 1 ] && [ "$REP" -le 10 ] || { echo "Повторы — число 1..10"; exit 1; }
	case "$NR" in ''|*[!0-9]*) echo "Ступеней — число 2..10"; exit 1 ;; esac
	[ "$NR" -ge 2 ] && [ "$NR" -le 10 ] || { echo "Ступеней — число 2..10"; exit 1; }
	case "$MODE" in both|curl|browser) ;; *) echo "Режим: both, curl или browser"; exit 1 ;; esac

	NODES="$*"
	[ -z "$NODES" ] && [ -s "$BASE/nodes.txt" ] && NODES=$(tr -d '\r' < "$BASE/nodes.txt" | grep -vE '^[[:space:]]*(#|$)' | tr '\n' ' ')
	if [ -z "$NODES" ]; then
		# 1.4: без узлов — сначала сайт (у кого YouTube не открывается совсем, узлов видео ещё не видно)
		echo "Узлов нет — подбираю для сайта www.youtube.com. Когда сайт заработает: ytbest nodes, затем ytbest start"
		echo "(или всё сразу одной командой: ytbest first)"
		NODES=www.youtube.com
	fi
	for N in $NODES; do
		echo "$N" | grep -qE '^[A-Za-z0-9.-]+$' || { echo "Недопустимое имя узла: $N"; exit 1; }
		case "$N" in -*) echo "Недопустимое имя узла: $N"; exit 1 ;; esac
	done

	[ -f "$BC" ] || { echo "Не найден $BC (Zapret2 не установлен?)"; exit 1; }
	[ -s "$CANDF" ] || { echo "Нет файла кандидатов $CANDF"; exit 1; }
	if [ "$MODE" != curl ]; then
		helper_ensure || exit 1
		[ -x "$UTLS" ] || { echo "Нет $UTLS (нужен для режима browser/both). Запустите с -m curl или положите файл."; exit 1; }
		"$UTLS" --version >/dev/null 2>&1 || { echo "$UTLS не запускается на этом роутере"; exit 1; }
	fi
	if W=$(busy_other); then echo "Сейчас нельзя: $W. Дождитесь окончания."; exit 1; fi
	take_lock start || { busy_msg; exit 1; }
	trap 'release_lock' EXIT; trap 'exit 1' INT TERM HUP

	norm_candidates "$CANDF" "$RUN/cand.txt"
	if grep -qE '[`$;&|<>\\"'"'"']' "$RUN/cand.txt"; then
		echo "В кандидатах недопустимые символы (\` \$ ; & | < > \\ и кавычки)."; exit 1
	fi
	BAD=$(grep -vn '^--' "$RUN/cand.txt" | head -3)
	[ -z "$BAD" ] || { echo "Строки кандидатов должны начинаться с --payload=... / --lua-desync=...:"; echo "$BAD"; exit 1; }
	NC=$(wc -l < "$RUN/cand.txt")
	[ "$NC" -ge 1 ] || { echo "Кандидатов нет"; exit 1; }

	NN=$(echo $NODES | wc -w)
	PER=0
	[ "$MODE" != browser ] && PER=$((PER + NC * 2))
	[ "$MODE" != curl ] && PER=$((PER + NC))
	EST=$(( (PER * NN * REP * 15 / 10 + NN * 60) / 60 + 1 ))
	rm -f "$RUN"/log.* "$RUN/deleg.log" "$RUN/report.txt" "$RUN/block.txt"
	ZWAS=0; pgrep nfqws2 >/dev/null 2>&1 && ZWAS=1
	echo "state=starting kind=start started=$(date +%s)" > "$STATUS"
	trap - EXIT INT TERM HUP   # замок забирает фоновая часть
	rotate_log; setsid /bin/sh "$SELF" _run "$REP" "$MODE" "$NR" "$EST" $NODES > "$RUN/run.log" 2>&1 < /dev/null &
	sleep 1
	echo "Запущено: узлов $NN, кандидатов $NC, повторов $REP, режим $MODE."
	echo "Примерно $EST мин. Всё это время Zapret2 ВЫКЛЮЧЕН (YouTube и Discord не работают)."
	echo "Можно закрыть терминал и выключить ПК; роутер НЕ перезагружать."
	[ "$ZWAS" = 1 ] || echo "Zapret2 сейчас уже выключен — после теста ytbest его НЕ включит (включите сами: /etc/init.d/zapret2 start)."
	echo "Ход: ytbest status    Итог: ytbest report"
}

# ---------------------------------------------------------------- найденное переживает сбой (1.3)
# Каждый законченный лог кандидатов сразу копируется во флеш ($BASE/partial, ~5–10 КБ на лог,
# ~15 записей за подбор — износ флеша ничтожен). Если роутер завис/перезагрузился или процесс убит,
# ytbest report partial соберёт предварительный блок из того, что успели проверить.
PART=$BASE/partial
persist_init() {
	# $1 kind (start|fix) $2 повторы $3 режим, далее узлы
	K=$1; R=$2; M=$3; shift 3
	[ -d "$PART" ] && { rm -rf "$PART.prev"; mv "$PART" "$PART.prev"; }
	mkdir -p "$PART" || return 0
	cp "$RUN/cand.txt" "$PART/cand.txt"
	{ echo "kind=$K"; echo "rep=$R"; echo "mode=$M"; echo "nodes=$*"; echo "started=$T0"; echo "when=$(date '+%d.%m.%Y %H:%M')"; } > "$PART/meta"
	sync
}
persist_cand() { [ -d "$PART" ] && cp "$1" "$PART/cand.txt" && sync; }
persist_log() { [ -d "$PART" ] && [ -s "$1" ] && cp "$1" "$PART/" && sync; }
persist_done() { rm -rf "$PART" "$PART.prev" "$BASE/partial_block.txt"; }
part_get() { sed -n "s/^$1=//p" "$2/meta" 2>/dev/null | head -1 | tr -cd 'A-Za-z0-9_. :+-'; }
partial_report() {
	# $1 каталог (partial или partial.prev)
	PD=${1:-$PART}
	[ -f "$PD/meta" ] || { echo "Оборванного подбора нет: найденное прошлых запусков — ytbest report."; return 1; }
	if alive && [ "$PD" = "$PART" ]; then echo "Подбор ещё идёт (ytbest status). Промежуточный итог появится, если он оборвётся."; return 1; fi
	K=$(part_get kind "$PD"); R=$(part_get rep "$PD"); M=$(part_get mode "$PD"); NS=$(part_get nodes "$PD"); ST=$(part_get started "$PD"); WH=$(part_get when "$PD")
	case "$ST" in ''|*[!0-9]*) ST=$(date +%s) ;; esac
	case "$M" in both|curl|browser) ;; *) M=browser ;; esac
	NL=$(ls "$PD"/log.* 2>/dev/null | wc -l)
	echo "=== ПРЕДВАРИТЕЛЬНЫЙ итог: ytbest $K от $WH оборвался (сбой, зависание или перезагрузка роутера) ==="
	if [ "$NL" = 0 ]; then echo "Ни один узел не успел пройти кандидатов — сохранять нечего. Запустите подбор заново."; return 0; fi
	echo "Успели проверить логов: $NL (узлы: $(ls "$PD"/log.* | sed 's#.*/log\.[a-z]*\.##; s/~.*//' | sort -u | tr '\n' ' '))"
	echo "Блок собран только из проверенного; целиком НЕ проверялся. Сохранён в $BASE/partial_block.txt"
	echo "Вставить: ytbest apply $BASE/partial_block.txt   (или лучше сначала: ytbest blocktest $BASE/partial_block.txt)"
	echo
	( RUN=$PD; rm -f "$PD/block.txt"; analyze "$R" "$M" 6 "$ST" $NS >/dev/null 2>&1; cat "$PD/report.txt" )
	[ -s "$PD/block.txt" ] && cp "$PD/block.txt" "$BASE/partial_block.txt"
	return 0
}

# ---------------------------------------------------------------- фоновая часть
restore_zapret() {
	# mv атомарен: если Zapret2 возвращают одновременно on_exit и stop — запустит только один
	if mv "$FLAG" "$FLAG.busy" 2>/dev/null; then
		"$ZINIT" start >/dev/null 2>&1
		rm -f "$FLAG.busy"
		echo "$(date '+%H:%M:%S') Zapret2 запущен обратно" >> "$RUN/run.log"
	fi
}

on_exit() {
	[ -n "$BPID" ] && kill "$BPID" 2>/dev/null
	OB=$(own_bc_pids); [ -n "$OB" ] && kill $OB 2>/dev/null   # только свои blockcheck2, не TSPU test
	sleep 1
	# тестовый nfqws2 от blockcheck2 (только у него в команде exit_guard) — если чужих тестов нет
	pgrep -f '[b]lockcheck2.sh' >/dev/null 2>&1 || busy_other >/dev/null || pkill -f '[e]xit_guard' 2>/dev/null
	# остатки правил blockcheck2 (если его прервали) — убрать
	nft list tables 2>/dev/null | grep -q 'inet zapret$' && nft delete table inet zapret 2>/dev/null
	restore_zapret
	release_lock
}

do_run() {
	REP=$1; MODE=$2; NR=$3; EST=$4; shift 4
	NODES="$*"
	handover_lock
	BPID=""
	trap 'on_exit' EXIT
	trap 'echo "state=stopped kind=start" > "$STATUS"; exit 0' INT TERM
	T0=$(date +%s)
	echo "$(date '+%d.%m.%Y %H:%M:%S') старт: режим $MODE, повторов $REP, узлы: $NODES" > "$RUN/run.log"

	if pgrep nfqws2 >/dev/null 2>&1; then
		touch "$FLAG"
		"$ZINIT" stop >/dev/null 2>&1
		sleep 2
	fi

	MODES=""
	[ "$MODE" != curl ] && MODES="browser"
	[ "$MODE" != browser ] && MODES="$MODES curl"
	NC=$(wc -l < "$RUN/cand.txt")
	TOTAL=0
	for M in $MODES; do for N in $NODES; do
		if [ "$M" = browser ]; then TOTAL=$((TOTAL + NC)); else TOTAL=$((TOTAL + NC * 2)); fi
	done; done

	persist_init start "$REP" "$MODE" $NODES
	cd "$ZDIR" || exit 1
	for M in $MODES; do
		for N in $NODES; do
			LOG="$RUN/log.$M.$N"
			echo "$(date '+%H:%M:%S') $M $N" >> "$RUN/run.log"
			if [ "$M" = browser ]; then
				BATCH=1 SCANLEVEL=force TEST=custom LIST_HTTPS_TLS12="$RUN/cand.txt" LIST_HTTPS_TLS13="$RUN/cand.txt" \
				DOMAINS="$N" IPVS=4 ENABLE_HTTP=0 ENABLE_HTTPS_TLS12=0 ENABLE_HTTPS_TLS13=1 ENABLE_HTTP3=0 \
				REPEATS=$REP CURL_HTTPS_GET=1 CURL_MAX_TIME=2.5 CURL="$UTLS" UTLSCURL_LOG="$RUN/deleg.log" \
				./blockcheck2.sh > "$LOG" 2>&1 &
			else
				BATCH=1 SCANLEVEL=force TEST=custom LIST_HTTPS_TLS12="$RUN/cand.txt" LIST_HTTPS_TLS13="$RUN/cand.txt" \
				DOMAINS="$N" IPVS=4 ENABLE_HTTP=0 ENABLE_HTTPS_TLS12=1 ENABLE_HTTPS_TLS13=1 ENABLE_HTTP3=0 \
				REPEATS=$REP CURL_HTTPS_GET=1 CURL_MAX_TIME=2.5 \
				./blockcheck2.sh > "$LOG" 2>&1 &
			fi
			BPID=$!
			while kill -0 "$BPID" 2>/dev/null; do
				DONE=$(cat "$RUN"/log.* 2>/dev/null | grep -c '^- curl_test_https')
				echo "state=running kind=start cnt=$DONE total=$TOTAL mode=$M node=$N est_min=$EST started=$T0" > "$STATUS"
				for w in 1 2 3 4 5; do kill -0 "$BPID" 2>/dev/null && sleep 1; done
			done
			wait "$BPID" 2>/dev/null
			BPID=""
			persist_log "$LOG"
		done
	done

	restore_zapret
	echo "state=analyzing kind=start" > "$STATUS"
	analyze "$REP" "$MODE" "$NR" "$T0" $NODES
	cp "$RUN/report.txt" "$BASE/last_report.txt" 2>/dev/null
	cp "$RUN/block.txt" "$BASE/last_block.txt" 2>/dev/null
	save_tables
	persist_done
	echo "state=done kind=start" > "$STATUS"
	echo "$(date '+%H:%M:%S') готово" >> "$RUN/run.log"
}

save_tables() {
	# 1.4: таблицы для LuCI (тепловая таблица кандидаты × узлы, классы узлов)
	[ -s "$RUN/counts.tsv" ] && { echo "#ytbest-format=$FMT"; cat "$RUN/counts.tsv"; } > "$BASE/counts.tsv"
	[ -s "$RUN/cand.txt" ] && cp "$RUN/cand.txt" "$BASE/last_cand.txt"
	[ "$1" = fix ] && [ -s "$RUN/pre/class.tsv" ] && cp "$RUN/pre/class.tsv" "$BASE/nodes.class"
	chmod 600 "$BASE/counts.tsv" "$BASE/last_cand.txt" "$BASE/nodes.class" "$BASE/last_report.txt" "$BASE/last_block.txt" 2>/dev/null
	return 0
}

# ---------------------------------------------------------------- разбор и сборка
count_log() {
	# $1 лог blockcheck2, $2 режим, $3 узел, $4 файл кандидатов (строка = номер).
	# Вывод: режим узел tls номер успешных всего; базовая линия (без обхода открыт): номер 0.
	awk -v M="$2" -v N="$3" -v CF="$4" '
		BEGIN { while ((getline l < CF) > 0) { nc++; idx[l] = nc } }
		/^- curl_test_https_tls1[23] / {
			t = ($0 ~ /tls13/) ? 13 : 12
			s = $0; sub(/^.*: nfqws2 /, "", s)
			if (s in idx) { cur = idx[s]; f = 1; seen[t, cur] = 1 } else f = 0
			base = 0; next
		}
		/^\* curl_test_https_tls12/ { tl = 12 }
		/^\* curl_test_https_tls13/ { tl = 13 }
		/^- checking without DPI bypass/ { base = 1; f = 0; next }
		/^- / || /^clearing/ || /^\* / { if (base && $0 !~ /^- checking/) base = 0; f = 0 }
		base && /^!!!!! AVAILABLE !!!!!/ { openb[tl] = 1; base = 0 }
		base && /^UNAVAILABLE/ { base = 0 }
		f && /^\[attempt [0-9]+\]/ { tot[t, cur]++; if ($0 ~ /\] AVAILABLE/) ok[t, cur]++ }
		f && /^!!!!! AVAILABLE !!!!!/ && !((t, cur) in tot) { tot[t, cur]++; ok[t, cur]++ }
		f && /^UNAVAILABLE/ && !((t, cur) in tot) { tot[t, cur]++ }
		END {
			for (k in seen) { split(k, a, SUBSEP); print M "\t" N "\t" a[1] "\t" a[2] "\t" ok[k] + 0 "\t" tot[k] + 0 }
			for (t in openb) print M "\t" N "\t" t "\t0\t1\t1"
		}' "$1"
}

analyze() {
	REP=$1; MODE=$2; NR=$3; T0=$4; shift 4
	NODES="$*"
	DUR=$(( ($(date +%s) - T0) / 60 ))
	# 1) сырые счётчики: mode node tls line ok tot ; базовая линия: mode node tls 0 open
	: > "$RUN/counts.tsv"
	for F in "$RUN"/log.*; do
		[ -f "$F" ] || continue
		B=${F##*/log.}; M=${B%%.*}; N=${B#*.}; N=${N%%~*}
		count_log "$F" "$M" "$N" "$RUN/cand.txt" >> "$RUN/counts.tsv"
	done

	# 2) анализ: мягкие/открытые узлы, баллы, лесенка
	PRIM=browser; [ "$MODE" = curl ] && PRIM=curl
	DELEG=0; [ -s "$RUN/deleg.log" ] && DELEG=$(wc -l < "$RUN/deleg.log")
	awk -F'\t' -v PRIM="$PRIM" -v NR_MAX="$NR" -v CF="$RUN/cand.txt" -v REP="$REP" \
	    -v NODES="$NODES" -v MODE="$MODE" -v DUR="$DUR" -v DELEG="$DELEG" -v BLK="$RUN/block.txt" '
	BEGIN {
		while ((getline l < CF) > 0) { nc++; cand[nc] = l }
		nn = split(NODES, node, " ")
	}
	{ m = $1; n = $2; t = $3; i = $4; o = $5; tt = $6
	  if (i == 0) { open[m, n, t] = 1; next }
	  OK[m, n, t, i] += o; TOT[m, n, t, i] += tt; has[m] = 1 }
	END {
		print "=== ytbest: подбор блока circular для YouTube ==="
		print "Режим: " MODE "   повторов: " REP "   кандидатов: " nc "   длительность: " DUR " мин"
		print "Главная метрика: " (PRIM == "browser" ? "TLS 1.3 с отпечатком браузера (uTLS Chrome)" : "TLS 1.3 через curl")
		if (DELEG > 0) print "ВНИМАНИЕ: " DELEG " проверок браузерного режима ушли в обычный curl (неизвестные аргументы) - браузерные цифры неточны."
		print ""
		# классификация узлов по главной метрике (TLS 1.3)
		print "--- Узлы ---"
		nh = 0
		for (k = 1; k <= nn; k++) {
			n = node[k]; full = 0; any = 0
			for (i = 1; i <= nc; i++) if ((PRIM, n, 13, i) in TOT) { any++; if (TOT[PRIM, n, 13, i] > 0 && OK[PRIM, n, 13, i] == TOT[PRIM, n, 13, i]) full++ }
			cls = "трудный"
			if (any == 0) cls = "нет данных (узел не резолвится или скан прерван)"
			else if (open[PRIM, n, 13] || open["curl", n, 13]) cls = "открыт БЕЗ обхода (не фильтруется) - исключён"
			else if (n == "www.youtube.com") cls = "трудный"
			else if (full >= 0.5 * any) cls = "мягкий (" full " из " any " строк 100 %) - исключён"
			if (cls == "трудный") { nh++; hard[nh] = n }
			if (cls ~ /мягкий/) nsoft++
			print n ": " cls
		}
		print ""
		if (nh == 0) {
			print "Трудных узлов нет - выбирать не из чего. Возьмите узлы, на которых видео реально тормозит."
			exit
		}
		# баллы
		for (i = 1; i <= nc; i++) {
			P[i] = 0; C13[i] = 0; C12[i] = 0; PT[i] = 0
			for (h = 1; h <= nh; h++) {
				n = hard[h]
				P[i] += OK[PRIM, n, 13, i]; PT[i] += TOT[PRIM, n, 13, i]
				C13[i] += OK["curl", n, 13, i]; C12[i] += OK["curl", n, 12, i]
			}
			allok = 0
			for (k = 1; k <= nn; k++) for (mm in has) allok += OK[mm, node[k], 13, i] + OK[mm, node[k], 12, i]
			dead[i] = (allok == 0)
		}
		# 1.3: у кандидатов разное число попыток (fix: отсев 2, финалисты 2+8). Сравниваем в долях,
		# приведённых к максимуму попыток на узле; меньше попыток — доля с поправкой (ok/(n+1)),
		# чтобы 2/2 не перевешивало 8/10. При равном числе попыток (start) E == OK — как в 1.1.2.
		for (h = 1; h <= nh; h++) { TM[h] = 0; for (i = 1; i <= nc; i++) if (TOT[PRIM, hard[h], 13, i] > TM[h]) TM[h] = TOT[PRIM, hard[h], 13, i] }
		for (i = 1; i <= nc; i++) { PE[i] = 0
			for (h = 1; h <= nh; h++) { t = TOT[PRIM, hard[h], 13, i]; o = OK[PRIM, hard[h], 13, i]
				E[i, h] = (t >= TM[h]) ? o : (t > 0 ? o * TM[h] / (t + 1) : 0); PE[i] += E[i, h] } }
		print "--- Кандидаты (успешных попыток на трудных узлах) ---"
		hdr = sprintf("%-3s %-9s", "N", (PRIM == "browser" ? "брауз1.3" : "curl1.3"))
		for (h = 1; h <= nh; h++) hdr = hdr sprintf(" %-6s", "у" h)
		if (has["curl"] && PRIM == "browser") hdr = hdr sprintf(" %-8s", "curl1.3")
		if (has["curl"]) hdr = hdr sprintf(" %-8s", "curl1.2")
		print hdr "  стратегия"
		# сортировка по P, затем C13, C12
		for (i = 1; i <= nc; i++) ord[i] = i
		for (a = 1; a <= nc; a++) for (b = a + 1; b <= nc; b++) {
			x = ord[a]; y = ord[b]
			if (PE[y] > PE[x] || (PE[y] == PE[x] && (C13[y] > C13[x] || (C13[y] == C13[x] && C12[y] > C12[x])))) { ord[a] = y; ord[b] = x }
		}
		for (a = 1; a <= nc; a++) {
			i = ord[a]
			line = sprintf("%-3d %-9s", i, P[i] "/" PT[i])
			for (h = 1; h <= nh; h++) line = line sprintf(" %-6s", OK[PRIM, hard[h], 13, i] + 0 "/" TOT[PRIM, hard[h], 13, i] + 0)
			if (has["curl"] && PRIM == "browser") line = line sprintf(" %-8s", C13[i])
			if (has["curl"]) line = line sprintf(" %-8s", C12[i])
			print line "  " cand[i] (dead[i] ? "   [0 везде" (nsoft ? ", даже на мягком узле: ТСПУ это отсекает или ваша версия Zapret2 это не поддерживает]" : "]") : "")
		}
		print ""
		for (h = 1; h <= nh; h++) print "у" h " = " hard[h]
		print ""
		# лесенка: жадное покрытие узлов
		maxP = 0; for (i = 1; i <= nc; i++) if (PE[i] > maxP) maxP = PE[i]
		if (maxP == 0) { print "Ни одна строка не прошла ни одной попытки на трудных узлах. Блок не собран."; exit }
		for (h = 1; h <= nh; h++) cov[h] = 0
		nr = 0
		while (nr < NR_MAX) {
			best = 0; bg = -1
			for (i = 1; i <= nc; i++) {
				if (used[i] || PE[i] == 0) continue
				if (cand[i] !~ /--payload=tls_client_hello/ && cand[i] ~ /--payload=/) continue
				g = 0
				for (h = 1; h <= nh; h++) { v = E[i, h] - cov[h]; if (v > 0) g += v }
				sc = g * 100 + PE[i] * 10 + C13[i] + C12[i] / 10
				if (nr > 0 && g == 0 && PE[i] < 0.5 * maxP) continue
				if (sc > bg) { bg = sc; best = i }
			}
			if (!best) break
			nr++; rung[nr] = best; used[best] = 1
			for (h = 1; h <= nh; h++) if (E[best, h] > cov[h]) cov[h] = E[best, h]
		}
		print "--- Лесенка (порядок ступеней) ---"
		for (r = 1; r <= nr; r++) {
			i = rung[r]
			why = (r == 1) ? "лучшая в среднем" : "закрывает узлы, где слабее предыдущие"
			print r ". кандидат " i " (" P[i] "/" PT[i] ") - " why
		}
		print ""
		print "--- Готовый блок (вставить целиком вместо текущего) ---"
		out = "--out-range=-s34228\n--in-range=-s5556\n--lua-desync=circular:fails=2:time=60:retrans=3:nld=2:reset\n--in-range=x\n--payload=tls_client_hello"
		for (r = 1; r <= nr; r++) {
			nt = split(cand[rung[r]], tok, " ")
			for (k = 1; k <= nt; k++) if (tok[k] ~ /^--lua-desync=/) out = out "\n" tok[k] ":strategy=" r
		}
		print out
		print out > BLK
		print ""
		print "--- Что дальше ---"
		print "1. Сохраните текущий блок (он в Drive / в профиле Zapret2), вставьте новый, перезапустите Zapret2."
		print "2. Проверка ДОМА, не через Tailscale: 4K60 obSH5F2DYvk 5 мин (буфер, потери кадров) + айфон (авиарежим 5 с, минута)."
		print "3. Сравнение блоков при живом Zapret2 - TSPU test, вкладка «Прод-проба», 120 с на трудном узле (% успешных)."
		print "4. Узлы ведут себя по-разному: можно попробовать nld=3 вместо nld=2 в строке circular - у каждого узла будет своя ступень."
		print "Цифры curl/uTLS - отбор кандидатов; решают ПК и айфон."
	}' "$RUN/counts.tsv" > "$RUN/report.txt"
}

# ================================================================ 1.2: check / fix / apply / undo
CONF=${YTB_CONF:-/etc/config/zapret2}
HL=${YTB_HOSTLIST:-${C_HL:-list_hosts_youtube}}
AUTOLUA=$ZDIR/lua/zapret-auto.lua
REFS='--payload=tls_client_hello --lua-desync=fakedsplit:pos=midsld:tcp_seq=1000000
--payload=tls_client_hello --lua-desync=multidisorder:pos=midsld'

# ---------------------------------------------------------------- конфиг Zapret2 (uci-файл)
# conf_awk РЕЖИМ [ИМЯ]:
#   list   — строки "имя<TAB>enabled<TAB>youtube(1/0)" для секций strategy
#   script — значение option script секции ИМЯ (многострочное)
#   name   — свободное имя секции на основе ИМЯ, с числовым суффиксом при совпадении
#   write  — новый конфиг: секция ИМЯ с блоком из файла $RUN/apply.block
#            перед первой YouTube-секцией, остальные YouTube-секции выключены
conf_awk() {
	awk -v MODE="$1" -v WANT="${2:-}" -v HL="$HL" -v TS="$C_SECT" -v BF="$RUN/apply.block" -v SQ="'" '
	function unq(x) { sub(/[[:space:]]+$/, "", x); q = substr(x, 1, 1)
		if ((q == SQ || q == "\"") && length(x) > 1 && substr(x, length(x), 1) == q) x = substr(x, 2, length(x) - 2)
		else if (q == SQ || q == "\"") x = substr(x, 2)
		return x }
	# имя секции; у анонимной (config strategy без имени) — служебное __anon_N, одинаковое в обоих проходах
	function sname(n) { if ($3 == "") return "__anon_" n; return unq($3) }
	# --- проход 1: разбор
	NR == FNR {
		if ($0 ~ /^config /) {
			an1++; cur = sname(an1); typ[cur] = $2; ord[++ns] = cur; inval = 0
			if ($2 == "strategy" && !(cur in en)) en[cur] = 1
			next
		}
		if (cur == "") next
		if (inval) { val[cur, key] = val[cur, key] "\n" $0; if (key != "script") tl[cur] = tl[cur] $0 "\n"
			t = $0; sub(/[[:space:]]+$/, "", t); if (substr(t, length(t), 1) == vq) inval = 0; next }
		if ($1 == "option" || $1 == "list") {
			key = $2; rest = $0; sub(/^[[:space:]]*(option|list)[[:space:]]+[^[:space:]]+[[:space:]]*/, "", rest)
			if ($1 == "option") val[cur, key] = rest
			if ($1 == "list" && key == "hostlist" && unq(rest) == HL) yt[cur] = 1
			if ($1 == "option" && key == "enabled") en[cur] = (unq(rest) == "1")
			t = rest; sub(/[[:space:]]+$/, "", t); vq = substr(t, 1, 1)
			if ((vq == SQ || vq == "\"") && !(length(t) > 1 && substr(t, length(t), 1) == vq)) inval = 1
			if (!($1 == "option" && (key == "script" || key == "enabled"))) tl[cur] = tl[cur] $0 "\n"
		}
		next
	}
	FNR == 1 {
		if (MODE == "list") { for (k = 1; k <= ns; k++) if (typ[ord[k]] == "strategy") print ord[k] "\t" en[ord[k]] "\t" (yt[ord[k]] ? 1 : 0); exit }
		if (MODE == "script") { print unq(val[WANT, "script"]); exit }
		if (MODE == "name") {
			s = WANT
			for (i = 2; s in typ; i++) s = WANT "_" i
			print s; exit
		}
		if (WANT == "" || WANT in typ) { print "SECTION_NAME_UNAVAILABLE" > "/dev/stderr"; exit 4 }
		# write: заданный шаблон, иначе первая включённая YouTube-секция, иначе первая YouTube-секция.
		tpl = ""; first = ""
		for (k = 1; k <= ns; k++) { s = ord[k]; if (typ[s] != "strategy" || !yt[s]) continue
			if (first == "") first = s
			if (tpl == "" && en[s]) tpl = s }
		if (TS != "" && (TS in yt) && typ[TS] == "strategy") tpl = TS
		if (tpl == "") tpl = first
		if (tpl == "") { print "NO_YOUTUBE_SECTION" > "/dev/stderr"; exit 3 }
		blk = ""; while ((getline l < BF) > 0) blk = blk (blk == "" ? "" : "\n") l
		newsec = "config strategy " SQ WANT SQ "\n" tl[tpl] "\toption script " SQ blk SQ "\n\toption enabled " SQ "1" SQ "\n"
	}
	# --- проход 2: запись. Прочие YouTube-секции: строка enabled (любая, или её не было) -> enabled '0'
	MODE == "write" {
		if ($0 ~ /^config /) {
			an2++; c = sname(an2)
			if (c == first && !done) { printf "%s\n", newsec; done = 1 }
			if (typ[c] == "strategy" && yt[c] && en[c]) {
				print; print "\toption enabled " SQ "0" SQ
				if (en[c]) print "OFF\t" c > "/dev/stderr"
				next }
		}
		if (c != "" && typ[c] == "strategy" && yt[c] && en[c] && $1 == "option" && $2 == "enabled") next
		print
	}' "$CONF" "$CONF"
}

# ---------------------------------------------------------------- атомарная запись конфига (1.3)
uci_ok() {
	# $1 — файл конфига zapret2. uci должен разобрать его ЦЕЛИКОМ (без uci — только проверка, что не пуст)
	[ -s "$1" ] || return 1
	command -v uci >/dev/null 2>&1 || return 0
	rm -rf "$RUN/ucitest"; mkdir -p "$RUN/ucitest"; cp "$1" "$RUN/ucitest/zapret2" || return 1
	uci -c "$RUN/ucitest" -q export zapret2 > "$RUN/ucitest/export" 2>/dev/null || return 1
	grep -q '^package zapret2' "$RUN/ucitest/export"
}
write_conf() {
	# $1 — новый конфиг. Копия рядом с $CONF (та же ФС) -> sync -> mv: при обрыве питания
	# на месте либо старый файл целиком, либо новый целиком. Имя с точкой — uci его не читает.
	uci_ok "$1" || { echo "uci не принял конфиг $1 — не записываю."; return 1; }
	case "$CONF" in */*) T="${CONF%/*}/.${CONF##*/}.ytbest-tmp" ;; *) T=".$CONF.ytbest-tmp" ;; esac
	cp "$1" "$T" || { rm -f "$T"; echo "Не удалось записать $T"; return 1; }
	sync
	cmp -s "$1" "$T" || { rm -f "$T"; echo "Копия $T не совпала с исходником — не записываю."; return 1; }
	mv -f "$T" "$CONF" || { rm -f "$T"; echo "Не удалось заменить $CONF"; return 1; }
	sync
	return 0
}

# ---------------------------------------------------------------- apply.state: ключ=значение, без source (1.3)
state_get() {
	# $1 ключ. Старый формат 1.2 (KEY='...') тоже читается: внешние кавычки снимаются
	sed -n "s/^$1=//p" "$BASE/apply.state" 2>/dev/null | head -1 | sed "s/^'\(.*\)'\$/\1/"
}
state_put() {
	# имена секций и путь проверены: только безопасные символы, в одну строку
	{ echo "FMT=$FMT"; echo "BK=$1"; echo "OFF=$2"; echo "WHEN=$3"; echo "SECTION=${4:-}"; } > "$BASE/apply.state.tmp" && chmod 600 "$BASE/apply.state.tmp" && mv -f "$BASE/apply.state.tmp" "$BASE/apply.state"
}

valid_block() {
	# блок: только строки --опция, без кавычек и спецсимволов, есть circular или хотя бы одна lua-desync
	[ -s "$1" ] || { echo "пустой файл $1"; return 1; }
	B=$(tr -d '\r' < "$1" | grep -v '^[[:space:]]*$')
	echo "$B" | grep -qvE '^--[A-Za-z0-9_-]+(=[A-Za-z0-9=:,._+@/~-]*)?$' && { echo "в блоке есть строки не вида --опция=значение:"; echo "$B" | grep -vE '^--[A-Za-z0-9_-]+(=[A-Za-z0-9=:,._+@/~-]*)?$' | head -3; return 1; }
	echo "$B" | grep -q '^--lua-desync=' || { echo "в блоке нет ни одной --lua-desync"; return 1; }
	return 0
}

# ---------------------------------------------------------------- check: жива ли стратегия
resolve4() {
	${YTB_NSLOOKUP:-nslookup} "$1" 2>/dev/null | awk '/^Name:/ { f = 1 } f && /^Address/ { for (i = 2; i <= NF; i++) { a = $i; sub(/#.*/, "", a); if (a ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) { print a; exit } } }'
}

# Детектор обрыва потока (1.3). ТСПУ часто пропускает рукопожатие, а данные режет на ~16 КБ.
# Для www.youtube.com и i.ytimg.com качаем настоящий ответ (до 1 МБ, utlscurl): успех — ответ
# получен целиком; обрыв — TLS прошёл, а данные встали/оборвались. googlevideo: подписанного URL
# видео нет — для узлов проверяется только рукопожатие (честно пишем «поток не проверен»).
STREAM_MIN=${YTB_STREAM_MIN:-65536}
site_url() {
	case "$1" in
		www.youtube.com) echo "https://www.youtube.com/" ;;
		i.ytimg.com) echo "${YTB_IMG_URL:-https://i.ytimg.com/vi/obSH5F2DYvk/maxresdefault.jpg}" ;;
		*) echo "https://$1/generate_204" ;;
	esac
}

check_one() {
	# $1 имя $2 ip $3 попыток $4 файл итога: "ok n avg_ms cut cut_avg_bytes big old"
	#   cut — TLS прошёл, данные оборвались; big — получено >= STREAM_MIN байт; old — utlscurl без size_download
	OKC=0; MS=0; CUT=0; CUTB=0; BIG=0; OLD=0; i=0
	U=$(site_url "$1"); MT=4
	case "$1" in *.googlevideo.com) ;; *) MT=8 ;; esac
	while [ $i -lt "$3" ]; do
		i=$((i + 1))
		W=$("$UTLS" -w "%{time_total} %{size_download} %{http_code} %{time_appconnect}" --connect-to "$1::$2" -Ss --max-time $MT --tlsv1.3 "$U" -o /dev/null 2>/dev/null)
		RC=$?
		set -- "$1" "$2" "$3" "$4" $W
		T=${5:-0}; SZ=${6:-0}; AP=${8:-0}
		case "$SZ" in ''|*[!0-9]*) OLD=1; SZ=0 ;; esac
		case "$AP" in ''|*[!0-9.]*) AP=0 ;; esac
		if [ "$RC" = 0 ]; then
			OKC=$((OKC + 1)); MS=$((MS + $(echo "$T" | awk '{ printf "%d", $1 * 1000 }')))
			[ "$SZ" -ge "$STREAM_MIN" ] && BIG=$((BIG + 1))
		elif [ $OLD = 0 ] && awk -v a="$AP" 'BEGIN { exit !(a > 0) }'; then
			CUT=$((CUT + 1)); CUTB=$((CUTB + SZ))
		fi
		sleep 1
	done
	A=0; [ $OKC -gt 0 ] && A=$((MS / OKC))
	CB=0; [ $CUT -gt 0 ] && CB=$((CUTB / CUT))
	echo "$OKC $3 $A $CUT $CB $BIG $OLD" > "$4"
}

cut_hosts() {
	# $1 файл замера: сайты с обрывом потока в >= 30 % попыток
	awk -F'\t' 'NR > 1 && $1 !~ /googlevideo/ && $5 + 0 > 0 && $5 * 100 >= $4 * 30 { printf "%s ", $1 }' "$1" 2>/dev/null
}

cmp_hosts() {
	# $1 эталон, $2 замер (строки: адрес<TAB>%<TAB>ok<TAB>n[<TAB>обрывов]). Вывод: "адрес<TAB>%эталона",
	# строки "!пояснение", последняя строка — bad / weak / incomplete / nooverlap / nodata / ok.
	# Сопоставление: точно по имени, для googlevideo — иначе по узлу sn-… (rrN другой — тот же сервер).
	# Неполный замер (адрес из эталона не измерен, или < 3 попыток) НЕ даёт «ok» (1.3).
	# Порог учитывает шум 10 попыток:
	#   bad  — упало на 50+ пунктов, или узел с эталоном >= 30 % упал до четверти и ниже (40 % -> 0..10 %)
	#   weak — упало на 30+ пунктов (или узел с эталоном >= 15 % дал 0)
	awk -F'\t' -v W="${C_WEAK:-30}" '
		function sn(h) { sub(/^rr?[0-9]+---/, "", h); return h }
		FILENAME == ARGV[1] { if (FNR > 1 && $1 != "") { b[$1] = $2; nb++
				if ($1 ~ /googlevideo/) { bgv++; if (!(sn($1) in bs)) bs[sn($1)] = $2 } else bsite[$1] = 1 }
			next }
		FNR == 1 { next }
		$1 == "" { next }
		$4 + 0 < 3 { inc++; print "!" $1 ": замер неполный (" ($4 + 0) " попыток) — не сравниваю"; next }
		{ seen[$1] = 1 }
		$1 ~ /googlevideo/ { gvc++ }
		{ e = ""; how = ""
		  if ($1 in b) e = b[$1]
		  else if ($1 ~ /googlevideo/ && (sn($1) in bs)) { e = bs[sn($1)]; how = " (тот же узел " sn($1) ")" }
		  if (e == "") next
		  if ($1 ~ /googlevideo/) gvb++
		  both++; c = $2; d = e - c; print $1 "\t" e " %"
		  if (d >= 50 || (e >= 30 && c * 4 <= e)) { bad++; print "!" $1 how ": было " e " %, стало " c " % — новая блокировка?" }
		  else if (d >= W || (e >= 15 && c == 0)) { weak++; print "!" $1 how ": было " e " %, стало " c " % — хуже, но может быть шум" } }
		END {
			for (h in bsite) if (!(h in seen)) { inc++; print "!" h ": есть в эталоне, но сейчас не измерен" }
			if (!nb) v = "nodata"
			else if (bad) v = "bad"; else if (weak) v = "weak"
			else if (!both) v = (gvc ? "nooverlap" : "nodata")
			else if (inc) v = "incomplete"
			else if (bgv && gvc && !gvb) v = "nooverlap"
			else if (bgv && !gvc) v = "incomplete"
			else v = "ok"
			print v }' "$1" "$2"
}

do_check() {
	CN=$C_ATT; Q=0; SAVE=0; BGJ=0
	while [ $# -gt 0 ]; do
		case "$1" in
			-n) CN=$2; shift 2 ;;
			-q) Q=1; shift ;;
			--save) SAVE=1; shift ;;
			*) echo "Неизвестный ключ: $1"; return 1 ;;
		esac
	done
	num_in "$CN" 3 40 || { echo "Попыток — число 3..40"; return 1; }
	helper_ensure || return 1
	[ -x "$UTLS" ] || { echo "Нет $UTLS"; return 1; }
	if alive && [ "$(lock_pid)" != "$$" ]; then
		case "$(lock_what)" in start|fix|blocktest) echo "Сейчас идёт подбор ytbest (Zapret2 выключен) — проверка невозможна." ;; *) busy_msg ;; esac
		return 1
	fi
	pgrep nfqws2 >/dev/null 2>&1 || { echo "Zapret2 не запущен — проверять нечего (/etc/init.d/zapret2 start)."; return 1; }
	if W=$(busy_other); then echo "Сейчас нельзя: $W."; return 1; fi
	TG="www.youtube.com i.ytimg.com"
	[ -s "$BASE/nodes.txt" ] && TG="$TG $(tr -d '\r' < "$BASE/nodes.txt" | grep -vE '^[[:space:]]*(#|$)' | head -4 | tr '\n' ' ')"
	D=$RUN/check; rm -rf "$D"; mkdir -p "$D"
	CBF=$D/base; : > "$CBF"
	if [ -s "$BASE/check.base" ]; then
		if fmt_ok "$BASE/check.base"; then cp "$BASE/check.base" "$CBF"
		else [ $Q = 1 ] || echo "Эталон $BASE/check.base записан более новой версией ytbest — не понимаю формат, сравнивать не буду (перезапишите: ytbest check --save)."; fi
	fi
	local estimate=$((CN * 3 + 5))
	if [ "${BGW:-}" = check ]; then
		echo "state=running kind=check mode=check est_sec=$estimate est_min=$(((estimate + 59) / 60)) started=$(date +%s)" > "$STATUS"
	fi
	[ $Q = 1 ] || echo "Проверка при работающем Zapret2: $CN соединений на каждый адрес, отпечаток браузера Chrome (~$estimate с)..."
	[ $Q = 1 ] || echo "(сайт и картинка качаются целиком — так виден обрыв потока; узлы видео — только рукопожатие)"
	for H in $TG; do
		IP=$(resolve4 "$H")
		if [ -z "$IP" ]; then echo "noresolve" > "$D/$H"; continue; fi
		case "$IP" in 198.18.*|198.19.*) echo "fakeip $IP" > "$D/$H"; continue ;; esac
		echo "$IP" > "$D/$H.ip"
		check_one "$H" "$IP" "$CN" "$D/$H" &
	done
	wait
	# итог
	SOK=0; SN=0; NOK=0; NNN=0; CUTH=""; NOSTREAM=""; OLDU=0
	OUT=""; : > "$D/hosts"
	for H in $TG; do
		R=$(cat "$D/$H" 2>/dev/null)
		case "$R" in
			noresolve) OUT="$OUT$(printf '%-44s не резолвится (узел сменился) — пропущен' "$H")\n" ;;
			fakeip*) OUT="$OUT$(printf '%-44s идёт через прокси ZeroBlock (%s) — не Zapret2, пропущен' "$H" "${R#fakeip }")\n" ;;
			*) set -- $R; P=$(( $1 * 100 / $2 )); C=${4:-0}; CB=${5:-0}; BG=${6:-0}; [ "${7:-0}" = 1 ] && OLDU=1
				printf '%s\t%d\t%d\t%d\t%d\n' "$H" "$P" "$1" "$2" "$C" >> "$D/hosts"
				X=""; [ "$1" -gt 0 ] && X="~$3 мс"
				case "$H" in
					*.googlevideo.com) NOK=$((NOK + $1)); NNN=$((NNN + $2)) ;;
					*) SOK=$((SOK + $1)); SN=$((SN + $2))
						[ "$C" -gt 0 ] && X="$X  ОБРЫВ ПОТОКА $C из $2 (на ~$((CB / 1024)) КБ)"
						[ $((C * 100)) -ge $(($2 * 30)) ] && [ "$C" -gt 0 ] && CUTH="$CUTH $H"
						[ "$1" -gt 0 ] && [ "$BG" = 0 ] && NOSTREAM="$NOSTREAM $H" ;;
				esac
				OUT="$OUT$(printf '%-44s %2d из %2d  %3d %%  %s' "$H" "$1" "$2" "$P" "$X")\n" ;;
		esac
	done
	SP=-1; [ $SN -gt 0 ] && SP=$((SOK * 100 / SN))
	NP=-1; [ $NNN -gt 0 ] && NP=$((NOK * 100 / NNN))
	{ echo "$(date '+%d.%m.%Y %H:%M') site=$SP nodes=$NP"; cat "$D/hosts"; } > "$BASE/check.last"
	chmod 600 "$BASE/check.last" 2>/dev/null
	if [ $Q = 1 ]; then echo "$SP $NP"; return 0; fi
	CMP=""
	if [ -s "$CBF" ] && [ "$(wc -l < "$CBF")" -gt 1 ]; then
		cmp_hosts "$CBF" "$BASE/check.last" > "$D/cmp"
		CMP=$(tail -1 "$D/cmp")
		# колонка «эталон» к каждой строке
		OUT=$(printf '%b' "$OUT" | awk -F'\t' 'NR == FNR { e[$1] = $2; next } { h = $0; sub(/ .*/, "", h); if (h in e) $0 = $0 "  (эталон " e[h] ")"; print }' "$D/cmp" -)"\n"
	fi
	echo
	printf '%b' "$OUT"
	echo
	[ $SP -ge 0 ] && echo "Сайт и картинки (www.youtube.com, i.ytimg.com): $SP %"
	[ $NP -ge 0 ] && echo "Узлы видео (googlevideo):                      $NP %  (только рукопожатие: поток видео не проверен — нет подписанного URL)" || echo "Узлы видео: нет данных (nodes.txt пуст или узлы сменились — ytbest nodes)"
	[ $OLDU = 1 ] && echo "ВНИМАНИЕ: utlscurl старой версии (без %{size_download}) — обрыв потока не проверялся. Обновите utlscurl из архива 1.3."
	[ $OLDU = 0 ] && [ -n "$NOSTREAM" ] && echo "Примечание: ответ меньше $((STREAM_MIN / 1024)) КБ у:$NOSTREAM — пришёл целиком, но большой поток на нём не проверен."
	BSP=""; BNP=""
	if [ -s "$CBF" ]; then
		set -- $(head -1 "$CBF"); BD="$1 $2"; BSP=${3#site=}; BNP=${4#nodes=}
		echo "Эталон ($BD, когда всё работало): сайт $BSP %, узлы $BNP %"
	fi
	echo
	V=ok
	[ $SP -lt 0 ] && [ $NP -lt 0 ] && V=nodata
	[ $SP -ge 0 ] && [ $SP -lt 60 ] && V=site
	[ -n "$CUTH" ] && V=cut
	if [ $NP -ge 0 ]; then
		[ $NP -lt 25 ] && [ $V != cut ] && V=bad
		if [ -n "$CMP" ]; then
			case "$CMP" in bad*) [ $V != cut ] && V=bad ;; weak*) [ $V = ok ] && V=weak ;; nooverlap*) [ $V = ok ] && V=changed ;;
				incomplete*|nodata*) [ $V = ok ] && V=incomplete ;; esac
		else
			[ -n "$BNP" ] && [ "$BNP" -ge 0 ] && [ $NP -lt $((BNP - 12)) ] && V=weak
			[ -n "$BNP" ] && [ "$BNP" -ge 0 ] && [ $NP -lt $((BNP - 25)) ] && V=bad
		fi
	fi
	[ -n "$CMP" ] && grep '^!' "$D/cmp" | sed 's/^!/  /' 
	case "$V" in
		ok) echo "ИТОГ: стратегия жива. (Узлы googlevideo и раньше пропускали не всё с первой попытки — circular добирает остальное.)" ;;
		site) echo "ИТОГ: www.youtube.com / i.ytimg.com не открываются — похоже на НОВУЮ БЛОКИРОВКУ сайта. Запустите: ytbest fix" ;;
		cut) echo "ИТОГ: рукопожатие проходит, но данные обрываются (${CUTH# }) — типичная НОВАЯ БЛОКИРОВКА ТСПУ «обрыв на ~16 КБ». Запустите: ytbest fix" ;;
		incomplete) echo "ИТОГ: замер неполный — часть адресов эталона сейчас не измерена (см. выше). «Всё хорошо» сказать нельзя: повторите ytbest check; если узлы сменились — ytbest nodes 120, затем ytbest check --save" ;;
		weak) echo "ИТОГ: узлы немного слабее эталона — может быть и шум. Повторите ytbest check через 10 минут; если снова хуже — ytbest fix." ;;
		changed) echo "ИТОГ: стратегия жива, но узлы уже другие, чем в эталоне — сравнивать по узлам не с чем. Обновите: ytbest nodes 120, затем ytbest check --save" ;;
		nodata) echo "ИТОГ: проверить нечего — ни один адрес не резолвится в обычный адрес. Проверьте DNS/интернет." ;;
		bad) echo "ИТОГ: адрес(а) выше пропускают заметно хуже, чем в эталоне — похоже на НОВУЮ БЛОКИРОВКУ. Запустите: ytbest fix" ;;
	esac
	[ -s "$CBF" ] && [ "$(wc -l < "$CBF")" -le 1 ] && [ $SAVE = 0 ] && echo "Эталон старого формата (без узлов по отдельности) — перезапишите: ytbest check --save"
	[ -s "$CBF" ] || [ $SAVE = 1 ] || echo "Эталона пока нет. Когда YouTube работает хорошо — запустите ytbest check --save, дальше будет с чем сравнивать."
	if [ $SAVE = 1 ] && { [ $NP -lt 0 ] || [ "$V" = site ] || [ "$V" = nodata ] || [ "$V" = cut ]; }; then echo "Эталон НЕ записан: нужен результат, где сайт открывается и есть данные по узлам."; SAVE=0; fi
	if [ $SAVE = 1 ] && [ "$V" = bad ]; then
		ask_yes "Замер хуже прежнего эталона. Точно записать его как «всё работает»?" || { echo "Эталон не изменён."; SAVE=0; }
	fi
	# 1.4: итог и версия формата — в первую строку (читатели 1.3 смотрят только поля 1–4), история — check.hist
	sed -i "1s/\$/ v=$V fmt=$FMT/" "$BASE/check.last" 2>/dev/null
	hist_add "$SP" "$NP" "$V"
	if [ $SAVE = 1 ]; then cp "$BASE/check.last" "$BASE/check.base"; echo "Записано как эталон."; fi
	return 0
}

fmt_ok() {
	# $1 файл данных: версия формата — «fmt=N» в первой строке или строка «#ytbest-format=N»; нет — формат 1
	F=$(head -1 "$1" 2>/dev/null | sed -n 's/.*fmt=\([0-9]*\).*/\1/p; s/^#ytbest-format=\([0-9]*\).*/\1/p' | head -1)
	case "$F" in ''|1|2) return 0 ;; esac
	return 1
}

hist_add() {
	# check.hist: последние 20 проверок, строка: время(эпоха)<TAB>дата<TAB>сайт %<TAB>узлы %<TAB>итог
	H=$BASE/check.hist
	{ [ -s "$H" ] && grep -v '^#' "$H" | tail -19; printf '%s\t%s\t%s\t%s\t%s\n' "$(date +%s)" "$(date '+%d.%m.%Y %H:%M')" "$1" "$2" "$3"; } > "$H.tmp"
	{ echo "#ytbest-format=$FMT"; cat "$H.tmp"; } > "$H" && rm -f "$H.tmp"
	chmod 600 "$H" 2>/dev/null
}

# ---------------------------------------------------------------- fix: аварийный подбор
do_fix() {
	local iphone_mode=0
	SEC=$C_SNSEC; SKIP=0
	while [ $# -gt 0 ]; do
		case "$1" in
			-s) SKIP=1; shift ;;
			--iphone) iphone_mode=1; shift ;;
			-t) SEC=$2; shift 2 ;;
			*) echo "Неизвестный ключ: $1"; return 1 ;;
		esac
	done
	case "$SEC" in ''|*[!0-9]*) echo "Время (-t) — число секунд 30..900"; return 1 ;; esac
	[ "$SEC" -ge 30 ] && [ "$SEC" -le 900 ] || { echo "Время (-t) — число секунд 30..900"; return 1; }
	[ -f "$BC" ] || { echo "Не найден $BC"; return 1; }
	helper_ensure || return 1
	[ -x "$UTLS" ] || { echo "Нет $UTLS — fix работает только с отпечатком браузера."; return 1; }
	[ -s "$CANDF" ] || { echo "Нет $CANDF"; return 1; }
	if W=$(busy_other); then echo "Сейчас нельзя: $W."; return 1; fi
	# замок на всё время: прослушка здесь, подбор — в фоновой части (она забирает замок себе)
	take_lock fix || { busy_msg; return 1; }
	trap 'release_lock' EXIT; trap 'release_lock; exit 1' INT TERM
	rm -f "$BASE/last_blocktest.state" || return 1
	: > "$RUN/nodes.rank"
	: > "$RUN/sniff.tsv"
	if [ $SKIP = 0 ]; then
		echo "state=running kind=fix mode=sniff cnt=0 total=0 est_min=$((SEC / 60 + 18)) started=$(date +%s) sec=$SEC" > "$STATUS"
		echo "1/2. Слушаю $SEC с, куда ходит YouTube. ПРЯМО СЕЙЧАС включите видео на ПК или айфоне"
		echo "     (даже если не грузится — попытки соединений тоже видно)."
		do_nodes "$SEC" > "$RUN/fix.sniff.txt" 2>&1
	fi
	# узлы: найденные + прошлые списки, разные sn-..., максимум 6
	{ cat "$RUN/nodes.rank"; for F in "$BASE/nodes.txt" "$BASE/nodes.prev.txt"; do [ -f "$F" ] && tr -d '\r' < "$F" | grep -vE '^[[:space:]]*(#|$)'; done; } \
		| grep -E '^[A-Za-z0-9.-]+$' | awk '{ sn = $0; sub(/^rr?[0-9]+---/, "", sn); if (!seen[sn]++) print }' | head -6 > "$RUN/fix.nodes"
	NN=$(wc -l < "$RUN/fix.nodes")
	echo "Узлы для предпроверки ($NN + www.youtube.com):"; sed 's/^/  /' "$RUN/fix.nodes"
	[ "$NN" -ge 1 ] || echo "  (узлов нет — проверю только www.youtube.com; лучше повторить, включив видео: ytbest fix)"
	norm_candidates "$CANDF" "$RUN/cand.txt"
	: > "$RUN/cand.extra.txt"
	[ -s "$CANDX" ] && norm_candidates "$CANDX" "$RUN/cand.extra.txt"
	# 1.4: первый запуск / незнакомый провайдер — к расширенному набору добавляется широкий
	if { [ -n "$YTB_FIRST" ] || [ "$C_WIDE" = 1 ]; } && [ -s "$CANDW" ]; then
		norm_candidates "$CANDW" "$RUN/cand.wide.txt"; cat "$RUN/cand.wide.txt" >> "$RUN/cand.extra.txt"; rm -f "$RUN/cand.wide.txt"
		echo "Широкий набор кандидатов: +$(grep -vcE '^[[:space:]]*(#|$)' "$CANDW") (если основные слабые)"
	fi
	if cat "$RUN/cand.txt" "$RUN/cand.extra.txt" | grep -qE '[`$;&|<>\\"'"'"']'; then echo "В кандидатах недопустимые символы (\` \$ ; & | < > \\ и кавычки)."; return 1; fi
	rm -rf "$RUN"/log.* "$RUN/pre" "$RUN/blk" "$RUN/deleg.log" "$RUN/report.txt" "$RUN/block.txt"
	ZWAS=0; pgrep nfqws2 >/dev/null 2>&1 && ZWAS=1
	echo "state=starting kind=fix started=$(date +%s)" > "$STATUS"
	trap - EXIT INT TERM   # замок забирает фоновая часть _fix
	[ "$BGJ" = 1 ] && exec > "$RUN/job.log" 2>&1   # фоном (-b): дальше run.log пишет _fix
	set -- www.youtube.com $(cat "$RUN/fix.nodes")
	[ "$iphone_mode" = 0 ] || set -- --iphone "$@"
	rotate_log; setsid /bin/sh "$SELF" _fix "$@" > "$RUN/run.log" 2>&1 < /dev/null &
	sleep 1
	echo
	echo "2/2. Подбор запущен (15–20 мин). Всё это время Zapret2 ВЫКЛЮЧЕН (YouTube и Discord не работают)."
	echo "     Терминал можно закрыть. Ход: ytbest status   Итог: ytbest report   Вставить: ytbest apply"
	[ "$ZWAS" = 1 ] || echo "Zapret2 сейчас выключен — после подбора ytbest его НЕ включит."
}

bc_run() {
	# $1 файл кандидатов $2 повторов $3 узел $4 лог  (TLS 1.3, отпечаток браузера)
	BATCH=1 SCANLEVEL=force TEST=custom LIST_HTTPS_TLS12="$1" LIST_HTTPS_TLS13="$1" \
	DOMAINS="$3" IPVS=4 ENABLE_HTTP=0 ENABLE_HTTPS_TLS12=0 ENABLE_HTTPS_TLS13=1 ENABLE_HTTP3=0 \
	REPEATS=$2 CURL_HTTPS_GET=1 CURL_MAX_TIME=2.5 CURL="$UTLS" UTLSCURL_LOG="$RUN/deleg.log" \
	./blockcheck2.sh > "$4" 2>&1 &
	BPID=$!
	while kill -0 "$BPID" 2>/dev/null; do
		# blocktest считает только свои логи: в $RUN/log.* могут лежать логи прошлого fix
		if [ "$PH" = blocktest ] && [ -z "$HARD" ]; then DONE=$(cat "$RUN"/blk/log.* 2>/dev/null | grep -c '^- curl_test_https')
		else DONE=$(cat "$RUN"/log.* "$RUN"/pre/log.* "$RUN"/blk/log.* 2>/dev/null | grep -c '^- curl_test_https'); fi
		echo "state=running kind=${JK:-fix} cnt=$DONE total=$FT mode=$PH node=$3 est_min=$FEST started=$T0" > "$STATUS"
		for w in 1 2 3 4 5; do kill -0 "$BPID" 2>/dev/null && sleep 1; done
	done
	wait "$BPID" 2>/dev/null
	BPID=""
	case "$4" in "$RUN"/log.*) persist_log "$4" ;; esac
}

# QUIC diagnostics are independent of the TCP candidate ranking and apply guard.
quic_attempts() {
	awk '
		/^\* curl_test_http3 ipv[46] / { active=1; next }
		/^[*-] / && $0 != "- checking without DPI bypass" { active=0 }
		active && /^\[attempt [0-9]+\] / {
			total++; if ($0 ~ /\] AVAILABLE[[:space:]]*$/) ok++
		}
		END { if (total) printf "%d %d\n", ok, total }
	' "$1"
}

do_quic_probe() {
	local host curl3 counts
	[ -s "$RUN/sniff.tsv" ] || { echo 'unknown 0 0'; return; }
	awk -F'\t' 'NF >= 5 { found=1 } END { exit !found }' "$RUN/sniff.tsv" ||
		{ echo 'old-helper 0 0'; return; }
	host=$(awk -F'\t' '$5+0 > 0 && $2 ~ /^rr?[0-9]+---sn-[a-z0-9-]+\.googlevideo\.com$/ { print $2; exit }' "$RUN/sniff.tsv")
	[ -n "$host" ] || { echo 'not-seen 0 0'; return; }
	curl3="${YTB_HTTP3_CURL:-}"
	[ -n "$curl3" ] || curl3=$(command -v curl)
	if [ -z "$curl3" ] || ! "$curl3" --version 2>/dev/null | awk '/^Features:/ { for (i=2; i<=NF; i++) if ($i=="HTTP3") yes=1 } END { exit !yes }'; then
		echo 'no-client 0 0'; return
	fi
	# One observed host, four attempts. blockcheck2 uses --http3-only:
	# the baseline can never quietly fall back to TCP or apply QUIC rules.
	BATCH=1 TEST=standard SKIP_PKTWS=1 SKIP_IPBLOCK=1 SKIP_PORTBLOCK=1 \
		SCANLEVEL=force DOMAINS="$host" IPVS=4 ENABLE_HTTP=0 ENABLE_HTTPS_TLS12=0 \
		ENABLE_HTTPS_TLS13=0 ENABLE_HTTP3=1 REPEATS=4 CURL_MAX_TIME_QUIC=3 CURL="$curl3" \
		"$BC" > "$RUN/quic.log" 2>&1 &
	BPID=$!
	wait "$BPID"
	BPID=""
	counts=$(quic_attempts "$RUN/quic.log")
	if [ -n "$counts" ]; then printf 'measured %s\n' "$counts"; else echo 'no-result 0 0'; fi
}

report_protocols() {
	local tcp_seen quic_seen q_state q_ok q_total
	tcp_seen=$(awk -F'\t' 'NF == 3 || $4+0 > 0 { yes=1 } END { print yes+0 }' "$RUN/sniff.tsv")
	quic_seen=$(awk -F'\t' '$5+0 > 0 { yes=1 } END { print yes+0 }' "$RUN/sniff.tsv")
	read -r q_state q_ok q_total < "$RUN/quic.result"
	printf '# ytbest-protocols tcp=%s quic=%s q_state=%s q_ok=%s q_total=%s\n' \
		"$tcp_seen" "$quic_seen" "$q_state" "$q_ok" "$q_total"
}

# баллы кандидатов по трудным узлам: "сумма_успехов сумма_попыток номер", лучшие сверху
fix_scores() {
	: > "$RUN/fc.tsv"
	for F in "$RUN"/log.browser.*; do
		[ -f "$F" ] || continue
		B=${F##*/log.}; N=${B#*.}; N=${N%%~*}
		count_log "$F" browser "$N" "$RUN/cand.txt" >> "$RUN/fc.tsv"
	done
	awk -F'\t' '$3 == 13 && $4 > 0 { ok[$4] += $5; tt[$4] += $6 } END { for (i in ok) print ok[i] "\t" tt[i] "\t" i }' "$RUN/fc.tsv" | sort -k1,1nr -k2,2n
}

# Блок целиком одной строкой: --lua-init=@zapret-auto.lua + весь блок circular (1.3, P0.1).
# blockcheck2 1.0.7 сам грузит только zapret-lib/antidpi, поэтому circular подключаем через --lua-init.
# Принял ли blockcheck2 такую строку — видно по строкам «- curl_test_https_tls13 ... : nfqws2 <строка>»
# в логе и по тому, распознал ли их count_log. Итог проверки пишется в отчёт явно.
block_test() {
	# $1 файл нового блока (может отсутствовать — тогда только текущий), $2 попыток, далее адреса. Вывод — текст отчёта.
	BF=$1; BR=$2; shift 2
	mkdir -p "$RUN/blk"; rm -f "$RUN"/blk/log.* "$RUN/blk/cand.txt"
	NEWL=""
	if [ -s "$BF" ]; then
		NEWL="--lua-init=@$AUTOLUA $(tr -d '\r' < "$BF" | grep -v '^[[:space:]]*$' | tr '\n' ' ' | tr -s ' ' | sed 's/ $//')"
		echo "$NEWL" > "$RUN/blk/cand.txt"
	fi
	CURN=$(conf_awk list 2>/dev/null | awk -F'\t' '$2 == 1 && $3 == 1 { print $1; exit }')
	if [ -n "$CURN" ]; then
		CURL_=$(conf_awk script "$CURN" 2>/dev/null | tr -d '\r' | grep -v '^[[:space:]]*$' | tr '\n' ' ' | tr -s ' ' | sed 's/ $//')
		[ -n "$CURL_" ] && [ "--lua-init=@$AUTOLUA $CURL_" != "$NEWL" ] && echo "--lua-init=@$AUTOLUA $CURL_" >> "$RUN/blk/cand.txt"
	fi
	[ -s "$RUN/blk/cand.txt" ] || { echo; echo "--- Блок целиком: нечего проверять (нет нового блока и включённой YouTube-секции) ---"; return 0; }
	for N in "$@"; do bc_run "$RUN/blk/cand.txt" "$BR" "$N" "$RUN/blk/log.$N"; done
	: > "$RUN/blk/counts.tsv"
	for N in "$@"; do count_log "$RUN/blk/log.$N" blk "$N" "$RUN/blk/cand.txt" >> "$RUN/blk/counts.tsv"; done
	# P0.1: принял ли blockcheck2 строку целиком
	SEEN=$(cat "$RUN"/blk/log.* 2>/dev/null | grep -c '^- curl_test_https_tls13')
	MATCH=$(awk -F'\t' '$3 == 13 && $4 > 0' "$RUN/blk/counts.tsv" | wc -l)
	ATT=$(awk -F'\t' '$3 == 13 && $4 > 0 { t += $6 } END { print t + 0 }' "$RUN/blk/counts.tsv")
	echo
	if [ "$MATCH" -gt 0 ] && [ "$ATT" -gt 0 ]; then
		echo "Проверка «блок одной строкой»: blockcheck2 ПРИНЯЛ (строк теста в логе: $SEEN, распознано: $MATCH, попыток: $ATT; логи: $RUN/blk/log.*)"
	elif [ "$SEEN" -gt 0 ]; then
		echo "Проверка «блок одной строкой»: строки теста в логе есть ($SEEN), но ytbest их НЕ распознал — blockcheck2 изменил строку. Пример из лога:"
		cat "$RUN"/blk/log.* | grep '^- curl_test_https_tls13' | head -1 | cut -c1-300 | sed 's/^/    /'
	else
		echo "Проверка «блок одной строкой»: blockcheck2 НЕ запустил тест блока (строк «- curl_test_https_tls13» нет). Первые ошибки из лога:"
		cat "$RUN"/blk/log.* 2>/dev/null | grep -iE 'error|invalid|unknown|bad|fail|not found' | head -3 | cut -c1-200 | sed 's/^/    /'
	fi
	awk -F'\t' -v CUR="$CURN" -v BR="$BR" -v HASNEW="$([ -n "$NEWL" ] && echo 1)" '
		$3 == 13 && $4 > 0 { k = (HASNEW ? $4 : $4 + 1); ok[k] += $5; tt[k] += $6; nm = $2; sub(/\.googlevideo\.com$/, "", nm); sub(/^rr?[0-9]+---/, "", nm); per[k] = per[k] sprintf(" %s %d/%d", nm, $5, $6) }
		END {
			print "--- Блок целиком (circular, " BR " соединений подряд на каждый адрес; ориентир, разница меньше 20 % - шум) ---"
			for (i = 1; i <= 2; i++) if (i in tt) {
				nm = (i == 1) ? "новый блок   " : "текущий (" CUR ")"
				printf "%s: %d/%d (%d %%)  по адресам:%s\n", nm, ok[i], tt[i], (tt[i] ? ok[i] * 100 / tt[i] : 0), per[i] }
			if ((1 in tt) && (2 in tt)) {
				a = tt[1] ? ok[1] / tt[1] : 0; b = tt[2] ? ok[2] / tt[2] : 0
				if (a >= b + 0.2) print "Новый блок лучше текущего - можно вставлять: ytbest apply"
				else if (b >= a + 0.2) print "Текущий блок НЕ хуже, а лучше нового. Вставлять нет смысла; блокировка, видимо, не на этих адресах."
				else print "Разница в пределах шума. Вставлять стоит, только если YouTube сейчас реально не работает."
			}
			if (HASNEW && !(1 in tt)) print "Нет данных по новому блоку (blockcheck2 не принял блок целиком) - ориентируйтесь на таблицу выше."
		}' "$RUN/blk/counts.tsv"
}

do_fixrun() {
	local iphone_mode=0
	if [ "$1" = --iphone ]; then iphone_mode=1; shift; fi
	NODES="$*"
	handover_lock
	BPID=""; JK=fix
	trap 'on_exit' EXIT
	trap 'echo "state=stopped kind=fix" > "$STATUS"; exit 0' INT TERM
	T0=$(date +%s)
	echo "$(date '+%d.%m.%Y %H:%M:%S') fix: предпроверка узлов: $NODES" > "$RUN/run.log"
	if pgrep nfqws2 >/dev/null 2>&1; then
		touch "$FLAG"
		"$ZINIT" stop >/dev/null 2>&1
		sleep 2
	fi
	cd "$ZDIR" || exit 1
	echo "state=running kind=fix mode=quic started=$T0" > "$STATUS"
	do_quic_probe > "$RUN/quic.result"
	SCR=2; FIN=3; FREP=8
	NC=$(wc -l < "$RUN/cand.txt")
	NN=$(echo $NODES | wc -w)
	FT=$((NN * 2 + 4 * (NC + 6))); FEST=$(( (NN * 30 + 4 * (NC * 6 + 4 * 6 + 2 * 15 + 60)) / 60 + 1 ))
	# 1) предпроверка: 2 опорные строки × 3 попытки — отличить трудные узлы от мягких
	mkdir -p "$RUN/pre"
	echo "$REFS" > "$RUN/pre/cand.txt"
	PH=pre
	for N in $NODES; do bc_run "$RUN/pre/cand.txt" 3 "$N" "$RUN/pre/log.$N"; done
	: > "$RUN/pre/counts.tsv"
	for N in $NODES; do count_log "$RUN/pre/log.$N" pre "$N" "$RUN/pre/cand.txt" >> "$RUN/pre/counts.tsv"; done
	# класс: open / soft / hard(доля) / nodata ; трудные — по возрастанию доли успехов, до 4 (сайт + 3 узла)
	awk -F'\t' -v NODES="$NODES" '
		$3 != 13 { next }
		$4 == 0 { open[$2] = 1; next }
		{ ok[$2] += $5; tt[$2] += $6; ln[$2]++; if ($6 > 0 && $5 == $6) full[$2]++ }
		END { n = split(NODES, a, " ")
			for (k = 1; k <= n; k++) { x = a[k]
				if (open[x]) c = "open"
				else if (!tt[x]) c = "nodata"
				else if (full[x] == ln[x]) c = "soft"
				else c = "hard"
				printf "%s\t%s\t%d\t%d\n", x, c, ok[x], tt[x] } }' "$RUN/pre/counts.tsv" > "$RUN/pre/class.tsv"
	# сайт (www.youtube.com), если он трудный, берём всегда; узлы — самые трудные (меньше всего успехов), до 3
	HARD=$(awk -F'\t' '$2 == "hard" && $1 == "www.youtube.com" { print $1 }' "$RUN/pre/class.tsv")
	HARD="$HARD $(awk -F'\t' '$2 == "hard" && $1 != "www.youtube.com" { printf "%d\t%s\n", ($3 * 1000 / $4), $1 }' "$RUN/pre/class.tsv" | sort -n | head -3 | cut -f2 | tr '\n' ' ')"
	HARD=$(echo $HARD)
	# 1.4 первый запуск, шаг 1: блок нужен для сайта в любом случае (своего блока у человека может не быть),
	# кроме случая, когда сайт открыт и без обхода
	if [ "$YTB_FIRST" = 1 ] && ! awk -F'\t' '$1 == "www.youtube.com" && $2 == "open" { f = 1 } END { exit !f }' "$RUN/pre/class.tsv"; then
		case " $HARD " in *" www.youtube.com "*) ;; *) HARD=$(echo www.youtube.com $HARD) ;; esac
	fi
	echo "$(date '+%H:%M:%S') трудные: ${HARD:-нет}" >> "$RUN/run.log"
	if [ -z "$HARD" ]; then
		restore_zapret
		{ echo "=== ytbest fix: аварийный подбор ==="; report_protocols; echo
		  [ "$iphone_mode" = 0 ] || echo "iPhone: вариант не собран, потому что предпроверка не нашла подходящих адресов для подбора."
		  echo "--- Предпроверка (2 опорные строки × 3 попытки, отпечаток браузера) ---"
		  awk -F'\t' '{ printf "%-44s %s  %d/%d\n", $1, ($2 == "open" ? "открыт без обхода" : $2 == "soft" ? "мягкий (всё проходит)" : $2 == "nodata" ? "нет данных (не резолвится?)" : "трудный"), $3, $4 }' "$RUN/pre/class.tsv"
		  echo; echo "Трудных адресов нет: опорные строки проходят везде. Если YouTube при этом не работает —"
		  echo "проблема не в узлах из списка: повторите ytbest fix, обязательно включив видео в первые 2 минуты."; } > "$RUN/report.txt"
		cp "$RUN/report.txt" "$BASE/last_report.txt"
		rm -f "$BASE/counts.tsv"; save_tables fix
		echo "state=done kind=fix" > "$STATUS"; return
	fi
	# 2) отсев (1.3): все кандидаты × SCR попыток на трудных; потом FIN финалистов × FREP попыток.
	#    При n=3 на всех ±50 п.п. — лотерея; 2 на отсев + 8 на финалистов дешевле и точнее у лидеров.
	PH=main
	persist_init fix "$SCR+$FREP" browser $HARD
	NH=$(echo $HARD | wc -w)
	FT=$((NN * 2 + NH * (NC + FIN + 2))); FEST=$(( (NN * 30 + NH * (NC * SCR * 2 + FIN * FREP * 2 + 2 * 8 * 2 + 60)) / 60 + 1 ))
	for N in $HARD; do bc_run "$RUN/cand.txt" "$SCR" "$N" "$RUN/log.browser.$N"; done
	# 3) если все слабые (<50 % у лучшей) — расширенный набор
	set -- $(fix_scores | head -1)
	if [ -s "$RUN/cand.extra.txt" ] && [ $(( ${1:-0} * 2 )) -lt "${2:-1}" ]; then
		PH=extra
		awk 'FILENAME == ARGV[1] { have[$0] = 1; next } !have[$0]' "$RUN/cand.txt" "$RUN/cand.extra.txt" > "$RUN/cand.x"
		if [ -s "$RUN/cand.x" ]; then
			FT=$((FT + NH * $(wc -l < "$RUN/cand.x")))
			cat "$RUN/cand.txt" "$RUN/cand.x" > "$RUN/cand.all"; persist_cand "$RUN/cand.all"
			for N in $HARD; do bc_run "$RUN/cand.x" "$SCR" "$N" "$RUN/log.browser.$N~e"; done
			cat "$RUN/cand.x" >> "$RUN/cand.txt"
			echo "$(date '+%H:%M:%S') лучшая < 50 % — добавлен расширенный набор ($(wc -l < "$RUN/cand.x"))" >> "$RUN/run.log"
		fi
	fi
	# 4) финалисты: FIN лучших по отсеву — ещё FREP попыток
	PH=recheck
	fix_scores | awk '$1 > 0' | head -"$FIN" | cut -f3 > "$RUN/lead.idx"
	: > "$RUN/cand.r"
	[ -s "$RUN/lead.idx" ] && awk 'FILENAME == ARGV[1] { w[$1] = 1; next } (FNR in w)' "$RUN/lead.idx" "$RUN/cand.txt" > "$RUN/cand.r"
	if [ -s "$RUN/cand.r" ]; then
		for N in $HARD; do bc_run "$RUN/cand.r" "$FREP" "$N" "$RUN/log.browser.$N~r"; done
	fi
	# 5) сборка блока
	PH=analyze
	echo "state=analyzing kind=fix" > "$STATUS"
	analyze "$SCR+$FREP" browser 6 "$T0" $HARD
	{ echo; echo "Повторы: $SCR на всех кандидатов (отсев) + ещё $FREP на $FIN финалистов. Вставить блок: ytbest apply (с копией и откатом)."; } >> "$RUN/report.txt"
	if [ "$iphone_mode" = 1 ]; then
		if iphone_search_block "$RUN/block.txt" >> "$RUN/report.txt"; then
			echo "Поправка для iPhone учтена. Сравниваю готовый вариант по TCP/TLS." >> "$RUN/run.log"
		else
			rm -f "$RUN/block.txt"
		fi
	fi
	# 6) блок целиком (circular), новый против текущего: 8 соединений подряд на адрес
	FTCONF=""; FTBLOCK=""
	if [ -s "$RUN/block.txt" ] && [ -f "$AUTOLUA" ]; then
		PH=blocktest
		FTCONF=$(file_sig "$CONF"); FTBLOCK=$(file_sig "$RUN/block.txt")
		block_test "$RUN/block.txt" 8 $HARD > "$RUN/fix.comparison"
		cat "$RUN/fix.comparison" >> "$RUN/report.txt"
	fi
	# предпроверка — в начало отчёта
	{ echo "=== ytbest fix: аварийный подбор ==="
	  report_protocols
	  echo "--- Предпроверка (2 опорные строки × 3 попытки, отпечаток браузера) ---"
	  awk -F'\t' '{ printf "%-44s %s  %d/%d\n", $1, ($2 == "open" ? "открыт без обхода" : $2 == "soft" ? "мягкий (всё проходит) - пропущен" : $2 == "nodata" ? "нет данных (не резолвится?)" : "трудный - тестирую"), $3, $4 }' "$RUN/pre/class.tsv"
	  echo; cat "$RUN/report.txt"; } > "$RUN/report.fix"
	mv "$RUN/report.fix" "$RUN/report.txt"
	restore_zapret
	cp "$RUN/report.txt" "$BASE/last_report.txt" 2>/dev/null
	if cp "$RUN/block.txt" "$BASE/last_block.txt" 2>/dev/null; then
		rm -f "$BASE/iphone.state"
		if [ "$iphone_mode" = 1 ]; then
			iphone_mark "$BASE/last_block.txt" "$(file_sig "$CONF")" ||
				echo "Не удалось отметить вариант для iPhone." >> "$RUN/run.log"
		fi
	fi
	if [ -n "$FTCONF" ] && [ -n "$FTBLOCK" ] &&
		[ "$(file_sig "$CONF")" = "$FTCONF" ] && [ "$(file_sig "$BASE/last_block.txt")" = "$FTBLOCK" ]; then
		publish_blocktest "$RUN/fix.comparison" "$FTCONF" "$FTBLOCK"
	fi
	save_tables fix
	persist_done
	echo "state=done kind=fix" > "$STATUS"
	echo "$(date '+%H:%M:%S') готово" >> "$RUN/run.log"
}

# ---------------------------------------------------------------- apply / undo
ask_yes() {
	printf "%s [y/N] " "$1"
	read A 2>/dev/null </dev/tty || read A
	case "$A" in y|Y|yes|д|Д|да|Да) return 0 ;; esac
	return 1
}

iphone_candidate() {
	[ -s "$BASE/iphone.state" ] && [ -s "$BASE/last_block.txt" ] &&
		[ "$(cat "$BASE/iphone.state")" = "$(file_sig "$BASE/last_block.txt") $(file_sig "$CONF")" ]
}

iphone_build() {
	awk -v rule='--lua-desync=multidisorder:pos=1,sniext+1,host+1,midsld-2,midsld,midsld+2,endhost-1' '
		/^--lua-desync=circular:/ { circular++ }
		/^--payload=/ { tls = ($0 == "--payload=tls_client_hello") }
		/:strategy=/ {
			if (!tls || $0 !~ /^--lua-desync=.*:strategy=[1-9][0-9]?$/) { bad = 1; next }
			line = substr($0, 1, match($0, /:strategy=[0-9]+$/) - 1)
			n = substr($0, length(line) + 11) + 0
			if (n < last || n > last + 1) bad = 1
			last = n
			last_step_line = NR
			if (line == rule) exists = 1
			if (n >= 2 && !added++) print rule ":strategy=2"
			if (n >= 2) $0 = line ":strategy=" (n + 1)
		}
		{ print }
		END {
			if (exists) exit 2
			if (bad || circular != 1 || !last || last >= 99) exit 1
			if (last == 1) {
				if (last_step_line != NR) exit 1
				print rule ":strategy=2"
			}
		}' "$1"
}

iphone_search_block() {
	local block=$1 adjusted=$1.iphone
	if [ -s "$block" ]; then
		if iphone_build "$block" > "$adjusted"; then
			if valid_block "$adjusted" >/dev/null && mv -f "$adjusted" "$block"; then
				echo "iPhone: поправка добавлена перед сравнением по TCP/TLS."
				return 0
			fi
		elif [ "$?" = 2 ] && valid_block "$block" >/dev/null; then
			rm -f "$adjusted"
			echo "iPhone: поправка уже есть в найденной стратегии."
			return 0
		fi
	fi
	rm -f "$adjusted"
	echo "iPhone: подобрать совместимый вариант не удалось."
	return 1
}

iphone_mark() {
	local block_sig
	block_sig=$(file_sig "$1")
	[ -n "$block_sig" ] && [ -n "$2" ] &&
		printf '%s %s\n' "$block_sig" "$2" > "$BASE/iphone.state.tmp" &&
		chmod 600 "$BASE/iphone.state.tmp" &&
		mv -f "$BASE/iphone.state.tmp" "$BASE/iphone.state"
}

do_iphone() {
	local source_sig rc
	take_lock iphone || { busy_msg; return 1; }
	trap 'rm -f "$BASE/iphone.block.tmp" "$BASE/iphone.state.tmp" "$RUN/iphone.current"; release_lock' EXIT
	trap 'exit 1' INT TERM HUP
	source_sig=$(file_sig "$CONF")
	[ -n "$source_sig" ] && { do_current | sed '1d' > "$RUN/iphone.current"; } &&
		valid_block "$RUN/iphone.current" >/dev/null ||
		{ echo "Нет активной стратегии YouTube, которую можно адаптировать для iPhone."; return 1; }
	if iphone_candidate; then
		echo "Вариант для iPhone уже готов. Сравните его с текущей стратегией."
		return 0
	fi
	iphone_build "$RUN/iphone.current" > "$BASE/iphone.block.tmp"
	rc=$?
	case "$rc" in
		2) echo "Поправка для iPhone уже есть в текущей стратегии. Проверьте видео на iPhone."; return 0 ;;
		0) ;;
		*) echo "Для iPhone можно адаптировать только блок circular с последовательными ступенями TLS. Текущая стратегия сохранена."; return 1 ;;
	esac
	valid_block "$BASE/iphone.block.tmp" >/dev/null || return 1
	[ "$source_sig" = "$(file_sig "$CONF")" ] ||
		{ echo "Текущая стратегия изменилась. Повторите подготовку."; return 1; }
	chmod 600 "$BASE/iphone.block.tmp" &&
		iphone_mark "$BASE/iphone.block.tmp" "$source_sig" &&
		mv -f "$BASE/iphone.block.tmp" "$BASE/last_block.txt" &&
		rm -f "$BASE/last_blocktest.state" "$BASE/last_blocktest.txt" ||
		{ echo "Не удалось сохранить вариант для iPhone."; return 1; }
	echo "Вариант для iPhone готов. Теперь сравните его с текущей стратегией."
}

candidate_apply_allowed() {
	# Результат «последний подбор» разрешён, только если проверен против текущего конфига,
	# относится к нынешнему файлу кандидата, принят blockcheck2 и даёт подходящий результат.
	[ "$1" = "$BASE/last_block.txt" ] || return 0
	local cur_conf_sig cur_block_sig test_conf_sig test_block_sig test_report_sig
	cur_conf_sig=$(file_sig "$CONF")
	cur_block_sig=$(file_sig "$1")
	test_conf_sig=$(sed -n 's/^CONF_SIG=//p' "$BASE/last_blocktest.state" 2>/dev/null | head -1)
	test_block_sig=$(sed -n 's/^BLOCK_SIG=//p' "$BASE/last_blocktest.state" 2>/dev/null | head -1)
	test_report_sig=$(sed -n 's/^REPORT_SIG=//p' "$BASE/last_blocktest.state" 2>/dev/null | head -1)
	[ -n "$test_conf_sig" ] && [ "$cur_conf_sig" = "$test_conf_sig" ] &&
		[ -n "$test_block_sig" ] && [ "$cur_block_sig" = "$test_block_sig" ] &&
		[ -n "$test_report_sig" ] && [ "$(file_sig "$BASE/last_blocktest.txt")" = "$test_report_sig" ] &&
		grep -q 'blockcheck2 ПРИНЯЛ' "$BASE/last_blocktest.txt" 2>/dev/null || return 1
	grep -q '^Новый блок лучше' "$BASE/last_blocktest.txt" && return 0
	# Для iPhone допускаем результат без ухудшения: blockcheck2 измеряет Chrome.
	grep -q '^Разница в пределах шума' "$BASE/last_blocktest.txt" && iphone_candidate &&
		awk '
			/^новый блок +: [0-9]+\/[0-9]+ / { split($4, n, "/") }
			/^текущий \([^)]+\): [0-9]+\/[0-9]+ / { split($3, c, "/") }
			END { exit !(n[2] > 0 && n[2] == c[2] && n[1] > 0 && n[1]+0 >= c[1]+0) }
		' "$BASE/last_blocktest.txt"
}

publish_blocktest() {
	# First invalidate the old result. The report and its three signatures must agree.
	rm -f "$BASE/last_blocktest.state" &&
		cp "$1" "$BASE/last_blocktest.txt" || return 1
	[ -n "$2" ] && [ -n "$3" ] || return 0
	local report_sig
	report_sig=$(file_sig "$BASE/last_blocktest.txt")
	[ -n "$report_sig" ] || return 1
	printf 'CONF_SIG=%s\nBLOCK_SIG=%s\nREPORT_SIG=%s\n' "$2" "$3" "$report_sig" > "$BASE/last_blocktest.state.tmp" &&
		chmod 600 "$BASE/last_blocktest.state.tmp" &&
		mv -f "$BASE/last_blocktest.state.tmp" "$BASE/last_blocktest.state"
}

apply_input_ok() {
	local err
	err=$(valid_block "$1") || { echo "Блок не годится: $err"; return 1; }
	candidate_apply_allowed "$1" || { echo "Новая стратегия не прошла свежее сравнение. Откройте «Вариант и откат» и сравните стратегии."; return 1; }
}

restart_zapret() {
	"$ZINIT" restart >/dev/null 2>&1
	i=0
	while [ $i -lt 15 ]; do pgrep nfqws2 >/dev/null 2>&1 && return 0; sleep 1; i=$((i + 1)); done
	return 1
}

do_apply() {
	local new_section
	YES=0; NOCHK=0; BF="$BASE/last_block.txt"
	while [ $# -gt 0 ]; do
		case "$1" in
			-y) YES=1; shift ;;
			-n) NOCHK=1; shift ;;
			-*) echo "Неизвестный ключ: $1"; return 1 ;;
			*) BF=$1; shift ;;
		esac
	done
	[ -f "$CONF" ] || { echo "Нет $CONF"; return 1; }
	apply_input_ok "$BF" || return 1
	if W=$(busy_other); then echo "Сейчас нельзя: $W."; return 1; fi
	tr -d '\r' < "$BF" | grep -v '^[[:space:]]*$' > "$RUN/apply.block"
	conf_awk list > "$RUN/apply.list" 2>/dev/null
	ONS=$(awk -F'\t' '$2 == 1 && $3 == 1 { printf "%s%s", (n++ ? " " : ""), $1 }' "$RUN/apply.list")
	if [ -n "$ONS" ] && [ "${ONS#* }" = "$ONS" ] &&
		[ "$(conf_awk script "$ONS")" = "$(cat "$RUN/apply.block")" ]; then
		echo "Эта стратегия уже используется в секции $ONS. Настройки не изменены."
		return 0
	fi
	grep -q "	1$" "$RUN/apply.list" || { echo "В $CONF нет ни одной стратегии с hostlist '$HL' — не знаю, куда вставлять."; return 1; }
	new_section=$(conf_awk name "ytbest_$(date '+%Y%m%d_%H%M%S')") || return 1
	echo "$new_section" | grep -qE '^ytbest_[0-9]{8}_[0-9]{6}(_[0-9]+)?$' || { echo "Не удалось выбрать имя новой стратегии."; return 1; }
	echo "Новый блок ($BF):"
	sed 's/^/    /' "$RUN/apply.block"
	echo
	echo "Что будет сделано:"
	echo "  1. копия конфига -> $BASE/backup/"
	echo "  2. новая секция '$new_section' с этим блоком — включена"
	[ -n "$ONS" ] && echo "  3. выключены (не удалены): $ONS"
	echo "  $([ -n "$ONS" ] && echo 4 || echo 3). перезапуск Zapret2, проверка; если стало хуже — сам вернёт как было"
	if [ $YES = 0 ]; then ask_yes "Вставить?" || { echo "Отменено, ничего не менялось."; return 0; }; fi
	PRE=""
	if [ $NOCHK = 0 ] && pgrep nfqws2 >/dev/null 2>&1; then
		echo "Замер ДО (~35 с)..."
		rm -f "$BASE/check.last"
		if PRE=$(do_check -q -n "$C_APPLY") && [ -s "$BASE/check.last" ] && echo "$PRE" | grep -qE '^-?[0-9]+ -?[0-9]+$'; then
			cp "$BASE/check.last" "$RUN/apply.pre"
			echo "  было: сайт ${PRE%% *} %, узлы ${PRE##* } %"
		else
			echo "  замер ДО не получился ($PRE) — продолжу без сравнения до/после."; PRE=""
		fi
	fi
	if ! candidate_apply_allowed "$BF"; then
		echo "Настройки или вариант изменились во время подготовки. Повторите проверку варианта."
		return 1
	fi
	BK=$(backup_now apply) || { echo "Не удалось сделать копию — ничего не меняю."; return 1; }
	conf_awk write "$new_section" > "$RUN/zapret2.new" 2> "$RUN/apply.err" || { echo "Ошибка сборки конфига: $(head -2 "$RUN/apply.err")"; return 1; }
	grep -Fxq "config strategy '$new_section'" "$RUN/zapret2.new" || { echo "Ошибка сборки конфига — ничего не меняю."; return 1; }
	if command -v uci >/dev/null 2>&1; then
		uci_ok "$RUN/zapret2.new" && uci -c "$RUN/ucitest" -q show "zapret2.$new_section.script" >/dev/null 2>&1 \
			|| { echo "uci не принял новый конфиг — ничего не меняю."; return 1; }
	fi
	write_conf "$RUN/zapret2.new" || { echo "Конфиг не изменён."; return 1; }
	touch "$RUN/apply.inserted"
	echo "Конфиг записан, перезапускаю Zapret2..."
	if ! restart_zapret; then
		echo "Zapret2 не запустился с новым конфигом — возвращаю как было."
		rm -f "$RUN/apply.inserted"; write_conf "$BK" || cp "$BK" "$CONF"; restart_zapret || echo "Zapret2 не запускается и со старым конфигом — проверьте: /etc/init.d/zapret2 start; logread | grep zapret"; return 1
	fi
	if [ -n "$PRE" ]; then
		sleep 3
		echo "Замер ПОСЛЕ (~35 с)..."
		rm -f "$BASE/check.last"
		POST=$(do_check -q -n "$C_APPLY") && [ -s "$BASE/check.last" ] && echo "$POST" | grep -qE '^-?[0-9]+ -?[0-9]+$' || { echo "  замер ПОСЛЕ не получился ($POST) — сравнить нельзя, проверьте сами (ytbest check)."; POST="-1 -1"; }
		[ "$POST" != "-1 -1" ] && echo "  стало: сайт ${POST%% *} %, узлы ${POST##* } %"
		S0=${PRE%% *}; N0=${PRE##* }; S1=${POST%% *}; N1=${POST##* }
		WORSE=0
		[ "$S0" -ge 0 ] && [ "$S1" -ge 0 ] && [ "$S1" -lt $((S0 - 25)) ] && WORSE=1
		[ "$N0" -ge 0 ] && [ "$N1" -ge 0 ] && [ "$N1" -lt $((N0 - 25)) ] && WORSE=1
		if [ -s "$BASE/check.last" ]; then
			cmp_hosts "$RUN/apply.pre" "$BASE/check.last" > "$RUN/apply.cmp"
			grep '^!' "$RUN/apply.cmp" | sed 's/^!/  /'
			case "$(tail -1 "$RUN/apply.cmp")" in
				bad) WORSE=1 ;;
				incomplete|nodata) echo "  ВНИМАНИЕ: замер ПОСЛЕ неполный — улучшение НЕ подтверждено. Проверьте сами: ytbest check (и 4K-ролик)." ;;
			esac
			C0=$(cut_hosts "$RUN/apply.pre"); C1=$(cut_hosts "$BASE/check.last")
			[ -n "$C1" ] && [ -z "$C0" ] && { echo "  после вставки появился обрыв потока: $C1"; WORSE=1; }
		fi
		if [ $WORSE = 1 ]; then
			echo "Стало заметно хуже — возвращаю прежний конфиг."
			rm -f "$RUN/apply.inserted"; write_conf "$BK" || cp "$BK" "$CONF"
			if restart_zapret; then
				[ ! -s "$RUN/apply.pre" ] || cp "$RUN/apply.pre" "$BASE/check.last"
				echo "Вернул. Новый блок не вставлен."
			else echo "Конфиг вернул, но Zapret2 НЕ запустился: /etc/init.d/zapret2 start; logread | grep -i zapret"; fi
			return 1
		fi
	fi
	rm -f "$RUN/apply.inserted"
	if ! cp "$CONF" "$BASE/apply.after.tmp" ||
		! state_put "$BK" "$(echo "$ONS" | tr -cd 'A-Za-z0-9_ .-')" "$(date '+%d.%m.%Y %H:%M')" "$new_section" ||
		! mv -f "$BASE/apply.after.tmp" "$BASE/apply.after"; then
		rm -f "$BASE/apply.after.tmp"
		echo "Новая стратегия используется, но не удалось записать данные отката. Копия прежней: ${BK##*/}."
		return 1
	fi
	# 1.4: замер до/после — для LuCI («Блок и откат»)
	rm -f "$BASE/apply.pre" "$BASE/apply.post"
	[ -n "$PRE" ] && [ -s "$RUN/apply.pre" ] && cp "$RUN/apply.pre" "$BASE/apply.pre" && [ -s "$BASE/check.last" ] && cp "$BASE/check.last" "$BASE/apply.post"
	echo
	echo "Готово: работает блок '$new_section'. Прежние секции сохранены. Проверьте 4K-ролик и телефон."
	echo "Если хуже, чем было:  ytbest undo   (вернёт конфиг из $BK)"
	echo "Если всё хорошо:      ytbest check --save   (запомнить как эталон)"
}

BK_RE='^zapret2\.[0-9]{8}-[0-9]{6}(\.(apply|undo|migrate))?$'
backup_now() {
	# $1 причина (apply|undo|migrate). Копия текущего конфига; хранится 10 последних. Вывод — путь копии.
	mkdir -p "$BASE/backup" && chmod 700 "$BASE/backup" 2>/dev/null
	B="$BASE/backup/zapret2.$(date +%Y%m%d-%H%M%S).$1"
	[ -e "$B" ] && { sleep 1; B="$BASE/backup/zapret2.$(date +%Y%m%d-%H%M%S).$1"; }
	cp "$CONF" "$B" || return 1
	chmod 600 "$B" 2>/dev/null
	ls -1t "$BASE"/backup/zapret2.* 2>/dev/null | tail -n +11 | xargs rm -f 2>/dev/null
	echo "$B"
}
do_backups() {
	# имя<TAB>дата<TAB>причина (новые сверху) — для LuCI и человека
	ls -1t "$BASE"/backup/ 2>/dev/null | grep -E "$BK_RE" | awk '{ d = $0; sub(/^zapret2\./, "", d); r = d; sub(/^[0-9-]*\.?/, "", r)
		printf "%s\t%s.%s.%s %s:%s\t%s\n", $0, substr(d, 7, 2), substr(d, 5, 2), substr(d, 1, 4), substr(d, 10, 2), substr(d, 12, 2), (r == "" ? "apply" : r) }'
}

do_undo() {
	YES=0; PICK=""
	while [ $# -gt 0 ]; do
		case "$1" in
			-y) YES=1; shift ;;
			-*) echo "Неизвестный ключ: $1"; return 1 ;;
			*) PICK=$1; shift ;;
		esac
	done
	if [ -n "$PICK" ]; then
		# 1.4: откат к любой копии из списка (ytbest backups)
		PICK=${PICK##*/}
		echo "$PICK" | grep -qE "$BK_RE" || { echo "Недопустимое имя копии: $PICK (список: ytbest backups)"; return 1; }
		BK="$BASE/backup/$PICK"; WHEN=$(do_backups | awk -F'\t' -v N="$PICK" '$1 == N { print $2 }'); OFF=""
	else
		[ -s "$BASE/apply.state" ] || { echo "Нечего откатывать (ytbest apply не делался или уже откатан). Откат к копии: ytbest undo ИМЯ"; do_backups | head -3 | cut -f1 | sed 's/^/  копия: /'; return 1; }
		case "$(state_get FMT)" in ''|1|2) ;; *) echo "apply.state записан более новой версией ytbest — не понимаю формат. Откат к копии: ytbest undo ИМЯ (ytbest backups)."; return 1 ;; esac
		BK=$(state_get BK); OFF=$(state_get OFF); WHEN=$(state_get WHEN)
		case "$BK" in "$BASE"/backup/zapret2.[0-9]*) ;; *) echo "apply.state испорчен (копия: '$BK') — откатите вручную из $BASE/backup/."; return 1 ;; esac
		case "$BK" in *..*|*[!A-Za-z0-9_./-]*) echo "apply.state испорчен (недопустимый путь копии) — откатите вручную из $BASE/backup/."; return 1 ;; esac
		OFF=$(echo "$OFF" | tr -cd 'A-Za-z0-9_ .-'); WHEN=$(echo "$WHEN" | tr -cd '0-9.: ')
	fi
	[ -f "$BK" ] || { echo "Копия $BK пропала."; return 1; }
	if [ -z "$PICK" ] && [ -f "$BASE/apply.after" ] && ! cmp -s "$BASE/apply.after" "$CONF"; then
		echo "ВНИМАНИЕ: после ytbest apply конфиг ещё меняли (например, в веб-интерфейсе)."
		echo "Откат вернёт состояние на $WHEN — эти изменения пропадут."
		[ $YES = 1 ] || ask_yes "Всё равно откатить?" || { echo "Отменено (без вопроса: ytbest undo -y)."; return 0; }
	fi
	CUR=$(backup_now undo) || { echo "Не удалось сохранить копию текущего конфига — ничего не меняю."; return 1; }
	write_conf "$BK" || { echo "Конфиг НЕ возвращён (ошибка записи). Копия цела: $BK"; return 1; }
	if restart_zapret; then echo "Откатил к $WHEN${PICK:+ (копия $PICK)}${OFF:+: снова включено: $OFF}. Zapret2 работает."
	else echo "Конфиг возвращён, но Zapret2 не запустился: /etc/init.d/zapret2 start"; fi
	echo "Конфиг до отката сохранён: ${CUR##*/}"
	rm -f "$BASE/apply.state" "$BASE/apply.after"
}

# ---------------------------------------------------------------- команды
st_parse() {
	# key=value из $STATUS без source (1.3)
	state=""; cnt=0; total=0; mode=""; node=""; est_min=0; est_sec=0; check_elapsed_sec=-1; started=0; kind=""; rc=""; ssec=""
	[ -f "$STATUS" ] || return 1
	for kv in $(head -1 "$STATUS" | tr -cd 'A-Za-z0-9_=. ~+-'); do
		case "$kv" in state=*) state=${kv#*=} ;; cnt=*) cnt=${kv#*=} ;; total=*) total=${kv#*=} ;; mode=*) mode=${kv#*=} ;;
			node=*) node=${kv#*=} ;; est_min=*) est_min=${kv#*=} ;; est_sec=*) est_sec=${kv#*=} ;; check_elapsed_sec=*) check_elapsed_sec=${kv#*=} ;; started=*) started=${kv#*=} ;; kind=*) kind=${kv#*=} ;; rc=*) rc=${kv#*=} ;; sec=*) ssec=${kv#*=} ;; esac
	done
	case "$cnt" in ''|*[!0-9]*) cnt=0 ;; esac; case "$total" in ''|*[!0-9]*) total=0 ;; esac; case "$started" in ''|*[!0-9]*) started=0 ;; esac
	case "$est_sec" in ''|*[!0-9]*) est_sec=0 ;; esac
	case "$check_elapsed_sec" in ''|*[!0-9]*) check_elapsed_sec=-1 ;; esac
	case "$ssec" in ''|*[!0-9]*) ssec=$C_SNSEC ;; esac
	case "$est_min" in ''|*[!0-9]*) est_min=0 ;; esac; case "$rc" in *[!0-9]*) rc="" ;; esac
	return 0
}
phase_text() {
	case "$1" in pre) echo "предпроверка" ;; main) echo "кандидаты" ;; extra) echo "расширенный набор" ;; sniff) echo "прослушка узлов" ;;
		recheck) echo "перепроверка лидеров" ;; quic) echo "отдельная проверка HTTP/3" ;; blocktest) echo "блок целиком" ;; check) echo "проверка" ;; apply) echo "вставка блока" ;;
		undo) echo "откат" ;; nodes) echo "поиск узлов" ;; browser) echo "отпечаток браузера" ;; curl) echo "curl" ;; *) echo "$1" ;; esac
}

do_status() {
	[ "$1" = --json ] && { status_json; return; }
	if ! st_parse; then
		if [ -f "$PART/meta" ]; then echo "Прошлый подбор ($(part_get when "$PART")) оборвался (похоже, роутер перезагружался) — проверенное сохранено: ytbest report partial"
		else echo "ytbest ещё не запускался (после включения роутера)."; fi
		return
	fi
	case "$state" in
		running)
			EL=$(( ($(date +%s) - ${started:-0}) / 60 ))
			case "$kind" in
				check|apply|undo|nodes) echo "Идёт: ytbest $kind ($(phase_text "$kind"), фоном); прошло $EL мин." ;;
				*) P=0; [ "${total:-0}" -gt 0 ] && P=$((cnt * 100 / total)); [ $P -gt 99 ] && P=99
					echo "Идёт: $P % ($cnt из ~$total проверок), сейчас $(phase_text "$mode") $node; прошло $EL мин из ~$est_min." ;;
			esac
			alive || echo "ВНИМАНИЕ: процесс не найден - возможно, прерван. Проверьте Zapret2: /etc/init.d/zapret2 start" ;;
		analyzing) echo "Подсчёт результатов..." ;;
		done) case "$kind" in
				blocktest) echo "Готово. Итог проверки блока целиком: ytbest report blk" ;;
				check|apply|undo|nodes) echo "Готово: ytbest $kind (код $rc). Вывод — ниже и в $RUN/run.log" ;;
				*) echo "Готово. Отчёт: ytbest report   Блок: ytbest block" ;; esac ;;
		failed) echo "Не запустилось: ytbest $kind (код $rc). Причина — ниже." ;;
		stopped) echo "Остановлено. Zapret2 возвращён (если работал)." ;;
		starting) echo "Запускается..." ;;
		*) echo "Состояние: $state" ;;
	esac
	tail -3 "$RUN/run.log" 2>/dev/null
	if first_alive; then echo "ПЕРВЫЙ ЗАПУСК: $(first_msg)"
	elif [ -s "$FIRSTF" ] && [ "$(first_get step)" = 9 ]; then echo "Первый запуск: $(first_msg)"; fi
	if [ -f "$PART/meta" ] && ! alive; then echo "Прошлый подбор ($(part_get when "$PART")) оборвался — проверенное сохранено: ytbest report partial"; fi
}

# ---------------------------------------------------------------- status --json (1.4, для LuCI): плоский объект
busy_code() {
	pgrep -f '[t]spu-test _(run|validate)' >/dev/null 2>&1 && { echo tspu; return; }
	pgrep -f '[b]lockcheckw' >/dev/null 2>&1 && { echo bcw; return; }
	OWN=" $(own_bc_pids | tr '\n' ' ') "
	for p in $(pgrep -f '[b]lockcheck2.sh' 2>/dev/null); do case "$OWN" in *" $p "*) ;; *) echo blockcheck; return ;; esac; done
	echo ""
}
mtime() { [ -f "$1" ] && date -r "$1" +%s 2>/dev/null || echo 0; }
file_sig() { [ -f "$1" ] && sha256sum "$1" 2>/dev/null | cut -d' ' -f1; }
jesc() { printf '%s' "$1" | tr -d '\000-\037' | sed 's/\\/\\\\/g; s/"/\\"/g'; }
status_json() {
	st_parse || state=none
	NOW=$(date +%s); AL=0; alive && AL=1
	EL=0; UNTIL=0; P=0
	[ "$started" -gt 0 ] && EL=$(( (NOW - started) / 60 )) && [ "$est_min" -gt 0 ] && UNTIL=$((started + est_min * 60))
	[ "$est_sec" -gt 0 ] && [ "$started" -gt 0 ] && UNTIL=$((started + est_sec))
	[ "$total" -gt 0 ] && P=$((cnt * 100 / total)) && [ $P -gt 99 ] && P=99
	ZR=0; pgrep nfqws2 >/dev/null 2>&1 && ZR=1
	ZS=0; { [ -f "$FLAG" ] || [ -f "$FLAG.busy" ]; } && ZS=1
	BO=$(busy_code)
	PA=0; PW=""; PL=0
	[ -f "$PART/meta" ] && [ $AL = 0 ] && { PA=1; PW=$(part_get when "$PART"); PL=$(ls "$PART"/log.* 2>/dev/null | wc -l); }
	WD=0; grep -q '# ytbest-watchdog$' "$CRONTAB" 2>/dev/null && WD=1
	SC=0; grep -q '# ytbest-check$' "$CRONTAB" 2>/dev/null && SC=1
	HB=0; BW=""; [ -s "$BASE/check.base" ] && { HB=1; BW=$(head -1 "$BASE/check.base" | cut -d' ' -f1-2); }
	LW=""; LS=-1; LN=-1; LV=""
	if [ -s "$BASE/check.last" ]; then
		set -- $(head -1 "$BASE/check.last" | tr -cd 'A-Za-z0-9=.: -'); LW="$1 $2"; LS=${3#site=}; LN=${4#nodes=}
		for kv in "$@"; do case "$kv" in v=*) LV=${kv#v=} ;; esac; done
		case "$LS" in ''|*[!0-9-]*) LS=-1 ;; esac; case "$LN" in ''|*[!0-9-]*) LN=-1 ;; esac
	fi
	BT=$BASE/last_blocktest.txt; BTA=""; BTV=""
	if [ -s "$BT" ]; then
		grep -q 'blockcheck2 ПРИНЯЛ' "$BT" && BTA=1 || BTA=0
		if grep -q '^Новый блок лучше' "$BT"; then BTV=better; elif grep -q '^Текущий блок НЕ хуже' "$BT"; then BTV=worse
		elif grep -q '^Разница в пределах шума' "$BT"; then BTV=same; elif grep -q 'Нет данных по новому блоку' "$BT"; then BTV=nodata; else BTV=current; fi
	fi
	AW=""; AE=0; AC=0; AS=""; AOFF=""
	[ -s "$BASE/apply.state" ] && { AW=$(state_get WHEN | tr -cd '0-9.: '); AS=$(state_get SECTION | tr -cd 'A-Za-z0-9_'); AOFF=$(state_get OFF | tr -cd 'A-Za-z0-9_ .-'); AE=$(mtime "$BASE/apply.state"); [ -f "$BASE/apply.after" ] && ! cmp -s "$BASE/apply.after" "$CONF" && AC=1; }
	APOK=0; candidate_apply_allowed "$BASE/last_block.txt" && APOK=1
	FREE=$(df -k /overlay 2>/dev/null | awk 'NR == 2 { print $4 }'); case "$FREE" in ''|*[!0-9]*) FREE=-1 ;; esac
	NB=$(do_backups | wc -l)
	printf '{"version":"%s","pkg":%s,"state":"%s","kind":"%s","phase":"%s","phase_text":"%s","cnt":%d,"total":%d,"percent":%d,"node":"%s",' \
		"$VER" "$([ "$PKG" = 1 ] && echo true || echo false)" "$(jesc "$state")" "$(jesc "$kind")" "$(jesc "$mode")" "$(jesc "$(phase_text "$mode")")" "$cnt" "$total" "$P" "$(jesc "$node")"
	printf '"est_min":%d,"started":%d,"elapsed_min":%d,"until":%d,"now":%d,"rc":%d,"running":%s,"lock_what":"%s",' \
		"$est_min" "$started" "$EL" "$UNTIL" "$NOW" "${rc:--1}" "$([ $AL = 1 ] && echo true || echo false)" "$(jesc "$([ $AL = 1 ] && lock_what)")"
	printf '"est_sec":%d,"check_elapsed_sec":%d,' "$est_sec" "$check_elapsed_sec"
	printf '"zapret_running":%s,"zapret_stopped_by_ytbest":%s,"busy_other":"%s","partial":%s,"partial_when":"%s","partial_logs":%d,"partial_block":%s,' \
		"$([ $ZR = 1 ] && echo true || echo false)" "$([ $ZS = 1 ] && echo true || echo false)" "$BO" "$([ $PA = 1 ] && echo true || echo false)" "$(jesc "$PW")" "$PL" "$([ -s "$BASE/partial_block.txt" ] && echo true || echo false)"
	printf '"watchdog":%s,"schedule":%s,"has_base":%s,"base_when":"%s","last_check_when":"%s","last_check_epoch":%d,"last_check_site":%d,"last_check_nodes":%d,"last_check_verdict":"%s",' \
		"$([ $WD = 1 ] && echo true || echo false)" "$([ $SC = 1 ] && echo true || echo false)" "$([ $HB = 1 ] && echo true || echo false)" "$(jesc "$BW")" "$(jesc "$LW")" "$(mtime "$BASE/check.last")" "$LS" "$LN" "$(jesc "$LV")"
	printf '"iphone_candidate":%s,' "$(iphone_candidate && echo true || echo false)"
	printf '"report_epoch":%d,"block_epoch":%d,"blocktest_epoch":%d,"blocktest_accepted":%s,"blocktest_verdict":"%s","apply_allowed":%s,"apply_when":"%s","apply_section":"%s","apply_previous":"%s","apply_epoch":%d,"apply_conflict":%s,"backups":%d,"free_kb":%d' \
		"$(mtime "$BASE/last_report.txt")" "$(mtime "$BASE/last_block.txt")" "$(mtime "$BT")" "$(case "$BTA" in 1) echo true ;; 0) echo false ;; *) echo null ;; esac)" "$BTV" "$([ $APOK = 1 ] && echo true || echo false)" "$(jesc "$AW")" "$AS" "$AOFF" "$AE" "$([ $AC = 1 ] && echo true || echo false)" "$NB" "$FREE"
	# 1.4: первый запуск — шаг (0 не было, 1–2 идёт, 9 конец), итог run|ok|fail|stop, текст
	FSTEP=$(first_get step); case "$FSTEP" in 1|2|9) ;; *) FSTEP=0 ;; esac
	FRES=$(first_get result | tr -cd 'a-z')
	printf ',"first_running":%s,"first_step":%d,"first_result":"%s","first_msg":"%s","first_epoch":%d,"wide_pool":%s,"helper":"%s","mem_avail_kb":%d,"sniff_sec":%d}\n' \
		"$(first_alive && echo true || echo false)" "$FSTEP" "$FRES" "$(jesc "$(first_msg)")" "$(mtime "$FIRSTF")" "$([ "$C_WIDE" = 1 ] && echo true || echo false)" \
		"$(if [ "$HMODE" != ram ]; then echo disk; elif [ -x "$HRAM/ytbest-helper" ]; then echo ram; else echo none; fi)" "$(MA=$(mem_avail); case "$MA" in ''|*[!0-9]*) echo 0 ;; *) echo "$MA" ;; esac)" "${ssec:-$C_SNSEC}"
}

do_selftest() {
	echo "ytbest $VER"
	[ "$PKG" = 1 ] && { helper_ensure; do_helper status; }
	[ -f "$BC" ] && echo "blockcheck2: есть ($BC)" || echo "blockcheck2: НЕТ ($BC)"
	echo "установка: $([ "$PKG" = 1 ] && echo "пакет (данные $BASE, помощники $LIBEXEC)" || echo "ручная ($BASE)")"
	[ -s "$CANDF" ] && echo "кандидатов: $(grep -vcE '^[[:space:]]*(#|$)' "$CANDF") ($CANDF)" || echo "кандидатов: файл не найден"
	[ -s "$BASE/nodes.txt" ] && echo "узлов в nodes.txt: $(grep -vcE '^[[:space:]]*(#|$)' "$BASE/nodes.txt")"
	if [ -x "$UTLS" ]; then
		# iana.org по фиксированному адресу: проверка, что utlscurl работает и шлёт браузерный hello
		T=$("$UTLS" -w "%{time_total}" --connect-to iana.org::192.0.43.8 -Ss --max-time 8 --tlsv1.3 https://iana.org -o /dev/null 2>"$RUN/selftest.err")
		R=$?
		if [ "$R" = 0 ]; then echo "utlscurl: работает (iana.org за ${T} с, отпечаток браузера Chrome)"
			SZ=$("$UTLS" -w "%{size_download}" --connect-to iana.org::192.0.43.8 -Ss --max-time 8 --tlsv1.3 https://iana.org -o /dev/null 2>/dev/null)
			case "$SZ" in ''|*[!0-9]*) echo "utlscurl: СТАРАЯ версия — нет %{size_download}, обрыв потока check не увидит. Поставьте utlscurl из 1.3." ;;
				*) echo "utlscurl: счёт байтов есть (детектор обрыва потока работает)" ;; esac
		else echo "utlscurl: ошибка $R: $(head -1 "$RUN/selftest.err")"; fi
	else
		echo "utlscurl: нет файла $UTLS — доступен только режим -m curl"
	fi
	if [ -x "$SNIFF" ]; then
		"$SNIFF" -i "$C_IFS" -t 1 -f googlevideo.com >/dev/null 2>"$RUN/selftest.err" \
			&& echo "ytsniff: работает ($(head -1 "$RUN/selftest.err" | sed 's/ytsniff: //'))" \
			|| echo "ytsniff: ошибка: $(head -1 "$RUN/selftest.err")"
	else
		echo "ytsniff: нет файла $SNIFF — команды nodes/auto недоступны"
	fi
	if [ -f "$CONF" ]; then
		YS=$(conf_awk list 2>/dev/null | awk -F'\t' '$3 == 1 { printf "%s%s%s", (n++ ? ", " : ""), $1, ($2 == 1 ? " (вкл)" : "") }')
		echo "конфиг $CONF: YouTube-секции (hostlist $HL): ${YS:-НЕТ — apply работать не сможет}"
	else echo "конфиг $CONF: нет"; fi
	[ -f "$AUTOLUA" ] && echo "zapret-auto.lua: есть (fix проверит блок целиком)" || echo "zapret-auto.lua: нет ($AUTOLUA) — fix пропустит проверку блока целиком"
	[ -s "$CANDX" ] && echo "расширенный набор: $(grep -vcE '^[[:space:]]*(#|$)' "$CANDX") строк" || echo "расширенный набор: нет candidates.extra.txt"
	[ -s "$BASE/check.base" ] && echo "эталон check: $(head -1 "$BASE/check.base") (адресов: $(($(wc -l < "$BASE/check.base") - 1)))" || echo "эталон check: нет (ytbest check --save, когда всё работает)"
	[ -s "$BASE/apply.state" ] && echo "последний apply: $(state_get WHEN) (откат: ytbest undo)"
	do_watchdog status
	[ -s "$BASE/recover.log" ] && echo "аварийных восстановлений Zapret2: $(wc -l < "$BASE/recover.log"), последнее: $(tail -1 "$BASE/recover.log" | cut -c1-16)"
	alive && echo "замок: занят ($(lock_what), pid $(lock_pid))"
	echo "свободно во флеше: $(df -h /overlay 2>/dev/null | awk 'NR==2{print $4}')"
	if W=$(busy_other); then echo "сейчас занято: $W"; else echo "занятых тестов нет — можно запускать"; fi
}

do_stop() {
	first_stop   # 1.4: сначала ведущий процесс первого запуска, чтобы он не начал следующий шаг
	if alive; then
		case "$(lock_what)" in apply|undo|check) echo "Сейчас идёт ytbest $(lock_what) — он короткий, дождитесь окончания."; return 1 ;; esac
		SP=$(lock_pid)
		kill "$SP" 2>/dev/null
		i=0; while [ $i -lt 25 ]; do is_ytb_pid "$SP" || break; sleep 1; i=$((i + 1)); done
		is_ytb_pid "$SP" && kill -9 "$SP" 2>/dev/null
	fi
	pkill -f '[b]lockcheck2.sh' 2>/dev/null
	pkill -f '[e]xit_guard' 2>/dev/null
	pkill -f '[y]tsniff' 2>/dev/null
	sleep 1
	nft list tables 2>/dev/null | grep -q 'inet zapret$' && nft delete table inet zapret 2>/dev/null
	restore_zapret
	alive || rm -rf "$LOCKD"
	echo "state=stopped" > "$STATUS"
	echo "Остановлено. Zapret2: $(pgrep nfqws2 >/dev/null && echo работает || echo 'НЕ запущен (если должен - /etc/init.d/zapret2 start)')"
}

# ---------------------------------------------------------------- blocktest (1.3): только «блок целиком»
do_blocktest() {
	BR=8; BF="$BASE/last_block.txt"; ONLYCUR=0
	while [ $# -gt 0 ]; do
		case "$1" in
			-r) BR=$2; shift 2 ;;
			-c) ONLYCUR=1; shift ;;
			-*) echo "Неизвестный ключ: $1"; return 1 ;;
			*) BF=$1; shift ;;
		esac
	done
	case "$BR" in ''|*[!0-9]*) echo "Попыток (-r) — число 4..12"; return 1 ;; esac
	[ "$BR" -ge 4 ] && [ "$BR" -le 12 ] || { echo "Попыток (-r) — число 4..12"; return 1; }
	[ -f "$BC" ] || { echo "Не найден $BC"; return 1; }
	helper_ensure || return 1
	[ -x "$UTLS" ] || { echo "Нет $UTLS"; return 1; }
	[ -f "$AUTOLUA" ] || { echo "Нет $AUTOLUA — circular подключить нечем."; return 1; }
	if W=$(busy_other); then echo "Сейчас нельзя: $W."; return 1; fi
	take_lock blocktest || { busy_msg; return 1; }
	trap 'release_lock' EXIT; trap 'exit 1' INT TERM HUP
	: > "$RUN/blk.new" || return 1
	if [ $ONLYCUR = 0 ]; then
		if [ -s "$BF" ]; then
			cp "$BF" "$RUN/blk.new" || return 1
			E=$(valid_block "$RUN/blk.new") || { echo "Блок не годится: $E"; return 1; }
		else
			echo "Нет файла блока $BF — проверю только текущий блок из конфига."
		fi
	fi
	# Свяжем результат проверки с точной версией настроек и кандидата.
	{
		echo "CONF_SIG=$(file_sig "$CONF")"
		echo "BLOCK_SIG=$([ -s "$RUN/blk.new" ] && file_sig "$RUN/blk.new")"
	} > "$RUN/blk.test-state" || return 1
	{ [ -s "$BASE/nodes.txt" ] && tr -d '\r' < "$BASE/nodes.txt" | grep -vE '^[[:space:]]*(#|$)'; } \
		| grep -E '^[A-Za-z0-9.-]+$' | awk '{ sn = $0; sub(/^rr?[0-9]+---/, "", sn); if (!seen[sn]++) print }' | head -2 > "$RUN/blk.nodes"
	ZWAS=0; pgrep nfqws2 >/dev/null 2>&1 && ZWAS=1
	echo "state=starting kind=blocktest started=$(date +%s)" > "$STATUS"
	trap - EXIT INT TERM HUP
	[ "$BGJ" = 1 ] && exec > "$RUN/job.log" 2>&1
	rotate_log; setsid /bin/sh "$SELF" _blk "$BR" www.youtube.com $(cat "$RUN/blk.nodes") > "$RUN/run.log" 2>&1 < /dev/null &
	sleep 1
	NA=$((1 + $(wc -l < "$RUN/blk.nodes")))
	echo "Проверка блока целиком запущена: адресов $NA (www.youtube.com + узлы из nodes.txt), по $BR соединений, ~$(( NA * BR * 2 * 3 / 60 + 1 )) мин."
	echo "Всё это время Zapret2 ВЫКЛЮЧЕН. Ход: ytbest status   Итог: ytbest report blk"
	[ "$ZWAS" = 1 ] || echo "Zapret2 сейчас выключен — после проверки ytbest его НЕ включит."
}

do_blkrun() {
	BR=$1; shift
	handover_lock
	BPID=""; JK=blocktest
	trap 'on_exit' EXIT
	trap 'echo "state=stopped kind=blocktest" > "$STATUS"; exit 0' INT TERM
	T0=$(date +%s)
	echo "$(date '+%d.%m.%Y %H:%M:%S') blocktest: $*" > "$RUN/run.log"
	if pgrep nfqws2 >/dev/null 2>&1; then
		touch "$FLAG"
		"$ZINIT" stop >/dev/null 2>&1
		sleep 2
	fi
	cd "$ZDIR" || exit 1
	PH=blocktest; NA=$#; FT=$((NA * 2)); FEST=$(( NA * BR * 2 * 3 / 60 + 1 ))
	mkdir -p "$RUN/blk"
	{ echo "=== ytbest blocktest: блок целиком одной строкой ($(date '+%d.%m.%Y %H:%M')) ==="
	  block_test "$RUN/blk.new" "$BR" "$@"; } > "$RUN/blk/report.tmp" 2>&1
	restore_zapret
	publish_blocktest "$RUN/blk/report.tmp" \
		"$(sed -n 's/^CONF_SIG=//p' "$RUN/blk.test-state")" \
		"$(sed -n 's/^BLOCK_SIG=//p' "$RUN/blk.test-state")" || exit 1
	echo "state=done kind=blocktest" > "$STATUS"
	echo "$(date '+%H:%M:%S') готово" >> "$RUN/run.log"
}

# ---------------------------------------------------------------- сторож (1.3): cron поднимает Zapret2 после аварии
CRONTAB=${YTB_CRONTAB:-/etc/crontabs/root}
CRONINIT=${YTB_CRONINIT:-/etc/init.d/cron}
do_watchdog() {
	case "$1" in
		on)
			case "$SELF" in *[!A-Za-z0-9_./-]*) echo "Путь к скрипту с недопустимыми символами: $SELF"; return 1 ;; esac
			mkdir -p "${CRONTAB%/*}"
			{ grep -v '# ytbest-watchdog$' "$CRONTAB" 2>/dev/null; echo "*/5 * * * * /bin/sh $SELF _recover >/dev/null 2>&1 # ytbest-watchdog"; } > "$CRONTAB.ytbest" \
				&& mv -f "$CRONTAB.ytbest" "$CRONTAB" || { echo "Не удалось записать $CRONTAB"; return 1; }
			[ -x "$CRONINIT" ] && { "$CRONINIT" enable >/dev/null 2>&1; "$CRONINIT" restart >/dev/null 2>&1; }
			uci_set main.watchdog 1
			echo "Сторож включён: раз в 5 минут, если подбор ytbest аварийно оборвался, Zapret2 будет запущен обратно ($CRONTAB)." ;;
		off)
			if grep -q '# ytbest-watchdog$' "$CRONTAB" 2>/dev/null; then
				grep -v '# ytbest-watchdog$' "$CRONTAB" > "$CRONTAB.ytbest"; mv -f "$CRONTAB.ytbest" "$CRONTAB"
				[ -x "$CRONINIT" ] && "$CRONINIT" restart >/dev/null 2>&1
			fi
			uci_set main.watchdog 0
			echo "Сторож выключен." ;;
		*) grep -q '# ytbest-watchdog$' "$CRONTAB" 2>/dev/null && echo "Сторож: включён" || echo "Сторож: выключен (включить: ytbest watchdog on)" ;;
	esac
}

# ---------------------------------------------------------------- 1.4: cron по настройкам (init: start/reload)
do_cron() {
	# сторож и плановая check — по /etc/config/ytbest; ничего не убивает. $1=off — убрать обе строки
	WD=$(cfg main watchdog 1); EN=$(cfg check enabled 0); CR=$(cfg check cron '15 4 * * *' | tr -cd '0-9*/, -' | tr -s ' ')
	[ "$(echo "$CR" | awk "{ print NF }")" = 5 ] || CR='15 4 * * *'
	[ "$1" = off ] && { WD=0; EN=0; }
	case "$SELF" in *[!A-Za-z0-9_./-]*) echo "Путь к скрипту с недопустимыми символами: $SELF"; return 1 ;; esac
	mkdir -p "${CRONTAB%/*}"
	{ grep -vE '# ytbest-(watchdog|check)$' "$CRONTAB" 2>/dev/null
	  [ "$WD" = 1 ] && echo "*/5 * * * * /bin/sh $SELF _recover >/dev/null 2>&1 # ytbest-watchdog"
	  [ "$EN" = 1 ] && echo "$CR /bin/sh $SELF check -b >/dev/null 2>&1 # ytbest-check"; } > "$CRONTAB.ytbest"
	if cmp -s "$CRONTAB.ytbest" "$CRONTAB" 2>/dev/null; then rm -f "$CRONTAB.ytbest"
	else
		mv -f "$CRONTAB.ytbest" "$CRONTAB" || { echo "Не удалось записать $CRONTAB"; return 1; }
		[ -x "$CRONINIT" ] && { [ "$WD$EN" = 00 ] || "$CRONINIT" enable >/dev/null 2>&1; "$CRONINIT" restart >/dev/null 2>&1; }
	fi
	echo "cron: сторож $([ "$WD" = 1 ] && echo вкл || echo выкл), плановая проверка $([ "$EN" = 1 ] && echo "вкл ($CR)" || echo выкл)"
}
uci_set() {
	# $1 ключ $2 значение — только если есть uci и наш конфиг (пакетная установка)
	[ -f "$YCONF" ] && command -v uci >/dev/null 2>&1 && [ -z "$YTB_YCONF" ] && uci -q set "ytbest.$1=$2" && uci -q commit ytbest
	return 0
}

# ---------------------------------------------------------------- 1.4: фоновые задачи (-b) для LuCI
# LuCI ждёт ответа RPC 20 с, поэтому check/apply/undo/nodes/fix/blocktest из веб-интерфейса только запускаются:
# замок берёт запускающий процесс и передаёт фоновому (setsid), итог — в status (state=done kind=… rc=…) и run.log.
bg_start() {
	# $1 что (check|apply|undo|nodes|fix|blocktest), дальше — аргументы команды без -b
	W=$1; shift
	case "$W" in check|fix|blocktest) if W2=$(busy_other); then echo "Сейчас нельзя: $W2."; return 1; fi ;; esac
	take_lock "$W" || { busy_msg; return 1; }
	if [ "$W" = apply ] && [ $# -eq 0 ] && ! apply_input_ok "$BASE/last_block.txt"; then
		release_lock; return 1
	fi
	rotate_log
	echo "state=running kind=$W mode=$W cnt=0 total=0 est_min=$(bg_est "$W") started=$(date +%s)" > "$STATUS"
	setsid /bin/sh "$SELF" _bg "$W" "$@" >> "$RUN/run.log" 2>&1 < /dev/null &
	# ждём, пока фоновая часть заберёт замок (иначе второй запуск примет его за брошенный)
	k=0; while [ $k -lt 30 ] && [ "$(lock_pid)" = "$$" ]; do sleep 0.1 2>/dev/null || sleep 1; k=$((k + 1)); done
	echo "Запущено фоном: ytbest $W. Ход: ytbest status, вывод: $RUN/run.log"
}
bg_est() { case "$1" in check) echo $((C_ATT * 3 / 60 + 1)) ;; apply) echo $((C_APPLY * 6 / 60 + 2)) ;; nodes) echo $((C_SNSEC / 60 + 1)) ;; fix) echo $((C_SNSEC / 60 + 18)) ;; blocktest) echo 4 ;; *) echo 1 ;; esac; }
do_bg() {
	BGW=$1; shift
	local check_begin check_elapsed
	handover_lock; BGJ=1
	trap 'release_lock' EXIT
	echo "$(date '+%d.%m.%Y %H:%M:%S') ytbest $BGW $* (фоном)"
	case "$BGW" in
		check) trap 'echo "state=stopped kind=check" > "$STATUS"; exit 1' INT TERM HUP
		check_begin=$(date +%s)
		do_check "$@" ;;
		apply) trap '[ -f "$RUN/apply.inserted" ] && echo "Прервано после записи. Прежняя стратегия: ytbest undo ${BK##*/}"; echo "state=stopped kind=apply" > "$STATUS"; exit 1' INT TERM HUP; do_apply -y "$@" ;;
		undo) trap 'echo "state=stopped kind=undo" > "$STATUS"; exit 1' INT TERM HUP; do_undo "$@" ;;
		nodes) trap 'pkill -f "[y]tsniff" 2>/dev/null; echo "state=stopped kind=nodes" > "$STATUS"; exit 1' INT TERM HUP; do_nodes "$@" ;;
		fix) do_fix "$@" ;;
		blocktest) do_blocktest "$@" ;;
		*) echo "Неизвестная фоновая задача: $BGW"; false ;;
	esac
	RC=$?
	case "$BGW" in
		check)
			check_elapsed=$(($(date +%s) - check_begin))
			[ "$check_elapsed" -ge 0 ] || check_elapsed=0
			echo "state=done kind=check rc=$RC check_elapsed_sec=$check_elapsed" > "$STATUS"
			echo "$(date '+%H:%M:%S') готово (код $RC)" ;;
		fix|blocktest) if [ $RC != 0 ]; then echo "state=failed kind=$BGW rc=$RC" > "$STATUS"; cat "$RUN/job.log" >> "$RUN/run.log" 2>/dev/null; fi ;;
		*) echo "state=done kind=$BGW rc=$RC" > "$STATUS"; echo "$(date '+%H:%M:%S') готово (код $RC)" ;;
	esac
	return $RC
}

# ---------------------------------------------------------------- 1.4: помощник в оперативной памяти
# Пакет ytbest-helper необязателен. Без него при первой нужде помощник скачивается с GitHub (выпуск v$VER)
# в $RUN/helper (/tmp — оперативная память, после перезагрузки пусто), сверяется с суммой из пакета
# ($SHARE/helpers.sha256) и запускается оттуда. Перед скачиванием — проверка свободной памяти.
HSUM=${YTB_HSUM:-$SHARE/helpers.sha256}
MEMINFO=${YTB_MEMINFO:-/proc/meminfo}
H_NEED_MEM=40960   # КБ свободной памяти (MemAvailable), чтобы скачать и запускать помощника
H_NEED_TMP=12288   # КБ свободного места в /tmp под файл и распаковку
helper_goarch() {
	A=$(sed -n "s/^DISTRIB_ARCH='\{0,1\}\([^']*\)'\{0,1\}$/\1/p" "${YTB_RELEASE:-/etc/openwrt_release}" 2>/dev/null | head -1)
	case "$A" in
		aarch64*) echo arm64 ;; arm_cortex-a[5789]*|arm_cortex-a1[2-7]*) echo arm ;;
		mipsel*) echo mipsle ;; x86_64) echo amd64 ;; *) return 1 ;;
	esac
}
mem_avail() { awk '/^MemAvailable:/ { print $2; f = 1 } END { if (!f) print 0 }' "$MEMINFO" 2>/dev/null; }
tmp_avail() { df -k "$RUN" 2>/dev/null | awk 'NR == 2 { print $4 }'; }
helper_links() { ln -sf ytbest-helper "$HRAM/utlscurl"; ln -sf ytbest-helper "$HRAM/ytsniff"; }
helper_fetch() {
	# $1 URL $2 файл. YTB_HELPER_SRC — каталог с готовыми файлами (тесты)
	if [ -n "$YTB_HELPER_SRC" ]; then cp "$YTB_HELPER_SRC/${1##*/}" "$2" 2>/dev/null; return; fi
	if command -v curl >/dev/null 2>&1 && [ "$(readlink -f "$(command -v curl)")" != "$(readlink -f "$UTLS")" ]; then
		curl -fsSL --connect-timeout 15 --max-time 120 -o "$2" "$1"
	elif command -v uclient-fetch >/dev/null 2>&1; then uclient-fetch -q -T 60 -O "$2" "$1"
	else wget -q -T 60 -O "$2" "$1"; fi
}
helper_ensure() {
	# 0 — помощник готов (на флеше или в памяти); иначе сообщение и 1
	[ "$HMODE" = ram ] || return 0
	H=$HRAM/ytbest-helper
	GA=$(helper_goarch) || { echo "Помощник: для архитектуры '$(sed -n "s/^DISTRIB_ARCH=//p" "${YTB_RELEASE:-/etc/openwrt_release}" 2>/dev/null | tr -d "'")' сборки нет — поставьте пакет ytbest-helper, если он есть для вашего роутера."; return 1; }
	WANT=$(awk -v f="ytbest-helper-$GA" '$2 == f || $2 == "*" f { print $1; exit }' "$HSUM" 2>/dev/null)
	[ -n "$WANT" ] || { echo "Помощник: нет контрольной суммы ($HSUM) — переустановите пакет ytbest или поставьте ytbest-helper."; return 1; }
	if [ -x "$H" ] && [ "$(sha256sum "$H" 2>/dev/null | cut -d' ' -f1)" = "$WANT" ]; then helper_links; return 0; fi
	MA=$(mem_avail); TA=$(tmp_avail)
	case "$MA" in ''|*[!0-9]*) MA=0 ;; esac; case "$TA" in ''|*[!0-9]*) TA=0 ;; esac
	if [ "$MA" -lt "$H_NEED_MEM" ]; then
		echo "Помощник: мало свободной памяти — $((MA / 1024)) МБ, нужно не меньше $((H_NEED_MEM / 1024)) МБ. Закройте лишнее или поставьте пакет ytbest-helper (на флеш)."
		return 1
	fi
	[ "$TA" -ge "$H_NEED_TMP" ] || { echo "Помощник: в /tmp свободно $((TA / 1024)) МБ, нужно $((H_NEED_TMP / 1024)) МБ."; return 1; }
	URL="${C_HURL:-https://github.com/pDDsh/ytbest/releases/download/v$HELPER_RELEASE}/ytbest-helper-$GA.gz"
	mkdir -p "$HRAM" && chmod 700 "$HRAM"
	rm -f "$H" "$HRAM/.dl" "$HRAM/.dl.gz"
	echo "Помощника нет на флеше — скачиваю в оперативную память (~2 МБ; свободно $((MA / 1024)) МБ): $URL"
	if ! helper_fetch "$URL" "$HRAM/.dl.gz" || [ ! -s "$HRAM/.dl.gz" ]; then
		rm -f "$HRAM/.dl.gz"
		HH=${URL#*://}; HH=${HH%%/*}; HIP=$(resolve4 "$HH")
		echo "Помощник: скачать не удалось ($HH${HIP:+ → $HIP})."
		case "$HIP" in 198.1[89].*)
			echo "  $HH ведёт на подменный адрес прокси (ZeroBlock/sing-box fake-IP): трафик самого роутера туда не проходит." ;;
		esac
		echo "  Скачайте на ПК ytbest-helper_${HELPER_VER}-r1_<архитектура>.ipk со страницы https://github.com/pDDsh/ytbest/releases/tag/v$HELPER_RELEASE,"
		echo "  перенесите на роутер (scp -O файл root@192.168.1.1:/tmp/) и поставьте: opkg install /tmp/ytbest-helper_*.ipk"
		echo "  Либо укажите свой адрес: uci set ytbest.main.helper_url='https://…/каталог'; uci commit ytbest"
		return 1
	fi
	gunzip -c "$HRAM/.dl.gz" > "$HRAM/.dl" 2>/dev/null; rm -f "$HRAM/.dl.gz"
	GOT=$(sha256sum "$HRAM/.dl" 2>/dev/null | cut -d' ' -f1)
	if [ "$GOT" != "$WANT" ]; then
		rm -f "$HRAM/.dl"; echo "Помощник: контрольная сумма НЕ совпала — файл удалён, запускать его нельзя."; return 1
	fi
	chmod 755 "$HRAM/.dl" && mv "$HRAM/.dl" "$H" && helper_links
	echo "Помощник в памяти: $H ($(($(wc -c < "$H") / 1024)) КБ). После перезагрузки скачается снова; освободить сейчас: ytbest helper clean"
	return 0
}
do_helper() {
	case "$1" in
		clean)
			if [ "$HMODE" != ram ]; then echo "Помощник стоит пакетом на флеше ($LIBEXEC) — в памяти его нет."; return 0; fi
			alive && { echo "Идёт задача ytbest ($(lock_what)) — дождитесь окончания."; return 1; }
			first_alive && { echo "Идёт первый запуск — дождитесь окончания."; return 1; }
			S=0; [ -f "$HRAM/ytbest-helper" ] && S=$(($(wc -c < "$HRAM/ytbest-helper") / 1024))
			rm -f "$HRAM/ytbest-helper" "$HRAM/utlscurl" "$HRAM/ytsniff" "$HRAM/.dl" "$HRAM/.dl.gz"
			echo "Помощник удалён из памяти (освобождено ~$S КБ). Скачается снова при следующей проверке или подборе." ;;
		get) helper_ensure ;;
		''|status)
			if [ "$HMODE" != ram ]; then echo "Помощник: пакет ytbest-helper на флеше ($LIBEXEC)"
			elif [ -x "$HRAM/ytbest-helper" ]; then echo "Помощник: в оперативной памяти ($HRAM, $(($(wc -c < "$HRAM/ytbest-helper") / 1024)) КБ)"
			else echo "Помощник: не скачан (скачается в память при первой проверке или подборе)"; fi
			echo "Свободно памяти: $(($(mem_avail) / 1024)) МБ (нужно для скачивания: $((H_NEED_MEM / 1024)) МБ)" ;;
		*) echo "ytbest helper [status|get|clean]"; return 1 ;;
	esac
}

# ---------------------------------------------------------------- 1.4: первый запуск — с нуля, два шага
# Шаг 1: подбор для сайта www.youtube.com (+ сохранённые узлы), вставка блока. Шаг 2: прослушка узлов видео,
# подбор под них, вставка, эталон check. Ведущий процесс (_first) замок не держит: каждый шаг берёт его сам.
FIRSTF=$RUN/first.state
first_pid() { cat "$RUN/first.pid" 2>/dev/null; }
first_alive() { is_ytb_pid "$(first_pid)"; }
first_put() {
	# $1 шаг (1|2 идёт, 9 конец), $2 итог (run|ok|fail|stop), дальше — текст
	FST=$1; FRS=$2; shift 2
	echo "step=$FST result=$FRS started=${FS0:-0} msg=$*" > "$FIRSTF"
	echo "$(date '+%H:%M:%S') $*" >> "$RUN/first.log"
}
first_get() { head -1 "$FIRSTF" 2>/dev/null | sed 's/ msg=.*//' | tr ' ' '\n' | sed -n "s/^$1=//p" | head -1; }
first_msg() { sed -n '1s/.* msg=//p' "$FIRSTF" 2>/dev/null; }
first_wait() {
	# ждать конца задачи шага: замок свободен и статус не «идёт»; процесс пропал при «идёт» > 30 с — авария
	k=0; gone=0
	while [ $k -lt 5400 ]; do
		sleep 3; k=$((k + 3))
		if alive; then gone=0; continue; fi
		grep -q '^state=\(running\|starting\|analyzing\)' "$STATUS" 2>/dev/null || return 0
		gone=$((gone + 3)); [ $gone -ge 30 ] && return 1
	done
	return 1
}
first_block_new() { [ "$(mtime "$BASE/last_block.txt")" -gt "$1" ] && [ -s "$BASE/last_block.txt" ]; }
do_first() {
	BGF=0; FT=""
	while [ $# -gt 0 ]; do
		case "$1" in
			-b) BGF=1; shift ;;
			-t) FT=$2; shift 2 ;;
			*) echo "Неизвестный ключ: $1 (ytbest first [-t сек] [-b])"; return 1 ;;
		esac
	done
	[ -z "$FT" ] || num_in "$FT" 30 900 || { echo "Время (-t) — число секунд 30..900"; return 1; }
	[ -f "$BC" ] || { echo "Не найден blockcheck2 ($BC) — установлен ли Zapret2?"; return 1; }
	helper_ensure || return 1
	[ -x "$UTLS" ] || { echo "Нет $UTLS — подбор работает только с отпечатком браузера."; return 1; }
	[ -f "$CONF" ] || { echo "Нет $CONF — установлен ли Zapret2?"; return 1; }
	if ! conf_awk list 2>/dev/null | grep -q '	1$'; then
		echo "В Zapret2 нет ни одной стратегии со списком (hostlist) '$HL' — ytbest не знает, куда вписать блок."
		echo "Создайте в LuCI Zapret2 стратегию для YouTube: порт 443, TCP, TLS, hostlist $HL, скрипт — любой."
		echo "Если список YouTube у вас называется иначе: uci set ytbest.main.hostlist=ИМЯ; uci commit ytbest"
		return 1
	fi
	first_alive && { echo "Первый запуск уже идёт: $(first_msg). Ход: ytbest status"; return 1; }
	alive && { busy_msg; return 1; }
	if W=$(busy_other); then echo "Сейчас нельзя: $W."; return 1; fi
	: > "$RUN/first.log"; rm -f "$FIRSTF"
	setsid /bin/sh "$SELF" _first ${FT:+-t "$FT"} >> "$RUN/first.log" 2>&1 < /dev/null &
	k=0; while [ $k -lt 30 ] && ! first_alive; do sleep 0.1 2>/dev/null || sleep 1; k=$((k + 1)); done
	echo "Первый запуск: 2 шага, ~40 мин. Zapret2 почти всё это время ВЫКЛЮЧЕН (YouTube и Discord не работают)."
	echo "  Шаг 1 (~15 мин): подбор для сайта www.youtube.com, вставка блока в Zapret2."
	echo "  Шаг 2: когда ytbest попросит, ВКЛЮЧИТЕ ВИДЕО YouTube на ПК или телефоне на 2 минуты —"
	echo "         он запомнит узлы видео и подберёт блок под них (~20 мин)."
	if [ $BGF = 1 ]; then echo "Запущено фоном. Ход: ytbest status"; return 0; fi
	echo "Терминал можно закрыть — подбор продолжится (ход: ytbest status). Ctrl+C — перестать следить."
	echo
	trap 'echo; echo "Слежу больше не буду — первый запуск идёт дальше. Ход: ytbest status   Остановить: ytbest stop"; exit 0' INT
	LAST=""; n=0
	while :; do
		M=$(first_msg)
		[ -n "$M" ] && [ "$M" != "$LAST" ] && { echo "$(date '+%H:%M:%S') $M"; LAST=$M; }
		first_alive || break
		# раз в минуту — прогресс подбора
		n=$((n + 1)); if [ $((n % 20)) = 0 ] && st_parse && [ "$state" = running ] && [ "${total:-0}" -gt 0 ]; then
			echo "         $((cnt * 100 / total)) % ($cnt из ~$total), $(phase_text "$mode") $node"; fi
		sleep 3
	done
	trap - INT
	[ "$(first_get result)" = ok ]
}
do_firstrun() {
	FT=""; FTA=""; [ "$1" = -t ] && num_in "$2" 30 900 && { FT=$2; FTA="-t $2"; }
	echo $$ > "$RUN/first.pid"; FS0=$(date +%s)
	trap 'rm -f "$RUN/first.pid"' EXIT
	trap 'first_put 9 stop "Первый запуск остановлен."; exit 1' INT TERM HUP
	echo "$(date '+%d.%m.%Y %H:%M:%S') ytbest first"
	A1=0; A2=0
	# --- шаг 1: сайт
	first_put 1 run "Шаг 1 из 2: подбор для сайта www.youtube.com (~15 мин, Zapret2 выключен)."
	B0=$(mtime "$BASE/last_block.txt")
	YTB_FIRST=1 /bin/sh "$SELF" fix -s || { first_put 9 fail "Шаг 1 не запустился — причина выше (ytbest status)."; return 1; }
	first_wait || { first_put 9 fail "Шаг 1 оборвался — ytbest status, ytbest report partial."; return 1; }
	st_parse; [ "$state" = done ] || { first_put 9 fail "Шаг 1 не закончился ($state) — ytbest status."; return 1; }
	if first_block_new "$B0"; then
		first_put 1 run "Шаг 1 из 2: вставляю блок в Zapret2 и проверяю (~2 мин)."
		/bin/sh "$SELF" apply -y && A1=1
		[ $A1 = 1 ] || first_put 1 run "Шаг 1: блок не вставлен (стало хуже или ошибка) — продолжаю со старым конфигом."
	else
		first_put 1 run "Шаг 1: отдельный блок для сайта не нужен (www.youtube.com открывается без обхода)."
	fi
	pgrep nfqws2 >/dev/null 2>&1 || "$ZINIT" start >/dev/null 2>&1
	# --- шаг 2: узлы видео
	sleep 2
	first_put 2 run "Шаг 2 из 2: ВКЛЮЧИТЕ СЕЙЧАС ВИДЕО YouTube на ПК или телефоне — слушаю узлы видео ${FT:-$C_SNSEC} с."
	B1=$(mtime "$BASE/last_block.txt")
	YTB_FIRST=2 /bin/sh "$SELF" fix $FTA || { first_put 9 fail "Шаг 2 не запустился — причина выше (ytbest status)."; return 1; }
	first_put 2 run "Шаг 2 из 2: подбор под узлы видео (~20 мин, Zapret2 выключен)."
	first_wait || { first_put 9 fail "Шаг 2 оборвался — ytbest status, ytbest report partial."; return 1; }
	st_parse; [ "$state" = done ] || { first_put 9 fail "Шаг 2 не закончился ($state) — ytbest status."; return 1; }
	if first_block_new "$B1"; then
		first_put 2 run "Шаг 2 из 2: вставляю блок в Zapret2 и проверяю (~2 мин)."
		/bin/sh "$SELF" apply -y && A2=1
	fi
	pgrep nfqws2 >/dev/null 2>&1 || "$ZINIT" start >/dev/null 2>&1
	if [ $A1 = 1 ] || [ $A2 = 1 ]; then
		first_put 2 run "Запоминаю эталон «всё работает» (ytbest check --save, ~1 мин)."
		sleep 3; /bin/sh "$SELF" check --save >/dev/null 2>&1
		first_put 9 ok "Готово: новая стратегия включена в Zapret2. Проверьте видео; если хуже, чем было: ytbest undo."
	elif first_block_new "$B0"; then
		first_put 9 fail "Блок подобран, но не вставлен (при вставке стало хуже). Отчёт: ytbest report"
		return 1
	else
		first_put 9 ok "Готово: менять ничего не понадобилось — опорные стратегии проходят везде. Отчёт: ytbest report"
	fi
	return 0
}
first_stop() {
	first_alive || return 0
	FP=$(first_pid); kill "$FP" 2>/dev/null
	i=0; while [ $i -lt 5 ] && is_ytb_pid "$FP"; do sleep 1; i=$((i + 1)); done
	is_ytb_pid "$FP" && kill -9 "$FP" 2>/dev/null
	rm -f "$RUN/first.pid"
	FS0=$(first_get started); first_put 9 stop "Первый запуск остановлен."
	echo "Первый запуск остановлен."
}

# ---------------------------------------------------------------- 1.4: явное восстановление, текущий блок, перенос, очистка
do_recover() {
	if [ -f "$FLAG" ] || [ -f "$FLAG.busy" ]; then
		alive && { echo "Задача ytbest ещё идёт ($(lock_what)) — остановить: ytbest stop"; return 1; }
		recover
	else echo "Флага «Zapret2 выключен ytbest'ом» нет — восстанавливать нечего."; fi
	if [ "$1" = --start ] && ! pgrep nfqws2 >/dev/null 2>&1 && ! alive; then
		echo "Zapret2 не работает — запускаю: $ZINIT start"; "$ZINIT" start >/dev/null 2>&1; sleep 2
		pgrep nfqws2 >/dev/null 2>&1 && echo "Zapret2 работает." || { echo "Zapret2 НЕ запустился: logread | grep -i zapret"; return 1; }
	fi
	return 0
}
do_current() {
	# включённая YouTube-секция и её блок: строка «#section=ИМЯ», затем строки блока
	[ -f "$CONF" ] || { echo "#section="; return 1; }
	CURN=$(conf_awk list 2>/dev/null | awk -F'\t' '$2 == 1 && $3 == 1 { print $1; exit }')
	echo "#section=$CURN"
	[ -n "$CURN" ] && conf_awk script "$CURN" 2>/dev/null | tr -d '\r' | grep -v '^[[:space:]]*$'
	return 0
}
MIGF="candidates.wide.txt nodes.txt nodes.prev.txt nodes.class check.base check.last apply.state apply.after last_report.txt last_block.txt last_blocktest.txt partial_block.txt recover.log candidates.txt candidates.extra.txt"
do_migrate() {
	# первая установка пакета: данные 1.3 из /root/ytbest -> /etc/ytbest, ничего не перезаписывая
	[ "$PKG" = 1 ] || { echo "Перенос нужен только для установки пакетом."; return 0; }
	O=${OLDBASE:?}
	[ -d "$O" ] && [ "$O" != "$BASE" ] || return 0
	[ -f "$O/MOVED" ] && { echo "Данные из $O уже перенесены ($(head -1 "$O/MOVED"))."; return 0; }
	mkdir -p "$BASE/backup" && chmod 700 "$BASE" "$BASE/backup"
	TS=$(date +%Y%m%d-%H%M%S); MB="$BASE/backup/migrate-$TS"; NC=0; NK=0
	for f in $MIGF; do
		[ -f "$O/$f" ] || continue
		case "$f" in candidates*) cmp -s "$O/$f" "$SHARE/$f" && continue ;; esac   # такой же, как в пакете
		if [ -e "$BASE/$f" ]; then
			cmp -s "$O/$f" "$BASE/$f" && continue
			mkdir -p "$MB"; cp -p "$O/$f" "$MB/$f"; NK=$((NK + 1))   # в /etc/ytbest уже свой — старый в migrate-…
		else cp -p "$O/$f" "$BASE/$f" && NC=$((NC + 1)); fi
	done
	for b in "$O"/backup/zapret2.*; do
		[ -f "$b" ] || continue
		n=${b##*/}; echo "$n" | grep -qE "$BK_RE" || continue
		[ -e "$BASE/backup/$n" ] || { cp -p "$b" "$BASE/backup/$n" && NC=$((NC + 1)); }
	done
	for d in partial partial.prev; do [ -d "$O/$d" ] && [ ! -e "$BASE/$d" ] && cp -rp "$O/$d" "$BASE/$d" && NC=$((NC + 1)); done
	# apply.state 1.2/1.3 указывает на копию в /root/ytbest/backup — переписываем на новое место
	if [ -f "$BASE/apply.state" ]; then
		sed -e "s#^BK='\{0,1\}$O/backup/#BK=$BASE/backup/#" -e "/^BK=/s/'\$//" "$BASE/apply.state" > "$BASE/apply.state.tmp" && mv -f "$BASE/apply.state.tmp" "$BASE/apply.state"
	fi
	[ -f "$CONF" ] && backup_now migrate >/dev/null
	find "$BASE" -type f -exec chmod 600 {} + 2>/dev/null; find "$BASE" -type d -exec chmod 700 {} + 2>/dev/null
	{ echo "$(date '+%d.%m.%Y %H:%M') данные перенесены в $BASE (ytbest $VER, пакет)"
	  echo "Скрипт и бинарники здесь больше не нужны. Удалить их (освободит ~8 МБ флеша): ytbest cleanup-old"; } > "$O/MOVED"
	echo "ytbest: перенесено из $O в $BASE: $NC; уже были (старые сохранены в ${MB##*/}): $NK"
}
do_cleanup_old() {
	[ "$PKG" = 1 ] || { echo "cleanup-old — только для установки пакетом (сейчас работает ручная установка из $BASE)."; return 1; }
	O=${OLDBASE:?}
	case "$O" in /|/root|/etc|/usr|"$BASE") echo "Недопустимый каталог: $O"; return 1 ;; esac
	[ -d "$O" ] || { echo "$O нет — чистить нечего."; return 0; }
	[ -f "$O/MOVED" ] || { echo "Данные из $O ещё не перенесены (нет $O/MOVED) — сначала: ytbest _migrate"; return 1; }
	K=$(du -sk "$O" 2>/dev/null | cut -f1)
	if [ "$1" = --all ]; then rm -rf "${O:?}"; echo "Удалён $O целиком (было ~${K:-?} КБ)."; return 0; fi
	rm -f "${O:?}/ytbest.sh" "${O:?}/utlscurl" "${O:?}/ytsniff"
	K2=$(du -sk "$O" 2>/dev/null | cut -f1)
	echo "Удалены старые скрипт и бинарники из $O: освобождено ~$(( ${K:-0} - ${K2:-0} )) КБ. Данные 1.3 там остались (копия уже в $BASE); удалить всё: ytbest cleanup-old --all"
}
do_prerm() {
	# перед обновлением/удалением пакета: остановить задачу и вернуть Zapret2
	if alive; then
		W=$(lock_what)
		case "$W" in apply|undo|check|nodes)
			echo "ytbest: идёт $W — жду до 60 с..."
			i=0; while [ $i -lt 60 ] && alive; do sleep 1; i=$((i + 1)); done ;;
		esac
	fi
	if alive; then
		echo "ytbest: останавливаю $(lock_what) перед обновлением/удалением (проверенное останется в partial/)."
		SP=$(lock_pid); kill "$SP" 2>/dev/null
		i=0; while [ $i -lt 60 ] && is_ytb_pid "$SP"; do sleep 1; i=$((i + 1)); done
		if is_ytb_pid "$SP"; then
			kill -9 "$SP" 2>/dev/null; OB=$(own_bc_pids); [ -n "$OB" ] && kill -9 $OB 2>/dev/null
			echo "$(date '+%d.%m.%Y %H:%M:%S') prerm: задача не остановилась за 60 с — kill -9" >> "$BASE/recover.log"
		fi
		pkill -f '[y]tsniff' 2>/dev/null
		alive || rm -rf "$LOCKD"
	fi
	if [ -f "$FLAG" ] || [ -f "$FLAG.busy" ]; then
		[ -f "$FLAG.busy" ] && [ ! -f "$FLAG" ] && mv "$FLAG.busy" "$FLAG"
		pgrep -f '[b]lockcheck2.sh' >/dev/null 2>&1 || busy_other >/dev/null || pkill -f '[e]xit_guard' 2>/dev/null
		nft list tables 2>/dev/null | grep -q 'inet zapret$' && nft delete table inet zapret 2>/dev/null
		restore_zapret
		echo "$(date '+%d.%m.%Y %H:%M:%S') prerm: Zapret2 запущен обратно" >> "$BASE/recover.log"
	fi
	case "$(head -1 "$STATUS" 2>/dev/null)" in state=running*|state=starting*|state=analyzing*) echo "state=stopped" > "$STATUS" ;; esac
	return 0
}

# любая команда сначала чинит последствия аварийно оборванного подбора (1.3, P0.3)
case "$1" in _first|_run|_fix|_blk|_bg|_recover|_conf|_analyze|_prerm|_migrate|_cron|recover) ;; *) recover ;; esac

# -b (1.4): check/apply/undo/nodes/fix/blocktest — запустить фоном и сразу вернуться
case "$1" in check|apply|undo|nodes|fix|blocktest)
	case " $* " in *" -b "*)
		W=$1; shift; A=""
		for x in "$@"; do [ "$x" = -b ] || A="$A $x"; done
		for x in $A; do case "$x" in *[!A-Za-z0-9_./=-]*) echo "Недопустимый аргумент: $x"; exit 1 ;; esac; done
		bg_start "$W" $A; exit $? ;;
	esac ;;
esac

case "$1" in
	start) shift; do_start "$@" ;;
	_run) shift; do_run "$@" ;;
	_analyze) shift; analyze "$@"; cat "$RUN/report.txt" ;;
	_fix) shift; do_fixrun "$@" ;;
	_blk) shift; do_blkrun "$@" ;;
	_recover) recover q ;;
	_bg) shift; do_bg "$@" ;;
	_cron) shift; do_cron "$@" ;;
	_migrate) do_migrate ;;
	_prerm) do_prerm ;;
	recover) shift; do_recover "$@" ;;
	current) do_current ;;
	iphone) do_iphone ;;
	backups) do_backups ;;
	cleanup-old) shift; do_cleanup_old "$@" ;;
	version|--version) echo "ytbest $VER" ;;
	check) shift
		case " $* " in *" --save "*) take_lock check || { busy_msg; exit 1; }; trap 'release_lock' EXIT; trap 'exit 1' INT TERM HUP ;; esac
		do_check "$@" ;;
	fix) shift; do_fix "$@" ;;
	first) shift; do_first "$@" ;;
	helper) shift; do_helper "$@" ;;
	_first) shift; do_firstrun "$@" ;;
	apply) shift; take_lock apply || { busy_msg; exit 1; }; trap 'release_lock' EXIT
		trap '[ -f "$RUN/apply.inserted" ] && echo "Прервано после записи. Прежняя стратегия: ytbest undo ${BK##*/}"; exit 1' INT TERM HUP
		do_apply "$@" ;;
	undo) shift; take_lock undo || { busy_msg; exit 1; }; trap 'release_lock' EXIT; trap 'exit 1' INT TERM HUP; do_undo "$@" ;;
	blocktest) shift; do_blocktest "$@" ;;
	watchdog) shift; do_watchdog "$@" ;;
	_conf) shift; conf_awk "$@" ;;
	status) shift; do_status "$@" ;;
	stop) do_stop ;;
	selftest) do_selftest ;;
	nodes) shift; do_nodes "$@" ;;
	auto) shift
		SEC=180
		case "$1" in ''|-*) ;; *) SEC=$1; shift ;; esac
		do_nodes "$SEC" || exit 1
		echo
		do_start "$@" ;;
	report) case "$2" in partial) partial_report "$PART" ;; partial.prev) partial_report "$PART.prev" ;;
		blk|blocktest) cat "$BASE/last_blocktest.txt" 2>/dev/null || echo "Проверки блока целиком ещё не было (ytbest blocktest)." ;;
		*) cat "$BASE/last_report.txt" 2>/dev/null || echo "Отчёта ещё нет." ;; esac ;;
	block) cat "$BASE/last_block.txt" 2>/dev/null || echo "Блока ещё нет." ;;
	*) usage ;;
esac
