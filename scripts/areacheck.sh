#!/usr/bin/env bash
# areacheck: 接続のtaskのエリア（language.md 11 節 — 本体より下のスタックはワーカーのエリア・止まると所有エリアと交換）の保存則の検査。
# testdata/areacheck/srv.soberの接続のtaskに4つのパス（普通に返る・ディープスリープの後に返る・panicで死ぬ・Serveの期限でスリープしたまま捨てられる）を
# 踏ませ、相ごとにscripts/areacheck.tsが外から全チャンクのTC_AREAと全ワーカーのWK_AREAを読んで見る:
#   (1) 所有エリアの多重集合 = チャンクのスタックの領域の全部 ∪ ワーカーのエリアの全部（数 = チャンクの数 + W・重複なし・持ち主のないエリアなし）
#   (2) チャンクの退避rspは持つエリアの中（自分の領域を持つときだけページ0も）
#   (3) 切り替えの点で、止まるtaskの今のrspと再開するtaskの退避したrspは、持つエリアか自分のチャンクのページ0の中。rtが照合する（検査のビルド = ミュータント91。
#       外ならrtが印字して終了コード103）。同じビルドは、待ちのチェーンに積む点で「どのチェーンにも居ない」も照合する（netpoll.sober awOffCheck）。保存則の主の走行はこのビルドで回す
#   シャロースリープ（受けでスリープする接続 — 交換せず退避も持たない: TCBのワード0は本体の戻り先）は退避rspの照合から外し、その数（shallow）を数える
# 交換が起きていること（所有エリアが自分でないチャンク > 0）とarea_far = 0も。遠いパスの1行 = ミュータント60（全関数の枠 +512 B — 本体がページ0に入らず
# 所有エリアの上の連続の形）で (1)(2) が保たれ交換0・area_far > 0。
# 本体の太い題材（srvのfar — 本体の枠がページ0の余白に入らず遠いパスを通る）の行: スリープしている接続の「常駐のスタックのページ」の型の集合（parked /
# deep-wait / after-deep-waitの相）が、エリアを使わないELF（ミュータント66 — 段1の前のスタックの形）と一致する（遠いパスは所有エリアが自分の領域ならその場で連続）。
# ディープスリープの後の受け（所有エリアとワーカーのエリアを交換してからシャロースリープする — LedgerのparkSwap > 0）ともう一度のディープスリープ（deep-againの相）も踏む。
# エリアの予約ページ（task.sober）: シャロースリープしているtaskの予約ページの深度は全部空（相ごとに退避の対を外から読む）・ディープスリープする /holdとシャロースリープしてウェイクアップする /okが同じ
# ワーカーで混ざっても /holdはスリープする前のpathを返す・途中のリクエストを持って待つ接続はディープスリープする（parkDeepWin > 0 — splitの相）。
# 毎回、ミュータント62（出口形を外す）・63 / 64（交換のtaskの側だけ / ワーカーの側だけ）・65（遠いパスでいつも所有エリアの頂上へ付け替える — ページ0の余白が空いて
# スリープしている接続のスタックのページが1枚増える）・67（シャロースリープの記しを付けない — シャロースリープするチャンク0）・68（完了でレジスタを読み戻さない）・70（交換してシャロースリープしたのに
# ワーカーのエリアの上のフラグを立てない）・71（本体がページ0にあるフラグを見ない — 遠いパスの本体もシャロースリープする）・138（72 = ウェイクアップしたシャロースリープを期限のチェーンから外さない + 積む点の照合 —
# Serveの期限でスリープしたままウェイクアップされるパス）・74（ウェイクアップされた本体に誤りを返す — 完了の値が本体に届く証）・78（エリアの予約ページの中身を見ずにシャロースリープする）・
# 79（中身の判定からフィールドr = 0〔途中のリクエストを持つ深度〕を抜く）・153（80 = ウェイクアップした点で予約ページの深度を付け替えない + 着地の点の錨の照合）・81（予約ページから小さいスロットへ移した深度も予約ページの始まりで空を比べる — 大きい本文の後に毎回ディープスリープする）が落ち、73（ウェイクアップされたをいつも見直し〔2〕に —
# 本体がもう一度rt.netwaitを呼ぶパス）が保存則と答えを保つことを確認する
# 縮退の相（/inl）: 入場できない子をhandlerの上でその場で走らせ、子がJoin・ディープスリープ・自分のサーバへの接続の待ちをする。答えの値が正しく、(1)〜(3)が保たれる。
# ミュータント90（縮退した子の間も親のフラグとAREA_NEARを残す。子の本体の入口がエリアの付け替えをする）と92（90 + (3)の照合）が落ちる。
# 行の無いパス: 同じrt.netwaitの呼び出しの中でディープスリープした後の再park — 記しつきのparkはAREA_NEARなら必ず浅く、NEARは本体の入口で立ててtaskの間
# 消えないのでウェイクアップしない（記しつきでディープスリープするのは遠いパスだけで、それは浅くならない）。別のワーカーでの完了 — 走り始めたtaskはTC_WORKERに固定でウェイクアップも持ち主へ
set -uo pipefail
# チャンクを写像の並び（ガード | チャンク）から見つける（areacheck.ts）ので、rt にチャンクごとの写像を作らせる（開発用 — 本番の形はアリーナ。task.sober chunkMap）
export SOBER_CHUNK_ARENA=0
cd "$(dirname "$0")/.."
S2=${STAGE2:-out/stage2/sober2}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
SRC=testdata/areacheck/srv.sober
MS="0 60 62 63 64 65 66 67 68 70 71 73 74 78 79 81 90 91 92 138 153 178 186"
for m in $MS; do
    (
        a=(); [ $m != 0 ] && a=(--rt-mutant=$m)
        "$S2" build $SRC "${a[@]}" -o "$W/srv$m" > "$W/b$m.log" 2>&1 &&
            SOBER_SYMS_MN=1 "$S2" build $SRC "${a[@]}" --emit=syms -o "$W/syms$m" >> "$W/b$m.log" 2>&1 || echo fail > "$W/bfail$m"
    ) &
done
wait
for m in $MS; do
    [ -e "$W/bfail$m" ] && { echo "areacheck: FAIL build m$m ($(head -c 200 "$W/b$m.log"))"; exit 1; }
done
# ac <版> <出力>: areacheck.ts を1回走らせる。負荷でServeの期限が先に来た回（areacheck-late）は、サーバーの答えを見ていないので、期限を3倍にして
# 1回だけ回し直す（ゲートの記録に1行残す）。負荷の無い時、期限の段に入るのは約3.7秒
ac() {
    AC_SERVE_MS=5000 AC_HOLD_MS=1500 timeout 60 node scripts/areacheck.ts "$W/srv$1" "$W/syms$1" > "$2" 2>&1
    local rc=$? gd
    if tail -1 "$2" | grep -q '^areacheck-late'; then
        echo "gatenoise: areacheck m$1 $(tail -1 "$2" | cut -c1-160)" >&2
        # 日ごとの数は .pair/ops/opsreport.ts が読む（gitの共通ディレクトリの gates-late.tsv — 日時・コミット・ゲート・版・木）。増えたら、サーバーか台本が遅くなっている
        gd=$(git rev-parse --path-format=absolute --git-common-dir 2> /dev/null)
        [ -n "$gd" ] && [ -z "${AC_SLOW:-}" ] && printf '%s\t%s\tareacheck\tm%s\troot=%s\n' "$(date +%F_%T)" "$(git rev-parse HEAD)" "$1" "$PWD" >> "$gd/gates-late.tsv"
        AC_FINAL=1 AC_SERVE_MS=12000 AC_HOLD_MS=1500 timeout 60 node scripts/areacheck.ts "$W/srv$1" "$W/syms$1" > "$2" 2>&1
        rc=$?
    fi
    return $rc
}
# 60秒の時間切れで切られた回は、検出でも答えでもない。最後に出た観測の行のフェーズの名前を添えて areacheck-timeout を返し、ゲートの記録にも1行残す。
# 負荷の下で、ミュータントが検出のフェーズを通り抜けて時間切れになる形を観測するため。呼び手は検出の漏れとして数える
run() {
    ac "$1" "$W/r$1"
    rc=$?
    if [ $rc = 124 ]; then
        st=$(tail -1 "$W/r$1" | cut -d: -f1 | cut -c1-40)
        echo "gatenoise: areacheck timeout m$1 after phase '$st'" >&2
        echo "areacheck-timeout 60s after phase '$st'"
    else
        tail -1 "$W/r$1"
    fi
}
fail=0
r=$(AC_DUMP=$W/dump91 SOBER_FLIGHT=$W/flight91 run 91)
sw=$(sed -n 's/^areacheck-ok swapped-max \([0-9]*\) shallow-max \([0-9]*\) area_far \([0-9]*\) parkswap \([0-9]*\) awin \([0-9]*\) deepwin \([0-9]*\) band \([0-9]*\)$/\1 \2 \3 \4 \5 \6 \7/p' <<< "$r")
read -r swm shm afm psw awm pdw bdm <<< "$sw"
if [ -z "$sw" ]; then
    echo "areacheck: FAIL ($r)"; sed 's/^/  /' "$W/r91" | head -12; fail=1
    # 時間切れなら、その時のサーバーの状態（areacheck.ts の dumpState）
    [ -s "$W/dump91" ] && sed 's/^/  dump: /' "$W/dump91" | cut -c1-300
elif [ "$swm" -eq 0 ] || [ "$shm" -eq 0 ] || [ "$psw" -eq 0 ] || [ "$afm" != 0 ] || [ "$awm" -eq 0 ] || [ "$pdw" -eq 0 ] || [ "$bdm" -eq 0 ]; then
    echo "areacheck: FAIL — swapped-max $swm · shallow-max $shm · parkSwap $psw (all must be > 0) · area_far $afm ≠ 0: the connection tasks did not run in the area form, never slept shallow, never swapped before a shallow park, never used the area window (awin $awm), never parked deep for a partial request in it (parkDeepWin $pdw) or never took a band element (band $bdm)"; fail=1
fi
# 回し直しが、答えの遅いサーバーを隠さないこと: 答えを1つにつき400 ms遅らせると、期限を延ばした回でも最後の段に着く前に期限が来て落ちる
rl=$(AC_SLOW=400 run 91)
if [[ "$rl" != areacheck-bad* ]]; then echo "areacheck: FAIL — a server that answers 400 ms late was not caught by the rerun with the longer deadline ($rl)"; fail=1; fi
# ミュータント73 = シャロースリープからウェイクアップされた本体にいつも見直し（2）を返す（本体がもう一度rt.netwaitを呼ぶパス — 保存則も答えも保つ）・74 = 同じ点で誤りを返す（落ちる — 73がその値のパスを踏む証）
r73=$(run 73)
if [[ "$r73" =~ ^areacheck-ok\ swapped-max\ [0-9]+\ shallow-max\ [1-9] ]]; then :; else echo "areacheck: FAIL — the recheck path (mutant 73) broke: $r73"; fail=1; fi
# ミュータント67 = シャロースリープの記しを付けない（受けもディープスリープ — シャロースリープするチャンク0）
r67=$(run 67)
if [[ "$r67" =~ ^areacheck-ok\ swapped-max\ [0-9]+\ shallow-max\ 0\  ]] || [[ "$r67" == areacheck-bad* ]]; then echo "areacheck: m67 caught ($r67)" | cut -c1-160; else echo "areacheck: FAIL — mutant 67 was not caught ($r67)"; fail=1; fi
r60=$(run 60)
if [[ "$r60" =~ ^areacheck-ok\ swapped-max\ 0\ shallow-max\ 0\ area_far\ [1-9] ]]; then :; else
    echo "areacheck: FAIL — the far path (mutant 60) broke conservation or still swapped: $r60"; fail=1
fi
for m in 62 63 64 68 70 74 78 79 81 90 92; do
    rm=$(run $m)
    if [[ "$rm" == areacheck-bad* ]]; then echo "areacheck: m$m caught (${rm#areacheck-bad }" | cut -c1-160 | sed 's/$/…)/'; else echo "areacheck: FAIL — mutant $m was not caught ($rm)"; fail=1; fi
done
# ミュータント138 = 72（ウェイクアップしたシャロースリープを期限のチェーンから外さない）+ 積む点の照合（どのチェーンにも居ないtaskだけを積む）。
# 72単独はServeの期限の走査まで表に出ず、答えの待ちの時間切れでしか捕まらない（負荷の下で外側のtimeoutに先を越される）。照合は次の待ちで積む点で決定的に鳴る
r138=$(run 138)
if [[ "$r138" == areacheck-bad*"[rt aw-check: "* ]]; then echo "areacheck: m138 caught by the chain check (${r138#areacheck-bad }" | cut -c1-160 | sed 's/$/…)/'; else echo "areacheck: FAIL — mutant 138 (72 + the chain check) was not caught by the chain check ($r138)"; fail=1; fi
# ミュータント153 = 80（ウェイクアップした点で予約ページの深度を付け替えない）+ 着地の点の錨の照合。80単独は、エリアが他のtaskへ移った後の答えの上書きでしか表に出ない。
# 照合は付け替え損ねた錨を着地の点で見る
r153=$(run 153)
if [[ "$r153" == areacheck-bad*"[rt aw-check: shallow-landed"* ]]; then echo "areacheck: m153 caught by the anchor check (${r153#areacheck-bad }" | cut -c1-160 | sed 's/$/…)/'; else echo "areacheck: FAIL — mutant 153 (80 + the anchor check) was not caught by the anchor check ($r153)"; fail=1; fi
# ミュータント178 = 退避の経路が深度0の退避の対の2語目にも書く。TCBの語の重なりの照合は深度0の対を退避の列に数えない（遅延task化のTC_LAZYCが1語目を使う）ので、
# その前提を破る変更を、止まっているtaskの語TC_SAVE・TC_SAVE + 1が0でないことで捕まえる
r178=$(run 178)
if [[ "$r178" == areacheck-bad*"depth-0 save pair"* ]]; then echo "areacheck: m178 caught by the depth-0 save pair check"; else echo "areacheck: FAIL — mutant 178 (a save writes the depth-0 pair) was not caught by the depth-0 save pair check ($r178)"; fail=1; fi
# 遠いパスの題材: 署名が段1の前（ミュータント66）と一致・ミュータント65で違う
# 相ごとの「常駐のページ」の型ごとのチャンクの数（スタックのページ — ページ0から下だけ。頭のページ〔チャンクの予約ページ・エリアの予約ページ〕はエリアの予約ページの段で変わるので見ない。スタックの深さは見ない: 受けの待ちは本体のrt.netwaitの点でスリープするのでエリアを使わない形〔read_fdの中でスリープする〕より浅く、
# 各ワーカーが最後に走らせたtask〔そのスタックの上で次を待つ〕のワード0はシャロースリープの記しの戻り先のことがある）
# 比べ方: 片方にしか無い型が、その相のチャンクの 1/4 以上を占めれば違い。まれな道で1本の接続だけが深いページを触って残る型（1/12 前後）は数えない
sigs() { AC_FAR=1 AC_REF=${2:-0} ac "$1" "$W/f$1"
    awk '/^sig (parked|deep-wait|after-deep-wait) / { delete c; for (i = 3; i <= NF; i++) { split($i, p, "×"); t = p[2]; sub(/^\[[0-9]+:/, "[", t); gsub(/,[1-9][0-9]*/, "", t); c[t] += p[1] }
        for (t in c) print $2, t "=" c[t] }' "$W/f$1" | sort; }
# 片方にしか無い型が占める割合の、相と向きについての最大
farshare() { { sed 's/^/1 /' <<< "$1"; sed 's/^/2 /' <<< "$2"; } | awk 'NF == 3 { split($3, kv, "="); c[$1, $2, kv[1]] = kv[2]; tot[$1, $2] += kv[2] }
    END { m = 0; for (k in c) { split(k, q, SUBSEP); if (!((3 - q[1], q[2], q[3]) in c) && c[k] / tot[q[1], q[2]] > m) m = c[k] / tot[q[1], q[2]] } printf "%.3f\n", m }'; }
differs() { awk -v s="$1" 'BEGIN { exit !(s >= 0.25) }'; }
parked() { awk '$1 == "parked" { printf "%s ", $2 }' <<< "$1"; }
fs0=$(sigs 0); fr=$(tail -1 "$W/f0")
fs66=$(sigs 66 1)
fs65=$(sigs 65)
sh66=$(farshare "$fs0" "$fs66"); sh65=$(farshare "$fs65" "$fs66")
echo "gatenoise: areacheck far m66=$sh66 m65=$sh65"
if [[ "$fr" != areacheck-ok\ swapped-max\ 0\ shallow-max\ 0\ area_far\ [1-9]*\ band\ 0 ]]; then
    echo "areacheck: FAIL — far body: $fr"; fail=1
elif [ -z "$fs0" ] || differs "$sh66"; then
    echo "areacheck: FAIL — far body: the sleeping connections' resident stack pages differs from the pre-area form (mutant 66 · one-sided share $sh66)"; diff <(echo "$fs66") <(echo "$fs0") | sed 's/^/  /'; fail=1
fi
# ミュータント71 = AREA_NEARを見ない（遠いパスの本体もシャロースリープして、所有エリアの上にあった本体の枠を失う）
r71=$(AC_FAR=1 run 71)
if [[ "$r71" == areacheck-bad* ]]; then echo "areacheck: m71 caught (far body: ${r71#areacheck-bad }" | cut -c1-160 | sed 's/$/…)/'; else echo "areacheck: FAIL — mutant 71 was not caught ($r71)"; fail=1; fi
if [ -n "$fs65" ] && differs "$sh65"; then echo "areacheck: m65 caught (far body: $(parked "$fs65")vs $(parked "$fs66")· one-sided share $sh65)"; else echo "areacheck: FAIL — mutant 65 was not caught"; fail=1; fi
# 帯の判定の境（task.sober bandFits — 本体の枠 + 入口の枠 + 88 ≤ TCB_TOP_ROOM。framestatの @roomと同じ式）: srvのedge-in / edge-outの本体は、frame-statで
# 和がTCB_TOP_ROOM − 8（入る — 枠は16 Bの倍数なので和は8 mod 16）とTCB_TOP_ROOM + 8（入らない）にある。edge-inは帯の要素を取って近いパス（area_far 0・band > 0）、
# edge-outは帯を使わない（band 0）。式の88はprologueの実際の判定より大きく見積もるので、edge-outの本体はまだ近いパスを通る（連続のチャンクの上で — Bの前の形）。
# 判定は安全な側にだけ外れる: 帯の要素を取った本体は必ず近いパス。ミュータント186 = 判定を見ない（遠いパスの本体が帯の要素を取る）がfarの本体で落ちる
room=$(sed -n 's/^const TCB_TOP_ROOM = \([0-9]*\).*/\1/p' src/compiler/lower/task.sober)
"$S2" build $SRC --frame-stat -o "$W/fst" > "$W/fst.txt" 2>&1 || { echo "areacheck: FAIL build --frame-stat ($(head -c 200 "$W/fst.txt"))"; exit 1; }
fe=$(awk '$1 == "frame" && $2 == "rt.task_start_mn" { print $3 }' "$W/fst.txt")
sums=$(awk '$1 == "shallow" { b[$2] = 1 } $1 == "frame" { f[$2] = $3 } END { for (k in b) print f[k] }' "$W/fst.txt" | awk -v e="${fe:-0}" '{ print $1 + e + 88 }' | sort -n | tr '\n' ' ')
if [[ " $sums" != *" $((room - 8)) "* ]] || [[ " $sums" != *" $((room + 8)) "* ]]; then
    echo "areacheck: FAIL — the edge bodies are off the band boundary: body + entry + 88 of the connection bodies = $sums(want $((room - 8)) and $((room + 8)) — retune Ein / Eout in $SRC)"; fail=1
fi
ri=$(AC_ARG=edge-in run 0)
if [[ "$ri" =~ ^areacheck-ok\ swapped-max\ [1-9][0-9]*\ shallow-max\ [1-9][0-9]*\ area_far\ 0\ .*\ band\ [1-9] ]]; then :; else echo "areacheck: FAIL — edge-in (body + entry + 88 = $((room - 8))) did not take the band and the near path: $ri"; fail=1; fi
ro=$(AC_ARG=edge-out run 0)
if [[ "$ro" =~ ^areacheck-ok\ .*\ band\ 0$ ]]; then :; else echo "areacheck: FAIL — edge-out (body + entry + 88 = $((room + 8))) took the band: $ro"; fail=1; fi
r186=$(AC_FAR=1 run 186)
if [[ "$r186" =~ \ band\ [1-9][0-9]*$ ]] || [[ "$r186" == areacheck-bad* ]]; then echo "areacheck: m186 caught (far body: ${r186#areacheck-}" | cut -c1-160 | sed 's/$/…)/'; else echo "areacheck: FAIL — mutant 186 was not caught ($r186)"; fail=1; fi
# エリアの予約ページの答え（examples/net_area_window — シャロースリープする /ok・ディープスリープしてpathを返す /hold・途中のリクエストを持って待つ接続が同じワーカーで混ざる）を
# ワーカー {1, 2, 4, 8} × 乱択のスケジュール（SOBER_SCHED_SEED — schedfuzzと同じインターフェース）でゴールデンと照合する。schedfuzz.listに置かないのはparbudgetが
# 同じ列を予算の天井の下で回すため: 天井の下では client の spawn が親の上へ縮退し、Serve の前に答えを待ち続ける（題材の性質 — 接続の向こうの相手は子孫でない）
NAW=examples/net_area_window
"$S2" build $NAW.sober -o "$W/naw" > "$W/naw.log" 2>&1 || { echo "areacheck: FAIL build $NAW ($(head -c 200 "$W/naw.log"))"; exit 1; }
for w in 1 2 4 8; do for s in 0 1 2 3 4; do
    ( env SOBER_WORKERS=$w $( [ $s != 0 ] && echo SOBER_SCHED_SEED=$s ) timeout 60 "$W/naw" > "$W/naw.$w.$s" 2>&1; echo "exit=$?" >> "$W/naw.$w.$s" ) &
done; done
wait
nawn=0
for w in 1 2 4 8; do for s in 0 1 2 3 4; do
    if ! cmp -s "$W/naw.$w.$s" <(cat $NAW.out; echo exit=0); then
        echo "areacheck: FAIL — $NAW (SOBER_WORKERS=$w SOBER_SCHED_SEED=$s)"; diff <(cat $NAW.out; echo exit=0) "$W/naw.$w.$s" | head -6 | sed 's/^/  /'; fail=1
    fi
    nawn=$((nawn + 1))
done; done
[ $fail = 0 ] && echo "areacheck: PASS (5 paths × 11 phases · stack check at every switch (m91) · swapped-max $swm · shallow-max $shm · parkSwap $psw · area window depths $awm · parkDeepWin $pdw · recheck (m73) · area_far 0 · far path (m60) keeps it with area_far $(sed -n 's/.* area_far \([0-9]*\).*/\1/p' <<< "$r60") · far body = pre-area stack pages: $(parked "$fs0")(one-sided share $sh66) · band $bdm · band boundary $((room - 8)) in / $((room + 8)) out (m186) · $NAW × $nawn schedules)"
exit $fail
