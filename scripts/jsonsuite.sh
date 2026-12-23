#!/usr/bin/env bash
# std/jsonの検査（JSONTestSuite — testdata/jsontestsuite/test_parsing・nst/JSONTestSuite 1ef36fa・MIT）:
#   ① 全 318 ケースの受理 / 拒否が testdata/jsontestsuite/expect.txt と一致（i_ = 実装裁量の Sober の判定もここに固定 — docs/language.md 16 節の表）
#   ② 不変条件: n_ は全部拒否・y_ は全部受理（例外 = 重複キーの 2 件 — 防御の既定で拒否。16 節）
#   ③ 受理したものは印字の不動点（Parse → Format → Parse → Format が同じ・値の木を通した Parse → Tree → Encode[json.Value] → Parse も同じ — 検査は check/main.sober の中）
#   ④ shape[T] の T が別 package の struct（testdata/jsonpkg — 合成ファイルの参照名の import）: 実行の出力が app.out と一致
#   ⑤ json.Encodeの高速パス（上界 → 1本確保 → 位置で書く）≡ builderのパス（EncodeWithに空の辞書）: testdata/jsonfastの無作為の値3,000件でバイト一致
#   ⑥ json.Treeはオブジェクトのキーのノードを値にしない: 重複したキーの検査が表を使う本文（testdata/jsondup の 4,000 キー）も ③ の不動点を通り、
#      キーの印を値の側へずらすミュータント json-key-shift で建てた check は、y_object の受理したケースのどれかで ③ が食い違う
#   --regen: expect.txt を書き直す（緑の木からだけ）・--go: Go encoding/json の判定と並べて表示（scripts/oracles/jsonsuite.go）
# ゴールデンの並びを呼び手のロケールに依らせない
export LC_ALL=C.UTF-8
set -uo pipefail
cd "$(dirname "$0")/.."
SOBER=${SOBER:-./bin/sober}
D=testdata/jsontestsuite
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
"$SOBER" build -o "$W/check" "$D/check/main.sober" > /dev/null || { echo "jsonsuite: FAIL build"; exit 1; }
for f in "$D"/test_parsing/*.json; do
    r=$(timeout 10 "$W/check" < "$f" 2>&1)
    echo "$(basename "$f") ${r%% *}"
done > "$W/got"
if [ "${1:-}" = --regen ]; then cp "$W/got" "$D/expect.txt"; echo "jsonsuite: regenerated $D/expect.txt ($(wc -l < "$W/got") cases)"; exit 0; fi
if [ "${1:-}" = --go ]; then (cd scripts/oracles && go run jsonsuite.go "$OLDPWD/$D"/test_parsing/*.json) > "$W/go"; join "$W/got" "$W/go" | awk '{print $1, "sober=" $2, "go=" $3}'; exit 0; fi
fail=0
diff "$D/expect.txt" "$W/got" > "$W/diff" || { echo "FAIL: decisions differ from expect.txt"; head -20 "$W/diff"; fail=1; }
grep -E '^n_' "$W/got" | grep -v ' reject$' | sed 's/^/FAIL: n_ accepted: /' && fail=1
grep -E '^y_' "$W/got" | grep -v ' ok$' | grep -v '^y_object_duplicated_key' | sed 's/^/FAIL: y_ rejected: /' && fail=1
grep -E ' roundtrip' "$W/got" | sed 's/^/FAIL: roundtrip: /' && fail=1
"$SOBER" build -o "$W/app" testdata/jsonpkg/app > /dev/null && "$W/app" > "$W/app.out" && diff testdata/jsonpkg/app.out "$W/app.out" > /dev/null || { echo "FAIL: testdata/jsonpkg/app"; fail=1; }
"$SOBER" build -o "$W/fast" testdata/jsonfast/main.sober > /dev/null && "$W/fast" > "$W/fast.out" 2>&1 || { echo "FAIL: testdata/jsonfast"; head -5 "$W/fast.out"; fail=1; }
r=$(timeout 30 "$W/check" < testdata/jsondup/k4000.json 2>&1); [ "${r%% *}" = ok ] || { echo "FAIL: testdata/jsondup/k4000.json through Tree: ${r:0:80}"; fail=1; }
S2=${STAGE2:-$(scripts/stage2.sh)} || exit 1
"$S2" build --rt-mutant=json-key-shift -o "$W/checkm" "$D/check/main.sober" > /dev/null || { echo "FAIL: build check (mutant json-key-shift)"; fail=1; }
km=0
for f in "$D"/test_parsing/y_object*.json; do timeout 10 "$W/checkm" < "$f" 2>&1 | grep -q roundtrip-tree-differs && km=$((km + 1)); done
[ "$km" -gt 0 ] || { echo "FAIL: the mutant json-key-shift was not caught by the Tree round trip of the y_object cases"; fail=1; }
echo "jsonsuite: $(wc -l < "$W/got") cases ($(grep -c ' ok$' "$W/got") ok / $(grep -c ' reject$' "$W/got") reject), json-key-shift caught by $km y_object cases, fail=$fail"
[ "$fail" = 0 ]
