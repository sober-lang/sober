#!/usr/bin/env bash
# stackcheck: 接続のtaskのスタックの最深の検査。taskのチャンクの並びは [ガード | スタック | ページ: スタックの頂上TCB_TOP_ROOM + TCB | …] で、keep-aliveの
# 1リクエストの最深のスタックが「TCB_TOP_ROOM + 下の1ページ」を越えると接続ごとにスタックのページが1枚増える（常駐 +4 KB/接続 — 命令の検査にも
# RSSの傾きの1点にも鳴りにくい崖）。bench/httparena/main.soberのコピー（mainだけを期限つきでrunに差し替え — パスは本物）に
# keep-aliveのbaselineの3形を流し、終わりの #par tasksのstack_hw（taskのスタックの最深 — rt.pstat_endの走査）が予算 − 64 B以下かを見る。
# TLSの経路（同じ本体をtls.Serveで — 握手から）は、予算にstd/tlsのwaitStack（TLSの接続の宣言に足す量）を足した上限で見る。
# TLSの経路は往復の後に接続を開いたまま待たせ、エリアの死んだページを返す走査（rdl.sober rdlTrim。#par tasksのtrim）が通ったことと、そのときの
# 待ちの深さ（park_hw。エリアの頂上からのB）が1ページ − 64 B以下（待っているTLSの接続のスタックはTCBのページとエリアの1ページ）かを見る。
# --mutants: ミューテーション47（新しいチャンクのスタックの頂上をTCB_TOP_ROOM + 1ページ下げる = どのパスも上限を越える深さ。素の深さに依らず決定的）で落ちることを検証する。
#   帯の要素（Serveの接続のtask — ページ0の下はガード）では、stack_hwはページ0と対のエリア（TC_PAIRから）の深さの大きい方で、ミューテーション47は対のエリアの頂上を下げる。
#   ミューテーション118（死んだページを返さない）でtrimが0になることも
#   scripts/stackcheck.sh [--mutants]
set -uo pipefail
cd "$(dirname "$0")/.."
S2=${STAGE2:-out/stage2/sober2}
MUT=0
[ "${1:-}" = --mutants ] && MUT=1
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
wst=$(sed -n 's/^const waitStack = \([0-9]*\).*/\1/p' src/std/tls/tls.sober)
[ -n "$wst" ] || { echo "stackcheck: FAIL — waitStack not found in src/std/tls/tls.sober"; exit 1; }
room=$(sed -n 's/^const TCB_TOP_ROOM = \([0-9]*\).*/\1/p' src/compiler/lower/task.sober)
[ -n "$room" ] || { echo "stackcheck: FAIL — TCB_TOP_ROOM not found in src/compiler/lower/task.sober"; exit 1; }
lim=$((room + 4096 - 64))
limt=$((room + 4096 + wst - 64))
sed 's/^func main() int {/func arenaMain() int {/' bench/httparena/main.sober > "$W/arena.sober"
cat >> "$W/arena.sober" <<'SRC'

func main() int {
    tp := os.Getenv("STACKCHECK_TLS_PORT") catch nil
    _, _ = task.Run((s task.Scope) => run("0", if tp == nil { "0" } else { tp }, "0", "0"), deadline: 4000 * task.MS)
    return 0
}
SRC
# measure <実行ファイル> → stack_hw を印字（失敗は空）
measure() {
    local x=$1 p
    env SOBER_PAR_STATS=1 SOBER_WORKERS=2 DATASET_PATH=testdata/httpcheck/dataset.json "$x" > "$W/out" 2> "$W/err" &
    local pid=$!
    for _ in $(seq 100); do grep -q '^ready' "$W/out" 2> /dev/null && break; sleep 0.05; done
    p=$(awk '/^ready/ { print $2; exit }' "$W/out")
    [ -n "$p" ] && node scripts/stackcheck.ts "$p" 16 300 > "$W/client" 2>&1
    wait $pid
    grep -o 'stack_hw=[0-9]*' "$W/err" | cut -d= -f2
}
"$S2" build "$W/arena.sober" -o "$W/srv" > "$W/b.log" 2>&1 || { echo "stackcheck: FAIL build ($(head -c 200 "$W/b.log"))"; exit 1; }
hw=$(measure "$W/srv")
# TLSの経路（tls.Serveの接続 — 握手とkの中で待ち、エリアを持ったまま待つ）: 最深のスタック ≤ TCB_TOP_ROOM + 1ページ + waitStack（std/tls — 接続の宣言に足す量）
measureTls() {
    local x=$1 tp
    tp=$(node -e 'const s=require("net").createServer().listen(0,"127.0.0.1",()=>{console.log(s.address().port);s.close()})')
    env SOBER_PAR_STATS=1 SOBER_WORKERS=2 STACKCHECK_TLS_PORT=$tp TLS_CERT=testdata/crypto/httparena-server.crt TLS_KEY=testdata/crypto/httparena-server.key DATASET_PATH=testdata/httpcheck/dataset.json "$x" > "$W/out" 2> "$W/err" &
    local pid=$!
    for _ in $(seq 100); do grep -q '^tls-ready' "$W/out" 2> /dev/null && (exec 3<>/dev/tcp/127.0.0.1/$tp) 2> /dev/null && break; sleep 0.05; done
    node --experimental-strip-types --no-warnings scripts/stackcheck.ts "$tp" 16 300 --tls --idle 1500 > "$W/tclient" 2>&1
    wait $pid
    grep -o 'stack_hw=[0-9]*' "$W/err" | cut -d= -f2
}
hwt=$(measureTls "$W/srv")
trim=$(grep -o ' trim=[0-9]*' "$W/err" | cut -d= -f2)
phw=$(grep -o 'park_hw=[0-9]*' "$W/err" | cut -d= -f2)
limp=$((4096 - 64))
# 接続のtaskがエリアの形（本体の枠はページ0の余白・下はワーカーのエリア）で走ったか: 入らなかった数area_farが0（framestatの @roomの予測と実際の照合）
af=$(grep -o 'area_far=[0-9]*' "$W/err" | cut -d= -f2)
fail=0
if [ "$af" != 0 ]; then echo "stackcheck: FAIL — area_far=${af:-none}: connection tasks whose body frame did not fit page 0 (framestat @room predicts it fits)"; fail=1; fi
if [ -z "$hw" ] || ! grep -q '^ok 4800$' "$W/client"; then
    echo "stackcheck: FAIL — no stack_hw or the client did not get 4800 responses ($(head -c 100 "$W/client"))"; fail=1
elif [ "$hw" -gt "$lim" ]; then
    echo "stackcheck: FAIL — the keep-alive connection task's deepest stack is $hw B > $lim B (TCB_TOP_ROOM $room + one page − 64): every connection would touch one more stack page"; fail=1
fi
if [ $MUT = 1 ]; then
    "$S2" build "$W/arena.sober" --rt-mutant=47 -o "$W/srv47" > "$W/b.log" 2>&1 || { echo "stackcheck: FAIL build m47"; exit 1; }
    h47=$(measure "$W/srv47")
    if [ -n "$h47" ] && [ "$h47" -gt "$lim" ]; then echo "stackcheck: m47 caught (stack_hw $h47 > $lim)"; else echo "stackcheck: FAIL — mutant 47 was not caught (stack_hw ${h47:-none})"; fail=1; fi
    # ミューテーション60（全関数の枠 +512 B）: 本体がページ0の余白に入らずarea_far > 0
    "$S2" build "$W/arena.sober" --rt-mutant=60 -o "$W/srv60" > "$W/b.log" 2>&1 || { echo "stackcheck: FAIL build m60"; exit 1; }
    measure "$W/srv60" > /dev/null
    a60=$(grep -o 'area_far=[0-9]*' "$W/err" | cut -d= -f2)
    "$S2" build "$W/arena.sober" --rt-mutant=118 -o "$W/srv118" > "$W/b.log" 2>&1 || { echo "stackcheck: FAIL build m118"; exit 1; }
    measureTls "$W/srv118" > /dev/null
    t118=$(grep -o ' trim=[0-9]*' "$W/err" | cut -d= -f2)
    if [ "${t118:-x}" = 0 ] && grep -q '^ok 4800$' "$W/tclient"; then echo "stackcheck: m118 caught (trim 0)"; else echo "stackcheck: FAIL — mutant 118 was not caught (trim ${t118:-none})"; fail=1; fi
    if [ -n "$a60" ] && [ "$a60" -gt 0 ] && grep -q '^ok 4800$' "$W/client"; then echo "stackcheck: m60 caught (area_far $a60)"; else echo "stackcheck: FAIL — mutant 60 was not caught (area_far ${a60:-none} · client $(head -c 120 "$W/client"))"; fail=1; fi
fi
if [ -z "$hwt" ] || ! grep -q '^ok 4800$' "$W/tclient"; then
    echo "stackcheck: FAIL — TLS: no stack_hw or the client did not get 4800 responses ($(head -c 100 "$W/tclient"))"; fail=1
elif [ "$hwt" -gt "$limt" ]; then
    echo "stackcheck: FAIL — the TLS connection task's deepest stack is $hwt B > $limt B (TCB_TOP_ROOM $room + one page + waitStack $wst − 64): a waiting TLS connection holds more stack pages than its declaration counts"; fail=1
fi
if [ -z "$trim" ] || [ "$trim" = 0 ]; then
    echo "stackcheck: FAIL — TLS: trim=${trim:-none}: no waiting connection had its dead stack pages returned (rdl.sober rdlTrim)"; fail=1
elif [ -z "$phw" ] || [ "$phw" -gt "$limp" ]; then
    echo "stackcheck: FAIL — a waiting TLS connection's stack is ${phw:-none} B deep on its area > $limp B (one page − 64): every waiting TLS connection holds one more stack page"; fail=1
fi
[ $fail = 0 ] && echo "stackcheck: PASS (stack_hw $hw ≤ $lim B · area_far 0 · TLS stack_hw $hwt ≤ $limt B · TLS trim $trim · park_hw $phw ≤ $limp B)"
exit $fail
