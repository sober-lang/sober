#!/usr/bin/env bash
# reqinst（リクエスト1件の固定費の検査）: bench/httparena/main.soberを今の木のstage2でビルドし、題材ごとにcallgrindで
# 「命令/リクエスト」（ireq）と「熱い64 B行の数」（hot64 — リクエストあたり0.45回以上実行された命令を含む64 Bの行・ホットパスのコードの足跡 = L1iの基準）を測り、
# bench/ratchet.txtの `srv/<題材> ireq <上限>` / `srv/<題材> hot64 <上限>` と照合する。機能を足すタスクでも、全リクエストのパスの固定費が増えたら赤になる
# （1タスクずつの増分はGHAのA/Bの分解能〔±2.5〜3%〕の下に隠れるので、しきい値は揺れの幅だけの余白で引く — × 1.005の余白では1タスク +20命令/リクエストが素通りする）。
#   scripts/reqinst.sh          照合。越えたら赤 — 正当な増えならireqは実測 + 2、hot64は実測で再設定し、報告とコミットに明記して事後承認。
#                               ireqが0.5%以上・hot64が1行でも下がったら仕上げ直しのnote
#   scripts/reqinst.sh --mut    自己検査: ミュータント4本を焼いたコンパイラをそれぞれ自己buildでビルドし（1本約15秒）、それでビルドしたサーバが赤になることを確認する
#                               （全部赤 = 終了0）。dispatch = std/http/serverのdispatch（全リクエストのパス）にリクエストごとのコピーと分岐〔約 +5命令/リクエスト〕・
#                               pgrow = std/pgのrowOf（DataRowの受け — 行ごと）に同じ形のコピーと分岐（asyncdbのしきい値だけで照合）・
#                               respcopy = 方針のある行の応答を policed へ値で渡す形（本文のコピーが1回増える。jsonのしきい値だけで照合）・
#                               h2child = HTTP/2 のストリームの子の本体を展開しない形（要求ごとの task の開始とスロットの確保が増える。h2cjsonのしきい値だけで照合）
# 題材 asyncdb は別のサーバ（bench/asyncdb — async-db の 20 行を std/pg のプールから読む）を、PostgreSQL の代役（bench/pgstub — 決まった表を返す）を相手に測る。
# callgrindに掛けるのはサーバだけで、代役は別のCPUで素のまま走らせる（代役はバッチごとのレスポンスを1回の送りで返す — サーバのrecvの切れ目を揺らさない）。
# 代役はミューテーションのタスクでも今の木のstage2でビルドする（ミューテーションはサーバの側にだけ当てる）
# 計測ツール = callgrind（W1・SOBER_IO=2〔epollのパス — ringはcallgrindで測れない〕・SOBER_HASH_SEED=0）。バッチ20と220（× 16リクエスト）の2本の差 ÷ 3,200 =
# 起動・接続・終了を除いたリクエスト1件の命令。同じELFの揺れ = ireq ±0.8・hot64 0。perf statのinstructions:uは揺れ（±数命令/リクエスト — 起動と終了が混ざる）と
# 権限（perf_event_paranoid）が要り、足跡（番地ごとの回数）も取れない。
# valgrindはVALGRIND → PATH → /nix/storeの順に探す。valgrindかCPUの数が足りなければFAIL（SOBER_GATES_ALLOW_SKIPにvalgrind・cpusを書いたときだけSKIP。gatelib.shのcant）。題材の足し方 = scripts/reqinst.tsの冒頭
set -uo pipefail
export SOBER_HASH_SEED=0
cd "$(dirname "$0")/.."
R=$PWD
# STAGE2の明示が無ければstage2を今のcompiler/ とstd/ に合わせる（stage2はstdを焼き込む — 古いstage2でビルドすると古いstdのサーバができる）
[ -n "${STAGE2:-}" ] || scripts/stage2.sh --quiet || exit 1
S2=${STAGE2:-out/stage2/sober2}
case "$S2" in /*) ;; *) S2=$R/$S2 ;; esac
mut=0
[ "${1:-}" = --mut ] && mut=1
source scripts/gatelib.sh
need_valgrind reqinst "the per-request instruction counts"; vc=$?
[ $vc = 2 ] && exit 1
[ $vc = 1 ] && exit 0
# 客とサーバを別のCPUに1つずつ固定する（affinityの最後の2つ・asyncdbの代役は最後から3つ目。3つ無ければasyncdbはcpusの条件）。固定しないと、1バッチあたりの空読みの周回が客との競り合いで変わり、±2.5%揺れる
# （同じCPUに置く形は空きCPUでは決定的〔−97命令/リクエストの別の値〕だが、他のプロセスとCPUを分け合うと揺れる）
mapfile -t cpus < <(taskset -pc $$ | sed 's/.*: //' | tr ',' '\n' | awk -F- '{ if (NF == 2) for (i = $1; i <= $2; i++) print i; else print $1 }')
if [ "${#cpus[@]}" -lt 2 ]; then
    cant reqinst cpus "the per-request instruction counts (fewer than 2 CPUs to pin the client and the server apart)" && exit 0
    exit 1
fi
CS=${cpus[${#cpus[@]} - 1]}
CC=${cpus[${#cpus[@]} - 2]}
CP=$([ "${#cpus[@]}" -ge 3 ] && echo "${cpus[${#cpus[@]} - 3]}")
W=$(mktemp -d)
trap 'kill $(jobs -p) 2> /dev/null; rm -rf "$W"' EXIT
K1=20
K2=220

# ready <port> を出すまで待つ（出さずに死ぬか 120 秒で空）
ready() { # ready <出力のファイル> <pid> [<行の頭 — 既定 ready・TLS の題材は tls-ready>]
    local i port="" rk=${3:-ready}
    for i in $(seq 1200); do
        port=$(awk -v k="$rk" '$1 == k { print $2; exit }' "$1" 2> /dev/null)
        [ -n "$port" ] && break
        kill -0 "$2" 2> /dev/null || break
        sleep 0.1
    done
    echo "$port"
}

measure() { # measure <srv> <題材> <格納場所の頭> [<環境>…] → 「ireq <x> hot64 <n>」
    local srv=$1 subj=$2 o=$3 K wakes= vp port rk=ready crt=/nonexistent key=/nonexistent tp=0 hp=0 lo k1=$K1 k2=$K2
    shift 3
    # tls* の題材は TLS の port（本家と同じ対の証明書 — 握手の分は束の差で消える）。tls.Serve は自分で listen するので port を渡す
    # （一時ポートの範囲の外から選ぶ — 並べて走るゲートの客の送信元ポートと重ならないように。fdcap と同じ形）
    # h2t* は同じ対の証明書で、HTTP/2 の TLS の port へ（tls* の port も要るので、続きの番号を渡す）
    case $subj in tls*|h2t*)
        rk=tls-ready; crt=$R/testdata/crypto/httparena-server.crt; key=$R/testdata/crypto/httparena-server.key
        lo=$(cut -f1 /proc/sys/net/ipv4/ip_local_port_range); tp=$((2000 + RANDOM % (lo > 2100 ? lo - 2100 : 1)))
        case $subj in h2t*) rk=h2-tls-ready; hp=$((tp + 1)) ;; esac ;;
    esac
    case $subj in h2c*) rk=h2c-ready ;; esac
    # tlscut は1要求ごとにサーバーが眠るのを2回待つので、束を1/5にする
    case $subj in tlscut) k1=4; k2=44 ;; esac
    # TLS の題材は、要求ごとにサーバーが眠るのを待つので計測が長く、混んだ機械ではさらに延びる。要求1本で起きる回数を渡して、タイマーで余分に起きた分を差し引く
    case $subj in tlsrecv) wakes=1 ;; tlscut) wakes=2 ;; h2*) wakes=0.0625 ;; esac   # h2* は束（16本）ごとに1回
    for K in $k1 $k2; do
        : > "$o.srv.$K"
        env "$@" SOBER_WORKERS=1 SOBER_IO=2 SOBER_MDWE=0 TLS_CERT=$crt TLS_KEY=$key \
            taskset -c $CS "$VG" --tool=callgrind --dump-instr=yes --callgrind-out-file="$o.$K" "$srv" 0 $tp 0 $hp > "$o.srv.$K" 2>&1 &
        vp=$!
        port=$(ready "$o.srv.$K" $vp $rk)
        # tls-ready と h2-tls-ready は listen の前に出るので、受け口が開くまで待つ
        if [[ $rk = *tls-ready ]] && [ -n "$port" ]; then
            for _ in $(seq 600); do (exec 3<>/dev/tcp/127.0.0.1/$port) 2> /dev/null && break; sleep 0.1; done
        fi
        [ -n "$port" ] || { echo "reqinst: サーバが ready を出さない（$subj）: $(tail -c 300 "$o.srv.$K")" >&2; kill $vp 2> /dev/null; return 1; }
        NODE_NO_WARNINGS=1 taskset -c $CC node --experimental-strip-types scripts/reqinst.ts cli "$port" $K "$subj" 16 $vp 2> "$o.cli.$K" \
            || { echo "reqinst: 客が失敗（$subj 束 $K）: $(cat "$o.cli.$K")" >&2; kill $vp 2> /dev/null; return 1; }
        kill -TERM $vp
        wait $vp 2> /dev/null
        [ -s "$o.$K" ] || { echo "reqinst: callgrind の出力が無い（$subj 束 $K）" >&2; return 1; }
    done
    # 調べもの用（REQINST_KEEP=<dir>）: callgrind の出力を残す
    [ -n "${REQINST_KEEP:-}" ] && cp "$o.$k1" "$o.$k2" "$REQINST_KEEP/"
    NODE_NO_WARNINGS=1 node --experimental-strip-types scripts/reqinst.ts acct "$o.$k1" "$o.$k2" $((k2 - k1)) "$srv.syms" $wakes 2> "$o.acct"; local arc=$?
    [ -s "$o.acct" ] && cat "$o.acct" >&2
    return $arc
}

# ミュータントのコンパイラを $W/mut-<名>/sober2にビルドする（stdの1関数にコピーと分岐 — sedの式は「当てたマーク」の行を足す）
mkmut() { # mkmut <名> <std の相対パス。compiler/ のファイルは ../<相対パス>> <sed の式>
    local d=$W/mut-$1 f
    mkdir -p "$d/tree"
    cp -r src/compiler/. "$d/tree/"
    cp -r src/std "$d/tree/std"
    f=$d/tree/std/$2
    sed -i "$3" "$f"
    grep -q 'reqinst mutant' "$f" || { echo "reqinst --mut: FAIL — 変異 $1 を当てる行が $2 に見つからない"; return 1; }
    (cd "$d/tree" && SOBER_WORKERS=1 "$S2" build app -o "$d/sober2" > "$d/build.log" 2>&1) || { echo "reqinst --mut: FAIL — 変異 $1 のコンパイラが建たない: $(tail -c 400 "$d/build.log")"; return 1; }
}

mapfile -t subjs < <(awk '$1 ~ /^srv\// && $2 == "ireq" { sub(/^srv\//, "", $1); print $1 }' bench/ratchet.txt)
[ "${#subjs[@]}" -gt 0 ] || { echo "reqinst: FAIL — bench/ratchet.txt に srv/<題材> ireq の行が無い"; exit 1; }
has_db=0
for subj in "${subjs[@]}"; do [ "$subj" = asyncdb ] && has_db=1; done
PGP=""
if [ $has_db = 1 ] && [ -n "$CP" ]; then
    "$S2" build bench/pgstub --emit=elf --passes -o "$W/pgstub" > "$W/stub.log" 2>&1 || { echo "reqinst: FAIL build bench/pgstub: $(tail -c 400 "$W/stub.log")"; exit 1; }
    # レスポンスの前に300 µs待たせる: サーバがPGのレスポンスを読みに行った時点では届いていない形（本物のPGと同じ）に揃え、サーバの待ちの回数を揃える
    # （待たせないと、読みに行った時点で届いているかが回ごとに変わり ±15命令/リクエスト揺れる。待たせてもrtの待ちのパスで ±7残る — しきい値の余白はratchetの注記）
    taskset -c $CP "$W/pgstub" 0 300 > "$W/stub.out" 2>&1 &
    PGP=$(ready "$W/stub.out" $!)
    [ -n "$PGP" ] || { echo "reqinst: FAIL — 代役（bench/pgstub）が ready を出さない: $(tail -c 300 "$W/stub.out")"; exit 1; }
fi

fail=0
lfail=0   # 線との比較の赤（ratchet_cmp — 線の値の変更は記録の実測で再判定される）。fail = 線のほかの検査
n=0
# keepcg <題材>: 線を越えた回の callgrind の出力と関数の番地の表を失敗のログの場所に残す（揺れた回の関数ごとの差を後で取る — F-reqinstload1）
keepcg() {
    local d=scripts/.gatecache/failed/reqinst-cg-$1.$(date +%Y%m%d-%H%M%S)
    [ -d "$d" ] && return
    mkdir -p "$d" && cp "$W/cg-$1".* "$d/" 2> /dev/null
    if [ "$1" = asyncdb ]; then cp "$W/srv-asyncdb.syms" "$d/syms"; else cp "$W/srv.syms" "$d/syms"; fi
    echo "  callgrind の出力を残した: $d"
}

# run_all <コンパイラ> <題材の絞り（allか題材の名）> — ビルドして測ってしきい値と照合し、fail / nを足す
run_all() {
    local cc=$1 only=$2 subj s got ireq hot col v lim srv rc
    "$cc" build bench/httparena/main.sober --emit=elf --passes -o "$W/srv" > "$W/build.log" 2>&1 || { echo "reqinst: FAIL build bench/httparena/main.sober: $(tail -c 400 "$W/build.log")"; fail=$((fail + 1)); return; }
    # 番地の表（時間の経過で走る関数の命令を外す — scripts/reqinst.ts の CLOCKED）
    "$cc" build bench/httparena/main.sober --emit=syms --passes -o "$W/srv.syms" > "$W/syms.log" 2>&1 || { echo "reqinst: FAIL syms bench/httparena/main.sober: $(tail -c 400 "$W/syms.log")"; fail=$((fail + 1)); return; }
    if [ $has_db = 1 ]; then
        "$cc" build bench/asyncdb --emit=elf --passes -o "$W/srv-asyncdb" > "$W/build-db.log" 2>&1 || { echo "reqinst: FAIL build bench/asyncdb: $(tail -c 400 "$W/build-db.log")"; fail=$((fail + 1)); return; }
        "$cc" build bench/asyncdb --emit=syms --passes -o "$W/srv-asyncdb.syms" > "$W/syms-db.log" 2>&1 || { echo "reqinst: FAIL syms bench/asyncdb: $(tail -c 400 "$W/syms-db.log")"; fail=$((fail + 1)); return; }
    fi
    for subj in "${subjs[@]}"; do
        [ "$only" = all ] || [ "$only" = "$subj" ] || continue
        s=$(date +%s)
        if [ "$subj" = asyncdb ]; then
            if [ -z "$PGP" ]; then
                cant reqinst cpus "srv/asyncdb (fewer than 3 CPUs to pin the client, the server and the PG stand-in apart)" || fail=$((fail + 1))
                continue
            fi
            # プールは 10 本（DATABASE_MAX_CONN 16 − 6）: 既定の 250 本は callgrind の下で起動時に RegionExceeded（slot_capacity）になる。測るのは 1 接続なので本数は数えに効かない
            got=$(measure "$W/srv-asyncdb" asyncdb "$W/cg-asyncdb" DATABASE_URL=postgres://bench:bench@127.0.0.1:$PGP/benchmark DATABASE_MAX_CONN=16) \
                || { echo "FAIL asyncdb: 計測できない"; fail=$((fail + 1)); continue; }
        else
            got=$(measure "$W/srv" "$subj" "$W/cg-$subj" DATASET_PATH=testdata/httpcheck/dataset.json) || { echo "FAIL $subj: 計測できない"; fail=$((fail + 1)); continue; }
        fi
        read -r _ ireq _ hot <<< "$got"
        for col in ireq hot64; do
            v=$([ $col = ireq ] && echo "$ireq" || echo "$hot")
            n=$((n + 1))
            ratchet_cmp bench/ratchet.txt "srv/$subj" $col "$v"; rc=$?
            lim=$RATCHET_LIM
            if [ $rc = 3 ]; then lfail=$((lfail + 1))
            elif [ $rc = 2 ]; then
                echo "FAIL srv/$subj $col = $v — bench/ratchet.txt に行が無い"; lfail=$((lfail + 1))
            elif [ $rc = 1 ]; then
                # 同じ木で負荷の下にだけ越えたことのある行（tlsrecv の ireq・asyncdb の hot64）は、台帳の名前を添える（赤のまま）
                case "$subj $col" in "asyncdb hot64") ld="・この行は負荷の下で動いたことがある — F-reqinstload1" ;; *) ld="" ;; esac
                echo "FAIL srv/$subj $col = $v > $lim（bench/ratchet.txt — 全要求の道の固定費の増え。正当なら引き直して事後追認 — 冒頭の注$ld）"; lfail=$((lfail + 1))
                [ "$cc" = "$S2" ] && keepcg "$subj"
            elif awk -v v="$v" -v l="$lim" -v c=$col 'BEGIN { exit !(c == "ireq" ? v * 1.005 < l : v < l) }'; then
                echo "note srv/$subj $col = $v — 上限 $lim より下がった（bench/ratchet.txt を締め直す）"
            else
                echo "ok: srv/$subj $col = $v ≤ $lim"
            fi
        done
        echo "  ($subj: $(( $(date +%s) - s )) s)"
    done
}

if [ $mut = 1 ]; then
    bad=0
    # 鳴ったと数えるのは、線を越えた行があり、ほかの失敗（ビルドや計測の失敗）が無い時だけ
    # dispatch: dispatchでリクエストのpathの長さをmutの局所にコピーして読み戻し、分岐する（全リクエストのパスに数命令）
    mkmut dispatch http/server/server.sober '/^func dispatch(t Table, r Request) Response {$/,/^}$/ s|^    pb := bytes(r.path)$|&\n    // reqinst mutant\n    mut mutw := len(pb)\n    mutw = mutw * 3 + len(routes)\n    if mutw == 9999991 {\n        return unrouted(t, r, pb)\n    }|' || exit 1
    fail=0; lfail=0; n=0
    GATE_MEAS= run_all "$W/mut-dispatch/sober2" all
    if [ $lfail -gt 0 ] && [ $fail = 0 ]; then echo "reqinst --mut: caught dispatch — $lfail / $n lines red"; else echo "reqinst --mut: FAIL — 変異 dispatch（dispatch に要求ごとの写し）が鳴らない"; bad=1; fi
    # respcopy: 方針のある行のResponseを、仮引数で受けて欄を書く関数（policed）へ渡す形に戻す（本文のコピーが要求ごとに1回増える — srv/jsonのしきい値だけで照合）
    mkmut respcopy http/server/server.sober 's|^    return handled(t, k, rr)$|    // reqinst mutant\n    return policed(routes[k].handler(rr), routes[k].cache)|' || exit 1
    fail=0; lfail=0; n=0
    GATE_MEAS= run_all "$W/mut-respcopy/sober2" json
    if [ $lfail -gt 0 ] && [ $fail = 0 ]; then echo "reqinst --mut: caught respcopy — $lfail / $n lines red"; else echo "reqinst --mut: FAIL — 変異 respcopy（応答の本文のコピー）が鳴らない"; bad=1; fi
    # h2child: HTTP/2 のストリームの子の本体を、子の task の本体へ展開しない
    mkmut h2child ../loader/funcs.sober 's/ || StrIs(t, fd\.a, "h2Child")) {$/) { \/\/ reqinst mutant/' || exit 1
    fail=0; lfail=0; n=0
    GATE_MEAS= run_all "$W/mut-h2child/sober2" h2cjson
    if [ $lfail -gt 0 ] && [ $fail = 0 ]; then echo "reqinst --mut: caught h2child — $lfail / $n lines red"; else echo "reqinst --mut: FAIL — 変異 h2child（ストリームの子の本体を展開しない）が鳴らない"; bad=1; fi
    # pgrow: rowOf（DataRowの受け）で列の数をmutの局所にコピーして読み戻し、分岐する（行ごとに数命令 — asyncdbの20行で約 +100命令/リクエスト）
    if [ -z "$PGP" ]; then
        if [ $has_db = 0 ]; then echo "reqinst --mut: FAIL: 変異pgrowを当てるsrv/asyncdbの行がbench/ratchet.txtに無い"; bad=1
        else cant reqinst cpus "mutant pgrow (fewer than 3 CPUs)" || bad=1; fi
    else
        mkmut pgrow pg/pg.sober '/^func rowOf(body \[\]byte, cols \[\]int, fmts \[\]int) (Row, error?) {$/,/^}$/ s|^    nc := internal.pgwire.RowLen(body)$|&\n    // reqinst mutant\n    mut mutw := nc\n    mutw = mutw * 3 + len(cols)\n    if mutw == 9999991 {\n        return emptyRow(), internal.pgwire.Protocol{}\n    }|' || exit 1
        fail=0; lfail=0; n=0
        GATE_MEAS= run_all "$W/mut-pgrow/sober2" asyncdb
        if [ $lfail -gt 0 ] && [ $fail = 0 ]; then echo "reqinst --mut: caught pgrow — $lfail / $n lines red"; else echo "reqinst --mut: FAIL — 変異 pgrow（rowOf に行ごとの写し）が鳴らない"; bad=1; fi
    fi
    exit $bad
fi
# 調べもの用: REQINST_ONLY=<題材> で1つの題材だけを測る（ゲートは all）
run_all "$S2" "${REQINST_ONLY:-all}"
# 段 seal（ネットワークを通さない決まった形）: aesgcm.SealInto で 10,240 B を TLS 1.3 の記録の形に封じる1回の命令数（testdata/reqinst/seal.sober を
# 回数 10 と 110 で callgrind に掛けた差 ÷ 100）。srv/tlsrecv は応答を小さくして送りの道を網から外したので、封じる計算の部分はここで見る
# （送りの記録の切り方・書き込みは負荷に依るので見ない — report-bld-208）
seal_stage() {
    local k t10 t110 v rc
    "$S2" build testdata/reqinst/seal.sober --emit=elf --passes -o "$W/seal" > "$W/seal.log" 2>&1 || { echo "reqinst: FAIL build testdata/reqinst/seal.sober: $(tail -c 300 "$W/seal.log")"; fail=$((fail + 1)); return; }
    for k in 10 110; do
        taskset -c $CS "$VG" --tool=callgrind --callgrind-out-file="$W/seal.$k" "$W/seal" $k > "$W/seal.out.$k" 2>&1
        rc=$?
        if [ $rc = 2 ]; then cant reqinst aes "seal/aesgcm10k (no AES-NI and PCLMULQDQ)" || fail=$((fail + 1)); return; fi
        [ $rc = 0 ] || { echo "reqinst: FAIL seal $k rc $rc: $(tail -c 300 "$W/seal.out.$k")"; fail=$((fail + 1)); return; }
    done
    t10=$(awk '/^totals:/ { print $2 }' "$W/seal.10"); t110=$(awk '/^totals:/ { print $2 }' "$W/seal.110")
    v=$(awk -v a="$t10" -v b="$t110" 'BEGIN { printf "%.1f", (b - a) / 100 }')
    n=$((n + 1))
    ratchet_cmp bench/ratchet.txt seal/aesgcm10k ireq "$v"; rc=$?
    if [ $rc = 3 ]; then lfail=$((lfail + 1))
    elif [ $rc = 2 ]; then echo "FAIL seal/aesgcm10k ireq = $v — bench/ratchet.txt に行が無い"; lfail=$((lfail + 1))
    elif [ $rc = 1 ]; then echo "FAIL seal/aesgcm10k ireq = $v > $RATCHET_LIM（bench/ratchet.txt — 封じる計算の増え）"; lfail=$((lfail + 1))
    else echo "ok: seal/aesgcm10k ireq = $v ≤ $RATCHET_LIM"; fi
}
seal_stage
echo "reqinst: $n lines (srv/* ireq / hot64 and seal/aesgcm10k in bench/ratchet.txt), fail=$fail, ratchet fail=$lfail"
[ $fail = 0 ] && meas_body_ok
[ $fail = 0 ] && [ $lfail = 0 ]
