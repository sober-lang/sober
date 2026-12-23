#!/usr/bin/env bash
# 表層型検査器（compiler/desugar/typer.sober — C1 B1）の差分オラクル: irtext と同じ entry（+ compiler/ の自己適用）を
# `sober build --typer-diff` に通し、式ごとの「表層型 × lower の型」の突き合わせの数を合計する。不一致は位置つきで並べる。
#
#   scripts/typerdiff.sh           合計と不一致の一覧（不一致が 1 件でもあれば exit 1）
#   scripts/typerdiff.sh -v        entry ごとの数も出す
# 数の意味: match = 一致・mismatch = 不一致・absent = lower が下ろした式が表に無い（検査器の断片外）・skip = 比べない（不明の成分を含む・never・合成の節）
# check の経路（typer-sty）: same = exprSty と一致・gain = 表だけ分かる（exprSty は SUNK）・loss = exprSty だけ分かる・mismatch = 食い違い・
# skip = 比べない（型なしの定数・合成の節）・targs-same / targs-diff = ジェネリック関数の型引数（inferTs × 表の YTArgsOf）の一致 / 食い違い
# 突き合わせから外してよいのは、コンパイラが拒否した entry（終了コード1）で、testdata/checkverdict のゴールデンが拒否する物だけ（gatelib の omit_judge）。
# コンパイラが落ちた entry（panic・シグナル — 終了コードが0でも1でもない）は FAIL。例外は scripts/omit/typerdiff.list（落ちなくなった行も FAIL で知らせる）。
# 自己適用は、build と check を別の対象（self/app:build・self/app:check）として同じ一覧で見る。ゴールデンが無いので、一覧に無ければ拒否でも FAIL
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/gatelib.sh
# ゼロ値を作る関数の呼び手（desugar/zero.sober の先頭・language.md 15 節の共存の規則 ①）: 可視性は package 単位なので、入口の外から呼べないことは字面で見る。
# desugar の zeroOf / zeroAt は zero.sober の中だけ・失敗の側の埋め deadFill と、lower の zeroFill（空ヘッダだけを書く）・zeroValue（失敗の側の値）は決めた関数の中だけ
zbad=$(awk '
    FNR == 1 { f = "" }
    /^func [A-Za-z0-9_]+/ { f = $2; sub(/[(\[].*/, "", f) }
    { s = $0; sub(/\/\/.*/, "", s) }
    FILENAME !~ /desugar\/zero\.sober$/ && s ~ /(^|[^A-Za-z0-9_])zero(Of|At)\(/ { print FILENAME ":" FNR " (" f ")" }
    FILENAME !~ /desugar\/zero\.sober$/ && s ~ /(^|[^A-Za-z0-9_])deadFill\(/ && f != "tryExpr" && f != "parScope" { print FILENAME ":" FNR " (" f ")" }
    s ~ /(^|[^A-Za-z0-9_])zeroFill\(/ && f != "zeroFill" && f != "compositeIn" && f != "zeroValue" { print FILENAME ":" FNR " (" f ")" }
    s ~ /(^|[^A-Za-z0-9_])zeroValue\(/ && f != "zeroValue" && f != "tryResults" && f != "parScope" && f != "domCall" { print FILENAME ":" FNR " (" f ")" }
' src/compiler/desugar/*.sober src/compiler/lower/*.sober)
[ -z "$zbad" ] || { echo "typerdiff: FAIL ゼロ値を作る関数を、決めた入口の外から呼んでいる（desugar/zero.sober の入口を使う）:"; echo "$zbad"; exit 1; }
# stage2 を直に呼ぶ（bin/sober は build のフラグを絞る — gates の $SOBER は見ない）。古ければ作り直す
scripts/stage2.sh > /dev/null
SOBER=./out/stage2/sober2
verbose=0
[ "${1:-}" = "-v" ] && verbose=1
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
: > "$tmp/mis"
: > "$tmp/abs"
: > "$tmp/absat"
tm=0; tx=0; ta=0; ts=0
# check の経路（desugar の exprSty × 表）: `sober check --typer-diff` の合計。loss（exprSty だけ分かる）と mismatch は位置つきで
csame=0; cgain=0; closs=0; cmis=0; cskip=0; ctsame=0; ctdiff=0; ctunb=0
: > "$tmp/cmis"
: > "$tmp/unb"
root=$(pwd)
SOBER=$(realpath "$SOBER")
# 型引数の突き合わせから外した下見の数の期待値（全 entry と自己適用の和。generic_rec_arg 5・generic_narrow_arg 2〔nil の比べで絞った名前の下見〕・domain_return 2・domain_state_union 2・scoped_chan_domain 5〔うち3は絞った名前の下見〕）
TARGS_UNBOUND_WANT=16
# check の経路（型引数の照合を含む）から外す entry（FLEDGER F-dom1 — task.Run の本体の総称ラムダの捕獲で inferTs の下見が外の変数を見失う既存の穴。
# domain_handoff は形 2〔本体の末尾の総称呼び出し task.Read が本体の局所を引く〕・直したら外す）・domain_arg も形 2〔Run の本体の末尾の task.Read〕・domain_requeue も形 2（domain_handoff と同じ形）。
TARGS_SKIP=" examples/domain_neg_nested.sober examples/domain_neg_effect.sober examples/domain_handoff.sober examples/domain_arg.sober examples/domain_scope_place.sober examples/iter_region_domain_mut.sober examples/domain_slots.sober examples/domain_mutarg.sober examples/domain_requeue.sober "
# 自己適用（compiler/ のimportはcompiler/ 相対 — stdはcompiler/stdにコピーする）
w="$tmp/self"
mkdir -p "$w"
cp -r src/compiler "$w/compiler"
cp -r src/std "$w/compiler/std"
# 仕事の単位（1行 = entry・ディレクトリ・check の経路も回すか）。entry の順のまま、最後に自己適用
: > "$tmp/units"
for e in $(scripts/irtext.sh --list); do
    c=1
    [[ "$TARGS_SKIP" == *" $e "* ]] && c=0
    printf '%s\t%s\t%s\n' "$e" "$root" "$c" >> "$tmp/units"
done
printf '%s\t%s\t%s\n' app "$w/compiler" 1 >> "$tmp/units"
# 単位を決まった数で並べて回す（機械のコア数に依らせない — 1本ずつだと、ゲートの並びの中でほかのゲートの混みに wall が引きずられ、線が二峰になる）。
# 単位ごとの出力と終了の状態を $tmp/u/<番号>/ に置き、足し合わせは番号の順に1本で行う（合計の行・一覧の並びは逐次と同じ）
TD_PAR=8
unit() { # $1 = 単位の番号（$tmp/units の行）
    local i=$1 e dir c d=$tmp/u/$1
    IFS=$'\t' read -r e dir c < <(sed -n "${i}p" "$tmp/units")
    mkdir -p "$d"
    (cd "$dir" && ulimit -s unlimited && "$SOBER" build "$e" --typer-diff) > "$d/o.b" 2> "$d/err.b"
    echo $? > "$d/rc.b"
    if [ "$c" = 1 ]; then
        (cd "$dir" && ulimit -s unlimited && "$SOBER" check "$e" --typer-diff) > "$d/o.c" 2> "$d/err.c"
        echo $? > "$d/rc.c"
    fi
}
export -f unit
export tmp SOBER
n=$(wc -l < "$tmp/units")
# 単位の実行そのもの（コンパイラの拒否ではなく、単位を回す側）が落ちたら全体を失敗にする
if ! seq 1 "$n" | xargs -P "$TD_PAR" -I{} bash -c 'unit "$1"' _ {}; then
    echo "error: a unit of the parallel run failed"
    exit 1
fi
bad=0
sed 's/#.*//; s/[[:space:]]*$//' scripts/omit/typerdiff.list | grep . > "$tmp/known"
: > "$tmp/omitted"
# omit <entry> <作業の場所> <終了コード> <コマンドの名前> <stderr>: 突き合わせから外した単位を記録する。一覧に無い対象が落ちていれば FAIL の行を出して1
omit() {
    local t=$1
    [ "$2" = "$root" ] || t=self/$1:${4%% *}
    echo "$t" >> "$tmp/omitted"
    grep -qxF "$t" "$tmp/known" && return 0
    if died "$3" "$t" "$4" "$5"; then return 1; fi
}
tally() { # build の経路の1単位（拒否 = 突き合わせから外す）
    local e=$1 dir=$2 d=$3 m x a s b c d2 f g h u
    if [ "$(cat "$d/rc.b")" != 0 ]; then
        omit "$e" "$dir" "$(cat "$d/rc.b")" "build --typer-diff" "$d/err.b" || bad=$((bad + 1))
        [ $verbose = 1 ] && echo "$dir/$e: rejected: $(head -n 1 "$d/err.b")"
        return 0
    fi
    read -r _ m x a s < <(head -n 1 "$d/o.b" | tr '=' ' ' | awk '{print $1, $3, $5, $7, $9}')
    tm=$((tm + m)); tx=$((tx + x)); ta=$((ta + a)); ts=$((ts + s))
    [ $verbose = 1 ] && echo "$dir/$e: match=$m mismatch=$x absent=$a skip=$s"
    grep '^  absent kind=' "$d/o.b" >> "$tmp/abs" || true
    tail -n +2 "$d/o.b" | grep -v '^  absent kind=' | grep -v ' y=-' >> "$tmp/mis" || true
    tail -n +2 "$d/o.b" | grep ' y=-' >> "$tmp/absat" || true
}
tallyc() { # check の経路の1単位
    local e=$1 dir=$2 d=$3 m x a s b c d2 f g h u
    if [ "$(cat "$d/rc.c")" != 0 ]; then
        omit "$e" "$dir" "$(cat "$d/rc.c")" "check --typer-diff" "$d/err.c" || bad=$((bad + 1))
        [ $verbose = 1 ] && echo "$dir/$e: check rejected: $(head -n 1 "$d/err.c")"
        return 0
    fi
    read -r a b c d2 f g h u < <(head -n 1 "$d/o.c" | tr '=' ' ' | awk '{print $3, $5, $7, $9, $11, $13, $15, $17}')
    csame=$((csame + a)); cgain=$((cgain + b)); closs=$((closs + c)); cmis=$((cmis + d2)); cskip=$((cskip + f))
    ctsame=$((ctsame + g)); ctdiff=$((ctdiff + h)); ctunb=$((ctunb + u))
    [ "$u" = 0 ] || { if [ "$dir" = "$root" ]; then echo "$e: $u"; else echo "self ($e): $u"; fi; } >> "$tmp/unb"
    tail -n +2 "$d/o.c" >> "$tmp/cmis"
}
for i in $(seq 1 "$n"); do
    IFS=$'\t' read -r e dir c < <(sed -n "${i}p" "$tmp/units")
    d=$tmp/u/$i
    if [ ! -f "$d/rc.b" ] || { [ "$c" = 1 ] && [ ! -f "$d/rc.c" ]; }; then
        echo "error: unit $i ($e) left no exit status"
        exit 1
    fi
    tally "$e" "$dir" "$d"
    if [ "$c" = 1 ]; then
        tallyc "$e" "$dir" "$d"
    fi
done
echo "typer total: match=$tm mismatch=$tx absent=$ta skip=$ts"
echo "typer-sty total: same=$csame gain=$cgain loss=$closs mismatch=$cmis skip=$cskip targs-same=$ctsame targs-diff=$ctdiff targs-unbound=$ctunb"
if [ $verbose = 1 ] && [ -s "$tmp/cmis" ]; then
    echo "check-side loss / mismatch (先頭 80):"
    head -n 80 "$tmp/cmis"
fi
if [ $verbose = 1 ]; then
    echo "absent by node kind (src/compiler/ast/ast.sober の番号):"
    tr '=' ' ' < "$tmp/abs" | awk '{n[$3] += $5} END {for (k in n) print n[k], "kind", k}' | sort -rn
    echo "absent samples (y=-節の種類, t = lower の型の種類):"
    head -n 200 "$tmp/absat"
fi
awk -F'\t' -v root="$root" '$2 == root { print $1; next } { print "self/" $1 ":build"; print "self/" $1 ":check" }' "$tmp/units" > "$tmp/tried"
omit_judge typerdiff scripts/omit/typerdiff.list "$tmp/tried" "$tmp/omitted" || bad=$((bad + 1))
# 自己検査: コンパイラが落ちた entry を、拒否と数えずに FAIL にすること（終了コード102で終わる偽のコンパイラで、最初の entry の単位を回す）
first=$(head -n 1 "$tmp/tried")
printf '#!/bin/sh\necho "panic: a fake compiler" >&2\nexit 102\n' > "$tmp/fake"; chmod +x "$tmp/fake"
mkdir -p "$tmp/sc/u"; printf '%s\t%s\t1\n' "$first" "$root" > "$tmp/sc/units"
SOBER=$tmp/fake tmp=$tmp/sc bash -c 'unit 1'
for p in "b build" "c check"; do
    if got=$(omit "$first" "$root" "$(cat "$tmp/sc/u/1/rc.${p%% *}")" "${p#* } --typer-diff" "$tmp/sc/u/1/err.${p%% *}") || [[ "$got" != "FAIL: $first: "*"(exit 102)"* ]]; then
        echo "FAIL: selfcheck: a compiler that dies (exit 102) in ${p#* } --typer-diff on $first is counted as a rejection"; bad=$((bad + 1))
    fi
done
[ "$bad" = 0 ] || { echo "typerdiff: FAIL: $bad problems with targets left out of the comparison"; exit 1; }
# 1 件も突き合わせられなければ道具の故障（フラグの受け渡し・全 entry の拒否）
[ "$tm" -gt 0 ] && [ "$csame" -gt 0 ] && [ "$ctsame" -gt 0 ] || { echo "error: no expression was compared"; exit 1; }
# 型引数の突き合わせから外した下見（実引数の名前が環境に無い読み — switch の分岐の束縛の無い外の環境で読む型）の数は固定の期待値と照合する
# （外す数が増えても減っても赤。入力の追加・変更で正当に動いたら、題材ごとの内訳を見て値を直す）
if [ "$ctunb" != "$TARGS_UNBOUND_WANT" ]; then
    echo "FAIL: targs-unbound=$ctunb (want $TARGS_UNBOUND_WANT — scripts/typerdiff.sh の TARGS_UNBOUND_WANT)"
    cat "$tmp/unb"
    exit 1
fi
# check の経路: 表が exprSty の分かることを全部分かって（loss 0）、食い違わない（mismatch 0）
# 型引数（inferTs × 表の YTArgsOf — C1 B3-3 の持ち越しの間の常設の照合）: 決まる / 決まらないと region を持たない型引数のコア型が一致
if [ "$closs" -gt 0 ] || [ "$cmis" -gt 0 ] || [ "$ctdiff" -gt 0 ]; then
    [ $verbose = 1 ] || head -n 40 "$tmp/cmis"
    exit 1
fi
if [ -s "$tmp/mis" ]; then
    echo "by kind (y = 表層型の種類, t = lower の型の種類):"
    awk '{print $2, $3}' "$tmp/mis" | sort | uniq -c | sort -rn
    awk '{print $2, $3}' "$tmp/mis" | sort -u | while read -r y t; do
        echo "-- $y $t:"
        grep " $y $t\$" "$tmp/mis" | head -n 5
    done
    exit 1
fi
