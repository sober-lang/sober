#!/usr/bin/env bash
# mapcap: 新しい接続の task のチャンクが作れないとき（写像の数の上限 vm.max_map_count に届いた形 — 開発用 SOBER_MAPCAP で模造）、Serve はその接続だけを
# 断り、入場済みの接続は応答し続けること（rt.task_new_in の失敗は呼んだ受け付けのループを死なせず、その子だけの shed）。
#   ① testdata/mapcap/main.sober を SOBER_MAPCAP=300 で走らせ、scripts/mapcap.ts が接続を足していって断られる接続を20本出した後、保持した接続の全部に
#      GET をもう1回送り、全部が 200 で答える（ワーカー4 × 経路 {自動〔ring〕, SOBER_IO=1〔epoll〕}）
#   ② 自己点検: ミュータント120（SpawnIn でもチャンクの失敗で死ぬ — 直しの前の形）では、保持した接続の一部しか答えない
#   ③ 写像の数: SOBER_MAPCAP なしで3,000本を保持したとき、サーバーの写像（/proc/<pid>/maps の行）の増えが100未満（task のチャンクとエリアは
#      アリーナから切り出し、ガードは MADV_GUARD_INSTALL で置くので、写像は接続の数に依らない）。カーネルが MADV_GUARD_INSTALL を持たない（6.13 より前）なら
#      ③ は飛ばす。自己点検: ミュータント121（ガードを常に mprotect で置く）では増えが3,000以上
#   ④ ページテーブル: ③と同じ3,000本で、VmPTEの増えが1本あたり512 B未満。全部を閉じて張り直した後も。自己点検: ミュータント184（帯の対のエリアにいつもガードを置く）・
#      185（taskの終わりが未ガードのエリアの上を走る）で越える（③と同じくMADV_GUARD_INSTALLのあるカーネルだけ）
#   scripts/mapcap.sh
set -uo pipefail
cd "$(dirname "$0")/.."
S2=${STAGE2:-out/stage2/sober2}
source scripts/gatelib.sh
# サーバーは接続を3,000本持つので、fd の soft の上限を上げる（多くの環境の既定は1024で、届くと受け付けが止まり本数も台帳も崩れる）
need_nofile mapcap 4096; rc=$?
[ $rc = 2 ] && exit 1
[ $rc = 1 ] && exit 0
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
fail=0
"$S2" build testdata/mapcap/main.sober --emit=elf --passes -o "$W/ok" > "$W/b.log" 2>&1 || { echo "mapcap: FAIL build ($(head -c 200 "$W/b.log"))"; exit 1; }
"$S2" build testdata/mapcap/main.sober --emit=elf --passes --rt-mutant=120 -o "$W/m120" > "$W/b.log" 2>&1 || { echo "mapcap: FAIL build mutant 120 ($(head -c 200 "$W/b.log"))"; exit 1; }
# run <bin> [env…] → mapcap.ts の出力（held H shed S recheck R）
run() {
    local bin=$1
    shift
    env "$@" SOBER_MAPCAP=300 "$bin" > "$W/srv.out" 2>&1 &
    local p=$! port=""
    for _ in $(seq 100); do port=$(sed -n 's/^ready //p' "$W/srv.out"); [ -n "$port" ] && break; sleep 0.1; done
    [ -n "$port" ] && timeout 120 node --experimental-strip-types --no-warnings scripts/mapcap.ts "$port"
    kill $p 2> /dev/null; wait $p 2> /dev/null
}
for io in "" 1; do
    got=$(run "$W/ok" SOBER_WORKERS=4 ${io:+SOBER_IO=$io})
    read -r _ h _ s _ r <<< "$got"
    if [ -z "${r:-}" ] || [ "$h" -le 0 ] || [ "$s" -le 0 ] || [ "$r" != "$h" ]; then
        echo "mapcap: FAIL SOBER_IO=${io:-auto}: $got (want shed > 0 and recheck = held)"; fail=1
    fi
    echo "  SOBER_IO=${io:-auto}: $got" >> "$W/sum"
done
got=$(run "$W/m120" SOBER_WORKERS=4)
read -r _ h _ s _ r <<< "$got"
if [ -n "${r:-}" ] && [ "$r" = "$h" ]; then
    echo "mapcap: FAIL mutant 120 not caught: $got"; fail=1
fi
# vmas <bin>: SOBER_MAPCAP なしで3,000本を保持したときの写像の行の増えと、ページテーブル（VmPTE）の増えの1本あたりのバイト数。
# ページテーブルは、全部を閉じて3,000本を張り直した後（チャンクの再利用 — taskの終わりの道）にももう一度見る
vmas() {
    SOBER_WORKERS=4 "$1" > "$W/srv.out" 2>&1 &
    local p=$! port="" m0 m1 t0 t1 t2 h out=""
    for _ in $(seq 100); do port=$(sed -n 's/^ready //p' "$W/srv.out"); [ -n "$port" ] && break; sleep 0.1; done
    m0=$(wc -l < /proc/$p/maps)
    t0=$(awk '/^VmPTE/ {print $2}' /proc/$p/status)
    for round in 1 2; do
        mkfifo "$W/in"
        node --experimental-strip-types --no-warnings scripts/mapcap.ts "$port" hold 3000 < "$W/in" > "$W/hold.out" 2>&1 &
        h=$!
        exec 7> "$W/in"
        for _ in $(seq 600); do grep -q held "$W/hold.out" && break; sleep 0.1; done
        if [ $round = 1 ]; then
            m1=$(wc -l < /proc/$p/maps); t1=$(awk '/^VmPTE/ {print $2}' /proc/$p/status); out=$(cat "$W/hold.out")
        else
            t2=$(awk '/^VmPTE/ {print $2}' /proc/$p/status)
        fi
        exec 7>&-
        wait $h; rm -f "$W/in"
        # 閉じた接続のtaskが終わるのを待つ（Serveが読みの0を見てから）
        sleep 1
    done
    kill $p 2> /dev/null; wait $p 2> /dev/null
    echo "$out maps +$((m1 - m0)) pte/conn $(((t1 - t0) * 1024 / 3000)) churn $(((t2 - t0) * 1024 / 3000))"
}
guard=$(uname -r | awk -F. '{print ($1 > 6 || ($1 == 6 && $2 >= 13)) ? 1 : 0}')
if [ "$guard" = 1 ]; then
    for m in 121 184 185; do
        "$S2" build testdata/mapcap/main.sober --emit=elf --passes --rt-mutant=$m -o "$W/m$m" > "$W/b.log" 2>&1 || { echo "mapcap: FAIL build mutant $m"; exit 1; }
    done
    va=$(vmas "$W/ok"); vm=$(vmas "$W/m121")
    da=$(echo "$va" | sed -n 's/.*maps +\([0-9]*\).*/\1/p'); dm=$(echo "$vm" | sed -n 's/.*maps +\([0-9]*\).*/\1/p')
    [[ "$va" == "held 3000 "* ]] && [ "${da:-999999}" -lt 100 ] || { echo "mapcap: FAIL vmas: $va (want held 3000 and maps +< 100)"; fail=1; }
    [ "${dm:-0}" -ge 3000 ] || { echo "mapcap: FAIL mutant 121 not caught: $vm"; fail=1; }
    # ページテーブル（task.sober bandNew — 接続のtaskのページ0は帯に密に並び、対のエリアのガードはその上で初めて走るときまで置かない）: 1本あたり512 B未満・張り直しの後も。
    # 自己点検: ミュータント184（対のエリアにいつもガードを置く）は張ったときに、185（taskの終わりが未ガードのエリアの上を走る）は張り直しの後に越える
    pa=$(echo "$va" | sed -n 's/.*pte\/conn \([0-9-]*\) churn \([0-9-]*\)/\1 \2/p'); read -r pa1 pa2 <<< "$pa"
    [ "${pa1:-99999}" -lt 512 ] && [ "${pa2:-99999}" -lt 512 ] || { echo "mapcap: FAIL page tables: $va (want pte/conn and churn < 512)"; fail=1; }
    v184=$(vmas "$W/m184"); v185=$(vmas "$W/m185")
    p184=$(echo "$v184" | sed -n 's/.*pte\/conn \([0-9-]*\) .*/\1/p'); p185=$(echo "$v185" | sed -n 's/.*churn \([0-9-]*\)/\1/p')
    [ "${p184:-0}" -ge 512 ] || { echo "mapcap: FAIL mutant 184 not caught: $v184"; fail=1; }
    [ "${p185:-0}" -ge 512 ] || { echo "mapcap: FAIL mutant 185 not caught: $v185"; fail=1; }
    echo "  vmas: $va · mutant 121: $vm · mutant 184: $v184 · mutant 185: $v185" >> "$W/sum"
else
    echo "  vmas: skipped (kernel $(uname -r) < 6.13 — no MADV_GUARD_INSTALL)" >> "$W/sum"
fi
echo "mapcap: $(tr '\n' ' ' < "$W/sum")· mutant 120: ${got:-no output}, fail=$fail"
exit $fail
