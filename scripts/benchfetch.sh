#!/usr/bin/env bash
# benchfetch: 公式ベンチの GitHub Actions の run（.github/workflows/bench-official.yml）の artifact を取り込む（report-920 の案 C — コミットと push は手元の規律のまま）
#   scripts/benchfetch.sh <run-id> [--dry]
# 1. `gh run download` で out/bench/gha-<run-id>/ へ（seqperf.tsv・extsort.tsv・bench-env.txt）
# 2. 型番は照合しない。公式の数字は同じrunの中の比だけで、型番（bench-env.txtのcpu）はofficial.tsvの `# env:` に記録として残す
# 3. raw + envをbench/data/raw/<日付>-<run-id>/ へコピーし（artifactは保持期限で消える — rawはリポジトリに置く）→ benchsync --import → 文書とグラフの生成
# --dry: リポジトリに書かない — out/bench/gha-<run-id>/official.tsv へ import し、文書とグラフを out/bench/gha-<run-id>/render/ へ書く（基線の検証用 — scripts/benchrepro.ts で run 同士の比を照合）
# 取り込みの後はgatesのdocs範囲（benchsync）を回してから、意味の単位でコミットする（pushはユーザーが立ち会って調停する）
set -uo pipefail
cd "$(dirname "$0")/.."
RUN=""
DRY=0
while [ $# -gt 0 ]; do
    case "$1" in
        --dry) DRY=1 ;;
        -*) echo "benchfetch: unknown argument $1" >&2; exit 2 ;;
        *) RUN=$1 ;;
    esac
    shift
done
[ -n "$RUN" ] || { echo "usage: scripts/benchfetch.sh <run-id> [--dry]" >&2; exit 2; }
G=out/bench/gha-$RUN
if [ ! -s "$G/bench-env.txt" ]; then
    mkdir -p out/bench
    rm -rf "$G.dl"
    gh run download "$RUN" -D "$G.dl" || { echo "benchfetch: gh run download $RUN failed" >&2; exit 1; }
    mkdir -p "$G"
    # artifactは1つ（bench-official-<run>-<attempt>）— 中身を平らにコピーする
    find "$G.dl" -type f -exec cp {} "$G/" \;
    rm -rf "$G.dl"
fi
for f in seqperf.tsv extsort.tsv bench-env.txt; do [ -s "$G/$f" ] || { echo "benchfetch: $G/$f が無い" >&2; exit 1; }; done
kv() { sed -n "s/^$1=//p" "$G/bench-env.txt" | head -n 1; }
CPU=$(kv cpu)
COMMIT=$(kv commit)
DATE=$(kv started | cut -c1-10)
[ -n "$CPU" ] && [ -n "$COMMIT" ] && [ -n "$DATE" ] || { echo "benchfetch: bench-env.txt に cpu / commit / started が無い" >&2; exit 1; }
echo "benchfetch: run $RUN — cpu = $CPU・commit = $COMMIT・date = $DATE" >&2
if [ "$DRY" = 1 ]; then
    BENCHSYNC_TSV=$G/official.tsv node --experimental-strip-types scripts/benchsync.ts --import "$G/seqperf.tsv" "$G/extsort.tsv" "$DATE" "$COMMIT" --env "$G/bench-env.txt" || exit 1
    rm -rf "$G/render"
    BENCHSYNC_TSV=$G/official.tsv BENCHSYNC_OUT=$G/render node --experimental-strip-types scripts/benchsync.ts > /dev/null || exit 1
    echo "benchfetch: dry — $G/official.tsv・$G/render/（リポジトリは変えていない）" >&2
    exit 0
fi
D=bench/data/raw/$DATE-$RUN
mkdir -p "$D"
cp "$G/seqperf.tsv" "$G/extsort.tsv" "$G/bench-env.txt" "$D/"
node --experimental-strip-types scripts/benchsync.ts --import "$D/seqperf.tsv" "$D/extsort.tsv" "$DATE" "$COMMIT" --env "$D/bench-env.txt" || exit 1
scripts/benchsync.sh || exit 1
echo "benchfetch: 取り込んだ — $D・bench/data/official.tsv・README{,.ja}.md・bench/README.md・docs/assets/bench-*.svg（次: gates の docs 範囲 → コミット）" >&2
