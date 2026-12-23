#!/usr/bin/env bash
# stopcheck（language.md 27節「停止のリクエスト」・28節「Serveの止め方」）: testdata/stopcheck/server.soberをビルドし、SIGTERM・SIGINTとstop: で止めたときに
# 相手が見るもの（FIN・Connection: close・GOAWAY・close_notify・断り）とプロセスの終わり方を、ringとepollの経路・ワーカー1と4で照合する（本体 = scripts/stopcheck.ts）。
# PID 1の終了コード（unshare -rpf）は、利用者の名前空間が使えない環境ではFAIL（SOBER_GATES_ALLOW_SKIPにunshareを書いたときだけ飛ばす。gatelib.shのcant）
#   scripts/stopcheck.sh [検査の名前]
#   scripts/stopcheck.sh --mutants  検出の確認: rtの変異6本が、それぞれの検査で赤になること
set -uo pipefail
cd "$(dirname "$0")/.."
S2=${STAGE2:-out/stage2/sober2}
source scripts/gatelib.sh
pid1=1
if ! timeout 5 unshare -rpf --kill-child true > /dev/null 2>&1; then
    cant stopcheck unshare "the PID 1 stop (unshare -rpf is not available)" || exit 1
    pid1=0
fi
W=$(mktemp -d)
# 検査が止められても、ここで建てたサーバー（$W の中の実行ファイル）を残さない（要求を待つ形のサーバーは自分では終わらない）
trap 'pkill -KILL -f "^$W/" 2> /dev/null; rm -rf "$W"' EXIT
trap 'exit 1' TERM INT HUP
C=testdata/crypto/httparena-server
build() { # $1 = 出力（-logを足した名前にlog.soberの方も）・$2 = 追加のオプション
    "$S2" build testdata/stopcheck/server.sober ${2:+"$2"} -o "$1" > "$1.blog" 2>&1 && "$S2" build testdata/stopcheck/log.sober ${2:+"$2"} -o "$1-log" > "$1.blog" 2>&1 ||
        { echo "stopcheck: FAIL build $2 ($(head -c 300 "$1.blog"))"; return 1; }
}
run() { # $1 = 実行ファイル・$2 = 検査の名前
    STOPCHECK_PID1=$pid1 node --experimental-strip-types --no-warnings scripts/stopcheck.ts "$1" "$C.crt" "$C.key" "$2"
}
if [ "${1:-}" = "--mutants" ]; then
    fail=0
    for mt in stop-nonudge:idle stop-nowait:other stop-nodrain:slow stop-nolimit:cut stop-keep:slow stop-keep:h2 orph-send:term-cut; do
        m=${mt%%:*} t=${mt##*:}
        [ -x "$W/$m" ] || build "$W/$m" "--rt-mutant=$m" || { fail=1; continue; }
        r=$(run "$W/$m" "$t" 2>&1 | tail -n 1)
        case "$r" in
            "stopcheck: "*"fail=0") echo "stopcheck: FAIL mutant $m was not caught by $t ($r)"; fail=1 ;;
            "stopcheck: "*) echo "stopcheck: mutant $m caught by $t ($r)" ;;
            *) echo "stopcheck: FAIL mutant $m: no result ($r)"; fail=1 ;;
        esac
    done
    [ "$fail" = 0 ] && echo "stopcheck: 6 mutants caught"
    exit $fail
fi
build "$W/server" "" || exit 1
# ガイドの例（ポートが 8080 に決まっていて、自分では止まらない）: ポートを 0 にした写しを建てる（番号はカーネルが選ぶ。検査が /proc から引く）。替える所は1つ（増えたらここで落ちる）
for e in web_server_handle web_server_serve; do
    [ "$(grep -c '":8080"' "examples/$e.sober")" = 1 ] || { echo "stopcheck: FAIL examples/$e.sober does not have exactly one \":8080\""; exit 1; }
    sed "s/\":8080\"/\"127.0.0.1:0\"/" "examples/$e.sober" > "$W/$e.sober"
    "$S2" build "$W/$e.sober" -o "$W/server-$e" > "$W/$e.blog" 2>&1 || { echo "stopcheck: FAIL build examples/$e.sober ($(head -c 300 "$W/$e.blog"))"; exit 1; }
done
# データベースを使う例は、PG_URL が無いときの出力と終了コードだけを見る
"$S2" build examples/web_server_pool.sober -o "$W/server-pool" > "$W/pool.blog" 2>&1 || { echo "stopcheck: FAIL build examples/web_server_pool.sober ($(head -c 300 "$W/pool.blog"))"; exit 1; }
got=$(env -u PG_URL timeout 10 "$W/server-pool" 2>&1); ec=$?
[ "$got" = "PG_URL is not set" ] && [ $ec = 1 ] || { echo "stopcheck: FAIL examples/web_server_pool.sober without PG_URL: exit $ec, output [$got]"; exit 1; }
run "$W/server" "${1:-}"
