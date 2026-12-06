#!/usr/bin/env bash
# buildcwd: 同じ入力の build は、実行したディレクトリに依らない。
#   空のディレクトリ・大きさだけの .sober（truncate — 200 MiB と 300 MiB）を置いたディレクトリの3か所で、同じ入力を build し、
#   ① どれも成功する ② 出力がバイト一致する ③ 経路の行（SOBER_BUILD_ROUTE=1 が stderr に出す経路と予算の1行）が一致する
#   ③ が要るのは、小さい入力では経路が変わっても出力が同じになるため（経路をディレクトリの中身で決める誤りは ③ だけが捕まえる）
#   根の天井はSOBER_BUDGET_MB=8192で固定する（既定の天井は入口のRSSで数KB揺れ、予算の値が実行ごとに変わる）
#   scripts/buildcwd.sh
set -uo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
S2=${STAGE2:-$ROOT/out/stage2/sober2}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/empty" "$W/d200" "$W/d300" "$W/cache"
truncate -s 200M "$W/d200/pad.sober"
truncate -s 300M "$W/d300/pad.sober"
fail=0
for d in empty d200 d300; do
    if ! (cd "$W/$d" && SOBER_BUILD_ROUTE=1 SOBER_BUDGET_MB=8192 SOBER_CACHE="$W/cache" timeout 120 "$S2" build "$ROOT/examples/hello.sober" -o "$W/$d.bin" 2> "$W/$d.err"); then
        echo "FAIL: build in $d"; head -5 "$W/$d.err"; fail=$((fail + 1)); continue
    fi
    grep '^sober: build route' "$W/$d.err" > "$W/$d.route" || { echo "FAIL: no route line in $d"; fail=$((fail + 1)); }
done
for d in d200 d300; do
    cmp -s "$W/empty.bin" "$W/$d.bin" || { echo "FAIL: output in $d differs from empty"; fail=$((fail + 1)); }
    cmp -s "$W/empty.route" "$W/$d.route" || { echo "FAIL: route in $d: $(cat "$W/$d.route") (empty: $(cat "$W/empty.route"))"; fail=$((fail + 1)); }
done
echo "buildcwd: 3 dirs, route $(cat "$W/empty.route" 2>/dev/null), fail=$fail"
[ $fail = 0 ]
