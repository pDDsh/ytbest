# Source from repo root:  . tests/mock/env.sh
# Emulates the router under BusyBox: fake Zapret2 init, nfqws2, blockcheck2, utlscurl, nslookup.
export YTB_T=$(cd "$(dirname "${BASH_SOURCE:-$0}")" 2>/dev/null && pwd)
[ -f "$YTB_T/initmock" ] || YTB_T=$PWD/tests/mock
export YTB_BASE=$YTB_T/base YTB_RUN=$YTB_T/run YTB_CONF=$YTB_T/zapret2 YTB_INIT=$YTB_T/initmock YTB_ZDIR=$YTB_T/z
export YTB_NSLOOKUP=$YTB_T/bin/nslookup
mkdir -p "$YTB_T/bb" "$YTB_T/sbin" "$YTB_T/run"
for a in awk sed grep sort cut head tail tr wc cat cp mv rm mkdir date cmp xargs ls sleep printf setsid kill readlink; do ln -sf "$(command -v busybox)" "$YTB_T/bb/$a"; done
# fake nfqws2: a script (comm = nfqws2). A renamed `sleep` fails where coreutils is multi-call (dispatch on argv[0]).
grep -q ytbest-mock "$YTB_T/sbin/nfqws2" 2>/dev/null || { printf '#!/bin/sh\n# ytbest-mock\nwhile :; do sleep 1; done\n' > "$YTB_T/sbin/nfqws2"; chmod 755 "$YTB_T/sbin/nfqws2"; }
[ -f "$YTB_T/zapret2" ] || cp "$YTB_T/zapret2.orig" "$YTB_T/zapret2"
export PATH=$YTB_T/bb:$YTB_T/bin:$PATH
S=$(cd "$YTB_T/../.." && pwd)/ytbest.sh
# knobs: echo 50 > $YTB_T/hardrate (hard node %), nexthard (applied on restart), okrate; MOCK_HARSH=1|2|3 for fix
