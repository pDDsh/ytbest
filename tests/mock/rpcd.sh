#!/bin/sh
# rpcd plugin luci.ytbest against the mock router: sh tests/mock/rpcd.sh (from repo root).
# Needs busybox, python3 and jshn (/usr/share/libubox/jshn.sh + jshn binary from libubox); skipped without jshn.
. tests/mock/env.sh
[ -f /usr/share/libubox/jshn.sh ] && command -v jshn >/dev/null || { echo "SKIP: no jshn"; exit 0; }
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "PASS $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL $1"; [ -n "$2" ] && echo "$2" | sed 's/^/     /' | head -12; }
export YTB_CRONTAB=$YTB_RUN/crontab YTB_CRONINIT=/nonexistent
PL=$(cd "$YTB_T/../.." && pwd)/openwrt/luci-app-ytbest/root/usr/libexec/rpcd/luci.ytbest
W=$YTB_RUN/ytbest-bin; mkdir -p "$YTB_RUN"
printf '#!/bin/sh\nexec busybox sh %s "$@"\n' "$S" > "$W"; chmod +x "$W"
export YTBEST_BIN=$W
call() { echo "${2:-{\}}" | busybox sh "$PL" call "$1"; }
J() { python3 -c 'import json,sys; d=json.load(sys.stdin); v=d; [v:=v[k] if not isinstance(v,list) else v[int(k)] for k in sys.argv[1].split(".")]; print(v)' "$1" 2>/dev/null; }
wait_done() { i=0; while [ $i -lt 120 ]; do grep -q '^state=\(done\|stopped\|failed\)' "$YTB_RUN/status" 2>/dev/null && [ ! -d "$YTB_RUN/lock.d" ] && { sleep 1; return 0; }; sleep 1; i=$((i + 1)); done; return 1; }
pkill -f '[y]tbest.sh _' 2>/dev/null
cp "$YTB_T/zapret2.orig" "$YTB_T/zapret2"; rm -rf "$YTB_RUN"/status "$YTB_RUN"/lock.d "$YTB_BASE"/backup "$YTB_BASE"/apply.* "$YTB_BASE"/check.*
cp "$YTB_T/block.txt" "$YTB_BASE/last_block.txt"   # self-contained: do not rely on state left by other suites
rm -f "$YTB_BASE"/last_blocktest.*
printf 'rr1---sn-soft1.googlevideo.com\nrr1---sn-ixh7yn7e.googlevideo.com\n' > "$YTB_BASE/nodes.txt"
pgrep -x nfqws2 >/dev/null || "$YTB_INIT" start; sleep 0.5

busybox sh "$PL" list | python3 -c 'import json,sys; d=json.load(sys.stdin); sys.exit(0 if "check_start" in d and "status" in d else 1)' && ok "list: valid JSON" || bad "list"
O=$(call status); [ "$(printf "%s\n" "$O" | J version)" = "$(sed -n 's/^VER=//p' "$S" | head -1)" ] && ok "status: passthrough JSON" || bad "status" "$O"
[ "$(printf "%s\n" "$O" | J config_epoch)" = "$(date -r "$YTB_CONF" +%s)" ] && ok "status: configuration modification time" || bad "status config_epoch" "$O"
[ "$(printf "%s\n" "$O" | J apply_allowed)" = False ] && ok "status: untested candidate cannot be applied" || bad "apply_allowed before comparison" "$O"
O=$(call apply_start '{"which":"last"}'); [ "$(printf "%s\n" "$O" | J ok)" = False ] && printf "%s\n" "$O" | J msg | grep -q 'не прошла свежее сравнение' && ok "apply_start: rejects before starting a background job" || bad "apply_start invalid" "$O"
O=$(call fix_start '{"sniff":0,"iphone":"invalid"}')
[ "$(printf "%s\n" "$O" | J ok)" = False ] && printf "%s\n" "$O" | J msg | grep -q 'iphone:' \
	&& ok "fix_start: iphone mode validated" || bad "fix_start iphone" "$O"
O=$(call check_start '{"attempts":7,"save":0}'); [ "$(printf "%s\n" "$O" | J ok)" = False ] && ok "check_start: attempts validated" || bad "check attempts" "$O"
O=$(call check_start '{"attempts":10,"save":"1;id"}'); [ "$(printf "%s\n" "$O" | J ok)" = False ] && ok "check_start: save validated" || bad "check save" "$O"
O=$(call check_start '{"attempts":10,"save":1}'); [ "$(printf "%s\n" "$O" | J ok)" = True ] && ok "check_start: started" || bad "check start" "$O"
wait_done; [ -s "$YTB_BASE/check.base" ] && ok "check_start: baseline saved in background" || bad "check bg" "$(cat "$YTB_RUN/run.log")"
O=$(call blocktest_start '{"which":"x; reboot"}'); [ "$(printf "%s\n" "$O" | J ok)" = False ] && ok "blocktest_start: which validated" || bad "blocktest which" "$O"
# Seed the result of a successful comparison for the RPC apply fixture.
printf '%s\n' 'blockcheck2 ПРИНЯЛ' 'Новый блок лучше текущего' > "$YTB_BASE/last_blocktest.txt"
sig() { sha256sum "$1" | cut -d' ' -f1; }
printf 'CONF_SIG=%s\nBLOCK_SIG=%s\nREPORT_SIG=%s\n' \
	"$(sig "$YTB_T/zapret2")" "$(sig "$YTB_BASE/last_block.txt")" "$(sig "$YTB_BASE/last_blocktest.txt")" > "$YTB_BASE/last_blocktest.state"
O=$(call status); [ "$(printf "%s\n" "$O" | J apply_allowed)" = True ] && ok "status: verified candidate can be applied" || bad "apply_allowed after comparison" "$O"
O=$(call apply_start '{"which":"last"}'); printf "%s\n" "$O" | J msg | grep -q 'Запущено фоном' && wait_done && grep -q "config strategy 'ytbest_" "$YTB_T/zapret2" && ok "apply_start: applied (last_block.txt)" || bad "apply_start" "$O
$(tail -5 "$YTB_RUN/run.log")"
O=$(call backups); [ "$(printf "%s\n" "$O" | J backups.0.reason)" = apply ] && ok "backups: array with reason" || bad "backups" "$O"
O=$(call current); printf "%s\n" "$O" | J section | grep -qE '^ytbest_[0-9]{8}_[0-9]{6}(_[0-9]+)?$' &&
	printf "%s\n" "$O" | J block | grep -q circular && ok "current: dated section + block" || bad "current" "$O"
O=$(call undo_start '{"backup":"../../etc/shadow","force":0}'); [ "$(printf "%s\n" "$O" | J ok)" = False ] && ok "undo_start: backup name validated" || bad "undo name" "$O"
O=$(call undo_start '{"backup":"","force":1}'); [ "$(printf "%s\n" "$O" | J ok)" = True ] && wait_done && cmp -s "$YTB_T/zapret2" "$YTB_T/zapret2.orig" && ok "undo_start: restored" || bad "undo_start" "$O"
O=$(call report_partial); printf "%s\n" "$O" | J text | grep -q 'Оборванного подбора нет' && ok "report_partial: text" || bad "report_partial" "$O"
O=$(call settings_applied); [ "$(printf "%s\n" "$O" | J ok)" = True ] && ok "settings_applied" || bad "settings_applied" "$O"
O=$(call recover '{"start":0}'); [ "$(printf "%s\n" "$O" | J ok)" = True ] && ok "recover" || bad "recover" "$O"
O=$(call first_start); [ "$(printf "%s\n" "$O" | J ok)" = True ] && sleep 3 && [ "$(call status | J first_running)" = True ] && call stop >/dev/null && sleep 1 && [ "$(call status | J first_running)" = False ] \
	&& ok "first_start: started, stop ends it" || bad "first_start" "$O"
O=$(call helper_clean); [ "$(printf "%s\n" "$O" | J ok)" = True ] && ok "helper_clean: answers" || bad "helper_clean" "$O"
O=$(call nosuch); [ "$(printf "%s\n" "$O" | J ok)" = False ] && ok "unknown method" || bad "unknown" "$O"
echo "---- $PASS passed, $FAIL failed"
[ $FAIL = 0 ]
