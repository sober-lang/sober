#!/usr/bin/env bash
# optdiff（性能投資の検査一式）: 最適化なし（`build --no-opt` — IRパスを何も掛けない）と既定（設計整合パス + SROA + mem2reg + GVN …）の
# 実行の観測（標準出力・終了コード・標準エラー〔panic の 1 行 — 位置つき〕）が一致することを見る。消去・変換のパスが観測を変えたら鳴る。
#   scripts/optdiff.sh [--full] [-j N]   受理集合の照合（全数 — 食い違いを全部出す）
#   scripts/optdiff.sh --mut [-j N]      ミューテーションの確認（パスをわざと壊した木で「検査が反応する」ことだけを見る — 小さい母集団・timeout 5 s・最初の食い違いで打ち切って成功）
# 母集団:
#   obsのentry（examples/*.out・testdata/*/app.out）— 期待値を持つので **--no-optの側だけ** ビルドして期待値（.out / .exit / .stderr）と照合する
#     （既定の側は obs と panicmsg が同じ期待値と照合している — 推移で opt ≟ no-opt。同じビルドを二重に払わない）
#   progenの固定シード（size 3 / 4 × 既定20本・--fullは60本 — 旗なしと旗floatの2列）とbenchの6題材（小さい規模 — floatの3種目を含む）— 期待値が無いので両方をビルドして突き合わせる
#     （参照の側は --no-opt --backend=copy — コピーのバックエンド。既定の側の最適化のバックエンド〔性能投資M4〜〕も照合に入る）
#   展開のオプション（SOBER_RAW_EXPAND=1の --no-opt — mut引数だけの関数を呼び出し点ごとに展開する旧のrawの形）のobsのentryも期待値と照合する（種類expx — --mut では回さない）:
#     raw の既定は透過の実体関数（report-1278）なので、既定の照合は透過 ↔ 透過。expx が「展開 ≡ 透過」の実行の照合を受け持つ（期待値を介した推移）。
#     scripts/noopt-excluded.listのentry（展開のオプションで肥大してビルドできない — std/cliの例題）はexpxから外す — 照合の検査の限界（展開 ≡ 透過は照合されない）
#   宛先の規約の一様さ（種類expc — --mut では回さない）: obsのentryをSOBER_DEST_CONV=1 SOBER_DEST_CHECK=1でビルドして期待値と照合する。宛先を読みうる呼び先への
#     書き漏れがあると、呼び先の入口が番兵を読んでpanicする。自己検査（種類dcneg）: 書きを飛ばすミュータントdest-conv-skipで、題材がpanicすることを見る
#   展開だけを外した形（種類expi — --mut では回さない）: obsのentryを既定 + SOBER_IRINL_OFF=1（IRインライナーだけを飛ばし、ほかのパスは同じ）でビルドして期待値と照合する。
#     既定の側（展開あり）はobsが同じ期待値と照合するので、推移で「展開あり ≡ 展開なし」の観測の照合になる（--no-optの照合はほかのパスも全部外すので、展開の誤りを切り分けられない）
#     自己検査（種類ilneg）: testdata/ilnegを、展開で実引数を入れ替えるミュータントirinl-arg-swapでビルドし、展開ありで期待値と食い違い・展開なしで一致することを見る
#   regionの毒（種類expp — --mut では回さない）: obsのentryを既定 + SOBER_REGION_POISON=1でビルドして期待値と照合する。深度を下ろす点で出る深度の
#     [先頭, bump) を0x5a… で塗るので、regionを出た後の読み（古い読みでも中身が残っていて観測に出ない形）がSEGV・panic・出力の食い違いになる。
#     自己検査（種類rpneg）: testdata/rpoisonを出口のrelocateを飛ばすミュータントskip-result-relocateでビルドし、毒ありで期待値と食い違い・毒なしで一致することを見る
#   コピーのループの上限の判定の自己検査（種類clneg — --mut では回さない）: examples/copyloop_boundを、積む先・添字を読む上限も変わらないとみなすミュータント
#     copyloop-bound-namesでビルドし、出力が期待値と食い違うことを見る（flneg: examples/copyloop_filllenを、積む先の長さを条件にする詰めの数を1つ多く数える
#     ミュータントfill-len-offで、同じく。fsneg: 同じ題材を、上限 − 長さを引いてから比べるミュータントfill-len-sub-firstで、同じく）
# 規律: 1件で足りる検証（ミューテーション・負例）と全数が要る検証（受理集合の照合）を同じ形で回さない — --mut は前者の形
set -uo pipefail
cd "$(dirname "$0")/.."
source scripts/gatelib.sh
gate_env
ROOT=$PWD
SOBER=${SOBER:-$ROOT/bin/sober}
# 開発用のオプション（--rt-mutant）はstage2を直に呼ぶ（bin/soberは通さない）
S2=${STAGE2:-$ROOT/out/stage2/sober2}
SEEDS=20
MUT=0
BTO=120
J=${JOBS:-$(nproc)}
TO=60
while [ $# -gt 0 ]; do
    case "$1" in
        --full) SEEDS=60 ;;
        --mut) MUT=1; SEEDS=4; TO=5; BTO=20 ;;
        -j) J=$2; shift ;;
        *) echo "optdiff: unknown argument $1" >&2; exit 2 ;;
    esac
    shift
done
# stage2の鮮度は最初に1回だけ確認する（以降のbin/soberの呼び出しは飛ばす）
if [ -z "${SOBER_STAGE2_CHECKED:-}" ]; then
    scripts/stage2.sh --quiet > /dev/null || exit 1
    export SOBER_STAGE2_CHECKED=1
fi
W=$(mktemp -d)
# 後始末: 子孫のプロセスを全部止める（--mut の打ち切りで走りかけのビルド・実行を残さない）
killtree() { local c; for c in $(pgrep -P "$1"); do killtree "$c"; kill -9 "$c" 2> /dev/null; done; }
trap 'exec 2> /dev/null; killtree $$; rm -rf "$W"' EXIT
# ジェネレータは最適化なし + コピーのバックエンドでビルドする（パス・バックエンドをわざと壊した木〔--mut〕でジェネレータそのものが壊れないように）
"$SOBER" build fuzz/progen/main.sober --no-opt --backend=copy -o "$W/progen" > /dev/null || { echo "optdiff: FAIL build progen"; exit 1; }
mkdir -p "$W/src" "$W/r" "$W/bt"
# 列: 「種類 名前 ソース 引数…」（種類 = exp〔期待値と照合〕/ pair〔両方をビルドして突き合わせ〕）
list=()
if [ "$MUT" = 1 ]; then
    # 代表: 集約（slice / map / struct）・ループ・panic・error を突く例（hdr_mut2 = hdr の自分のヘッダの書き込み — 他の例は素通りした・
    # callconv_cold = 冷たい呼び出しの退避 — report-463・opt_hloop = mut slice の仮引数へループでappend — hloop / rlim・opt_cpfwd = コピーと使い道の間の書き換え — cpfwd・opt_bce_const = 小さい定数添字の後の大きい定数添字が範囲外 — bce ⑤・opt_selfop = 同じ値どうしの演算の簡約 — optSimplify（optFoldとgvn）・別の値との演算は畳まない・opt_bver = 長さがちょうど最大の定数添字 — 版分けの入口の判定・opt_slp = nbodyの形のまとめ — SLPのレーン・結合・opt_count = 等値の数え上げ — 畳む間隔・重なるK・opt_spec = 定数引数の特化 — 鍵の位置・定数の仮引数の位置・opt_spec_panic = 特化した複製の中のpanicの点・task_scope_try = scopeの本体の `?` — 戻りの文脈の出口と合流・copyloop_for / copyloop_for_oob = コピーのforの一括化 — 形の判定・区間の範囲の検査・copyloop_writer / copyloop_writer_oob = Writerへのコピー — 枠の空き・フィールドの経路の (B)・copyloop_fill / copyloop_fill_edge = 定数の詰め — (C) / (Z) の形・空と逆向きの区間・Rangeの評価の順・copyloop_bound = 上限の式の形 — 積む先と添字を読む上限・copyloop_filllen = 積む先の長さを条件にする詰め — (E) の形・詰めない場合・copyloop_ovf_src / copyloop_ovf_dst = 範囲の検査の溢れ — 始まりが整数の最大に近い (B)・iter_region_inner / iter_region_outer_assign = 反復のregionのenterの残し方 — llightの本体の範囲と外の深度へのコピー〔観測はiterregion.shの形とRSS〕・fnval_err = 関数型の結果のerror? と η 展開 — クロージャの `?` の合流・寄せたT? の包み・sret_defer_mut / sret_defer_mut_fnval = 受け皿を書いた後にdeferがmutの実引数を書く — slotcolorの受け皿とmut仮引数の干渉〔直 / 間接〕）
    for n in opt_cse opt_bce opt_rlight_depth opt_divpow2 opt_vec_scan opt_vec_scan_panic map_key_slice map_index slice panic_slice errparse panic_label catch arith_edge bytes_packed for_stmt hdr_mut2 opt_promote opt_promote_panic opt_unroll opt_unroll_panic utf8_std utf8_simd map_update map_keyreloc callconv_cold opt_hloop opt_cpfwd opt_bce_const opt_selfop opt_bver opt_slp opt_count opt_spec opt_spec_panic task_scope_try copyloop_for copyloop_for_oob copyloop_writer copyloop_writer_oob copyloop_fill copyloop_fill_edge copyloop_bound copyloop_filllen copyloop_ovf_src copyloop_ovf_dst iter_region_inner iter_region_outer_assign fnval_err sret_defer_mut sret_defer_mut_fnval; do
        [ -f "examples/$n.out" ] && list+=("exp ex_$n examples/$n.sober")
    done
else
    for f in examples/*.out; do n=$(basename "$f" .out); list+=("exp ex_$n examples/$n.sober"); done
    for f in testdata/*/app.out; do d=${f%/app.out}; list+=("exp td_$(basename "$d") $d/app"); done
    # 展開 ≡ 透過（expx）: 同じobsのentryを展開のオプションで（scripts/noopt-excluded.listのentryを除く — 理由はリストの中）
    excl=$(sed 's/#.*//; s/^ *//; s/ *$//' scripts/noopt-excluded.list | grep -v '^$') || true
    for f in examples/*.out; do n=$(basename "$f" .out); grep -qxF -e "examples/$n.sober" <<< "$excl" || list+=("expx xex_$n examples/$n.sober"); done
    for f in testdata/*/app.out; do d=${f%/app.out}; grep -qxF -e "$d/app" <<< "$excl" || list+=("expx xtd_$(basename "$d") $d/app"); done
    # 展開だけを外した形（expi）: 同じobsのentryを既定 + SOBER_IRINL_OFF=1で
    for f in examples/*.out; do n=$(basename "$f" .out); list+=("expi iex_$n examples/$n.sober"); done
    for f in testdata/*/app.out; do d=${f%/app.out}; list+=("expi itd_$(basename "$d") $d/app"); done
    # regionの毒（expp）: 同じobsのentryを既定 + SOBER_REGION_POISON=1で（深度を下ろす点で出る深度の中身を塗る — regionを出た後の読みが観測に出る）
    for f in examples/*.out; do n=$(basename "$f" .out); list+=("expp pex_$n examples/$n.sober"); done
    for f in testdata/*/app.out; do d=${f%/app.out}; list+=("expp ptd_$(basename "$d") $d/app"); done
    # 宛先の規約の一様さ（expc）と自己検査（dcneg — testdata/rpoison は関数値の呼び出しで結果に slice を返す）
    for f in examples/*.out; do n=$(basename "$f" .out); list+=("expc cex_$n examples/$n.sober"); done
    for f in testdata/*/app.out; do d=${f%/app.out}; list+=("expc ctd_$(basename "$d") $d/app"); done
    list+=("dcneg dcneg examples/borrow_mut_store.sober")
    # 毒の自己検査（rpneg）: 出口のrelocateを飛ばすミュータントskip-result-relocateの題材が、毒ありで期待値と食い違い・毒なしで一致する
    list+=("rpneg rpneg testdata/rpoison/main.sober")
    # 展開だけを外した照合の自己検査（ilneg）: ミュータントirinl-arg-swapの題材が、展開ありで期待値と食い違い・展開なしで一致する
    list+=("ilneg ilneg testdata/ilneg/main.sober")
    # 上限の判定の自己検査（clneg）: 積む先・添字を読む上限も変わらないとみなすミュータントcopyloop-bound-namesで、題材の出力が期待値と食い違う
    list+=("clneg clneg examples/copyloop_bound.sober")
    # 積む先の長さを条件にする詰めの自己検査（flneg）: 詰める数を1つ多く数えるミュータントfill-len-offで、題材の出力が期待値と食い違う
    list+=("clneg flneg examples/copyloop_filllen.sober")
    # 同じ題材で、上限 − 長さを引いてから比べるミュータントfill-len-sub-first（上限が最小の整数に近いと詰めに入って止まらない — timeoutで食い違う）
    # fsnegの題材は、壊した詰めが範囲の外へ書いてSEGVで落ちるのが正しい動き。ログの「Segmentation fault」の1行はこれで、ゲートの失敗ではない
    list+=("clneg fsneg examples/copyloop_filllen.sober")
    # 範囲の検査を足し算に戻すミュータントcopyloop-range-add（始まりが整数の最大に近いと範囲の外を読み書きする）で、添字の範囲のpanicの期待値と食い違う
    list+=("clneg rgneg_src examples/copyloop_ovf_src.sober" "clneg rgneg_dst examples/copyloop_ovf_dst.sober")
fi
list+=("pair bench_fannkuch bench/fannkuch/main.sober 8" "pair bench_binarytrees bench/binarytrees/main.sober 10" "pair bench_1brc bench/1brc/main.sober testdata/bench1brc.txt")
# floatの3題材（小さい規模 — xmmの割り当て・SLPのまとめ・比較の融合を突く）
list+=("pair bench_nbody bench/nbody/main.sober 1000" "pair bench_spectralnorm bench/spectralnorm/main.sober 100" "pair bench_mandelbrot bench/mandelbrot/main.sober 200")
for z in 3 4; do
    for s in $(seq 1 "$SEEDS"); do
        timeout 10 "$W/progen" "$s" "$z" > "$W/src/p${s}_$z.sober" 2> /dev/null && list+=("pair pg_${s}_$z $W/src/p${s}_$z.sober")
        # floatの式を混ぜた同じシード（progenの旗float — 旗なしの列は変えない）
        timeout 10 "$W/progen" "$s" "$z" float > "$W/src/pf${s}_$z.sober" 2> /dev/null && list+=("pair pgf_${s}_$z $W/src/pf${s}_$z.sober")
    done
done
# --mut の回のメモリの上限（cgroup の memory.max）: 壊した木の題材は止まらない確保に入りうる（同じ時間に走るほかのゲートや計測をメモリの圧迫で落とす）。
# 上限 MEMLIM_MB は、壊していない木の --mut の回の題材の memory.peak の最大の数倍（根拠の数字は下の行）。上限に当たって殺された題材は
# 「捕まえた」と数えず、MEMORY LIMIT として別に出す（壊した版がメモリを食い尽くして落ちたのか、検査が比べて捕まえたのかを分ける）。
# 子の cgroup を作れない環境（自分の cgroup の親に memory のコントローラが無いか書けない）では、上限なしで走り、その旨を1行出す
# 64 MB = 壊していない木の --mut の回（94 実行・2026-12-11）の memory.peak の最大 5 MB（ex_copyloop_fill）の約13倍
MEMLIM_MB=${OPTDIFF_MEMLIM_MB:-64}
MCG=
if [ "$MUT" = 1 ]; then
    cgUp=/sys/fs/cgroup$(sed -n 's/^0:://p' /proc/self/cgroup 2> /dev/null)
    cgP=$(dirname "$cgUp")
    if [ -w "$cgP" ] && grep -qw memory "$cgP/cgroup.subtree_control" 2> /dev/null; then
        MCG=$cgP
    else
        echo "optdiff --mut: no writable cgroup with the memory controller at $cgP — runs without a memory limit"
    fi
fi
run() { # run <実行ファイル> <出力の前置き> <引数…> → 前置き.o / .e / .c（標準入力 = $RUNIN〔例の .in〕か /dev/null）
    # timeoutはKILL（壊した最適化の暴走はTERMを受けないことがある — 深度の検査を外したミュータントM9-cで外側ごと止まった）
    # ミュータントは止まらない確保に入りうる（上限の溢れの詰めは数秒で数十 GB）。RUN_DLIM（KiB）があればデータの上限を付けて、確保が尽きた点で落とす —
    # 小さい題材の自己検査（rpneg・dcneg・clneg）だけに付ける。データの上限は rt のスロットの書き込める予約も数えるので、大きい region を使う題材
    # （--mut の回の例など — copyloop_fill の big は peak 3 MB でも 2 GiB の上限で RegionExceeded）には付けない
    local x=$1 o=$2
    shift 2
    # --mut の回はメモリの上限を cgroup で掛ける（MCG = 子を作れる親・mapcap.sh の ⑤ と同じ形）。上限に当たって殺された回は 前置き.oom を置く
    local cg=
    if [ -n "${MCG:-}" ] && [ -z "${RUN_DLIM:-}" ]; then
        cg=$MCG/optdiff-$$-${o##*/}-$RANDOM
        if mkdir "$cg" 2> /dev/null && echo $((MEMLIM_MB * 1048576)) > "$cg/memory.max"; then
            { echo 0 > "$cg/memory.swap.max"; } 2> /dev/null
        else
            rmdir "$cg" 2> /dev/null; cg=
        fi
    fi
    if [ -n "$cg" ]; then
        sh -c "echo \$\$ > $cg/cgroup.procs; exec timeout -s KILL $TO \"\$0\" \"\$@\"" "$x" "$@" > "$o.o" 2> "$o.e" < "${RUNIN:-/dev/null}"
        echo $? > "$o.c"
        local oom
        oom=$(awk '$1 == "oom_kill" {print $2}' "$cg/memory.events" 2> /dev/null)
        [ "${oom:-0}" -gt 0 ] && : > "$o.oom"
        echo "$(($(cat "$cg/memory.peak" 2> /dev/null || echo 0) / 1048576)) ${o##*/}" >> "$W/peaks"
        rmdir "$cg" 2> /dev/null
        return
    fi
    ( [ -n "${RUN_DLIM:-}" ] && ulimit -d "$RUN_DLIM"; exec timeout -s KILL "$TO" "$x" "$@" > "$o.o" 2> "$o.e" < "${RUNIN:-/dev/null}" )
    echo $? > "$o.c"
}
one() { # 結果は $W/r/<名前>（空 = 一致・.skip = 両方とも建たない）
    local kind=$1 n=$2 src=$3
    shift 3
    if [ "$kind" = ilneg ]; then
        local exp=${src%.sober} p pe
        {
            for p in 1 0; do
                # p = 1: 展開あり（ミュータントが効く側）・p = 0: SOBER_IRINL_OFF=1（ミュータントは効かない）
                pe=SOBER_IRINL_OFF=$((1 - p))
                if ! env $pe timeout "$BTO" "$S2" build "$src" --emit=elf --passes --rt-mutant=irinl-arg-swap -o "$W/$n.$p" > /dev/null 2> "$W/$n.be$p"; then
                    echo "BUILD FAIL $n (inline=$p): $(tail -n 2 "$W/$n.be$p" | tr '\n' ' ' | cut -c1-200)"; continue
                fi
                run "$W/$n.$p" "$W/$n.r$p"
                if cmp -s "$W/$n.r$p.o" "$exp.out"; then
                    [ "$p" = 1 ] && echo "INLINE MUTANT NOT CAUGHT $n: mutant irinl-arg-swap with the inliner matches .out"
                else
                    [ "$p" = 0 ] && echo "ILNEG BASE DIFF $n: mutant irinl-arg-swap with SOBER_IRINL_OFF=1 differs from .out (the mutant reaches past the inliner)"
                fi
            done
        } > "$W/r/$n"
        rm -f "$W/$n".*
        return
    fi
    if [ "$kind" = rpneg ]; then
        local exp=${src%.sober} p pe
        {
            for p in 1 0; do
                # 毒の旗は値を問わない（空でも立つ）ので、毒なしの側は変数を渡さない
                pe=
                [ "$p" = 1 ] && pe=SOBER_REGION_POISON=1
                if ! env $pe timeout "$BTO" "$S2" build "$src" --emit=elf --passes --rt-mutant=skip-result-relocate -o "$W/$n.$p" > /dev/null 2> "$W/$n.be$p"; then
                    echo "BUILD FAIL $n (poison=$p): $(tail -n 2 "$W/$n.be$p" | tr '\n' ' ' | cut -c1-200)"; continue
                fi
                RUN_DLIM=2097152 run "$W/$n.$p" "$W/$n.r$p"
                if cmp -s "$W/$n.r$p.o" "$exp.out"; then
                    [ "$p" = 1 ] && echo "POISON NOT CAUGHT $n: mutant skip-result-relocate with SOBER_REGION_POISON matches .out"
                else
                    [ "$p" = 0 ] && echo "RPNEG BASE DIFF $n: mutant skip-result-relocate without the poison differs from .out (the subject no longer reads the stale region)"
                fi
            done
        } > "$W/r/$n"
        rm -f "$W/$n".*
        return
    fi
    if [ "$kind" = clneg ]; then
        local mu=copyloop-bound-names
        [ "$n" = flneg ] && mu=fill-len-off
        [ "$n" = fsneg ] && mu=fill-len-sub-first
        case $n in rgneg_*) mu=copyloop-range-add ;; esac
        {
            if ! timeout "$BTO" "$S2" build "$src" --emit=elf --passes --rt-mutant=$mu -o "$W/$n.x" > /dev/null 2> "$W/$n.be"; then
                echo "BUILD FAIL $n: $(tail -n 2 "$W/$n.be" | tr '\n' ' ' | cut -c1-200)"
            else
                # 壊した一括化は上限の溢れで止まらない詰めに入る（fsneg — 数秒で数十 GB）。データの上限 2 GiB で、確保が尽きた点で落とす
                RUN_DLIM=2097152 run "$W/$n.x" "$W/$n.r"
                # 期待値の終了コード（.exit — 無ければ 0）も比べる（範囲の外を読み書きしても出力が変わらない形がある）
                local ex=0
                [ -f "${src%.sober}.exit" ] && ex=$(cat "${src%.sober}.exit")
                cmp -s "$W/$n.r.o" "${src%.sober}.out" && [ "$(cat "$W/$n.r.c")" = "$ex" ] && echo "COPYLOOP CHECK NOT CAUGHT $n: mutant $mu matches .out and exit $ex"
            fi
        } > "$W/r/$n"
        rm -f "$W/$n".*
        return
    fi
    if [ "$kind" = dcneg ]; then
        {
            if ! SOBER_DEST_CONV=1 SOBER_DEST_CHECK=1 timeout "$BTO" "$S2" build "$src" --emit=elf --passes --rt-mutant=dest-conv-skip -o "$W/$n.x" > /dev/null 2> "$W/$n.be"; then
                echo "BUILD FAIL $n: $(tail -n 2 "$W/$n.be" | tr '\n' ' ' | cut -c1-200)"
            else
                RUN_DLIM=2097152 run "$W/$n.x" "$W/$n.r"
                grep -q 'unreachable' "$W/$n.r.e" || echo "DEST CHECK NOT CAUGHT $n: mutant dest-conv-skip did not panic (rc $(cat "$W/$n.r.c"))"
            fi
        } > "$W/r/$n"
        rm -f "$W/$n".*
        return
    fi
    if [ "$kind" = exp ] || [ "$kind" = expx ] || [ "$kind" = expp ] || [ "$kind" = expc ] || [ "$kind" = expi ]; then
        local exp=${src%.sober}
        # 通常は最適化なしの側（既定の側はobs / panicmsgが見る）。--mutは壊した最適化を見るので既定の側。expx = 展開のオプションの最適化なし
        local fl=--no-opt ex=0
        [ "$MUT" = 1 ] && fl=
        [ "$kind" = expx ] && ex=1
        local po=
        [ "$kind" = expp ] && { fl=; po=1; }
        local dc=
        [ "$kind" = expc ] && { fl=; dc=1; }
        local io=
        [ "$kind" = expi ] && { fl=; io=1; }
        # buildの失敗は理由を残す: 時間切れ（timeoutの124）か・終了コード・かかった秒・stderrの末尾
        local t0=$SECONDS brc=0 bto=$BTO
        # 展開のオプションは旧の形の照合で速さを問わない。最も大きい例は負荷の下でBTOを越えるので、上限を3倍にする
        [ "$n" = xex_http_delayed_cut ] && bto=$((BTO * 3))
        env ${po:+SOBER_REGION_POISON=1} ${dc:+SOBER_DEST_CONV=1 SOBER_DEST_CHECK=1} ${io:+SOBER_IRINL_OFF=1} SOBER_RAW_EXPAND=$ex timeout "$bto" "$SOBER" build "$src" $fl -o "$W/$n.raw" > /dev/null 2> "$W/$n.be" || brc=$?
        if [ $brc != 0 ]; then
            { echo "BUILD FAIL $n: $(if [ $brc = 124 ]; then echo "timed out (${bto} s)"; else echo "rc=$brc"; fi) after $((SECONDS - t0)) s"; tail -n 5 "$W/$n.be" | cut -c1-300 | sed 's/^/  /'; } > "$W/r/$n"
            rm -f "$W/$n".*
            return
        fi
        # 展開のオプションのbuildの秒（通った回も、上限BTOとの距離をログに残す）
        [ "$kind" = expx ] && echo "$((SECONDS - t0)) $n" > "$W/bt/$n"
        local RUNIN=/dev/null
        [ -f "$exp.in" ] && RUNIN=$exp.in
        run "$W/$n.raw" "$W/$n.1" "$@"
        if [ -f "$W/$n.1.oom" ]; then
            echo "MEMORY LIMIT $n: killed at the --mut memory limit ${MEMLIM_MB} MB (rc $(cat "$W/$n.1.c"))" > "$W/r/$n"
            rm -f "$W/$n".*
            return
        fi
        local want=0
        [ -f "$exp.exit" ] && want=$(tr -d ' \n' < "$exp.exit")
        {
            if ! cmp -s "$W/$n.1.o" "$exp.out"; then
                # 差の中身を残す（負荷の下でだけ出た食い違い — F-streq1。次に出たら中身で根を特定する）: 新しいstdout・stderr・終了コードを
                # scripts/.gatecache/failed/ へ写し、.out との差の頭をログへ
                local keep=scripts/.gatecache/failed/optdiff.$n.$(date +%Y%m%d-%H%M%S).$$
                echo "STDOUT DIFF $n (vs .out)"
                mkdir -p scripts/.gatecache/failed && cp "$W/$n.1.o" "$keep.out" && cp "$W/$n.1.e" "$keep.err" && cp "$W/$n.1.c" "$keep.rc" && echo "  kept: $keep.{out,err,rc}"
                diff "$W/$n.1.o" "$exp.out" | head -20 | sed "s/^/  /"
                head -5 "$W/$n.1.e" | sed "s/^/  stderr: /"
            fi
            [ "$(cat "$W/$n.1.c")" = "$want" ] || echo "EXIT DIFF $n: $(cat "$W/$n.1.c") / want $want"
            if [ -f "$exp.stderr" ]; then cmp -s "$W/$n.1.e" "$exp.stderr" || echo "STDERR DIFF $n (vs .stderr)"; fi
        } > "$W/r/$n"
        rm -f "$W/$n".*
        return
    fi
    local b1=0 b2=0
    # 参照の側 = 最適化なし + コピーのバックエンド（--backend=copy — 凍結したコピー。IRパスとバックエンドの最適化〔M4〜〕を一度に照合する）
    timeout "$BTO" "$SOBER" build "$src" --no-opt --backend=copy -o "$W/$n.raw" > /dev/null 2>&1 || b1=$?
    timeout "$BTO" "$SOBER" build "$src" -o "$W/$n.opt" > /dev/null 2>&1 || b2=$?
    # 両方が拒否（終了コード1）なら飛ばす。どちらかが落ちた（panic・シグナル・時間切れ）なら差として出す
    if [ "$b1$b2" != 00 ] && { [ "$b1" -gt 1 ] || [ "$b2" -gt 1 ]; }; then echo "BUILD DIED $n (exit --no-opt $b1 / default $b2)" > "$W/r/$n"; return; fi
    if [ "$b1$b2" = 11 ]; then : > "$W/r/$n.skip"; return; fi
    if [ "$b1" != "$b2" ]; then echo "BUILD DIFF $n" > "$W/r/$n"; return; fi
    run "$W/$n.raw" "$W/$n.1" "$@"
    run "$W/$n.opt" "$W/$n.2" "$@"
    if [ -f "$W/$n.1.oom" ] || [ -f "$W/$n.2.oom" ]; then
        echo "MEMORY LIMIT $n: killed at the --mut memory limit ${MEMLIM_MB} MB" > "$W/r/$n"
        rm -f "$W/$n".*
        return
    fi
    {
        cmp -s "$W/$n.1.o" "$W/$n.2.o" || echo "STDOUT DIFF $n"
        cmp -s "$W/$n.1.e" "$W/$n.2.e" || echo "STDERR DIFF $n"
        [ "$(cat "$W/$n.1.c")" = "$(cat "$W/$n.2.c")" ] || echo "EXIT DIFF $n: no-opt $(cat "$W/$n.1.c") / opt $(cat "$W/$n.2.c")"
    } > "$W/r/$n"
    rm -f "$W/$n".*
}
caught() { # 食い違いの出た結果があれば最初の 1 行（メモリの上限で殺された題材は数えない）
    for f in "$W"/r/*; do
        case "$f" in *.skip) continue ;; esac
        [ -s "$f" ] && ! grep -q '^MEMORY LIMIT' "$f" && { head -1 "$f"; return 0; }
    done
    return 1
}
memlim() { # メモリの上限で殺された題材の行と、memory.peak の最大
    cat "$W"/r/* 2> /dev/null | grep '^MEMORY LIMIT' | head -5 | sed 's/^/optdiff --mut: /'
    [ -s "$W/peaks" ] && echo "optdiff --mut: memory.peak max $(sort -n "$W/peaks" | tail -1 | awk '{print $1 " MB (" $2 ")"}') · limit ${MEMLIM_MB} MB · $(wc -l < "$W/peaks") runs"
}
for l in "${list[@]}"; do
    while [ "$(jobs -rp | wc -l)" -ge "$J" ]; do wait -n || true; done
    if [ "$MUT" = 1 ] && c=$(caught); then
        echo "optdiff --mut: caught — $c"
        memlim
        exit 0
    fi
    one $l &
done
if [ "$MUT" = 1 ]; then
    # 走りきるのを待たず、食い違いが出た時点で打ち切る
    while [ "$(jobs -rp | wc -l)" -gt 0 ]; do
        if c=$(caught); then echo "optdiff --mut: caught — $c"; memlim; exit 0; fi
        sleep 0.2
    done
    if c=$(caught); then echo "optdiff --mut: caught — $c"; memlim; exit 0; fi
    echo "optdiff --mut: NOT caught (${#list[@]} programs)"
    memlim
    exit 1
fi
wait
fail=0
for f in "$W"/r/*; do
    case "$f" in *.skip) continue ;; esac
    if [ -s "$f" ]; then cat "$f"; fail=1; fi
done
if [ -n "$(ls "$W"/bt)" ]; then
    read -r bs bn <<< "$(cat "$W"/bt/* | sort -n | tail -1)"
    echo "optdiff: slowest expanded build ${bs} s ($bn) of BTO ${BTO} s"
fi
ran=$(ls "$W"/r | grep -vc '\.skip$')
skipped=$(ls "$W"/r | grep -c '\.skip$')
echo "optdiff: $ran programs no-opt ≟ opt (obs entries vs expectations — transparent and expanded ($(ls "$W"/r | grep -c '^x')) and poisoned ($(ls "$W"/r | grep -c '^p[et][xd]_') + the mutant skip-result-relocate check) and inline-off ($(ls "$W"/r | grep -c '^i[et][xd]_') + the mutant irinl-arg-swap check), the rest pairwise; skipped $skipped that neither build), fail=$fail"
[ "$fail" = 0 ]
