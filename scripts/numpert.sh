#!/usr/bin/env bash
# 番号の摂動の検査（インクリ + 並列の波 段階2 — report-1188案T / report-1189）: 関数の機械語が発見順の番号（panicの点・spawnの点・
# ワーカーの表）に依らないこと。番号は札つきの定数（lowerのiconstTag — OpConstのフィールドb）とOpFsAddr / 罠の表のdisp32で運び、x86が後埋め
# （種類3 / 4 / 5）にする。判定 = `SOBER_NUMNOPATCH=1`（番号の後埋めを書かない — フィールドは0）で下駄 `SOBER_NUMOFF` = 0 / 1 / 1000のELFが
# バイト一致。割れたら = 後埋めを通らない出し口があるか、番号の値で形が変わるパスがある（GVN の併合 — report-1188 0. の 3 で実発）。
# 割れたentryはsymsで関数を特定する（下駄0とKの最初の食い違いの関数）。
# 母集団: 自己 build（compiler/ + std/ の木）+ bench の題材 + examples（既定は 4 本に 1 本 — 並びの添字 mod 4 = 0・`--every` で全数 — 約 10 分）
# ミュータント3つ（検査が特定すること）: m1 = spawnの札を落とす（par.soberのCT_SITE → 0）・m2 = 並列の移し（呼び出しの引数の組み立て — 札つきの定数の主な出し口）の後埋めを落とす（xParallelMoveのxTagAt）・
# m3 = GVNの鍵から札（フィールドb）を落とす — ミュータントのコンパイラは木をstage2でbuildして作り、探りの列（下のPROBE）で回す。ミュータントが探りをビルドできない
# （段階6 R1の規則順の付け直しが札の無い点の定数をInvariantBrokenで止める — m1はこちらで捕まる）のも検出に数える
# 使い方: scripts/numpert.sh [--every] [--no-mutants]
set -uo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
every=0
mutants=1
for a in "$@"; do
    case "$a" in
        --every) every=1 ;;
        --no-mutants) mutants=0 ;;
        *) echo "numpert: unknown argument $a" >&2; exit 2 ;;
    esac
done
scripts/stage2.sh --quiet || exit 1
S2=$ROOT/out/stage2/sober2
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/tree"
cp -r src/compiler/. "$W/tree/"
cp -r src/std "$W/tree/std"
export SOBER_BUILD_CACHE=0   # 変異のコンパイラが、基のコンパイラの建てた物をキャッシュから返さないように（直に回す時も）
entries=()
k=0
for f in $(ls examples/*.sober | grep -v '_neg'); do
    if [ "$every" = 1 ] || [ $((k % 4)) = 0 ]; then entries+=("$f"); fi
    k=$((k + 1))
done
for f in bench/*/main.sober; do entries+=("$f"); done
# 探り（ミュータントの検出用 — report-1188の摂動で番号の形が出た例 + spawnの多い例）
PROBE=(examples/opt_promote.sober examples/switch_nil.sober examples/task_map.sober examples/tour_07_parallel.sober examples/task_budget.sober bench/httparena/main.sober)
# 特定: 下駄0とKのELFの関数ごとの最初の食い違い
name_fn() { # $1 = cwd $2 = src $3 = コンパイラ $4 = K
    local d=${PAR_W:-$W}
    (cd "$1" && SOBER_NUMNOPATCH=1 "$3" build "$2" --emit=syms -o "$d/s0" > /dev/null 2>&1) || return
    node -e '
const fs = require("fs");
const [e0, e1, s0] = process.argv.slice(1);
const A = fs.readFileSync(e0), B = fs.readFileSync(e1);
const s = fs.readFileSync(s0, "utf8").trim().split("\n").map(l => { const [h, ...n] = l.split(" "); return { a: parseInt(h, 16) - 0x400000, n: n.join(" ") }; }).sort((x, y) => x.a - y.a);
let p = 0; while (p < A.length && p < B.length && A[p] === B[p]) p++;
let f = "?"; for (const x of s) if (x.a <= p) f = x.n;
console.log(f + " +" + p);' "$d/e0" "$d/e$4" "$d/s0"
}
# one <cwd> <src> <名前> <コンパイラ> — 0 = 一致・1 = 割れた・2 = 受理しない・3 = コンパイラが落ちた
one() {
    local K d=${PAR_W:-$W} ec=0
    for K in 0 1 1000; do
        (cd "$1" && SOBER_NUMNOPATCH=1 SOBER_NUMOFF=$K SOBER_WORKERS=4 "$4" build "$2" --emit=elf --passes -o "$d/e$K") > "$d/err" 2>&1 || ec=$?
        [ $ec = 0 ] || { died $ec "$3" "build (SOBER_NUMOFF=$K)" "$d/err" && return 3; return 2; }
    done
    for K in 1 1000; do
        if ! cmp -s "$d/e0" "$d/e$K"; then
            echo "  $3: NUMOFF=$K ≢ 0 at $(name_fn "$1" "$2" "$4" "$K")"
            return 1
        fi
    done
    return 0
}
# entry・自己 build・ミュータントはどれも独立（作業のファイルは $PAR_W の中）— gatelib の par_run で $JOBS 本ずつ並べる。各仕事は失敗の行と
# 結果の1行（@@ ok / @@ fail / @@ skip = 受理しない entry / @@ mok / @@ mfail = ミュータント）を吐き、par_wait が積んだ順に並べる（出力の順は直列と同じ）
source scripts/gatelib.sh
ent() {
    one . "$1" "$1" "$S2"
    case $? in
        0) echo "@@ ok" ;;
        1) echo "FAIL: $1 — the machine code depends on the numbers"; echo "@@ fail" ;;
        3) echo "@@ fail" ;;
        *) echo "@@ skip" ;;
    esac
}
selfjob() {
    one "$W/tree" app src/compiler/app "$S2"
    case $? in
        0) echo "@@ ok" ;;
        1) echo "FAIL: self build — the machine code depends on the numbers"; echo "@@ fail" ;;
        *) echo "FAIL: self build did not build: $(head -c 200 "$PAR_W/err")"; echo "@@ fail" ;;
    esac
}
n=0
fail=0
nm=0
par_init "$W"
par_run selfjob   # 一番長い自己 build を先に始める
for e in "${entries[@]}"; do par_run ent "$e"; done
if [ "$mutants" = 1 ]; then
    # mutant <名前> <ファイル> <sedの式> <grepの形> — ミュータントのコンパイラでPROBE（+ 自己）を回して1本でも割れれば捕まえた
    mutant() {
        local name=$1 file=$2 expr=$3 pat=$4 caught=0 p d=$PAR_W
        mkdir -p "$d/mt"; cp -r "$W/tree/." "$d/mt/"
        grep -q -- "$pat" "$d/mt/$file" || { echo "FAIL: mutant $name: the form was not found in $file"; echo "@@ mfail"; return; }
        sed -i -- "$expr" "$d/mt/$file"
        cmp -s "$W/tree/$file" "$d/mt/$file" && { echo "FAIL: mutant $name: the edit did not apply to $file"; echo "@@ mfail"; return; }
        (cd "$d/mt" && "$S2" build app --emit=elf --passes -o "$d/mc" > "$d/mlog" 2>&1) || { echo "FAIL: mutant $name build: $(head -c 200 "$d/mlog")"; echo "@@ mfail"; return; }
        chmod +x "$d/mc"
        for p in "${PROBE[@]}"; do
            one . "$p" "$p" "$d/mc" > "$d/mout"
            r=$?
            if [ $r = 1 ]; then caught=1; echo "  mutant $name caught by $(cat "$d/mout" | sed 's/^  //')"; break; fi
            # 探りは基のコンパイラでビルドできる — ミュータントがビルドできないのも検出（段階6 R1の規則順の付け直し〔ruleord.soberのroPoints〕が札の無い点の定数をInvariantBrokenで止める）
            if [ $r = 2 ] || [ $r = 3 ]; then caught=1; echo "  mutant $name caught by $p: build failed — $(grep -m1 . "$d/err" | head -c 160)"; break; fi
        done
        if [ $caught = 0 ]; then
            one "$W/tree" app src/compiler/app "$d/mc" > "$d/mout"
            [ $? = 1 ] && { caught=1; echo "  mutant $name caught by $(cat "$d/mout" | sed 's/^  //')"; }
        fi
        if [ $caught = 1 ]; then echo "@@ mok"; else echo "FAIL: mutant $name was not caught"; echo "@@ mfail"; fi
    }
    par_run mutant m1-site-tag lower/par.sober 's/(siteIn + st.numOff) \* 4, CT_SITE)/(siteIn + st.numOff) * 4, 0)/; s/(if give { 1 } else { 0 }), CT_SITE)/(if give { 1 } else { 0 }), 0)/' 'CT_SITE)'
    par_run mutant m2-move-fixup lower/x86.sober 's/^                xTagAt(mut e, mv, xMoveImm(mut c, e.mvD\[ready\], e.constV\[mv\], e.opt && e.tg\[mv\] == 2))$/                _ = xMoveImm(mut c, e.mvD[ready], e.constV[mv], e.opt \&\& e.tg[mv] == 2)/' 'xTagAt(mut e, mv, xMoveImm('
    par_run mutant m3-gvn-tag lower/gvn.sober 's/^            mut b := irInsB(mut st, ins)$/            mut b := if op == OpConst { 0 } else { irInsB(mut st, ins) }/' '^            mut b := irInsB(mut st, ins)$'
fi
par_wait > "$W/list"
grep -v '^@@ ' "$W/list" || true
n=$(( $(par_count ok "$W/list") + $(par_count fail "$W/list") ))
nm=$(( $(par_count mok "$W/list") + $(par_count mfail "$W/list") ))
fail=$(( $(par_count fail "$W/list") + $(par_count mfail "$W/list") ))
echo "numpert: $n entries × NUMOFF {0, 1, 1000} (number fixups unwritten) — ELF identical, $nm mutants, fail=$fail"
[ "$fail" = 0 ]
