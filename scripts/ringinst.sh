#!/usr/bin/env bash
# ringinst（io_uringのパスのリクエスト1件の命令の検査）: reqinstはcallgrindの下で走るのでW1・epollのパスしか測れない（ringの受け・待ち・送りのコストが漏れる）。
# こちらはbench/httparena/main.soberを今の木のstage2でビルドし、W2（io_uringのパス — W1はringを作らない）で、readyの後に
# perf stat --per-thread -p を付けてkeep-aliveの1接続にリクエストを1本ずつK本送り、処理したスレッドのinstructions:u ÷ K =「命令/リクエスト」を
# bench/ratchet.txtの線と照合する。リクエスト1本ずつなので受け・待ち・送りのio_uringのパスがリクエストごとに1回ずつ乗る。起動と終了は入らない。
# 1接続は2本のワーカーのどちらか1本が受け、どちらが受けるかは起動ごとに変わる。値は受けたワーカーで決まる（モード — ワーカー0〔主のスレッド〕が
# 約130命令多い）。線はモードごとに2本: `ring/<題材> ireq`（ワーカー1）・`ring/<題材> ireq_w0`（ワーカー0）。同じモードの中の揺れは2.5命令/リクエスト
# 以下（ユーザー空間の命令は負荷に依らない）→ 余白は実測の最大 + 2。1回の起動で、当たったモードの線を照合する。
#   scripts/ringinst.sh         照合。越えたら赤 — 正当な増えなら実測 + 2で再設定し、報告とコミットに明記して事後承認。0.5%以上下がったら仕上げ直しのnote
#   毎回、ミュータント61（io_uringのパスの受けだけに ≈ 24命令）でビルドしたELFが、同じモードの今のELFより命令/リクエストが多いことも確認する（自己検査）
# perf（PERF → PATH → /nix/store）・io_uring・CPU 3つのどれかが無ければFAIL（SOBER_GATES_ALLOW_SKIPにperf・io_uring・cpusを書いたときだけSKIP。gatelib.shのcant）。
set -uo pipefail
export SOBER_HASH_SEED=0
cd "$(dirname "$0")/.."
R=$PWD
# STAGE2の明示が無ければstage2を今のcompiler/ とstd/ に合わせる（stage2はstdを焼き込む — 古いstage2でビルドすると古いstdのサーバができる）
[ -n "${STAGE2:-}" ] || scripts/stage2.sh --quiet || exit 1
S2=${STAGE2:-out/stage2/sober2}
case "$S2" in /*) ;; *) S2=$R/$S2 ;; esac
source scripts/gatelib.sh
need_perf ringinst "the ring path instruction counts"; pc=$?
[ $pc = 2 ] && exit 1
[ $pc = 1 ] && exit 0
mapfile -t cpus < <(taskset -pc $$ | sed 's/.*: //' | tr ',' '\n' | awk -F- '{ if (NF == 2) for (i = $1; i <= $2; i++) print i; else print $1 }')
if [ "${#cpus[@]}" -lt 3 ]; then
    cant ringinst cpus "the ring path instruction counts (fewer than 3 CPUs to pin 2 server workers and the client apart)" && exit 0
    exit 1
fi
CS="${cpus[${#cpus[@]} - 1]},${cpus[${#cpus[@]} - 2]}"
CC=${cpus[${#cpus[@]} - 3]}
W=$(mktemp -d)
trap 'kill $(jobs -p) 2> /dev/null; rm -rf "$W"' EXIT
K=21000

# meas <srv> <題材> → 「<モード> <命令/リクエスト>」（モード = 処理したワーカーの番号: スレッドを tid の順に並べた位置。0 = 主のスレッド）。
# readyの後に perf stat --per-thread を付け、K本を送り終えたら止める。数えられたスレッドが1本でなければ（2本に割れた・どれも数えない）失敗
meas() {
    local srv=$1 subj=$2 o=$W/run sp pt port i
    # 前の回の出力を消してから起動する（同じファイルを使い回す。背景の起動が切り詰める前に、前のサーバーの ready を読まない）
    : > "$o.out"
    : > "$o.err"
    SOBER_WORKERS=2 SOBER_MDWE=0 SOBER_IO_TRACE=1 TLS_CERT=/nonexistent TLS_KEY=/nonexistent \
        taskset -c "$CS" "$srv" 0 0 0 0 > "$o.out" 2> "$o.err" &
    sp=$!
    port=""
    for i in $(seq 1200); do
        port=$(awk '$1 == "ready" { print $2; exit }' "$o.out" 2> /dev/null)
        [ -n "$port" ] && break
        kill -0 $sp 2> /dev/null || break
        sleep 0.05
    done
    [ -n "$port" ] || { echo "ringinst: サーバが ready を出さない（$subj）: $(tail -c 300 "$o.out" "$o.err")" >&2; kill $sp 2> /dev/null; return 1; }
    if ! grep -q 'backend=uring+net' "$o.err"; then
        echo "ringinst: ring の道に乗らない（$(grep -m1 -o 'backend=[a-z+]*' "$o.err")）" >&2; kill $sp 2> /dev/null; return 2
    fi
    "$PERF" stat --per-thread -x, -e instructions:u -p "$sp" -o "$o.pt" &
    pt=$!
    # perfが付くまで待つ（付く前のリクエストは数えない — 付いた印は出力のファイルが無いので、短く待つ）
    sleep 0.3
    NODE_NO_WARNINGS=1 taskset -c "$CC" node --experimental-strip-types scripts/reqinst.ts cli "$port" "$K" "$subj" 1 2> "$o.cli" \
        || { echo "ringinst: 客が失敗（$subj 束 $K・ポート $port・サーバは$(kill -0 $sp 2> /dev/null && echo 生きている || echo 終わっている)）: $(cat "$o.cli") / サーバの出力: $(tail -c 300 "$o.out" "$o.err")" >&2; kill -INT $pt; kill $sp 2> /dev/null; wait; return 1; }
    kill -INT $pt
    wait $pt 2> /dev/null
    kill -TERM $sp
    wait $sp 2> /dev/null
    # 行 = 「<名前>-<tid>,<値>,…」。tidの順の位置をモードにし、数えられた（値が数の）スレッドがちょうど1本であることを求める
    awk -F, -v k="$K" '/instructions/ { n = split($1, a, "-"); t[++m] = a[n] + 0; v[m] = $2 }
        END { for (i = 1; i <= m; i++) for (j = i + 1; j <= m; j++) if (t[j] < t[i]) { x = t[i]; t[i] = t[j]; t[j] = x; x = v[i]; v[i] = v[j]; v[j] = x }
              c = 0; for (i = 1; i <= m; i++) if (v[i] ~ /^[0-9]+$/ && v[i] > k * 100) { c++; mode = i - 1; val = v[i] }
              if (c != 1) { print "split " m " " c > "/dev/stderr"; exit 1 }
              printf "%d %.1f\n", mode, val / k }' "$o.pt" \
        || { echo "ringinst: 処理したスレッドが1本に決まらない（$subj）: $(tr '\n' ' ' < "$o.pt")" >&2; return 1; }
}

# モードの線の名前
metric() { [ "$1" = 0 ] && echo ireq_w0 || echo ireq; }

"$S2" build bench/httparena/main.sober --emit=elf --passes -o "$W/srv" > "$W/build.log" 2>&1 || { echo "ringinst: FAIL build: $(tail -c 400 "$W/build.log")"; exit 1; }
mapfile -t subjs < <(awk '$1 ~ /^ring\// && $2 == "ireq" { sub(/^ring\//, "", $1); print $1 }' bench/ratchet.txt)
[ "${#subjs[@]}" -gt 0 ] || { echo "ringinst: FAIL — bench/ratchet.txt に ring/<題材> ireq の行が無い"; exit 1; }
fail=0
lfail=0   # 線との比較の赤（ratchet_cmp — 線の値の変更は記録の実測で再判定される）。fail = 線のほかの検査（変異61を含む）
n=0
# 題材ごとの今のELFの実測（モード → 値 — 変異61の対の片方に使う）
declare -A base
for subj in "${subjs[@]}"; do
    r=$(meas "$W/srv" "$subj"); ec=$?
    if [ $ec = 2 ]; then cant ringinst io_uring "the ring path instruction counts" && exit 0; exit 1; fi
    [ $ec = 0 ] || { echo "FAIL ring/$subj: 計測できない"; fail=$((fail + 1)); continue; }
    read -r mode v <<< "$r"
    base[$subj,$mode]=$v
    n=$((n + 1))
    mt=$(metric "$mode")
    ratchet_cmp bench/ratchet.txt "ring/$subj" "$mt" "$v"; rc=$?
    lim=$RATCHET_LIM
    if [ $rc = 3 ]; then lfail=$((lfail + 1))
    elif [ $rc = 2 ]; then
        echo "FAIL ring/$subj $mt = $v（ワーカー$mode）— bench/ratchet.txt に行が無い"; lfail=$((lfail + 1))
    elif [ $rc = 1 ]; then
        echo "FAIL ring/$subj $mt = $v > $lim（ワーカー$mode・bench/ratchet.txt — ring の道の要求 1 件の固定費の増え。正当なら実測 + 2 で引き直して事後追認）"; lfail=$((lfail + 1))
    elif awk -v v="$v" -v l="$lim" 'BEGIN { exit !(v * 1.005 < l) }'; then
        echo "note ring/$subj $mt = $v — 上限 $lim より下がった（ワーカー$mode・bench/ratchet.txt を締め直す）"
    else
        echo "ok: ring/$subj $mt = $v ≤ $lim（ワーカー$mode）"
    fi
done
# 自己検査: ミュータント61（ringの道の受けだけに約24命令）のELFと今のELFを、同じモード（受けたワーカー）の対で比べ、
# 差（変異 − 今）が MUT_MIN 以上の対を「捕まえた」と数える。モードの中の揺れは±0.01以下なので、対は MUT_PAIRS 本で足りる（全部が捕まえたなら検出）。
# モードは起動ごとに変わるので、変異と今のELFを交互に起動して、モードごとの最新の値で対を作る。起動の回数は MUT_STARTS まで — 越えたら理由つきで落とす
MUT_MIN=8
MUT_PAIRS=2
MUT_STARTS=16
"$S2" build bench/httparena/main.sober --rt-mutant=61 -o "$W/srv61" > "$W/build61.log" 2>&1 || { echo "ringinst: FAIL build（変異 61）: $(tail -c 400 "$W/build61.log")"; exit 1; }
M61=$W/srv61
# 試験用: RINGINST_M61=base で、変異の代わりに今の ELF を対の両方に置く（差は雑音だけ — 「捕まえない」になることの確かめ）
[ "${RINGINST_M61:-}" = base ] && M61=$W/srv
subj=${subjs[0]}
declare -A mv
yes=0; k=0; starts=0; pairs=""; bad61=0
while [ "$k" -lt "$MUT_PAIRS" ] && [ "$starts" -lt "$MUT_STARTS" ]; do
    starts=$((starts + 1))
    r=$(meas "$M61" "$subj") || { bad61=1; break; }
    read -r mode m <<< "$r"
    if [ -z "${base[$subj,$mode]:-}" ]; then
        # このモードの今のELFの値が無い: 今のELFを起動し直してどちらかのモードの値を足す
        starts=$((starts + 1))
        rb=$(meas "$W/srv" "$subj") || { bad61=1; break; }
        read -r bm bv <<< "$rb"
        base[$subj,$bm]=$bv
        mv[$mode]=$m
        [ -n "${base[$subj,$mode]:-}" ] || continue
    fi
    b=${base[$subj,$mode]}
    unset "base[$subj,$mode]"
    k=$((k + 1))
    d=$(awk -v b="$b" -v m="$m" 'BEGIN { printf "%.1f\n", m - b }')
    pairs="$pairs w$mode:$m−$b=$d"
    awk -v d="$d" -v t="$MUT_MIN" 'BEGIN { exit !(d >= t) }' && yes=$((yes + 1))
    # 使った今のELFの値は捨てる（次の対は新しい起動の値で作る）。足りなければ今のELFを起動し直す
    if [ "$k" -lt "$MUT_PAIRS" ]; then
        starts=$((starts + 1))
        rb=$(meas "$W/srv" "$subj") || { bad61=1; break; }
        read -r bm bv <<< "$rb"
        base[$subj,$bm]=$bv
    fi
done
# 揺れの試験の道具（scripts/gatenoise.sh）が集める1行: 対の数・捕まえた対の数・差の列
echo "gatenoise: ringinst m61 pairs=$k caught=$yes starts=$starts deltas=$(sed 's/[^ ]*=//g; s/^ //; s/ /,/g' <<< "$pairs")"
if [ "$bad61" = 1 ]; then
    echo "FAIL mutant 61 ring/$subj: 計測できない"; fail=$((fail + 1))
elif [ "$k" -lt "$MUT_PAIRS" ]; then
    echo "FAIL mutant 61 ring/$subj: 同じモードの対が $MUT_STARTS 回の起動で $MUT_PAIRS 本取れない（取れた対 $k・pairs:$pairs）— 受けるワーカーが片方に偏っている"; fail=$((fail + 1))
elif [ "$yes" = "$k" ]; then
    echo "mutant 61 ring/$subj: caught in $yes of $k same-mode pairs (Δ ≥ $MUT_MIN; pairs:$pairs; starts $starts) — caught"
else
    echo "FAIL mutant 61 ring/$subj: caught in only $yes of $k same-mode pairs (Δ ≥ $MUT_MIN; pairs:$pairs) — not caught"; fail=$((fail + 1))
fi
echo "ringinst: $n lines (ring/* ireq / ireq_w0 in bench/ratchet.txt), fail=$fail, ratchet fail=$lfail"
[ $fail = 0 ] && meas_body_ok
[ $fail = 0 ] && [ $lfail = 0 ]
