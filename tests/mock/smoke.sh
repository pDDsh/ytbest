#!/bin/sh
# Smoke test: sh tests/mock/smoke.sh  (from repo root; needs busybox)
. tests/mock/env.sh
cp "$YTB_T/zapret2.orig" "$YTB_T/zapret2"; rm -rf "$YTB_T/run"/* "$YTB_BASE"/backup "$YTB_BASE"/apply.* "$YTB_BASE"/check.*
printf 'rr1---sn-soft1.googlevideo.com\nrr1---sn-ixh7yn7e.googlevideo.com\n' > "$YTB_BASE/nodes.txt"
cp candidates.txt candidates.extra.txt "$YTB_BASE/"
"$YTB_INIT" start; sleep 1
busybox sh -n "$S" && echo "syntax ok"
echo 50 > "$YTB_T/hardrate"; busybox sh "$S" check -n 10 --save | tail -2
echo 0 > "$YTB_T/hardrate"; busybox sh "$S" check | tail -2
echo 50 > "$YTB_T/hardrate"; busybox sh "$S" apply -y "$YTB_T/block.txt" | tail -3
busybox sh "$S" undo; cmp "$YTB_T/zapret2" "$YTB_T/zapret2.orig" && echo "undo restored config"
YTB_CONF=$YTB_T/edge busybox sh "$S" _conf list
