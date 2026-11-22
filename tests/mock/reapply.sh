#!/bin/sh
# Runs the real configuration writer and apply logic with mock services.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
S="$ROOT/ytbest.sh"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
BASE="$T/base"; RUN="$T/run"; CONF="$T/zapret2"; HL=list_hosts_youtube; C_SECT=""; FMT=2
mkdir -p "$BASE/backup" "$RUN"
sed "s/^config strategy 'YoutubeNEWCLAUDE_copy_copy'/config strategy 'ytbest'/" "$ROOT/tests/mock/zapret2.orig" > "$CONF"
for fn in conf_awk state_get state_put valid_block file_sig candidate_apply_allowed publish_blocktest apply_input_ok do_apply do_undo; do
	eval "$(sed -n "/^$fn() {/,/^}/p" "$S")"
done
busy_other() { return 1; }
backup_now() {
	local path n
	n=$(($(ls "$BASE/backup" | wc -l) + 1))
	path="$BASE/backup/zapret2.20261122-1530$(printf '%02d' "$n").$1"
	cp "$CONF" "$path" && echo "$path"
}
BK_RE='^zapret2\.[0-9]{8}-[0-9]{6}(\.(apply|undo|migrate))?$'
date() {
	if [ "$1" = '+%Y%m%d_%H%M%S' ]; then echo '20261122_153012'; else command date "$@"; fi
}
write_conf() { cp "$1" "$CONF"; }
restart_zapret() {
	if [ -e "$T/fail-once" ]; then rm -f "$T/fail-once"; return 1; fi
	return 0
}
run_apply() { do_apply -y -n "$@" > "$T/out"; }
ok() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; cat "$T/out" 2>/dev/null; exit 1; }
candidate="$BASE/last_block.txt"
legacy=$(conf_awk script ytbest)
first=ytbest_20261122_153012
second=${first}_2
cat > "$T/report" <<'EOF'
blockcheck2 ПРИНЯЛ
Новый блок лучше текущего
EOF
seed() { publish_blocktest "$T/report" "$(file_sig "$CONF")" "$(file_sig "$candidate")"; }

printf '%s\n' '--lua-desync=multidisorder:pos=midsld' > "$candidate"
if run_apply; then fail 'missing comparison'; fi
grep -q 'не прошла свежее сравнение' "$T/out" || fail 'missing comparison message'
ok 'untested apply fails with an explanation'
seed
run_apply || fail 'first apply'
[ "$(conf_awk script "$first")" = "$(cat "$candidate")" ] &&
	[ "$(state_get SECTION)" = "$first" ] || fail 'first strategy content'
ok 'first apply creates a dated strategy and records its name'
[ "$(conf_awk script ytbest)" = "$legacy" ] &&
	[ "$(conf_awk list | awk '$1=="ytbest"{print $2}')" = 0 ] || fail 'legacy strategy'
ok 'the existing ytbest strategy stays unchanged and is disabled'
cp "$CONF" "$T/first.conf"
cp "$BASE/apply.state" "$T/first.state"
cp "$BASE/apply.after" "$T/first.after"

printf '%s\n' '--lua-desync=fakedsplit:pos=midsld' > "$candidate"
if run_apply; then fail 'changed candidate'; fi
cmp -s "$CONF" "$T/first.conf" || fail 'changed candidate modified configuration'
ok 'a new file cannot reuse the previous comparison'
seed
touch "$T/fail-once"
if run_apply; then fail 'failed service restart reported success'; fi
cmp -s "$CONF" "$T/first.conf" && cmp -s "$BASE/apply.state" "$T/first.state" &&
	cmp -s "$BASE/apply.after" "$T/first.after" || fail 'rollback state'
ok 'a failed repeat apply restores the config and preserves earlier rollback'

run_apply || fail 'verified second apply'
[ "$(conf_awk script "$second")" = "$(cat "$candidate")" ] &&
	[ "$(conf_awk script "$first")" = '--lua-desync=multidisorder:pos=midsld' ] &&
	[ "$(state_get OFF)" = "$first" ] || fail 'second strategy content'
ok 'two applies in the same second get unique names and retain the first block'
[ "$(conf_awk list | awk '$2==1 && $3==1{print $1}')" = "$second" ] &&
	[ "$(conf_awk list | awk '$1=="Discord_copy_copy"{print $2}')" = 1 ] || fail 'other sections'
ok 'second apply keeps a single YouTube strategy and leaves Discord enabled'
backup=$(sed -n 's/^BK=//p' "$BASE/apply.state")
cmp -s "$backup" "$T/first.conf" || fail 'backup of previous strategy'
ok 'successful second apply records the previous strategy for undo'

cp "$candidate" "$T/same.txt"
count=$(ls "$BASE/backup" | wc -l)
run_apply "$T/same.txt" && grep -q 'уже используется' "$T/out" &&
	[ "$(ls "$BASE/backup" | wc -l)" = "$count" ] || fail 'identical apply'
ok 'an identical strategy leaves the config and backups alone'

do_undo -y > "$T/out" && cmp -s "$CONF" "$T/first.conf" &&
	[ "$(conf_awk list | awk '$2==1 && $3==1{print $1}')" = "$first" ] || fail 'undo exact snapshot'
ok 'undo restores the immediately previous dated strategy'
