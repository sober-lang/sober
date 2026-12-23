#!/usr/bin/env bash
# segvcheck: rt.segv（SIGSEGVの口）の判定の検査。題材 = testdata/segvcheck/main.sober（枠の大きい再帰）。
#   ① 子のtaskの深い再帰はStackExceededのtaskの死（死因を印字する開発用のビルド --rt-mutant=14で、102と `panic: StackExceeded{}`）。
#      通常のビルドでは、死は罠で受けられ、プロセスは0で終わる
#   ② mainのtaskの深い再帰は `panic: StackExceeded{}` で102（プロセスのスタックの下端の判定）
#   ③ 計測用のミュータント97（罠の中で番地8を読む子）は、巻き戻らずにSIGSEGVで終わり（終了状態139）、標準エラーの1行目が
#      `fatal: invalid memory access at 0x0000000000000008 (pc 0x…)`、2行目が処理系の不具合の文面（ワーカー1と8の両方）
#   ④ Serveの接続のtaskの深い再帰（ディープスリープの後 — ワーカーのエリアが帯の要素の対のエリア）: 下の④の注記
#   scripts/segvcheck.sh
set -uo pipefail
cd "$(dirname "$0")/.."
S2=${STAGE2:-out/stage2/sober2}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
# ③はコアダンプを作るので、この検査の中では作らない。core_patternがパイプのときカーネルはRLIMIT_COREの0を見ないが、
# 1バイトの上限はパイプでもファイルでもダンプを書かない（ulimit -cの単位はブロックなので1バイトを指定できない）
prlimit --pid $$ --core=1:1 2>/dev/null || ulimit -c 0
fail=0
src=testdata/segvcheck/main.sober
"$S2" build "$src" -o "$W/sv" > "$W/b.log" 2>&1 || { echo "segvcheck: FAIL build: $(tail -c 300 "$W/b.log")"; exit 1; }
"$S2" build "$src" --rt-mutant=14 -o "$W/sv14" > "$W/b14.log" 2>&1 || { echo "segvcheck: FAIL build mutant 14: $(tail -c 300 "$W/b14.log")"; exit 1; }
"$S2" build "$src" --rt-mutant=97 -o "$W/sv97" > "$W/b97.log" 2>&1 || { echo "segvcheck: FAIL build mutant 97: $(tail -c 300 "$W/b97.log")"; exit 1; }

for w in 1 8; do
    # ① 通常のビルド: 子の死は罠で受けられる
    SOBER_WORKERS=$w "$W/sv" task > "$W/o" 2> "$W/e"; ec=$?
    [ $ec = 0 ] || { echo "segvcheck: FAIL W$w task: exit $ec: $(head -c 200 "$W/e")"; fail=1; }
    # ① 死因: StackExceeded
    SOBER_WORKERS=$w "$W/sv14" task > "$W/o" 2> "$W/e"; ec=$?
    if [ $ec != 102 ] || [ "$(head -n 1 "$W/e")" != "panic: StackExceeded{}" ]; then
        echo "segvcheck: FAIL W$w task (mutant 14): exit $ec: $(head -c 200 "$W/e")"; fail=1
    fi
    # ② mainのtask
    SOBER_WORKERS=$w "$W/sv" main > "$W/o" 2> "$W/e"; ec=$?
    if [ $ec != 102 ] || [ "$(head -n 1 "$W/e")" != "panic: StackExceeded{}" ]; then
        echo "segvcheck: FAIL W$w main: exit $ec: $(head -c 200 "$W/e")"; fail=1
    fi
    # ③ 不正なアクセス: 巻き戻らず、SIGSEGVで終わる
    # シェルの「Segmentation fault」の通知は捨てる（子のシェルの標準エラー）
    { SOBER_WORKERS=$w "$W/sv97" > "$W/o" 2> "$W/e"; ec=$?; } 2> /dev/null
    l1=$(sed -n 1p "$W/e")
    l2=$(sed -n 2p "$W/e")
    if [ $ec != 139 ] || ! [[ $l1 =~ ^fatal:\ invalid\ memory\ access\ at\ 0x0000000000000008\ \(pc\ 0x[0-9a-f]{16}\)$ ]] || ! [[ $l2 == "fatal: this is a bug in the Sober compiler or runtime, not in the program (sober "*")"* ]]; then
        echo "segvcheck: FAIL W$w mutant 97: exit $ec (want 139 = SIGSEGV): $(head -c 300 "$W/e")"; fail=1
    fi
    [ -s "$W/o" ] && { echo "segvcheck: FAIL W$w mutant 97: the program kept running ($(head -c 100 "$W/o"))"; fail=1; }
done
# ④ Serveの接続のtask（帯の要素 — 対のエリアのガードは、そのエリアがワーカーへ移る交換で初めて置く。task.sober bandNew・area.sober areaGuardRaw）:
#    深くスリープする接続8本（/sleep — 各ワーカーがその接続の対のエリアを受け取る）の後に、ワーカーのエリアの上で深く再帰する接続4本（/deep）。
#    通常のビルドでは/deepの接続だけがStackExceededで死に、サーバーは/sleepと/okに答え続ける。自己点検: ミュータント183（交換で印を見ずにガードの
#    無いエリアを渡す）では、溢れが他のエリアへ届いて不正なアクセスで終わる（ワーカー2 — M:Nの形のときだけ接続のtaskはエリアを使う）
srv=testdata/segvcheck/srv.sober
"$S2" build "$srv" -o "$W/srv" > "$W/bs.log" 2>&1 || { echo "segvcheck: FAIL build $srv: $(tail -c 300 "$W/bs.log")"; exit 1; }
"$S2" build "$srv" --rt-mutant=183 -o "$W/srv183" > "$W/bs.log" 2>&1 || { echo "segvcheck: FAIL build $srv mutant 183: $(tail -c 300 "$W/bs.log")"; exit 1; }
# conn <bin> → "slept <答えた/sleepの数> ok <答え> alive|dead <終了状態>"
# 順は時間でなく合図で作る: 眠る8本が全部眠りに入った（/tasks = 8 + 問い合わせ）後に /deep を送り、/ok を見た後に合図のファイル（SEGV_GATE）を置いて眠りを解く
conn() {
    rm -f "$W/gate"
    : > "$W/so"
    SOBER_WORKERS=2 SEGV_GATE="$W/gate" "$1" > "$W/so" 2> "$W/se" &
    local p=$! port="" k cps=()
    for _ in $(seq 600); do port=$(sed -n 's/^ready //p' "$W/so"); [ -n "$port" ] && break; sleep 0.1; done
    for k in 1 2 3 4 5 6 7 8; do curl -s -m 60 "http://127.0.0.1:$port/sleep" > "$W/c$k" & cps+=($!); done
    for _ in $(seq 600); do [ "$(curl -s -m 30 "http://127.0.0.1:$port/tasks")" -ge 9 ] 2> /dev/null && break; kill -0 $p 2> /dev/null || break; sleep 0.05; done
    for k in 1 2 3 4; do curl -s -m 30 "http://127.0.0.1:$port/deep" > /dev/null; done
    local ok
    ok=$(curl -s -m 30 "http://127.0.0.1:$port/ok")
    : > "$W/gate"
    wait "${cps[@]}"
    local alive=dead
    # fatal の行を書いたサーバーは終わる途中なので、終わり切るのを待ってから生死を見る（書いてから exit までの間の kill -0 は生きて見える）
    if grep -q 'fatal:' "$W/se"; then for _ in $(seq 300); do kill -0 $p 2> /dev/null || break; sleep 0.1; done; fi
    kill -0 $p 2> /dev/null && alive=alive
    # 30秒待っても消えないなら、fatal の後に終われない rt の側の不具合として名前を付けて落とす（生きている扱いにしない）
    grep -q 'fatal:' "$W/se" && [ $alive = alive ] && alive=undead
    { kill $p; wait $p; } 2> /dev/null
    echo "slept $(cat "$W"/c[1-8] | grep -o slept | wc -l) ok ${ok:-none} $alive $(head -c 80 "$W/se" | tr '\n' ' ')"
}
# 自己点検: fatal の行を書いてから2秒後に終わる偽のサーバー（testdata/segvcheck/slowexit.mjs）を、conn が dead と読む事（生死を見る前に終わるのを待つ）
printf '#!/bin/sh\nexec node %s\n' "$PWD/testdata/segvcheck/slowexit.mjs" > "$W/slowexit"; chmod +x "$W/slowexit"
rs=$( { conn "$W/slowexit"; } 2> /dev/null)
[[ "$rs" == *" dead fatal: invalid memory access"* ]] || { echo "segvcheck: FAIL self-check: a server that exits 2 s after its fatal line was read as: $rs"; fail=1; }
for k in 1 2 3; do
    r=$(conn "$W/srv")
    [[ "$r" == "slept 8 ok ok alive "* ]] || { echo "segvcheck: FAIL connection tasks (run $k): $r"; fail=1; }
done
r183=$( { conn "$W/srv183"; } 2> /dev/null)
[[ "$r183" == *" undead "* ]] && { echo "segvcheck: FAIL mutant 183: the server wrote the fatal line but was still running 30 s later: $r183"; fail=1; }
[[ "$r183" == *" dead fatal: invalid memory access"* ]] || { echo "segvcheck: FAIL mutant 183 not caught: $r183"; fail=1; }
echo "segvcheck: stack overflow of a child task and of main = StackExceeded, invalid access (mutant 97) = SIGSEGV with the fatal line, W1 and W8; connection tasks after deep sleeps × 3 runs (mutant 183: ${r183:0:60}), fail=$fail"
exit $fail
