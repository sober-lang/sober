#!/usr/bin/env bash
# Lean の実行ファイル（sober-check・sober-gen・sober-extract）を、作業木の lean/ のソースに合わせてそろえる（stage2.sh と同じ役 — 使う前に必ず通す）。
#   鍵 = lean/ の追跡のファイル全部（lakefile・lake-manifest・lean-toolchain を含む）の blob の名前の並び + lake の版
#   置き場 = gitの共通ディレクトリの leanbin/<鍵>/（全部の作業木で共有）。木の lean/.lake/build/bin/ へ写し、隣の .leankey に鍵を書く
#   流れ: 木の .leankey が鍵と同じ → 何もしない・置き場に鍵がある → 写す・無ければ鍵つき（同時に1本）で対象を名前で指定して建て、置き場へ写す
#   lean/ に追跡されていないファイルか未コミットの変更があれば、鍵が中身を表さないので、その木で建てて置き場には書かない（.leankey = local）
#   掃除: 写す・建てるたびに、使った鍵のディレクトリの mtime を更新する。その後、置き場の排他ロックが取れたら、LEANBIN_DAYS（既定7）日使っていない鍵を消し、
#   合計が LEANBIN_CAP_MB（既定 6144）を越えていれば古い順に消す（いま使った鍵は残す）。写す側は共有ロックの下で確かめて写すので、写している鍵は消えない
#   Lean の環境（lean/.lake/build/lib/lean — sober-extract が実行の時に Extract と FeatherweightSober の .olean を読む・約530 MB）は、作業木に写さず置き場の鍵の lib/ に1組置く。
#   作業木の lib が新しい（lake build --no-build Extract が通る）ときだけ置き場へ写す。--leanpath = 使う道（作業木の lib が新しければそれ・無ければ置き場の lib）を出す
#   scripts/leanbin.sh [--check|--key|--leanpath]   --check = 写しも建てもせず、そろっていれば0・そろっていなければ理由を出して1・--key = 鍵だけを出す
set -uo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
BIN=$ROOT/lean/.lake/build/bin
EXES=(sober-check sober-gen sober-extract)
check=0; [ "${1:-}" = --check ] && check=1
lakev=$(cd lean && lake --version 2> /dev/null | head -1)
dirty=$( { git status --porcelain --untracked-files=all -- lean ':!lean/.lake' 2> /dev/null; } | head -1)
key=$( { git ls-files -s -- lean ':!lean/.lake' 2> /dev/null; echo "$lakev"; } | sha256sum | cut -c1-24)
[ -n "$dirty" ] && key=local
[ "${1:-}" = --key ] && { echo "$key"; exit 0; }   # --key = 鍵だけを出す（gateenv の試し）
have=$(cat "$BIN/.leankey" 2> /dev/null || true)
STORE=$(git rev-parse --path-format=absolute --git-common-dir 2> /dev/null)/leanbin
TLIB=$ROOT/lean/.lake/build/lib/lean
libok() { [ -f "$TLIB/Extract.olean" ] && (cd "$ROOT/lean" && lake build --no-build Extract > /dev/null 2>&1); }
if [ "${1:-}" = --leanpath ]; then
    if libok; then echo "$TLIB"; exit 0; fi
    [ "$key" != local ] && [ -f "$STORE/$key/lib/lean/Extract.olean" ] && { echo "$STORE/$key/lib/lean"; exit 0; }
    echo "leanbin: no Lean environment for sober-extract: lean/.lake/build/lib/lean is missing or stale, and the shared store has no lib for key $key (cd lean && lake build Extract, or run scripts/leanbin.sh in a tree that built it)" >&2
    exit 1
fi
# 置き場の鍵に lib が無く、作業木の lib が新しければ写す（tmp + rename）
storelib() {
    [ "$key" != local ] && [ -d "$STORE/$key" ] && [ ! -f "$STORE/$key/lib/lean/Extract.olean" ] && libok || return 0
    rm -rf "${STORE:?}/$key/lib.tmp.$"; mkdir -p "$STORE/$key/lib.tmp.$"
    cp -a "$TLIB" "$STORE/$key/lib.tmp.$/lean" && mv -T "$STORE/$key/lib.tmp.$" "$STORE/$key/lib" 2> /dev/null
    rm -rf "${STORE:?}/$key/lib.tmp.$"
    echo "leanbin: stored the Lean environment (lib/lean) for key $key"
}
allbin() { local e; for e in "${EXES[@]}"; do [ -x "$BIN/$e" ] || return 1; done; }
if [ "$key" != local ] && [ "$have" = "$key" ] && allbin; then storelib; exit 0; fi
if [ "$check" = 1 ]; then
    if [ "$key" = local ]; then
        # 未コミットの変更がある木: lake の記録（入力のハッシュ）で見る
        ( cd lean && lake build --no-build "${EXES[@]}" > /dev/null 2>&1 ) && allbin && exit 0
        echo "leanbin: the Lean tools in lean/.lake/build/bin do not match the uncommitted lean/ sources — run: scripts/leanbin.sh"; exit 1
    fi
    echo "leanbin: the Lean tools in lean/.lake/build/bin are not built from this tree's lean/ sources (key $key, have ${have:-none}) — run: scripts/leanbin.sh"; exit 1
fi
mkdir -p "$STORE" "$BIN"
exec 9> "$STORE/build.lock"
exec 8> "$STORE/prune.lock"
# 掃除（排他ロックが取れた時だけ — 取れなければ、ほかの木が写しているので次の回に回す）
prune() {
    flock -x -n 8 || return 0
    local d days=${LEANBIN_DAYS:-7} cap=${LEANBIN_CAP_MB:-6144} sum
    for d in $(find "$STORE" -mindepth 1 -maxdepth 1 -type d ! -name '*.tmp.*' ! -name "$key" -mtime +"$((days - 1))" -printf '%f\n'); do
        rm -rf "${STORE:?}/$d" && echo "leanbin: removed key $d (unused for $days days)"
    done
    sum=$(du -sm "$STORE" | cut -f1)
    for d in $(find "$STORE" -mindepth 1 -maxdepth 1 -type d ! -name '*.tmp.*' ! -name "$key" -printf '%T@ %f\n' | sort -n | cut -d' ' -f2); do
        [ "$sum" -gt "$cap" ] || break
        rm -rf "${STORE:?}/$d" && echo "leanbin: removed key $d (store over $cap MB)"
        sum=$(du -sm "$STORE" | cut -f1)
    done
    flock -u 8
}
flock -s 8
if [ "$key" != local ] && [ -x "$STORE/$key/sober-check" ] && [ -x "$STORE/$key/sober-gen" ] && [ -x "$STORE/$key/sober-extract" ]; then
    for e in "${EXES[@]}"; do cp -f "$STORE/$key/$e" "$BIN/$e.tmp.$" && mv -f "$BIN/$e.tmp.$" "$BIN/$e"; done
    touch "$STORE/$key"
    echo "$key" > "$BIN/.leankey"
    echo "leanbin: copied the Lean tools for key $key from the shared store"
    storelib
    flock -u 8
    prune
    exit 0
fi
flock -u 8
# 建てる: 鍵つきで同時に1本（メモリ — Lean の建ては重い）。待つ間に別の木が同じ鍵を建てたら、それを写す
flock 9
if [ "$key" != local ] && [ -x "$STORE/$key/sober-extract" ]; then exec "$0"; fi
echo "leanbin: building the Lean tools (key $key) — lake build ${EXES[*]}"
( cd lean && lake build "${EXES[@]}" ) > "$ROOT/lean/.lake/leanbin.log" 2>&1 || { tail -20 "$ROOT/lean/.lake/leanbin.log"; echo "leanbin: FAIL lake build ${EXES[*]}"; exit 1; }
if [ "$key" != local ]; then
    mkdir -p "$STORE/$key.tmp.$$"
    for e in "${EXES[@]}"; do cp -f "$BIN/$e" "$STORE/$key.tmp.$$/$e"; done
    mv -T "$STORE/$key.tmp.$" "$STORE/$key" 2> /dev/null || true
    touch "$STORE/$key"
    storelib
fi
prune
echo "$key" > "$BIN/.leankey"
echo "leanbin: built the Lean tools (key $key)"
