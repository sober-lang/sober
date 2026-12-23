#!/usr/bin/env bash
# incrwedit（束のキャッシュの、編集つきの照合 — F-envkey1・F-envkey2・事象の列の穴の網）: 題材ごとに、元 → 自動の小さな編集 の順に1つの格納場所へ建て、
# 編集の後の build をキャッシュなしの ELF と比べ、SOBER_CACHE_VERIFY=1 の漏れの行（replay mismatch・stale・k0 leak・const mismatch）も拾う。
# 編集の形: addfunc（mainに関数を足す）・addstruct（structの宣言を足す）・addfield（既存のstructに欄を足す）・swapfield（欄の順を入れ替える）・
#   body（本体の1行 — 文字列のリテラルを変える）・addimport（importを1つ足す）・swapimport（importの順を逆に）・swapfn（最初と最後の関数の段落を入れ替える）・addstop（停止の部品を要する関数〔os.Terminated〕を足し、mainの頭の走らない枝から呼ぶ）。
#   順を動かす2つは意味を変えず、束の中身がプログラムの中で関数を下ろす順に依る穴（事象の列 — needStop）を狙う。
#   addcap・dropcap・chgfield は印のある題材（testdata/incrwedit — zzv・zzCap・zzt）だけに当たる: addcap = ラムダの中の zzCap を zzv.n に（捕捉を足す）・
#   dropcap = ラムダの中の zzv.n を zzCap に（捕捉を外す）・chgfield = 欄 zzt の型を int から string に（欄の型を変える）
# 編集が当たらなかった（ファイルが変わらない）build は FAIL に数える（編集の機構の空回りの見張り。INCRWEDIT_MUT=noedit = 編集を当てない変異で、これが鳴ることを見る）
# 捕まえない穴: 束の事象の列が違うプログラムの間で関数を下ろす順に依る形（needStop の needOrph — 2026-12-19）は、1つのプログラムへの編集では
#   出ない（import の順・関数の順を入れ替える・停止の部品を要する関数を足す、のどれでも捕まらなかった）。違う2つのプログラムを同じ格納場所で
#   建てる incrbuild_ex の固定の組（http_h2c → http_hello）が持つ
# 建たない編集（リテラルが全部の欄を書く struct への addfield など）は数えず、次の題材へ進む: N = 編集の形ごとに建った build の目標
# 題材 = scripts/incrwedit.list（穴の形を持つ題材 — 必ず含める）+ checkverdict が受理の examples から種で選ぶ分。
# 種 = 木（git の HEAD の tree）から導く — 同じ木なら同じ組（記録の再利用と、落ちた時の再現のため）。INCRWEDIT_SEED で上書き
#   scripts/incrwedit.sh [N]   （既定 N = 20）
cd "$(dirname "$0")/.."
source scripts/gatelib.sh   # died
R=$PWD
SEED=${INCRWEDIT_SEED:-$(git rev-parse HEAD^{tree} | cut -c1-12)}
N=${1:-20}
S=${S2:-$(scripts/stage2.sh)} || exit 1
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
T=$W/t; mkdir -p $T/src $T/x; cp -r $R/src/std $T/src/std; cp -r $R/src/std $T/std; cp -r $R/testdata $T/testdata 2>/dev/null
(cd $R && for f in examples/*.sober; do g=testdata/checkverdict/examples_$(basename $f).txt; [ -f "$g" ] && grep -q '^exit=0' "$g" && echo "$R/$f"; done) > $W/cand
{ grep -v '^#' scripts/incrwedit.list | sed "s|^|$R/|; s|@@|@@$R/|"; shuf --random-source=<(yes "$SEED") $W/cand; } > $W/list
# N = 編集の形ごとに建った build の数の目標（建たない編集は数えず、次の題材へ進む）
declare -A got
edit() { # $1 = 編集の名前・$2 = ファイル。当たらなければ 1
    local f=$2
    [ "${INCRWEDIT_MUT:-}" = noedit ] && return 0
    case $1 in
        addfunc) printf '\nfunc zzExtraFn(x int) int {\n    return x + 1\n}\n' >> $f ;;
        addstruct) printf '\ntype ZzExtra struct {\n    n int\n}\n' >> $f ;;
        addfield) grep -qE '^type [A-Za-z0-9_]+ struct \{$' $f || return 1; sed -i '0,/^type [A-Za-z0-9_]* struct {$/s//&\n    zzExtra int/' $f ;;
        swapfield) awk 'BEGIN{d=0} !d && /^type [A-Za-z0-9_]+ struct \{$/ {print; getline a; getline b; if (a ~ /^    [a-z][A-Za-z0-9_]* / && b ~ /^    [a-z][A-Za-z0-9_]* /) {print b; print a; d=1} else {print a; print b}; next} {print}' $f > $f.n && ! cmp -s $f $f.n && mv $f.n $f || return 1 ;;
        body) grep -qE '"[a-z][a-z ]+"' $f || return 1; sed -i '0,/"\([a-z][a-z ]*\)"/s//"\1!"/' $f ;;
        swapimport) [ $(grep -c '^import ' $f) -ge 2 ] || return 1; awk 'BEGIN{n=0} /^import /{imp[n++]=$0; next} n>0 && !done {for(i=n-1;i>=0;i--) print imp[i]; done=1} {print}' $f > $f.n && ! cmp -s $f $f.n && mv $f.n $f || return 1 ;;
        swapfn) [ $(grep -c '^func ' $f) -ge 2 ] || return 1; awk 'BEGIN{RS="\n\n"; ORS="\n\n"} {b[NR]=$0} END{first=0; last=0; for(i=1;i<=NR;i++) if (b[i] ~ /(^|\n)func /) { if (!first) first=i; last=i }; if (first==last) exit 1; t=b[first]; b[first]=b[last]; b[last]=t; for(i=1;i<=NR;i++) print b[i]}' $f > $f.n && ! cmp -s $f $f.n && mv $f.n $f || return 1 ;;
        addstop) grep -qE '^func main\(\)' $f || return 1; grep -q '^import "std/os"' $f || sed -i '0,/^import /s//import "std\/os"\nimport /' $f; sed -i '0,/^func main() \(.*\){$/s//&\n    if (os.Getenv("SOBER_INCRWEDIT_NEVER") catch nil) != nil {\n        zzStopFirst()\n    }/' $f; printf '\nfunc zzStopFirst() {\n    os.Terminated()\n}\n' >> $f ;;
        pair) cp ${src##*@@} $f ;;
        addimport) grep -q '^import ' $f || return 1; grep -q '^import "std/strings"' $f && return 1; sed -i '0,/^import /s//import "std\/strings"\nimport /' $f ;;
        addcap) grep -v '^const \|^ *//' $f | grep -q 'zzCap' || return 1; awk '!d && !/^const / && !/^ *\/\// && /zzCap/ {sub(/zzCap/, "zzv.n"); d=1} {print}' $f > $f.n && mv $f.n $f ;;
        dropcap) grep -v 'zzv :=\|^ *//' $f | grep -q 'zzv\.n\b' || return 1; awk '!d && !/zzv :=/ && !/^ *\/\// && /zzv\.n([^a-zA-Z0-9_]|$)/ {sub(/zzv\.n/, "zzCap"); d=1} {print}' $f > $f.n && mv $f.n $f ;;
        chgfield) grep -q '^    zzt int$' $f || return 1; sed -i 's/^    zzt int$/    zzt string/; s/zzt: \([0-9][0-9]*\)/zzt: "\1"/' $f ;;
    esac
}
n=0; bad=0; skip=0
declare -A sk
for src in $(cat $W/list); do
    done1=1; for e in ${EDITS:-addfunc addstruct addfield swapfield body addimport swapimport swapfn addstop addcap dropcap chgfield}; do [ "${got[$e]:-0}" -lt "$N" ] && done1=0; done; [ $done1 = 1 ] && break
    # 「A@@B」の題材は、Aを建ててから同じ場所をBに入れ替える組（違うプログラムの組を同じ格納場所で）
    if [[ $src == *"@@"* ]]; then es=pair; else es="${EDITS:-addfunc addstruct addfield swapfield body addimport swapimport swapfn addstop addcap dropcap chgfield}"; fi
    for e in $es; do
        [ "${got[$e]:-0}" -ge "$N" ] && [[ $src != *"@@"* ]] && continue
        F=$T/x/main.sober; cp ${src%%@@*} $F
        # 当たらない編集は建てる前に除く（印のある題材だけに当たる編集が、ほかの題材で base を建てない）
        if [ $e != pair ]; then cp $F $W/probe.sober; edit $e $W/probe.sober || { skip=$((skip + 1)); sk[$e]=$((${sk[$e]:-0} + 1)); continue; }; fi
        C=$W/c-$n; rm -rf $C
        (cd $T && SOBER_CACHE=$C SOBER_BUILD_CACHE=1 SOBER_WORKERS=8 timeout 300 $S build $F --emit=elf --passes -o $W/base.elf > /dev/null 2> $W/base.err) || { ec=$?; died $ec "seed=$SEED $src $e" "build (base)" $W/base.err && bad=$((bad + 1)); skip=$((skip + 1)); sk[$e]=$((${sk[$e]:-0} + 1)); continue; }
        cp $F $F.orig
        edit $e $F || { skip=$((skip + 1)); sk[$e]=$((${sk[$e]:-0} + 1)); continue; }
        if [ $e != pair ] && cmp -s $F $F.orig; then bad=$((bad + 1)); n=$((n + 1)); got[$e]=$((${got[$e]:-0} + 1)); echo "incrwedit: FAIL seed=$SEED $src $e edit did not apply"; continue; fi
        (cd $T && SOBER_BUILD_CACHE=0 SOBER_WORKERS=8 timeout 300 $S build $F --emit=elf --passes -o $W/off.elf > /dev/null 2> $W/off.err) || { ec=$?; died $ec "seed=$SEED $src $e" "build (off)" $W/off.err && bad=$((bad + 1)); skip=$((skip + 1)); sk[$e]=$((${sk[$e]:-0} + 1)); continue; }
        (cd $T && SOBER_CACHE=$C SOBER_BUILD_CACHE=1 SOBER_CACHE_STAT=1 SOBER_CACHE_VERIFY=1 SOBER_WORKERS=8 timeout 300 $S build $F --emit=elf --passes -o $W/on.elf > /dev/null 2> $W/err)
        ec=$?
        n=$((n + 1)); got[$e]=$((${got[$e]:-0} + 1))
        same=$(cmp -s $W/off.elf $W/on.elf && echo same || echo DIFF)
        leak=$(grep -m1 -aE 'replay mismatch|stale|k0 leak|const mismatch' $W/err | cut -c1-120)
        if [ $ec != 0 ] || [ $same = DIFF ] || [ -n "$leak" ]; then bad=$((bad + 1)); echo "incrwedit: FAIL seed=$SEED $src $e elf=$same ec=$ec $(grep -m1 '^cache: pkg' $W/err | cut -d' ' -f2-3) $leak"; fi
    done
done
echo "incrwedit: seed=$SEED builds=$n skip=$skip bad=$bad（skipの内訳: $(for k in "${!sk[@]}"; do printf "%s=%s " $k ${sk[$k]}; done)）"
[ $bad = 0 ]
