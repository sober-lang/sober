#!/usr/bin/env bash
# 後続ステージの関数キャッシュのstaleの検査（段階3 R3-b — report-1194 6 節2・report-1199 2 節・report-1201）: 1つの温めた配置先（SOBER_BUILD_CACHE=1）に
# 編集の列を「積み重ねて」当て、各ステージの温のbuildのELFがキャッシュなしのbuildのELFとバイトで一致すること。
#   自己buildのチェーン: base（冷）→ 編集を1つずつ積む（shift … fnval）→ none（同じ木のビルドし直し — ほぼ全部当たり）→ compiler-swap（出力の違う
#     コンパイラC' で同じ配置先 — 世代の鍵が分かれて全部外れ）。基準（off）は毎ステージW8・seed 0・本来のパスでビルドし、温は (W ∈ {1, 8}) ×
#     (SOBER_HASH_SEED ∈ {0, 7}) × (パス ∈ {本来の木 + 相対のentry, 長い別パスのコピー + 絶対パスのentry}) の8組をステージごとに巡回する（掛け算に
#     しない — 出力はW・seed・パスに依らないので、基準と組が違うこと自体も毎ステージ見ている）。検証モード（SOBER_CACHE_VERIFY=1 — staleを特定）は
#     途中の2ステージと最後の編集のステージ
#   progenのチェーン: ジェネレータ（fuzz/progen）のシード1〜Kのprogramを1つの配置先に順に当てる（題材をまたいだ当たり — 乱数の形の編集）
#   例題 + bench: 配置先を全題材で1つにしてoff（W8）/ 冷（W1）/ 温（W8）/ 検証（W1）（既定は例題4本に1本 — `--every` で全数）
# 出力 = 1ステージ1行（`incrbuild <段> W<w> s<seed> <path> warm=same|DIFF miss=α a/n β1 b/n β2 c/n γ d/n`）。外れの数は当否の記録（SOBER_CACHE_STAT=1）から
# 使い方: scripts/incrbuild.sh [--every] [--self | --ex] — 長い（全部で約 4 分）。背景で回して出力をファイルで読む
#   --self = 自己のチェーンだけ（拒否のステージと compiler-swap を含む — 入力はコンパイラと std と道具だけ）・--ex = 例題 + bench と progen だけ。
#   gates は2つのゲート（incrbuild_self / incrbuild_ex）に分けて並べる: 例題・testdata・bench だけのコミットでは自己のチェーンが記録に当たる（incrcheck と同じ分け方）
# ミューテーションの検査（scripts/incrmut.sh）のオプション: INCR_COMPILER = 試すコンパイラ・INCR_SRC = compiler-swapのC' の素の木（compiler/* + std — 既定src/）・
# INCR_EDITS = 自己のチェーンの編集の列（既定は下のEDITS）・INCR_VFY = 検証モードのステージ・INCR_SWAP=0でcompiler-swapを外す・INCR_SELF_ONLY=1でprogenと例題を外す
set -uo pipefail
# 答えの再生は切る（この検査は関数単位キャッシュの当否を見る）
export SOBER_CHECK_REPLAY=0
cd "$(dirname "$0")/.."
source scripts/gatelib.sh
ROOT=$PWD
every=0
MODE=both
for a in "$@"; do
    case "$a" in
        --every) every=1 ;;
        --self) MODE=self; export INCR_SELF_ONLY=1 ;;
        --ex) MODE=ex ;;
        *) echo "incrbuild: unknown argument $a" >&2; exit 2 ;;
    esac
done
scripts/stage2.sh --quiet || exit 1
C=${INCR_COMPILER:-$ROOT/out/stage2/sober2}
# 作業の置き場は木のout/tmp（ディスク）に置く。木と格納場所が1回で数GBになり、/tmp（tmpfs）ではメモリを使う。out/はリポジトリの管理の外
mkdir -p "$ROOT/out/tmp"
W=$(mktemp -d "$ROOT/out/tmp/incrbuild.XXXXXX")
trap '[ -n "${EXP:-}" ] && kill "$EXP" 2> /dev/null; rm -rf "$W"' EXIT
# gatesのSOBER_VERIFY=each（ステージごとのIRの検証器）はキャッシュのパスに入らない — 検査はキャッシュのパスそのものを見るので外す
unset SOBER_SELF_KEY SOBER_CACHE_VERIFY SOBER_BUILD_CACHE SOBER_VERIFY
# 宣言の木の経路（D2 — lower/declfacts.sober）: INCR_PKG_DECL=1 なら格納場所を使うビルドを速い経路 + 宣言の木の経路 + 照合（全体の経路と出力をバイトで比べる）で回す
if [ "${INCR_PKG_DECL:-0}" = 1 ]; then
    export SOBER_PKG_FIN=1 SOBER_PKG_DECL=1 SOBER_PKG_DECL_CHECK=1
fi
# 基準（off）のbuildは切のパス（キャッシュは既定on — 配置先のbuildはSOBER_BUILD_CACHE=1を明示する）
export SOBER_BUILD_CACHE=0
ulimit -s unlimited
A=$W/a/compiler
B=$W/alt/a/much/longer/path/than/before/compiler
mkdir -p "$W/a" "$(dirname "$B")"
cp -r src/compiler "$A"
cp -r src/std "$A/std"
cp -r "$A" "$B"
bad=0
# 例題 + bench の題材の列（既定は例題 4 本に 1 本 — --every で全数）。同じ題材は最初の1回だけにする:
# 基準のELF（$W/pre/x0-<題材>.elf）は題材の名前で1つなので、2回目の exone は1回目が mv した後のファイルを探し、前の題材の ELF と比べてしまう
exlist() {
    exlist0 | awk '!seen[$0]++'
}
exlist0() {
    local f j=0
    # 下ろす呼び手 × 捨てた呼び先の列（testdata/incrm71 — std の deflate の写しの package だけが外れ、std/binary が当たって MatchLen を捨てる）
    echo testdata/incrm71/viastd
    echo testdata/incrm71/viacopy
    # domOnがpackageとimportの閉包で決まり、Defの外だけがプログラム全体の値のとき、domainを使うプログラムと使わないプログラムが同じpackageの束を共有できること（両方の向き）
    echo testdata/incrdom/a
    echo testdata/incrdom/b
    echo testdata/incrdom/b2
    echo testdata/incrdom/a2
    # 前の例題が置いた束の要約の事実が、関数を回る順に依らないこと（regionFlow の「確保を返しうるか」— 呼び手の並びがプログラムで変わる組）
    echo examples/http_client_session.sober
    echo examples/web_server_hello.sober
    # 束のバイトが package の番号の順に依らないこと（総称の実体を置く package が2つあり、番号の順が入口のプログラムで入れ替わる組）
    echo examples/json_merged.sober
    echo examples/json_slice_root.sober
    # 名前付き関数型の値のenvのunion（プログラム全体のラムダの捕捉の形で決まる）が、Fを受けるpackageの束の鍵に入っていること（両方の向き）
    echo testdata/incrfnu/a
    echo testdata/incrfnu/b
    echo testdata/incrfnu/b2
    echo testdata/incrfnu/a2
    # std/http/server（名前付き関数型 Handler・Before・Stream）の束: http_h2c が置いた束を http_hello が使う組
    echo examples/http_h2c.sober
    echo examples/http_hello.sober
    # ハンドラがmainのstructを値で捕捉する組（testdata/incrval）: mainに関数を足すだけ（a → e — 束が当たる側）と、欄を足す・型を変える・順を入れ替える（e → b → c → d）
    echo testdata/incrval/a
    echo testdata/incrval/e
    echo testdata/incrval/b
    echo testdata/incrval/c
    echo testdata/incrval/d
    for f in examples/*.sober bench/*/main.sober; do
        case "$f" in
            examples/*) if [ "$every" = 0 ] && [ $((j % 4)) != 0 ]; then j=$((j + 1)); continue; fi; j=$((j + 1)) ;;
        esac
        echo "$f"
    done
}
# 当否の印字 → `miss=α a/n β1 b/n β2 c/n γ d/n P e/n`（a = 外れの数・γ = TypeAllのpackageの区画 — 段階5 R2・P = parseのファイル — 段階5 R4）
missof() {
    awk '/^cache: alpha / { split($3, a, "/"); split($5, b, "/"); split($7, c, "/"); split($9, d, "/"); split($11, e, "/"); printf "miss=α %d/%d β1 %d/%d β2 %d/%d γ %d/%d P %d/%d", a[2] - a[1], a[2], b[2] - b[1], b[2], c[2] - c[1], c[2], d[2] - d[1], d[2], e[2] - e[1], e[2] }
        /^cache: pkg / { split($3, g, "/"); l = ""; t = ""; for (i = 4; i <= NF; i++) { if ($i ~ /^leak=/) { l = substr($i, 6) } else if ($i ~ /^topmiss=/) { t = substr($i, 9) } }; printf " pkg %d/%d leak %s topmiss %s", g[2] - g[1], g[2], l, t }
        END { printf "\n" }' "$1"
}
# 編集（$1 = 編集・$2 = 木の compiler/）。編集は積み重なる — 前の編集の後の木に当てる
edit() {
    local T=$2
    case "$1" in
        shift) sed -i '1i // shift\n// shift\n' "$T/lower/lower.sober" "$T/ast/ast.sober" ;;
        dead) sed -i '0,/^    return nil$/s//    _ = 0\n    return nil/' "$T/lower/lower.sober" ;;
        listat-sem) sed -i 's|^    return t.data\[l + 1 + i\]$|    return t.data[l + 2 + i]|' "$T/ast/ast.sober" ;;
        xfixadd-sem) sed -i '/^func xFixAdd/,/^}/s|table.Push(mut fx, at)|table.Push(mut fx, at + 1)|' "$T/lower/x86.sober" ;;
        panic-add) sed -i '/^func main() int {$/a\    a20, e20 := os.Args()\n    if e20 == nil \&\& len(a20) > 20 \&\& 100 / (len(a20) - 21) == 1 {\n        return 3\n    }' "$T/app/main.sober" ;;
        # 子から呼ぶ再帰の関数finStepはpure-flipの前後でIRが変わらず、検査点のフラグ（純な子から届くか）だけが変わる — 鍵のcutInsertの2 bitを
        # 落としたミューテーション（incrmut m3）が古い成果物を当てる題材（題材のループは最適化で消えうるので、消えない再帰の入口に置く）
        lambda-add) sed -i '/^    rs, cerr := task.Map(finFiles(n), (f) => checksOne(cx, pp, ixs, pnames, f, die))$/a\    if n < 0 {\n        xs0, e0 := task.Map(finFiles(0), (f) => finStep(f))\n        if e0 != nil || len(xs0) > 99 {\n            return noHit(), false\n        }\n    }' "$T/loader/finpar.sober"
            printf '\nfunc finStep(n int) int {\n    if n <= 0 {\n        return 0\n    }\n    return n + finStep(n - 1)\n}\n' >> "$T/loader/finpar.sober" ;;
        # spawnの子（lambda-addの子）の純性が変わる: stdoutに書く子になる（cutPatchの旗・cutInsertのフラグ — β の鍵の2 bit）
        pure-flip) sed -i 's|^        xs0, e0 := task.Map(finFiles(0), (f) => finStep(f))$|        xs0, e0 := task.Map(finFiles(0), (f) => { println("p"); finStep(f) })|' "$T/loader/finpar.sober" ;;
        # 関数を値として渡す（番地を取られる関数 — xAddrのフラグが変わり、呼び手の呼び出し規約が変わる — β の鍵の番地取りのbit）
        addr-add) sed -i '0,/^    bv := lower.BcOpen(bd)$/s//    bv := lower.BcOpen(bd)\n    if cli.Bool(cl, Typer) \&\& cli.Bool(cl, TyperDiff) {\n        fv := parentOf\n        println(fv("a\/b"))\n    }/' "$T/app/cmd_build.sober" ;;
        fnval) sed -i '/^func main() int {$/a\    a40, e40 := os.Args()\n    if e40 == nil \&\& len(a40) > 40 {\n        la := strings.HasPrefix\n        println(la("ab", "a"))\n    }' "$T/app/main.sober" ;;
        # 組み立ての const（const 拡張 — report-1270）: package ast の公開の string / slice の const を main が引く → 中身の編集（ELF が変わる）
        cconst-add) printf '\nconst IncrName = "abc"\n\nconst IncrTab = []int{1, 2}\n' >> "$T/ast/ast.sober"
            sed -i '/^func main() int {$/a\    a60, e60 := os.Args()\n    if e60 == nil \&\& len(a60) > 60 {\n        println(ast.IncrName, ast.IncrTab[1])\n    }' "$T/app/main.sober" ;;
        cconst-edit) sed -i 's|^const IncrName = "abc"$|const IncrName = "abcd"|; s|^const IncrTab = \[\]int{1, 2}$|const IncrTab = []int{1, 2, 3}|' "$T/ast/ast.sober" ;;
        # 段階5 R3（γ の鍵の成分を1つずつ揺らす — report-1228 4.5）: 依存の宣言（astの頭に関数 — 宣言の相の記録の序数がずれ、依存するpackageの
        # 区画の値が変わる）
        dep-decl) sed -i '0,/^func /s//func TyDepExtra(x int) int {\n    return x + 2\n}\n\nfunc /' "$T/ast/ast.sober" ;;
        # 省略可の匿名関数型の関数（optfn）: 定義 + 省略の呼び出し点 → 渡す呼び出し点を足す（loader のソースは変わらず、脱糖後の木に F$z… が生える）
        optfn-def) printf '\nfunc OptRun(n int, put (func(b []byte) error?)?) int {\n    return n\n}\n' >> "$T/loader/loader.sober"
            sed -i '/^func main() int {$/a\    a50, e50 := os.Args()\n    if e50 == nil \&\& len(a50) > 50 {\n        println(loader.OptRun(1))\n    }' "$T/app/main.sober" ;;
        optfn-site) sed -i '/^func main() int {$/a\    a51, e51 := os.Args()\n    if e51 == nil \&\& len(a51) > 51 {\n        println(loader.OptRun(2, put: (b []byte) => { nil }))\n    }' "$T/app/main.sober" ;;
        # 型の別名（package の仕上げの値 — 下流の木は別名の向き先で決まる）: ast に別名と向き先2つ・loader が別名を使う → 向き先だけを変える
        # （loader のソースは変わらず、依存の宣言の木だけが変わる）
        alias-def) printf '\ntype IncrAlA struct {\n    n int\n}\n\ntype IncrAlB struct {\n    n int\n}\n\ntype IncrAl = IncrAlA\n' >> "$T/ast/ast.sober"
            printf '\nfunc incrAl(x ast.IncrAl) int {\n    return x.n\n}\n' >> "$T/loader/loader.sober" ;;
        alias-flip) sed -i 's|^type IncrAl = IncrAlA$|type IncrAl = IncrAlB|' "$T/ast/ast.sober" ;;
        # error 型の追加（errv の番号 — 全体の S 類）
        err-add) printf '\n// TyBenchErr は incrbuild の error 型の追加\ntype TyBenchErr error {\n    at Pos\n}\n' >> "$T/diag/diag.sober" ;;
        # 名前付き関数型の展開（Init の合成の節）: ast に型と受け手・main から名前付き関数を渡す
        nfn-add) printf '\ntype TyGen func(n int) int\n\ntype TyGenBox struct {\n    g TyGen\n}\n\nfunc TyGenRun(b TyGenBox) int {\n    return b.g(3)\n}\n' >> "$T/ast/ast.sober"
            printf '\nfunc tyDbl(n int) int {\n    return n * 2\n}\n' >> "$T/app/main.sober"
            sed -i '/^func main() int {$/a\    a52, e52 := os.Args()\n    if e52 == nil \&\& len(a52) > 52 {\n        println(ast.TyGenRun(ast.TyGenBox{g: tyDbl}))\n    }' "$T/app/main.sober" ;;
        # importの追加 / 削除（importの推移的な依存が変わる）
        import-add) sed -i 's|^import "std/builder"$|import "std/builder"\nimport "std/hex"|' "$T/elf/elf.sober"
            printf '\nfunc TyHex(b []byte) string {\n    return hex.Format(b)\n}\n' >> "$T/elf/elf.sober" ;;
        import-del) sed -i '/^import "std\/hex"$/d; /^func TyHex(b \[\]byte) string {$/,/^}$/d' "$T/elf/elf.sober" ;;
        # 呼び先から伝わる事実だけが変わる組: fact-add = 葉 elf.FactLeaf（regionを開く — 展開されない）と、それを呼ぶ lower.FactMid（mainから届く）。
        # fact-flip = 葉の終わりの場合で印字する — FactMidの機械語と鍵は変わらず、呼び先から伝わる「純でないか・stdoutに書くか」だけが変わる。
        # 番地を取られる関数からは届かない（境の要約の鍵の、推移的なimportの要約のハッシュが運ぶ — incrmut m31）
        fact-add) printf '\nfunc FactLeaf(n int) int {\n    mut xs := mut []int{}\n    for i <- iter.Range(0, n) {\n        xs = append(xs, i * 3)\n    }\n    mut s := 0\n    for x <- xs {\n        s += x\n    }\n    if s < 0 {\n        return s * 0\n    }\n    return s\n}\n' >> "$T/elf/elf.sober"
            printf '\nfunc FactMid(n int) int {\n    return elf.FactLeaf(n) + 1\n}\n' >> "$T/lower/x86.sober"
            sed -i '/^func main() int {$/a\    a70, e70 := os.Args()\n    if e70 == nil \&\& len(a70) > 70 {\n        println(lower.FactMid(len(a70)))\n    }' "$T/app/main.sober" ;;
        fact-flip) sed -i 's|^        return s \* 0$|        println("leaf")\n        return 0|' "$T/elf/elf.sober" ;;
        # 字句の位置だけをずらす（lower/x86.soberの最初の関数の前にconst — 後ろのpanicの点の字句が動く。関数ごとのβ2の鍵は変わらず、束の事象の列だけが変わる）
        tokshift) sed -i '0,/^func /s//const IncrTokPad = 1\n\nfunc /' "$T/lower/x86.sober" ;;
        # 依るpackage（app — どこからもimportされない）だけの編集（工程Bの手順3 — report-cold-9の追記のe0〜e5の形）: appの外の束はK0で当たり、
        # 照合（3a — 束の鍵）に落ちた束（上からの事実の変化）だけが外れる。dep-e0 = stdの関数を定数でない実引数で・dep-e2 = 定数の実引数で・
        # dep-e5 = 同じ関数を違う定数で10通り（特化の上限）・dep-e3 = 純な子のtaskからstd/stringsの関数（検査点の到達）・dep-e4 = errorのラベル（タグの表）
        dep-e0) sed -i '/^func main() int {$/a\    a80, e80 := os.Args()\n    if e80 == nil \&\& len(a80) > 80 {\n        println(strings.Contains(a80[0], a80[1]))\n    }' "$T/app/main.sober" ;;
        dep-e2) sed -i '/^func main() int {$/a\    a81, e81 := os.Args()\n    if e81 == nil \&\& len(a81) > 81 {\n        println(strings.Contains("abc", "b"), strings.TrimPrefix("xab", "x"))\n    }' "$T/app/main.sober" ;;
        dep-e5) sed -i '/^func main() int {$/a\    a82, e82 := os.Args()\n    if e82 == nil \&\& len(a82) > 82 {\n        println(strings.Index(a82[0], "a"), strings.Index(a82[0], "b"), strings.Index(a82[0], "c"), strings.Index(a82[0], "d"), strings.Index(a82[0], "e"))\n        println(strings.Index(a82[0], "f"), strings.Index(a82[0], "g"), strings.Index(a82[0], "h"), strings.Index(a82[0], "i"), strings.Index(a82[0], "j"))\n    }' "$T/app/main.sober" ;;
        dep-e3) sed -i 's|^import "std/strings"$|import "std/strings"\nimport "std/task"|' "$T/app/main.sober"
            sed -i '/^func main() int {$/a\    a83, e83 := os.Args()\n    if e83 == nil \&\& len(a83) > 83 {\n        ys83, z83 := task.Map(a83, (f) => strings.Count(f, "a"))\n        if z83 == nil \&\& len(ys83) > 0 {\n            println(ys83[0])\n        }\n    }' "$T/app/main.sober" ;;
        dep-e4) printf '\ntype IncrAppErr error {\n    at diag.Pos\n}\n' >> "$T/app/main.sober" ;;
        # 2段下の編集（mB14の形 — K0の届く関数の辿り）: app → lower.ChainMid（展開される）→ elf.ChainLeaf（展開される）。chain-edit は葉の本体の
        # 定数だけを変える — ChainMidの要約の事実は変わらず、appがChainMidを展開した本体の中でChainLeafを展開するので、appの機械語が変わる
        chain-add) printf '\nfunc ChainLeaf(n int) int {\n    return n * 3 + 1\n}\n' >> "$T/elf/elf.sober"
            printf '\nfunc ChainMid() int {\n    mut s := 0\n    mut i := 0\n    while i < 3 {\n        s += elf.ChainLeaf(i)\n        i += 1\n    }\n    return s\n}\n' >> "$T/lower/x86.sober"
            sed -i '/^func main() int {$/a\    a84, e84 := os.Args()\n    if e84 == nil \&\& len(a84) > 84 {\n        println(lower.ChainMid())\n    }' "$T/app/main.sober" ;;
        chain-edit) sed -i 's|^    return n \* 3 + 1$|    return n * 5 + 1|' "$T/elf/elf.sober" ;;
        # 展開の組1の総称の実体を要求する関数のうち、残した1つ（束の計画が選ぶ）が届かない組（lower/bxsim.sober の規則 (b) の緩め・program の
        # 模擬へ回す枝）: inst-def = diag に総称 incrG と要求する IncrF1〜F6・main から6つとも呼ぶ。inst-one1 = main から F1 の他の呼び出しを外す
        # （diag は変わらない。届くのは捨てる F1 だけで、残した呼び手〔いまの計画では F1 でない〕が届かない — use で枝を1回通る。
        # 計画の選び方が変わって F1 を残すようになると枝を通らなくなる）
        inst-def) printf '\nfunc incrG[T](x0 T, x1 T, n int) T {\n    mut acc := n %% 1000003\n    if acc %% 43 < 43 {\n        acc = (acc + 647) %% 1000003\n    } else {\n        acc = (acc * 12) %% 1000003\n    }\n    return if acc %% 2 == 0 { x0 } else { x1 }\n}\n' >> "$T/diag/diag.sober"
            local j; for j in 1 2 3 4 5 6; do printf '\nfunc IncrF%d(n int) int {\n    return (incrG(n, n + %d, n) * %d + 1) %% 1000003\n}\n' "$j" "$j" "$((j * 2 + 1))" >> "$T/diag/diag.sober"; done
            sed -i '/^func main() int {$/a\    a90, e90 := os.Args()\n    if e90 == nil \&\& len(a90) > 90 {\n        println(diag.IncrF1(len(a90)))\n        println(diag.IncrF2(len(a90)))\n        println(diag.IncrF3(len(a90)))\n        println(diag.IncrF4(len(a90)))\n        println(diag.IncrF5(len(a90)))\n        println(diag.IncrF6(len(a90)))\n    }' "$T/app/main.sober" ;;
        inst-one1) sed -i '/^        println(diag.IncrF[2-6](len(a90)))$/d' "$T/app/main.sober" ;;
        none) ;;
    esac
}
# 拒否の編集（段階5 R3の γc — 積まない: コピーの木に当てて、キャッシュなしのbuildと温のbuildが同じ診断で拒否すること）
reject() {
    local T=$2
    case "$1" in
        # std/task の呼び出し点の形（ParCheck の kind 20 — budget: が呼び出しを含む）
        rej-par) printf '\nfunc tyRejPar(xs []int) int {\n    ys, e := task.Map(xs, (f) => f + 1, budget: len(xs))\n    if e != nil {\n        return 0\n    }\n    return len(ys)\n}\n' >> "$T/loader/finpar.sober" ;;
        # freeze の U1〜U3（凍らせた後の書き）
        rej-freeze) printf '\nfunc tyRejFreeze() int {\n    mut xs := mut []int{1, 2}\n    ys := freeze(xs)\n    xs[0] = 9\n    return ys[0]\n}\n' >> "$T/elf/elf.sober" ;;
    esac
}
read -r -a EDITS <<< "${INCR_EDITS-shift dead listat-sem xfixadd-sem panic-add lambda-add pure-flip addr-add fnval cconst-add cconst-edit dep-decl optfn-def optfn-site alias-def alias-flip err-add nfn-add import-add import-del fact-add fact-flip tokshift dep-e0 dep-e2 dep-e5 dep-e3 dep-e4 chain-add chain-edit inst-def inst-one1 none}"
read -r -a REJECTS <<< "${INCR_REJECTS-rej-par rej-freeze}"
VFY=" ${INCR_VFY-listat-sem lambda-add fnval optfn-site alias-flip nfn-add import-del tokshift dep-e3 inst-one1} "
T_CHAIN=${EPOCHREALTIME%.*}
# base（冷）: 配置先は空から
k=0
combo() { # ステージ $1の温の組 → "w seed path"
    local i=$(($1 % 8))
    echo "$(( (i & 1) ? 8 : 1 )) $(( (i & 2) ? 7 : 0 )) $(( (i & 4) ? 1 : 0 ))"
}
ref() { # 基準（キャッシュなし・W8・seed 0・本来のパス）→ $W/off.elf。$1 = コンパイラ
    ( cd "$A" && SOBER_WORKERS=8 SOBER_HASH_SEED=0 "$1" build app --emit=elf --passes -o "$W/off.elf" > /dev/null 2> "$W/off.err" ) || { echo "incrbuild: FAIL off build ($2): $(head -c 300 "$W/off.err")"; exit 1; }
}
warm() { # $1 = ステージの名前・$2 = コンパイラ・$3 = ステージの番号・$4 = 検証モードか（1）
    local w s p dir src
    read -r w s p <<< "$(combo "$3")"
    if [ "$p" = 1 ]; then dir=$B; src=$B/app; else dir=$A; src=app; fi
    # use のビルドは照合のビルドの前の格納場所の写しで回す（照合のビルドが外れの束を書き直すと、use では全部が当たり、要約の値を読む
    # 外れの呼び手が残らない — 本番の形〔照合なしで1回だけ走るビルド〕と同じ順にする）
    rm -rf "$W/cu"
    tm0=${EPOCHREALTIME/./}
    cp -r "$W/c" "$W/cu"
    tmec=$?; echo "cp $w $(( (${EPOCHREALTIME/./} - tm0) / 1000 ))" >> "$W/pre/tm"; (exit $tmec)
    # use の build は照合の build の前の写し（$W/cu）だけを読み、照合の build の結果を読まないので、並べて走らせてよい（INCR_USEPAR=1 — 判定は同じ）
    if [ "$USEPAR" = 1 ]; then
        ( tm0=${EPOCHREALTIME/./}
              ( cd "$dir" && SOBER_CACHE=$W/cu SOBER_BUILD_CACHE=1 SOBER_CACHE_STAT=1 SOBER_K0_LOG=1 SOBER_WORKERS=$w SOBER_HASH_SEED=$s "$2" build "$src" --emit=elf --passes -o "$W/use.elf" > /dev/null 2> "$W/use.err" )
          echo $? > "$W/use.ec"; echo "use $w $(( (${EPOCHREALTIME/./} - tm0) / 1000 ))" >> "$W/pre/tm" ) &
        usepid=$!
    fi
    # SOBER_SUM_CHECK=1: 当たった束の境の要約も作り直して格納場所の要約と比べる（要約が格納場所の当たり方に依らないこと — 食い違いは SUMDEP）。
    # SOBER_SUM_CONST=check: 各パスが要約の事実から組んだ値と、本体から求めた値を比べる（事実の定数化の読む道 — 食い違いと事前の K0 の違いは落とす）。
    # 束を使うビルドは、事前の引きを下ろす前に回し、全部の後の照合で外れた package を外れに指定して lower をやり直す（周の数を表示）
    tm0=${EPOCHREALTIME/./}
    ( cd "$dir" && SOBER_CACHE=$W/c SOBER_BUILD_CACHE=1 SOBER_CACHE_STAT=1 SOBER_SUM_CHECK=1 SOBER_SUM_CONST=check SOBER_K0_LOG=1 SOBER_WORKERS=$w SOBER_HASH_SEED=$s "$2" build "$src" --emit=elf --passes -o "$W/warm.elf" > /dev/null 2> "$W/warm.err" )
    tmec=$?; echo "chk $w $(( (${EPOCHREALTIME/./} - tm0) / 1000 ))" >> "$W/pre/tm"; (exit $tmec)
    local ec=$? r=same
    cmp -s "$W/off.elf" "$W/warm.elf" || r=DIFF
    grep -q 'cache: summary depends on the cache state' "$W/warm.err" && r=SUMDEP
    # 温の build が落ちた（読み戻しの誤りで lower が割れる等）は EXIT<コード>
    [ "$ec" != 0 ] && r=EXIT$ec
    # 当否の表示が無い = キャッシュのパスに入っていない（中身のない緑を塞ぐ — gatesのSOBER_VERIFY=eachで実発）
    [ "$ec" = 0 ] && ! grep -q '^cache: alpha ' "$W/warm.err" && { r=NOCACHE; ec=1; }
    echo "incrbuild $1 W$w s$s $(if [ "$p" = 1 ]; then echo alt-abs; else echo rel; fi) warm=$r $(missof "$W/warm.err")"
    # K0と仮定（上からの事実）が当たった束の中身が、このビルドの β2 の鍵か事象の列と違う（漏れの見張り — K0か仮定の成分の入れ漏れ）は落とす。
    # K0が当たり仮定に落ちた束（上からの事実が変わった）は表示だけ
    local ko kt
    kt=$(grep "^cache: k0 hit with other top-down facts: " "$W/warm.err" | sed "s/^cache: k0 hit with other top-down facts: //" | sort | tr "\n" " " | sed "s/ $//")
    [ -n "$kt" ] && echo "  topmiss $kt"
    grep "^cache: pkgskip " "$W/warm.err" | sed "s/^cache: /  /"
    # 仮定に落ちた束で、上からの事実が辺か事実を変えた関数（「1周で止まる」の前提の見張り — SOBER_SUM_CHECK=1）
    grep "^cache: top-down facts changed the " "$W/warm.err" | sed "s/^cache: top-down facts changed the /  tdwatch /"
    ko=$(grep "^cache: k0 leak: " "$W/warm.err" | sed "s/^cache: k0 leak: //" | sort | tr "\n" " " | sed "s/ $//")
    if [ -n "$ko" ]; then
        bad=1
        echo "  FAIL k0leak $ko (a bundle hit by K0 and the top-down facts differs from this build)"
    fi
    constck "$W/warm.err"
    # 照合のビルド（SOBER_SUM_CONST=check）は捨てずに全部を下ろして比べる（捨てる関数を決める計画が回れば cache: drop の行が出る）
    if grep -q '^cache: drop ' "$W/warm.err"; then bad=1; echo "  FAIL drop (the check build dropped bodies — it must lower every function and compare)"; fi
    if [ "$ec" != 0 ] || [ "$r" != same ]; then bad=1; grep -m3 . "$W/warm.err" | sed 's/^/  /'; fi
    # 要約の値を使うモード（束を使うビルドの既定 — 照合しない。各パスが、当たった package の関数について呼び手が読む値を要約から取る）: ELF が基準と同じこと
    if [ "$USEPAR" = 1 ]; then
        wait "$usepid"; ec=$(cat "$W/use.ec")
    else
        tm0=${EPOCHREALTIME/./}
        ( cd "$dir" && SOBER_CACHE=$W/cu SOBER_BUILD_CACHE=1 SOBER_CACHE_STAT=1 SOBER_K0_LOG=1 SOBER_WORKERS=$w SOBER_HASH_SEED=$s "$2" build "$src" --emit=elf --passes -o "$W/use.elf" > /dev/null 2> "$W/use.err" )
        tmec=$?; echo "use $w $(( (${EPOCHREALTIME/./} - tm0) / 1000 ))" >> "$W/pre/tm"; ec=$tmec
    fi
    rm -rf "$W/cu"
    local ru=same
    cmp -s "$W/off.elf" "$W/use.elf" || ru=DIFF
    [ "$ec" != 0 ] && ru=EXIT$ec
    # 要約の値が正しければ、最後の周で当たった package と外れの集合（redo）の package の数の和は照合のビルドと同じ。当たりの数だけは比べない:
    # 本体を下ろさない use では、外れた package の今の要約が1周目に分からないので、それに届く package を1周目の外れに数える。外れの集合の package は次の周で候補を引かずに下ろすので、
    # 照合のビルドが次の周に当てる package を、use は外れの集合に数える
    local rw ruu
    rw=$(grep -m1 "^cache: pkgskip rounds=" "$W/warm.err" | sed 's/.* redo=\([0-9]*\) hit=\([0-9]*\).*/\1 + \2/')
    ruu=$(grep -m1 "^cache: pkgskip rounds=" "$W/use.err" | sed 's/.* redo=\([0-9]*\) hit=\([0-9]*\).*/\1 + \2/')
    rw=$(( ${rw:-0} ))
    ruu=$(( ${ruu:-0} ))
    [ "$ru" = same ] && [ "${ruu:-0}" -lt "${rw:-0}" ] && ru="HIT($ruu<$rw)"
    # use のやり直しのうち、投機の外れ・要約の無い package の仮定・届く package の外れ（どれも1周目に本体を下ろさないことから来る）でない理由
    # （上からの事実の仮定・K0・束の読み・置き場など）のものは、照合のビルドでもやり直した package でなければならない（多ければ、使った値が束の
    # 仮定に落ちた — 例: 番地を取られるフラグ。外れの集合は次の周で下ろすので、当たりの数だけでは見えない）
    local rx
    rx=$(comm -23 <(grep "^cache: pkgskip redo " "$W/use.err" | grep -v "^cache: pkgskip redo \(speculation\|no-summary\|reached-slot\): " | sed 's/^cache: pkgskip redo [a-z-]*: \([^ ]*\).*/\1/' | sort -u) \
        <(grep "^cache: pkgskip redo " "$W/warm.err" | sed 's/^cache: pkgskip redo [a-z-]*: \([^ ]*\).*/\1/' | sort -u) | tr '\n' ' ' | sed 's/ $//')
    [ "$ru" = same ] && [ -n "$rx" ] && ru="REDO($rx)"
    # 1周で終わるはずの編集（事実の変わる見込みの関数に届く package を1周目から捨てずに下ろす — 投機の外れと番地取りの変化の見積もり）:
    # use が2周以上になれば見積もりの退行
    case "$1" in listat-sem|fnval|fact-flip|chain-edit)
        local rn
        rn=$(grep -m1 "^cache: pkgskip rounds=" "$W/use.err" | sed 's/.*rounds=\([0-9]*\).*/\1/')
        [ "$ru" = same ] && [ "${rn:-1}" -gt 1 ] && ru="ROUNDS($rn)" ;;
    esac
    echo "incrbuild $1 use=$ru"
    # 捨てた関数の数・置き場の増え・やり直しの周（下ろす前に捨てる関数を決める — bxsim.sober）
    echo "  use $(grep -h "^cache: \(drop \|pkgskip rounds=\)" "$W/use.err" | sed 's/^cache: //' | tr '\n' ' ')"
    if [ "$ru" != same ]; then bad=1; echo "  FAIL use (the build that reads facts from the summaries differs, hit fewer packages, or redid packages the check build did not)"; grep -m3 . "$W/use.err" | sed 's/^/  /'; fi
    if [ "$4" = 1 ]; then
        # 検証モードは、要約の値を使う既定のビルドでも捨てずに全部を下ろして格納場所と比べる（cache: drop の行が出たら落とす）
    tm0=${EPOCHREALTIME/./}
        ( cd "$dir" && SOBER_CACHE=$W/c SOBER_BUILD_CACHE=1 SOBER_CACHE_STAT=1 SOBER_CACHE_VERIFY=1 SOBER_WORKERS=$w SOBER_HASH_SEED=$s "$2" build "$src" --emit=elf --passes -o "$W/vfy.elf" > /dev/null 2> "$W/vfy.err" )
    tmec=$?; echo "vfy $w $(( (${EPOCHREALTIME/./} - tm0) / 1000 ))" >> "$W/pre/tm"; (exit $tmec)
        ec=$?
        local st r2=same
        st=$(grep -c 'stale entry' "$W/vfy.err")
        cmp -s "$W/off.elf" "$W/vfy.elf" || r2=DIFF
        grep -q '^cache: drop ' "$W/vfy.err" && r2=DROP
        echo "incrbuild $1 verify vfy=$r2 stale=$st"
        if [ "$ec" != 0 ] || [ "$r2" != same ] || [ "$st" != 0 ]; then bad=1; grep -m5 . "$W/vfy.err" | sed 's/^/  /'; fi
    fi
}
# 事実の定数化の照合の結果（SOBER_SUM_CONST=check の印字）: 比べた数を表示し、食い違い（bad）と事前の K0 の違い（k0diff）は落とす
constck() {
    local l
    l=$(grep "^cache: const facts=" "$1")
    if [ -z "$l" ]; then
        bad=1
        echo "  FAIL const: no result (SOBER_SUM_CONST=check did not run)"
        return
    fi
    echo "  const $(echo "$l" | sed 's/^cache: const //')"
    # 判定は here-string で（pipefail の下の `echo | grep -q` は、grep が先に抜けると echo の残りの書き込みが SIGPIPE で落ち、一致しても偽になる）
    if ! grep -q " bad=0 " <<< "$l" || ! grep -q " k0diff=0 " <<< "$l"; then
        bad=1
        echo "  FAIL const (a fact read from the summary differs from this build, or the early K0 differs)"
        grep -m5 "^cache: const \(mismatch\|k0 differs\)" "$1" | sed 's/^/  /'
    fi
    # 模擬用の列の照合（当たった束の模擬用の列 ≡ このビルドの列）: 比べた関数の数を表示し、食い違いは落とす
    l=$(grep "^cache: replay fns=" "$1")
    echo "  replay $(echo "$l" | sed 's/^cache: replay //')"
    if [ -z "$l" ] || ! grep -q " bad=0$" <<< "$l"; then
        bad=1
        echo "  FAIL replay (the replay column of a hit bundle differs from this build, or no result)"
        grep -m5 "^cache: replay mismatch" "$1" | sed 's/^/  /'
    fi
}
# 宣言の木の経路の列（INCR_D2CHAIN=1 — D2・lower/declfacts.sober。INCR_PKG_DECL=1 の照合の口と組む）: 題材 testdata/incrd2 を写した木で、1つの格納場所に
# a を3回（3回目 = 変更の無いビルド: 宣言の木の経路が動き、回し直しが無いこと）→ work の本体を編集して a（予測の拡張が、束の計画の移す mid と
# main を先に宣言から外し、回し直さない）→ a（変更の無いビルド）→ base.F を編集して a（鎖 c1 → c2 を外し、G だけを呼ぶ side は宣言のまま）→ a →
# base.P が vt.W を値で使う編集で a（予測の外 — 回し直しが拾う）→ a → b を2回（2回目 = 変更の無いビルド）。
# 各ビルドの出力は格納場所を使わないビルドとバイトで比べる（照合の口が宣言の木の経路と全体の経路も比べる）
d2chain() {
    local R=$W/d2 st=0
    mkdir -p "$R/testdata"
    cp -r "$ROOT/testdata/incrd2" "$R/testdata/incrd2"
    d2b() { # $1 = 段の名前・$2 = main のディレクトリ・$3 = 変更の無いビルドか（1 = 宣言の木の経路が動き回し直しが無いこと）
        ( cd "$R" && SOBER_BUILD_CACHE=0 "$C" build "testdata/incrd2/$2/main.sober" --emit=elf --passes -o "$W/d2off.elf" > /dev/null 2>&1 ) || { echo "incrbuild: FAIL testdata/incrd2 $1: off build"; bad=1; return; }
        ( cd "$R" && SOBER_CACHE=$W/d2c SOBER_BUILD_CACHE=1 SOBER_PKG_DECL_STAT=1 SOBER_WORKERS=8 "$C" build "testdata/incrd2/$2/main.sober" --emit=elf --passes -o "$W/d2.elf" > /dev/null 2> "$W/d2.err" )
        local ec=$? r=same
        cmp -s "$W/d2off.elf" "$W/d2.elf" || r=DIFF
        [ "$ec" != 0 ] && r=EXIT$ec
        local dl rt mv
        dl=$(grep -m1 '^#pkgdecl decl packages=' "$W/d2.err" | sed 's/^#pkgdecl decl //')
        rt=$(grep -m1 '^#pkgdecl retry ' "$W/d2.err" | sed 's/^#pkgdecl //')
        mv=$(grep -m1 '^#pkgdecl predict ' "$W/d2.err" | sed 's/^#pkgdecl predict //')
        echo "incrbuild d2 $1 elf=$r ${dl:-decl=-} ${rt:-retry=0} ${mv:-predict=-}"
        if [ "$r" != same ]; then bad=1; echo "incrbuild: FAIL testdata/incrd2 $1: $(grep -v '^#' "$W/d2.err" | grep -m1 .)"; fi
        if [ "$3" = 1 ] && { [ -n "$rt" ] || ! grep -q '^packages=[1-9]' <<< "$dl"; }; then
            bad=1; echo "incrbuild: FAIL testdata/incrd2 $1: a build without changes must use the declaration trees and not redo (${dl:-no decl} ${rt:-})"
        fi
        # 編集の段（$4 = 予測が宣言から外す package の数）: 予測の拡張（lower/declsrc.sober）が束の計画の移す package を先に外し、回し直さないこと。
        # 外す数は、変わった関数を呼ぶ package と状態4の package（変わった package の境の要約に根の無い関数に届く — s4）だけを外すこと（変わらない関数だけを呼ぶ package と、状態4の package の呼び手〔s4c〕は宣言のまま。c3 は閉包だけで移る）の見張り
        # $4 = redo: 予測の外（値の参照の変化と新しく届く関数 — 前のビルドで下ろしていない本体）を回し直しが拾うこと
        if [ "${4:-}" = redo ] && [ -z "$rt" ]; then
            bad=1; echo "incrbuild: FAIL testdata/incrd2 $1: an edit outside the prediction must be caught by the redo (${mv:-no predict})"
        fi
        if [ -n "${4:-}" ] && [ "$4" != redo ] && { [ -n "$rt" ] || ! grep -q " moved=$4\$" <<< "$mv"; }; then
            bad=1; echo "incrbuild: FAIL testdata/incrd2 $1: the prediction must take out exactly $4 packages and not redo (${mv:-no predict} ${rt:-})"
        fi
    }
    d2b a-cold a 0
    d2b a-2 a 0
    d2b a-steady a 1
    sed -i 's|^    return n \* 3 + 1$|    return n * 3 + 2|' "$R/testdata/incrd2/work/work.sober"
    grep -q 'n \* 3 + 2' "$R/testdata/incrd2/work/work.sober" || { echo "incrbuild: FAIL testdata/incrd2: the edit did not apply"; bad=1; }
    d2b a-edit a 0 2
    d2b a-steady2 a 1
    sed -i 's|^        acc = (acc \* 31 + i + 1) % 1000003$|        acc = (acc * 31 + i + 2) % 1000003|' "$R/testdata/incrd2/base/base.sober"
    grep -q 'i + 2) % 1000003' "$R/testdata/incrd2/base/base.sober" || { echo "incrbuild: FAIL testdata/incrd2: the edit of base did not apply"; bad=1; }
    d2b a-edit-root a 0 5
    d2b a-steady3 a 1
    sed -i 's|^    return testdata.incrd2.vt.V(n) + 1$|    f := testdata.incrd2.vt.W\n    return f(n) + testdata.incrd2.vt.V(n) + 1|' "$R/testdata/incrd2/base/base.sober"
    grep -q 'f := testdata.incrd2.vt.W' "$R/testdata/incrd2/base/base.sober" || { echo "incrbuild: FAIL testdata/incrd2: the edit of base.P did not apply"; bad=1; }
    d2b a-edit-addr a 0 redo
    d2b a-steady4 a 1
    d2b b-1 b 0
    d2b b-steady b 1
}
main() {
# 宣言の木の経路の列だけ（ミューテーションの検査 — INCR_D2CHAIN=1）
if [ "${INCR_D2CHAIN:-0}" = 1 ]; then
    d2chain
    echo "incrbuild: d2 chain fail=$bad"
    exit $bad
fi
# 題材だけのオプション（ミューテーションの検査 — INCR_ONLY_FILES = 例題の列: 配置先は題材で1つ・自己のチェーンとprogenを外す）
if [ -n "${INCR_ONLY_FILES:-}" ]; then
    n=0
    for f in $INCR_ONLY_FILES; do exone "$f"; done
    echo "incrbuild: files $n entries, fail=$bad"
    exit $bad
fi
# 基準の先取り（gatesの時間 — report-gt-0 A2）: 基準（off）のbuildはキャッシュを使わず、ステージの木だけで決まる。ステージごとの木のコピー（$W/pre/<ステージ>）に
# 編集を同じ順に積み、基準をINCR_PREJ本ずつ背景で先にビルドする（温のbuildは配置先を共有するので従来どおり直列）。チェーンのステージはコピーの木 ≡ $Aを
# diffで確認してから先取りのELFを使う。INCR_PREJの既定 = 2（ミューテーションの検査incrmut — INCR_COMPILERあり — は5本並列で回すので0 = 先取りしない）
PREJ=${INCR_PREJ:-$([ -n "${INCR_COMPILER:-}" ] && echo 0 || echo 2)}
# use の build を照合の build と並べるか（既定 = 並べる。ミューテーションの検査 incrmut — INCR_COMPILER あり — は5本並列で回すので並べない）
USEPAR=${INCR_USEPAR:-$([ -n "${INCR_COMPILER:-}" ] && echo 0 || echo 1)}
prebuild() { # $1 = 名前（off-<ステージ>・x0-<題材>）・$2 = 木（cwd）・$3 = entry・$4 = 時間の上限（秒・0 = なし）・残り = 環境
    local nm=$1 dir=$2 src=$3 to=$4; shift 4
    ( cd "$dir" && env "$@" timeout "$to" "$C" build "$src" --emit=elf --passes -o "$W/pre/$nm.elf" > /dev/null 2> "$W/pre/$nm.err" )
    echo $? > "$W/pre/$nm.ec"
}
prefetch() { # 背景のまとめ役: 仕事の列（$W/pre/jobs — 1行 = prebuildの引数）をPREJ本ずつ
    local line
    while IFS= read -r line; do
        while [ "$(jobs -rp | wc -l)" -ge "$PREJ" ]; do wait -n || true; done
        eval "prebuild $line" &
    done < "$W/pre/jobs"
    wait
}
prewait() { # $1 = 名前: 先取りの終わりを待つ（.ec が出るまで）。待った時間（ミリ秒）を $W/pre/waited に1行ずつ足す（記録だけ — 判定に使わない）
    local t0=${EPOCHREALTIME/./}
    while [ ! -f "$W/pre/$1.ec" ]; do sleep 0.2; done
    echo $(( (${EPOCHREALTIME/./} - t0) / 1000 )) >> "$W/pre/waited"
}
# 時間の内訳の1行（記録だけ — 判定に使わない）: チェーンの wall と、そのうち基準の先取りを待った時間。待ちが大きければ、先取りの本数（INCR_PREJ）が臨界
timing() {
    local wt n
    wt=$(awk '{ s += $1 } END { printf "%.0f", s / 1000 }' "$W/pre/waited" 2> /dev/null); n=$(wc -l < "$W/pre/waited" 2> /dev/null || echo 0)
    echo "incrbuild: time — chain wall $(( ${EPOCHREALTIME%.*} - T_CHAIN ))s, waited for the prefetched off builds ${wt:-0}s at $n stages (INCR_PREJ=$PREJ)"
    [ -f "$W/pre/tm" ] && awk '{ k = $1 " W" $2; t[k] += $3; n[k]++ } END { for (k in t) printf "incrbuild: time — %s %d builds %.0fs\n", k, n[k], t[k] / 1000 }' "$W/pre/tm" | sort
}
mkdir -p "$W/pre"
: > "$W/pre/jobs"
if [ "$PREJ" -gt 0 ] && [ -z "${INCR_ONLY_FILES:-}" ]; then
    if [ "$MODE" != ex ]; then
    cp -r "$A" "$W/pre/t0"
    echo "off-0 $W/pre/t0 app 0 SOBER_WORKERS=8 SOBER_HASH_SEED=0" >> "$W/pre/jobs"
    i=0
    for e in "${EDITS[@]}"; do
        i=$((i + 1))
        cp -r "$W/pre/t$((i - 1))" "$W/pre/t$i"
        edit "$e" "$W/pre/t$i"
        echo "off-$i $W/pre/t$i app 0 SOBER_WORKERS=8 SOBER_HASH_SEED=0" >> "$W/pre/jobs"
    done
    fi
    # 例題 + bench の基準（exone の x0 — W8・時間の上限 120 秒）も同じ列の後ろに
    if [ "${INCR_SELF_ONLY:-0}" != 1 ]; then
        j=0
        for f in $(exlist); do
            echo "x0-$(echo "$f" | tr '/.' '__') $ROOT $f 120 SOBER_WORKERS=8" >> "$W/pre/jobs"
        done
    fi
    prefetch &
fi
# ステージ $2の基準: 先取りがあればコピーの木 ≡ $Aを確認してそのELFを、無ければ従来どおりここでビルドする
refk() { # $1 = 名前（FAILの表示）・$2 = ステージの番号
    if [ "$PREJ" -gt 0 ] && [ -z "${INCR_ONLY_FILES:-}" ]; then
        diff -rq "$W/pre/t$2" "$A" > /dev/null || { echo "incrbuild: FAIL prefetch tree $2 differs from the chain's tree ($1)"; exit 1; }
        prewait "off-$2"
        [ "$(cat "$W/pre/off-$2.ec")" = 0 ] || { echo "incrbuild: FAIL off build ($1): $(head -c 300 "$W/pre/off-$2.err")"; exit 1; }
        cp "$W/pre/off-$2.elf" "$W/off.elf"
        rm -rf "$W/pre/t$2"
    else
        ref "$C" "$1"
    fi
}
# 例題 + bench（exone — 配置先 $W/cx・ファイル $W/x0.elf / x1.elf / x.err は自己のチェーンと別）は、自己のチェーンと並べて背景で回す。
# 結果（数と失敗）はファイルで受け取る（背景のシェルの変数は戻らない）
EXP=
if [ "${INCR_SELF_ONLY:-0}" != 1 ]; then
    : > "$W/omitted"
    exlist > "$W/tried"
    ( n=0; bad=0; for f in $(cat "$W/tried"); do exone "$f"; done; echo "$n $bad" > "$W/ex.res" ) > "$W/ex.out" 2>&1 &
    EXP=$!
fi
if [ "$MODE" != ex ]; then
refk base 0
warm base "$C" "$k" 0
for e in "${EDITS[@]}"; do
    k=$((k + 1))
    cp -r "$A" "$W/prev"
    edit "$e" "$A"
    edit "$e" "$B"
    if [ "$e" != none ] && diff -rq "$W/prev" "$A" > /dev/null; then echo "incrbuild: FAIL edit $e did not apply"; exit 1; fi
    rm -rf "$W/prev"
    refk "$e" "$k"
    case "$VFY" in *" $e "*) warm "$e" "$C" "$k" 1 ;; *) warm "$e" "$C" "$k" 0 ;; esac
done
# 拒否のステージ: 温めた配置先のまま、コピーの木に拒否の編集を1つずつ当てる（拒否のbuildは配置先へ書かない — 配置先は変わらない）
for e in "${REJECTS[@]}"; do
    rm -rf "$W/rj"
    cp -r "$A" "$W/rj"
    reject "$e" "$W/rj"
    if diff -rq "$A" "$W/rj" > /dev/null; then echo "incrbuild: FAIL reject $e did not apply"; bad=1; continue; fi
    ( cd "$W/rj" && SOBER_WORKERS=8 SOBER_HASH_SEED=0 "$C" build app --emit=elf --passes -o "$W/rj-off.elf" > /dev/null 2> "$W/rj-off.err" )
    eo=$?
    ( cd "$W/rj" && SOBER_CACHE=$W/c SOBER_BUILD_CACHE=1 SOBER_CACHE_STAT=1 SOBER_WORKERS=1 SOBER_HASH_SEED=0 "$C" build app --emit=elf --passes -o "$W/rj-warm.elf" > /dev/null 2> "$W/rj-warm.err" )
    ew=$?
    do1=$(grep -v '^cache: ' "$W/rj-off.err" | head -1)
    dw1=$(grep -v '^cache: ' "$W/rj-warm.err" | head -1)
    r=same
    [ "$do1" = "$dw1" ] || r=DIFF
    echo "incrbuild $e off=exit$eo warm=exit$ew diag=$r: $do1"
    if [ "$eo" = 0 ] || [ "$ew" = 0 ] || [ "$r" != same ]; then bad=1; echo "  warm: $dw1"; fi
done
rm -rf "$W/rj"
if [ "${INCR_SWAP:-1}" = 1 ]; then
# compiler-swap: 出力の違うコンパイラC'（ループの頭の整列32 → 16 — 関数の中の機械語が変わる）で同じ配置先を当てる。世代の鍵（コンパイラの鍵）が
# 分かれて全部外れること — 鍵が落ちていればCの値が当たってELFが割れる（ミュータント6）
k=$((k + 1))
mkdir -p "$W/cs"
if [ -n "${INCR_SRC:-}" ]; then
    cp -r "$INCR_SRC" "$W/cs/compiler"
else
    cp -r src/compiler "$W/cs/compiler"
    cp -r src/std "$W/cs/compiler/std"
fi
grep -q '^const XA_LOOP = 32$' "$W/cs/compiler/lower/x86.sober" || { echo "incrbuild: FAIL compiler-swap: XA_LOOP not found in lower/x86.sober"; exit 1; }
sed -i 's|^const XA_LOOP = 32$|const XA_LOOP = 16|' "$W/cs/compiler/lower/x86.sober"
( cd "$W/cs/compiler" && SOBER_WORKERS=8 "$C" build app --emit=elf --passes -o "$W/cswap" > /dev/null 2> "$W/cs.err" ) || { echo "incrbuild: FAIL building the swapped compiler: $(head -c 300 "$W/cs.err")"; exit 1; }
chmod +x "$W/cswap"
ref "$W/cswap" compiler-swap
cmp -s "$W/off.elf" "$W/warm.elf" && { echo "incrbuild: FAIL compiler-swap: the swapped compiler's output equals the original's (the swap must change code)"; bad=1; }
warm compiler-swap "$W/cswap" "$k" 1
fi
fi
if [ "${INCR_SELF_ONLY:-0}" = 1 ]; then
    timing
    echo "incrbuild: self chain ${#EDITS[@]} edits, fail=$bad"
    exit $bad
fi
# progenのチェーン: シード1〜K（大きさ4）のprogramを1つの配置先へ順に
"$C" build fuzz/progen/main.sober --emit=elf --passes -o "$W/progen" > /dev/null 2>&1 || { echo "incrbuild: FAIL build progen"; exit 1; }
chmod +x "$W/progen"
K=$(if [ "$every" = 1 ]; then echo 16; else echo 6; fi)
pg=0
for s in $(seq 1 "$K"); do
    timeout 10 "$W/progen" "$s" 4 > "$W/p$s.sober" 2> /dev/null || { echo "incrbuild: FAIL progen seed $s did not generate"; bad=1; continue; }
    ( cd "$W" && SOBER_WORKERS=1 "$C" build "p$s.sober" --emit=elf --passes -o "$W/p-off.elf" > /dev/null 2>&1 ) || { echo "incrbuild: FAIL progen seed $s did not build without the cache"; bad=1; continue; }
    read -r w x _ <<< "$(combo "$s")"
    vm=$(( s == K ? 1 : 0 ))
    ( cd "$W" && SOBER_CACHE=$W/cp SOBER_BUILD_CACHE=1 SOBER_CACHE_VERIFY=$vm SOBER_WORKERS=$w SOBER_HASH_SEED=$x "$C" build "p$s.sober" --emit=elf --passes -o "$W/p-warm.elf" > /dev/null 2> "$W/p.err" )
    ec=$?
    if [ "$ec" != 0 ] || ! cmp -s "$W/p-off.elf" "$W/p-warm.elf"; then echo "incrbuild: FAIL progen seed $s (W$w s$x vfy=$vm): $(grep -m1 . "$W/p.err")"; bad=1; fi
    pg=$((pg + 1))
done
echo "incrbuild progen: $pg programs into one cache"
[ "$pg" = "$K" ] || bad=1
finchain
# 例題 + bench（配置先は全題材で1つ — 自己のチェーンと並べて背景で回した分の終わりを待つ）
wait "$EXP"
cat "$W/ex.out"
read -r n exbad < "$W/ex.res" 2> /dev/null || { echo "incrbuild: FAIL examples + bench: no result"; n=0; exbad=1; }
[ "$exbad" = 0 ] || bad=1
# 基準（キャッシュなし・W8）の build が失敗した題材（build が拒否する例など）は、失敗してよい一覧と照合する — 件数の減少に失敗が隠れない
omit_judge incrbuild scripts/omit/incrbuild.list "$W/tried" "$W/omitted" || bad=1
[ -f "$W/rp.fns" ] && echo "incrbuild: examples replay fns=$(awk '{s += $1} END {print s + 0}' "$W/rp.fns")"
echo "incrbuild: $([ "$MODE" = ex ] || echo "self chain ${#EDITS[@]} edits + ${#REJECTS[@]} rejects + compiler-swap, ")progen $pg, $n entries, fail=$bad"
exit $bad
}
# 速い経路の列（D1 — SOBER_PKG_FIN=1・loader/fastload.sober）: 1つの格納場所に、print.Log(rec)（型引数の推論を待つ呼び出し — loader/infer.sober）を
# 使う例を順に当てる。本体を1行変えた写しは、main の package だけを仕上げ直す（速い経路の作り直し）。各ビルドの出力は格納場所を使わないビルドと
# バイトで比べる。推論を待つ呼び出しの残る package を速い経路で作り直すと、変換されない呼び出しが残る（UndefinedFunction）
finchain() {
    local R=$W/fin nf=0
    mkdir -p "$R"
    for x in logs_stdout print_log print_log_infer; do
        cp "examples/$x.sober" "$R/$x.sober"
        sed '1a // edit' "examples/$x.sober" > "$R/$x-edit.sober"
    done
    for x in logs_stdout print_log print_log-edit print_log_infer print_log_infer-edit logs_stdout; do
        ( cd "$R" && SOBER_BUILD_CACHE=0 SOBER_WORKERS=8 "$C" build "$x.sober" --emit=elf --passes -o "$W/fin-off.elf" > /dev/null 2>&1 ) || { echo "incrbuild: FAIL fin $x: off build"; bad=1; continue; }
        ( cd "$R" && SOBER_PKG_FIN=1 SOBER_CACHE=$W/cf SOBER_BUILD_CACHE=1 SOBER_WORKERS=8 "$C" build "$x.sober" --emit=elf --passes -o "$W/fin.elf" > /dev/null 2> "$W/fin.err" )
        local ec=$?
        if [ "$ec" != 0 ] || ! cmp -s "$W/fin-off.elf" "$W/fin.elf"; then echo "incrbuild: FAIL fin $x (exit $ec): $(grep -m1 . "$W/fin.err")"; bad=1; fi
        nf=$((nf + 1))
    done
    echo "incrbuild fin: $nf builds into one cache (SOBER_PKG_FIN=1)"
}
exone() { # 題材 $1 を off（W8）/ 冷（W1）/ 温（W8）/ 検証（W1）で
    local f=$1 nm
    nm=x0-$(echo "$f" | tr '/.' '__')
    if [ -f "$W/pre/jobs" ] && grep -q "^$nm " "$W/pre/jobs"; then
        prewait "$nm"
        [ "$(cat "$W/pre/$nm.ec")" = 0 ] || { echo "$f" >> "$W/omitted"; return 0; }
        mv "$W/pre/$nm.elf" "$W/x0.elf"
    else
        SOBER_WORKERS=8 timeout 120 "$C" build "$f" --emit=elf --passes -o "$W/x0.elf" > /dev/null 2>&1 || { echo "$f" >> "$W/omitted"; return 0; }
    fi
    n=$((n + 1))
    for m in "1 0 cold" "8 0 warm" "1 0 use" "1 1 verify"; do
        read -r w vm nm <<< "$m"
        SOBER_SUM_CONST=$(if [ "$nm" = warm ]; then echo check; fi) SOBER_CACHE=$W/cx SOBER_BUILD_CACHE=1 SOBER_CACHE_VERIFY=$vm SOBER_WORKERS=$w SOBER_HASH_SEED=$((n % 2 * 7)) timeout 300 "$C" build "$f" --emit=elf --passes -o "$W/x1.elf" > /dev/null 2> "$W/x.err"
        ec=$?
        if [ "$ec" != 0 ] || ! cmp -s "$W/x0.elf" "$W/x1.elf"; then echo "incrbuild: FAIL $f $nm: $(grep -m1 . "$W/x.err")"; bad=1; fi
        if [ "$nm" = warm ] && grep -q "^cache: const \(mismatch\|k0 differs\)" "$W/x.err"; then echo "incrbuild: FAIL $f const: $(grep -m1 "^cache: const \(mismatch\|k0 differs\)" "$W/x.err")"; bad=1; fi
        if [ "$nm" = warm ] && grep -q "^cache: replay \(mismatch\|fns=.* bad=[1-9]\)" "$W/x.err"; then echo "incrbuild: FAIL $f replay: $(grep -m1 "^cache: replay " "$W/x.err")"; bad=1; fi
        if [ "$nm" = warm ]; then grep "^cache: replay fns=" "$W/x.err" | sed 's/^cache: replay fns=\([0-9]*\).*/\1/' >> "$W/rp.fns"; fi
    done
}
main "$@"
