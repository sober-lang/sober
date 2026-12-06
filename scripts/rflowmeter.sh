#!/usr/bin/env bash
# rflowmeter（C1のゴミ計の検査 — language.mdの「戻り値へ流れる関数のregionの省略」・lower/rflow.soberのrfMeter）: SOBER_RFLOW_METER=1で
# コンパイラ自身をビルドする（C1に掛かる関数を書き換えずに残し、出口で「自分の深度に積んだバイト − 出口のrelocateがコピーしたバイト」が正なら
# 関数の名前とバイト数を stderr に出して exit 99）。そのコンパイラで
#   ① 自分自身（compiler/app）を build する
#   ② bench/httparena/main.soberをbuildする（stdの広い面 — http・tls・json・utf8のimportの推移的な依存をloader・lowerが通る。
#      自己buildだけでは素通りした穴がある — 宛先構築のマークが実引数の位置の呼び出しに立ち、C1で消えたenterの外へ一時が残る形）
#   ③ stage2 が SOBER_RFLOW_METER=1 で build した testdata/rflowmeter/*.sober を走らせる（C1 に掛かる関数の中の、捨てる一時の確保の形 — 比較の被演算子の呼び出しなど）
# のどれも exit 0 であること。出力の照合はしない（判定はゴミ計の鳴りだけ）
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
# 判定されるのはビルドする側（stage2）のマークとC1 — RFLOWMETER_S2は負例を検証する試験のオプション（旧のstage2で鳴ること）
S2=${RFLOWMETER_S2:-$ROOT/out/stage2/sober2}
[ -x "$S2" ] || { echo "rflowmeter: $S2 not found"; exit 1; }
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/root"
cp -r "$ROOT/src/compiler/." "$W/root/"
cp -r "$ROOT/src/std" "$W/root/std"
if ! (cd "$W/root" && SOBER_RFLOW_METER=1 "$S2" build app --emit=elf --passes -o "$W/meter" > "$W/build.log" 2>&1); then
    cat "$W/build.log"
    echo "rflowmeter: FAIL building the metered compiler"
    exit 1
fi
chmod +x "$W/meter"
fail=0
(cd "$W/root" && SOBER_WORKERS=1 "$W/meter" build app --emit=elf --passes -o "$W/self" > "$W/self.log" 2>&1)
ec=$?
if [ $ec != 0 ]; then
    echo "FAIL: self build exit $ec: $(grep 'rflow meter' "$W/self.log" | head -3)"
    fail=1
fi
(cd "$ROOT" && SOBER_WORKERS=1 "$W/meter" build bench/httparena/main.sober --emit=elf --passes -o "$W/srv" > "$W/srv.log" 2>&1)
ec=$?
if [ $ec != 0 ]; then
    echo "FAIL: bench/httparena build exit $ec: $(grep 'rflow meter' "$W/srv.log" | head -3)"
    fail=1
fi
# ③ stage2 がゴミ計つきで build した小さい題材（testdata/rflowmeter/ — C1 に掛かる関数の中の、捨てる一時の確保の形）を走らせて exit 0
for src in "$ROOT"/testdata/rflowmeter/*.sober; do
    nm=$(basename "$src" .sober)
    if ! (cd "$ROOT" && SOBER_RFLOW_METER=1 "$S2" build "$src" --emit=elf --passes -o "$W/t-$nm" > "$W/t-$nm.log" 2>&1); then
        echo "FAIL: build testdata/rflowmeter/$nm.sober: $(tail -c 300 "$W/t-$nm.log")"; fail=1; continue
    fi
    SOBER_WORKERS=1 "$W/t-$nm" > "$W/t-$nm.out" 2>&1
    ec=$?
    if [ $ec != 0 ]; then
        echo "FAIL: testdata/rflowmeter/$nm.sober exit $ec: $(grep "rflow meter" "$W/t-$nm.out" | head -3)"; fail=1
    fi
done
echo "rflowmeter: metered compiler builds itself and bench/httparena · testdata/rflowmeter — fail=$fail"
exit $fail
