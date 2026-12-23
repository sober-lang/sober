#!/usr/bin/env bash
# しきい値の跨ぎの詰め物の検査（配置のタスク 案 A）: 詰め物の量が決まるまで、落ちない点からの窓を別の表へ本番として吐き、本表へ継ぐ
# （compiler/lower/x86.sober の xFitSplice — 窓の中で積んだ位置の記録〔ブロックの番地・飛び・ゼロ除算・外置きの辺・fx〕に継いだ位置を足す）。
# `build --fit-check`（窓を作るが詰めない）と `build --fit-off`（窓を作らない）の ELF がバイト一致すること = 継ぎの足し直しに漏れが無いこと。
# 列 = obs の列（examples/*.out・testdata/*/app.out）+ bench の 9 題材 + Web コア + 粒度の葉 + compiler 自身（compiler/ + std/ の木）
set -uo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
scripts/stage2.sh --quiet || exit 1
S2=$ROOT/out/stage2/sober2
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
entries=()
for f in examples/*.out; do entries+=("examples/$(basename "$f" .out).sober"); done
for f in testdata/*/app.out; do entries+=("${f%.out}"); done
for b in 1brc binarytrees fannkuch fasta revcomp knucleotide nbody spectralnorm mandelbrot jsonapi routing logagg skynet/gran; do entries+=("bench/$b/main.sober"); done
source scripts/gatelib.sh
n=0; fail=0
# entry ごとに独立（作業のファイルは $PAR_W の中）— gatelib の par_run で $JOBS 本ずつ並べる。各仕事は失敗の行と結果の1行
# （@@ ok / @@ fail / @@ skip = 受理しない entry）を吐き、par_wait が entry の順に並べる（出力の順は直列と同じ）
one() { # $1 = cwd $2 = src $3 = 名前
    local ec=0
    (cd "$1" && "$S2" build "$2" --emit=elf --passes --fit-off -o "$PAR_W/off") > "$PAR_W/err" 2>&1 || ec=$?
    if [ $ec != 0 ]; then
        died $ec "$3" "build --fit-off" "$PAR_W/err" && { echo "@@ fail"; return 0; }
        echo "@@ skip"; return 0 # 受理しない entry（負例）は照合の対象外
    fi
    if ! (cd "$1" && "$S2" build "$2" --emit=elf --passes --fit-check -o "$PAR_W/chk") > "$PAR_W/err" 2>&1; then
        echo "FAIL: $3: --fit-check: $(head -c 200 "$PAR_W/err")"; echo "@@ fail"; return 0
    fi
    if cmp -s "$PAR_W/off" "$PAR_W/chk"; then echo "@@ ok"; else echo "FAIL: $3: --fit-check ≢ --fit-off ($(cmp "$PAR_W/off" "$PAR_W/chk" 2>&1 | head -c 120))"; echo "@@ fail"; fi
}
par_init "$W"
# compiler 自身（一番長い）を先に始める
mkdir -p "$W/tree"; cp -r src/compiler/. "$W/tree/"; cp -r src/std "$W/tree/std"
par_run one "$W/tree" app src/compiler/app
for src in "${entries[@]}"; do
    [ -f "$src" ] || src=$src.sober
    [ -f "$src" ] || continue
    par_run one . "$src" "$src"
done
par_wait > "$W/list"
grep -v '^@@ ' "$W/list" || true
n=$(( $(par_count ok "$W/list") + $(par_count fail "$W/list") ))
fail=$(par_count fail "$W/list")
echo "fitcheck: $n entries — ELF with windows spliced (no padding) ≡ ELF without windows, fail=$fail"
[ "$fail" = 0 ]
