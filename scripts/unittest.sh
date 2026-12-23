#!/usr/bin/env bash
# compiler/ の単体テスト（`sober test` — _test.sober を持つ package を全部。cwd = compiler/ — import は compiler/ 相対）と std の black-box テスト（testdata/stdtest）。
# 加えて各 package のテストのビルドが検査に通ること（check --test — analyzer → 検査器）。fail = 0 がゲート
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SOBER=${SOBER:-$ROOT/bin/sober}
cd "$ROOT/src/compiler"
pkgs=()
for d in */; do
    d=${d%/}
    compgen -G "$d/*_test.sober" > /dev/null && pkgs+=("$d")
done
fail=0
# 通るはずの実行: 出力は捨てるが、落ちたら落ちたテストの行と出力の末尾をゲートのログに残す（揺れをあとから特定できるように）
ut_pass() {
    local o
    o=$(mktemp)
    if "$@" > "$o" 2>&1; then rm -f "$o"; return 0; fi
    grep -E '^(FAIL|assert failed|panic)' "$o" | head -20 | sed 's/^/  | /'
    tail -5 "$o" | sed 's/^/  | /'
    rm -f "$o"
    return 1
}
# テスト1本の時間の上限（秒）: `sober test` はテスト1本を1つのプロセス（<作業の場所>/t TestXxx …）で走らせる。越えたら名前を出して止める
# （止まったテストは失敗として数えられる）。上限が無いと、眠ったまま起きないテストが、待ち行列の枠を持ち続ける。UT_TEST_MAX は見張り自身の試験用
UT_TEST_MAX=${UT_TEST_MAX:-300}
ut_watch() { # $1 = このスクリプトのpid（子孫のテストだけを見る）
    while sleep 5; do
        kill -0 "$1" 2> /dev/null || return
        ps -eo pid=,ppid=,etimes=,args= | awk -v top="$1" -v lim="$UT_TEST_MAX" '
            { pp[$1] = $2; if ($3 > lim && $4 ~ /\/t$/ && $5 ~ /^Test/) { c[$1] = $5; e[$1] = $3 } }
            END { for (p in c) { q = p; while (q > 1 && q != top) q = pp[q]; if (q == top) print p, c[p], e[p] } }' |
            while read -r p t e; do echo "FAIL: $t ran for more than ${UT_TEST_MAX} s (${e} s) and was killed"; kill -9 "$p" 2> /dev/null; done
    done
}
ut_watch $$ &
UT_WATCH=$!
trap 'kill $UT_WATCH 2> /dev/null' EXIT
[ "${#pkgs[@]}" -gt 0 ] || { echo "unittest: no package has _test.sober"; exit 1; }
# std の black-box の表駆動テスト（testdata/stdtest — cwd = ルート。std の中に置くと import が循環する: 補間 → std/strings・std/testing → std/io → std/utf8）
spkgs=()
for d in "$ROOT"/testdata/stdtest/*/; do d=${d%/}; spkgs+=("testdata/stdtest/${d##*/}"); done
# stdの中の _test.sober（white-box — stdの内側の実装〔std/internal/…〕を見る検査: std/tlsのhsの拒否・Goとの往復の再生・状態機械。cwd = ルート — @embedはルート相対）
ipkgs=()
for d in $(cd "$ROOT/src" && find std -name '*_test.sober' -printf '%h\n' | sort -u); do ipkgs+=("$d"); done
# check --test（テストのビルドが検査に通る事）: 判定はワーカー数に依らない（selfpar の網）ので、UT_JOBS 本（既定4）ずつ並べ、各々を SOBER_WORKERS=4 で回す。
# 落ちた行は元の順で出す。$1 = cwd・残り = package
ut_checks() {
    local dir=$1 d i=0 p pids=()
    shift
    d=$(mktemp -d)
    for p in "$@"; do
        while [ "$(jobs -rp | grep -vx "$UT_WATCH" | wc -l)" -ge "${UT_JOBS:-4}" ]; do wait -n; done
        ( cd "$dir" && SOBER_WORKERS=4 "$SOBER" check "$p" --test > /dev/null 2> "$d/$i.err" || echo "FAIL: check --test $p" > "$d/$i.fail" ) &
        pids+=($!); i=$((i + 1))
    done
    for p in "${pids[@]}"; do wait "$p"; done
    for ((i = 0; i < $#; i++)); do cat "$d/$i.err"; [ -f "$d/$i.fail" ] && { cat "$d/$i.fail"; fail=1; }; done
    rm -rf "$d"
}
# --part plain = 素のテストだけ（ゲート unittest）・mut = ミュータントと別の構成の実行だけ・mut1 / mut2 = その前半 / 後半（ゲート unittest_mut / unittest_mut2）・既定 = 両方
part=${2:-all}; [ "${1:-}" = --part ] || part=all
if [ "$part" = all ] || [ "$part" = plain ]; then
    ut_checks "$ROOT/src/compiler" "${pkgs[@]}"
    ut_checks "$ROOT" "${spkgs[@]}" "${ipkgs[@]}"
    "$SOBER" test "${pkgs[@]}" || fail=1
    cd "$ROOT"
    "$SOBER" test "${spkgs[@]}" || fail=1
    # SOBER_MUX_POISON=1: 返した溜めのチャンクを塗る（返した後に読む・送る道 — 集める送りが参照する本文を送りの前に返す、など — が壊れたバイトとして見える）
    [ "${#ipkgs[@]}" -eq 0 ] || SOBER_MUX_POISON=1 "$SOBER" test "${ipkgs[@]}" || fail=1
    if [ "$part" = plain ]; then
        echo "unittest: ${#pkgs[@]} compiler packages (${pkgs[*]}) + ${#spkgs[@]} std packages + ${#ipkgs[@]} std white-box — plain runs only (mutants: unittest_mut), fail=$fail"
        [ "$fail" = 0 ]; exit
    fi
else
    # 下のミュータントの実行は、落ちれば捕まえたと数える。テストが建たない package では、落ちたことを捕まえたことと見分けられないので、先に建つ事を見る
    # （素のテストが通る事はゲート unittest が見る — 同じ組で走る）
    ut_checks "$ROOT/src/compiler" "${pkgs[@]}"
    ut_checks "$ROOT" "${ipkgs[@]}"
fi
cd "$ROOT"
# ここまでで落ちていれば、下のミュータントと別の構成の実行はしない: テストが建たないpackageでは、落ちたことをミュータントを捕まえたことと見分けられず、
# 建たないビルドを数十回くり返す
[ "$fail" = 0 ] || { echo "unittest: the plain run failed, mutant runs skipped, fail=1"; exit 1; }
# 前半（--part mut1 — ゲート unittest_mut）: 経路の表の木まで
if [ "$part" != mut2 ]; then
# ミュータント112（lease_op 12がTLSの受けの持ち越しの席を格納場所の深度でなく今の深度に確保する）をstd/tlsのTestNetConnが捕まえる
SOBER_TEST_RT_MUTANT=112 "$SOBER" test --fresh --run TestNetConn std/tls > /dev/null 2>&1 && { echo "FAIL: mutant 112 (lease_op 12 allocates the TLS carry seat at the current depth) was not caught by TestNetConn"; fail=1; }
# 240 = lease_op 12が席を記録した深度に確保する。std/tlsのopenConnが記録するのは自分のregionの深度で、openConnが返ると死ぬ
SOBER_TEST_RT_MUTANT=240 "$SOBER" test --fresh --run TestNetConnOpen std/tls > /dev/null 2>&1 && { echo "FAIL: mutant 240 (lease_op 12 allocates the TLS carry seat at the recorded depth) was not caught by TestNetConnOpen"; fail=1; }
SOBER_TEST_RT_MUTANT=114 "$SOBER" test --fresh --run TestH2Conns std/http/server > /dev/null 2>&1 && { echo "FAIL: mutant 114 (a plain spawn counts a task on the pool node — conns: fills with HTTP/2 stream children) was not caught by TestH2Conns"; fail=1; }
SOBER_TEST_RT_MUTANT=113 "$SOBER" test --fresh --run TestH2ChildDeath std/http/server > /dev/null 2>&1 && { echo "FAIL: mutant 113 (a dead HTTP/2 stream child does not set its dead-slot bit) was not caught by TestH2ChildDeath"; fail=1; }
SOBER_TEST_RT_MUTANT=129 "$SOBER" test --fresh --run TestDieAfterFin std/internal/mux > /dev/null 2>&1 && { echo "FAIL: mutant 129 (posting a stream child's last signal does not clear its death mark) was not caught by TestDieAfterFin"; fail=1; }
# 193 = 昇格前の遅延の子がmainのTCBの上でmainの深度ごとの固定のスロットを取る（直す前の形 — 子どうしが同じ番地を取り、眠った子の値が上書きされる）
# 検出はTestLazyMainSlot（並びをspawnと合図で決める — ワーカー1本では遅延の子を作らないので2本以上）。TestH2LazyAllocはHTTP/2の経路の再現で、並びが客の送りの間隔に依るので検出には使わない
SOBER_WORKERS=4 SOBER_TEST_RT_MUTANT=193 "$SOBER" test --fresh --run TestLazyMainSlot std/internal/mux > /dev/null 2>&1 && { echo "FAIL: mutant 193 (a lazy child on the main task takes the main task's fixed slot) was not caught by TestLazyMainSlot"; fail=1; }
# 要求の塊の持ち主（照合のbuild 161〜163 — 持ち主以外が返す・持ち主の終わりより前に返る・渡した塊が子へ移らないとexit 103）: 161（照合だけ）はHTTP/2とmuxのテストが全部通る。
# 162（参照を渡した直後に返す）・163（task_newが親の渡しを消さない）は照合が止め、164（taskの終わりで返さない）はTestBlobOwnの溜めの数えが捕まえる
SOBER_TEST_RT_MUTANT=161 ut_pass "$SOBER" test --fresh std/internal/mux std/http/server || { echo "FAIL: blob owner check build 161 broke std/internal/mux or std/http/server"; fail=1; }
for m in 162 163; do
    o=$(SOBER_TEST_RT_MUTANT=$m "$SOBER" test --fresh --run TestBlobOwn std/internal/mux 2>&1)
    [[ "$o" == *"exit 103"* ]] || { echo "FAIL: mutant $m (blob owner) was not stopped by the check build"; fail=1; }
done
# 直の受け（昇格前の子の終わりの合図を直の列へ）: 子を先に走らせる配置はM:Nにだけあるので、ワーカー4で走らせる（ゲートの既定はワーカー1）。
# direct-nosplice = 独立したtaskへの切り替え（promote）のときに直接のキューを通常のキューへ繋がない・direct-noslot = 直接のキューへ積むときにスロットの数えを見ない・
# direct-slotset = 直接のキューへ積むときにスロットの数えを足さずに1にする・166 = 通常のキューより先に直接のキューを取る
SOBER_WORKERS=4 ut_pass "$SOBER" test --run TestDirect std/internal/mux || { echo "FAIL: TestDirect* (direct list) failed with SOBER_WORKERS=4"; fail=1; }
# HTTP/2のストリームの子が直接のキューへ積む経路と切り替え（promote）の経路は、ワーカーが複数のときだけ通る。HTTP/2のテストがその経路を通ってクライアントへ同じものを返すことを、ワーカー4で見る
SOBER_WORKERS=4 ut_pass "$SOBER" test --run TestH2Direct std/http/server || { echo "FAIL: TestH2Direct* (HTTP/2 children on the direct queue) failed with SOBER_WORKERS=4"; fail=1; }
# ringへの提出の数え: 照合のビルド254では、提出の列の残りと未提出の数がいつも同じ（リングを使うstdのテスト全部で見る）。255 = 未提出の数を書く前に、期限の見回りがタイマーのSQEを積む
# （数が1つ少ないまま残り、最後に積んだ送りや受けが提出されず、待つtaskが起きない）
SOBER_WORKERS=4 SOBER_TEST_RT_MUTANT=254 ut_pass "$SOBER" test --fresh std/net std/tls std/internal/mux std/http/server || { echo "FAIL: std/net, std/tls, std/internal/mux or std/http/server failed in the submission count check build 254"; fail=1; }
o=$(SOBER_WORKERS=4 SOBER_TEST_RT_MUTANT=255 "$SOBER" test --fresh --run TestH2DirectSame std/http/server 2>&1)
[[ "$o" == *"exit 103"* ]] || { echo "FAIL: mutant 255 (an SQE queued before the unsubmitted count is stored) was not stopped by the check build"; fail=1; }
SOBER_WORKERS=4 SOBER_TEST_RT_MUTANT=direct-nosplice "$SOBER" test --fresh --run TestDirectPromote std/internal/mux > /dev/null 2>&1 && { echo "FAIL: mutant direct-nosplice (promotion does not move the direct queue in front of later messages) was not caught by TestDirectPromote"; fail=1; }
SOBER_WORKERS=4 SOBER_TEST_RT_MUTANT=direct-noslot "$SOBER" test --fresh --run TestDirectSlot std/internal/mux > /dev/null 2>&1 && { echo "FAIL: mutant direct-noslot (the direct queue ignores the one-data-message-per-slot count) was not caught by TestDirectSlot"; fail=1; }
SOBER_WORKERS=4 SOBER_TEST_RT_MUTANT=direct-slotset "$SOBER" test --fresh --run TestDirectSlot std/internal/mux > /dev/null 2>&1 && { echo "FAIL: mutant direct-slotset (the direct queue sets the slot count to 1 instead of adding 1) was not caught by TestDirectSlot"; fail=1; }
SOBER_WORKERS=4 SOBER_TEST_RT_MUTANT=direct-slotset "$SOBER" test --fresh --run TestH2StaticHandOffCut std/http/server > /dev/null 2>&1 && { echo "FAIL: mutant direct-slotset was not caught by TestH2StaticHandOffCut"; fail=1; }
SOBER_WORKERS=4 SOBER_TEST_RT_MUTANT=166 "$SOBER" test --fresh --run TestDirectOrder std/internal/mux > /dev/null 2>&1 && { echo "FAIL: mutant 166 (take reads the direct list before the locked list) was not caught by TestDirectOrder"; fail=1; }
# 記録の持ち主が積む（入場できずに縮退した子が接続のtaskの上で走る形）: 200 = 持ち主でも枠を待つ（自分を待って止まる — TestOwnerSlotの期限で落ちる）・
# 201 = 持ち主でも溜めの空きを待つ（TestOwnerPoolFull）
SOBER_TEST_RT_MUTANT=200 "$SOBER" test --fresh --run TestOwnerSlot std/internal/mux > /dev/null 2>&1 && { echo "FAIL: mutant 200 (the record's owner waits for its own slot) was not caught by TestOwnerSlot"; fail=1; }
SOBER_TEST_RT_MUTANT=201 "$SOBER" test --fresh --run TestOwnerPoolFull std/internal/mux > /dev/null 2>&1 && { echo "FAIL: mutant 201 (the record's owner waits for pool space) was not caught by TestOwnerPoolFull"; fail=1; }
# 参照の合図の世代の確かめ（op 77）: 236 = 世代を見ない（使い回された範囲から写した中身を送る — TestH2StaticStale）
SOBER_TEST_RT_MUTANT=236 "$SOBER" test --fresh --run TestH2StaticStale std/http/server > /dev/null 2>&1 && { echo "FAIL: mutant 236 (a reference signal ignores its generation) was not caught by TestH2StaticStale"; fail=1; }
# Staticの置き場のmemory: を根の台帳の固定の項に足す（lease_op 15）: 211 = 足さない（TestMemoryMax）
SOBER_TEST_RT_MUTANT=anchor-give-skip "$SOBER" test --fresh --run TestH2StaticHandOff std/http/server > /dev/null 2>&1 && { echo "FAIL: mutant anchor-give-skip (the HTTP/2 connection does not give back a seat its child handed over) was not caught by TestH2StaticHandOff"; fail=1; }
SOBER_TEST_RT_MUTANT=anchor-give-twice "$SOBER" test --fresh --run TestH2StaticHandOff std/http/server > /dev/null 2>&1 && { echo "FAIL: mutant anchor-give-twice (the HTTP/2 connection gives a handed seat back twice) was not caught by TestH2StaticHandOff"; fail=1; }
SOBER_TEST_RT_MUTANT=h2-reset-active "$SOBER" test --fresh --run TestH2CancelReopen std/http/server > /dev/null 2>&1 && { echo "FAIL: mutant h2-reset-active (the HTTP/2 connection keeps counting a cancelled stream toward its concurrent streams) was not caught by TestH2CancelReopen"; fail=1; }
SOBER_TEST_RT_MUTANT=h2-slots-full "$SOBER" test --fresh --run TestH2SlotsTo std/http/server > /dev/null 2>&1 && { echo "FAIL: mutant h2-slots-full (the HTTP/2 connection takes the columns of every slot up front) was not caught by TestH2SlotsTo"; fail=1; }
SOBER_TEST_RT_MUTANT=h2-slots-forget "$SOBER" test --fresh --run TestH2SlotsGrow std/http/server > /dev/null 2>&1 && { echo "FAIL: mutant h2-slots-forget (the HTTP/2 connection loses the send windows when the slot columns grow) was not caught by TestH2SlotsGrow"; fail=1; }
SOBER_TEST_RT_MUTANT=h2-wait-nocompact "$SOBER" test --fresh --run TestH2WaitCompact std/http/server > /dev/null 2>&1 && { echo "FAIL: mutant h2-wait-nocompact (the HTTP/2 wait queue overwrites live entries when cancelled ones fill it) was not caught by TestH2WaitCompact"; fail=1; }
SOBER_TEST_RT_MUTANT=h2-slot-refuse-count "$SOBER" test --fresh --run TestH2SlotShortNoClose std/http/server > /dev/null 2>&1 && { echo "FAIL: mutant h2-slot-refuse-count (the HTTP/2 connection spends its reset budget on REFUSED_STREAM for a slot shortage) was not caught by TestH2SlotShortNoClose"; fail=1; }
SOBER_TEST_RT_MUTANT=anchor-nomark "$SOBER" test --fresh --run TestHandOffKeepsHeld std/internal/fcache > /dev/null 2>&1 && { echo "FAIL: mutant anchor-nomark (the static cache's anchor does not put its mark on the lease chain) was not caught by TestHandOffKeepsHeld"; fail=1; }
# 置き場の続けて引く口（Begin・GetIn・End）: fcache-end-keep = Endが席を返さない（TestBeginSameAsGet — 窓の64席が埋まり外れが増える）
SOBER_TEST_RT_MUTANT=fcache-end-keep "$SOBER" test --fresh --run TestBeginSameAsGet std/internal/fcache > /dev/null 2>&1 && { echo "FAIL: mutant fcache-end-keep (the static cache keeps the seat after a run of lookups) was not caught by TestBeginSameAsGet"; fail=1; }
# HTTP/2のヘッダのブロックのメモ（複数のエントリ）: memo-nogen = エントリが表の世代を見ずに当たる（TestMemoMultiGen）・memo-wrongentry = 当たりが別のエントリのテキストを返す（TestMemoMultiCycle）
SOBER_TEST_RT_MUTANT=memo-nogen "$SOBER" test --fresh --run TestMemoMultiGen std/http/server > /dev/null 2>&1 && { echo "FAIL: mutant memo-nogen (an HTTP/2 header-block memo entry hits without checking the table generation) was not caught by TestMemoMultiGen"; fail=1; }
SOBER_TEST_RT_MUTANT=memo-wrongentry "$SOBER" test --fresh --run TestMemoMultiCycle std/http/server > /dev/null 2>&1 && { echo "FAIL: mutant memo-wrongentry (an HTTP/2 header-block memo hit returns another entry's text) was not caught by TestMemoMultiCycle"; fail=1; }
SOBER_TEST_RT_MUTANT=anchor-unanchor-first "$SOBER" test --fresh --run TestH2StaticHandOffCut std/http/server > /dev/null 2>&1 && { echo "FAIL: mutant anchor-unanchor-first (the HTTP/2 connection gives its anchor back before the handed seats) was not caught by TestH2StaticHandOffCut"; fail=1; }
# TLSの接続の受けの浅い待ち（F-tlspark1）: ワーカー2・ringの経路で、測る接続がringの経路で待つ回が来るまで張り直して形を見る。park-always-deep = 浅い待ちにできる点でも深い待ちにする
SOBER_WORKERS=2 ut_pass "$SOBER" test --fresh --run TestTlsParkShallowRing std/http/server || { echo "FAIL: TestTlsParkShallowRing failed with SOBER_WORKERS=2"; fail=1; }
SOBER_WORKERS=2 SOBER_TEST_RT_MUTANT=park-always-deep "$SOBER" test --fresh --run TestTlsParkShallowRing std/http/server > /dev/null 2>&1 && { echo "FAIL: mutant park-always-deep (a connection that can park shallow parks deep) was not caught by TestTlsParkShallowRing"; fail=1; }
# 待ち受けのループの本数: lsn-count-each = Serveのlistenerがそろう前に、1本ごとに本数へ足す（並んで始まる別のServeが途中の本数を読む）
SOBER_TEST_RT_MUTANT=lsn-count-each "$SOBER" test --fresh --run TestLoopCountWhole std/internal/conn > /dev/null 2>&1 && { echo "FAIL: mutant lsn-count-each (a partly registered Serve shows in the listen loop count) was not caught by TestLoopCountWhole"; fail=1; }
SOBER_TEST_RT_MUTANT=lsn-cap "$SOBER" test --fresh --run TestRegistryHoldsAll std/internal/conn > /dev/null 2>&1 && { echo "FAIL: mutant lsn-cap (listeners beyond 256 are left out of the registry) was not caught by TestRegistryHoldsAll"; fail=1; }
# 経路の表の木（F-tblcost1）: 辿る順を :name → 静的 にする・pathが尽きた節点で *name の0個の一致を先に見る・HEADの外れでGETを辿らない
# 捕まえた = テストが assert で落ちた（exit 101）。CPU の上限（ulimit -t 600 — 混雑で伸びる時間でなく、回り続けた量で切る）か見張りで殺された回は、
# 捕まえたと数えず、理由つきで落とす
for m in tbl-param-first tbl-wild-first tbl-head-noget; do
    mo=$( (ulimit -t 600; SOBER_TEST_RT_MUTANT=$m "$SOBER" test --fresh --run TestTableMatchesReferenceDeep std/http/server 2>&1) ); mrc=$?
    if [ $mrc -eq 0 ]; then echo "FAIL: mutant $m (route tree) was not caught by TestTableMatchesReferenceDeep"; fail=1
    elif ! grep -q 'TestTableMatchesReferenceDeep (exit 101)' <<< "$mo"; then echo "FAIL: mutant $m (route tree): TestTableMatchesReferenceDeep did not end by an assert (rc=$mrc — killed by the CPU limit of 600 s or the watcher?): $(tail -c 300 <<< "$mo" | tr '\n' ' ')"; fail=1; fi
done
fi
# 後半（--part mut2 — ゲート unittest_mut2）: 集める送りから終わりまで
if [ "$part" != mut1 ]; then
# 集める送り（netring.sober op 34〜36・HTTP/2の平文）: gather-small = 予約を5項に見る（波の途中で満ちて今の送りへ倒れる道を通す — 通る）・
# gather-fallback-unordered = その上で倒れるとき積んだ分を先に送らない・gather-fallback-drop = 積めなかった本文を積めたことにする（どちらもTestH2GatherMixedが落ちる）
# ワーカー数は明示する（ゲートの既定のSOBER_WORKERS=1では集める送りの道を通らず、ミュータントが見えない）
SOBER_WORKERS=2 SOBER_MUX_POISON=1 SOBER_TEST_RT_MUTANT=gather-small ut_pass "$SOBER" test --fresh --run TestH2GatherMixed std/http/server || { echo "FAIL: TestH2GatherMixed failed under gather-small (the fallback from a full gather reservation is wrong)"; fail=1; }
SOBER_WORKERS=2 SOBER_MUX_POISON=1 SOBER_TEST_RT_MUTANT=gather-fallback-unordered "$SOBER" test --fresh --run TestH2GatherMixed std/http/server > /dev/null 2>&1 && { echo "FAIL: mutant gather-fallback-unordered (the fallback sends before the gathered frames) was not caught by TestH2GatherMixed"; fail=1; }
SOBER_WORKERS=2 SOBER_MUX_POISON=1 SOBER_TEST_RT_MUTANT=gather-fallback-drop "$SOBER" test --fresh --run TestH2GatherMixed std/http/server > /dev/null 2>&1 && { echo "FAIL: mutant gather-fallback-drop (a body that did not fit is taken as gathered) was not caught by TestH2GatherMixed"; fail=1; }
# 送りの完了まで留める印（mux.sober op 80・81）: gather-pin-skip = 留めない・gather-pin-ignore = Freeが印を見ない・gather-unpin-early = 送りの前に外す
# （どれも送る前に溜めへ返り、塗ったバイトが客に出る — 本文の途中で死ぬ子のTestH2GatherDieMidBodyが落ちる）
for m in gather-pin-skip gather-pin-ignore gather-unpin-early; do
    SOBER_WORKERS=2 SOBER_MUX_POISON=1 SOBER_TEST_RT_MUTANT=$m "$SOBER" test --fresh --run TestH2GatherDieMidBody std/http/server > /dev/null 2>&1 && { echo "FAIL: mutant $m (a chunk the gather send refers to returns to the pool before the send completes) was not caught by TestH2GatherDieMidBody"; fail=1; }
done
# 集める送りが完了の前に返る（gather-send-early — 送りの状態はSS_FLYのまま）: 提出の時点で送り終える波では見えないので、
# 読まない客で送りのバッファを満たすTestH2GatherSlowReaderで捕まえる
SOBER_WORKERS=2 SOBER_MUX_POISON=1 SOBER_TEST_RT_MUTANT=gather-send-early "$SOBER" test --fresh --run TestH2GatherSlowReader std/http/server > /dev/null 2>&1 && { echo "FAIL: mutant gather-send-early (the gather send returns before it completes) was not caught by TestH2GatherSlowReader"; fail=1; }
# 集める送りの題材のふつうの実行も、道を通るワーカー2本で回す（ゲートの既定のワーカー1本では、io_uringのパスにならず道を通らない）
SOBER_WORKERS=2 SOBER_MUX_POISON=1 ut_pass "$SOBER" test --fresh --run TestH2Gather std/http/server || { echo "FAIL: TestH2Gather failed with 2 workers (the gather send path)"; fail=1; }
SOBER_TEST_RT_MUTANT=211 "$SOBER" test --fresh --run TestMemoryMax std/internal/fcache > /dev/null 2>&1 && { echo "FAIL: mutant 211 (the static cache's memory is not added to the root ledger) was not caught by TestMemoryMax"; fail=1; }
# 遅延task化（lazy.sober — M:Nだけ）: 照合のbuild 167（昇格前の子が待てば終了コード103）でmuxとhttpのサーバーが通る。
# 168 = rt.sleepで昇格せずに待つ（167が止める）・171 = 昇格で生きている子の数を足さない（scopeの出口が待たない）
SOBER_WORKERS=4 ut_pass "$SOBER" test --run TestLazy std/internal/mux || { echo "FAIL: TestLazy* failed with SOBER_WORKERS=4"; fail=1; }
SOBER_WORKERS=4 SOBER_TEST_RT_MUTANT=167 ut_pass "$SOBER" test --fresh std/internal/mux std/http/server || { echo "FAIL: lazy check build 167 broke std/internal/mux or std/http/server"; fail=1; }
o=$(SOBER_WORKERS=4 SOBER_TEST_RT_MUTANT=168 "$SOBER" test --fresh --run TestLazyRegion std/internal/mux 2>&1)
[[ "$o" == *"exit 103"* ]] || { echo "FAIL: mutant 168 (a lazy child sleeps without promotion) was not stopped by the check build"; fail=1; }
SOBER_WORKERS=4 SOBER_TEST_RT_MUTANT=171 "$SOBER" test --fresh --run TestLazyScopeWait std/internal/mux > /dev/null 2>&1 && { echo "FAIL: mutant 171 (promotion does not count the live child) was not caught by TestLazyScopeWait"; fail=1; }
# 子の死の道・隠す / 戻す / 移す・出力の区間: 170 = 死んだ子を返った点の速いパスへ（TestLazyDie）・172 = fdの連なりが残る子を速いパスへ（TestLazyFdLeft）・
# 174 = 昇格で隠した分の移しを1深度ずらす（TestLazyRegion）・175 = 昇格で子の区間を切り出さない（TestLazyOutの印字の順）・
# 176 = spawnの点で隠さない（TestLazyRegion）・177 = 返った点で戻さない（TestLazyRegionPar — 戻さないスロットをほかの親の子が取る）
# 187 = 上げ幅を見ずに返った子のスロットを控えに置く（TestLazyCarryBig: W_MADVを越えたページが常駐に残る）
# 241 = 控えから採った深度にbumpを置かない（子がその深度に入らずに返ると、返しが親の残したbumpで数える — 167の返しの照合が止める）
o=$(SOBER_WORKERS=4 SOBER_TEST_RT_MUTANT=241 "$SOBER" test --fresh --run TestLazyCarryShallow std/internal/mux 2>&1)
[[ "$o" == *"exit 103"* ]] || { echo "FAIL: mutant 241 (a carried depth keeps the parent's bump) was not stopped by the check build"; fail=1; }
lzo=$(SOBER_WORKERS=4 "$SOBER" test --run TestLazyOut std/internal/mux 2>/dev/null | grep '^lazyout' | tr '\n' ' ')
[ "$lzo" = "$(for i in 1 2 3 4; do printf 'lazyout k1 lazyout k2 lazyout p1 lazyout p2 '; done)" ] || { echo "FAIL: TestLazyOut printed out of order: $lzo"; fail=1; }
lzo=$(SOBER_WORKERS=4 SOBER_TEST_RT_MUTANT=175 "$SOBER" test --fresh --run TestLazyOut std/internal/mux 2>/dev/null | grep '^lazyout' | tr '\n' ' ')
[ "$lzo" = "$(for i in 1 2 3 4; do printf 'lazyout k1 lazyout k2 lazyout p1 lazyout p2 '; done)" ] && { echo "FAIL: mutant 175 (promotion does not split the output segment) was not caught by the TestLazyOut order"; fail=1; }
for mt in 170:TestLazyDie 172:TestLazyFdLeft 174:TestLazyRegion 176:TestLazyRegion 177:TestLazyRegionPar 187:TestLazyCarryBig; do
    SOBER_WORKERS=4 SOBER_TEST_RT_MUTANT=${mt%%:*} "$SOBER" test --fresh --run ${mt#*:} std/internal/mux > /dev/null 2>&1 && { echo "FAIL: mutant ${mt%%:*} (lazy child) was not caught by ${mt#*:}"; fail=1; }
done
# 逐次の印（SeqNext・rt.mux op 79 — M:Nだけ）: 照合のbuild 243（2回置く・置いた後にspawnせずに待つか終わる・逐次にできないspawnが印を取ると終了コード103）で
# muxとhttpのサーバーが通る。244 = 逐次の子の点で配置のフラグを消さない（印が残る — 243の照合が止める）
SOBER_WORKERS=4 SOBER_SEQ=1 SOBER_TEST_RT_MUTANT=243 ut_pass "$SOBER" test --fresh std/internal/mux std/http/server || { echo "FAIL: sequential mark check build 243 broke std/internal/mux or std/http/server"; fail=1; }
o=$(SOBER_WORKERS=4 SOBER_SEQ=1 SOBER_TEST_RT_MUTANT=244 "$SOBER" test --fresh --run TestSeqRegion std/internal/mux 2>&1)
[[ "$o" == *"exit 103"* ]] || { echo "FAIL: mutant 244 (the sequential spawn point leaves the mark) was not stopped by the check build"; fail=1; }
# 返った点で控えた欄を全部戻す（seq.sober seqSnap — M:Nだけ）: 照合のbuild 245（spawnの点のPの記録の語を全部写し、返った点で比べる）でmuxが通る。
# 246 = TC_ADMを戻さない・247 = TC_CNODEを戻さない・249 = 計上の基底TC_ABASEを戻さない（245の照合が止める）。248 = 接続のtaskのフラグをTC_ONWへ戻さない は、逐次の子が接続のtaskの上で走る
# std/http/serverで止まる（下の行）
SOBER_WORKERS=4 SOBER_SEQ=1 SOBER_TEST_RT_MUTANT=245 ut_pass "$SOBER" test --fresh std/internal/mux || { echo "FAIL: returned-child record check build 245 broke std/internal/mux"; fail=1; }
for mt in 246:TestSeqRegion 247:TestSeqRootOnly 249:TestSeqRegion; do
    m=${mt%%:*}
    o=$(SOBER_WORKERS=4 SOBER_SEQ=1 SOBER_TEST_RT_MUTANT=$m "$SOBER" test --fresh --run ${mt#*:} std/internal/mux 2>&1)
    [[ "$o" == *"exit 103"* ]] || { echo "FAIL: mutant $m (a returned child leaves one field) was not stopped by the check build"; fail=1; }
done
# 昇格で子の連なりを子へ移す: 250 = 移さない（子が開いて待ったfdが閉じずに残る — TestSeqFdWait）
SOBER_WORKERS=4 SOBER_SEQ=1 SOBER_TEST_RT_MUTANT=250 "$SOBER" test --fresh --run TestSeqFdWait std/internal/mux > /dev/null 2>&1 && { echo "FAIL: mutant 250 (promotion keeps the child's fd chain on the parent) was not caught by TestSeqFdWait"; fail=1; }
# 逐次の子の死の印: 251 = 子の死の印をPへ置かない（死んだ子が枠の死んだビットを立てない — TestSeqDie）
SOBER_WORKERS=4 SOBER_SEQ=1 SOBER_TEST_RT_MUTANT=251 "$SOBER" test --fresh --run TestSeqDie std/internal/mux > /dev/null 2>&1 && { echo "FAIL: mutant 251 (a sequential child's death mark is not placed on the parent) was not caught by TestSeqDie"; fail=1; }
# 遅延の子（SOBER_SEQ=0。既定は逐次task）: muxとhttp/serverのテストを前の走らせ方でも回す（既定の走らせ方は全体のテストが回す）。
# 248 = 接続のtaskのフラグをTC_ONWへ戻さない は、逐次の子が接続のtaskの上で走るstd/http/serverで245の照合が止める
SOBER_WORKERS=4 SOBER_SEQ=0 ut_pass "$SOBER" test --fresh std/internal/mux std/http/server || { echo "FAIL: std/internal/mux or std/http/server failed with SOBER_SEQ=0 (lazy children)"; fail=1; }
SOBER_WORKERS=4 SOBER_TEST_RT_MUTANT=245 ut_pass "$SOBER" test --fresh std/http/server || { echo "FAIL: returned-child record check build 245 broke std/http/server"; fail=1; }
o=$(SOBER_WORKERS=4 SOBER_TEST_RT_MUTANT=248 "$SOBER" test --fresh --run TestH2 std/http/server 2>&1)
[[ "$o" == *"exit 103"* ]] || { echo "FAIL: mutant 248 (a returned child leaves the connection flags off) was not stopped by the check build"; fail=1; }
# 宛先構築の検査器（lower/dvfy.sober）の素通し: dvfy-cycle-pass = V4を見逃す（TestDvfyV4）・dvfy-depth-pass = V5を見逃す（TestDvfyV5）
for mt in dvfy-cycle-pass:TestDvfyV4 dvfy-depth-pass:TestDvfyV5; do
    (cd "$ROOT/src/compiler" && SOBER_TEST_RT_MUTANT=${mt%%:*} "$SOBER" test --fresh --run ${mt#*:} lower > /dev/null 2>&1) && { echo "FAIL: mutant ${mt%%:*} (the dest verifier passes everything) was not caught by ${mt#*:}"; fail=1; }
done
SOBER_TEST_RT_MUTANT=164 "$SOBER" test --fresh --run TestBlobOwn std/internal/mux > /dev/null 2>&1 && { echo "FAIL: mutant 164 (a task end does not return its blob) was not caught by TestBlobOwn"; fail=1; }
# conns: を書いたServeの天井の余白は入場に使わない（待っている間も借りを持つHTTP/2のストリームの子 — 天井がいちばん狭いW1で回す）:
# 再現の形で切られない・serve-admit-margin（入場が余白まで使う）を捕まえる（W2で待つ子2本と待たない子2本が重なる形）・余白を越える形で切ったら標準エラーに1行出す
for w in 1 2 4; do
    SOBER_WORKERS=$w ut_pass "$SOBER" test --fresh --run TestH2StrmCeiling std/http/server || { echo "FAIL: TestH2StrmCeiling failed with SOBER_WORKERS=$w"; fail=1; }
done
SOBER_WORKERS=2 SOBER_TEST_RT_MUTANT=serve-admit-margin "$SOBER" test --fresh --run TestH2StrmCeiling std/http/server > /dev/null 2>&1 && { echo "FAIL: mutant serve-admit-margin (admission uses the borrow margin of net.Serve's ceiling) was not caught by TestH2StrmCeiling"; fail=1; }
# 受信の上界は全体の上限（根）にだけ数える: rcv-node（プールの節にも数える前の形）では、epollの経路・ワーカー1本の examples/net_reject
# （conns: 1）で1本目の接続も断られる（正しい形の出力は iouring・obs が SOBER_IO=1 W1 を含めて見る）
SOBER_TEST_RT_MUTANT=tcap-invert "$SOBER" test --fresh --run TestServeNoConnsParallel std/net > /dev/null 2>&1 && { echo "FAIL: mutant tcap-invert (net.Serve without conns: admits one connection at a time) was not caught by TestServeNoConnsParallel"; fail=1; }
nr=$(mktemp -d)
"${STAGE2:-$ROOT/out/stage2/sober2}" build "$ROOT/examples/net_reject.sober" --rt-mutant=rcv-node -o "$nr/x" > /dev/null 2>&1 || { echo "FAIL: build of examples/net_reject with mutant rcv-node"; fail=1; }
(cd "$nr" && SOBER_IO=1 SOBER_WORKERS=1 timeout 30 ./x > out 2>&1)
cmp -s "$nr/out" "$ROOT/examples/net_reject.out" && { echo "FAIL: mutant rcv-node (the receive bound of an epoll-path connection is also counted on the pool node) was not caught by examples/net_reject"; fail=1; }
rm -rf "$nr"
# net の閉じは fd を今の task の登録簿から外す: pairfd（外さない前の形）では、task の出口の fd_drain が使い直した番号を閉じ、
# 続けて呼ぶ net.Pair のどれかの組が空になる（既定の io・ワーカー4本 — 16組のどこかで当たる）
pf=$(mktemp -d)
# 直した形: どのワーカー数でも16組とも答えが届く（schedfuzz.list には入れない — parbudget の天井0で net.Pair の server の子が縮退する別の題材 F-pairgive1）
"${STAGE2:-$ROOT/out/stage2/sober2}" build "$ROOT/examples/net_pair_repeat.sober" -o "$pf/ok" > /dev/null 2>&1 || { echo "FAIL: build of examples/net_pair_repeat"; fail=1; }
for w in 2 4 8; do
    (cd "$pf" && SOBER_WORKERS=$w timeout 30 ./ok > out 2>&1)
    cmp -s "$pf/out" "$ROOT/examples/net_pair_repeat.out" || { echo "FAIL: examples/net_pair_repeat with SOBER_WORKERS=$w differs from its .out (a closed pair touched the next pair's fd)"; fail=1; }
done
"${STAGE2:-$ROOT/out/stage2/sober2}" build "$ROOT/examples/net_pair_repeat.sober" --rt-mutant=pairfd -o "$pf/x" > /dev/null 2>&1 || { echo "FAIL: build of examples/net_pair_repeat with mutant pairfd"; fail=1; }
(cd "$pf" && SOBER_WORKERS=4 timeout 30 ./x > out 2>&1)
cmp -s "$pf/out" "$ROOT/examples/net_pair_repeat.out" && { echo "FAIL: mutant pairfd (the net close leaves the fd on the task's chain) was not caught by examples/net_pair_repeat"; fail=1; }
rm -rf "$pf"
cw=$(mktemp -d)
SOBER_WORKERS=1 "${STAGE2:-$ROOT/out/stage2/sober2}" test --fresh --run TestH2CeilCut std/http/server --work "$cw" > /dev/null 2>&1 || { echo "FAIL: TestH2CeilCut failed with SOBER_WORKERS=1"; fail=1; }
grep -q '^sober: a task died at the memory ceiling of pool [0-9]* (ceiling [0-9]* bytes, in use [0-9]* bytes, borrowed [0-9]* bytes).*to at least [0-9]* KiB' "$cw/e" 2> /dev/null || { echo "FAIL: TestH2CeilCut: no memory-ceiling line on stderr"; fail=1; }
rm -rf "$cw"
# 着かないバイトの計量の自己検査と、宛先構築の解析の判定の突き合わせ（判定が内の点に着いたバイトが無い — scripts/dvmeter.sh）
"$ROOT/scripts/dvmeter.sh" || fail=1
fi
echo "unittest: ${#pkgs[@]} compiler packages (${pkgs[*]}) + ${#spkgs[@]} std packages + ${#ipkgs[@]} std white-box (${ipkgs[*]}), fail=$fail"
[ "$fail" = 0 ]
