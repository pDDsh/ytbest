#!/bin/sh
# Изолированная проверка подготовки: используются временные файлы и вымышленные ступени.
set -eu
cd "$(dirname "$0")/../.."
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
for fn in iphone_build iphone_candidate iphone_search_block iphone_mark valid_block candidate_apply_allowed file_sig; do
	case "$fn" in file_sig) grep '^file_sig()' ytbest.sh ;;
		*) sed -n "/^$fn() {/,/^}/p" ytbest.sh ;;
	esac
done > "$T/functions"
. "$T/functions"
cat > "$T/current" <<'EOF'
--lua-desync=circular:fails=2
--payload=tls_client_hello
--lua-desync=method-a:strategy=1
--lua-desync=method-b:strategy=2
--lua-desync=method-c:strategy=2
--lua-desync=method-d:strategy=3
EOF
iphone_build "$T/current" > "$T/iphone"
awk 'NR == 3 { if ($0 !~ /method-a:strategy=1$/) exit 1 }
     NR == 4 { if ($0 !~ /^--lua-desync=multidisorder:.*:strategy=2$/) exit 1 }
     NR == 5 { if ($0 !~ /method-b:strategy=3$/) exit 1 }
     NR == 6 { if ($0 !~ /method-c:strategy=3$/) exit 1 }
     NR == 7 { if ($0 !~ /method-d:strategy=4$/) exit 1 }
     END { if (NR != 7) exit 1 }' "$T/iphone"
rc=0; iphone_build "$T/iphone" >/dev/null || rc=$?
[ "$rc" -eq 2 ]
sed 's/strategy=3/strategy=5/' "$T/current" > "$T/invalid"
rc=0; iphone_build "$T/invalid" >/dev/null || rc=$?
[ "$rc" -eq 1 ]
sed 's/tls_client_hello/quic_initial/' "$T/current" > "$T/invalid"
rc=0; iphone_build "$T/invalid" >/dev/null || rc=$?
[ "$rc" -eq 1 ]

BASE=$T
CONF=$T/current
block=$T/last_block.txt
report=$T/last_blocktest.txt
cp "$T/iphone" "$block"
bind() {
	printf 'CONF_SIG=%s\nBLOCK_SIG=%s\nREPORT_SIG=%s\n' "$(file_sig "$CONF")" \
		"$(file_sig "$block")" "$(file_sig "$report")" > "$T/last_blocktest.state"
}
measurement() {
	printf 'blockcheck2 ПРИНЯЛ\nновый блок   : %s (50 %%)\nтекущий (example): 12/24 (50 %%)\nРазница в пределах шума\n' "$1" > "$report"
	bind
}
reject() {
	if "$@"; then echo "Unexpected success: $*" >&2; exit 1; fi
}
cp "$T/current" "$T/search"
iphone_search_block "$T/search" > "$T/search.note"
cmp "$T/iphone" "$T/search"
grep -q 'перед сравнением' "$T/search.note"
iphone_search_block "$T/search" > "$T/search.note"
cmp "$T/iphone" "$T/search"
grep -q 'уже есть' "$T/search.note"
head -n 3 "$T/current" > "$T/single"
iphone_search_block "$T/single" > "$T/search.note"
[ "$(wc -l < "$T/single")" -eq 4 ]
tail -1 "$T/single" | grep -q '^--lua-desync=multidisorder:.*:strategy=2$'
reject iphone_search_block "$T/invalid"
reject iphone_search_block "$T/missing"
measurement 12/24
reject candidate_apply_allowed "$block"
iphone_mark "$block" "$(file_sig "$CONF")"
iphone_candidate
candidate_apply_allowed "$block"
measurement 11/24
reject candidate_apply_allowed "$block"
measurement 12/20
reject candidate_apply_allowed "$block"
measurement 12/24
printf '\n' >> "$CONF"
reject iphone_candidate
reject candidate_apply_allowed "$block"
echo '14 iPhone preparation, search and comparison scenarios passed'
