#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
RUN=$(mktemp -d)
trap 'rm -rf "$RUN"' EXIT
for fn in quic_attempts do_quic_probe report_protocols; do
	eval "$(sed -n "/^$fn() {/,/^}/p" "$ROOT/ytbest.sh")"
done
export PROBE_LOG="$RUN/invocation"
BC="$RUN/mock-bc"
YTB_HTTP3_CURL="$RUN/mock-curl"
cat > "$BC" <<'EOF'
#!/bin/sh
printf '%s\n' "$ENABLE_HTTPS_TLS13 $ENABLE_HTTP3 $DOMAINS $REPEATS $SKIP_PKTWS" > "$PROBE_LOG"
cat <<'LOG'
* curl_test_http3 ipv4 rr1---sn-example.googlevideo.com
- checking without DPI bypass
[attempt 1] AVAILABLE
[attempt 2] curl: timeout
[attempt 3] AVAILABLE
[attempt 4] curl: timeout
UNAVAILABLE code=28
* other protocol
[attempt 1] AVAILABLE
LOG
EOF
cat > "$YTB_HTTP3_CURL" <<'EOF'
#!/bin/sh
echo "Features: IPv6 SSL ${TEST_HTTP3:-}"
EOF
chmod +x "$BC" "$YTB_HTTP3_CURL"
export TEST_HTTP3=HTTP3
: > "$RUN/sniff.tsv"
[ "$(do_quic_probe)" = 'unknown 0 0' ]
printf '%s\n' '1	rr1---sn-example.googlevideo.com	1.2.3.4	1	0' > "$RUN/sniff.tsv"
[ "$(do_quic_probe)" = 'not-seen 0 0' ] && [ ! -e "$PROBE_LOG" ]
printf '%s\n' '1	rr1---sn-example.googlevideo.com	1.2.3.4' > "$RUN/sniff.tsv"
[ "$(do_quic_probe)" = 'old-helper 0 0' ]
printf '%s\n' '1	rr1---sn-example.googlevideo.com	1.2.3.4	0	1' > "$RUN/sniff.tsv"
TEST_HTTP3='' do_quic_probe > "$RUN/quic.result"
[ "$(cat "$RUN/quic.result")" = 'no-client 0 0' ] && [ ! -e "$PROBE_LOG" ]
report_protocols | grep -q 'tcp=0 quic=1 q_state=no-client'
printf '%s\n' '2	rr1---sn-example.googlevideo.com	1.2.3.4	1	1' > "$RUN/sniff.tsv"
do_quic_probe > "$RUN/quic.result"
[ "$(cat "$PROBE_LOG")" = '0 1 rr1---sn-example.googlevideo.com 4 1' ]
report_protocols | grep -q 'tcp=1 quic=1 q_state=measured q_ok=2 q_total=4'
printf '%s\n' '2	rr1---sn-example.googlevideo.com.invalid	1.2.3.4	1	1' > "$RUN/sniff.tsv"
[ "$(do_quic_probe)" = 'not-seen 0 0' ]
echo "7 protocol detection and blockcheck2 scenarios passed"
