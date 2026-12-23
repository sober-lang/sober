#!/usr/bin/env bash
# ragap（最適との差の線。scripts/ragap/ragap.ts）: 題材を開発用の環境変数 SOBER_RADUMP を立ててビルドし、熱い関数のいまの割り当ての費用を
# 損の種類ごとに数えて、scripts/ragap.list の上限（ratchet。実測 × 1.01で引き、越えたら赤・2%以上下がって引き直すと下がるなら締め直しのnote）と比べる。
# 割り当ては出力の意味を変えずに悪くなりうるので、ほかのゲートでは鳴らない退行の検査。頻度は静的な見積もりで、値は決定的。
# listの行:
#   `<題材> @fn <関数名>` = 数える関数（題材ごとに和をとる）。題材は bench/<題材>/main.sober
#   `<題材> @nolb <関数名>` = --lb で下界を解かない関数（時間が夜の組に収まらない。理由は直前のコメントの行）
#   `<題材> <損の種類> <上限>` = 損の種類は spill（L2のモデルのspill）・copy（辺の並行コピーのreg → reg）・two（2番地の制約のコピー）・save（入口のcallee-savedの退避）
# 自己検査: ダンプが空・関数が見つからない題材はFAIL。
# 置き場の段の数え口の照合: 題材を SOBER_RACHECK=1 でもビルドし、ra2l2 の行を scripts/ragap/r1.expect と比べる（下の節）。
# httparenaはプロファイル（main.prof）つきでもビルドし、scripts/ragap/r1p.expect と比べる。
# spillの下界と差の比（余分 ÷ ウィンドウの命令の重み × 1000）は重い（関数ごとに数秒〜数分）ので、照合とは別に --lb で出す（比べない）。
# gates.shは夜の組とリリースの組（--level 3・4）で、ゲートとは別に --lb を記録だけの実行として回す（合否に入れない・$LOGS/rec-ragaplb.log）。
#   scripts/ragap.sh           # 照合
#   scripts/ragap.sh --show    # 照合 + 関数ごとの内訳
#   scripts/ragap.sh --lb      # 照合 + 関数ごとの下界と差の比
set -uo pipefail
export SOBER_HASH_SEED=${SOBER_HASH_SEED:-0}
cd "$(dirname "$0")/.."
. scripts/gatelib.sh
R=$PWD
S2=${STAGE2:-out/stage2/sober2}
case "$S2" in /*) ;; *) S2=$R/$S2 ;; esac
show=0; lb=0
case "${1:-}" in --show) show=1 ;; --lb) show=1; lb=1 ;; esac
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
export SOBER_BUILD_CACHE=0 SOBER_CHECK_REPLAY=0
LIST=scripts/ragap.list
R1MS=fannkuch # ミュータントで照合が鳴ることを見る題材
fail=0; lfail=0; n=0
subs=$(awk '$1 !~ /^#/ && $2 == "@fn" { print $1 }' "$LIST" | sort -u)
for s in $subs; do
    mkdir -p "$W/$s"
    ( SOBER_RADUMP="$W/$s" "$S2" build "bench/$s/main.sober" --emit=elf -o "$W/$s.elf" > "$W/$s.log" 2>&1 || echo fail > "$W/$s.bad" ) &
    ( SOBER_RACHECK=1 "$S2" build "bench/$s/main.sober" --emit=elf -o "$W/$s.r1.elf" > "$W/$s.r1.log" 2>&1 || echo fail > "$W/$s.r1.bad" ) &
done
# 回数の重みの照合（r1p.expect）: httparenaをプロファイルつきでビルドする（--passes が無いと指紋が合わずプロファイルが当たらない）
PROF=bench/httparena/main.prof
( SOBER_RACHECK=1 "$S2" build bench/httparena/main.sober --emit=elf --passes --profile=$PROF -o "$W/r1p.elf" > "$W/r1p.log" 2>&1 || echo fail > "$W/r1p.bad" ) &
for m in 204 228 232; do
    ( SOBER_RACHECK=1 "$S2" build bench/httparena/main.sober --emit=elf --passes --profile=$PROF --rt-mutant=$m -o "$W/p$m.elf" > "$W/p$m.log" 2>&1 || echo fail > "$W/p$m.bad" ) &
done
for m in 204 224 225; do
    ( SOBER_RACHECK=1 "$S2" build "bench/$R1MS/main.sober" --emit=elf --rt-mutant=$m -o "$W/m$m.elf" > "$W/m$m.log" 2>&1 || echo fail > "$W/m$m.bad" ) &
done
# 合体の段のミュータント235（差が正の移動だけを採る）: httparenaのダンプのcopy + twoが、同じ経路のミュータント204より大きいこと
for m in 204 235; do
    mkdir -p "$W/c$m"
    ( SOBER_RADUMP="$W/c$m" "$S2" build bench/httparena/main.sober --emit=elf --rt-mutant=$m -o "$W/c$m.elf" > "$W/c$m.log" 2>&1 || echo fail > "$W/c$m.bad" ) &
done
wait
# --lb: 下界は関数ごとに数秒〜十数分かかるので、関数ごとに別のプロセスで並べて解き、ゲートのwallを一番長い関数に揃える
if [ $lb = 1 ]; then
    for s in $subs; do
        [ -f "$W/$s.bad" ] && continue
        nolb=$(awk -v s="$s" '$1 == s && $2 == "@nolb" { print $3 }' "$LIST" | tr '\n' ' ')
        i=0
        for f in $(awk -v s="$s" '$1 == s && $2 == "@fn" { print $3 }' "$LIST"); do
            ( RAGAP_LB=1 RAGAP_NOLB=$nolb node scripts/ragap/ragap.ts "$W/$s" "$f" > "$W/$s.$i.tsv" 2> "$W/$s.$i.err"; echo $? > "$W/$s.$i.rc" ) &
            i=$((i + 1))
        done
    done
    wait
fi
for s in $subs; do
    if [ -f "$W/$s.bad" ]; then echo "ragap: FAIL build bench/$s: $(head -c 300 "$W/$s.log")"; fail=$((fail + 1)); continue; fi
    fns=$(awk -v s="$s" '$1 == s && $2 == "@fn" { print $3 }' "$LIST")
    if [ $lb = 1 ]; then
        n_f=$(echo $fns | wc -w); ok=1
        : > "$W/$s.tsv"; : > "$W/$s.err"
        for ((i = 0; i < n_f; i++)); do
            [ "$(cat "$W/$s.$i.rc")" = 0 ] || ok=0
            cat "$W/$s.$i.err" >> "$W/$s.err"
            if [ $i = 0 ]; then cat "$W/$s.$i.tsv" >> "$W/$s.tsv"; else tail -n +2 "$W/$s.$i.tsv" >> "$W/$s.tsv"; fi
        done
        [ $ok = 1 ] || { echo "ragap: FAIL $s: $(head -c 300 "$W/$s.err")"; fail=$((fail + 1)); continue; }
    else
        # shellcheck disable=SC2086
        RAGAP_LB=0 node scripts/ragap/ragap.ts "$W/$s" $fns > "$W/$s.tsv" 2> "$W/$s.err" || { echo "ragap: FAIL $s: $(head -c 300 "$W/$s.err")"; fail=$((fail + 1)); continue; }
    fi
    if grep -q '(なし)' "$W/$s.tsv"; then echo "ragap: FAIL $s: function not in the dump: $(awk -F'\t' '$2 == "(なし)" { print $1 }' "$W/$s.tsv" | tr '\n' ' ')"; fail=$((fail + 1)); continue; fi
    [ $show = 1 ] && { echo "== $s"; cat "$W/$s.tsv"; }
    read -r spill copy two save <<< "$(awk -F'\t' 'NR > 1 { a += $2; b += $3; c += $4; d += $5 } END { print a + 0, b + 0, c + 0, d + 0 }' "$W/$s.tsv")"
    for kv in "spill $spill" "copy $copy" "two $two" "save $save"; do
        read -r col got <<< "$kv"
        n=$((n + 1))
        ratchet_cmp "$LIST" "$s" "$col" "$got"; rc=$?
        lim=$RATCHET_LIM
        if [ $rc = 2 ]; then echo "FAIL $s $col: $got — no numeric limit in $LIST"; lfail=$((lfail + 1))
        elif [ $rc = 1 ]; then echo "FAIL $s $col: $got > $lim"; lfail=$((lfail + 1))
        elif awk -v a="$got" -v b="$lim" 'BEGIN { c = a * 1.01; c = (c == int(c)) ? c : int(c) + 1; exit !(a * 1.02 < b && c < b) }'; then echo "note $s $col: $got — 2% or more below $lim (tighten $LIST)"; fi
    done
done
# 置き場の段（lower/raplace.sober）の数え口: 関数ごとの初期解と局所探索の後のL2の費用（ra2l2の行）が、
# 机上の道具で数えた値（scripts/ragap/r1.expect）の64倍と一致すること（コンパイラの重みは入口 = 64 の目盛り。机上の道具は静的な重み 8^深さ のまま）。
# ミュータント224（手の形を値を丸ごと動かす形に戻す）・225（窓の中の辺の費用を落とす）で、$R1MS の ra2l2 の行が食い違うこと（照合が鳴ること）。
# --rt-mutant のビルドは題材のコードが通常と違うので、比べる相手は同じ経路のミュータント204（置き場の段より後の割り当てだけを変える）
r1got() { # $1 = ログ・$2 = 関数名
    awk -v f="$2" '$1 == "ra2l2" && $2 == f { print $3 " " $4; exit }' "$1"
}
r1n=0
while read -r s f a b; do
    r1n=$((r1n + 1))
    if [ -f "$W/$s.r1.bad" ]; then echo "ragap: FAIL build RACHECK bench/$s: $(head -c 300 "$W/$s.r1.log")"; fail=$((fail + 1)); continue; fi
    got=$(r1got "$W/$s.r1.log" "$f")
    [ "$got" = "init=$((64 * a)) ls=$((64 * b))" ] || { echo "FAIL r1 $s $f: ${got:-(no ra2l2 line)}, want init=$((64 * a)) ls=$((64 * b))"; fail=$((fail + 1)); }
done < <(grep -v '^#' scripts/ragap/r1.expect)
for m in 204 224 225; do
    [ -f "$W/m$m.bad" ] && { echo "ragap: FAIL build mutant $m: $(head -c 300 "$W/m$m.log")"; fail=$((fail + 1)); }
    grep '^ra2l2 ' "$W/m$m.log" | sort > "$W/m$m.r1"
done
for m in 224 225; do
    [ -s "$W/m204.r1" ] || { echo "ragap: FAIL mutant 204: no ra2l2 lines"; fail=$((fail + 1)); break; }
    nd=$(diff "$W/m204.r1" "$W/m$m.r1" | grep -c '^>')
    if [ "$nd" = 0 ]; then echo "ragap: FAIL mutant $m: the R1 comparison is silent"; fail=$((fail + 1)); else echo "mutant $m: $nd functions differ"; fi
done
# 回数の重み: プロファイルつきのhttparenaの ra2l2 の行が、机上の道具でプロファイルの比（ダンプのQの行）を頻度にして数えた値（scripts/ragap/r1p.expect。
# コンパイラと同じ入口 = 64 の目盛りなので64倍しない）と一致すること。ミュータント228（比を読まない）で、行が同じ経路のミュータント204と食い違うこと
r1pn=0
if [ -f "$W/r1p.bad" ]; then echo "ragap: FAIL build RACHECK --profile bench/httparena: $(head -c 300 "$W/r1p.log")"; fail=$((fail + 1))
else
    while read -r s f a b; do
        r1pn=$((r1pn + 1))
        got=$(r1got "$W/r1p.log" "$f")
        [ "$got" = "init=$a ls=$b" ] || { echo "FAIL r1p $s $f: ${got:-(no ra2l2 line)}, want init=$a ls=$b"; fail=$((fail + 1)); }
    done < <(grep -v '^#' scripts/ragap/r1p.expect)
fi
for m in 204 228 232; do
    [ -f "$W/p$m.bad" ] && { echo "ragap: FAIL build --profile mutant $m: $(head -c 300 "$W/p$m.log")"; fail=$((fail + 1)); }
    grep '^ra2l2 ' "$W/p$m.log" | sort > "$W/p$m.r1"
done
if [ -s "$W/p204.r1" ]; then
    for m in 228 232; do
        nd=$(diff "$W/p204.r1" "$W/p$m.r1" | grep -c '^>')
        if [ "$nd" = 0 ]; then echo "ragap: FAIL mutant $m: the profile comparison is silent"; fail=$((fail + 1)); else echo "mutant $m: $nd functions differ"; fi
    done
else
    echo "ragap: FAIL mutant 204 --profile: no ra2l2 lines"; fail=$((fail + 1))
fi
# 合体の段のミュータント235
cfns=$(awk '$1 == "httparena" && $2 == "@fn" { print $3 }' "$LIST")
for m in 204 235; do
    if [ -f "$W/c$m.bad" ]; then echo "ragap: FAIL build mutant $m (coalesce): $(head -c 300 "$W/c$m.log")"; fail=$((fail + 1)); echo 0 > "$W/c$m.sum"; continue; fi
    # shellcheck disable=SC2086
    RAGAP_LB=0 node scripts/ragap/ragap.ts "$W/c$m" $cfns 2> /dev/null | awk -F'\t' 'NR > 1 { a += $3 + $4 } END { print a + 0 }' > "$W/c$m.sum"
done
c204=$(cat "$W/c204.sum"); c235=$(cat "$W/c235.sum")
if [ "$c235" -gt "$c204" ]; then echo "mutant 235: copy + two $c235 > $c204"; else echo "ragap: FAIL mutant 235: copy + two $c235, not above $c204 (the coalescing check is silent)"; fail=$((fail + 1)); fi
echo "ragap: R1 counts of $r1n functions compared with scripts/ragap/r1.expect, mutants 224 225"
echo "ragap: R1 counts with the profile of $r1pn functions compared with scripts/ragap/r1p.expect, mutants 228 232; coalescing mutant 235"
echo "ragap: $n limits — allocation costs within $LIST, fail=$fail, ratchet fail=$lfail"
[ $fail = 0 ] && meas_body_ok
[ $fail = 0 ] && [ $lfail = 0 ]
