#!/usr/bin/env bash
# streq（短い等値の高速パスの差分オラクル — report-451）: stringの == / != は、呼び出し点で長さを先に比べ（S1）・8バイト以下のリテラルとは
# 呼ばずに1ワードで閉じ（S2 — compiler/lower/cont.sober strEqual）・rt.str_eqの8バイト未満のパスは1ワードの比較（R1 — compiler/lower/rt.sober buildStrEq）。
# どれも「ページの末尾7バイトに掛かる番地ではバイトの環 / rt.str_eqへ」の分岐を持ち、配置先をSoberから選べないので、そのパスは
# 開発用 --rt-mutant=12（3 つとも旧来の形 = 常に rt.str_eq を呼び・rt はバイトの環）と既定の出力を突き合わせて見る。
# 列 = examples/*.out・testdata/*/app.outのうちIRがrt.str_eqを呼ぶもの（S2の閉じるパスも低速パスで呼ぶので、stringの等値の点を持つentry全部）（examples/streq_lengthsが網羅の例）+ 題材3本
# （logagg・routing・jsonapi — 入力が out/bench に置いてあれば）
#   scripts/streq.sh
set -uo pipefail
export SOBER_HASH_SEED=${SOBER_HASH_SEED:-0}
cd "$(dirname "$0")/.."
source scripts/gatelib.sh
S2=${STAGE2:-out/stage2/sober2}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
export SOBER_WORKERS=1
fail=0; n=0
# 対象ごとに独立（作業のファイルは $PAR_W の中）— gatelib の par_run で $JOBS 本ずつ並べる。各仕事は失敗の行と結果の1行
# （@@ ok / @@ fail / @@ none = rt.str_eq を呼ばない / @@ omit = build の失敗）を吐き、par_wait が対象の順に並べる（出力の順は直列と同じ）
one() {
    local src=$1 inp=$2; shift 2
    local k
    k=$(echo "$src" | tr '/' '_')
    "$S2" build "$src" --emit=elf --passes -o "$PAR_W/$k.new" > /dev/null 2>&1 || { echo "FAIL build $src"; echo "@@ fail"; return; }
    "$S2" build "$src" --emit=elf --passes --rt-mutant=12 -o "$PAR_W/$k.old" > /dev/null 2>&1 || { echo "FAIL build (old) $src"; echo "@@ fail"; return; }
    timeout -s KILL 60 "$PAR_W/$k.new" "$@" < "$inp" > "$PAR_W/$k.o1" 2> /dev/null; e1=$?
    timeout -s KILL 60 "$PAR_W/$k.old" "$@" < "$inp" > "$PAR_W/$k.o2" 2> /dev/null; e2=$?
    if [ $e1 != $e2 ] || ! cmp -s "$PAR_W/$k.o1" "$PAR_W/$k.o2"; then
        echo "FAIL $src (exit $e1 / $e2)"
        # 差の中身を残す（負荷の下でだけ出る差を、次に落ちたときに中身で切り分ける）: 新・旧のstdoutをscripts/.gatecache/failed/へ写し、差の頭をログへ
        local keep=scripts/.gatecache/failed/streq.$k.$(date +%Y%m%d-%H%M%S).$$
        mkdir -p scripts/.gatecache/failed && cp "$PAR_W/$k.o1" "$keep.new" && cp "$PAR_W/$k.o2" "$keep.old" && echo "  kept: $keep.new / $keep.old"
        diff "$PAR_W/$k.o1" "$PAR_W/$k.o2" | head -20 | sed "s/^/  /"
        echo "@@ fail"; return
    fi
    echo "@@ ok"
}
entry() { # 例題・testdata の対象: IR が rt.str_eq を呼ぶものだけを比べる
    local e=$1 inp=/dev/null
    "$S2" build "$e" --emit=ir -o "$PAR_W/ir" > /dev/null 2>&1 || { echo "@@ omit $e"; return; }
    grep -q 'rt\.str_eq' "$PAR_W/ir" || { echo "@@ none"; return; }
    [ -f "${e%.sober}.in" ] && inp=${e%.sober}.in
    one "$e" "$inp"
}
tally() { # par_wait の出力（$1）から、失敗の行を出し、n と fail を足す
    grep -v '^@@ ' "$1" || true
    n=$((n + $(par_count ok "$1") + $(par_count fail "$1")))
    fail=$((fail + $(par_count fail "$1")))
}
ents=()
for f in examples/*.out; do ents+=("examples/$(basename "$f" .out).sober"); done
for f in testdata/*/app.out; do ents+=("${f%.out}"); done
# 対象（.out を持つ = 実行できる）の build が失敗したら名前を残す — 件数の減少に失敗が隠れない（失敗してよい対象の一覧と照合）
printf '%s\n' "${ents[@]}" > "$W/tried"
par_init "$W"
for e in "${ents[@]}"; do par_run entry "$e"; done
par_wait > "$W/list"
sed -n 's/^@@ omit //p' "$W/list" > "$W/omitted"
tally "$W/list"
nreq=$n   # 必須の題材（examples・testdata）— 以下は out/bench の入力のデータが有るときだけ足す題材
omit_judge streq scripts/omit/streq.list "$W/tried" "$W/omitted" || fail=$((fail + 1))
[ -f out/bench/logagg-500000.txt ] && par_run one bench/logagg/main.sober /dev/null out/bench/logagg-500000.txt
[ -f out/bench/routing-500000.txt ] && par_run one bench/routing/main.sober /dev/null out/bench/routing-500000.txt
[ -f out/bench/jsonapi-100000.ndjson ] && par_run one bench/jsonapi/main.sober /dev/null out/bench/jsonapi-100000.ndjson
par_wait > "$W/list2"
tally "$W/list2"
echo "streq: $n entries with string equality ($nreq from examples / testdata + $((n - nreq)) of 3 from out/bench) — fast paths ≡ rt.str_eq byte loop (stdout + exit), fail=$fail"
[ $fail = 0 ]
