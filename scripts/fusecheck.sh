#!/usr/bin/env bash
# fusecheck（送信バッファリングの検査 — 旧report-fuse-1の畳みの検査を作り直した）: testdata/httpcheck/srv.soberをW2（netのringのパス）で立て、1本のkeep-aliveの接続で
# リクエストをN本順に送り（curlのURLの列 — 前のレスポンスを読んでから次を送る）、飛行記録（SOBER_FLIGHT — scripts/flight.ts --summary）で
# 1リクエストあたりのENTER（io_uring_enter）とRUN（taskの走り）を数える。送信バッファリングなら ≈ 1回ずつ・送信バッファリングしないパス（SOBER_NET_FUSE=0）は ≈ 2回ずつ。
# 判定: 既定 ≤ 1.4かつFUSE=0 ≥ 1.6（基準が効いていること）・全レスポンスが揃うこと（8本の接続を並べた回も）。
# 遅い読み手（testdata/httpcheck/slowread.py）: 受けのウィンドウの小さい相手がリクエストを1本ずつ送りながら作りより遅く読むkeep-aliveの接続1本（送りのバッファが満ちたまま
# 送信バッファリングが短くなる）。送り残しの後のスリープが保険のtimeoutまで滞ると1本ごとに ≈100 ms伸びる — 30秒以内に全レスポンスを読み切ること。
# 記録の詰め: NR_QS（接続の記録では頭の読んだバイト数と送りの状態・listener の記録では列の本数と上限）を素で読み書きするのは qoff* / sst* / lq* の 6 関数だけ。
# 留める相手を混ぜた溢れ（testdata/httpcheck/hold.py — 受けのウィンドウ2 KBで ≈8 KBのレスポンスのリクエストを900本送り一切読まない接続4本 → 満ちた後の送信バッファリングが未完で留まる）:
# その間にkeep-aliveの接続2本でN × 10本を送り、送り場に入らなかった送信バッファリング（飛行記録のPOSTのb = 0・長さ ≤ 16384）が0であること
# 集める送り（HTTP/2の平文）: testdata/httpcheck/h2gather.sober（h2c）に要求32本の波を20回。/tinyの波は集める送り0・/midの波は > 0（飛行記録のPOSTのres = 8）。--mutantsでgather-off・gather-tiny-always
# --mutants: ミュータント40（送信バッファリングのMSG_WAITALLを落とす — 短い完了が誤りになり接続が切れる）・41（フラグを消費しても送信バッファリングしない）・42（チャンクを空きへ返さない）でビルドしたsrvに
#   判定を掛け、どれも落ちることを確認する
# 遅い読み手が28秒で読み切れなければ、その時点の記録（ソケットの列・台帳・接続のtaskの状態〔SOBER_CONN_DUMP〕・io_uringの列・スレッドの状態）を出す。
#   scripts/fusecheck.sh [--mutants] [本数（既定 200）]
set -uo pipefail
cd "$(dirname "$0")/.."
S2=${STAGE2:-out/stage2/sober2}
MUT=0
[ "${1:-}" = --mutants ] && { MUT=1; shift; }
N=${1:-200}
W=$(mktemp -d)
SP=
trap '[ -n "$SP" ] && kill $SP 2>/dev/null; rm -rf "$W"' EXIT
urls=()
for i in $(seq "$N"); do urls+=("http://127.0.0.1:PORT/baseline11?a=$i&b=1"); done
# run <srv> <env…> → "<レスポンスの数> <enter/req> <run/req>"
run() {
    local srv=$1; shift
    rm -f "$W/fl"
    : > "$W/srv.out"
    env SOBER_WORKERS=2 SOBER_FLIGHT="$W/fl" DATASET_PATH=testdata/httpcheck/dataset.json "$@" "$srv" 0 > "$W/srv.out" 2> "$W/srv.err" &
    SP=$!
    local port=
    for _ in $(seq 100); do
        port=$(sed -n 's/^ready \([0-9]*\)$/\1/p' "$W/srv.out")
        [ -n "$port" ] && break
        sleep 0.05
    done
    [ -z "$port" ] && { kill $SP 2>/dev/null; SP=; echo "0 0 0"; return; }
    if [ -n "${PAR:-}" ]; then
        # 並ぶ接続（同じワーカーに2本以上が載る — 送りの完了が受けより先に取り込まれ、受けの待ちへ移るパスを通る）
        local k
        for k in $(seq "$PAR"); do timeout 20 curl -s -m 15 -w '\n' "${urls[@]//PORT/$port}" > "$W/resp.$k" 2>/dev/null & done
        wait $(jobs -p | grep -vx "$SP")
        cat "$W"/resp.* > "$W/resp"; rm -f "$W"/resp.*
    else
        timeout 20 curl -s -m 15 -w '\n' "${urls[@]//PORT/$port}" > "$W/resp" 2>/dev/null
    fi
    kill $SP 2>/dev/null; wait $SP 2>/dev/null; SP=
    local got
    got=$(grep -c '^[0-9]' "$W/resp")
    [ -f "$W/fl" ] || { echo "$got 0 0"; return; }
    node --experimental-strip-types --no-warnings scripts/flight.ts "$W/fl" --summary | tail -1 |
        awk -v got="$got" '{ for (i = 1; i <= NF; i++) { split($i, a, "="); c[a[1]] = a[2] } } END { n = got > 0 ? got : 1; printf "%d %.3f %.3f\n", got, c["ENTER"] / n, c["RUN"] / n }'
}
# judge <名前> <srv> → 0 = 畳みの判定が通る
judge() {
    local name=$1 srv=$2 a b
    read -r ga ea ra <<< "$(run "$srv")"
    read -r gb eb rb <<< "$(run "$srv" SOBER_NET_FUSE=0)"
    read -r gc ec rc <<< "$(PAR=8 run "$srv")"
    echo "fusecheck: $name — fuse: resp $ga/$N enter/req $ea run/req $ra · SOBER_NET_FUSE=0: resp $gb/$N enter/req $eb run/req $rb · 8 conns: resp $gc/$((8 * N)) enter/req $ec run/req $rc"
    [ "$ga" = "$N" ] && [ "$gb" = "$N" ] && [ "$gc" = "$((8 * N))" ] && awk -v ea="$ea" -v eb="$eb" -v ra="$ra" 'BEGIN { exit !(ea <= 1.4 && ra <= 1.4 && eb >= 1.6) }'
}
"$S2" build testdata/httpcheck/srv.sober --emit=elf --passes -o "$W/srv" > "$W/b.log" 2>&1 || { echo "fusecheck: FAIL build ($(head -c 200 "$W/b.log"))"; exit 1; }
bad=0
# 記録の詰めの検査: NR_QSの素の読み書きがqoff* / sst* の外に無いこと
raw=$(awk '/^func /{f=$2} /NR_QS/ && !/^const NR_QS/ && f !~ /^(qoffGet|qoffSet|sstGet|sstSet|lqGet|lqSet)\(/' src/compiler/lower/netring.sober | grep -v '^ *//')
[ -n "$raw" ] && { echo "fusecheck: FAIL — raw NR_QS access outside qoff*/sst*/lq*: $raw"; bad=1; }
judge base "$W/srv" || { echo "fusecheck: FAIL — the posted send is not taken or loses responses"; bad=1; }
# slow <名前> <srv> → 0 = 遅い読み手の接続で全レスポンスを読み切る（120秒はハングの保険）
slow() {
    local name=$1 srv=$2 port= r rc
    # SOBER_CONN_DUMP（開発用）: task.Ledger()の読みのたびに、rtが期限の列の接続のtaskの状態（#conn の行）を標準エラーへ出す。止まったときの /ledger の読みが合図
    : > "$W/srv.out"
    env SOBER_CONN_DUMP=1 SOBER_WORKERS=2 DATASET_PATH=testdata/httpcheck/dataset.json "$srv" 0 > "$W/srv.out" 2> "$W/srv.err" &
    SP=$!
    for _ in $(seq 600); do port=$(sed -n 's/^ready \([0-9]*\)$/\1/p' "$W/srv.out"); [ -n "$port" ] && break; sleep 0.05; done
    # 上限（120秒）はハングの保険: 読み切るまでの時間は見ない（止まる形 — ミュータント40 — は上限まで読み切れない）
    SINGLES=1200 READ=4096 timeout 120 python3 -I testdata/httpcheck/slowread.py "$port" 1 2 > "$W/slow.out" 2>&1 &
    local pp=$!
    for _ in $(seq 1180); do kill -0 $pp 2>/dev/null || break; sleep 0.1; done
    # 118秒で読み切れなければ、止まった時点の状態を出す（ソケットの送り・受けの列・台帳〔別の接続で /ledger〕・接続のtaskの状態〔#conn — ワーカー・
    # io_uringかepollか・期限・待ちの種類〕・スレッドの状態・io_uringの列）
    if kill -0 $pp 2>/dev/null; then
        echo "fusecheck: $name — slow reader stalled at 118 s; state:"
        ss -tnioe "( sport = :$port or dport = :$port )" 2>&1 | sed 's/^/  ss: /'
        local nd; nd=$(grep -c '^#conn now' "$W/srv.err")
        curl -s -m 3 "http://127.0.0.1:$port/ledger" 2>&1 | sed 's/^/  ledger: /'
        awk -v n="$nd" '/^#conn now/ { k++ } k > n && /^#conn/' "$W/srv.err" | sed 's/^/  /'
        for f in /proc/$SP/fd/*; do echo "  fd $(basename "$f") $(readlink "$f" 2>/dev/null)"; done | grep -E 'socket|io_uring|eventpoll|timerfd'
        for f in /proc/$SP/fdinfo/*; do grep -q '^SqMask' "$f" 2>/dev/null && { echo "  io_uring fd $(basename "$f"):"; head -12 "$f" | sed 's/^/    /'; }; done
        for t in /proc/$SP/task/*; do echo "  thread $(basename "$t") $(cut -d' ' -f3 "$t/stat" 2>/dev/null) $(cat "$t/wchan" 2>/dev/null)"; done
    fi
    wait $pp; rc=$?
    r=$(tail -1 "$W/slow.out")
    kill $SP 2>/dev/null; wait $SP 2>/dev/null; SP=
    echo "fusecheck: $name — slow reader: $r"
    case $r in "read ms:"*) return 0 ;; *) return 1 ;; esac
}
slow base "$W/srv" || { echo "fusecheck: FAIL — a slow reader stalls or loses the connection"; bad=1; }
# held <名前> <srv> → 0 = 留める相手を混ぜても送信バッファリングが溢れない
held() {
    local name=$1 srv=$2 port= k ov
    rm -f "$W/fl"
    : > "$W/srv.out"
    env SOBER_WORKERS=2 SOBER_FLIGHT="$W/fl" DATASET_PATH=testdata/httpcheck/dataset.json "$srv" 0 > "$W/srv.out" 2> "$W/srv.err" &
    SP=$!
    for _ in $(seq 600); do port=$(sed -n 's/^ready \([0-9]*\)$/\1/p' "$W/srv.out"); [ -n "$port" ] && break; sleep 0.05; done
    # 留める相手4本が送り終えた（hold.py の "sent" の行）後に、ほかの接続の要求を始める。相手は30秒保ち、要求が終わったら止める（順で重ねる — 経過時間で決めない）
    local hps=() cps=()
    for k in 1 2 3 4; do timeout 60 python3 -I testdata/httpcheck/hold.py "$port" 900 3 30 > "$W/hold.$k" 2>&1 & hps+=($!); done
    for _ in $(seq 600); do [ "$(cat "$W"/hold.[1-4] 2> /dev/null | grep -c '^sent')" -ge 4 ] && break; sleep 0.05; done
    for k in 1 2; do for _ in $(seq 10); do timeout 60 curl -s -m 30 "${urls[@]//PORT/$port}" > /dev/null; done & cps+=($!); done
    wait "${cps[@]}" 2>/dev/null
    kill "${hps[@]}" 2> /dev/null; wait "${hps[@]}" 2> /dev/null
    kill $SP 2>/dev/null; wait $SP 2>/dev/null; SP=
    ov=$(node --experimental-strip-types --no-warnings scripts/flight.ts "$W/fl" | awk '/ POST / { split($6, w, "="); t++; if ($NF == "res=0" && w[2] + 0 <= 16384) o++ } END { printf "%d %d", t, o }')
    echo "fusecheck: $name — held readers: posts/overflow ${ov}"
    [ "${ov#* }" = 0 ] && [ "${ov% *}" -gt 0 ]
}
held base "$W/srv" || { echo "fusecheck: FAIL — a held slow reader makes other connections' posted sends overflow"; bad=1; }
# 集める送り（HTTP/2の平文 — netring.sober op 34〜36）: 接続1本で要求32本の波を20回。小さい本文（/tiny — 2バイト）だけの波は集める送りを使わず
# （飛行記録のPOSTのres = 8が0 — 今の形の1回の送り）、4000バイトの本文（/mid）の波は使う（> 0）。応答は全部（640本）。サーバーはSOBER_MUX_POISON=1
# （返したチャンクを0xA5で塗る）で走らせ、客は本文に0xA5のある応答を数えない
gcount() { # <srv> <path> → "<応答の数> <集める送りの数>"
    local srv=$1 path=$2 port= r
    rm -f "$W/fl"
    : > "$W/g.out"
    env SOBER_WORKERS=2 SOBER_MUX_POISON=1 SOBER_FLIGHT="$W/fl" "$srv" > "$W/g.out" 2> "$W/g.err" &
    SP=$!
    for _ in $(seq 100); do port=$(sed -n 's/^ready \([0-9]*\)$/\1/p' "$W/g.out"); [ -n "$port" ] && break; sleep 0.05; done
    [ -z "$port" ] && { kill $SP 2>/dev/null; SP=; echo "0 0"; return; }
    r=$(timeout 30 node --experimental-strip-types --no-warnings testdata/httpcheck/h2gather.ts "$port" "$path" 20 2>/dev/null | sed -n 's/^ok=\([0-9]*\).*/\1/p')
    kill $SP 2>/dev/null; wait $SP 2>/dev/null; SP=
    echo "${r:-0} $(node --experimental-strip-types --no-warnings scripts/flight.ts "$W/fl" 2>/dev/null | grep -c ' POST .*res=8$')"
}
gjudge() { # <名前> <srv> → 0 = /tinyの波で集める送り0・/midの波で > 0・応答が全部
    local name=$1 srv=$2 ta tg ma mg
    read -r ta tg <<< "$(gcount "$srv" /tiny)"
    read -r ma mg <<< "$(gcount "$srv" /mid)"
    echo "fusecheck: $name — h2 gather: /tiny resp $ta/640 gather $tg · /mid resp $ma/640 gather $mg"
    [ "$ta" = 640 ] && [ "$ma" = 640 ] && [ "$tg" = 0 ] && [ "$mg" -gt 0 ]
}
"$S2" build testdata/httpcheck/h2gather.sober --emit=elf --passes -o "$W/h2g" > "$W/bg.log" 2>&1 || { echo "fusecheck: FAIL build h2gather ($(head -c 200 "$W/bg.log"))"; exit 1; }
gjudge base "$W/h2g" || { echo "fusecheck: FAIL — the plain HTTP/2 gather send is not taken for large bodies, or is taken for a wave of tiny ones"; bad=1; }
if [ $MUT = 1 ]; then
    # gather-off（いつも今の形 — /midの波で集める送り0）・gather-tiny-always（小さい本文も集める送り — /tinyの波で > 0）・
    # gather-pin-skip（参照した本文を送りの前に返す — 塗ったバイトの応答を客が数えない）
    for m in gather-off gather-tiny-always gather-pin-skip; do
        "$S2" build testdata/httpcheck/h2gather.sober --emit=elf --passes --rt-mutant=$m -o "$W/h2g$m" > "$W/bg.log" 2>&1 || { echo "fusecheck: FAIL build h2gather $m"; exit 1; }
        gjudge "$m" "$W/h2g$m" && { echo "fusecheck: FAIL — mutant $m was not caught"; bad=1; } || echo "fusecheck: $m caught"
    done
    for m in 40 41 42; do
        "$S2" build testdata/httpcheck/srv.sober --emit=elf --passes --rt-mutant=$m -o "$W/srv$m" > "$W/b.log" 2>&1 || { echo "fusecheck: FAIL build m$m"; exit 1; }
        case $m in 41) judge "m$m" "$W/srv$m" ;; 42) held "m$m" "$W/srv$m" ;; *) slow "m$m" "$W/srv$m" ;; esac && { echo "fusecheck: FAIL — mutant $m was not caught"; bad=1; } || echo "fusecheck: m$m caught"
    done
fi
[ $bad = 0 ] && echo "fusecheck: PASS"
exit $bad
