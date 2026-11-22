#!/bin/sh
# Runs the real configuration writer and apply logic with mock services.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
S="$ROOT/ytbest.sh"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
BASE="$T/base"; RUN="$T/run"; CONF="$T/zapret2"; HL=list_hosts_youtube; C_SECT=""; FMT=2
mkdir -p "$BASE/backup" "$RUN"
cp "$ROOT/tests/mock/zapret2.orig" "$CONF"
for fn in conf_awk state_put valid_block file_sig candidate_apply_allowed publish_blocktest apply_input_ok do_apply; do
	eval "$(sed -n "/^$fn() {/,/^}/p" "$S")"
done
busy_other() { return 1; }
backup_now() {
	local path
	path=$(mktemp "$BASE/backup/apply.XXXXXX")
	cp "$CONF" "$path" && echo "$path"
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
[ "$(conf_awk script ytbest)" = "$(cat "$candidate")" ] || fail 'first strategy content'
ok 'first apply creates the ytbest strategy'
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
[ "$(grep -c "^config strategy 'ytbest'" "$CONF")" = 1 ] &&
	[ "$(conf_awk script ytbest)" = "$(cat "$candidate")" ] || fail 'second strategy content'
ok 'second apply changes the block under the same ytbest name'
[ "$(conf_awk list | awk '$2==1 && $3==1{print $1}')" = ytbest ] &&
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
