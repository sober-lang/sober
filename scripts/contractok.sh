#!/usr/bin/env bash
# 取り込みの前の検査（契約 = チェックレベル1の全部）を回したかの判定: 指定したコミットで、レベル1を N 個に割った全部の part（gates.sh --level 1 --part i/N）か、
# 割らないレベル1の、clean な木の ALL PASS の行が、実行の記録（gitの共通ディレクトリの gates-runs.tsv — gates.sh が書く）にあるかを見る。
# 各行の選んだゲートの列のハッシュ（sel=）が、この木の gates.sh で計算した割り方と一致する行だけを数える（割り方・ゲートの表が変わった後の古い行は数えない）。
# 記録の再利用（memo — HIT）を含む行も数える（ユーザー裁定 2026-11-18: 契約は普段の gates.sh と同じ形。冷の全件は push の前にナビが main の先頭で回す）。part ごとに最後の行で決める（ALL PASS の後に同じ part が落ちていれば NG）。worktree の間で記録は共有なので、同じコミットを別の木で回した行も数える。
#   （枝の契約は、加えて gatememo.ts related で出る重いゲートの記録も要る — CONTRACTOK_BASE・CONTRACTOK_RELATED=0 で切る）
#   scripts/contractok.sh [コミット（既定 HEAD）] [N（既定 = 記録にある割り方。無ければ3）] [--from=<基点>:<枝の先端>,…]
# --from = 列車の契約（チェックレベル2 — gates.sh --level 2 --from=…・旧名 --carry=）: 組の欄 lv=2・lv=2:i/N の行を数え、scripts/carry.ts の条件がいまも成り立つことを確かめる
# （枝の先端の記録が後で変わった・条件が崩れた場合に、古い持ち越しを数えない）。持ち越しを断られた行（全部を走らせた行）も同じ組として数える
# 行が揃わないときは、レベル1の各ゲートの鍵の記録が揃っていれば、割らないレベル1を回して（全部 HIT・抜き打ちあり）その行で数える（下の「合成」— ゲートの方針 Y-1）。
# 出力: OK なら part ごとの日時・wall と wall の合計。NG なら、落ちた part のゲートと落ちたログの場所（<木>/scripts/.gatecache/failed/）、
# 足りない part を回すコマンド。終了コード 0 = OK・1 = NG・2 = 引数の誤り
set -u
cd "$(dirname "$0")/.."
carry=
pos=()
for a in "$@"; do case "$a" in --from=*) carry=${a#--from=} ;; --carry=*) carry=${a#--carry=}; echo "contractok: --carry= は --from= の旧名（移行の別名）" >&2 ;; *) pos+=("$a") ;; esac; done
set -- "${pos[@]}"
setb=lv=1; setarg="--level 1"
[ -n "$carry" ] && { setb=lv=2; setarg="--level 2 --from=$carry"; }
rev=$(git rev-parse --verify "${1:-HEAD}^{commit}" 2> /dev/null) || { echo "contractok: NG — コミットが見つからない: ${1:-HEAD}"; exit 2; }
# 追跡されていないファイル（.gitignoreの外）がある木は断る。記録の clean（gates.sh）は追跡されているファイルの変更だけを見るので、生成物の追跡し忘れ
# （新しい題材のゴールデンなど）は記録を clean のまま通り、きれいな木（mainへffした後）でだけゲートが落ちうる
if [ "$(git rev-parse HEAD 2> /dev/null)" = "$rev" ]; then
    ut=$(git status --porcelain --untracked-files=all 2> /dev/null | grep "^?? " | head -5)
    if [ -n "$ut" ]; then
        echo "contractok: NG — 作業木に追跡されていないファイルがある（コミットに足すか消す）:"
        echo "$ut" | sed "s/^?? /  /"
        exit 1
    fi
fi
runs=${GATES_RUNS:-$(git rev-parse --path-format=absolute --git-common-dir)/gates-runs.tsv}
[ "$(git rev-parse HEAD)" = "$rev" ] || echo "contractok: 注意 — この木の HEAD（$(git rev-parse --short HEAD)）は ${rev:0:12} と違う。割り方はこの木の gates.sh で計算する"
hashof() { if [ -n "$carry" ]; then scripts/gates.sh --level 2 --from="$carry" "$@" --list; else scripts/gates.sh --level 1 "$@" --list; fi | sha256sum | cut -c1-16; }
carryok=0
if [ -n "$carry" ]; then
    [ "$(git rev-parse HEAD)" = "$rev" ] || { echo "contractok: NG — --from は HEAD のコミットでだけ確かめられる（持ち越しの条件は HEAD の first-parent の列で見る）"; exit 2; }
    cerr=$(mktemp)
    out=$(NODE_NO_WARNINGS=1 node --experimental-strip-types scripts/carry.ts "$carry" 2> "$cerr"); crc=$?
    clast=$(tail -n 1 "$cerr" | cut -c1-160); rm -f "$cerr"
    [ "$crc" = 2 ] && { echo "contractok: NG — --from の形の誤り（$clast）。形 = --from=<基点>:<枝の先端>,<枝の先端>…"; exit 2; }
    if [ "$crc" = 0 ]; then
        carryok=1
        echo "contractok: 持ち越しの条件 OK（$(grep -c '^CARRY' <<< "$out")本を枝の全件から持ち越せる — $carry）"
    else
        why=$(grep -m1 '^NOCARRY' <<< "$out" | cut -c9-)
        echo "contractok: 注意 — 持ち越しの条件が成り立たない（${why:-carry.ts の終了 $crc・理由の行なし: $clast}）。持ち越した行は数えない"
    fi
fi
# 行: 1日時 2コミット 3clean 4組 5cache 6結果 7数 8sel= 9wall= 10fails= 11root= 12spot=（無い古い行もある）
# 13列目 carry=<引数>:<本数> — 持ち越した行（本数 > 0）は、持ち越しの条件がいまも成り立ち、引数が同じときだけ数える
# 組の欄の旧名（full / train — 2026-11-23 まで）は lv=1 / lv=2 に読み替える
rows() { [ -f "$runs" ] && awk -F'\t' -v r="$rev" -v ok="$carryok" -v c="carry=$carry:" '$2 == r && $3 == "clean" && ($5 == "cold" || $5 == "cache") && ($13 !~ /:[1-9][0-9]*$/ || (ok == 1 && index($13, c) == 1))' "$runs" | awk -F'\t' -v OFS='\t' '{ sub(/^full/, "lv=1", $4); sub(/^train/, "lv=2", $4); print }'; }
field() { sed -n "s/^$1=//p" <<< "$2"; }
# 枝の契約（ユーザー決定 2026-12-19 20:05）: 重い組（@place train heavy）は列車の側でだけ回るので、枝の変更が見る物に当たる重いゲート
# （gatememo.ts related <基点> — 基点 = CONTRACTOK_BASE か main との merge-base）にも、いまの木の鍵の記録（PASS）があること。無ければ名前を言って断る。OK の出口の全部で呼ぶ
related_ok() {
    if [ -z "$carry" ] && [ "${CONTRACTOK_RELATED:-1}" = 1 ]; then
        if [ "$(git rev-parse HEAD)" != "$rev" ] || [ -n "$(git status --porcelain --untracked-files=no)" ]; then
            echo "contractok: NG — 関係する重いゲートは、作業木が ${rev:0:12} に居て綺麗なときだけ確かめられる"; exit 1
        fi
        base=${CONTRACTOK_BASE:-$(git merge-base "$rev" main 2> /dev/null)}
        rel=$(NODE_NO_WARNINGS=1 node --experimental-strip-types scripts/gatememo.ts related "$base")
        if [ "$rel" != 無し ]; then
            # shellcheck disable=SC2086
            miss=$(scripts/gates.sh --gate $rel --compose 2> /dev/null | awk '$1 == "MISS" { print $2 }' | tr '\n' ' ')
            if [ -n "${miss// /}" ]; then
                echo "contractok: NG — 枝の変更（基点 ${base:0:12} から）が見る物に当たる重いゲートに、いまの木の記録が無い: $miss"
                echo "  次にすること: scripts/gates.sh --gate $miss（候補の前に作者が回す。出る名前を全部回すなら scripts/gates.sh --related=$base）"
                exit 1
            fi
            echo "contractok: 枝の変更が見る物に当たる重いゲート（基点 ${base:0:12} から）: $rel — どれも記録がある"
        else
            echo "contractok: 枝の変更が見る物に当たる重いゲート（基点 ${base:0:12} から）: 無し"
        fi
    fi
}
# 割らないレベル1の ALL PASS
fh=$(hashof)
whole=$(rows | awk -F'\t' -v h="sel=$fh" -v s="$setb" '$4 == s && $6 == "ALL PASS" && $8 == h' | tail -n 1)
if [ -n "$whole" ]; then
    related_ok
    echo "contractok: OK — ${rev:0:12} で $setarg（$(cut -f7 <<< "$whole" | sed 's/.*gates=//')本・$(cut -f5 <<< "$whole")）が ALL PASS（$(cut -f1 <<< "$whole")・wall 合計 $(field wall "$(cut -f9 <<< "$whole")")秒・割らない1本）"
    exit 0
fi
# N: 引数か、記録にある割り方（このコミットの行のうち最後のもの）か、3
n=${2:-$(rows | awk -F'\t' -v s="$setb" '$4 ~ ("^" s ":[0-9]+/[0-9]+$") { split($4, a, "/"); n = a[2] } END { print n }')}
n=${n:-3}
ok=1; sum=0; out=(); todo=()
for i in $(seq "$n"); do
    h=$(hashof --part "$i/$n")
    last=$(rows | awk -F'\t' -v s="$setb:$i/$n" -v h="sel=$h" '$4 == s && $8 == h' | tail -n 1)
    # 最後の行で決める（同じコミットで ALL PASS の後に落ちた行があれば、揺れを隠さない）
    pass=$([ "$(cut -f6 <<< "$last")" = "ALL PASS" ] && echo "$last")
    if [ -n "$pass" ]; then
        w=$(field wall "$(cut -f9 <<< "$pass")"); sum=$((sum + ${w:-0}))
        out+=("  part $i/$n: ALL PASS（$(cut -f1 <<< "$pass")・$(cut -f7 <<< "$pass" | sed 's/.*gates=//')本・$(cut -f7 <<< "$pass" | grep -o 'hit=[0-9]*')・$(cut -f5 <<< "$pass")・wall ${w}秒）")
        continue
    fi
    ok=0
    todo+=("scripts/gates.sh $setarg --part $i/$n -j 12")
    if [ -z "$last" ]; then
        out+=("  part $i/$n: 記録が無い（このコミット・clean な木・いまの割り方の行が無い）")
    else
        fl=$(field fails "$(cut -f10 <<< "$last")"); rt=$(field root "$(cut -f11 <<< "$last")")
        out+=("  part $i/$n: $(cut -f6 <<< "$last")（$(cut -f1 <<< "$last")）— 落ちたゲート: ${fl:-（記録なし）}")
        [ -n "$fl" ] && [ -n "$rt" ] && for g in ${fl//,/ }; do
            lg=$(ls -t "$rt/scripts/.gatecache/failed/$g".*.log 2> /dev/null | head -n 1)
            out+=("    $g のログ: ${lg:-（$rt/scripts/.gatecache/failed/ に無い）}")
        done
    fi
done
if [ "$ok" = 1 ]; then
    related_ok
    echo "contractok: OK — ${rev:0:12} で $setarg の $n 個の part が全部 ALL PASS（wall 合計 ${sum}秒）"
    printf '%s\n' "${out[@]}"
    exit 0
fi
# 合成（ゲートの方針 Y-1）: 1回の実行の行が揃っていなくても、レベル1の各ゲートに、いまの木の鍵（gatememo の鍵）の記録があれば合成できる（gates.sh --level 1 --compose —
# 契約は HIT を含む普段の gates.sh と同じ形なので、冷の印と日数は問わない。@nondet・@always は同じコミットの記録だけ）。全部が揃ったら、割らないレベル1を1回回す
# （全部が HIT になり、普段の回と同じ抜き打ち〔HIT から1本の走らせ直しとミュータントの回〕が走って、全件の行が記録に残る — 合成だけで普段の回の検査を省かない）。
# 鍵は作業木から計算するので、作業木が rev に居て綺麗なときだけ見る。列車の契約（--from）は持ち越しの条件が要るので合成しない。CONTRACTOK_COMPOSE=0 で切る
co=""
if [ -z "$carry" ] && [ "${CONTRACTOK_COMPOSE:-1}" = 1 ] && [ "$(git rev-parse HEAD)" = "$rev" ] && [ -z "$(git status --porcelain --untracked-files=no)" ]; then
    co=$(scripts/gates.sh --level 1 --compose 2> /dev/null | grep -E '^(OK|MISS) ')
    if [ -n "$co" ] && ! grep -q '^MISS ' <<< "$co"; then
        echo "contractok: 合成 — $setarg の $(grep -c '^OK ' <<< "$co") 本に鍵の同じ記録がある。抜き打ちのために割らないレベル1を回す（全部 HIT の見込み）"
        lg=$(mktemp)
        scripts/gates.sh --level 1 > "$lg" 2>&1
        grep -E '^gates: (memo|ALL PASS|FAIL)|^  FAIL' "$lg" | head -12 | sed 's/^/  /'
        rm -f "$lg"
        exec env CONTRACTOK_COMPOSE=0 "$0" "$@"
    fi
fi
echo "contractok: NG — ${rev:0:12} で $setarg の part が揃っていない（N = $n）"
printf '%s\n' "${out[@]}"
if [ -n "$co" ]; then
    echo "  合成では $(grep -c '^MISS ' <<< "$co") 本が足りない（足りないゲートだけを回せば合成できる: scripts/gates.sh --level 1 --gate $(awk '$1 == "MISS" { print $2 }' <<< "$co" | tr '\n' ' ')）:"
    grep '^MISS ' <<< "$co" | head -10 | sed 's/^/    /'
fi
echo "  次にすること: 落ちたゲートを直してコミットし直すか、足りない part を回す（clean な木）:"
printf '    %s\n' "${todo[@]}"
echo "  （サーバーでは .pair/tools/gqfull.sh <レーン> が part を待ち行列に順に並べる）"
exit 1
