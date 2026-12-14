#!/usr/bin/env bash
# benchsync（gates）: README{,.ja}.md・bench/README.md のベンチの数字の行・表 ≡ bench/data/official.tsv からの生成（scripts/benchsync.ts）
#   scripts/benchsync.sh           文書のマークの中を書き換える
#   scripts/benchsync.sh --check   生成と現物が違えば exit 1（gates はこちら）。リリース前の比較の正の一覧（bench/release/matrix.tsv — scripts/benchmatrix.ts）の鮮度と、リリース前の比較の判定（scripts/benchok.ts）と resilience の記録（scripts/resruns.ts）の自己検査も見る
#   scripts/benchsync.sh --import <seqperf.tsv> <webrust.tsv> <extsort.tsv> <日付> <木のコミット>   公式計測の raw から official.tsv を作り直す
set -uo pipefail
cd "$(dirname "$0")/.."
if [ "${1:-}" = --check ]; then
    node --experimental-strip-types scripts/benchmatrix.ts --check || exit 1
    node --experimental-strip-types scripts/benchok.ts --selftest || exit 1
    node --experimental-strip-types scripts/resruns.ts --selftest || exit 1
fi
exec node --experimental-strip-types scripts/benchsync.ts "$@"
