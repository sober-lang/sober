#!/usr/bin/env bash
# stackcheck: 接続のtaskのスタックの最深の検査。taskのチャンクの並びは [ガード | スタック | ページ: スタックの頂上TCB_TOP_ROOM + TCB | …] で、keep-aliveの
# 1リクエストの最深のスタックが「TCB_TOP_ROOM + 下の1ページ」を越えると接続ごとにスタックのページが1枚増える（常駐 +4 KB/接続 — 命令の検査にも
# RSSの傾きの1点にも鳴りにくい崖）。bench/httparena/main.soberのコピー（mainだけを期限つきでrunに差し替え — パスは本物）に
# keep-aliveのbaselineの3形を流し、終わりの #par tasksのstack_hw（taskのスタックの最深 — rt.pstat_endの走査）が予算 − 64 B以下かを見る。
# TLSの経路（同じ本体をtls.Serveで — 握手から）は、予算にstd/tlsのwaitStack（TLSの接続の宣言に足す量）を足した上限で見る。
# TLSの経路の題材は、kが名前つきの関数を呼ぶだけの形（受けの待ちがその関数の中 — ディープスリープでエリアを持って待つ。利用者が書ける形）に書き換える。
# kのラムダにServeConnを直に書く形（benchの形）は受けでシャロースリープし、trimの対象にならない（その形はstd/http/serverのtlspark_testとframestatの@shallowが見る）。
# TLSの経路は往復の後に接続を開いたまま待たせ、エリアの死んだページを返す走査（rdl.sober rdlTrim。#par tasksのtrim）が通ったことと、そのときの
# 待ちの深さ（park_hw。エリアの頂上からのB）が1ページ − 64 B以下（待っているTLSの接続のスタックはTCBのページとエリアの1ページ）かを見る。
# TLSの客は、往復の接続を閉じた後に、新しい接続で「1往復 → 待ち（trim）→ 1往復 → 待ち（trim）」を行い、2回目のtrimが読む要求の最中の深さ（req_hw。前の待ちから今の待ちまでに書いたエリアの最深）が
# 0でない（印が働いた）ことと、上限REQ_LIM（1ページ − 64 B）以下かを見る。最後の待ちは時間で切らず、サーバーが受けの期限（headWait）の満了で接続を閉じるのを待つ
# （満了は期限の輪の走査の訪問で、rdlTrimはその訪問の先頭で走る）。上限の時間までに閉じられない接続があれば、req_hwとは別の誤りで落とす。
# --mutants: ミューテーション47（新しいチャンクのスタックの頂上をTCB_TOP_ROOM + 1ページ下げる = どのパスも上限を越える深さ。素の深さに依らず決定的）で落ちることを検証する。
#   帯の要素（Serveの接続のtask — ページ0の下はガード）では、stack_hwはページ0と対のエリア（TC_PAIRから）の深さの大きい方で、ミューテーション47は対のエリアの頂上を下げる。
#   ミューテーション118（死んだページを返さない）でtrimが0になることも。ミューテーション199（要求の最中の深さの印を立てない）でreq_hwが0になることと、
#   ミューテーション60（全関数の枠 +512 B）でTLSの経路のreq_hwが上限を越えることも。1往復目が遅い組を捨てて張り直すことも
# 閉じられなかった接続があれば、その時点の記録（台帳・接続のtaskの状態〔SOBER_CONN_DUMP〕・fdとスレッド・接続ごとの飛行記録の列）を失敗の文の後に出す。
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
# 要求の最中の深さの上限: 1ページ − 64 B（要求の間もエリアの1ページで足りる — 接続ごとの常駐が1ページ）
REQ_LIM=$((4096 - 64))
# TLSの接続の受けの期限（headWait）を2秒にする: trimは期限の輪の区画の訪問（joinの約1秒後と、最初の訪問の時点の期限）でしか起きないので、
# 既定の30秒では2回目のtrim（req_hwを読む）が検査の時間の中に来ない
sed -e 's/^func main() int {/func arenaMain() int {/' -e 's/^func serveAll(/func serveArena(/' bench/httparena/main.sober > "$W/arena.sober"
grep -q '^func serveArena(' "$W/arena.sober" || { echo "stackcheck: FAIL — serveAll not found in bench/httparena/main.sober (the deep form for trim and req_hw replaces it)"; exit 1; }
# 止まったときの記録の口: 経路の表の最後に /ledger（台帳の根と節。サーバーをSOBER_CONN_DUMPで立てるので、この読みで接続のtaskの状態も標準エラーに出る）。
# 表の前の経路の一致は変わらない（往復の経路の深さは同じ）
sed -i -e '/^func routes(/,/^}/s|^\(        {method: "GET", path: "/baseline2", handler: baseline, .*},\)$|\1\n        {method: "GET", path: "/ledger", handler: (r) => http.server.Text(ledgerText())},|' "$W/arena.sober"
grep -q 'path: "/ledger"' "$W/arena.sober" || { echo "stackcheck: FAIL — the /baseline2 route not found in bench/httparena/main.sober's routes (the /ledger route goes after it)"; exit 1; }
cat >> "$W/arena.sober" <<'SRC'

// kが名前つきの関数を呼ぶだけの形（受けの待ちはこの関数の中 — ディープスリープで、エリアを持って待つ）
func deepTlsConn(rs http.server.Table, c net.Conn) error? {
    return http.server.ServeConn(c, rs, maxBody: maxBody, headWait: 2000 * task.MS)
}
SRC
cat >> "$W/arena.sober" <<'SRC'

// 台帳の根と節を1行ずつ（TLSの接続が上限の時間までに閉じられなかったとき、客が平文のportで読む）
func ledgerText() string {
    l := task.Ledger()
    mut t := "root cap=${l.cap} used=${l.used} tasks=${l.tasks} shed=${l.shed} waits=${l.waits} ceilWaiting=${l.ceilWaiting} backlog=${l.backlog} parkShallow=${l.parkShallow} parkDeep=${l.parkDeep}\n"
    for p <- l.pools {
        t = t + "pool ${p.id} parent=${p.parent} cap=${p.cap} used=${p.used} tasks=${p.tasks} admit=${p.admit} shed=${p.shed} timeout=${p.timeout} evicted=${p.evicted} conns=${p.conns} cut=${p.cut}\n"
    }
    return t
}

// TLSのポートだけを deepTlsConn で立て、ほかのポートは entry の serveAll（serveArena）のまま立てる
func serveAll(ds []Item, gzw task.Local, cfg tls.Config?, port string, tport string, h2port string, h2tls string, p pg.Pool?) int {
    if cfg == nil {
        return serveArena(ds, gzw, nil, port, tport, h2port, h2tls, p)
    }
    t := http.server.NewTable(routes(ds, p))
    mut rc := 0
    _, _ = task.Run((s) => {
        _ = task.Spawn(s, () => {
            println("tls-ready ${tport}")
            _ = tls.Serve("0.0.0.0:${tport}", cfg, (c) => deepTlsConn(t, c))
            0
        })
        rc = serveArena(ds, gzw, nil, port, tport, h2port, h2tls, p)
        0
    }, wait: true)
    return rc
}
SRC
cat >> "$W/arena.sober" <<'SRC'

func main() int {
    tp := os.Getenv("STACKCHECK_TLS_PORT") catch nil
    if tp == nil {
        _, _ = task.Run((s task.Scope) => run("0", "0", "0", "0"), deadline: 4000 * task.MS)
    } else {
        // TLSの経路: 終わりは客が待つ条件（headWaitの満了で全部の接続が閉じられる）が決める。期限は上限
        _, _ = task.Run((s task.Scope) => run("0", tp, "0", "0"), deadline: 9000 * task.MS)
    }
    return 0
}
SRC
# measure <実行ファイル> → stack_hw を印字（失敗は空）
measure() {
    local x=$1 p
    : > "$W/out"
    env SOBER_PAR_STATS=1 SOBER_WORKERS=2 DATASET_PATH=testdata/httpcheck/dataset.json "$x" > "$W/out" 2> "$W/err" &
    local pid=$!
    for _ in $(seq 600); do grep -q '^ready' "$W/out" 2> /dev/null && break; sleep 0.05; done
    p=$(awk '/^ready/ { print $2; exit }' "$W/out")
    [ -n "$p" ] && node scripts/stackcheck.ts "$p" 16 300 > "$W/client" 2>&1
    wait $pid
    grep -o 'stack_hw=[0-9]*' "$W/err" | cut -d= -f2
}
"$S2" build "$W/arena.sober" -o "$W/srv" > "$W/b.log" 2>&1 || { echo "stackcheck: FAIL build ($(head -c 200 "$W/b.log"))"; exit 1; }
hw=$(measure "$W/srv")
# TLSの経路（tls.Serveの接続 — 握手とkの中で待ち、エリアを持ったまま待つ）: 最深のスタック ≤ TCB_TOP_ROOM + 1ページ + waitStack（std/tls — 接続の宣言に足す量）
# 止まったときの記録（TLSの接続が上限の時間までに閉じられなかったとき — 客が --stall で、その時点に出す）: サーバーは飛行記録（SOBER_FLIGHT。正常終了で
# unlinkされるので、起動の直後にハードリンクfl.keepで残す）とSOBER_CONN_DUMP（開発用。/ledgerの読みで接続のtaskの状態を #conn の行で標準エラーへ）で立てる。
# STACKCHECK_STALL = 客がその時点で走らせる文（fd ↔ ソケットのinode ↔ 客のport・io_uringの列・スレッドの状態とwchan）
stallCmd() {
    local pid=$1
    echo "for f in /proc/$pid/fd/*; do l=\$(readlink \$f 2>/dev/null); case \$l in socket:*) i=\${l#socket:[}; i=\${i%]}; echo \"fd \${f##*/} \$(ss -tnae 2>/dev/null | grep -F \" ino:\$i \" | awk '{print \$4, \$5, \$2, \$3}')\";; *io_uring*|*eventpoll*|*timerfd*) echo \"fd \${f##*/} \$l\";; esac; done
for f in /proc/$pid/fdinfo/*; do grep -q '^SqMask' \$f 2>/dev/null && { echo \"io_uring fd \${f##*/}:\"; head -12 \$f | sed 's/^/  /'; }; done
for t in /proc/$pid/task/*; do echo \"thread \${t##*/} \$(cut -d' ' -f3 \$t/stat 2>/dev/null) \$(cat \$t/wchan 2>/dev/null)\"; done"
}
measureTls() {
    local x=$1 tp pp
    tp=$(node -e 'const s=require("net").createServer().listen(0,"127.0.0.1",()=>{console.log(s.address().port);s.close()})')
    rm -f "$W/fl" "$W/fl.keep"
    : > "$W/out"
    env SOBER_FLIGHT="$W/fl" SOBER_CONN_DUMP=1 SOBER_PAR_STATS=1 SOBER_WORKERS=2 STACKCHECK_TLS_PORT=$tp TLS_CERT=testdata/crypto/httparena-server.crt TLS_KEY=testdata/crypto/httparena-server.key DATASET_PATH=testdata/httpcheck/dataset.json "$x" > "$W/out" 2> "$W/err" &
    local pid=$!
    for _ in $(seq 600); do grep -q '^tls-ready' "$W/out" 2> /dev/null && (exec 3<>/dev/tcp/127.0.0.1/$tp) 2> /dev/null && break; sleep 0.05; done
    ln "$W/fl" "$W/fl.keep" 2> /dev/null
    pp=$(awk '/^ready/ { print $2; exit }' "$W/out")
    STACKCHECK_STALL=$(stallCmd $pid) node --experimental-strip-types --no-warnings scripts/stackcheck.ts "$tp" 16 298 --tls --again 1500 --cap 30000 --stall "${pp:-0}" > "$W/tclient" 2> "$W/tstall"
    wait $pid
    grep -o 'stack_hw=[0-9]*' "$W/err" | cut -d= -f2
}
hwt=$(measureTls "$W/srv")
cp "$W/err" "$W/base-err"; cp "$W/fl.keep" "$W/base-fl" 2> /dev/null; cp "$W/tstall" "$W/base-tstall"
trim=$(grep -o ' trim=[0-9]*' "$W/err" | cut -d= -f2)
phw=$(grep -o 'park_hw=[0-9]*' "$W/err" | cut -d= -f2)
rhw=$(grep -o 'req_hw=[0-9]*' "$W/err" | cut -d= -f2)
limp=$((4096 - 64))
# 接続のtaskがエリアの形（本体の枠はページ0の余白・下はワーカーのエリア）で走ったか: 入らなかった数area_farが0（framestatの @roomの予測と実際の照合）
# サーバーが閉じた接続の数（客のclosed — 2周目の後、上限の時間〔30秒 — ハングの保険。閉じるまでの時間は見ない〕までにheadWaitの満了で閉じられた本数）
clt=$(awk '/^closed/ { print $2 }' "$W/tclient")
# 待ちを測る条件（1往復目が早く終わる — scripts/stackcheck.ts）を満たした組があったか。slowなら待ちを測っていないので、trim・closed・req_hwは見ない
probe=$(sed -n 's/^probe //p' "$W/tclient")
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
    if [ "${t118:-x}" = 0 ] && grep -q '^ok 4800$' "$W/tclient"; then echo "stackcheck: m118 caught (trim 0)"; else echo "stackcheck: FAIL — mutant 118 was not caught (trim ${t118:-none} · probe $(sed -n 's/^probe //p' "$W/tclient"))"; fail=1; fi
    "$S2" build "$W/arena.sober" --rt-mutant=199 -o "$W/srv199" > "$W/b.log" 2>&1 || { echo "stackcheck: FAIL build m199"; exit 1; }
    measureTls "$W/srv199" > /dev/null
    r199=$(grep -o 'req_hw=[0-9]*' "$W/err" | cut -d= -f2)
    c199=$(awk '/^closed/ { print $2 }' "$W/tclient")
    if [ "${r199:-x}" = 0 ] && [ "${c199:-x}" = 16 ] && grep -q '^ok 4800$' "$W/tclient"; then echo "stackcheck: m199 caught (closed 16 · req_hw 0)"; else echo "stackcheck: FAIL — mutant 199 was not caught as a missing second trim (closed ${c199:-none} · req_hw ${r199:-none} · probe $(sed -n 's/^probe //p' "$W/tclient"))"; fail=1; fi
    # 張り直し: 1組目の1往復目だけを遅らせると、2組目で測る（probe ok と時間2つ）
    STACKCHECK_SLOW=400x1 measureTls "$W/srv" > /dev/null
    rs=$(grep -o 'req_hw=[0-9]*' "$W/err" | cut -d= -f2)
    ps=$(sed -n 's/^probe //p' "$W/tclient")
    if [[ $ps =~ ^ok\ [0-9]+\ [0-9]+$ ]] && [ "${rs:-0}" -gt 0 ]; then echo "stackcheck: slow first set was measured again (first trip ${ps#* } ms · req_hw $rs)"; else echo "stackcheck: FAIL — a slow first round trip did not lead to a second set of connections (probe ${ps:-none} · req_hw ${rs:-none})"; fail=1; fi
    measureTls "$W/srv60" > /dev/null
    r60=$(grep -o 'req_hw=[0-9]*' "$W/err" | cut -d= -f2)
    if [ -n "$r60" ] && [ "$r60" -gt "$REQ_LIM" ] && grep -q '^ok 4800$' "$W/tclient"; then echo "stackcheck: m60 caught (TLS req_hw $r60 > $REQ_LIM)"; else echo "stackcheck: FAIL — mutant 60 was not caught on the TLS path (req_hw ${r60:-none} · probe $(sed -n 's/^probe //p' "$W/tclient"))"; fail=1; fi
    if [ -n "$a60" ] && [ "$a60" -gt 0 ] && grep -q '^ok 4800$' "$W/client"; then echo "stackcheck: m60 caught (area_far $a60)"; else echo "stackcheck: FAIL — mutant 60 was not caught (area_far ${a60:-none} · client $(head -c 120 "$W/client"))"; fail=1; fi
fi
if [ "${probe%% *}" = slow ]; then
    echo "stackcheck: FAIL — TLS: the condition for measuring the waits did not hold: in every set of 16 connections the first round trip took longer than 250 ms (slowest per set: ${probe#* } ms), so the first sweep may miss the first wait. The stack of a waiting connection was not measured (a slow machine, not a missing trim)"
    exit 1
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
if [ "${clt:-x}" != 16 ]; then
    echo "stackcheck: FAIL — TLS: the server closed ${clt:-none} of 16 connections by headWait within the cap after the second request: the deadline sweep did not visit them (req_hw is not checked)"; fail=1
    # 止まったときの記録: 閉じられた接続の時間・閉じられなかった接続・台帳・接続のtaskの状態（#conn）・fdとスレッド・閉じられなかった接続ごとの飛行記録の列
    grep -v '^end ' "$W/base-tstall" | sed 's/^/  /'
    echo "  closed: $(grep -o 'ms=[0-9]*' "$W/base-tstall" | cut -d= -f2 | sort -n | tr '\n' ' ')"
    # TCBの番地は飛行記録と同じ16進も添える
    awk '/^#conn now/ { k++; b = "" } k && /^#conn/ { l = $0; if (match(l, /tcb=[0-9]+/)) l = l sprintf(" (0x%x)", substr(l, RSTART + 4, RLENGTH - 4) + 0); b = b "  " l "\n" } END { printf "%s", b }' "$W/base-err"
    for lp in $(sed -n 's/^stall lport=\([0-9]*\).*/\1/p' "$W/base-tstall" | head -4); do
        echo "  flight --conn $lp (last 12):"
        node --experimental-strip-types --no-warnings scripts/flight.ts "$W/base-fl" --conn "$lp" 2>&1 | tail -12 | sed 's/^/    /'
    done
elif [ -z "$rhw" ] || [ "$rhw" = 0 ]; then
    echo "stackcheck: FAIL — TLS: req_hw=${rhw:-none}: the second trim did not come: every connection was closed by the deadline sweep, but none was trimmed twice on the same area (the mark in rdl.sober rdlTrim did not work)"; fail=1
elif [ "$rhw" -gt "$REQ_LIM" ]; then
    echo "stackcheck: FAIL — a TLS connection wrote $rhw B deep on its area between two waits > $REQ_LIM B (one page − 64): a request touches one more stack page"; fail=1
fi
[ $fail = 0 ] && echo "stackcheck: PASS (stack_hw $hw ≤ $lim B · area_far 0 · TLS stack_hw $hwt ≤ $limt B · TLS closed $clt · first trip ${probe#* } ms · trim $trim · park_hw $phw ≤ $limp B · req_hw $rhw ≤ $REQ_LIM B)"
exit $fail
