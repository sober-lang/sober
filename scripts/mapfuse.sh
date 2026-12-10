#!/usr/bin/env bash
# mapfuse（mapの更新の引きの融合 — compiler/lower/mapfuse.sober・M16 ②）の検査: `c := m[k]; m[k] = <c の式>` の引きが1回であることを、
# examples/map_update.sober を最適化のバックエンドの経路の IR（--stop-after=inline --dump-ir — cfgclean / mapfuse の後）に下ろして関数ごとの
# rt.map_find の呼び出しの数で照合する。融合は観測に出ない最適化なので、出力の照合（obs / optdiff）では外れても鳴らない — 2026-10-04 の宛先構築
# レーンM5（格納点のコピーを引きの前に置いた）で黙って外れ、knucleotideの命令が41.7 → 57.5 Gに戻っていた退行への答え
#   scripts/mapfuse.sh
set -uo pipefail
cd "$(dirname "$0")/.."
S2=${STAGE2:-out/stage2/sober2}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
fail=0
E=examples/map_update.sober
"$S2" build "$E" --emit=elf --passes --stop-after=inline --dump-ir -o "$W/ir" > /dev/null 2>&1 || { echo "FAIL: dump-ir $E"; exit 1; }
# 関数 → 期待する map_find の呼び出しの数（updVal / updCat の 2 は今の限界と保守側の拒否 — examples/map_update.sober の注記）
for want in updStr:1 updInt:1 updVal:2 updCat:2; do
    fn=${want%%:*}; n=${want#*:}
    got=$(awk "/^func @main.$fn\\(/,/^}/" "$W/ir" | grep -c 'call @rt.map_find')
    if [ "$got" != "$n" ]; then
        echo "FAIL: $fn: $got map_find calls (want $n)"
        fail=$((fail + 1))
    fi
done
# 入口のブロックの引きと後のブロックの同じ鍵の引き（examples/map_cond_entry.sober）: 後の引きを入口の引きへ融合して 1 回・逆向き（入口の引きを後の引きへ）は
# 入口がほかのブロックに支配されないので不可 — 逆向きに付け替えると IR の検証器が落ちる（F-mapcond1）
E2=examples/map_cond_entry.sober
SOBER_VERIFY=each "$S2" build "$E2" --emit=elf --passes --stop-after=inline --dump-ir -o "$W/ir2" > /dev/null 2>&1 || { echo "FAIL: dump-ir $E2"; fail=$((fail + 1)); }
for want in setIfAbsent:1 addOrInit:1; do
    fn=${want%%:*}; n=${want#*:}
    got=$(awk "/^func @main.$fn\\(/,/^}/" "$W/ir2" | grep -c "call @rt.map_find")
    if [ "$got" != "$n" ]; then
        echo "FAIL: $fn: $got map_find calls (want $n)"
        fail=$((fail + 1))
    fi
done
echo "mapfuse: 4 update shapes in $E and 2 entry shapes in $E2 — map_find calls per function, fail=$fail"
[ "$fail" = 0 ]
