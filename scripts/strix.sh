#!/usr/bin/env bash
# strix（文字列のrodataの索引の検査 — 段階6 R0の小タスク・report-1244 1.4）: lowerのstrGlobalは綴り → rodataのグローバルを開番地の索引
# （compiler/lower/cont.sober — 枠 = [記録 + 1, ハッシュ]・埋まり 1/4 で倍へ）で引く。索引は引きの速さだけで、str.N の番号と並び（= ELF）を
# 変えないこと: 既定のELF ≡ 開発のオプションSOBER_STRIX=1（ハッシュを全部0に潰す — 全部が衝突して探りの列を最後まで歩くパス）≡ SOBER_STRIX=2
# （2枠から始めて伸長の境を全部踏む）。証人 = オプションのあるbuildの `#strix` の行（伸長ごとに1行 — 2のパスは自己buildで10回以上）。
# 母集団: 自己 build（compiler/ + std/ の木 — 文字列 ≈2 千・建たなければ赤）+ examples（4 本に 1 本 — 並びの添字 mod 4 = 0）
# ミューテーションで検証した（report-1245）: 伸長がチェーンを入れ直さない形 → 123本が特定・伸長しない形（満杯で探りが終わらない）→ 自己buildが打ち切りで赤
# 打ち切りは、buildのプロセスの木（子孫を含む）が使ったCPUの秒（STRIX_CPU 秒・既定 120 — 単独の自己 build は CPU 約25 s）で決める。
# ulimit -t はプロセスごとに数え、build の子のプロセスの分を足さないので使わない。壁時計で切ると、混雑の下で遅いだけのbuildを落ちと数える。
# CPUを使わずに止まったbuildは、壁時計の上限（STRIX_WALL 秒）で切る
#   scripts/strix.sh
set -uo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
scripts/stage2.sh --quiet || exit 1
S2=$ROOT/out/stage2/sober2
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/tree"
cp -r src/compiler/. "$W/tree/"
cp -r src/std "$W/tree/std"
export SOBER_HASH_SEED=0 SOBER_WORKERS=1
ulimit -s unlimited
CPU=${STRIX_CPU:-120} WALL=${STRIX_WALL:-1800}
TCK=$(getconf CLK_TCK)
# プロセスの木のCPUの時間（tick）: 生きているプロセスの utime + stime + cutime + cstime（終わった子の分は親の cutime に入る）
tree_ticks() {
    local t c
    t=$(sed 's/.*) //' "/proc/$1/stat" 2> /dev/null | awk '{ print $12 + $13 + $14 + $15 }')
    t=${t:-0}
    for c in $(ps -o pid= --ppid "$1" 2> /dev/null); do t=$(( t + $(tree_ticks "$c") )); done
    echo "$t"
}
# 子孫の pid（深い順でなくてよい — 全部に KILL を送る）
tree_pids() { local c; for c in $(ps -o pid= --ppid "$1" 2> /dev/null); do echo "$c"; tree_pids "$c"; done; }
# 1回のbuild（<cwd> <コマンド…>）: 木のCPUの秒が CPU を越えるか壁時計が WALL を越えたら、木の全部のプロセスを止める。環境の変数はコマンドの側で env で渡す
# 終了コード: 200 = CPUの上限・201 = 壁時計の上限・ほかは build の終了コード
bld() {
    local dir=$1 p s
    shift
    s=$(date +%s)
    (cd "$dir" && exec "$@") &
    p=$!
    while kill -0 "$p" 2> /dev/null; do
        sleep 1
        if [ $(( $(tree_ticks "$p") / TCK )) -ge "$CPU" ]; then kill -KILL $(tree_pids "$p") "$p" 2> /dev/null; wait "$p"; return 200; fi
        if [ $(( $(date +%s) - s )) -ge "$WALL" ]; then kill -KILL $(tree_pids "$p") "$p" 2> /dev/null; wait "$p"; return 201; fi
    done
    wait "$p"
}
why() { case $1 in 200) echo "CPUの上限 ${CPU} s（子孫を含むCPUの秒）" ;; 201) echo "壁時計の上限 ${WALL} s" ;; *) echo "終了コード $1" ;; esac; }
fail=0; n=0
# one <cwd> <入力> <名前> <下限の伸長の数（2 の道）>
one() {
    local dir=$1 src=$2 k=$3 lo=$4 m rc t0
    t0=$(date +%s)
    bld "$dir" "$S2" build "$src" --emit=elf --passes -o "$W/$k.0" > /dev/null 2> "$W/$k.err0"; rc=$?
    if [ "$rc" != 0 ]; then
        # 例は拒否された物（終了コード1）を飛ばし、コンパイラが落ちた物は赤・自己 build は建たなければ赤（索引の探りが終わらない形 — 満杯 — は CPU の上限で落ちる）
        if [ "$k" = self ]; then
            echo "FAIL self: build (default) — $(why "$rc")・$(( $(date +%s) - t0 )) s"; echo "@@ fail"
            tail -n 5 "$W/$k.err0" | sed 's/^/    stderr: /'
        elif [ "$rc" != 1 ]; then
            echo "FAIL $k: build (default) did not finish — $(why "$rc"): $(grep -m1 . "$W/$k.err0" | head -c 200)"; echo "@@ fail"
        fi
        return 0
    fi
    echo "@@ entry"
    for m in 1 2; do
        t0=$(date +%s)
        bld "$dir" env SOBER_STRIX=$m "$S2" build "$src" --emit=elf --passes -o "$W/$k.$m" > /dev/null 2> "$W/$k.log$m"; rc=$?
        if [ "$rc" != 0 ]; then
            echo "FAIL $k: build with SOBER_STRIX=$m — $(why "$rc")・$(( $(date +%s) - t0 )) s"; echo "@@ fail"
            grep -v '^#strix' "$W/$k.log$m" | tail -n 5 | sed 's/^/    stderr: /'
            continue
        fi
        if ! cmp -s "$W/$k.0" "$W/$k.$m"; then
            echo "FAIL $k: ELF differs with SOBER_STRIX=$m"; echo "@@ fail"
        fi
    done
    local g
    g=$(grep -c '^#strix mode=2' "$W/$k.log2")
    if [ "$g" -lt "$lo" ]; then
        echo "FAIL $k: SOBER_STRIX=2 grew $g times (want >= $lo — the witness lost the growth path)"; echo "@@ fail"
    fi
}
# 件ごとに独立（作業のファイルは $W/<名前>.*・打ち切りの番人は build のプロセスの木ごと）— gatelib の par_run で $JOBS 本ずつ並べる。
# 各件は失敗の行と「@@ entry」（建った件）・「@@ fail」（失敗1つごと）を吐き、par_wait が件の順に並べる（出力の順は直列と同じ）
source scripts/gatelib.sh
par_init "$W"
par_run one "$W/tree" app self 10   # 一番長い自己 build を先に始める
i=0
for f in examples/*.sober; do
    if [ $((i % 4)) -eq 0 ]; then
        par_run one "$ROOT" "$f" "$(basename "$f" .sober)" 0
    fi
    i=$((i + 1))
done
par_wait > "$W/list"
grep -v '^@@ ' "$W/list" || true
n=$(par_count entry "$W/list"); fail=$(par_count fail "$W/list")
echo "strix: $n entries — ELF ≡ under SOBER_STRIX=1 (all-collide) / 2 (grow from 2 slots), fail=$fail"
[ "$fail" = 0 ]
