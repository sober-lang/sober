#!/usr/bin/env bash
# nextgen（report-1086）: 次世代バイナリの検査 — HEADのrtを積んだコンパイラでW ≥ 2の自己build / checkを回す。
# stage2のrtはstage2をビルドしたbootのlowerが下ろすので、rtを触ったタスクはブートストラップチェーンにステージを足すまでcompiler自身の並列のパスを通らない
# （L1-Rのparkの穴 — 9aac6f67 — はブートストラップチェーンのステージ35で初めて露出した）。ここではステージを待たずに:
#   1. B  = stage2で今の木をビルドする（lower = 今の木・rt = stage2の）
#   2. B2 = Bで今の木をビルドする（rt = 今の木 — rt.slot_newの常設の検査つき: 深度を飛ばしたらexit 81・report-1088）
#   3. B2 の自己 build: W1 ≡ W2（1 本の経路）≡ W8 ≡ W8（1 本の経路）の ELF・全部 rc 0
#   4. B2 の自己 check: W1 ≡ W8 の判定
#   5. 検査の自己検査: ミュータント20（parkがtaskの基底より深いregionを全部手放して毒を塗る）・21（read_fileを今の深度を宛先へ切り替えて呼ぶ旧形 — report-1086の穴）— どちらも常設の検査つき — で
#      ビルドしたB2ではW2（1本の経路）の自己buildが割れる（rc ≠ 0かELFの食い違い）
# 実行ファイルは毎回別の名前でビルドする（M:Nで走らせた直後に同じパスへ書くとETXTBSY — NOTESの地雷）
set -uo pipefail
cd "$(dirname "$0")/.."
S2=${STAGE2:-out/stage2/sober2}
S2=$(cd "$(dirname "$S2")" && pwd)/$(basename "$S2")
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
ulimit -s unlimited
fail=0
mkdir -p "$W/tree"
cp -r src/compiler/. "$W/tree/"
cp -r src/std "$W/tree/std"
T=$W/tree
(cd "$T" && SOBER_WORKERS=1 "$S2" build app --emit=elf --passes -o "$W/B") > "$W/b.log" 2>&1 || { echo "FAIL: nextgen — stage2 で今の木が建たない: $(head -c 300 "$W/b.log")"; exit 1; }
chmod +x "$W/B"
gen() { # gen <名前> [ミュータントの番号]: Bで今の木を（ミュータントつきで）ビルドする
    (cd "$T" && SOBER_WORKERS=1 "$W/B" build app ${2:+"--rt-mutant=$2"} -o "$W/$1") > "$W/$1.log" 2>&1 || { echo "FAIL: nextgen — B で $1 が建たない: $(head -c 300 "$W/$1.log")"; return 1; }
    chmod +x "$W/$1"
}
self() { # self <バイナリ> <出力の名前> <環境…>: 自己 build（rc を返す）
    local b=$1 o=$2
    shift 2
    (cd "$T" && env "$@" "$b" build app --emit=elf --passes -o "$W/$o") > "$W/$o.log" 2>&1
}
# 並べ方: B の後の仕事は、B2 とミュータントの B（M20・M21）の build が互いに独立で、B2 の後の自己 build・check とミュータントの自己 build も
# 互いに独立（出力は別名）。$JOBS 本（最低1）ずつ背景で走らせ、結果は名前ごとのファイル（$W/<名前>.rc）で受ける。判定は並べ方に依らない
J=${JOBS:-1}; [ "$J" -ge 1 ] 2> /dev/null || J=1
bg() { # bg <名前> <コマンド…>: $J 本を越えないように待ってから背景で走らせ、終了コードを $W/<名前>.rc に書く
    local nm=$1; shift
    while [ "$(jobs -rp | wc -l)" -ge "$J" ]; do wait -n || true; done
    ( "$@"; echo $? > "$W/$nm.rc" ) &
}
rc() { cat "$W/$1.rc" 2> /dev/null || echo 99; }
bg B2 gen B2
for m in 20 21; do bg "M$m" gen "M$m" "$m"; done
wait
[ "$(rc B2)" = 0 ] || exit 1
bg e1 self "$W/B2" e1 SOBER_WORKERS=1
bg e2p self "$W/B2" e2p SOBER_WORKERS=2 SOBER_BUILD_PAR=0
bg e8 self "$W/B2" e8 SOBER_WORKERS=8
bg e8p self "$W/B2" e8p SOBER_WORKERS=8 SOBER_BUILD_PAR=0
bg c1 sh -c 'cd "$1" && SOBER_WORKERS=1 "$2" check app > "$3" 2>&1' _ "$T" "$W/B2" "$W/c1"
bg c8 sh -c 'cd "$1" && SOBER_WORKERS=8 "$2" check app > "$3" 2>&1' _ "$T" "$W/B2" "$W/c8"
for m in 20 21; do [ "$(rc "M$m")" = 0 ] && bg "m$m" self "$W/M$m" "m$m" SOBER_WORKERS=2 SOBER_BUILD_PAR=0; done
wait
[ "$(rc e1)" = 0 ] || { echo "FAIL: nextgen — B2 の自己 build（W1）rc=$(rc e1): $(head -c 300 "$W/e1.log")"; exit 1; }
for v in "e2p SOBER_WORKERS=2 SOBER_BUILD_PAR=0" "e8 SOBER_WORKERS=8" "e8p SOBER_WORKERS=8 SOBER_BUILD_PAR=0"; do
    set -- $v
    o=$1
    shift
    if [ "$(rc "$o")" != 0 ]; then
        echo "FAIL: nextgen — B2 の自己 build（$*）rc=$(rc "$o")（81 = 深度を飛ばした enter）: $(head -c 300 "$W/$o.log")"; fail=$((fail + 1))
    elif ! cmp -s "$W/e1" "$W/$o"; then
        echo "FAIL: nextgen — B2 の自己 build（$*）の ELF が W1 と食い違う"; fail=$((fail + 1))
    fi
done
grep -q '"ok":true' "$W/c1" || { echo "FAIL: nextgen — B2 の自己 check（W1）が通らない: $(head -c 200 "$W/c1")"; fail=$((fail + 1)); }
cmp -s "$W/c1" "$W/c8" || { echo "FAIL: nextgen — B2 の自己 check の判定が W1 と W8 で食い違う"; fail=$((fail + 1)); }
# 検査の自己検査（ミュータントは割れなければならない）
for m in 20 21; do
    [ "$(rc "M$m")" = 0 ] || { fail=$((fail + 1)); continue; }
    if [ "$(rc "m$m")" = 0 ] && cmp -s "$W/e1" "$W/m$m"; then
        echo "FAIL: nextgen — 変異 $m の B2 で W2 の自己 build が割れない（網が穴を捕まえない）"; fail=$((fail + 1))
    fi
done
if [ "$fail" -gt 0 ]; then
    exit 1
fi
echo "nextgen: ok（B2 = 今の rt — 自己 build W1 ≡ W2 ≡ W8 ≡ W8 1 本・自己 check W1 ≡ W8・変異 20 / 21 は割れる）"
