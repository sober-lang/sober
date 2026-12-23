#!/usr/bin/env bash
# 脱糖器と lower の region 境界の一致（G2 — 掃除枠 B 2026-10-02）。irtext の対象の各 entry について
#   コア（stage2 の `check --core-json-expanded` — compiler/desugar。E2-S で上げない全部展開の形 — lower のパスなしと同じ粒度）の block の数 = IR（stage2 の `build --emit=ir` — compiler/lower。パスなし）の
#   関数の中の region.enter の数 − region.enter を持つ関数の数（関数入口の 1 つずつ）+ 1（コアの根の block = main の入口）
# を見る。脱糖器と lower は表層 AST から別々に region の境界を引くので、どちらかがブロックを数え落とす / 余分に囲むと数がずれる。
# ループ本体の反復の region（while の本体 — 宛先構築レーン M4 / M5）は両側から除く（総称の単相化で IR だけ複製される）。数はプログラム全体の合計（関数の対応はとらない — コアの Def と IR の関数は 1:1 でない）。@rt.* の関数は数えない。
# check が拒否する entry（コアが無い）と lower が拒否する entry は飛ばす（件数に出す）。飛ばしてよいのは、拒否（終了コード1）で、testdata/checkverdict のゴールデンが
# 拒否する entry だけ（gatelib の omit_judge）。コンパイラが落ちた entry（panic・シグナル・時間切れ — 終了コードが0でも1でもない）は FAIL。
# 例外は scripts/omit/regionbound.list（台帳の名前つき。落ちなくなった行も FAIL で知らせる）
#
#   scripts/regionbound.sh [entry…]
set -uo pipefail
cd "$(dirname "$0")/.."
source scripts/gatelib.sh
self=$PWD/scripts/regionbound.sh
STAGE2=${STAGE2:-./out/stage2/sober2}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# omit <印> <entry> <終了コード> <コマンドの名前> <stderr>: 飛ばした entry を記録する。落ちた entry は、例外の一覧に無ければ FAIL
omit() {
    echo "@@ omit $2"
    if [ "$3" != 1 ]; then
        grep -qxF "$2" "$tmp/known" || { echo "FAIL: $2: $4 did not finish (exit $3): $(grep -m1 . "$5" | head -c 200)"; echo "@@ fail"; return; }
    fi
    echo "@@ $1"
}
one() {
    echo "@@ tried $1"
    local w=${PAR_W:-$tmp} e=$1 cb ir
    local ec=0
    timeout 300 "$STAGE2" check "$e" --core-json-expanded > "$w/c.json" 2> "$w/err" || ec=$?
    [ $ec = 0 ] || { omit skip "$e" $ec "check --core-json-expanded" "$w/err"; return; }
    # IRは展開のオプション（SOBER_RAW_EXPAND=1 — rawの既定は透過の実体関数で、透過の関数の本体のblockは呼び出し点の数だけ数えられない。report-1278）
    SOBER_RAW_EXPAND=1 timeout 300 "$STAGE2" build "$e" --emit=ir -o "$w/p.ir" 2> "$w/err" || ec=$?
    [ $ec = 0 ] || { omit lskip "$e" $ec "build --emit=ir (SOBER_RAW_EXPAND=1)" "$w/err"; return; }
    # ループ本体の反復の region（宛先構築レーン M4 / M5）は両側から除く — 総称関数の単相化で IR 側だけループが複製されるので数が合わない。
    # コア = while の本体の block・IR = ラベルの直後の region.enter（式ブロックと関数の入口の enter は必ず直前に region.depth がある）
    # 段階6 P3a: コアのscopeはblockと同じくregionを1レベル開く（lower = task.Runのenter）。spawnの子のregionは子の関数の入口（lower/task.soberのkid#N）
    # 数えるのは main の式から呼び出し（call / fnref の f）で届く Def だけ — lower は届く関数しか下ろさない。読み込んだ std の届かない Def
    # （std/utf8の内側のparのScope等 — 全プログラムに暗黙で読み込まれる）はIRに現れない（並列1.0× のタスク）
    cb=$(node --experimental-strip-types --no-warnings scripts/regionbound.ts "$w/c.json") || { echo "FAIL: $e: scripts/regionbound.ts cannot read the core"; echo "@@ fail"; return; }
    ir=$(awk '/^func /{inf=1; rt=($2 ~ /^@rt\./); n=0; lab=0; next} /^}/{if(inf&&!rt){if(n>0) fe++; tot+=n}; inf=0} inf&&/^b[0-9]+:/{lab=1; next} inf&&/region\.enter/{if(!lab) n++} inf{lab=0} END{print tot - fe + 1}' "$w/p.ir")
    # コアの数は `<少ない数> <多い数>`（scripts/regionbound.ts）。複製の無いプログラムでは2つが同じで、IRと一致すること。複製があれば、ふつうは少ない数と
    # 一致する。利用者が同じ中身の分岐を別々に書いた例は、IRでは別のブロックなので、2つの数の間に入る（この範囲の中の食い違いは見えない）
    lo=${cb% *}; hi=${cb#* }
    if [ "$ir" -lt "$lo" ] || [ "$ir" -gt "$hi" ]; then
        echo "FAIL: $e: core has $lo to $hi blocks, IR has $ir region boundaries (region.enter − function entries + 1)"
        echo "@@ fail"
        return
    fi
    [ "$lo" = "$hi" ] || { [ "$ir" = "$lo" ] && echo "@@ merged" || echo "@@ between $e $lo $ir $hi"; }
    echo "@@ ok"
}

sed 's/#.*//; s/[[:space:]]*$//' scripts/omit/regionbound.list | grep . > "$tmp/known"
par_init "$tmp"
if [ $# -gt 0 ]; then
    for e in "$@"; do par_run one "$e"; done
else
    # scripts/noopt-excluded.listのentry（展開のオプションで肥大してビルドできないentry — 理由はリストの中）は外す
    # scripts/regionbound-known.list の entry（境界の数の既知の食い違い — 帰属待ち）も外す
    excl=$(sed 's/#.*//; s/^ *//; s/ *$//' scripts/noopt-excluded.list scripts/regionbound-known.list | grep -v '^$') || true
    while IFS= read -r e; do par_run one "$e"; done < <(scripts/irtext.sh --list | grep -vxF -e "${excl:-//}")
fi
par_wait > "$tmp/list"
grep -v '^@@ ' "$tmp/list" || true
ok=$(par_count ok "$tmp/list")
skip=$(par_count skip "$tmp/list")
lskip=$(par_count lskip "$tmp/list")
fail=$(par_count fail "$tmp/list")
sed -n 's/^@@ between //p' "$tmp/list" > "$tmp/between"
[ -s "$tmp/between" ] && { echo "regionbound: between the two counts (entry, merged, IR, all copies):"; sed 's/^/  /' "$tmp/between"; }
echo "regionbound: $ok entries match ($(par_count merged "$tmp/list") with the copies of a default arm counted once, $(grep -c . "$tmp/between") between the two counts), skip=$skip (check rejects) + $lskip (lower rejects), fail=$fail"
# 一部の entry だけを指定した回は、一覧の残りの行を「対象でない」と読まないよう照合しない
if [ $# = 0 ]; then
    sed -n 's/^@@ tried //p' "$tmp/list" > "$tmp/tried"
    sed -n 's/^@@ omit //p' "$tmp/list" > "$tmp/omitted"
    # 自己検査: コンパイラが落ちた entry を、拒否と数えずに FAIL にすること（終了コード102で終わる偽のコンパイラを渡す）
    first=$(head -1 "$tmp/tried")
    printf '#!/bin/sh\necho "panic: a fake compiler" >&2\nexit 102\n' > "$tmp/fake"; chmod +x "$tmp/fake"
    STAGE2=$tmp/fake "$self" "$first" > "$tmp/self" 2>&1 && { echo "FAIL: selfcheck: a compiler that dies (exit 102) on $first is counted as a rejection"; fail=$((fail + 1)); }
    grep -q "FAIL: $first: .*(exit 102)" "$tmp/self" || { echo "FAIL: selfcheck: no FAIL line for $first: $(head -c 200 "$tmp/self")"; fail=$((fail + 1)); }
    # 自己検査: IR の境を1つ落とすと、default の複製を持つ例でも FAIL になること（判定が2つの数の範囲でも、少ない数を下回れば見える）。
    # 本物のコンパイラを呼び、出した IR から、関数の途中の region.enter を1行消す
    printf '#!/usr/bin/env bash\n"%s" "$@" || exit $?\no=; for a in "$@"; do [ "$p" = -o ] && o=$a; p=$a; done\n[ -z "$o" ] || { awk %s "$o" > "$o.d" && mv "$o.d" "$o"; }\n' "$STAGE2" \
        "'/^func /{inf=(\$2 !~ /^@rt\./); lab=0; n=0} /^b[0-9]+:/{lab=1; print; next} inf&&!done&&/region\.enter/&&!lab{n++; if(n==2){done=1; next}} {lab=0; print}'" > "$tmp/drop"; chmod +x "$tmp/drop"
    STAGE2=$tmp/drop "$self" examples/pg_transfer.sober > "$tmp/self2" 2>&1 && { echo "FAIL: selfcheck: dropping one region boundary of the IR of examples/pg_transfer.sober is not caught"; fail=$((fail + 1)); }
    grep -q "^FAIL: examples/pg_transfer.sober: core has" "$tmp/self2" || { echo "FAIL: selfcheck: no count mismatch for examples/pg_transfer.sober: $(head -c 200 "$tmp/self2")"; fail=$((fail + 1)); }
    omit_judge regionbound scripts/omit/regionbound.list "$tmp/tried" "$tmp/omitted" || fail=$((fail + 1))
fi
[ "$fail" = 0 ]
