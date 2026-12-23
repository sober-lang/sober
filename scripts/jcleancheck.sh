#!/usr/bin/env bash
# jcleancheck（JSONのエスケープの要らない区間の核rt.jcleanの検査 — SIMD の核 フェーズ2・report-1165）: testdata/jcleanを最適化のバックエンド（--passes —
# x86の手書きの本体xJCleanBody）と最適化なし（--no-opt — rt.jcleanのIRの本体 = 参照の意味）でビルドして走らせ、失敗が0で2つの出力が一致すること。
# 続けてミューテーションの自己検査: 開発用 --rt-mutant=25（'\' の判定を省く）・26（n ≥ 16の端数の重ねた読みを省く）・27（8〜15バイトの後ろのワードの位置をp + kに）で
# ビルドした本体を検査が捕まえること。
# 組み込みjcopy（rt.jcopy — 写しながら探す）: std/internal/jsonwのTestJCopy / TestJCopyEdges（写したdstのバイト・atの前後・返す位置を1バイトずつの参照と照合 —
# テストのビルドは最適化のバックエンドなので手書きの本体xJCopyBodyを通る）が通ること・開発用 SOBER_TEST_RT_MUTANT=252（'\' の判定を省く）を捕まえること
#   scripts/jcleancheck.sh
set -uo pipefail
cd "$(dirname "$0")/.."
S2=${STAGE2:-out/stage2/sober2}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
export SOBER_WORKERS=1
fail=0
for v in opt noopt m25 m26 m27; do
    f="--passes"
    [ $v = noopt ] && f="--no-opt"
    [ ${v:0:1} = m ] && f="--passes --rt-mutant=${v:1}"
    "$S2" build testdata/jclean/main.sober --emit=elf $f -o "$W/$v" > /dev/null || { echo "jcleancheck: FAIL build ($v)"; exit 1; }
    chmod +x "$W/$v"
    timeout -s KILL 120 "$W/$v" > "$W/$v.out" 2>&1
    echo $? > "$W/$v.rc"
done
[ "$(cat "$W/opt.rc")" = 0 ] && [ "$(tail -n 2 "$W/opt.out" | head -n 1)" = 0 ] || { echo "FAIL: failing cases (--passes)"; grep -a FAIL "$W/opt.out" | head -5; fail=$((fail + 1)); }
cmp -s "$W/opt.out" "$W/noopt.out" || { echo "FAIL: --passes and --no-opt differ (hand-written body ≢ IR body)"; fail=$((fail + 1)); }
for m in m25 m26 m27; do
    [ "$(cat "$W/$m.rc")" != 0 ] || { echo "FAIL: mutant $m was not caught"; fail=$((fail + 1)); }
done
"$S2" test --fresh --run TestJCopy std/internal/jsonw > "$W/jc.out" 2>&1 || { echo "FAIL: TestJCopy (std/internal/jsonw)"; head -5 "$W/jc.out"; fail=$((fail + 1)); }
SOBER_TEST_RT_MUTANT=252 "$S2" test --fresh --run TestJCopy std/internal/jsonw > /dev/null 2>&1 && { echo "FAIL: mutant 252 (rt.jcopy without the '\\' check) was not caught by TestJCopy"; fail=$((fail + 1)); }
echo "jcleancheck: $(tail -n 3 "$W/opt.out" | head -n 1) cases × {--passes, --no-opt} — hand-written body ≡ IR body (checksum $(tail -n 1 "$W/opt.out")); mutants 25 / 26 / 27 caught; rt.jcopy: TestJCopy, mutant 252 caught, fail=$fail"
[ $fail = 0 ]
