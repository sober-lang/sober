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
[ "${#pkgs[@]}" -gt 0 ] || { echo "unittest: no package has _test.sober"; exit 1; }
for p in "${pkgs[@]}"; do
    "$SOBER" check "$p" --test > /dev/null || { echo "FAIL: check --test $p"; fail=1; }
done
"$SOBER" test "${pkgs[@]}" || fail=1
# std の black-box の表駆動テスト（testdata/stdtest — cwd = ルート。std の中に置くと import が循環する: 補間 → std/strings・std/testing → std/io → std/utf8）
cd "$ROOT"
spkgs=()
for d in testdata/stdtest/*/; do spkgs+=("${d%/}"); done
for p in "${spkgs[@]}"; do
    "$SOBER" check "$p" --test > /dev/null || { echo "FAIL: check --test $p"; fail=1; }
done
"$SOBER" test "${spkgs[@]}" || fail=1
# stdの中の _test.sober（white-box — stdの内側の実装〔std/internal/…〕を見る検査: std/tlsのhsの拒否・Goとの往復の再生・状態機械。cwd = ルート — @embedはルート相対）
ipkgs=()
for d in $(cd "$ROOT/src" && find std -name '*_test.sober' -printf '%h\n' | sort -u); do ipkgs+=("$d"); done
for p in "${ipkgs[@]}"; do
    "$SOBER" check "$p" --test > /dev/null || { echo "FAIL: check --test $p"; fail=1; }
done
# SOBER_MUX_POISON=1: 返した溜めのチャンクを塗る（返した後に読む・送る道 — 集める送りが参照する本文を送りの前に返す、など — が壊れたバイトとして見える）
[ "${#ipkgs[@]}" -eq 0 ] || SOBER_MUX_POISON=1 "$SOBER" test "${ipkgs[@]}" || fail=1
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
# 165 = 終わりを兼ねない合図も直の列へ・166 = 列より先に直の列を取る
SOBER_WORKERS=4 ut_pass "$SOBER" test --run TestDirect std/internal/mux || { echo "FAIL: TestDirect* (direct list) failed with SOBER_WORKERS=4"; fail=1; }
SOBER_WORKERS=4 SOBER_TEST_RT_MUTANT=165 "$SOBER" test --fresh --run TestDirectPromote std/internal/mux > /dev/null 2>&1 && { echo "FAIL: mutant 165 (a non-final signal goes to the direct list) was not caught by TestDirectPromote"; fail=1; }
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
SOBER_TEST_RT_MUTANT=h2-slot-refuse-count "$SOBER" test --fresh --run TestH2SlotShortNoClose std/http/server > /dev/null 2>&1 && { echo "FAIL: mutant h2-slot-refuse-count (the HTTP/2 connection spends its reset budget on REFUSED_STREAM for a slot shortage) was not caught by TestH2SlotShortNoClose"; fail=1; }
SOBER_TEST_RT_MUTANT=anchor-nomark "$SOBER" test --fresh --run TestHandOffKeepsHeld std/internal/fcache > /dev/null 2>&1 && { echo "FAIL: mutant anchor-nomark (the static cache's anchor does not put its mark on the lease chain) was not caught by TestHandOffKeepsHeld"; fail=1; }
# 置き場の続けて引く口（Begin・GetIn・End）: fcache-end-keep = Endが席を返さない（TestBeginSameAsGet — 窓の64席が埋まり外れが増える）
SOBER_TEST_RT_MUTANT=fcache-end-keep "$SOBER" test --fresh --run TestBeginSameAsGet std/internal/fcache > /dev/null 2>&1 && { echo "FAIL: mutant fcache-end-keep (the static cache keeps the seat after a run of lookups) was not caught by TestBeginSameAsGet"; fail=1; }
# HTTP/2のヘッダのブロックのメモ（複数のエントリ）: memo-nogen = エントリが表の世代を見ずに当たる（TestMemoMultiGen）・memo-wrongentry = 当たりが別のエントリのテキストを返す（TestMemoMultiCycle）
SOBER_TEST_RT_MUTANT=memo-nogen "$SOBER" test --fresh --run TestMemoMultiGen std/http/server > /dev/null 2>&1 && { echo "FAIL: mutant memo-nogen (an HTTP/2 header-block memo entry hits without checking the table generation) was not caught by TestMemoMultiGen"; fail=1; }
SOBER_TEST_RT_MUTANT=memo-wrongentry "$SOBER" test --fresh --run TestMemoMultiCycle std/http/server > /dev/null 2>&1 && { echo "FAIL: mutant memo-wrongentry (an HTTP/2 header-block memo hit returns another entry's text) was not caught by TestMemoMultiCycle"; fail=1; }
SOBER_TEST_RT_MUTANT=anchor-unanchor-first "$SOBER" test --fresh --run TestH2StaticHandOffCut std/http/server > /dev/null 2>&1 && { echo "FAIL: mutant anchor-unanchor-first (the HTTP/2 connection gives its anchor back before the handed seats) was not caught by TestH2StaticHandOffCut"; fail=1; }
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
# 着かないバイトの計量の自己検査と、宛先構築の解析の判定の突き合わせ（判定が内の点に着いたバイトが無い — scripts/dvmeter.sh）
"$ROOT/scripts/dvmeter.sh" || fail=1
echo "unittest: ${#pkgs[@]} compiler packages (${pkgs[*]}) + ${#spkgs[@]} std packages + ${#ipkgs[@]} std white-box (${ipkgs[*]}), fail=$fail"
[ "$fail" = 0 ]
