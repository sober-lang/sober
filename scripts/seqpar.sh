#!/usr/bin/env bash
# seq ≡ parの照合（段階6 P3a-2c — language.md 11 節「並列化はリファクタリング」の最初の検査）: scripts/seqpar.listの対ごとに、
# 逐次版（既定の経路）と並列の例（3経路 — --passes + SOBER_VERIFY=each・既定・--no-opt）をビルドして実行し、stdoutと終了コードが全部一致すること。
# 即時形（P3a）では並列の例は 1 つのスケジュール（子は Spawn の時点で走る）なので、ここで立つのは「par の書き換えの等価」と「最適化の観測一致」まで
# P4-1 / P4-4: 並列の例はワーカー数の列（SEQPAR_WORKERS — 既定 "1 2 4 8"）ごとに SOBER_WORKERS を付けて走らせる（2 以上 = M:N の本物の並列）
set -uo pipefail
cd "$(dirname "$0")/.."
S2=${STAGE2:-out/stage2/sober2}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
fail=0
n=0
WS=${SEQPAR_WORKERS:-1 2 4 8}
# 実行ファイルはビルドするたびに別の名前（カーネル6.18ではM:Nの実行の直後に同じパスへ書くとETXTBSY — report-660）
nb=0
run() {   # run <entry> <mode> <out> [workers]
    local e=$1 m=$2 o=$3 w=${4:-1} ec=0
    nb=$((nb + 1))
    local b=$W/bin.$nb
    case $m in
        passes) SOBER_VERIFY=each "$S2" build "$e" --emit=elf --passes -o "$b" ;;
        plain) "$S2" build "$e" --emit=elf -o "$b" ;;
        noopt) "$S2" build "$e" --emit=elf --no-opt -o "$b" ;;
    esac || { echo "FAIL: build $e ($m)"; return 1; }
    chmod +x "$b"
    SOBER_WORKERS=$w "$b" > "$o" 2> /dev/null || ec=$?
    # 実行できなかった（126 / 127 — ビルドした物がELFでない等）は失敗（両側の失敗が一致して素通りしないように）
    if [ "$ec" = 126 ] || [ "$ec" = 127 ]; then echo "FAIL: could not run $e ($m)"; return 1; fi
    echo "exit=$ec" >> "$o"
}
while read -r par seq; do
    case "$par" in ''|'#'*) continue ;; esac
    n=$((n + 1))
    run "$seq" plain "$W/seq.out" || { fail=$((fail + 1)); continue; }
    for w in $WS; do
        for m in passes plain noopt; do
            run "$par" $m "$W/task.out" "$w" || { fail=$((fail + 1)); continue; }
            if ! cmp -s "$W/seq.out" "$W/task.out"; then
                echo "FAIL: $par ($m, SOBER_WORKERS=$w) differs from $seq"
                diff "$W/seq.out" "$W/task.out" | head -6
                fail=$((fail + 1))
            fi
        done
    done
done < scripts/seqpar.list
# lazywake（ワーカーを必要な数だけ遅れて起こす — language.md 11節「ワーカーの起動」）: SOBER_PAR_STATSの #par root の up（起きたワーカーの数）・
# grow_try（起こす操作を試みた数）・grow_fail（失敗の数）を読む。W = LZ_W（既定8）
#   子を1本だけ作る → up = 2・grow_try = 1（全部を起こさない）
#   重い本体の子を64本 → up = W（必要なら全部が起きる）
#   ミュータント209（番号2のワーカーのcloneの失敗の注入）→ 値は同じで up = 2・grow_try = 2・grow_fail = 1（落とさず、起きている数のまま続ける・以後は起こさない）
#   検査の自己検査: 207（起こさない）・208（最初のspawnで全部）・210（失敗の後に下げない）がそれぞれ上のどれかで赤になること
LZ_W=${LZ_W:-8}
lzfield() { tr ' ' '\n' < "$1" | sed -n "s/^$2=//p"; }
lzrun() {   # lzrun <例> <名前> [ビルドのオプション…] → $W/lz.<名前>.{out,err}
    local e=$1 nm=$2; shift 2
    "$S2" build testdata/lazywake/$e.sober --emit=elf "$@" -o "$W/lz.$nm" > /dev/null 2>&1 || { echo "FAIL: lazywake build $e $*"; return 1; }
    SOBER_WORKERS=$LZ_W SOBER_PAR_STATS=1 "$W/lz.$nm" > "$W/lz.$nm.out" 2> "$W/lz.$nm.err"
}
lzcheck() {   # lzcheck <名前> <期待の値の行> <up> <grow_try> <grow_fail>（"-" は見ない）→ 0 = 期待どおり
    local nm=$1 v=$2 up gt gf
    [ "$(cat "$W/lz.$nm.out")" = "$v" ] || return 1
    up=$(lzfield "$W/lz.$nm.err" up); gt=$(lzfield "$W/lz.$nm.err" grow_try); gf=$(lzfield "$W/lz.$nm.err" grow_fail)
    [ "$3" = - ] || [ "$up" = "$3" ] || return 1
    [ "$4" = - ] || [ "$gt" = "$4" ] || return 1
    [ "$5" = - ] || [ "$gf" = "$5" ] || return 1
}
lzfail=0
lzrun one one && lzcheck one 42 2 1 0 || { echo "FAIL: lazywake one (1 child): $(grep '^#par root' "$W/lz.one.err")"; lzfail=1; }
lzrun many many && lzcheck many 189 "$LZ_W" - 0 || { echo "FAIL: lazywake many (64 children): $(grep '^#par root' "$W/lz.many.err")"; lzfail=1; }
lzrun many m209 --rt-mutant=209 && lzcheck m209 189 2 2 1 || { echo "FAIL: lazywake injected clone failure (mutant 209): $(grep '^#par root' "$W/lz.m209.err")"; lzfail=1; }
lzrun one m207o --rt-mutant=207; lzrun many m207 --rt-mutant=207
if lzcheck m207o 42 2 1 0 && lzcheck m207 189 "$LZ_W" - 0; then echo "FAIL: lazywake mutant 207 (never wake) not detected"; lzfail=1; fi
lzrun one m208 --rt-mutant=208
if lzcheck m208 42 2 1 0; then echo "FAIL: lazywake mutant 208 (wake all at the first spawn) not detected"; lzfail=1; fi
lzrun many m210 --rt-mutant=210
if lzcheck m210 189 2 2 1; then echo "FAIL: lazywake mutant 210 (no lowering after a failure) not detected"; lzfail=1; fi
[ $lzfail = 0 ] && echo "seqpar: lazywake ok (W$LZ_W: 1 child up=2 · 64 children up=$LZ_W · injected failure up=2 · mutants 207 208 210 detected)"
fail=$((fail + lzfail))
echo "seqpar: $n pairs, fail=$fail"
[ $fail = 0 ]
