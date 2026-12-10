#!/usr/bin/env bash
# xpar: バックエンドの関数の並列（compiler/lower/x86.soberのxParEmit）を、既定のワーカー数で試す。
# gatesは全体にSOBER_WORKERS=1をexportするので、ここだけSOBER_WORKERSを外す（既定 = コア数。コアが1つの機械ではW8）。
#   1. 題材ごとに、W1のELF ≡ 既定のワーカー数のELF ≡ 全部の群をやり直したELF（SOBER_XPAR_DIE=1で
#      群の子を頭で死なせる）。証人 = SOBER_PAR_STATSの `#x86 par groups=G big=B parent=P retried=R`（B = 見積もりが既定の子のスロットを越え、
#      budget:を見積もりにした子で吐いた群・P = 見積もりが根の天井にも入らず親で吐いた群・R = やり直した子の群）: 既定はG > 1かつR = 0、やり直しはR = G − P
#   2. 展開のオプション（SOBER_RAW_EXPAND=1・--no-opt）の大きい関数: 既定のワーカー数でW1と同じELF。もう1つの題材（RAWBIG。testdata/xparbig — mut引数の関数を8回ずつ4段呼び、展開でmainが約29万命令になる。stdの大きさに依らない）では、
#      見積もりが既定の子のスロットを越える群を大きい子が吐き（B > 0・P = 0）、子は死なない（R = 0）。群を親で吐くかの判断の天井を600 MiB（既定の子のスロットより大きく、その群の見積もりより小さい）にすると（開発用のSOBER_XPAR_CEIL_MB=600。根の天井を絞るとbuildの子そのものが入らない）、
#      その群は親が吐く（P > 0・B = 0）。ELFは3つとも、子のスロットを4 GiBにして全部の群を既定の子で吐いたもの（B = 0・P = 0）と同じ
#   3. ミューテーション: やり直しを外して子の死をpanicにしたコンパイラは、1のやり直しの形でビルドできない
set -uo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
S2=${STAGE2:-out/stage2/sober2}
S2=$(cd "$(dirname "$S2")" && pwd)/$(basename "$S2")
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
fail=0
NW=()
[ "$(nproc)" -lt 2 ] && NW=(SOBER_WORKERS=8)
# 群が2つ以上になる題材（小さい例は群が1つで並列の経路を通らない）
EX=(examples/web_login.sober examples/http_arena.sober examples/http_delayed_cut.sober examples/web_server_tls.sober)
RAW=examples/web_server_tls.sober
RAWBIG=testdata/xparbig/main.sober
FORCE=(SOBER_XPAR_DIE=1)

b() { # b <コンパイラ> <出力> <ログ> <env…> -- <buildの引数…>
    local c=$1 o=$2 l=$3
    shift 3
    local e=()
    while [ "$1" != -- ]; do e+=("$1"); shift; done
    shift
    env -u SOBER_WORKERS "${e[@]}" "$c" build "$@" -o "$o" > "$l" 2>&1
}
wit() { # wit <ログ> → "G P R B"（証人の行が無ければ空）
    sed -n 's/^#x86 par groups=\([0-9]*\) big=\([0-9]*\) parent=\([0-9]*\) retried=\([0-9]*\)$/\1 \3 \4 \2/p' "$1" | tail -n 1
}

for e in "${EX[@]}"; do
    n=$(basename "$e" .sober)
    b "$S2" "$W/$n.w1" "$W/$n.l1" SOBER_WORKERS=1 -- "$e" --emit=elf --passes || { echo "FAIL: $n (W1): $(head -c 200 "$W/$n.l1")"; fail=$((fail + 1)); continue; }
    b "$S2" "$W/$n.wd" "$W/$n.ld" "${NW[@]}" SOBER_PAR_STATS=1 -- "$e" --emit=elf --passes || { echo "FAIL: $n (default workers): $(head -c 200 "$W/$n.ld")"; fail=$((fail + 1)); continue; }
    b "$S2" "$W/$n.wr" "$W/$n.lr" "${NW[@]}" "${FORCE[@]}" SOBER_PAR_STATS=1 -- "$e" --emit=elf --passes || { echo "FAIL: $n (retry): $(head -c 200 "$W/$n.lr")"; fail=$((fail + 1)); continue; }
    read -r g p r _ <<< "$(wit "$W/$n.ld")"
    if [ -z "${g:-}" ] || [ "$g" -le 1 ] || [ "$r" != 0 ]; then echo "FAIL: $n (default workers) did not take the group children without retry: $(grep '^#x86' "$W/$n.ld")"; fail=$((fail + 1)); fi
    read -r g p r _ <<< "$(wit "$W/$n.lr")"
    if [ -z "${g:-}" ] || [ "$g" -le 1 ] || [ "$r" != "$((g - p))" ]; then echo "FAIL: $n (retry) did not retry every group: $(grep '^#x86' "$W/$n.lr")"; fail=$((fail + 1)); fi
    cmp -s "$W/$n.w1" "$W/$n.wd" || { echo "FAIL: $n: the ELF of the default workers differs from W1"; fail=$((fail + 1)); }
    cmp -s "$W/$n.w1" "$W/$n.wr" || { echo "FAIL: $n: the ELF of the retried groups differs from W1"; fail=$((fail + 1)); }
done

n=raw
b "$S2" "$W/$n.w1" "$W/$n.l1" SOBER_WORKERS=1 SOBER_RAW_EXPAND=1 -- "$RAW" --emit=elf --no-opt || { echo "FAIL: $RAW (raw expand, W1): $(head -c 200 "$W/$n.l1")"; fail=$((fail + 1)); }
b "$S2" "$W/$n.wd" "$W/$n.ld" "${NW[@]}" SOBER_RAW_EXPAND=1 SOBER_PAR_STATS=1 -- "$RAW" --emit=elf --no-opt || { echo "FAIL: $RAW (raw expand, default workers): $(grep -v '^#' "$W/$n.ld" | head -c 200)"; fail=$((fail + 1)); }
if [ -s "$W/$n.w1" ] && [ -s "$W/$n.wd" ]; then
    cmp -s "$W/$n.w1" "$W/$n.wd" || { echo "FAIL: $RAW (raw expand): the ELF of the default workers differs from W1"; fail=$((fail + 1)); }
fi
n=rawbig
b "$S2" "$W/$n.wd" "$W/$n.ld" "${NW[@]}" SOBER_RAW_EXPAND=1 SOBER_PAR_STATS=1 -- "$RAWBIG" --emit=elf --no-opt || { echo "FAIL: $RAWBIG (raw expand): $(grep -v '^#' "$W/$n.ld" | head -c 200)"; fail=$((fail + 1)); }
b "$S2" "$W/$n.wk" "$W/$n.lk" "${NW[@]}" SOBER_RAW_EXPAND=1 SOBER_PAR_STATS=1 SOBER_TASK_REGION_MB=4096 -- "$RAWBIG" --emit=elf --no-opt || { echo "FAIL: $RAWBIG (raw expand, 4 GiB child slot): $(grep -v '^#' "$W/$n.lk" | head -c 200)"; fail=$((fail + 1)); }
b "$S2" "$W/$n.wc" "$W/$n.lc" "${NW[@]}" SOBER_RAW_EXPAND=1 SOBER_PAR_STATS=1 SOBER_XPAR_CEIL_MB=600 -- "$RAWBIG" --emit=elf --no-opt || { echo "FAIL: $RAWBIG (raw expand, 600 MiB parent-group ceiling): $(grep -v '^#' "$W/$n.lc" | head -c 200)"; fail=$((fail + 1)); }
read -r g p r bg <<< "$(wit "$W/$n.ld")"
if [ -z "${g:-}" ] || [ "${bg:-0}" -lt 1 ] || [ "$p" != 0 ] || [ "$r" != 0 ]; then echo "FAIL: $RAWBIG (raw expand): the groups over the child slot were not emitted by the big children without retry: $(grep '^#x86' "$W/$n.ld")"; fail=$((fail + 1)); fi
read -r g p r bg <<< "$(wit "$W/$n.lk")"
if [ -z "${g:-}" ] || [ "${p:-1}" != 0 ] || [ "${bg:-1}" != 0 ] || [ "$r" != 0 ]; then echo "FAIL: $RAWBIG (raw expand, 4 GiB child slot): not every group was emitted by a default child: $(grep '^#x86' "$W/$n.lk")"; fail=$((fail + 1)); fi
read -r g p r bg <<< "$(wit "$W/$n.lc")"
if [ -z "${g:-}" ] || [ "${p:-0}" -lt 1 ] || [ "${bg:-1}" != 0 ] || [ "$r" != 0 ]; then echo "FAIL: $RAWBIG (raw expand, 600 MiB parent-group ceiling): the groups over the root ceiling were not emitted by the parent without retry: $(grep '^#x86' "$W/$n.lc")"; fail=$((fail + 1)); fi
# 通った経路の証人（大きい子・既定の子だけ・親）をログに残す
grep -h '^#x86' "$W/$n.ld" "$W/$n.lk" "$W/$n.lc" | sed 's/^/xpar: rawbig /'
cmp -s "$W/$n.wd" "$W/$n.wk" || { echo "FAIL: $RAWBIG (raw expand): the ELF of the big children differs from the ELF of the default children only"; fail=$((fail + 1)); }
cmp -s "$W/$n.wc" "$W/$n.wk" || { echo "FAIL: $RAWBIG (raw expand): the ELF with the parent groups differs from the ELF of the default children only"; fail=$((fail + 1)); }

# 3. ミューテーション: やり直しの代わりに子の死でpanicする
T=$W/tree
mkdir -p "$T"
cp -r "$ROOT/src/compiler/." "$T/"
cp -r "$ROOT/src/std" "$T/std"
grep -q '^    outs := if serr != nil { xParRetry(' "$T/lower/x86.sober" || { echo "FAIL: mutant: the retry was not found in lower/x86.sober"; fail=$((fail + 1)); }
sed -i 's/^    outs := if serr != nil { xParRetry(.*$/    outs := if serr != nil { panic(InvariantBroken{}) } else { outs0 }/' "$T/lower/x86.sober"
if (cd "$T" && "$S2" build app --emit=elf --passes -o "$W/mut" > "$W/mutlog" 2>&1); then
    chmod +x "$W/mut"
    e=${EX[0]}
    if b "$W/mut" "$W/mut.out" "$W/mut.l" "${NW[@]}" "${FORCE[@]}" -- "$e" --emit=elf --passes; then
        echo "FAIL: mutant (no retry) was not caught by the retried build of $e"
        fail=$((fail + 1))
    fi
else
    echo "FAIL: mutant build: $(head -c 200 "$W/mutlog")"
    fail=$((fail + 1))
fi

echo "xpar: ${#EX[@]} examples + raw expand, fail=$fail"
[ "$fail" = 0 ]
