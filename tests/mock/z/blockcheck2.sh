#!/bin/sh
# mock blockcheck2: TLS1.3 only
D=$DOMAINS; R=${REPEATS:-1}
echo "* checking system"; echo "CURL=$CURL"
echo "* curl_test_https_tls13 ipv4 $D"
echo "- checking without DPI bypass"
case "$D" in *open*) echo '!!!!! AVAILABLE !!!!!' ;; *) i=0; while [ $i -lt $R ]; do i=$((i+1)); echo "[attempt $i] curl: (28) Connection timed out after 2500 milliseconds"; done; echo "UNAVAILABLE code=28";; esac
echo; echo "preparing nfqws2 redirection"; echo; echo "* script : custom/10-list.sh"
grep -vE '^(#|$)' "$LIST_HTTPS_TLS13" | while IFS= read -r L; do
  echo "- curl_test_https_tls13 ipv4 $D : nfqws2 $L"
  h=$(echo "$D$L" | md5sum | cut -c1-4); p=$(( 0x$h % 95 ))
  case "$D" in *soft*) p=100;; www.youtube.com) case "$L" in *multidisorder*) p=100;; *) p=0;; esac;; esac
  case "$L" in *lua-init*circular*multidisorder:pos=midsld:strategy=1*) p=80;; *lua-init*) p=55;; esac
  case "$L" in *badsum*) p=0;; esac
  [ "$MOCK_HARSH" = 3 ] && case "$L" in *lua-init*) ;; *fakedsplit:pos=midsld:tcp_seq=-10000*|*host+1:tcp_md5*) p=80;; *) p=0;; esac   # p=0: main pool must stay < 50 % (p=5 was flaky)
  [ "$MOCK_HARSH" = 2 ] && case "$L" in *lua-init*) ;; *seqovl=1*) p=90;; *) p=$((p / 5));; esac
  [ "$MOCK_HARSH" = 1 ] && case "$L$D" in *lua-init*|*soft*) ;; *tcp_seq=-10000*googlevideo*) p=85;; *googlevideo*) p=$((p / 4));; esac
  i=0; c=0
  while [ $i -lt $R ]; do i=$((i+1)); n=$(( $(od -An -N1 -tu1 /dev/urandom) * 100 / 256 ))
    if [ $n -lt $p ]; then echo "[attempt $i] AVAILABLE"; else echo "[attempt $i] curl: (28) Connection timed out after 2500 milliseconds"; c=1; fi; done
  [ $c = 0 ] && echo '!!!!! AVAILABLE !!!!!' || echo "UNAVAILABLE code=28"
done
echo "clearing nfqws2 redirection"
sleep 0.2
