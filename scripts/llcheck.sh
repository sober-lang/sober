#!/usr/bin/env bash
# llcheck（.llのパスの検査 — report-879）: Sober生成の.llの全文 out/gold/ll/*.ll（lltextの題材をstage2の --emit=ll で生成したもの。表 testdata/lltext と同じ全文）を全部LLVMに通す（-c）。
# lltext は「表と同じか」だけを見るので、壊れた .ll（未定義の値 — examples_http_arena.ll の `%v114`〔原子の op を .ll に出していなかった〕が
# 長く気づかれなかった）をゴールデンに焼き込んでも鳴らない。clangがあればclang・無ければzig cc・どちらも無ければFAIL（SOBER_GATES_ALLOW_SKIPにllvmを書いたときだけSKIP。gatelib.shのcant）
#   scripts/llcheck.sh
set -uo pipefail
cd "$(dirname "$0")/.."
source scripts/gatelib.sh
if command -v clang > /dev/null 2>&1; then
    CC=(clang -c -w -Wno-override-module); cc=clang
elif command -v "${ZIG:-zig}" > /dev/null 2>&1; then
    CC=("${ZIG:-zig}" cc -target x86_64-linux-none -c -w -Wno-override-module); cc="zig cc"
else
    cant llcheck llvm "the .ll goldens (neither clang nor zig is on PATH)" && exit 0
    exit 1
fi
scripts/lltext.sh --gen > /dev/null || { echo "FAIL: scripts/lltext.sh --gen"; exit 1; }
gsnap=$(gold_snap ll) || { echo "FAIL: gold_snap ll"; exit 1; }
W=$(mktemp -d)
trap 'rm -rf "$W" "$gsnap"' EXIT
export W
one() { "${CC[@]}" -o "$W/$(basename "$1").o" "$1" 2> "$W/$(basename "$1").err" || { echo "FAIL: $1: $(grep -m1 'error:' "$W/$(basename "$1").err")"; }; }
fails=0
n=0
for f in "$gsnap"/*.ll; do
    while [ "$(jobs -rp | wc -l)" -ge "${JOBS:-8}" ]; do wait -n || true; done
    one "$f" >> "$W/out.$n" &
    n=$((n + 1))
done
wait
cat "$W"/out.* 2> /dev/null > "$W/all" || true
cat "$W/all"
fails=$(grep -c '^FAIL' "$W/all" || true)
echo "llcheck: $n .ll texts through $cc -c, fail=$fails"
[ "$fails" = 0 ]
