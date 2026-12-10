#!/usr/bin/env bash
# 着かないバイトの計量（SOBER_DVFY_METER — src/compiler/lower/dvmark.sober）の自己検査。
# testdata/dvmeter/<題材>/main.sober を計量つきで建てて走らせ、stderr の dvm3 の行が main.dvm3（手で数えた値）と一致すること。
# ミュータント dvmeter-mark-none（印を付けない）と dvmeter-mark-all（全部を着いたとする）では、どの題材も食い違うこと。
# 解析が名前を引いた先の照合（testdata/ydscope — ミュータント ydest-scope-len で止まること）。
# 加えて、宛先構築の解析の判定（SOBER_DEST=xy — 判定だけを出し、下ろし方は既定のまま）が「自分のregionで足りる」とした点に、着いたバイトが無いこと（scripts/dnjoin.ts の UNSOUND 0）。
#   scripts/dvmeter.sh [--regen]   --regen: 期待値を今の出力で書き直す（書き直した値は題材のコメントの手計算と照らす）
set -u
cd "$(dirname "$0")/.."
S2=${STAGE2:-$(scripts/stage2.sh)} || exit 1
regen=0
[ "${1:-}" = --regen ] && regen=1
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0
# run <題材のディレクトリ> <出力> [build のフラグ…]
run() {
    local d=$1 out=$2; shift 2
    if ! SOBER_DEST=${DEST:-} SOBER_DVFY_METER=1 SOBER_BUILD_CACHE=0 SOBER_WORKERS=1 "$S2" build "$d/main.sober" --emit=elf --passes "$@" -o "$tmp/a.out" 2> "$tmp/build.err"; then
        echo "dvmeter: FAIL build $d $*"; cat "$tmp/build.err"; return 1
    fi
    chmod +x "$tmp/a.out"
    SOBER_WORKERS=1 "$tmp/a.out" > /dev/null 2> "$tmp/run.err" || { echo "dvmeter: FAIL run $d $*"; return 1; }
    grep '^dvm3' "$tmp/run.err" > "$out"
}
for d in testdata/dvmeter/*/; do
    d=${d%/}
    DEST=xy run "$d" "$tmp/got" || { fail=1; continue; }
    grep '^dnew ' "$tmp/build.err" > "$tmp/dnew"
    node scripts/dnjoin.ts "$tmp/dnew" "$tmp/got" > "$tmp/join" || { echo "dvmeter: FAIL $d（判定が内の点に着いたバイトがある）"; cat "$tmp/join"; fail=1; }
    if [ $regen = 1 ]; then
        cp "$tmp/got" "$d/main.dvm3"
    elif ! diff -u "$d/main.dvm3" "$tmp/got"; then
        echo "dvmeter: FAIL $d（期待値と食い違い）"; fail=1
    fi
    for m in dvmeter-mark-none dvmeter-mark-all; do
        run "$d" "$tmp/mut" --rt-mutant=$m || { fail=1; continue; }
        if cmp -s "$d/main.dvm3" "$tmp/mut"; then
            echo "dvmeter: FAIL $d: ミュータント $m で期待値と一致した（計量の検査が弱い）"; fail=1
        fi
    done
done
# 解析が名前を引いた先の照合（ydLookupN — 見えている同じ名前の束縛は1つだけ）: 題材は通り、スコープの戻し方のミュータントでは止まること
if ! SOBER_DEST=xy SOBER_BUILD_CACHE=0 SOBER_WORKERS=1 "$S2" build testdata/ydscope/main.sober -o "$tmp/y.out" > /dev/null 2> "$tmp/y.err"; then
    echo "dvmeter: FAIL testdata/ydscope（名前の照合が止めた）"; grep -v '^dnew' "$tmp/y.err" | tail -5; fail=1
fi
if SOBER_DEST=xy SOBER_BUILD_CACHE=0 SOBER_WORKERS=1 "$S2" build testdata/ydscope/main.sober --rt-mutant=ydest-scope-len -o "$tmp/y.out" > /dev/null 2> "$tmp/y.err" \
    || ! grep -q '同じ名前の束縛が2つ見える' "$tmp/y.err"; then
    echo "dvmeter: FAIL testdata/ydscope: ミュータント ydest-scope-len を名前の照合が止めなかった"; fail=1
fi
[ $fail = 0 ] && echo "dvmeter: PASS"
exit $fail
