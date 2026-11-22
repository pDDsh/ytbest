#!/bin/sh
# 1.3 edge cases: sh tests/mock/edge13.sh  (from repo root; needs busybox). Prints PASS/FAIL per case.
. tests/mock/env.sh
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "PASS $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL $1"; [ -n "$2" ] && echo "$2" | sed 's/^/     /' | head -15; }
reset() {
	pkill -f '[y]tbest.sh _' 2>/dev/null; sleep 0.3
	cp "$YTB_T/zapret2.orig" "$YTB_T/zapret2"; rm -rf "$YTB_T/run"/* "$YTB_T/run"/.[!.]* "$YTB_BASE"/backup "$YTB_BASE"/apply.* "$YTB_BASE"/check.* "$YTB_BASE"/recover.log "$YTB_BASE"/last_* "$YTB_BASE"/partial*
	rm -f "$YTB_T/hardrate" "$YTB_T/okrate" "$YTB_T/failstart" "$YTB_T/init.log"
	printf 'rr1---sn-soft1.googlevideo.com\nrr1---sn-ixh7yn7e.googlevideo.com\n' > "$YTB_BASE/nodes.txt"
	cp candidates.txt candidates.extra.txt "$YTB_BASE/"
	pgrep -x nfqws2 >/dev/null || "$YTB_INIT" start; sleep 0.5
}
wait_done() { i=0; while [ $i -lt 240 ]; do grep -q '^state=\(done\|stopped\)' "$YTB_RUN/status" 2>/dev/null && [ ! -d "$YTB_RUN/lock.d" ] && { sleep 1; return 0; }; sleep 1; i=$((i + 1)); done; return 1; }
run() { busybox sh "$S" "$@"; }
# a process whose command line contains "ytbest" (like the real background runner)
holder() { mkdir -p "$YTB_RUN/h"; echo "sleep $1" > "$YTB_RUN/h/ytbest-holder.sh"; busybox sh "$YTB_RUN/h/ytbest-holder.sh" & }

busybox sh -n "$S" && ok "syntax" || bad "syntax"

# 1. stream cut on site -> verdict cut
reset
O=$(MOCK_CUT=90 run check -n 5); echo "$O" | grep -q 'ОБРЫВ ПОТОКА' && echo "$O" | grep -q 'ИТОГ: рукопожатие проходит, но данные обрываются' && ok "check: stream cut detected" || bad "check: stream cut" "$O"
# 1b. --save refused when cut
O=$(MOCK_CUT=90 run check -n 5 --save); echo "$O" | grep -q 'Эталон НЕ записан' && [ ! -f "$YTB_BASE/check.base" ] && ok "check --save refused on cut" || bad "check --save on cut" "$O"
# 1c. no cut -> no cut text, stream note for googlevideo
O=$(MOCK_CUT=0 run check -n 5); ! echo "$O" | grep -q 'ОБРЫВ' && echo "$O" | grep -q 'поток видео не проверен' && ok "check: no false cut, honest googlevideo note" || bad "check: no cut" "$O"
# 2. old utlscurl warning
O=$(MOCK_OLD=1 run check -n 3); echo "$O" | grep -q 'utlscurl старой версии' && ok "check: old utlscurl warned" || bad "check: old utlscurl" "$O"
# 2b. small image body -> note, not cut
O=$(MOCK_IMG=9000 run check -n 3); echo "$O" | grep -q 'ответ меньше 64 КБ у: i.ytimg.com' && ok "check: small body noted" || bad "check: small body" "$O"

# 3. cmp_hosts
D=$YTB_RUN/t; mkdir -p "$D"
printf 'h\n' > "$D/b0"
printf 'h\nwww.youtube.com\t100\t10\t10\nrr1---sn-abc.googlevideo.com\t60\t6\t10\n' > "$D/b1"
printf 'h\nwww.youtube.com\t100\t10\t10\nrr3---sn-abc.googlevideo.com\t0\t0\t10\n' > "$D/m1"
cmpf() { busybox sh -c 'f=$(sed -n "/^cmp_hosts() {/,/^}/p" "$1"); eval "$f"; cmp_hosts "$2" "$3"' x "$S" "$1" "$2"; }
[ "$(cmpf "$D/b1" "$D/m1" | tail -1)" = bad ] && cmpf "$D/b1" "$D/m1" | grep -q 'тот же узел sn-abc' && ok "cmp: sn- group fallback" || bad "cmp: sn- fallback" "$(cmpf "$D/b1" "$D/m1")"
[ "$(cmpf "$D/b0" "$D/m1" | tail -1)" = nodata ] && ok "cmp: empty baseline -> nodata (not ok)" || bad "cmp: empty baseline" "$(cmpf "$D/b0" "$D/m1")"
printf 'h\nrr3---sn-abc.googlevideo.com\t60\t6\t10\n' > "$D/m2"
[ "$(cmpf "$D/b1" "$D/m2" | tail -1)" = incomplete ] && ok "cmp: site missing -> incomplete" || bad "cmp: site missing" "$(cmpf "$D/b1" "$D/m2")"
printf 'h\n' > "$D/m3"
[ "$(cmpf "$D/b1" "$D/m3" | tail -1)" = nodata ] && ok "cmp: empty measurement -> nodata (not ok)" || bad "cmp: empty measurement" "$(cmpf "$D/b1" "$D/m3")"
printf 'h\nwww.youtube.com\t100\t10\t10\nrr1---sn-zzz.googlevideo.com\t60\t6\t10\n' > "$D/m4"
[ "$(cmpf "$D/b1" "$D/m4" | tail -1)" = nooverlap ] && ok "cmp: other nodes -> nooverlap" || bad "cmp: nooverlap" "$(cmpf "$D/b1" "$D/m4")"
printf 'h\nwww.youtube.com\t100\t10\t10\nrr1---sn-abc.googlevideo.com\t50\t5\t10\n' > "$D/m5"
[ "$(cmpf "$D/b1" "$D/m5" | tail -1)" = ok ] && ok "cmp: same -> ok" || bad "cmp: ok" "$(cmpf "$D/b1" "$D/m5")"

# 4. lock: live holder blocks apply; stale lock is taken over
reset
mkdir -p "$YTB_RUN/lock.d"; holder 30; HP=$!; echo $HP > "$YTB_RUN/lock.d/pid"; echo fix > "$YTB_RUN/lock.d/what"
sleep 0.3
O=$(run apply -y -n "$YTB_T/block.txt"); echo "$O" | grep -q 'ytbest уже занят (fix' && cmp -s "$YTB_T/zapret2" "$YTB_T/zapret2.orig" && ok "lock: apply refused while fix holds lock" || bad "lock: busy" "$O"
O=$(run undo); echo "$O" | grep -q 'уже занят' && ok "lock: undo refused while busy" || bad "lock: undo busy" "$O"
kill $HP 2>/dev/null; wait $HP 2>/dev/null
O=$(run apply -y -n "$YTB_T/block.txt"); echo "$O" | grep -q "Готово: работает блок 'ytbest_" && [ ! -d "$YTB_RUN/lock.d" ] && ok "lock: stale lock taken over and released" || bad "lock: stale" "$O"
# pid reused by a non-ytbest process -> stale
mkdir -p "$YTB_RUN/lock.d"; sleep 30 & HP=$!; echo $HP > "$YTB_RUN/lock.d/pid"; echo fix > "$YTB_RUN/lock.d/what"
O=$(run undo); echo "$O" | grep -q 'Откатил' && ok "lock: foreign pid treated as stale" || bad "lock: foreign pid" "$O"
kill $HP 2>/dev/null; wait $HP 2>/dev/null
# 4b. atomic write leaves no temp file
ls -a "$YTB_T" | grep -q 'ytbest-tmp' && bad "atomic: temp file left" || ok "atomic: no temp file left in config dir"

# 5. apply.state: legacy format works; injection not executed; bad path refused
reset
run apply -y -n "$YTB_T/block.txt" >/dev/null
grep -q "^OFF=YoutubeNEWCLAUDE_copy_copy$" "$YTB_BASE/apply.state" && ok "state: key=value without quotes" || bad "state format" "$(cat "$YTB_BASE/apply.state")"
BKP=$(sed -n 's/^BK=//p' "$YTB_BASE/apply.state")
printf "BK=%s\nOFF='YoutubeNEWCLAUDE_copy_copy'\nWHEN='20.11.2026 10:00'\n" "$BKP" > "$YTB_BASE/apply.state"
O=$(run undo); echo "$O" | grep -q 'Откатил к 20.11.2026 10:00' && cmp -s "$YTB_T/zapret2" "$YTB_T/zapret2.orig" && ok "state: legacy quoted format undone" || bad "state legacy" "$O"
run apply -y -n "$YTB_T/block.txt" >/dev/null
rm -f "$YTB_RUN/pwn"
printf 'BK=%s\nOFF=x$(touch %s/pwn)\nWHEN=1\n' "$(sed -n 's/^BK=//p' "$YTB_BASE/apply.state")" "$YTB_RUN" > "$YTB_BASE/apply.state"
run undo >/dev/null 2>&1; [ ! -f "$YTB_RUN/pwn" ] && ok "state: injection not executed" || bad "state: injection executed"
run apply -y -n "$YTB_T/block.txt" >/dev/null
printf 'BK=/etc/passwd\nOFF=x\nWHEN=1\n' > "$YTB_BASE/apply.state"
O=$(run undo); echo "$O" | grep -q 'apply.state испорчен' && ok "state: foreign backup path refused" || bad "state: path" "$O"
printf 'BK=%s/backup/zapret2.1/../../x\n' "$YTB_BASE" > "$YTB_BASE/apply.state"
O=$(run undo); echo "$O" | grep -q 'испорчен' && ok "state: .. in path refused" || bad "state: dotdot" "$O"
# status file injection
echo 'state=done; touch '"$YTB_RUN"'/pwn2' > "$YTB_RUN/status"; run status >/dev/null 2>&1
[ ! -f "$YTB_RUN/pwn2" ] && ok "status: not sourced" || bad "status: sourced"

# 6. recovery after kill -9: flag left, zapret stopped, no live owner
reset
"$YTB_INIT" stop; touch "$YTB_RUN/zapret2.was"; mkdir -p "$YTB_RUN/lock.d"; echo 999999 > "$YTB_RUN/lock.d/pid"; echo fix > "$YTB_RUN/lock.d/what"
echo "state=running cnt=1 total=9" > "$YTB_RUN/status"
O=$(run status); sleep 0.5
echo "$O" | grep -q 'прерван аварийно' && pgrep -x nfqws2 >/dev/null && [ ! -f "$YTB_RUN/zapret2.was" ] && grep -q '^state=stopped' "$YTB_RUN/status" && [ -s "$YTB_BASE/recover.log" ] \
	&& ok "recover: zapret2 started on next command" || bad "recover" "$O"
# quiet cron variant
"$YTB_INIT" stop; touch "$YTB_RUN/zapret2.was"; O=$(run _recover); sleep 0.5
[ -z "$O" ] && pgrep -x nfqws2 >/dev/null && ok "recover: _recover (cron) quiet and works" || bad "recover quiet" "$O"
# no recovery while the owner is alive
"$YTB_INIT" stop; touch "$YTB_RUN/zapret2.was"; holder 5; HP=$!; rm -rf "$YTB_RUN/lock.d"; mkdir -p "$YTB_RUN/lock.d"; echo $HP > "$YTB_RUN/lock.d/pid"; echo fix > "$YTB_RUN/lock.d/what"
run status >/dev/null; sleep 0.3
! pgrep -x nfqws2 >/dev/null && [ -f "$YTB_RUN/zapret2.was" ] && ok "recover: not while owner alive" || bad "recover: owner alive"
kill $HP; wait $HP 2>/dev/null; rm -rf "$YTB_RUN/lock.d"; run status >/dev/null; sleep 0.3

# 7. watchdog
export YTB_CRONTAB=$YTB_RUN/crontab YTB_CRONINIT=/nonexistent
echo '0 3 * * * other' > "$YTB_CRONTAB"
run watchdog on >/dev/null; run watchdog on >/dev/null
[ "$(grep -c 'ytbest-watchdog' "$YTB_CRONTAB")" = 1 ] && grep -q '^0 3 \* \* \* other' "$YTB_CRONTAB" && ok "watchdog on: one line, others kept" || bad "watchdog on" "$(cat "$YTB_CRONTAB")"
run watchdog off >/dev/null; ! grep -q ytbest "$YTB_CRONTAB" && grep -q other "$YTB_CRONTAB" && ok "watchdog off" || bad "watchdog off" "$(cat "$YTB_CRONTAB")"

# 8. fix end-to-end (screening 2 + 3 finalists x 8, block test acceptance)
reset
O=$(run fix -s); wait_done || bad "fix: timeout"
R=$(cat "$YTB_BASE/last_report.txt")
echo "$R" | grep -q 'Повторы: 2 на всех кандидатов (отсев) + ещё 8 на 3 финалистов' && ok "fix: reduced search" || bad "fix: reduced search" "$R"
echo "$R" | grep -q 'blockcheck2 ПРИНЯЛ' && ok "fix: whole-block acceptance reported" || bad "fix: acceptance" "$R"
pgrep -x nfqws2 >/dev/null && [ ! -d "$YTB_RUN/lock.d" ] && ok "fix: zapret2 back, lock released" || bad "fix: cleanup"
# 8b. second fix while first runs -> refused
reset
run fix -s >/dev/null; sleep 2
O=$(run fix -s); echo "$O" | grep -q 'уже занят' && ok "fix: second fix refused" || bad "fix: second" "$O"
O=$(run check); echo "$O" | grep -q 'идёт подбор' && ok "check refused during fix" || bad "check during fix" "$O"
# 8c. kill -9 during fix -> next command recovers
P=$(cat "$YTB_RUN/lock.d/pid"); kill -9 "$P"; sleep 1
O=$(run status); sleep 2
echo "$O" | grep -q 'прерван аварийно' && pgrep -x nfqws2 >/dev/null && ! pgrep -f '[b]lockcheck2.sh' >/dev/null && ok "fix kill -9: recovered, own blockcheck2 killed" || bad "fix kill -9" "$O"
# 8d. MOCK_HARSH=3 -> extra pool
reset
MOCK_HARSH=3 run fix -s >/dev/null; wait_done
grep -q 'расширенный набор' "$YTB_RUN/run.log" && ok "fix: extra pool when leader < 50 %" || bad "fix: extra pool" "$(cat "$YTB_RUN/run.log")"

# 9. blocktest command
reset
run apply -y -n "$YTB_T/block.txt" >/dev/null
O=$(run blocktest -r 4); wait_done
R=$(run report blk)
echo "$R" | grep -q 'ПРИНЯЛ' && echo "$R" | grep -q 'текущий (ytbest_' && pgrep -x nfqws2 >/dev/null && ok "blocktest: runs, reports acceptance, zapret2 back" || bad "blocktest" "$O
$R"
O=$(run blocktest -r 99); echo "$O" | grep -q '4..12' && ok "blocktest: -r validated" || bad "blocktest -r" "$O"

# 10. failing zapret start on apply -> rollback via atomic write
reset
touch "$YTB_T/failstart"; O=$(run apply -y -n "$YTB_T/block.txt"); rm -f "$YTB_T/failstart"
echo "$O" | grep -q 'возвращаю как было' && cmp -s "$YTB_T/zapret2" "$YTB_T/zapret2.orig" && [ ! -d "$YTB_RUN/lock.d" ] && ok "apply: rollback on failed start" || bad "apply rollback" "$O"
"$YTB_INIT" start

# 11. strategies found before a crash/reboot survive on flash
reset
run fix -s >/dev/null
i=0; while [ $i -lt 120 ]; do [ "$(ls "$YTB_BASE"/partial/log.* 2>/dev/null | wc -l)" -ge 1 ] && break; sleep 1; i=$((i + 1)); done
P=$(cat "$YTB_RUN/lock.d/pid"); kill -9 "$P"; pkill -f '[b]lockcheck2.sh'; sleep 1
rm -rf "$YTB_RUN"/*      # «перезагрузка»: /tmp пуст
"$YTB_INIT" start; sleep 0.5
O=$(run status); echo "$O" | grep -q 'ytbest report partial' && ok "partial: status hints after reboot" || bad "partial: status hint" "$O"
O=$(run report partial)
echo "$O" | grep -q 'ПРЕДВАРИТЕЛЬНЫЙ итог' && echo "$O" | grep -q 'Готовый блок' && [ -s "$YTB_BASE/partial_block.txt" ] && busybox sh -c 'f=$(sed -n "/^valid_block() {/,/^}/p" "$1"); eval "$f"; valid_block "$2"' x "$S" "$YTB_BASE/partial_block.txt" >/dev/null \
	&& ok "partial: block rebuilt from flash after reboot" || bad "partial: report" "$O"
# a successful run removes the partial data
run fix -s >/dev/null; wait_done
[ ! -d "$YTB_BASE/partial" ] && [ ! -f "$YTB_BASE/partial_block.txt" ] && ok "partial: cleaned after successful fix" || bad "partial: cleanup"
O=$(run report partial); echo "$O" | grep -q 'Оборванного подбора нет' && ok "partial: nothing to show after success" || bad "partial: empty" "$O"

# 12. recover race: cron and a user command at the same moment start Zapret2 only once
reset
"$YTB_INIT" stop; touch "$YTB_RUN/zapret2.was"; rm -f "$YTB_T/init.log"
run _recover & run _recover & run status >/dev/null & wait; sleep 0.5
[ "$(grep -c '^start' "$YTB_T/init.log")" = 1 ] && pgrep -x nfqws2 >/dev/null && [ ! -d "$YTB_RUN/lock.d" ] && ok "recover: concurrent -> one start" || bad "recover race" "$(cat "$YTB_T/init.log")"
# 13. TERM during check --save releases the lock (BusyBox ash skips EXIT trap without INT/TERM trap)
reset
busybox sh "$S" check -n 10 --save >/dev/null 2>&1 & CP=$!; sleep 3; kill -TERM $CP; wait $CP 2>/dev/null; sleep 0.5
[ ! -d "$YTB_RUN/lock.d" ] && ok "check --save: TERM releases lock" || bad "check --save TERM" "$(ls "$YTB_RUN/lock.d" 2>&1)"
pkill -f '[u]tlscurl' 2>/dev/null

echo "---- $PASS passed, $FAIL failed"
[ $FAIL = 0 ]
