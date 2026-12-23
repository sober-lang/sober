#!/usr/bin/env bash
# semdump: 秘密の値の流れの表（secretdump）とエフェクトの表（effectsdump）を「意味の形」で比べる。2つの台本を --sem で呼んで dump を集め、
# 位置と実装の数を外した行の並び（下の norm）を testdata/semdump/sem.txt と比べる。位置だけの差は通り、秘密の関数・フィールド・エフェクトのビット・
# 違反の集合が変わると落ちる。ゴールデンは列車の regen が作り直さない（変わったら作者が差を説明して --regen で作り直す — ctcheck の expect.txt と同じ扱い）
#   外す物: 行の頭の位置（<ファイル>:<行>:<列>:）・行の頭の token <n>:・関数の通し番号 fi=<n>・文の中のソースの位置（.sober:<行>:<列> → .sober）・
#           summary の実装の数（walks・fns・lambdas・edges・declared）
#   残す物: 行の種類と中身（secret・field・effects <関数> bits=…・violation の文・credential など）・summary のほかの欄・行の数（同じ中身の行も数える）
# 毎回の自己検査: いまの dump に「秘密の印の行を1つ落とす」「エフェクトのビットを1つ足す」変異を入れて正規化し、差が残ること（外しすぎの見張り）
#   scripts/semdump.sh [--regen]
export LC_ALL=C.UTF-8
set -uo pipefail
cd "$(dirname "$0")/.."
G=testdata/semdump/sem.txt
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
regen=0
[ "${1:-}" = "--regen" ] && regen=1
scripts/secretdump.sh --sem "$W/secret" > "$W/secret.log" 2>&1 || { echo "semdump: FAIL secretdump --sem"; tail -5 "$W/secret.log"; exit 1; }
scripts/effectsdump.sh --sem "$W/effects" > "$W/effects.log" 2>&1 || { echo "semdump: FAIL effectsdump --sem"; tail -5 "$W/effects.log"; exit 1; }
# 1ファイルを正規化して「<表>/<名前>\t<行>」で出す
norm() {
    local f=$1 k
    k=$(basename "$(dirname "$f")")/$(basename "$f" .txt)
    sed -E -e 's/^[^ ]+:[0-9]+:[0-9]+: //' -e 's/^token [0-9]+: //' -e 's/ fi=[0-9]+//' -e 's/(\.sober):[0-9]+(:[0-9]+)?/\1/g' \
        -e '/^summary /{s/ (walks|fns|lambdas|edges|declared)=[^ ]*//g}' "$f" | sed "s|^|$k\t|"
}
semof() { local f; for f in "$1"/secret/*.txt "$1"/effects/*.txt; do norm "$f"; done | sort; }
semof "$W" > "$W/sem.txt"
fail=0
# 外しすぎの見張り: 秘密の印の行を1つ落とす・エフェクトのビットを1つ足す（none → io）と、正規化した後も差が残ること
mut() {
    rm -rf "$W/m" && mkdir "$W/m" && cp -r "$W/secret" "$W/effects" "$W/m/"
    sed -i -E "$2" "$W/m/$1"
    semof "$W/m" | cmp -s - "$W/sem.txt" && { echo "semdump: FAIL the normal form hides a change of meaning ($3)"; fail=1; }
    rm -rf "$W/m"
}
mut secret/std.txt '0,/: secret /{/: secret /d}' "drop one secret line of std"
mut effects/std.txt '0,/ bits=none/{s/ bits=none/ bits=io/}' "add the io bit to one std function"
nl=$(wc -l < "$W/sem.txt")
if [ $regen = 1 ]; then
    mkdir -p "$(dirname "$G")" && cp "$W/sem.txt" "$G"
    echo "semdump: regenerated $G ($nl lines) — explain the diff of meaning in the commit message"
    exit $fail
fi
if ! cmp -s "$W/sem.txt" "$G"; then
    echo "semdump: FAIL the meaning of the secret or effect tables changed (− golden / + now — explain it, then scripts/semdump.sh --regen):"
    diff "$G" "$W/sem.txt" | grep -E '^[<>]' | sed -e 's/^</  −/' -e 's/^>/  +/' | head -20
    fail=1
fi
echo "semdump: $nl lines of meaning ($(cut -f1 "$W/sem.txt" | sort -u | wc -l) dumps), 2 hiding checks, fail=$fail"
exit $fail
