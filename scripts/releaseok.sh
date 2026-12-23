#!/usr/bin/env bash
# 公開の同期の前の止め: 指定したコミットで、リリースの組（チェックレベル4 — scripts/gates.sh --level 4・旧名 --release）が ALL PASS だった記録があるかを見る。無ければ断り、次にすることを出す。
# 記録 = gitの共通ディレクトリの gates-runs.tsv（gates.sh が実行の終わりに1行書く — 日時・コミット・clean / dirty・組・cache / cold・結果・数）。
# 数えるのは、作業木が綺麗（clean — コミットに無い変更を含まない）で、組が lv=4（チェックレベル4・旧名 release）の ALL PASS の行だけ（PASS with skipped は数えない）。
# さらに、行のゲートの列のハッシュ（sel=）が、そのコミットの gates.sh で計算したリリースの組のハッシュと一致する行だけ（ゲートの表が違う回の行を数えない）。
# サーバーで回した行は scripts/gatesrun.sh で持ち込める（export → import — 出所は root=server:<木>）。
# 引き継ぎ: そのコミットの行が無くても、行のある最も近い祖先からの差（git diff --name-only）が CHANGELOG.md と CHANGELOG.ja.md だけなら、
# 祖先の行を OK として引き継ぐ（出力に引き継ぎ元を書く — ELF に入らない文書だけの差で、リリースの組を回し直さない）。許すファイルはこの2つだけ。
# 祖先は first-parent の鎖を最大 50 個まで遡る
# 先に、前の版（bench/release/base.tsv）からのリリース前の比較の判定（scripts/benchok.sh）が OK かを見る。満たさない行があれば断る
# その前に、resilience の攻撃（bench/release/resattacks.tsv の39種類）の記録（res-runs.tsv）を前の版と並べて出す（記録だけ・終了コードに関わらない）
#   scripts/releaseok.sh [コミット（既定 HEAD）]
# 終了コード: 0 = OK・1 = 記録が無い・2 = 引数の誤り
set -u
cd "$(dirname "$0")/.."
rev=$(git rev-parse --verify "${1:-HEAD}^{commit}" 2> /dev/null) || { echo "releaseok: NG — コミットが見つからない: ${1:-HEAD}"; exit 2; }
runs=${GATES_RUNS:-$(git rev-parse --path-format=absolute --git-common-dir)/gates-runs.tsv}
# リリース前の比較（scripts/benchok.sh）: 前の版 = bench/release/base.tsv の行。正の一覧の全部の行が記録で満たされなければ断る
bv=$(awk -F'\t' '!/^#/ && NF >= 2 { print $1 "\t" $2; exit }' bench/release/base.tsv 2> /dev/null)
[ -n "$bv" ] || { echo "releaseok: NG — bench/release/base.tsv に前の版の行が無い"; exit 1; }
bo=$(scripts/benchok.sh "$(cut -f2 <<< "$bv")" "$rev"); brc=$?
# resilience の攻撃（bench/release/resattacks.tsv）を、前の版と候補で並べる（比較の合否に関わらず出す・記録だけ・判定しない — scripts/resruns.ts・記録は res-runs.tsv）
node --experimental-strip-types scripts/resruns.ts table "$(cut -f2 <<< "$bv")" "$rev" | sed 's/^/releaseok: /' || true
if [ "$brc" != 0 ]; then
    echo "releaseok: NG — リリース前の比較が満たされない（前の版 $(cut -f1 <<< "$bv") → ${rev:0:12}・scripts/benchok.sh）:"
    grep -E '^(benchok|満たさない)' <<< "$bo" | sed 's/^/  /'
    exit 1
fi
echo "releaseok: 比較 OK — $(tail -n 1 <<< "$bo")（前の版 $(cut -f1 <<< "$bv")）"
sel=$(scripts/gatesrun.sh sel "$rev") || { echo "releaseok: NG — ${rev:0:12} のゲートの列のハッシュを計算できない"; exit 1; }
# コミット $1・ハッシュ $2 の clean・リリースの組・ALL PASS の最後の行
passRow() { [ -f "$runs" ] && awk -F'\t' -v r="$1" -v h="sel=$2" '$2 == r && $3 == "clean" && ($4 == "lv=4" || $4 == "release") && $6 == "ALL PASS" && $8 == h' "$runs" | tail -n 1; }
hit=$(passRow "$rev" "$sel")
if [ -n "$hit" ]; then
    echo "releaseok: OK — ${rev:0:12} でリリースの組が ALL PASS（$(cut -f1 <<< "$hit")・$(cut -f7 <<< "$hit")・$(cut -f11 <<< "$hit")）"
    exit 0
fi
for anc in $(git rev-list --first-parent --max-count=50 "$rev^" 2> /dev/null); do
    asel=$(scripts/gatesrun.sh sel "$anc" 2> /dev/null) || continue
    ahit=$(passRow "$anc" "$asel")
    [ -n "$ahit" ] || continue
    diffs=$(git diff --name-only "$anc" "$rev")
    if [ -n "$diffs" ] && [ -z "$(grep -vxE 'CHANGELOG(\.ja)?\.md' <<< "$diffs")" ]; then
        echo "releaseok: OK — ${rev:0:12} は ${anc:0:12} の記録を引き継ぐ（差は $(tr '\n' ' ' <<< "$diffs")だけ）: リリースの組が ALL PASS（$(cut -f1 <<< "$ahit")・$(cut -f7 <<< "$ahit")・$(cut -f11 <<< "$ahit")）"
        exit 0
    fi
    echo "releaseok: 引き継がない — 記録のある祖先 ${anc:0:12} からの差に CHANGELOG のほかのファイルがある（$(grep -vxE 'CHANGELOG(\.ja)?\.md' <<< "$diffs" | head -3 | tr '\n' ' ')…）"
    break
done
# 合成（ゲートの方針 Y-1 — ユーザー決定 2026-12-06）: 1回の実行の全件の行が無くても、リリースの組の各ゲートについて「いまの木の鍵（gatememo の鍵 —
# 共通の成分 + gatedeps の宣言の内容ハッシュ）の記録が、冷の印つきで RELEASEOK_DAYS（既定7）日以内にある」なら OK（gatememo.ts compose）。
# 鍵の変わらないゲートは、別のコミットの冷の結果をそのまま使う（docs だけのコミットで回し直さない形の一般化 — 上の CHANGELOG の引き継ぎを含む）。
# @nondet は同じコミットの冷の記録だけ・@always は合成しない・@lines は記録の実測をいまの線で判定し直す。
# 鍵は作業木から計算するので、作業木が rev に居て綺麗なときだけ見る
if [ "$(git rev-parse HEAD)" = "$rev" ] && [ -z "$(git status --porcelain --untracked-files=no)" ]; then
    # 鍵はふつうの実行と同じ環境・道具の鍵で計算する（gates.sh --compose — 準備〔stage2 と道具のビルド〕を通ってから合成だけをする）
    co=$(scripts/gates.sh --level 4 --compose 2> /dev/null | grep -E '^(OK|MISS) ')
    if [ -n "$co" ]; then
        if ! grep -q '^MISS ' <<< "$co"; then
            echo "releaseok: OK — ${rev:0:12} でリリースの組の $(grep -c '^OK ' <<< "$co") 本が、鍵の同じ冷の記録で合格（合成 — 記録のコミット $(awk '$1 == "OK" { print $3 }' <<< "$co" | sort -u | tr '\n' ' ')）"
            exit 0
        fi
        miss=$(awk '$1 == "MISS" { print $2 }' <<< "$co" | tr '\n' ' ')
        echo "releaseok: 合成では $(grep -c '^MISS ' <<< "$co") 本が足りない:"
        grep '^MISS ' <<< "$co" | head -20 | sed 's/^/  /'
        echo "  足りないゲートだけを冷で回せば合成できる: scripts/gates.sh --no-cache --gate $miss"
    fi
fi
echo "releaseok: NG — ${rev:0:12} でリリースの組（scripts/gates.sh --level 4）が ALL PASS だった記録が無い（$runs）"
last=$([ -f "$runs" ] && awk -F'\t' -v r="$rev" '$2 == r && ($4 == "lv=4" || $4 == "release")' "$runs" | tail -n 1)
[ -n "$last" ] && echo "  このコミットの最後のリリースの組: $(cut -f1,3,6,7,8 <<< "$last" | tr '\t' ' ')（数えるのは sel=$sel の行だけ）"
echo "  次にすること: このコミットを、変更の無い作業木で checkout して、リリースの組を回す:"
echo "    git -C <作業木> checkout --detach ${rev:0:12} && <作業木>/scripts/gates.sh --level 4 -j 12"
echo "  （所要は --full と同じ 約15〜25分。サーバーの待ち行列の1本の上限〔15分〕を越えるので、枠の取り方はナビに聞く）"
echo "  サーバーで回した記録があるなら、持ち込む: ssh <サーバー> 'cd <開発リポ> && scripts/gatesrun.sh export ${rev:0:12}' | scripts/gatesrun.sh import"
exit 1
