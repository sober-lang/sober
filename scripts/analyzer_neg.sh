#!/usr/bin/env bash
# analyzer の負例の照合: testdata/analyzer_neg/*.sober を主の `sober check` に掛け、標準エラー（指摘の行 — `(Analyzer)`）が
# 期待の <name>.err とバイト一致すること（判定 JSON は出ない・終了コード 1）。acquire / release の負例は pool_oracle.sh（Zig 版とも照合）。
# <name>.exit があれば build（analyzer を走らせない — 決定 E4-B）して実行し、終了コードと標準出力（<name>.out）を照合する
# （網羅していない error の switch は build が受理し、覆っていないラベルが来たら exit 101）。
# <name>.warn があれば警告の例（性能の lint — 受理は変えない）: 終了コード 0・判定 JSON が出て・標準エラーが <name>.warn とバイト一致。
# <name>.ok があれば受理の例（負例の対 — 誤報が無いこと）: 終了コード 0・判定 JSON が出て・標準エラーが空。
# <name>.build があれば build も拒否すること（健全性の規則 — freeze の U1〜U3〔language.md 17 節〕は build でも走る）: 終了コード 1・標準エラーが同じ <name>.err。
# buildの文がcheckと違う例（checkが別の規則で先に断る）は、buildの期待を <name>.berr に書く。<name>.buildok があればbuildは受理すること（checkだけの規則）。
#
#   scripts/analyzer_neg.sh
set -uo pipefail
cd "$(dirname "$0")/.."
SOBER=${SOBER:-./bin/sober}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
fail=0
n=0
for s in testdata/analyzer_neg/*.sober; do
    n=$((n + 1))
    "$SOBER" check "$s" > "$W/out" 2> "$W/err"
    ec=$?
    if [ -f "${s%.sober}.ok" ]; then
        [ "$ec" = 0 ] || { echo "FAIL $s: exit $ec (want 0 — an accepted example)"; head -3 "$W/err"; fail=1; }
        grep -q '"ok":true' "$W/out" || { echo "FAIL $s: no accepting verdict"; fail=1; }
        [ -s "$W/err" ] && { echo "FAIL $s: diagnostics on an accepted example:"; head -3 "$W/err"; fail=1; }
        continue
    fi
    if [ -f "${s%.sober}.warn" ]; then
        [ "$ec" = 0 ] || { echo "FAIL $s: exit $ec (want 0 — warnings do not reject)"; fail=1; }
        grep -q '"ok":true' "$W/out" || { echo "FAIL $s: no accepting verdict"; fail=1; }
        diff -q "$W/err" "${s%.sober}.warn" > /dev/null || { echo "FAIL $s:"; diff "$W/err" "${s%.sober}.warn" | head -5; fail=1; }
        continue
    fi
    [ "$ec" = 1 ] || { echo "FAIL $s: exit $ec (want 1)"; fail=1; }
    [ -s "$W/out" ] && { echo "FAIL $s: a verdict was printed"; fail=1; }
    diff -q "$W/err" "${s%.sober}.err" > /dev/null || { echo "FAIL $s:"; diff "$W/err" "${s%.sober}.err" | head -5; fail=1; }
    if [ -f "${s%.sober}.build" ]; then
        "$SOBER" build "$s" -o "$W/bin" > "$W/bout" 2> "$W/berr"
        bec=$?
        [ "$bec" = 1 ] || { echo "FAIL $s: build exit $bec (want 1 — soundness rule)"; fail=1; }
        want=${s%.sober}.err
        [ -f "${s%.sober}.berr" ] && want=${s%.sober}.berr
        diff -q "$W/berr" "$want" > /dev/null || { echo "FAIL $s: build diagnostics:"; diff "$W/berr" "$want" | head -5; fail=1; }
    fi
    if [ -f "${s%.sober}.buildok" ]; then
        "$SOBER" build "$s" -o "$W/bin" > /dev/null 2> "$W/berr" || { echo "FAIL $s: build rejected (want accepted — a rule of check only)"; head -3 "$W/berr"; fail=1; }
    fi
    if [ -f "${s%.sober}.exit" ]; then
        "$SOBER" build "$s" -o "$W/bin" > /dev/null 2>&1 || { echo "FAIL $s: build"; fail=1; continue; }
        "$W/bin" > "$W/run" 2> /dev/null
        rec=$?
        [ "$rec" = "$(cat "${s%.sober}.exit")" ] || { echo "FAIL $s: run exit $rec"; fail=1; }
        diff -q "$W/run" "${s%.sober}.out" > /dev/null || { echo "FAIL $s: run output"; fail=1; }
    fi
done
# ミュータント SOBER_FLOWCUT_MUT=1（局所の値の伝わりを、決まった回数で黙って打ち切る）では、鎖の負例の指摘が欠けること
for s in secret_neg_chain errors_loop_chain; do
    SOBER_FLOWCUT_MUT=1 "$SOBER" check "testdata/analyzer_neg/$s.sober" > /dev/null 2> "$W/err"
    if diff -q "$W/err" "testdata/analyzer_neg/$s.err" > /dev/null; then echo "FAIL $s: the mutant SOBER_FLOWCUT_MUT=1 kept every diagnostic (the check is weak)"; fail=1; fi
done
# ミュータント SOBER_DOMREAD_MUT=1（task.Readの本体とwhen: の、読むだけの規則を見ない）では、buildがその負例を通すこと
for s in domain_read_write domain_read_write_int domain_when_write domain_read_write_fn domain_read_write_clone domain_read_write_inner domain_read_write_ret; do
    SOBER_DOMREAD_MUT=1 "$SOBER" build "testdata/analyzer_neg/$s.sober" -o "$W/bin" > /dev/null 2>&1 ||
        { echo "FAIL $s: the mutant SOBER_DOMREAD_MUT=1 still rejects it (the case does not test the rule)"; fail=1; }
done
# ミュータント SOBER_TYFIND_MUT（型の中の探索。cut = 8レベルで打ち切る・数字 = その探索が「無い」と答える — src/compiler/desugar/tyfind.sober の番号）では、
# buildが負例を通すこと
for m in task_neg_deep_{capmut,retmut,dom,handle,scope,endpoint,chanhandle,chanmut}:cut field_read_deep:cut ret_deep_mut:cut task_neg_deep_capmut:4 task_neg_deep_retmut:6 task_neg_deep_dom:8 task_neg_deep_handle:5 \
    task_neg_deep_scope:5 task_neg_deep_endpoint:2 task_neg_deep_chanhandle:3 task_neg_deep_chanmut:4 task_neg_chan_mut:4; do
    SOBER_TYFIND_MUT=${m#*:} "$SOBER" build "testdata/analyzer_neg/${m%%:*}.sober" -o "$W/bin" > /dev/null 2>&1 ||
        { echo "FAIL ${m%%:*}: the mutant SOBER_TYFIND_MUT=${m#*:} still rejects it (the case does not test that search)"; fail=1; }
done
echo "analyzer_neg: $n files, fail=$fail"
exit $fail
