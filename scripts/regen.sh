#!/usr/bin/env bash
# regen.sh: IR / コア / ASTを変えるコミットのゴールデン5種（astjson・checkverdict・corejson・irtext・lltext）+ stdリファレンス（stdref — docs/std/）+ outline・effectsdump（エフェクトの集計 — 自己の集計はcompilerの関数の数で動く）・cutstat（検査点の間引きの表 — ループの本体のIRの命令数で動く）・secretdump（秘密の値の流れの表）のゴールデンを並列に作り直す（足回りのタスク）。
# irtext・lltextは表（全文は out/gold/ — docs/golden.md）。
#   scripts/regen.sh            10 種を同時に（各スクリプトの中も entry ごとに並列 — JOBS は nproc / 4・最低 4）
# 規律は今までどおり: regenはgates緑の木 / 意図した差だけを確認してから（ゴールデンregenはgates緑からだけ）。差は git diff で見る
# 作り直さないゴールデン: testdata/semdump/sem.txt（秘密の値の流れとエフェクトの表の意味の形）は、ここでも列車の取り直しでも作り直さない。
#   変わったら、作者が差の意味をコミットメッセージで説明して、自分で scripts/semdump.sh --regen で作り直す
# ゴールデンの並びを呼び手のロケールに依らせない
export LC_ALL=C.UTF-8
set -uo pipefail
cd "$(dirname "$0")/.."
source scripts/stagelib.sh
runlock scripts/regen.sh "$@"
scripts/stage2.sh --quiet > /dev/null || exit 1
export SOBER_STAGE2_CHECKED=1
# HTTPのDateの時計を固定（gates.shと同じ値）
export SOBER_DATE_SEC=${SOBER_DATE_SEC:-784111777}
J=$(( $(nproc) / 4 ))
[ "$J" -ge 4 ] || J=4
export JOBS=${JOBS:-$J}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
t0=$(date +%s)
for g in astjson checkverdict corejson irtext lltext stdref outline effectsdump cutstat secretdump; do
    ( s=$(date +%s); scripts/$g.sh --regen > "$W/$g.log" 2>&1; echo "$? $(( $(date +%s) - s ))" > "$W/$g.res" ) &
done
wait
fail=0
for g in astjson checkverdict corejson irtext lltext stdref outline effectsdump cutstat secretdump; do
    read -r ec secs < "$W/$g.res"
    echo "regen: $g ec=$ec ${secs}s — $(tail -n 1 "$W/$g.log")"
    [ "$ec" = 0 ] || { fail=1; cat "$W/$g.log"; }
done
# panicの位置（stdの行）を含む例の .stderr（panicmsg のゴールデン）: 既にあるものだけを作り直す
s=$(date +%s); scripts/panicmsg.sh --regen-existing > "$W/panicmsg.log" 2>&1; ec=$?
echo "regen: panicmsg ec=$ec $(( $(date +%s) - s ))s — $(tail -n 1 "$W/panicmsg.log")"
[ "$ec" = 0 ] || { fail=1; cat "$W/panicmsg.log"; }
echo "regen: wall $(( $(date +%s) - t0 ))s (JOBS=$JOBS), fail=$fail"
# 差分の量（宣言なき軸のしきい値 — report-1283: 動いたゴールデンの本数とバイトをコミットの前に目に入れる）としきい値の照合（scripts/axes.sh --warn — 越えたらWARNの行）
echo "regen: golden changes — $(git -c core.quotepath=off status --porcelain -- testdata docs/std examples | wc -l) files ($(git diff --shortstat -- testdata docs/std | sed 's/^ *//')); untracked $(git ls-files --others --exclude-standard -- testdata docs/std | xargs -r stat -c %s | awk '{ t += $1 } END { printf "%.1f MB", t / 1e6 }')"
scripts/axes.sh --warn | grep -E '^(WARN|axes:)'
[ "$fail" = 0 ]
