#!/usr/bin/env bash
# リリース前の比較の判定（本体 = scripts/benchok.ts）: 正の一覧 bench/release/matrix.tsv の全部の行が、前の版と候補の比較の記録で満たされるか
#   scripts/benchok.sh <前の版> <候補>   終了コード: 0 = OK・1 = 満たさない行がある・2 = 引数の誤り
set -u
cd "$(dirname "$0")/.."
exec node --experimental-strip-types scripts/benchok.ts "$@"
