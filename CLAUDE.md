# CLAUDE.md — ytbest (AI instructions, English; answers to the owner in Russian)

## Owner protocol (short)
- Answers and human-readable docs: **Russian**. AI instructions (this file, prompts): English.
- Owner's long-term memory lives in Google Drive folder «Claude — память», project file
  `ZB and Zapret2 — память.md` (router, ZeroBlock, Zapret2, history). Read it via the Google Drive
  connector when you need context beyond this repo; edit only by: read current file → create
  "1 <name>" in the same folder → trash old → rename. Never duplicate. Folder `_secrets` is owner-only:
  read only with the owner's explicit permission in the current message; never print secret values.
- Before claiming something works: test it (mock below or on the router). If impossible, say
  «Проверить нельзя: <причина>. Нужно: <что>.»
- Model councils: procedure in Drive `Claude — память/Правила памяти/files/совет моделей.md` + `council.py`.
  Ask which models first; ask about Coarena; offer Fable 5.2.

## What this is
`ytbest.sh` — BusyBox ash/awk script for the owner's router that finds and maintains a Zapret2
`circular` strategy block for YouTube. Helpers in Go: `utlscurl` (curl shim with uTLS Chrome
fingerprint; used as `CURL=` for blockcheck2 and directly by `check`) and `ytsniff` (AF_PACKET SNI
sniffer on br-lan,tailscale0).

## Router facts (verified)
- RouteRich (Routerich AX3000 v1), OpenWrt 24.10.8, aarch64, 2 cores, ~490 MB RAM, ~23 MB free flash.
  ZeroBlock 0.8.5, Zapret2 1.0.7-r2 (nfqws2, lua). ISP SkyNet SPb (TSPU). LAN 192.168.1.1. Owner's PC
  browser: Edge; also iPhone (own TLS stack).
- Installed: `/root/ytbest` (ytbest 1.2.3/1.2.4 — owner was installing 1.2.4 on 2026-11-21), symlink
  `/usr/bin/ytbest`; `utlscurl`, `ytsniff` aarch64 binaries there. Also TSPU test (LuCI) and bcw
  (routerich-bcw-manager, blockcheckw 0.8.5) installed.
- `/etc/config/zapret2`: YouTube hostlist list name `list_hosts_youtube`. Strategy sections with it:
  `Test_Claude_copy`, `TestTspuYoutube`, `YoutubeNEWCLAUDE`, `YoutubeNEWCLAUDE_copy`,
  `YoutubeNEWCLAUDE_copy_copy` (**enabled — current main YouTube block, built by ytbest 2026-11-20**).
  Section options: port 443, filter_l3 ipv4, filter_l7 tls, hostlist list_hosts_youtube, protocol tcp,
  multi-line `option script '...'`. Discord: `Discord_copy_copy` (hostlist list_hosts_DiscordTest) — do not touch.
- 2026-11-21 15:37 MSK main block CHANGED (section `ytbest`, applied by `ytbest apply /etc/ytbest/hybrid.txt`): fix found new hard
  nodes (sn-5go7yner, sn-aj5goc-5x, sn-u15hn5-cc); pure fix block (multidisorder:pos=midsld first) was great on PC but iPhone
  did not recover → hybrid = fix ladder + old long multidisorder as step 2, tcpseg step dropped. PC 4K OK, iPhone 4K 25–35 Mbit OK.
  Steps: multidisorder:pos=midsld | multidisorder:pos=1,sniext+1,host+1,midsld-2,midsld,midsld+2,endhost-1 |
  fakedsplit:pos=midsld:tcp_seq=1000000 | fakedsplit:pos=midsld:tcp_md5 | multidisorder:pos=sniext+1,midsld | multidisorder:pos=2,sniext+1,midsld.
  Lesson: fix ranks by uTLS Chrome only; keep an iPhone-proven multidisorder step in the ladder.
- Previous main block (until 2026-11-21 15:24; home: 4K60 buffer 8–11 s, ~0.6 % dropped frames, iPhone OK):
  ```
  --out-range=-s34228
  --in-range=-s5556
  --lua-desync=circular:fails=2:time=60:retrans=3:nld=2:reset
  --in-range=x
  --payload=tls_client_hello
  --lua-desync=fakedsplit:pos=midsld:tcp_seq=1000000:strategy=1
  --lua-desync=multidisorder:pos=1,sniext+1,host+1,midsld-2,midsld,midsld+2,endhost-1:strategy=2
  --lua-desync=multidisorder:pos=2,midsld:seqovl=1:strategy=3
  --lua-desync=fakeddisorder:pos=midsld:tcp_md5:strategy=4
  --lua-desync=fakeddisorder:pos=midsld:tcp_seq=-10000:strategy=5
  --lua-desync=fakedsplit:pos=midsld:tcp_md5:strategy=6
  ```
- `check` baseline 2026-11-21 00:15 (`check -n 20 --save`): www.youtube.com and i.ytimg.com 100 %;
  nodes rr1---sn-u14g55-jj, rr2---sn-i5h7lner, rr5---sn-i5heen7s 100 % (soft); hard node
  rr1---sn-ixh7yn7e 50 % (10-attempt runs gave 40 % and 20 % — noise).
- Router's own traffic goes through Zapret2 (check results confirm). DNS for proxied domains via
  ZeroBlock is fake-IP 198.18.x — check skips those.
- blockcheck2 1.0.7 loads zapret-lib.lua + zapret-antidpi.lua only; circular is in
  `/opt/zapret2/lua/zapret-auto.lua` (present). blockcheck2 test nfqws2 cmdline contains `exit_guard`.
- Tailscale path from owner's work PC ≈10 Mbit/s — 4K tests only at home.

## Domain knowledge
- googlevideo nodes `rrN---sn-XXXX.googlevideo.com`: node identity = `sn-…`. Many are "soft" (any
  strategy passes); a few are "hard" (best lines 40–80 %). ISP cache nodes (non-Google IPs: 78.37.x,
  87.245.x, 178.66.x) are open — never test them.
- TSPU is not adaptive; each failed connection costs ~5–6 s in the browser; circular rotates after 2
  fails in 60 s, nld=2 → shared state for all *.googlevideo.com.
- Browser (uTLS Chrome, ~1.8 KB hello in 2 segments) ranks candidates differently from curl
  (mbedTLS, 1 packet): e.g. multidisorder:pos=midsld curl 12/15 vs browser 6/15.
- Not working on this ISP: wssize/syndata/oob in hostlist profiles; TTL/autottl, tcp_ts, badsum fooling.
  iPhone needs the multidisorder family. Clone-fake / `send` lines gave 0 (real TSPU response).

## Code map (`ytbest.sh`, ~1300 lines)
- Vars overridable for tests: YTB_BASE, YTB_RUN, YTB_ZDIR, YTB_INIT, YTB_CONF, YTB_HOSTLIST, YTB_NSLOOKUP.
- `do_nodes` (sniff → nodes.rank/nodes.txt), `busy_other`, `norm_candidates`, `do_start`/`do_run`
  (full search, curl+browser), `count_log` (exact header match of blockcheck2 log), `analyze`
  (classify nodes, score, greedy coverage ladder, block), `conf_awk` (2-pass uci parser/writer:
  list/script/write; handles quotes, missing enabled, anonymous sections), `valid_block`,
  `resolve4`, `check_one`, `cmp_hosts` (per-address comparison; bad/weak/ok/nooverlap),
  `do_check`, `do_fix` (sniff + lock) → `do_fixrun` (pre-probe, main, extra, recheck, analyze,
  blocktest), `do_apply`, `do_undo`, `restore_zapret` (atomic via mv of FLAG), `on_exit`, `do_stop`.
- 1.3: lock = dir `$RUN/lock.d/{pid,what}` (`take_lock`/`handover_lock`/`release_lock`; holder must be alive and its
  cmdline contain "ytbest", else stale). No flock: nfqws2 started by `$ZINIT` would inherit the fd. `recover`
  (FLAG without live owner → kill own blockcheck2 by `/proc/PID/fd/1` under `$RUN`, start Zapret2, log
  `recover.log`) runs before every command; `_recover` for cron (`watchdog on|off`, `YTB_CRONTAB`).
  `write_conf` (tmp `.<conf>.ytbest-tmp` in /etc/config, sync, cmp, mv; `uci_ok` = `uci -c export`).
  `state_get/state_put` (apply.state key=value, legacy quotes stripped, BK must be `$BASE/backup/zapret2.N`).
  `check_one` writes "ok n ms cut cutbytes big old"; `site_url`; `cut_hosts`; `block_test` (P0.1 acceptance
  line in report), `do_blocktest`/`do_blkrun` (`_blk`), status parsed without `source`.
- Crash-safe results: `persist_init/persist_log/persist_cand/persist_done` copy each finished `$RUN/log.*`
  (bc_run and do_run) + cand.txt + meta to `$BASE/partial/` with sync; previous kept as `partial.prev`;
  `partial_report` re-runs `analyze` with RUN=$PART → `$BASE/partial_block.txt` (`ytbest report partial`).
- utlscurl 1.3: `-w` supports `%{time_total} %{size_download} %{http_code} %{time_appconnect}` (also on errors).
- Data on router: /root/ytbest/{candidates*.txt,nodes.txt,nodes.prev.txt,last_report.txt,
  last_block.txt,check.base,check.last,apply.state,apply.after,backup/}. Runtime: /tmp/ytbest.

## 1.4 packaging + LuCI (branch claude/project-thread-6etri6, PR #2)
- Layout: packaged when script is `/usr/bin/ytbest` (or YTB_PKG=1): data `/etc/ytbest` (700/600), helpers
  `/usr/libexec/ytbest/{ytbest-helper,utlscurl,ytsniff}`, defaults `/usr/share/ytbest/candidates*.txt` (own copy in
  `$BASE` wins), settings `/etc/config/ytbest` read by awk `cfg()` (YTB_YCONF; YTB_* env wins). Manual 1.3 install unchanged.
- New: `-b` background for check/fix/apply/undo/nodes/blocktest (`bg_start` takes lock, `_bg` child takes it over,
  status `state=done kind=… rc=…`; fix/blocktest in bg write their own output to `$RUN/job.log`), `status --json`
  (flat, printf + jesc, no jshn), `backups`, `undo [-y] [NAME]`, `current`, `recover [--start]`, `cleanup-old [--all]`,
  `_migrate` (postinst), `_prerm`, `_cron [off]` (init start/reload/stop). Backups `zapret2.YYYYMMDD-HHMMSS.<apply|undo|migrate>`
  (BK_RE), undo also backs up. check.last header gets ` v=VERDICT fmt=2`; check.hist (20); apply.state `FMT=2`;
  counts.tsv/last_cand.txt/nodes.class/apply.pre/apply.post saved for LuCI; run.log rotated to run.log.1 per job.
- Packages in `openwrt/` (feed dir): `ytbest` (all), `ytbest-helper` (prebuilt Go per GOARCH via `openwrt/prepare.sh`,
  STRIP disabled), `luci-app-ytbest` (plain Makefile, EXTRA_DEPENDS luci-base, rpcd). rpcd plugin
  `/usr/libexec/rpcd/luci.ytbest` (sh+jshn, strict params, only starts jobs); ACL file.read on listed files only.
  JS: `resources/ytbest/common.js` (rpc, banners, next step, progress, poll 3 s) + views overview/search/block/settings.
- Go: single module `src/helper` (packages utlscurl, ytsniff; cmd/ytbest-helper dispatches by argv[0] or subcommand).
  Size: utlscurl has its own minimal HTTP/1.1 + HTTP/2 client (`utlscurl/fetch.go`, unit-tested against net/http in
  `fetch_test.go`, `go test` in CI) instead of net/http+x/net/http2; build `-gcflags=all=-l`. arm64 6.49 → 5.18 MB
  (~2.3 MB on flash with per-4K zlib estimate). utls itself still imports net/http and klauspost/brotli — no further
  cut without forking utls. HTTP/2 against real Google servers not testable from the cloud (proxy forces HTTP/1.1).
- CI `.github/workflows/build.yml`: tests + SDK (openwrt/sdk docker, 24.10.8 ipk ×5 arches, 25.12.6 apk experimental).
- `ytbest first [-t SEC] [-b]` (first launch, for sharing with other users): detached driver `_first` (pid `$RUN/first.pid`,
  state `$RUN/first.state` `step=1|2|9 result=run|ok|fail|stop started= msg=…`, log `$RUN/first.log`; holds no lock, each step
  takes its own): step 1 `YTB_FIRST=1 fix -s` (forces www.youtube.com as hard target unless "open") → `apply -y`; step 2
  `YTB_FIRST=2 fix` (sniff, asks to play a video) → `apply -y` → `check --save`. YTB_FIRST or `option wide_pool 1` appends
  `candidates.wide.txt` (TTL/badsum/hostfakesplit… for other ISPs, unverified) to the extra pool. `stop` kills the driver first.
  status_json: first_running/first_step/first_result/first_msg/first_epoch/wide_pool. rpcd `first_start`. `start` without
  nodes → www.youtube.com. Requires a Zapret2 strategy with hostlist `$HL` (apply inserts next to it; no section creation).
- Helper is optional (ytbest no longer DEPENDS on ytbest-helper). PKG without `$LIBEXEC/ytbest-helper` → HMODE=ram:
  UTLS/SNIFF in `$RUN/helper`; `helper_ensure` (called where UTLS/SNIFF are needed: check, fix, first, blocktest, nodes,
  start browser, selftest) maps DISTRIB_ARCH → GOARCH (arm64/arm/mipsle/amd64), checks MemAvailable ≥ 40 MB and /tmp ≥ 12 MB,
  downloads `<helper_url or github releases/download/v$VER>/ytbest-helper-$GA.gz` (curl, uclient-fetch or wget), verifies
  SHA-256 against `$SHARE/helpers.sha256` (shipped in package ytbest). `ytbest helper [status|get|clean]`, rpcd
  `helper_clean`, status_json `helper` (disk|ram|none) + `mem_avail_kb`. Test knobs: YTB_HELPER_SRC, YTB_RELEASE,
  YTB_MEMINFO, YTB_HSUM. CI job `helpers` builds all GOARCHs once (`prepare.sh helpers` → dist/helpers), packages reuse
  it, release attaches `*.gz` + helpers.sha256. RAM download works only after a `v$VER` GitHub release exists.
- Router install/test steps: `docs/install-1.4.md`.
- Router 2026-11-21 13:00–14:55 MSK (release v1.4.0, ipk installed by hand via scp — the router itself cannot reach github.com:
  ZeroBlock fake-IP 198.18.x, router-originated traffic not proxied → RAM helper download fails there; hint added). Verified:
  migration from /root/ytbest, LuCI 4 tabs on real LuCI, check from LuCI (bg) = baseline, blocktest -c from LuCI 23/24
  (blockcheck2 accepted), undo from LuCI to the migrate backup (uci -c export path OK, undo backup created), selftest,
  watchdog on after install, cleanup-old freed 8.1 MB; flash free 20.5 → 21.9 MB. Not verified: apply, fix/first on the
  router, apk on 25.12, RAM helper download (blocked here).
- Never put the strings "ytbest.sh _" or "utlscurl" in your own shell command lines while running tests: tests
  `pkill -f '[y]tbest.sh _'` / `pkill -f '[u]tlscurl'` kill that shell.

## Testing
`sh tests/mock/smoke.sh`, `sh tests/mock/edge13.sh` (44 cases, 1.3), `sh tests/mock/edge14.sh` (79, 1.4), `sh tests/mock/rpcd.sh` (18, needs jshn from libubox) — BusyBox mock of the router (fake init/nfqws2/blockcheck2/utlscurl/nslookup).
Knobs in `tests/mock/env.sh`. For `fix` tests: `. tests/mock/env.sh; busybox sh $S fix -s` then poll
`$S status`; `MOCK_HARSH=1|2|3` changes mock blockcheck2 pass rates (3 forces the extra pool).
Mock utlscurl knobs: `MOCK_CUT` (% of site fetches cut at 14 KB), `MOCK_OLD=1` (1.2 utlscurl), `MOCK_IMG` (image size).
No real `uci` in the mock — `uci_ok` there only checks non-empty; the `uci -c export` path is verified on the router only.
Note: `busy_other` sees any process whose cmdline contains `blockcheck2.sh` — do not run fix from a shell
command line that contains that string. Regression: analyze output must equal 1.1.2 except wording.

## History
- 1.0–1.1.2 (2026-11-20): search tool, utlscurl, ytsniff, nodes/auto. Block adopted as main.
- 1.2 (2026-11-21): check / fix / apply / undo. 1.2.1–1.2.2: per-address baseline. 1.2.3–1.2.4: fixes
  from two Gemini reviews (uci parsing, nslookup PTR, apply measurement errors, stray nfqws2/ytsniff on
  stop, lock during sniff, thresholds weak≥30, blocktest 0.20, apply n=12, quotes filter, -t validation).
- Gemini's last review: no critical issues left.
- 1.3 (2026-11-21, branch `ytbest-1.3`): all P0 from the council + reduced search in fix (SCR=2, FIN=3, FREP=8).
  Router 2026-11-21 01:30: installed; selftest ok (byte counting); `check` site+image 10/10 full downloads (>64 KB, no cut),
  nodes = baseline; `blocktest -c` — blockcheck2 ACCEPTED the one-line block (3/3 lines recognised, 24 attempts):
  current block 20/24 (www 8/8, sn-u14g55-jj 8/8, sn-ixh7yn7e 4/8). P0.1 verified. Still unverified on router:
  `uci -c export` path (runs on next apply/undo), watchdog cron, recovery after real kill -9.
  Image URL `i.ytimg.com/vi/obSH5F2DYvk/maxresdefault.jpg` (override `YTB_IMG_URL`).
- Gemini review of 1.3 (verified in thread «Получить ревью 1.3 от Gemini», file project-files/ytbest/review/): fixed —
  recover() takes the lock; leftovers (exit_guard, inet zapret) cleaned only when no blockcheck2 and no bcw/TSPU test;
  on_exit kills only own blockcheck2; analyze ladder uses attempt-normalised E[i,h] (equal attempts → identical to
  1.1.2, verified by diff); INT/TERM/HUP traps on every locked command; apply interrupt hints `ytbest undo`.

## Model council 2026-11-21 (transcript: docs/council-2026-11-21-transcript.md)
9 of 13 answered (Gemini/Kimi/Qwen/MiniMax failed with gateway errors). Consensus:
- Do NOT claim "better than analogs". Honest claim: more accurate YouTube ranking for Chrome-like TLS
  and observed hard nodes on this TSPU; no head-to-head comparison done.
- **P0 before ipk (planned as 1.3):**
  1. Verify on router that blockcheck2 accepts a whole circular block in one line with
     `--lua-init=@/opt/zapret2/lua/zapret-auto.lua` (check `^- curl_test_https_tls13` lines in /tmp/ytbest/blk/log.*).
  2. Stream-cut detector: for www.youtube.com / i.ytimg.com success = body bytes ≥ threshold (e.g. 64–256 KB),
     report cut at ~16 KB. utlscurl already reads ≤1 MB — needs `-w %{size_download}` support or a byte
     count output. googlevideo: report honestly "stream not checked" (no signed URL).
  3. Zapret2 recovery after kill -9/OOM: on any ytbest command, if `$RUN/zapret2.was` exists and no ytbest
     process is alive → start Zapret2 (+ optional procd/cron watchdog). Boot already starts Zapret2.
  4. Atomic config write: write tmp in /etc/config, `sync`, `mv`; validate whole config with `uci -c`.
  5. One lock for fix/apply/undo (flock if available, else pid file).
  6. cmp_hosts: match exact host, fall back to `sn-…` group; empty/incomplete measurement must not yield "ok".
  7. apply.state as key=value parsed without `.` (no sourcing).
- Recommended: screening 2 attempts for all candidates, then 8–12 for 3–4 finalists (~30 % fewer probes,
  less noise); skip extra pool unless leader < 50 %.
- Rejected for v1: parallel blockcheckw (OOM/nft risk), shadow mode on router, Discord, cron auto-fix, ASN catalog.
  Later idea (MiMo): run fix from the PC with utlscurl without stopping Zapret2 (different nft path — verify).
- ipk/LuCI design: backend package + luci-app (JS view, not CBI); rpcd/ubus methods with narrow ACL;
  background jobs via procd; config `/etc/config/ytbest`; persistent data `/etc/ytbest/` listed in
  conffiles (migrate from /root/ytbest); temp in /tmp; logs rotated; backups ≤10. Go binaries already
  built with -s -w (utlscurl ~6.4 MB, ytsniff ~1.8 MB).

## Next steps (owner's plan)
1. ~~Implement 1.3~~ done (mock). Owner installs (`docs/update-1.3.md`) and runs selftest, check, `blocktest -c` on router.
2. Give 1.3 to Gemini for review (owner pastes; read its answer from the owner's Chrome tab if asked).
3. Iterate, then build .ipk + LuCI (consider GitHub Actions to build aarch64 binaries and ipk).
4. Owner wants changes he can install himself: deliver update tarballs + exact router commands.
