#!/usr/bin/env bash
# checkの関数単位キャッシュのstaleの検査（タスク2 R2 — report-1263）: 1つの温めた配置先（SOBER_CHECK_CACHE=1 — 切り口D）に編集の列を「積み重ねて」当て、
# 各段の温の check の出力（判定 JSON・stderr・終了コード）がキャッシュなしの check とバイトで一致すること。
#   自己checkのチェーン: base（冷）→ 編集を1つずつ積む（本体・署名・型・拒否の往復・拒否の位置の付け直し・ラムダの落ち・共有の
#     インスタンスの落ちと作り手の離脱・E2-Sの逃げの2周目〔esc — 周回の間の表〕・2段先の呼び先の「展開するか」の変化〔fwd — 宛先構築の先読みが辿る〕）→ none（同じ木 — 全部当たり）。基準（off）は毎段 W1・本来のパス、温は (W ∈ {1, 8}) × (パス ∈ {本来の木,
#     長い別パスのコピー}) の4組をステージごとに巡回する。検証モード（SOBER_CACHE_VERIFY=1 — 当たりも作り直してバイト比較・食い違いはstaleで落ちる）はINCR_VFYのステージ・
#     扉の監査（=2）はINCR_AUDのステージ（既定base — 冷で全Def）
#     チェーンの後ろに γ のステージ（タスク2 R4 — bld = 配置先へbuildして γ を書く・analyzerだけが拒否する編集・freezeの違反・依存の宣言・本体・省略可の関数型）
#   例題 + checkneg + tools + 自己: checkverdictのゴールデンと、配置先を全題材で1つにして冷 → 温（検証モード）→ 温（当たりをそのまま — 拒否の再生）→
#     gamma（題材ごとに配置先へbuildしてからcheck — analyzerが γ を読む）
# 出力 = 1ステージ1行（`incrcheck <段> W<w> <path> warm=same|DIFF miss=<外れ>/<全>`）。最後に `incrcheck: ok` か `incrcheck: FAIL n`
# 使い方: scripts/incrcheck.sh [--self | --ex] — 既定は両方。--self = 自己のチェーンだけ（ゲートincrcheck_self）・--ex = 例題の4相だけ（ゲートincrcheck_ex —
# 2ゲートに割ってgatesが並走させ、例題・testdataだけの編集ではチェーンがHITする — report-1280）。ミューテーションの検査（scripts/incrmut.shのcheck版）のオプション: INCR_COMPILER = 試すコンパイラ・INCR_EDITS = チェーンの編集の列・
# INCR_VFY = 検証モードのステージ・INCR_SELF_ONLY=1で例題を外す
set -uo pipefail
MODE=both
case "${1:-}" in --self) MODE=self ;; --ex) MODE=ex ;; esac
cd "$(dirname "$0")/.."
ROOT=$PWD
scripts/stage2.sh --quiet || exit 1
C=${INCR_COMPILER:-$ROOT/out/stage2/sober2}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
unset SOBER_SELF_KEY SOBER_CACHE_VERIFY SOBER_CHECK_CACHE SOBER_CACHE_STAT SOBER_VERIFY
# 答えの再生（丸ごとの当たり）は切る — この検査は関数単位キャッシュの当否と再生を見る（再生の検査は例題のdefault相）
export SOBER_CHECK_REPLAY=0
export SOBER_BUILD_CACHE=0
ulimit -s unlimited
A=$W/a/compiler
B=$W/alt/a/much/longer/path/than/before/compiler
mkdir -p "$W/a" "$(dirname "$B")"
cp -r src/compiler "$A"
cp -r src/std "$A/std"
cp -r "$A" "$B"
CC=$W/cc
bad=0
# 編集（$1 = 編集・$2 = 木の compiler/）。編集は積み重なる
L=lower/lower.sober
edit() {
    local T=$2
    case "$1" in
        base|none) ;;
        body) sed -i '0,/^    return nil$/s//    _ = 0\n    return nil/' "$T/$L" ;;
        sig) sed -i 's|^func ListLen(t Tree, l int) int {$|func ListLen(t Tree, n int) int {|; /^func ListLen/{n;s|    return t.data\[l\]|    return t.data[n]|}' "$T/ast/ast.sober" ;;
        type) sed -i 's|^type DefRng struct {$|type DefRng struct {\n    pad int|' "$T/desugar/core_out.sober" ;;
        # 拒否の往復: 型の誤り → 前に字句を足す（落ちの位置の付け直し）→ 直す
        rej) sed -i '0,/^    _ = 0$/s//    _ = 0 + "a"/' "$T/$L" ;;
        # 落ちた項目の前に字句を足す（コメントだけの行は字句の番号を動かさない — 項目の頭からの相対の付け直しを試すには字句が要る）
        rej-pad) sed -i '0,/^func /s//func incrPad() int {\n    return 1\n}\n\nfunc /' "$T/$L" ;;
        fix) sed -i 's|^    _ = 0 + "a"$|    _ = 0|' "$T/$L" ;;
        # ラムダ（持ち上げ）の中の落ち
        lam) printf '\nfunc incrApply(f func(int) int, x int) int {\n    return f(x)\n}\n\nfunc incrLam(n int) int {\n    return incrApply((x int) => x + "a", n)\n}\n' >> "$T/$L" ;;
        lam-fix) sed -i 's|(x int) => x + "a"|(x int) => x + n|' "$T/$L" ;;
        # 共有のインスタンスの落ち: 使い手 2 つ → 作り手（最初の使い手）が使うのをやめる（当たりの使い手の値が落ちを運ぶか）→ 直す
        inst) printf '\nfunc incrGen[T](x T) int {\n    s := "${x}"\n    return len(bytes(s)) + "a"\n}\n\nfunc incrUse1(n int) int {\n    return incrGen(n)\n}\n\nfunc incrUse2(n int) int {\n    return incrGen(n) + 1\n}\n' >> "$T/$L" ;;
        inst-drop) sed -i '/^func incrUse1/{n;s|    return incrGen(n)|    return n|}' "$T/$L" ;;
        inst-fix) sed -i 's|    return len(bytes(s)) + "a"|    return len(bytes(s))|' "$T/$L" ;;
        # 展開される関数（mut仮引数2つ — スカラーだけ）の本体の誤り: 落ちるのは展開した呼び手のDef（鍵の推移的な依存の展開の本体の辺だけが運ぶ）
        exp) printf '\nfunc incrSwap(a mut int, b mut int) {\n    t := a\n    a = b\n    b = t\n}\n\nfunc incrUseSwap(n int) int {\n    mut x := n\n    mut y := 1\n    incrSwap(mut x, mut y)\n    return x + y\n}\n' >> "$T/$L" ;;
        exp-rej) sed -i '/^func incrSwap(a mut int, b mut int) {$/{n;s|    t := a|    t := a + "a"|}' "$T/$L" ;;
        exp-fix) sed -i 's|^    t := a + "a"$|    t := a|' "$T/$L" ;;
        # 呼び先の署名だけの編集で呼び手が落ちる（呼び先の本体は通る — 呼び手の鍵の参照の辺）
        callee) printf '\nfunc incrK(x int) int {\n    return x\n}\n\nfunc incrCall(n int) int {\n    return incrK(n) + 1\n}\n' >> "$T/$L" ;;
        callee-sig) sed -i '/^func incrK(x int) int {$/{s|int {$|bool {|;n;s|    return x|    return x == 0|}' "$T/$L" ;;
        callee-fix) sed -i '/^func incrK(x int) bool {$/{s|bool {$|int {|;n;s|    return x == 0|    return x|}' "$T/$L" ;;
        # E2-Sの逃げの周回の間の使い回し: 上げた関数（mut仮引数1つ）の本体がDefとしても展開しても落ちる → 1周目は上げた関数が落ちて逃げへ、
        # 2周目は展開した呼び手が落ちる（呼び手の鍵は逃げのフラグと展開の本体の辺で動く — 1周目の受理の値を引かない）→ 前に字句を足す → 直す
        esc) printf '\ntype IncrEW struct {\n    n int\n}\n\nfunc incrEsc(a mut IncrEW, n int) {\n    mut m := mut []int{n, 1}\n    mut s := m\n    s = s[0:1]\n    a.n = len(s)\n}\n\nfunc incrEscUse(n int) int {\n    mut w := IncrEW{n: 0}\n    incrEsc(mut w, n)\n    return w.n\n}\n' >> "$T/$L" ;;
        esc-pad) sed -i '0,/^func /s//func incrPad4() int {\n    return 4\n}\n\nfunc /' "$T/$L" ;;
        esc-fix) sed -i 's|^    s = s\[0:1\]$|    s = append(s, 2)|' "$T/$L" ;;
        fwd) printf '\ntype IncrFS struct {\n    k int\n}\n\nfunc incrFwdG(st mut IncrFS, m mut map[int]int, e int) int {\n    m[e] = st.k\n    if e > 0 {\n        return incrFwdG(mut st, mut m, e - 1)\n    }\n    return st.k\n}\n\nfunc incrFwdMid(st mut IncrFS, m mut map[int]int, e int) int {\n    return incrFwdG(mut st, mut m, e)\n}\n\nfunc incrFwdTop(st mut IncrFS, e int) int {\n    mut m := mut map[int]int{}\n    return incrFwdMid(mut st, mut m, e)\n}\n' >> "$T/$L" ;;
        fwd-flip) sed -i 's|^        return incrFwdG(mut st, mut m, e - 1)$|        return st.k + 1|' "$T/$L" ;;
        fwd-back) sed -i 's|^        return st.k + 1$|        return incrFwdG(mut st, mut m, e - 1)|' "$T/$L" ;;
        # 脱糖の拒否の値と再生（タスク2 R3 — report-1266）: 拒否 → 前に字句を足す（拒否のDefは当たり — 値から位置を付け直して再生）→ 直す
        dlen) printf '\nfunc incrDLen(s string) int {\n    return len(s)\n}\n' >> "$T/$L" ;;
        dlen-pad) sed -i '0,/^func /s//func incrPad2() int {\n    return 2\n}\n\nfunc /' "$T/$L" ;;
        dlen-fix) sed -i 's|^    return len(s)$|    return len(bytes(s))|' "$T/$L" ;;
        # 2 つ目の位置（NonExhaustive の missing — 型宣言の項目の中）
        dnex) printf '\ntype IncrU union {\n    IA {}\n    IB { n int }\n}\n\nfunc incrDNex(v IncrU) int {\n    mut r := 0\n    switch v {\n    case IB{n}: r = n\n    }\n    return r\n}\n' >> "$T/$L" ;;
        dnex-pad) sed -i '0,/^func /s//func incrPad3() int {\n    return 3\n}\n\nfunc /' "$T/$L" ;;
        dnex-fix) sed -i 's|^    case IB{n}: r = n$|    case IB{n}: r = n\n    case IA{}: r = 1|' "$T/$L" ;;
        # 共有のインスタンスの本体の拒否: 使い手 2 つ → 作り手（最初の使い手）が使うのをやめる（当たりの使い手の拒否の値が再生されるか）→ 直す
        dinst) printf '\nfunc incrDGen[T](x T) int {\n    s := "${x}"\n    return len(s)\n}\n\nfunc incrDU1(n int) int {\n    return incrDGen(n)\n}\n\nfunc incrDU2(n int) int {\n    return incrDGen(n) + 1\n}\n' >> "$T/$L" ;;
        dinst-drop) sed -i '/^func incrDU1/{n;s|    return incrDGen(n)|    return n|}' "$T/$L" ;;
        dinst-fix) sed -i '/^func incrDGen/,/^}/s|^    return len(s)$|    return len(bytes(s))|' "$T/$L" ;;
        # 全部の型付けの γ（タスク2 R4 — checkのanalyzerがbuildの書いた区画を読む）: bld = 配置先へbuild（γ を書く — 編集なし）・aerr = analyzerだけが
        # 拒否する（build は通る — γ の当たりの package でも指摘が出るか）・frz = freeze の違反（build も拒否 — 外れの package の規則を飛ばさないか）・
        # dep-decl = 依存の宣言の相を動かす（依存する package の鍵 K1）・listat-sem = 長さの同じ本体の編集（γ と parse の木の鍵）
        bld) ;;
        aerr) printf '\n@effects(!io)\nfunc IncrEff(x int) int {\n    println(x)\n    return x\n}\n' >> "$T/ast/ast.sober" ;;
        aerr-fix) sed -i 's|^@effects(!io)$|@effects(io)|' "$T/ast/ast.sober" ;;
        frz) printf '\nfunc incrFrz() int {\n    mut xs := mut []int{1, 2}\n    ys := freeze(xs)\n    xs[0] = 9\n    return ys[0]\n}\n' >> "$T/elf/elf.sober" ;;
        frz-fix) sed -i 's|^    xs\[0\] = 9$|    _ = xs[0]|' "$T/elf/elf.sober" ;;
        dep-decl) sed -i '0,/^func /s//func TyDepExtra(x int) int {\n    return x + 2\n}\n\nfunc /' "$T/ast/ast.sober" ;;
        # ast-body が先に同じ行を [1 + l + i] へ書き換える — どちらの形でも同じ長さの編集にする
        listat-sem) sed -i 's|^    return t.data\[l + 1 + i\]$|    return t.data[l + 2 + i]|; s|^    return t.data\[1 + l + i\]$|    return t.data[2 + l + i]|' "$T/ast/ast.sober" ;;
        # 省略可の匿名関数型の関数の定義 + 省略の呼び出し点 → 渡す呼び出し点（loader のソースは変わらず、脱糖後の木に F$z… が生える — 鍵 K1 のソースの要約）
        optfn-def) printf '\nfunc OptRun(n int, put (func(b []byte) error?)?) int {\n    return n\n}\n' >> "$T/loader/loader.sober"
            sed -i '/^func main() int {$/a\    a50, e50 := os.Args()\n    if e50 == nil \&\& len(a50) > 50 {\n        println(loader.OptRun(1))\n    }' "$T/app/main.sober" ;;
        optfn-site) sed -i '/^func main() int {$/a\    a51, e51 := os.Args()\n    if e51 == nil \&\& len(a51) > 51 {\n        println(loader.OptRun(2, put: (b []byte) => { nil }))\n    }' "$T/app/main.sober" ;;
        # 値の位置のラムダの関数がmainから届く ↔ 届かない（capLiveのフラグ — 親のPlanDefsが作って子へ渡す・report-1272）: reach = 定義 + mainが呼ぶ
        # （扉の監査 =2 — 外れの Def の脱糖が全部の木の名前の解決を読まない）→ reach-drop = main の呼び出しだけを外す（検証 =1 — 当たりの値が届き方に依らない）
        reach) printf '\ntype IncrLess func(a int, b int) bool\n\ntype IncrOrd struct {\n    less IncrLess\n}\n\nfunc incrAsc() IncrOrd {\n    return IncrOrd{less: (a int, b int) => a < b}\n}\n\nfunc IncrAscUse() int {\n    o := incrAsc()\n    return if o.less(1, 2) { 1 } else { 0 }\n}\n' >> "$T/$L"
            sed -i '/^func main() int {$/a\    a52, e52 := os.Args()\n    if e52 == nil \&\& len(a52) > 52 {\n        println(lower.IncrAscUse())\n    }' "$T/app/main.sober" ;;
        reach-drop) sed -i '/^    a52, e52 := os.Args()$/,+3d' "$T/app/main.sober" ;;
        *) echo "incrcheck: unknown edit $1" >&2; exit 2 ;;
    esac
}
EDITS=${INCR_EDITS:-base body sig type rej rej-pad fix lam lam-fix inst inst-drop inst-fix exp exp-rej exp-fix callee callee-sig callee-fix esc esc-pad esc-fix fwd fwd-flip fwd-back dlen dlen-pad dlen-fix dnex dnex-pad dnex-fix dinst dinst-drop dinst-fix bld aerr bld aerr-fix frz frz-fix bld dep-decl listat-sem optfn-def bld optfn-site reach reach-drop none}
[ "$MODE" = ex ] && EDITS=
VFY=" ${INCR_VFY:-sig esc fwd-flip fwd-back dinst-drop listat-sem optfn-site reach reach-drop none} "
# 扉の監査（SOBER_CACHE_VERIFY=2 — 外れのDefの脱糖が読んだ項目 ∈ 鍵の届く集合・外は `cache: door outside` で落ちる）のステージ: 冷のbaseは全Defが外れ
AUD=" ${INCR_AUD:-base fwd reach} "
# 木の中身のハッシュ（相対パス + 中身）
treehash() {
    (cd "$1" && find . -type f -print0 | sort -z | xargs -0 sha256sum | sha256sum | cut -c1-64)
}
# runck <木> <出力> <env…>: check の stdout / stderr（当否の行を除く）/ 終了コード
runck() {
    local T=$1 o=$2 ec=0
    shift 2
    ( cd "$T" && env "$@" "$C" check app ) > "$o" 2> "$o.err" || ec=$?
    grep -v '^cache: check-' "$o.err" >> "$o"
    echo "exit=$ec" >> "$o"
}
# ステージごとのoff（キャッシュなしの基準のcheck — W1・本来のパス）の先取り（incrcheck高速化タスクR1 — report-1280）: offは配置先を使わずステージの木
# （baseにeditを積んだ木）だけで決まるので、ステージの木のコピーを先に作って全ステージのoffを並列に走らせても比較の相手は同じバイト列（テストの強さは不変）。
# 温のチェーンは従来どおり直列で、ステージkの比較の前にoff_kの完了を待つ。同時数 = INCR_PJ（既定 = JOBS・最低2）
# offはW1（CPUはW8の3/4・wallは4倍）— 温のチェーンに追いつくよう同時数はJOBSの2倍。Wの食い違いの照合は温のW1 / W8の巡回で半分のステージに残る
PJ=${INCR_PJ:-$(( ${JOBS:-4} * 2 ))}
[ "$PJ" -lt 2 ] && PJ=2
pre_off() {
    local P=$W/pre/compiler k=0 e
    mkdir -p "$W/pre" "$W/offs"
    cp -r src/compiler "$P"
    cp -r src/std "$P/std"
    # 木が前のステージと同じステージ（bld・none・直して戻るステージ）のoffは同じバイト列 — 木の中身のハッシュで先のステージのoffをコピーする
    local -A seen=()
    local h
    for e in $EDITS; do
        edit "$e" "$P"
        h=$(treehash "$P")
        if [ -n "${seen[$h]:-}" ]; then
            ( j=${seen[$h]}; while [ ! -e "$W/offs/$j.done" ]; do sleep 0.1; done; cp "$W/offs/$j" "$W/offs/$k"; touch "$W/offs/$k.done" ) &
            k=$((k + 1))
            continue
        fi
        seen[$h]=$k
        while [ "$(jobs -rp | wc -l)" -ge "$PJ" ]; do wait -n || true; done
        rm -rf "$W/snap$k"
        mkdir -p "$W/snap$k"
        cp -r "$P" "$W/snap$k/compiler"
        ( runck "$W/snap$k/compiler" "$W/offs/$k" SOBER_WORKERS=1 SOBER_CHECK_CACHE=0; rm -rf "$W/snap$k"; touch "$W/offs/$k.done" ) &
        k=$((k + 1))
    done
    wait
}
if [ -n "$EDITS" ]; then
    pre_off &
fi
k=0
for e in $EDITS; do
    h0=$(treehash "$A")
    edit "$e" "$A"
    edit "$e" "$B"
    # 木を変えない編集はステージの意味を失う（前の編集が同じ行を書き換えた等）— base・none・bld以外は赤
    case "$e" in
        base|none|bld) ;;
        *) [ "$(treehash "$A")" != "$h0" ] || { bad=$((bad + 1)); echo "incrcheck: FAIL edit $e did not change the tree"; } ;;
    esac
    # bld: 格納場所へbuild（γ・parseの木を書く — 拒否の木なら書かない。結果は見ない）
    [ "$e" = bld ] && ( cd "$A" && SOBER_CACHE=$CC SOBER_BUILD_CACHE=1 SOBER_WORKERS=8 "$C" build app -o "$W/bld.elf" > /dev/null 2>&1 )
    while [ ! -e "$W/offs/$k.done" ]; do sleep 0.1; done
    cp "$W/offs/$k" "$W/off"
    w=$(( k % 2 == 0 ? 1 : 8 ))
    T=$A; pn=a
    [ $(( (k / 2) % 2 )) = 1 ] && T=$B && pn=alt
    v=0
    case "$VFY" in *" $e "*) v=1 ;; esac
    case "$AUD" in *" $e "*) v=2 ;; esac
    runck "$T" "$W/warm" SOBER_WORKERS=$w SOBER_CACHE=$CC SOBER_CHECK_CACHE=1 SOBER_CACHE_STAT=1 SOBER_CACHE_VERIFY=$v
    st=same
    cmp -s "$W/off" "$W/warm" || st=DIFF
    m=$(awk '/^cache: check-def / { split($3, a, "/"); printf "%d/%d", a[2] - a[1], a[2]; exit }' "$W/warm.err")
    g=$(awk '/^cache: check-gamma / { print " gamma=" $3; exit }' "$W/warm.err")
    echo "incrcheck $e W$w $pn vfy=$v warm=$st miss=${m:-?}$g $(head -c 50 "$W/off" | tr '\n' ' ')"
    if [ $st != same ] || [ -z "$m" ]; then
        bad=$((bad + 1))
        diff "$W/off" "$W/warm" | head -6
        grep -m3 'stale\|door outside\|readback' "$W/warm.err"
    fi
    k=$((k + 1))
done
if [ "${INCR_SELF_ONLY:-0}" != 1 ] && [ "$MODE" != self ]; then
    # cold = 冷で書く（扉の監査 =2 — 例題の全数で外れの Def の読み ∈ 鍵の届く集合・report-1271 / 1272）・warm = 検証 =1（当たりも作り直して比較）・replay = 当たりをそのまま使う（脱糖の拒否の値の再生 — R3）
    # gamma = 題材ごとに格納場所へbuildしてからcheck（analyzerの全部の型付けがbuildの書いた γ を読む — タスク2 R4。buildが通る負例〔analyzer
    # だけが拒否〕で当たりのpackageの指摘が出るか。検証 =1の γ の照合は自己のチェーンのlistat-sem / optfn-site / noneが見る）
    # gamma は再生の後の配置先（$W/cv）をそのまま読む（冷・温・再生が書いたパックの併合の後の形）。後ろの既定のパスの相（配置先 $W/cvd）と
    # domkeep（$D/c）は $W/cv を読まないので、gamma を背景で起動して並べる（gamma の入力は前と同じ）
    GP=
    for ph in cold warm replay gamma; do
        if [ $ph = gamma ]; then
            ( if CV_BUILD=1 SOBER_BUILD_CACHE=1 STAGE2=$C SOBER_CACHE=$W/cv SOBER_CHECK_CACHE=1 SOBER_CACHE_VERIFY=0 scripts/checkverdict.sh > "$W/cvg.log" 2>&1; then
                  echo "incrcheck examples gamma: $(tail -1 "$W/cvg.log")"
              else
                  echo "incrcheck examples gamma: FAIL"
                  grep -m5 '^FAIL' "$W/cvg.log"
                  touch "$W/cvg.fail"
              fi ) > "$W/cvg.out" &
            GP=$!
            continue
        fi
        v=0
        [ $ph = cold ] && v=2
        [ $ph = warm ] && v=1
        b=0
        [ $ph = gamma ] && b=1
        if CV_BUILD=$b SOBER_BUILD_CACHE=1 STAGE2=$C SOBER_CACHE=$W/cv SOBER_CHECK_CACHE=1 SOBER_CACHE_VERIFY=$v scripts/checkverdict.sh > "$W/cv.log" 2>&1; then
            echo "incrcheck examples $ph: $(tail -1 "$W/cv.log")"
        else
            bad=$((bad + 1))
            echo "incrcheck examples $ph: FAIL"
            grep -m5 '^FAIL' "$W/cv.log"
        fi
    done
    # default = 既定のパス（SOBER_CHECK_CACHEもSOBER_CHECK_REPLAYも指定しない — 既定on）: 抜き取りの題材を新しい格納場所で冷 → 温。
    # 冷が格納場所に書いたこと（既定でon）と、温（答えの再生が当たる）の判定がゴールデンと一致することを見る。関数単位キャッシュの全数の照合は上の相
    for ph in cold warm; do
        if env -u SOBER_CHECK_CACHE -u SOBER_CHECK_REPLAY CV_SAMPLE=eighth STAGE2=$C SOBER_CACHE=$W/cvd scripts/checkverdict.sh > "$W/cvd.log" 2>&1; then
            echo "incrcheck examples default-$ph: $(tail -1 "$W/cvd.log")"
        else
            bad=$((bad + 1))
            echo "incrcheck examples default-$ph: FAIL"
            grep -m5 '^FAIL' "$W/cvd.log"
        fi
        if [ $ph = cold ] && [ "$(find "$W/cvd" -type f 2> /dev/null | wc -l)" = 0 ]; then
            bad=$((bad + 1))
            echo "incrcheck examples default-cold: FAIL the check cache is not on by default (nothing written to SOBER_CACHE)"
        fi
    done
    wait "$GP"
    cat "$W/cvg.out"
    [ -e "$W/cvg.fail" ] && bad=$((bad + 1))
    # domain の脱出の被覆（diag.Par kind 39 — 健全性の規則が増分のキャッシュの当たり外れに依らないこと）: 作る側（main — pg.OpenPool の k）は
    # γ の当たりのまま、受け取る側の package（keep）だけを規則 2 を破る本体に編集して温の build と check — 冷の check と同じ拒否であること
    D=$W/domkeep
    mkdir -p "$D/testdata/domkeep" "$D/testdata/checkneg"
    cp -r testdata/domkeep/keep "$D/testdata/domkeep/"
    cp -r testdata/checkneg/domain_keep "$D/testdata/checkneg/"
    sed 's/^    out = append(out, p)$/    _ = len(out)/' testdata/domkeep/keep/keep.sober > "$D/testdata/domkeep/keep/keep.sober"
    ( cd "$D" && SOBER_CACHE=$D/c SOBER_BUILD_CACHE=1 "$C" build testdata/checkneg/domain_keep -o "$D/ok" > /dev/null 2>&1 ) || { bad=$((bad + 1)); echo "incrcheck domkeep: FAIL base build"; }
    cp testdata/domkeep/keep/keep.sober "$D/testdata/domkeep/keep/keep.sober"
    want=$(cd "$D" && SOBER_CHECK_CACHE=0 "$C" check testdata/checkneg/domain_keep 2>&1 | head -1)
    gotb=$(cd "$D" && SOBER_CACHE=$D/c SOBER_BUILD_CACHE=1 "$C" build testdata/checkneg/domain_keep -o "$D/bad" 2>&1 | head -1)
    gotc=$(cd "$D" && SOBER_CACHE=$D/c SOBER_CHECK_CACHE=1 SOBER_CHECK_REPLAY=0 "$C" check testdata/checkneg/domain_keep 2>&1 | grep -v '^cache:' | head -1)
    case "$want" in *"outlives the scope"*) ;; *) bad=$((bad + 1)); echo "incrcheck domkeep: FAIL cold check is not kind 39: $want" ;; esac
    if [ "$gotb" = "$want" ] && [ "$gotc" = "$want" ]; then
        echo "incrcheck domkeep: warm build + check match the cold check (kind 39 with the maker package hit)"
    else
        bad=$((bad + 1))
        echo "incrcheck domkeep: FAIL warm build: $gotb / warm check: $gotc"
    fi    # checkとbuildを交互に回しても、互いの値を世代ごと捨てない（世代の大きさのしきい値は書き手ごとの満杯の和の4倍）。床を1 MiBにして、
    # 小さい例題でもしきい値に届かせる。2回目のcheckとbuildが、1回目の値に当たること（判定やELFが正しいだけでは見えない — 当否を見る）
    D=$W/alt
    mkdir -p "$D/examples"
    cp examples/web_server_hello.sober "$D/examples/"
    alt=""
    for s in check build check build; do
        if [ $s = check ]; then
            r=$(cd "$D" && env -u SOBER_CHECK_REPLAY SOBER_CACHE=$D/c SOBER_CACHE_STAT=1 SOBER_CACHE_FLOOR=1 "$C" check examples/web_server_hello.sober 2>&1 > /dev/null | grep -o 'check-replay [0-9]*/[0-9]*')
        else
            r=$(cd "$D" && env -u SOBER_CHECK_REPLAY SOBER_CACHE=$D/c SOBER_CACHE_STAT=1 SOBER_CACHE_FLOOR=1 SOBER_BUILD_CACHE=1 "$C" build examples/web_server_hello.sober -o "$D/x" 2>&1 > /dev/null | grep -o 'build-replay [0-9]*/[0-9]*')
        fi
        alt="$alt${alt:+ · }$r"
    done
    if [ "$alt" = "check-replay 0/1 · build-replay 0/1 · check-replay 1/1 · build-replay 1/1" ]; then
        echo "incrcheck alternate: check and build share a generation without dropping each other ($alt)"
    else
        bad=$((bad + 1))
        echo "incrcheck alternate: FAIL the second check or build missed ($alt — want 0/1, 0/1, 1/1, 1/1)"
    fi
fi
if [ $bad = 0 ]; then
    echo "incrcheck: ok"
else
    echo "incrcheck: FAIL $bad"
    exit 1
fi
