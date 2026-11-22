#!/bin/sh
# Узкие проверки защиты от применения устаревшего кандидата (ytbest 1.4.2).
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
SCRIPT="$ROOT/ytbest.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/ytbest-guard.XXXXXX")
trap 'rm -rf "$T"' EXIT HUP INT TERM
BASE="$T/base"; CONF="$T/zapret2"
mkdir -p "$BASE"
printf '%s\n' 'config strategy youtube' > "$CONF"
printf '%s\n' '--lua-desync=multidisorder:pos=midsld' > "$BASE/last_block.txt"
file_sig() { [ -f "$1" ] && sha256sum "$1" 2>/dev/null | cut -d' ' -f1; }
eval "$(sed -n '/^iphone_candidate() {/,/^}/p; /^candidate_apply_allowed() {/,/^}/p' "$SCRIPT")"
sign_state() {
	{
		echo "CONF_SIG=$(file_sig "$CONF")"
		echo "BLOCK_SIG=$(file_sig "$BASE/last_block.txt")"
		echo "REPORT_SIG=$(file_sig "$BASE/last_blocktest.txt")"
	} > "$BASE/last_blocktest.state"
}
write_state() {
	printf '%s\n' 'blockcheck2 ПРИНЯЛ' 'Новый блок лучше текущего' > "$BASE/last_blocktest.txt"
	sign_state
}
pass() { candidate_apply_allowed "$BASE/last_block.txt" || { echo "FAIL: $1"; exit 1; }; echo "PASS: $1"; }
reject() { if candidate_apply_allowed "$BASE/last_block.txt"; then echo "FAIL: $1"; exit 1; else echo "PASS: $1"; fi; }

write_state; pass 'fresh accepted candidate'
printf '%s\n' 'config strategy changed' > "$CONF"; reject 'changed config'; printf '%s\n' 'config strategy youtube' > "$CONF"; write_state
printf '%s\n' '--lua-desync=fakedsplit:pos=midsld' > "$BASE/last_block.txt"; reject 'changed candidate'; write_state
rm -f "$BASE/last_blocktest.state"; reject 'missing comparison metadata'; write_state
printf '%s\n' 'blockcheck2 НЕ ПРИНЯЛ' 'Новый блок лучше текущего' > "$BASE/last_blocktest.txt"; sign_state; reject 'format not accepted'; write_state
printf '%s\n' 'blockcheck2 ПРИНЯЛ' 'Разница в пределах шума' > "$BASE/last_blocktest.txt"; sign_state; reject 'candidate not better'; write_state
printf '%s\n' 'report replaced' >> "$BASE/last_blocktest.txt"; reject 'report changed after comparison'; write_state
candidate_apply_allowed "$T/manual.txt" || { echo 'FAIL: manual file path'; exit 1; }; echo 'PASS: explicit manual file path'
printf '%s\n' 'config strategy youtube' 'option more 1' > "$CONF"; reject 'config changed after comparison'; printf '%s\n' 'config strategy youtube' > "$CONF"; write_state
printf '%s\n' '--lua-desync=multidisorder:pos=midsld' '--in-range=x' > "$BASE/last_block.txt"; reject 'candidate changed after comparison'
