#!/usr/bin/env bash
# x86 エンコーダ（compiler/x86）の GNU as オラクル（正規バックエンドの Sober 化 B-1b）。
# compiler/tools/x86encdump が全レジスタ × disp / imm の境界値の組み合わせを「hex<TAB>Intel 構文」で吐く → asm の列を as + objcopy で
# 一度に機械語にし、hexの連結とバイト一致を照合する。ずれたら先頭から1命令ずつasに通して最初の食い違いを特定する。
# 依存: as / objcopy（x86_64.oracle.test.zig と同じ — zig build test の前提として既に PATH にある）
# あわせて、正規バックエンドのMIR（src/compiler/lower/mir.sober）の符号化の2点を見る:
#   生成物の鮮度: src/compiler/lower/mirop.sober が scripts/mirgen.ts の出力と一致すること
#   MIRのmovの符号化の向き: examples/aliasを旗なしで作るとゴールデンと一致し、ミュータント212（MIRを符号化するときに mov reg, reg の
#   被演算子を入れ替える）で作ると一致しないこと（SEGVを含む。時間の上限10秒・コアは書かない）
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SOBER=${SOBER:-$ROOT/bin/sober}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
node --experimental-strip-types "$ROOT/scripts/mirgen.ts" --check || { echo "FAIL: src/compiler/lower/mirop.sober is stale (node scripts/mirgen.ts)"; exit 1; }
MOV=$ROOT/examples/alias
SOBER_BUILD_CACHE=0 "$SOBER" build "$MOV.sober" -o "$T/mov0" > "$T/mov.log" 2>&1 || { echo "FAIL: build $MOV.sober: $(head -c 300 "$T/mov.log")"; exit 1; }
# ミュータントの旗はstage2が直に受ける（上のbuildがstage2を新しくしてある）
S2=${STAGE2:-$ROOT/out/stage2/sober2}
SOBER_BUILD_CACHE=0 "$S2" build "$MOV.sober" --emit=elf --passes --rt-mutant=212 -o "$T/mov1" > "$T/mov.log" 2>&1 || { echo "FAIL: build $MOV.sober with mutant 212: $(head -c 300 "$T/mov.log")"; exit 1; }
chmod +x "$T/mov1"
(ulimit -c 0; timeout 10 "$T/mov0" > "$T/mov0.out" 2> /dev/null) 2> /dev/null
cmp -s "$T/mov0.out" "$MOV.out" || { echo "FAIL: MIR mov encoding: examples/alias does not print its golden output"; exit 1; }
(ulimit -c 0; timeout 10 "$T/mov1" > "$T/mov1.out" 2> /dev/null) 2> /dev/null
if cmp -s "$T/mov1.out" "$MOV.out"; then echo "FAIL: MIR mov encoding: mutant 212 (mov reg, reg with its operands swapped) still prints the golden output of examples/alias"; exit 1; fi
echo "x86enc: mirop.sober is fresh; MIR mov encoding: examples/alias matches its golden output, mutant 212 does not"
if [ -n "${SELFHOST_BIN:-}" ] && [ -x "$SELFHOST_BIN/x86encdump" ]; then
    DUMP=$SELFHOST_BIN/x86encdump
else
    (cd "$ROOT/src/compiler" && "$SOBER" build tools/x86encdump/main.sober -o "$T/x86encdump") || { echo "FAIL: build x86encdump"; exit 1; }
    DUMP=$T/x86encdump
fi
"$DUMP" > "$T/enc.tsv" || { echo "FAIL: x86encdump exited $?"; exit 1; }
n=$(wc -l < "$T/enc.tsv")
[ "$n" -gt 0 ] || { echo "FAIL: x86encdump printed nothing"; exit 1; }
asm1() { # $1 = asm の行の列のファイル → hex（1 行）
    { echo ".intel_syntax noprefix"; echo ".text"; cat "$1"; } > "$T/in.s"
    as --64 -o "$T/o.o" "$T/in.s" 2> "$T/as.err" || { cat "$T/as.err"; return 1; }
    objcopy -O binary -j .text "$T/o.o" "$T/o.bin" && od -An -v -tx1 "$T/o.bin" | tr -d ' \n'
}
cut -f2 "$T/enc.tsv" > "$T/asm.txt"
want=$(asm1 "$T/asm.txt") || { echo "FAIL: as rejected the generated asm"; exit 1; }
got=$(cut -f1 "$T/enc.tsv" | tr -d '\n')
if [ "$want" = "$got" ]; then
    echo "x86enc: $n instructions match GNU as"
    exit 0
fi
# 最初の食い違いを探す（1 命令ずつ）
while IFS=$'\t' read -r h a; do
    echo "$a" > "$T/one.txt"
    w=$(asm1 "$T/one.txt")
    if [ "$w" != "$h" ]; then
        echo "FAIL: '$a': sober $h, as $w"
        exit 1
    fi
done < "$T/enc.tsv"
echo "FAIL: concatenation differs but no single instruction does"
exit 1
