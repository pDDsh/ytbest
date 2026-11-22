#!/bin/sh
# 1.4 cases (package layout, uci settings, background jobs, JSON status, migration, prerm):
#   sh tests/mock/edge14.sh   (from repo root; needs busybox). Prints PASS/FAIL per case.
. tests/mock/env.sh
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "PASS $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL $1"; [ -n "$2" ] && echo "$2" | sed 's/^/     /' | head -15; }
export YTB_CRONTAB=$YTB_RUN/crontab YTB_CRONINIT=/nonexistent
reset() {
	pkill -f '[y]tbest.sh _' 2>/dev/null; sleep 0.3
	cp "$YTB_T/zapret2.orig" "$YTB_T/zapret2"; rm -rf "$YTB_T/run"/* "$YTB_T/run"/.[!.]* "$YTB_BASE"/backup "$YTB_BASE"/apply.* "$YTB_BASE"/check.* "$YTB_BASE"/recover.log "$YTB_BASE"/last_* "$YTB_BASE"/partial* "$YTB_BASE"/counts.tsv "$YTB_BASE"/nodes.class
	rm -f "$YTB_T/hardrate" "$YTB_T/okrate" "$YTB_T/failstart" "$YTB_T/init.log"
	printf 'rr1---sn-soft1.googlevideo.com\nrr1---sn-ixh7yn7e.googlevideo.com\n' > "$YTB_BASE/nodes.txt"
	cp candidates.txt candidates.extra.txt candidates.wide.txt "$YTB_BASE/"
	pgrep -x nfqws2 >/dev/null || "$YTB_INIT" start; sleep 0.5
}
wait_done() { i=0; while [ $i -lt 240 ]; do grep -q '^state=\(done\|stopped\|failed\)' "$YTB_RUN/status" 2>/dev/null && [ ! -d "$YTB_RUN/lock.d" ] && { sleep 1; return 0; }; sleep 1; i=$((i + 1)); done; return 1; }
run() { busybox sh "$S" "$@"; }
J() { python3 -c 'import json,sys; d=json.load(sys.stdin); print(d[sys.argv[1]])' "$1" 2>/dev/null; }   # json field (test only)

busybox sh -n "$S" && ok "syntax" || bad "syntax"

# 1. status --json is valid JSON with the fields LuCI reads
reset
O=$(run status --json)
echo "$O" | python3 -c 'import json,sys; d=json.load(sys.stdin); need="version state running zapret_running zapret_stopped_by_ytbest busy_other partial watchdog has_base last_check_verdict blocktest_verdict until backups".split(); sys.exit(0 if all(k in d for k in need) else 1)' \
	&& [ "$(echo "$O" | wc -l)" = 1 ] && ok "status --json: valid, one line, fields present" || bad "status --json" "$O"
[ "$(echo "$O" | J zapret_running)" = True ] && [ "$(echo "$O" | J state)" = none ] && ok "status --json: idle state" || bad "status idle" "$O"
# hostile status content stays valid JSON
printf 'state=running node=a"b\\c kind=fix\n' > "$YTB_RUN/status"
run status --json | python3 -c 'import json,sys; json.load(sys.stdin)' && ok "status --json: escaped values" || bad "status escape" "$(run status --json)"

# 2. settings from /etc/config/ytbest (uci file, read by awk)
reset
export YTB_YCONF=$YTB_RUN/ytbest.conf
cat > "$YTB_YCONF" <<'EOF'
config ytbest 'main'
	option check_attempts '4'
	option weak_threshold "25"
	option sniff_ifaces 'br-lan wg0'
	option hostlist 'list_hosts_youtube'
	option img_url 'https://example.com/x.jpg;rm'
config schedule 'check'
	option enabled '1'
	option cron '0 5 * * 1'
EOF
O=$(run check); echo "$O" | grep -q 'Проверка при работающем Zapret2: 4 соединений' && ok "uci: check_attempts used" || bad "uci: check_attempts" "$O"
O=$(run _cron); grep -q '^0 5 \* \* 1 /bin/sh .* check -b .*# ytbest-check$' "$YTB_CRONTAB" && grep -q '# ytbest-watchdog$' "$YTB_CRONTAB" && ok "_cron: watchdog + schedule lines" || bad "_cron" "$O
$(cat "$YTB_CRONTAB")"
sed -i "s/option enabled '1'/option enabled '0'/" "$YTB_YCONF"; echo '1 1 * * * other' >> "$YTB_CRONTAB"
run _cron >/dev/null; ! grep -q 'ytbest-check' "$YTB_CRONTAB" && grep -q other "$YTB_CRONTAB" && ok "_cron: schedule off, others kept" || bad "_cron off" "$(cat "$YTB_CRONTAB")"
run _cron off >/dev/null; ! grep -q ytbest "$YTB_CRONTAB" && ok "_cron off: both lines removed" || bad "_cron off all" "$(cat "$YTB_CRONTAB")"
sed -i "s/'4'/'abc'/" "$YTB_YCONF"
O=$(run check -q); [ -n "$O" ] && grep -q '^.* site=' "$YTB_BASE/check.last" && ok "uci: bad value falls back to default" || bad "uci: bad value" "$O"
unset YTB_YCONF

# 3. check writes verdict+format into check.last, history in check.hist; unknown format refused
reset
run check -n 3 >/dev/null; run check -n 3 >/dev/null
head -1 "$YTB_BASE/check.last" | grep -qE ' v=[a-z]+ fmt=2$' && ok "check.last: verdict and fmt in header" || bad "check.last header" "$(head -1 "$YTB_BASE/check.last")"
[ "$(head -1 "$YTB_BASE/check.hist")" = '#ytbest-format=2' ] && [ "$(grep -vc '^#' "$YTB_BASE/check.hist")" = 2 ] && ok "check.hist: 2 entries" || bad "check.hist" "$(cat "$YTB_BASE/check.hist")"
i=0; while [ $i -lt 22 ]; do printf '1\t01.01.2026 00:00\t100\t50\tok\n' >> "$YTB_BASE/check.hist"; i=$((i + 1)); done
run check -n 3 >/dev/null; [ "$(grep -vc '^#' "$YTB_BASE/check.hist")" = 20 ] && ok "check.hist: capped at 20" || bad "check.hist cap" "$(wc -l < "$YTB_BASE/check.hist")"
run check -n 3 --save >/dev/null; sed -i '1s/fmt=2/fmt=9/' "$YTB_BASE/check.base"
O=$(run check -n 3); echo "$O" | grep -q 'не понимаю формат' && ok "check.base: newer format not compared" || bad "check.base fmt" "$O"

# 4. background check: returns at once, status running -> done, lock released, output in run.log
reset
T0=$(date +%s); O=$(run check -b -n 5 --save); T1=$(date +%s)
[ $((T1 - T0)) -le 3 ] && echo "$O" | grep -q 'Запущено фоном' && ok "check -b: returns immediately" || bad "check -b start" "$O"
O2=$(run check -b -n 5); echo "$O2" | grep -q 'уже занят' && ok "check -b: second start refused (lock)" || bad "check -b second" "$O2"
[ "$(run status --json | J state)" = running ] && [ "$(run status --json | J kind)" = check ] && ok "check -b: json running kind=check" || bad "check -b running" "$(run status --json)"
wait_done; grep -q '^state=done kind=check rc=0' "$YTB_RUN/status" && grep -q 'Записано как эталон' "$YTB_RUN/run.log" && [ -s "$YTB_BASE/check.base" ] && ok "check -b --save: done, baseline saved, lock released" || bad "check -b done" "$(cat "$YTB_RUN/status"; cat "$YTB_RUN/run.log")"
O=$(run check -b -n '5;id'); echo "$O" | grep -q 'Недопустимый аргумент' && ok "-b: argument filter" || bad "-b filter" "$O"

# 5. apply -b (always -y), backups with reason, undo by name, undo -y on conflict
reset; echo 100 > "$YTB_T/hardrate"   # deterministic before/after (random 40 % could trigger the auto-rollback)
O=$(run apply -b "$YTB_T/block.txt"); wait_done
grep -q "^config strategy 'ytbest_" "$YTB_T/zapret2" && grep -q '^state=done kind=apply rc=0' "$YTB_RUN/status" && ok "apply -b: block inserted" || bad "apply -b" "$(cat "$YTB_RUN/run.log")"
[ -s "$YTB_BASE/apply.pre" ] && [ -s "$YTB_BASE/apply.post" ] && ok "apply: before/after measurements kept" || bad "apply pre/post"
grep -q '^FMT=2$' "$YTB_BASE/apply.state" && ok "apply.state: FMT=2" || bad "apply.state fmt" "$(cat "$YTB_BASE/apply.state")"
B=$(run backups); echo "$B" | head -1 | grep -qE '^zapret2\.[0-9]{8}-[0-9]{6}\.apply	[0-9]{2}\.[0-9]{2}\.[0-9]{4} [0-9]{2}:[0-9]{2}	apply$' && ok "backups: name, date, reason" || bad "backups" "$B"
echo "# changed in LuCI" >> "$YTB_T/zapret2"
O=$(run undo </dev/null); echo "$O" | grep -q 'Отменено' && grep -q "config strategy 'ytbest_" "$YTB_T/zapret2" && ok "undo: conflict asks (no tty -> cancelled)" || bad "undo conflict" "$O"
O=$(run undo -b -y); wait_done; ! grep -q "config strategy 'ytbest_" "$YTB_T/zapret2" && grep -q 'Откатил' "$YTB_RUN/run.log" && ok "undo -b -y: forced undo" || bad "undo -y" "$(cat "$YTB_RUN/run.log")"
run backups | grep -q '	undo$' && ok "undo: current config backed up (reason undo)" || bad "undo backup" "$(run backups)"
N=$(run backups | grep '	apply$' | cut -f1 | head -1)
O=$(run undo -y "$N"); cmp -s "$YTB_T/zapret2" "$YTB_T/zapret2.orig" && echo "$O" | grep -q "копия $N" && ok "undo NAME: restored chosen backup" || bad "undo NAME" "$O"
O=$(run undo -y '../../etc/passwd'); echo "$O" | grep -q 'Недопустимое имя копии' && ok "undo NAME: bad name refused" || bad "undo bad name" "$O"
run apply -y -n "$YTB_T/block.txt" >/dev/null; sed -i 's/^FMT=2/FMT=7/' "$YTB_BASE/apply.state"
O=$(run undo -y); echo "$O" | grep -q 'не понимаю формат' && ok "apply.state: newer format refused" || bad "state fmt" "$O"
i=0; while [ $i -lt 12 ]; do touch "$YTB_BASE/backup/zapret2.2025010${i#?}-00000$((i % 10)).apply"; i=$((i + 1)); done
{ cat "$YTB_T/block.txt"; printf '%s\n' '--lua-desync=multidisorder:pos=midsld'; } > "$YTB_RUN/next.block"
run apply -y -n "$YTB_RUN/next.block" >/dev/null; [ "$(ls "$YTB_BASE"/backup/zapret2.* | wc -l)" -le 10 ] && ok "backups: at most 10 kept" || bad "backups cap" "$(ls "$YTB_BASE/backup")"

# 6. current block from config
reset
O=$(run current); [ "$(echo "$O" | head -1)" = '#section=YoutubeNEWCLAUDE_copy_copy' ] && echo "$O" | grep -q '^--lua-desync=circular' && ok "current: section and block" || bad "current" "$O"

# 7. fix -b (with sniff) runs whole fix in background; json shows progress; tables saved for LuCI
reset
T0=$(date +%s); O=$(run fix -b -t 30); T1=$(date +%s)
[ $((T1 - T0)) -le 3 ] && ok "fix -b: returns immediately (sniff in background)" || bad "fix -b time" "$O"
sleep 2; K=$(run status --json | J kind); [ "$K" = fix ] && ok "fix -b: json kind=fix" || bad "fix -b kind" "$(run status --json)"
wait_done; grep -q '^state=done kind=fix' "$YTB_RUN/status" && [ -s "$YTB_BASE/last_block.txt" ] && ok "fix -b: done" || bad "fix -b done" "$(cat "$YTB_RUN/status"; tail -5 "$YTB_RUN/run.log")"
head -1 "$YTB_BASE/counts.tsv" | grep -q '^#ytbest-format=2' && [ -s "$YTB_BASE/last_cand.txt" ] && [ -s "$YTB_BASE/nodes.class" ] && ok "fix: counts.tsv, last_cand.txt, nodes.class saved" || bad "fix tables"
[ -s "$YTB_RUN/run.log.1" ] && ok "run.log rotated to run.log.1" || bad "run.log rotation"
J2=$(run status --json); [ "$(echo "$J2" | J report_epoch)" -gt 0 ] &&
	[ "$(echo "$J2" | J blocktest_epoch)" -ge "$(echo "$J2" | J block_epoch)" ] &&
	[ -s "$YTB_BASE/last_blocktest.state" ] && ok "fix publishes the comparison for its saved candidate" || bad "json after fix" "$J2"
# fix -b refused when a neighbour test runs -> failed status, message in run.log
reset
mkdir -p "$YTB_RUN/h"; echo 'sleep 5' > "$YTB_RUN/h/blockcheckw"; busybox sh "$YTB_RUN/h/blockcheckw" & BW=$!; sleep 0.3
[ "$(run status --json | J busy_other)" = bcw ] && ok "busy_other: bcw detected" || bad "busy bcw" "$(run status --json)"
O=$(run fix -b -s); echo "$O" | grep -q 'Сейчас нельзя' && [ ! -d "$YTB_RUN/lock.d" ] && ok "fix -b: refused while bcw runs" || bad "fix -b busy" "$O"
kill $BW 2>/dev/null; wait $BW 2>/dev/null

# 8. blocktest -b
reset
run apply -y -n "$YTB_T/block.txt" >/dev/null
run blocktest -b -c -r 4 >/dev/null; wait_done
[ "$(run status --json | J blocktest_accepted)" = True ] && [ "$(run status --json | J blocktest_verdict)" = current ] && ok "blocktest -b -c: accepted, verdict current-only" || bad "blocktest -b" "$(run status --json)"

# 9. nodes -b
reset
run nodes -b 30 >/dev/null; wait_done
grep -q '^state=done kind=nodes rc=0' "$YTB_RUN/status" && grep -q 'sn-hard1' "$YTB_BASE/nodes.txt" && ok "nodes -b: nodes.txt updated" || bad "nodes -b" "$(cat "$YTB_RUN/run.log")"

# 10. prerm during a running fix: job stopped, zapret2 back, lock removed
reset
run fix -s >/dev/null; sleep 3
[ -f "$YTB_RUN/zapret2.was" ] || sleep 2
O=$(run _prerm); sleep 1
pgrep -x nfqws2 >/dev/null && [ ! -d "$YTB_RUN/lock.d" ] && [ ! -f "$YTB_RUN/zapret2.was" ] && ! pgrep -f '[y]tbest.sh _fix' >/dev/null && ok "prerm: fix stopped, zapret2 back" || bad "prerm" "$O"
grep -q '^state=stopped' "$YTB_RUN/status" && ok "prerm: status stopped" || bad "prerm status" "$(cat "$YTB_RUN/status")"

# 11. recover command; --start brings zapret2 up even without the flag
reset
"$YTB_INIT" stop; O=$(run recover); echo "$O" | grep -q 'восстанавливать нечего' && ! pgrep -x nfqws2 >/dev/null && ok "recover: nothing to do without flag" || bad "recover none" "$O"
O=$(run recover --start); sleep 0.5; pgrep -x nfqws2 >/dev/null && ok "recover --start: zapret2 started" || bad "recover --start" "$O"
"$YTB_INIT" stop; touch "$YTB_RUN/zapret2.was"
O=$(run recover); sleep 0.5; pgrep -x nfqws2 >/dev/null && [ ! -f "$YTB_RUN/zapret2.was" ] && ok "recover: flag -> zapret2 started" || bad "recover flag" "$O"

# 12. package layout: defaults from /usr/share, migration from /root/ytbest, cleanup-old
reset
P=$YTB_RUN/pkg; mkdir -p "$P/share" "$P/libexec" "$P/old/backup" "$P/etc"
cp candidates.txt candidates.extra.txt "$P/share/"
cp "$YTB_BASE/utlscurl" "$YTB_BASE/ytsniff" "$P/libexec/"
cp candidates.txt "$P/old/candidates.txt"                       # same as package default -> not copied
printf 'rr1---sn-old.googlevideo.com\n' > "$P/old/nodes.txt"
printf '20.11.2026 10:00 site=100 nodes=50\nwww.youtube.com\t100\t10\t10\n' > "$P/old/check.base"
touch -d "2026-11-20 10:00:00" "$P/old/check.base"
cp "$YTB_T/zapret2.orig" "$P/old/backup/zapret2.20261120-100000"
printf "BK='%s/backup/zapret2.20261120-100000'\nOFF='YoutubeNEWCLAUDE_copy_copy'\nWHEN='20.11.2026 10:00'\n" "$P/old" > "$P/old/apply.state"
echo '#!/bin/sh' > "$P/old/ytbest.sh"; echo bin > "$P/old/utlscurl"; echo bin > "$P/old/ytsniff"
printf 'mine\n' > "$P/etc/nodes.txt"                                # already present -> kept, old goes to migrate-*
pk() { YTB_PKG=1 YTB_BASE= YTB_SHARE=$P/share YTB_LIBEXEC=$P/libexec YTB_OLDBASE=$P/old busybox sh -c 'export YTB_BASE='"$P/etc"'; exec busybox sh "$0" "$@"' "$S" "$@"; }
O=$(pk _migrate)
[ -f "$P/old/MOVED" ] && [ -s "$P/etc/check.base" ] && [ "$(cat "$P/etc/nodes.txt")" = mine ] && ls "$P"/etc/backup/migrate-*/nodes.txt >/dev/null 2>&1 && [ ! -f "$P/etc/candidates.txt" ] \
	&& ok "migrate: copied without overwriting, default candidates not copied" || bad "migrate" "$O
$(ls -R "$P/etc")"
grep -q "^BK=$P/etc/backup/zapret2.20261120-100000$" "$P/etc/apply.state" && ok "migrate: apply.state points to new backup dir" || bad "migrate state" "$(cat "$P/etc/apply.state")"
ls "$P"/etc/backup/zapret2.*.migrate >/dev/null 2>&1 && ok "migrate: zapret2 backup with reason migrate" || bad "migrate backup" "$(ls "$P/etc/backup")"
[ "$(stat -c %a "$P/etc/check.base")" = 600 ] && [ "$(stat -c %a "$P/etc")" = 700 ] && ok "migrate: modes 700/600" || bad "migrate modes" "$(stat -c '%a %n' "$P/etc" "$P/etc/check.base")"
[ "$(date -r "$P/etc/check.base" +%Y%m%d%H%M)" = 202611201000 ] && ok "migrate: file times kept" || bad "migrate mtime" "$(ls -l "$P/etc/check.base")"
O=$(pk _migrate); echo "$O" | grep -q 'уже перенесены' && ok "migrate: second run is a no-op" || bad "migrate twice" "$O"
O=$(pk undo -y); echo "$O" | grep -q 'Откатил' && ok "migrate: undo works with migrated state" || bad "undo after migrate" "$O"
O=$(pk selftest); echo "$O" | grep -q "кандидатов: .* ($P/share/candidates.txt)" && echo "$O" | grep -q 'установка: пакет' && ok "pkg: defaults from share, layout reported" || bad "pkg selftest" "$O"
O=$(pk cleanup-old); [ ! -f "$P/old/utlscurl" ] && [ ! -f "$P/old/ytbest.sh" ] && [ -f "$P/old/nodes.txt" ] && ok "cleanup-old: binaries removed, data kept" || bad "cleanup-old" "$O"
O=$(pk cleanup-old --all); [ ! -d "$P/old" ] && ok "cleanup-old --all" || bad "cleanup-old --all" "$O"
rm -f "$P/old/MOVED"; mkdir -p "$P/old"; O=$(pk cleanup-old); echo "$O" | grep -q 'ещё не перенесены' && ok "cleanup-old: refused before migration" || bad "cleanup-old early" "$O"
O=$(run cleanup-old); echo "$O" | grep -q 'только для установки пакетом' && ok "cleanup-old: refused for manual install" || bad "cleanup-old manual" "$O"

# 8b. helper in RAM (package without ytbest-helper): download, checksum, memory check, clean
HS=$P/hsrc; mkdir -p "$HS"; rm -rf "$YTB_RUN/helper"
printf '#!/bin/sh\necho "fake-helper $(basename "$0") $*"\n' > "$HS/ytbest-helper-arm64"; chmod 755 "$HS/ytbest-helper-arm64"
gzip -c "$HS/ytbest-helper-arm64" > "$HS/ytbest-helper-arm64.gz"
( cd "$HS" && sha256sum ytbest-helper-arm64 ) > "$P/share/helpers.sha256"
echo "DISTRIB_ARCH='aarch64_cortex-a53'" > "$P/release"; printf 'MemTotal: 500000 kB\nMemAvailable: 300000 kB\n' > "$P/meminfo"
export YTB_HELPER_SRC=$HS YTB_RELEASE=$P/release YTB_MEMINFO=$P/meminfo
O=$(pk helper); echo "$O" | grep -q 'не скачан' && echo "$O" | grep -q 'Свободно памяти: 292 МБ' && ok "helper: status not downloaded, free RAM shown" || bad "helper status" "$O"
printf 'MemAvailable: 20000 kB\n' > "$P/meminfo"
O=$(pk helper get); echo "$O" | grep -q 'мало свободной памяти — 19 МБ, нужно не меньше 40 МБ' && [ ! -e "$YTB_RUN/helper/ytbest-helper" ] && ok "helper: refused on low RAM" || bad "helper low mem" "$O"
printf 'MemAvailable: 300000 kB\n' > "$P/meminfo"
O=$(pk helper get); echo "$O" | grep -q 'скачиваю в оперативную память' && [ -x "$YTB_RUN/helper/ytbest-helper" ] && [ "$("$YTB_RUN/helper/utlscurl" x)" = "fake-helper utlscurl x" ] \
	&& ok "helper: downloaded to RAM, checksum ok, utlscurl/ytsniff links" || bad "helper get" "$O"
O=$(pk helper get); ! echo "$O" | grep -q 'скачиваю' && ok "helper: cached, no second download" || bad "helper cached" "$O"
[ "$(pk status --json | J helper)" = ram ] && ok "status --json: helper=ram" || bad "helper json" "$(pk status --json)"
echo tampered >> "$YTB_RUN/helper/ytbest-helper"; O=$(pk helper get); echo "$O" | grep -q 'скачиваю' && [ "$("$YTB_RUN/helper/ytsniff")" = "fake-helper ytsniff " ] && ok "helper: tampered copy re-downloaded" || bad "helper tamper" "$O"
pk helper clean >/dev/null; echo "evil" | gzip > "$HS/ytbest-helper-arm64.gz"
O=$(pk helper get); echo "$O" | grep -q 'контрольная сумма НЕ совпала' && [ ! -e "$YTB_RUN/helper/ytbest-helper" ] && [ ! -e "$YTB_RUN/helper/.dl" ] && ok "helper: wrong checksum refused and removed" || bad "helper bad sum" "$O"
rm -f "$HS/ytbest-helper-arm64.gz"; O=$(pk helper get); echo "$O" | grep -q 'скачать не удалось' && echo "$O" | grep -q 'подменный адрес' && echo "$O" | grep -q 'opkg install' && ok "helper: download failure reported" || bad "helper no src" "$O"
echo "DISTRIB_ARCH='powerpc_464fp'" > "$P/release"; O=$(pk helper get); echo "$O" | grep -q "архитектуры 'powerpc_464fp' сборки нет" && ok "helper: unknown arch" || bad "helper arch" "$O"
echo "DISTRIB_ARCH='aarch64_cortex-a53'" > "$P/release"; gzip -c "$HS/ytbest-helper-arm64" > "$HS/ytbest-helper-arm64.gz"
O=$(pk check -n 3); echo "$O" | grep -q 'скачиваю в оперативную память' && ok "check: downloads helper first" || bad "check helper" "$O"
O=$(pk helper clean); echo "$O" | grep -q 'удалён из памяти' && [ ! -e "$YTB_RUN/helper/ytbest-helper" ] && [ "$(pk status --json | J helper)" = none ] && ok "helper clean: removed, json none" || bad "helper clean" "$O"
mkdir -p "$P/libexec"; cp "$HS/ytbest-helper-arm64" "$P/libexec/ytbest-helper"; O=$(pk helper); echo "$O" | grep -q 'пакет ytbest-helper на флеше' && [ "$(pk status --json | J helper)" = disk ] && ok "helper: package on flash wins" || bad "helper disk" "$O"
rm -f "$P/libexec/ytbest-helper"; unset YTB_HELPER_SRC YTB_RELEASE YTB_MEMINFO

# 9. first launch (ytbest first) and start without nodes
first_done() { i=0; while [ $i -lt 600 ]; do [ -f "$YTB_RUN/first.pid" ] && kill -0 "$(cat "$YTB_RUN/first.pid")" 2>/dev/null || return 0; sleep 2; i=$((i + 2)); done; return 1; }
reset; rm -f "$YTB_BASE/nodes.txt" "$YTB_BASE/nodes.prev.txt"
O=$(run start); sleep 1; echo "$O" | grep -q 'Узлов нет — подбираю для сайта www.youtube.com' && grep -q 'www.youtube.com' "$YTB_RUN/run.log" && ok "start: no nodes -> site www.youtube.com" || bad "start no nodes" "$O"
run stop >/dev/null; sleep 1
reset; rm -f "$YTB_BASE/nodes.txt" "$YTB_BASE/nodes.prev.txt"
O=$(YTB_HOSTLIST=nosuch run first -b); echo "$O" | grep -q "нет ни одной стратегии со списком (hostlist) 'nosuch'" && [ ! -f "$YTB_RUN/first.pid" ] && ok "first: refused without YouTube section" || bad "first no section" "$O"
echo 100 > "$YTB_T/hardrate"; O=$(run first -b -t 30); echo "$O" | grep -q 'Запущено фоном' && ok "first -b: started" || bad "first start" "$O"
O=$(run first -b); echo "$O" | grep -q 'уже идёт' && ok "first: second start refused" || bad "first twice" "$O"
first_done; F=$(cat "$YTB_RUN/first.state")
echo "$F" | grep -q '^step=9 result=ok' && grep -q "^config strategy 'ytbest_" "$YTB_T/zapret2" && [ -s "$YTB_BASE/check.base" ] && pgrep -x nfqws2 >/dev/null \
	&& ok "first: both steps, block applied, baseline saved, zapret2 running" || bad "first run" "$F
$(tail -25 "$YTB_RUN/first.log")"
grep -q 'Шаг 2 из 2: ВКЛЮЧИТЕ СЕЙЧАС ВИДЕО' "$YTB_RUN/first.log" && grep -q 'Широкий набор кандидатов' "$YTB_RUN/first.log" && ok "first: step 2 asks for video, wide pool used" || bad "first log" "$(cat "$YTB_RUN/first.log")"
grep -q 'fix: предпроверка узлов: www.youtube.com' "$YTB_RUN/run.log.1" "$YTB_RUN/run.log" 2>/dev/null && ok "first: step 1 targets the site" || bad "first site" "$(cat "$YTB_RUN/run.log.1")"
J2=$(run status --json); [ "$(echo "$J2" | J first_step)" = 9 ] && [ "$(echo "$J2" | J first_result)" = ok ] && [ "$(echo "$J2" | J first_running)" = False ] && ok "status --json: first_* fields" || bad "first json" "$J2"
run status | grep -q '^Первый запуск: Готово' && ok "status: first result line" || bad "first status" "$(run status)"
reset; rm -f "$YTB_BASE/nodes.txt" "$YTB_BASE/nodes.prev.txt"
run first -b >/dev/null; sleep 6; O=$(run stop); sleep 1
echo "$O" | grep -q 'Первый запуск остановлен' && grep -q '^step=9 result=stop' "$YTB_RUN/first.state" && [ ! -f "$YTB_RUN/first.pid" ] && pgrep -x nfqws2 >/dev/null && ! pgrep -f '[y]tbest.sh _fix' >/dev/null \
	&& ok "first: stop kills driver and job, zapret2 back" || bad "first stop" "$O
$(cat "$YTB_RUN/first.state")"

pkill -f '[u]tlscurl' 2>/dev/null
echo "---- $PASS passed, $FAIL failed"
[ $FAIL = 0 ]
