#!/usr/bin/env bash
# racheck（レジスタの割り当ての検査器。src/compiler/lower/racheck.sober）: 開発用の環境変数 SOBER_RACHECK を立ててビルドし、検査器の誤りの行
# （`racheck <関数> <種類> b=<ブロック> p=<位置> v=<値> loc=<場所> has=<場所が持っていた値>`）が1つも出ないことを確かめる。
# 題材 = 自己buildの木（compiler + stdのコピー）・bench/*/main.sober・examples/*.sober。検査器は吐く前に割り当ての結果を読むだけなので、
# bench/httparenaで旗の有無でELFがバイト一致することも見る。旗つきのビルドが失敗する本（負の例など）は、旗なしでも失敗することだけを見る。
# 自己検査: ミュータント204（辺の reg → reg のコピーを落とす）・205（定義のブロックでspill先が値を持つとみなす。辺のstoreが落ちる）・206（区間の重なる
# 2値に同じレジスタ）でビルドし、それぞれ誤りの行が出ること（検査器が鳴ること）。MIRの版（既定で一緒に掛かる）のミュータント213・214も鳴ること。
# spillの段の出口の検査は、ミュータント215（圧の数え落とし）・226（初期解でr11の点を数えない）で鳴ること。
# 置き場の段のビルドも検査器の誤り0。条件分岐の終わりにまとめる辺のコピー（xB1Plan）は、ミュータント227（書き先をほかのコピーが読む場合もまとめる）で鳴ること
#   scripts/racheck.sh
set -uo pipefail
export SOBER_HASH_SEED=${SOBER_HASH_SEED:-0}
cd "$(dirname "$0")/.."
R=$PWD
S2=${STAGE2:-out/stage2/sober2}
case "$S2" in /*) ;; *) S2=$R/$S2 ;; esac
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
export SOBER_BUILD_CACHE=0 SOBER_CHECK_REPLAY=0
fail=0
SRV=bench/httparena/main.sober
mkdir -p "$W/tree"; cp -r src/compiler/. "$W/tree/"; cp -r src/std "$W/tree/std"
(cd "$W/tree" && SOBER_RACHECK=1 "$S2" build app --emit=elf --passes -o "$W/self" > "$W/self.log" 2>&1) || { echo "racheck: FAIL self build: $(head -c 300 "$W/self.log")"; fail=1; }
n=$(grep -c '^racheck' "$W/self.log")
[ "$n" = 0 ] || { echo "racheck: FAIL self: $n errors"; grep '^racheck' "$W/self.log" | head -5; fail=1; }
SOBER_RACHECK=1 "$S2" build "$SRV" --emit=elf --passes -o "$W/on" > "$W/on.log" 2>&1 || { echo "racheck: FAIL build $SRV: $(head -c 300 "$W/on.log")"; fail=1; }
n=$(grep -c '^racheck' "$W/on.log")
[ "$n" = 0 ] || { echo "racheck: FAIL $SRV: $n errors"; grep '^racheck' "$W/on.log" | head -5; fail=1; }
"$S2" build "$SRV" --emit=elf --passes -o "$W/off" > "$W/off.log" 2>&1 || { echo "racheck: FAIL build $SRV without the checker"; fail=1; }
cmp -s "$W/on" "$W/off" || { echo "racheck: FAIL the checker changes the ELF of $SRV"; fail=1; }
# bench/ と examples/ の全部（-P 12）。1行 = `<終了コード> <誤りの行の数> <題材>`
one() {
    local n; n=$(echo "$1" | tr '/' '_')
    SOBER_RACHECK=1 timeout 300 "$S2" build "$1" --emit=elf --passes -o "$W/w/$n.elf" > "$W/w/$n.log" 2>&1
    local rc=$?
    echo "$rc $(grep -c '^racheck' "$W/w/$n.log") $1"
    rm -f "$W/w/$n.elf"
}
export -f one
export S2 W
mkdir -p "$W/w"
ls bench/*/main.sober examples/*.sober | xargs -P 12 -I{} bash -c 'one {}' > "$W/wide.txt"
nw=$(wc -l < "$W/wide.txt")
awk '$2 != 0' "$W/wide.txt" | head -5 | while read -r _ k f; do echo "racheck: FAIL $f: $k errors"; grep '^racheck' "$W/w/$(echo "$f" | tr '/' '_').log" | head -3; done
[ "$(awk '$2 != 0' "$W/wide.txt" | wc -l)" = 0 ] || fail=1
# 旗つきで失敗した本を旗なしで（-P 12）。1行 = `<旗なしの終了コード> <題材>`
off() {
    local n; n=$(echo "$1" | tr '/' '_')
    timeout 300 "$S2" build "$1" --emit=elf --passes -o "$W/w/$n.off" > "$W/w/$n.offlog" 2>&1
    echo "$? $1"
    rm -f "$W/w/$n.off"
}
export -f off
awk '$1 != 0 { print $3 }' "$W/wide.txt" | xargs -r -P 12 -I{} bash -c 'off {}' > "$W/off.txt"
nf=$(wc -l < "$W/off.txt")
awk '$1 == 0 { print $2 }' "$W/off.txt" | while read -r f; do
    echo "racheck: FAIL $f: the build fails only with the checker: $(grep -v '^racheck' "$W/w/$(echo "$f" | tr '/' '_').log" | head -c 300)"
done
[ "$(awk '$1 == 0' "$W/off.txt" | wc -l)" = 0 ] || fail=1
echo "racheck: bench and examples: $nw builds, $nf fail with and without the checker"
for m in 204 205 206; do
    SOBER_RACHECK=1 "$S2" build "$SRV" --emit=elf --passes --rt-mutant=$m -o "$W/m$m" > "$W/m$m.log" 2>&1
    n=$(grep -c '^racheck' "$W/m$m.log")
    [ "$n" -gt 0 ] || { echo "racheck: FAIL mutant $m: the checker is silent"; fail=1; }
    echo "mutant $m: $n errors"
done
# MIRの版（racheckmir.sober — 制約の解決のフェーズが展開した列の作業用のGPR）は、既定では上の題材で一緒に掛かる。
# ミュータント213（トークンの使用の疑似命令を1つ落とす — 抜けの検査）・214（ブロックの頭で覚え書きを消さない — 使用の検査）が鳴ること
for m in 213 214; do
    SOBER_RACHECK=1 "$S2" build "$SRV" --emit=elf --passes --rt-mutant=$m -o "$W/m$m" > "$W/m$m.log" 2>&1
    n=$(grep -c '^racheck' "$W/m$m.log")
    [ "$n" -gt 0 ] || { echo "racheck: FAIL mutant $m: the checker is silent"; fail=1; }
    echo "mutant $m: $n errors"
done
# spillの段の出口の検査（点ごとのクラスの数 ≤ レジスタの数・r11の点に触れる汎用の数 ≤ 汎用の数 − 1）: 誤り0・ミュータント215（圧の数え落とし）・226（初期解でr11の点を数えない）で鳴ること
for m in 0 215 226; do
    a=(); [ $m != 0 ] && a=(--rt-mutant=$m)
    SOBER_RACHECK=1 "$S2" build "$SRV" --emit=elf --passes "${a[@]}" -o "$W/r$m" > "$W/r$m.log" 2>&1
    n=$(grep -c '^racheck.* ra2pressure ' "$W/r$m.log")
    if [ $m = 0 ]; then
        [ "$n" = 0 ] || { echo "racheck: FAIL spill stage $SRV: $n pressure errors"; grep '^racheck' "$W/r$m.log" | head -3; fail=1; }
        n=$(grep -c '^racheck' "$W/r$m.log")
        [ "$n" = 0 ] || { echo "racheck: FAIL spill stage $SRV: $n errors"; grep '^racheck' "$W/r$m.log" | head -3; fail=1; }
    else
        [ "$n" -gt 0 ] || { echo "racheck: FAIL mutant $m: the pressure check is silent"; fail=1; }
        echo "mutant $m: $n errors"
    fi
done
# 使われないブロックの仮引数のspill先: SOBER_RACHECK=2（展開後のmem2regの後の死んだ仮引数の除去を飛ばし、使われない仮引数を割り当てに届ける）で、
# 自己buildの木に誤りが0。ミュータント239（spill先の彩色で長さ0の部分区間が枠を占めない — 同じブロックの仮引数と枠を共有し、辺の並行コピーで上書きする）で鳴ること
(cd "$W/tree" && SOBER_RACHECK=2 "$S2" build app --emit=elf --passes -o "$W/selfk" > "$W/selfk.log" 2>&1) || { echo "racheck: FAIL self build (SOBER_RACHECK=2): $(head -c 300 "$W/selfk.log")"; fail=1; }
n=$(grep -c '^racheck' "$W/selfk.log")
[ "$n" = 0 ] || { echo "racheck: FAIL self (SOBER_RACHECK=2 — unused block params kept): $n errors"; grep '^racheck' "$W/selfk.log" | head -5; fail=1; }
SOBER_RACHECK=2 "$S2" build "$SRV" --emit=elf --passes --rt-mutant=239 -o "$W/m239" > "$W/m239.log" 2>&1
n=$(grep -c '^racheck' "$W/m239.log")
[ "$n" -gt 0 ] || { echo "racheck: FAIL mutant 239: the checker is silent"; fail=1; }
echo "mutant 239: $n errors"
SOBER_RACHECK=1 "$S2" build "$SRV" --emit=elf --passes --rt-mutant=227 -o "$W/r227" > "$W/r227.log" 2>&1
n=$(grep '^racheck' "$W/r227.log" | grep -vc ' ra2pressure ')
[ "$n" -gt 0 ] || { echo "racheck: FAIL mutant 227: the checker is silent"; fail=1; }
echo "mutant 227: $n errors"
[ $fail = 0 ] && echo "racheck: PASS (self, bench and examples clean, self clean with unused block params kept, ELF of $SRV unchanged, mutants 204 205 206 213 214 215 226 227 239 caught)"
exit $fail
