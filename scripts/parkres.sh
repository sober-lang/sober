#!/usr/bin/env bash
# parkres: 待っている Serve の接続の入場の予約が、待っている間だけ PARK_RES（固定費 + 待ちの深さの上界 = 16 KiB）に縮み、閉じた後に台帳が元へ戻ること
# （admit.sober parkShrink / parkRestore — Ledger の used は「走っている接続の予約 + 待っている接続の PARK_RES」）。
#   ① testdata/parkres/main.sober（budget 省略 = 64 KiB + 固定費 8 KiB の予約）に 2,000本を張って1回ずつ GET し、待たせたときの Ledger の used の増えが
#      1本あたり 24 KiB 以下（縮めなければ 72 KiB）。epollの経路（SOBER_IO=1）の接続は読みを張らないので、受信の上界（RCV_UB = 136 KiB）も数え、136〜160 KiB。
#      ② 全部を閉じた後、used が張る前の値に戻る（縮めと戻しの勘定が合う）。ワーカー4 × 経路 {自動〔ring〕, SOBER_IO=1〔epoll〕}
#   ③ 自己点検: ミュータント122（縮めない）では ① の増えが 1本あたり 60 KiB を越える
#   ④ 要求ごとに子を1本走らせる（接続の task が生む子の返しはワーカーごとに溜めて反映する — admit.sober admitReturn / parkFlush）: 閉じた後に Serve の節の
#      task の数も張る前の値に戻る。自己点検: ミュータント131（反映でプールの節から子の task の数も引く）では戻らない
#   ⑤ 照合のbuild（ミュータント134〜137 — 子の返しの溜めの不変条件を照合し、破れたら exit 103）: 134（照合だけ）は 64 本・8 本を張って閉じても破れない
#      （PARKRES_CONNS=16 で天井が埋まり受け付けのループが入場の待ちに入る構成でも。子の入場は天井 − 余白までなので、8本では接続の借りで子が縮退に回り、子の返しを溜める場面が起きない）。自己点検: 135（= 130 待ち手がいても溜める）は天井が埋まる構成で、
#      136（= 132 暇の点で反映しない）は子の返しを溜めたまま眠る点で、137（= 133 打ち消しの前にあふれを見ない — 照合のbuildは打ち消しの点の根の語を
#      あふれて見せる）は打ち消しの点で、exit 103
#   ⑥ 頭を途中まで（7,000バイト）送って待つ接続 2,000本: 待つ接続はregionに頭のバイトとスロットのページテーブルを持ち続けるので、縮めはそれを残す。
#      used の増えが ① の空の待ちより 1本あたり 12 KiB 以上多く、閉じた後に張る前の値に戻る。
#      自己点検（決定的な段 — scripts/parkres.ts）: 同じ形の接続を1本ずつ張って閉じ、縮めが台帳へ反映された回の増えを見る。直した版は PARK_RES（16 KiB）より
#      12 KiB 以上多く、ミュータント221（持ち続ける分を見ない）では PARK_RES 以下。反映された回の増えは配置に依らず決まる（2,000本の統計の増えは、
#      ワーカーごとの溜めに残る量の分だけ振れる）
#   ⑦ 子の返しは溜めを通る（admit.sober admitReturn — 溜めの節を子の節へ付け替える）: ワーカー1本で、要求ごとに子を1本走らせる要求を1本の接続で50回
#      送り、計測のカウンタ led_direct（印ADM_PLAINの子の返しのうち溜めずに直に加算した数 — SOBER_PAR_STATS=1）がちょうど1。1回は最初の子で、
#      spawnの点の入場の見積もりがまだ初期値の1 MiB（PARK_Q）なので、その返しは溜めに入らない（2本目からは学習した見積もり）。ワーカー1本では
#      子が1本ずつ順に終わるので回数が決まる。自己点検: ミュータント242（付け替えない）では子の数と同じ50
#   scripts/parkres.sh
set -uo pipefail
cd "$(dirname "$0")/.."
S2=${STAGE2:-out/stage2/sober2}
source scripts/gatelib.sh
# サーバーは接続を2,000本持つので、fd の soft の上限を上げる（多くの環境の既定は1024で、届くと受け付けが止まり本数も台帳も崩れる）
need_nofile parkres 4096; rc=$?
[ $rc = 2 ] && exit 1
[ $rc = 1 ] && exit 0
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
fail=0
N=2000
"$S2" build testdata/parkres/main.sober --emit=elf --passes -o "$W/ok" > "$W/b.log" 2>&1 || { echo "parkres: FAIL build ($(head -c 200 "$W/b.log"))"; exit 1; }
"$S2" build testdata/parkres/main.sober --emit=elf --passes --rt-mutant=122 -o "$W/m122" > "$W/b.log" 2>&1 || { echo "parkres: FAIL build mutant 122"; exit 1; }
for m in 131 134 135 136 137 221 242; do
    "$S2" build testdata/parkres/main.sober --emit=elf --passes --rt-mutant=$m -o "$W/m$m" > "$W/b.log" 2>&1 || { echo "parkres: FAIL build mutant $m"; exit 1; }
done
# run <bin> [env…] → "<1本あたりの増え B> <閉じた後の差 B> <閉じた後の Serve の節の task の数の差> …"（張り方は MODE = hold〔既定〕か headhold）
run() {
    local bin=$1
    shift
    : > "$W/srv.out"
    env "$@" "$bin" > "$W/srv.out" 2>&1 &
    local p=$! port="" u0 u1 u2 t0 t2
    for _ in $(seq 100); do port=$(sed -n 's/^ready //p' "$W/srv.out"); [ -n "$port" ] && break; sleep 0.1; done
    sleep 0.5; u0=$(grep '^ledger' "$W/srv.out" | tail -1 | awk '{print $2}'); t0=$(grep '^ledger' "$W/srv.out" | tail -1 | awk '{print $4}')
    rm -f "$W/in"; mkfifo "$W/in"
    node --experimental-strip-types --no-warnings scripts/mapcap.ts "$port" "${MODE:-hold}" $N < "$W/in" > "$W/hold.out" 2>&1 &
    local h=$!
    exec 7> "$W/in"
    for _ in $(seq 600); do grep -q held "$W/hold.out" && break; sleep 0.1; done
    sleep 1; u1=$(grep '^ledger' "$W/srv.out" | tail -1 | awk '{print $2}')
    exec 7>&-
    wait $h; sleep 1.5
    u2=$(grep '^ledger' "$W/srv.out" | tail -1 | awk '{print $2}'); t2=$(grep '^ledger' "$W/srv.out" | tail -1 | awk '{print $4}')
    kill $p 2> /dev/null; wait $p 2> /dev/null
    echo "$(( (u1 - u0) / N )) $(( u2 - u0 )) $(( t2 - t0 )) $(cat "$W/hold.out")"
}
for io in "" 1; do
    read -r per back tb held <<< "$(run "$W/ok" SOBER_WORKERS=4 ${io:+SOBER_IO=$io})"
    lo=0; hi=24576; [ -n "$io" ] && { lo=139264; hi=163840; }
    if [ -z "${tb:-}" ] || [ "$per" -gt $hi ] || [ "$per" -lt $lo ] || [ "$back" != 0 ] || [ "$tb" != 0 ]; then
        echo "parkres: FAIL SOBER_IO=${io:-auto}: per-connection $per B (want $lo..$hi), after close $back B (want 0), Serve tasks after close $tb (want 0) ($held)"; fail=1
    fi
    echo "  SOBER_IO=${io:-auto}: $per B/conn waiting · after close $back · tasks $tb" >> "$W/sum"
done
read -r per0 _ <<< "$(run "$W/ok" SOBER_WORKERS=4)"
read -r perh backh tbh held <<< "$(MODE=headhold run "$W/ok" SOBER_WORKERS=4)"
if [ -z "${tbh:-}" ] || [ $(( perh - per0 )) -lt 12288 ] || [ "$backh" != 0 ]; then
    echo "parkres: FAIL head: per-connection $perh B vs empty wait $per0 B (want ≥ +12288), after close $backh B (want 0) ($held)"; fail=1
fi
# one <bin> → 反映された回の増え（カンマ区切り）。ワーカー2本なら1回で反映される見込みは約半分なので、3回集まるまで最大24本
one() { node --experimental-strip-types --no-warnings scripts/parkres.ts "$1" 3 24 SOBER_WORKERS=2 PARKRES_FLUSH=1 | sed -n 's/^flushed \([^ ]*\) .*/\1/p'; }
# 反映された回が3回あり、全部が条件を満たす（$2 = ge なら PARK_RES + 12 KiB 以上・le なら PARK_RES 以下）
allok() { local v xs; IFS=, read -ra xs <<< "$1"; [ ${#xs[@]} = 3 ] || return 1; for v in "${xs[@]}"; do case $2 in ge) [ "$v" -ge 28672 ] || return 1 ;; le) [ "$v" -le 16384 ] || return 1 ;; esac; done; }
f0=$(one "$W/ok"); f221=$(one "$W/m221")
allok "$f0" ge || { echo "parkres: FAIL head (one connection): flushed $f0 B (want 3 samples ≥ 28672)"; fail=1; }
allok "$f221" le || { echo "parkres: FAIL mutant 221 not caught: flushed $f221 B (want 3 samples ≤ 16384)"; fail=1; }
echo "  head: $perh B/conn waiting (empty $per0) · after close $backh · one connection: $f0 · mutant 221: $f221" >> "$W/sum"
read -r per back tb held <<< "$(run "$W/m122" SOBER_WORKERS=4)"
[ "${per:-0}" -gt 61440 ] || { echo "parkres: FAIL mutant 122 not caught: $per B/conn"; fail=1; }
read -r per2 back2 tb2 held <<< "$(run "$W/m131" SOBER_WORKERS=4)"
[ -n "${tb2:-}" ] && [ "$tb2" != 0 ] || { echo "parkres: FAIL mutant 131 not caught: Serve tasks after close $tb2"; fail=1; }
# chk <本数> <bin> [env…] → サーバーの終了コード（張って閉じた後も生きていれば alive）。136 は 8 本で見る（多く張ると、待ちの縮めの溜めが 1 MiB に
# 達して眠る前に反映され、子の返しが溜めに残らない）
chk() {
    local n=$1 bin=$2
    shift 2
    : > "$W/c.out"
    env "$@" "$bin" > "$W/c.out" 2>&1 &
    local p=$! port="" h
    for _ in $(seq 600); do port=$(sed -n 's/^ready //p' "$W/c.out"); [ -n "$port" ] && break; sleep 0.1; done
    rm -f "$W/in"; mkfifo "$W/in"
    timeout 30 node --experimental-strip-types --no-warnings scripts/mapcap.ts "$port" hold "$n" < "$W/in" > "$W/c.hold" 2>&1 &
    h=$!
    exec 7> "$W/in"
    for _ in $(seq 300); do grep -q held "$W/c.hold" && break; kill -0 $p 2> /dev/null || break; sleep 0.1; done
    exec 7>&-
    wait $h 2> /dev/null
    # 照合のビルドが外れを見つけて終わる（103）までの時間は負荷で延びるので、103 を求める段（PARKRES_WANT=exit）は終わるまで待つ（30秒はハングの保険）。
    # 生きていることを求める段は 1.5 秒の後に見る（照合が遅れて鳴る形は、この段では緑に倒れるだけで、偽の赤にはならない）
    if [ "${PARKRES_WANT:-}" = exit ]; then
        for _ in $(seq 300); do kill -0 $p 2> /dev/null || break; sleep 0.1; done
    else
        sleep 1.5
    fi
    if kill -0 $p 2> /dev/null; then kill $p 2> /dev/null; wait $p 2> /dev/null; echo alive; else wait $p 2> /dev/null; echo $?; fi
}
r134a=$(chk 64 "$W/m134" SOBER_WORKERS=4); cp "$W/c.out" "$W/c134a"; r134b=$(chk 64 "$W/m134" SOBER_WORKERS=4 PARKRES_CONNS=16); cp "$W/c.out" "$W/c134b"
r134c=$(chk 8 "$W/m134" SOBER_WORKERS=4); cp "$W/c.out" "$W/c134c"
r135=$(PARKRES_WANT=exit chk 64 "$W/m135" SOBER_WORKERS=4 PARKRES_CONNS=16); r136=$(PARKRES_WANT=exit chk 8 "$W/m136" SOBER_WORKERS=4)
# 137 が鳴るのは、子の入場の打ち消しの点（同じワーカーに溜めた子の返しがあるうちに次の子が同じ節に入場する）に来たときだけで、来るかは負荷の下の
# スケジューリングに依る。照合のbuildは打ち消しの点に来るたびに "led-check: at the netting point" を書くので、生きていてその行が無い回は「場面が
# 起きなかった」として走らせ直す（3回まで。3回とも来なければ赤 — report-bld-207・210）。来ていて生きていれば捕まえ損ねた赤
r137=; n137=0
for k137 in 1 2 3; do
    r137=$(PARKRES_WANT=exit chk 64 "$W/m137" SOBER_WORKERS=4)
    n137=$(grep -c '^led-check: at the netting point' "$W/c.out")
    [ "$r137" = alive ] && [ "$n137" = 0 ] || break
    echo "parkres: mutant 137 run $k137 did not reach the netting point (alive) — run again"
done
[ "$r137" = alive ] && [ "$n137" = 0 ] && r137="alive without reaching the netting point in 3 runs"
[ "$r134a" = alive ] && [ "$r134b" = alive ] && [ "$r134c" = alive ] || { echo "parkres: FAIL check build 134 broke an invariant (exit $r134a / $r134b / $r134c): $(grep -h "^led-check" "$W/c134a" "$W/c134b" "$W/c134c" | grep -v "at the netting point" | sort | uniq -c | tr "\n" " ")"; fail=1; }
[ "$r135" = 103 ] || { echo "parkres: FAIL mutant 135 (130 + check) not caught: $r135"; fail=1; }
[ "$r136" = 103 ] || { echo "parkres: FAIL mutant 136 (132 + check) not caught: $r136"; fail=1; }
[ "$r137" = 103 ] || { echo "parkres: FAIL mutant 137 (133 + check) not caught: $r137"; fail=1; }
# ledx <bin> → led_direct（PARKRES_SECS=2で期限つきのServeが返り、mainが返るときの計測の行から）
ledx() {
    : > "$W/x.out"
    env SOBER_WORKERS=1 SOBER_PAR_STATS=1 PARKRES_SECS=2 "$1" > "$W/x.out" 2> "$W/x.err" &
    local p=$! port=""
    for _ in $(seq 100); do port=$(sed -n "s/^ready //p" "$W/x.out"); [ -n "$port" ] && break; sleep 0.05; done
    [ -n "$port" ] && curl -s -o /dev/null "http://127.0.0.1:$port/a?[1-50]"
    wait $p 2> /dev/null
    sed -n "s/.*led_direct=\([0-9]*\).*/\1/p" "$W/x.err"
}
x0=$(ledx "$W/ok"); x242=$(ledx "$W/m242")
[ "$x0" = 1 ] || { echo "parkres: FAIL child returns not deferred: led_direct $x0 (want 1 — only the first child, whose estimate is still 1 MiB)"; fail=1; }
[ "$x242" = 50 ] || { echo "parkres: FAIL mutant 242 not caught: led_direct $x242 (want 50)"; fail=1; }
echo "  deferred returns: led_direct $x0 · mutant 242: $x242" >> "$W/sum"
echo "parkres: $(tr '\n' ' ' < "$W/sum")· mutant 122: $per B/conn · mutant 131: tasks $tb2 · check 134: $r134a/$r134b/$r134c · 135/136/137: $r135/$r136/$r137, fail=$fail"
exit $fail
