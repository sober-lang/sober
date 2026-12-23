#!/usr/bin/env bash
# gateenv: 照合できないゲートは、明示して外さない限りFAILにすることの検査（gatelib.shのcant・need_perf・need_valgrind・need_nofile）。
# 条件の種類（道具が無い・権限が無い・CPUの機能が無い・CPUの数が足りない）で分けない。外すのはSOBER_GATES_ALLOW_SKIP（条件の名前を空白区切り）
#   1. cant: 一覧に条件があれば `SKIP[条件] ゲート: …` を出して0・無ければFAILの行を出して1
#   2. need_perf・need_valgrind: 使えなければ2（FAILの行）・外せば1（SKIPの行）・このサーバーでperfが使えれば0。need_nofile: hardの範囲で上げる・足りなければ2
#   3. lint（gates.shのORDERにある名前のscripts/<名前>.shと、ORDERに無いbootcheck）:
#      - SKIPの行をcantを通さずに出さない（例外はキャッシュの「SKIP: inputs unchanged」と、条件の名前つきの `SKIP[…]`）。「note: … skipped」の形も持たない
#      - cantに渡す条件の名前と `SKIP[…]` の名前は、下のCONDSのどれか
#      - perf statに -e instructions:uを渡すスクリプトはneed_perfを、valgrindを --tool= で走らせるスクリプトはneed_valgrindを呼ぶ
#   4. 通し: ringinst・reqinst（冒頭で計器を探す）を、使えない計器で走らせるとFAIL・一覧で外せばSKIPで緑
#   5. 追跡のファイル（git ls-files）: ビルドのキャッシュの産物（sober-build-*/・sobercache-*/・.pack）と、TOPに無い最上位の名前を追跡に入れない。
#      .packの例外は bake の placeholder.pack だけ。新しい最上位の名前を足すときは TOP に足す。
#      どのゲートの入力の宣言にも入らない場所に置かれた物は記録の再利用で見逃されるので、@always のこのゲートで見る
#   6. 木の鍵（gatelib.sh の tree_lock）: 生きている gates.sh が持つ鍵は取れずに2・持ち主が死んだ鍵と空きは取れる
#   7. 段の組み合わせ: 模擬のゲート（gates.sh の GATES_STAGESIM）で、静かな段だけ・独りの段だけ・両方・どちらでもない組の全部が結果を持って ALL PASS になる
#   7b. ディスクの空き: 始めに足りなければ走らず、途中か終わりに足りない回は FAIL で記録を作らない
#   8b. 所要の記録と比べられない回の印（gatelib.sh の cost_note）: ログに cost-note の行があれば最初の理由を返し、無ければ空
#   8c. 所要の警告が比べる値（gatelib.sh の inst_ref）: 履歴の2番目に大きい値
#   8d. 落ちたコンパイラの見分け（gatelib.sh の died）
#  10. 記録の clean（tree_clean）: 追跡されていないファイルがゲートの読む場所にあれば dirty・木の根のログは数えない
#
#   scripts/gateenv.sh
set -uo pipefail
cd "$(dirname "$0")/.."
source scripts/gatelib.sh
# 外せる条件の名前（SOBER_GATES_ALLOW_SKIPに書ける語）
CONDS=" perf valgrind nofile cpus io_uring unshare llvm python3 aes bmi2 boot-history SELFHOST_E2E_SKIP ipv6 nghttp cgroup "
fail=0
bad() { echo "FAIL: $*"; fail=$((fail + 1)); }
unset SOBER_GATES_ALLOW_SKIP

# 8b. cost_note
cn=$(cost_note <(printf 'x\ncost-note: 3 of 9 ran\ncost-note: later\n'))
[ "$cn" = "3 of 9 ran" ] || bad "cost_note: got '$cn' (want the first reason)"
cn=$(cost_note <(printf 'a line that mentions cost-note: inside\n'))
[ -z "$cn" ] || bad "cost_note: a line that only mentions it counts as a note: '$cn'"
cn=$(cost_note testdata/no-such-log)
[ -z "$cn" ] || bad "cost_note: a missing log gives a reason: '$cn'"

# 8c. inst_ref: 2番目に大きい値・1つならその値・空なら空
[ "$(inst_ref 10,50,40,12)" = 40 ] || bad "inst_ref: got '$(inst_ref 10,50,40,12)' (want the second largest, 40)"
[ "$(inst_ref 1000,999)" = 999 ] || bad "inst_ref: got '$(inst_ref 1000,999)' (want 999, compared as numbers)"
[ "$(inst_ref 7)" = 7 ] || bad "inst_ref: got '$(inst_ref 7)' (want the only value)"
[ -z "$(inst_ref "")" ] || bad "inst_ref: an empty history gives '$(inst_ref "")'"

# 8d. died: 0 と 1 は落ちたと数えない・panic（102）・シグナル（139）・時間切れ（124）は FAIL の行を出す
for c in 0 1; do out=$(died $c e.sober build) && bad "died: exit $c is counted as a crash: $out"; done
for c in 102 139 124; do
    out=$(died $c e.sober build) || bad "died: exit $c is not counted as a crash"
    [ "$out" = "FAIL: e.sober: build did not finish (exit $c)" ] || bad "died: exit $c printed '$out'"
done

# 1. cant
out=$(cant probe perf "x"); rc=$?
[ $rc = 1 ] && [[ "$out" == "probe: FAIL: perf "* ]] || bad "cant without SOBER_GATES_ALLOW_SKIP: rc=$rc out=$out (want 1 and a FAIL line)"
out=$(SOBER_GATES_ALLOW_SKIP="cpus perf" cant probe perf "x"); rc=$?
[ $rc = 0 ] && [ "$out" = "SKIP[perf] probe: x" ] || bad "cant with perf in SOBER_GATES_ALLOW_SKIP: rc=$rc out=$out (want 0 and a SKIP[perf] line)"
out=$(SOBER_GATES_ALLOW_SKIP="perfx" cant probe perf "x"); rc=$?
[ $rc = 1 ] || bad "cant matched a partial name in SOBER_GATES_ALLOW_SKIP (perfx): rc=$rc"

# 2. need_perf・need_valgrind・need_nofile
out=$(PERF=/bin/false need_perf probe); rc=$?
[ $rc = 2 ] && [[ "$out" == "probe: FAIL: perf "* ]] || bad "need_perf with an unusable PERF: rc=$rc out=$out (want 2 and a FAIL line)"
out=$(SOBER_GATES_ALLOW_SKIP=perf PERF=/bin/false need_perf probe); rc=$?
[ $rc = 1 ] && [[ "$out" == "SKIP[perf] probe: "* ]] || bad "need_perf with perf allowed to skip: rc=$rc out=$out (want 1 and a SKIP[perf] line)"
hasperf=0
( unset PERF; need_perf probe > /dev/null ) && hasperf=1
if [ $hasperf = 1 ]; then
    out=$(unset PERF; need_perf probe; echo "rc=$?"); [ "$out" = "rc=0" ] || bad "need_perf with perf on this box: $out (want rc=0)"
fi
out=$(VALGRIND=/bin/false need_valgrind probe); rc=$?
[ $rc = 2 ] && [[ "$out" == "probe: FAIL: valgrind "* ]] || bad "need_valgrind with an unusable VALGRIND: rc=$rc out=$out (want 2 and a FAIL line)"
out=$(SOBER_GATES_ALLOW_SKIP=valgrind VALGRIND=/bin/false need_valgrind probe); rc=$?
[ $rc = 1 ] && [[ "$out" == "SKIP[valgrind] probe: "* ]] || bad "need_valgrind with valgrind allowed to skip: rc=$rc out=$out (want 1 and a SKIP[valgrind] line)"
# サブシェルの中でhardを下げて見る。親のlimitは変えない
out=$(ulimit -Sn 256 && ulimit -Hn 512 && need_nofile probe 400 && ulimit -Sn); [ "$out" = 400 ] || bad "need_nofile did not raise soft 256 to 400 under hard 512: $out"
out=$(ulimit -n 256 && need_nofile probe 400); rc=$?
[ $rc = 2 ] && [[ "$out" == "probe: FAIL: nofile "* ]] || bad "need_nofile with hard 256 < 400: rc=$rc out=$out (want 2 and a FAIL line)"

# 3. lint
ORDER=$(sed -n 's/^ORDER=(\(.*\))/\1/p' scripts/gates.sh)
nf=0 nl=0 nv=0
for g in $ORDER bootcheck; do
    f=scripts/$g.sh
    { [ "$g" = gateenv ] || [ ! -f "$f" ]; } && continue
    nf=$((nf + 1))
    # cantを通さないSKIPの行（キャッシュのinputs unchangedと、条件の名前つきのSKIP[…]は除く）
    while read -r l; do bad "$f:${l%%:*} prints SKIP without cant: ${l#*:}"; done < <(grep -n 'echo[^#]*SKIP' "$f" | grep -v 'SKIP: inputs unchanged' | grep -v 'SKIP\[')
    while read -r c; do case "$CONDS" in *" $c "*) ;; *) bad "$f prints SKIP[$c] (not in CONDS)" ;; esac; done < <(grep -o 'echo[^#]*SKIP\[[^]]*\]' "$f" | sed 's/.*SKIP\[\([^]]*\)\]/\1/')
    grep -qiE 'echo[^#]*note:[^#]*skip' "$f" && bad "$f skips a check with a note line instead of cant"
    while read -r c; do case "$CONDS" in *" $c "*) ;; *) bad "$f calls cant with the condition $c (not in CONDS)" ;; esac; done < <(grep -oE '\bcant [a-z0-9_]+ [A-Za-z0-9_-]+' "$f" | awk '{ print $3 }')
    if grep -q -- '-e instructions:u' "$f"; then
        nl=$((nl + 1))
        grep -q 'need_perf ' "$f" || bad "$f uses perf stat instructions:u without need_perf"
    fi
    if grep -q -- '--tool=' "$f"; then
        nv=$((nv + 1))
        grep -q 'need_valgrind ' "$f" || bad "$f runs valgrind without need_valgrind"
    fi
done
[ $nl -ge 3 ] || bad "lint found only $nl gate scripts using instructions:u (stages・selfpar・ringinst at least)"
[ $nv -ge 1 ] || bad "lint found no gate script running valgrind (reqinst at least)"

# 4. 通し（ringinst・reqinst）
S2=${STAGE2:-out/stage2/sober2}
out=$(STAGE2=$S2 PERF=/bin/false scripts/ringinst.sh 2>&1); rc=$?
[ $rc != 0 ] && grep -q '^ringinst: FAIL: perf' <<< "$out" || bad "ringinst with an unusable PERF: rc=$rc ($(tail -n 1 <<< "$out"))"
out=$(STAGE2=$S2 PERF=/bin/false SOBER_GATES_ALLOW_SKIP=perf scripts/ringinst.sh 2>&1); rc=$?
[ $rc = 0 ] && grep -q '^SKIP\[perf\] ringinst: ' <<< "$out" || bad "ringinst with perf allowed to skip: rc=$rc ($(tail -n 1 <<< "$out"))"
out=$(STAGE2=$S2 VALGRIND=/bin/false scripts/reqinst.sh 2>&1); rc=$?
[ $rc != 0 ] && grep -q '^reqinst: FAIL: valgrind' <<< "$out" || bad "reqinst with an unusable VALGRIND: rc=$rc ($(tail -n 1 <<< "$out"))"
out=$(STAGE2=$S2 VALGRIND=/bin/false SOBER_GATES_ALLOW_SKIP=valgrind scripts/reqinst.sh 2>&1); rc=$?
[ $rc = 0 ] && grep -q '^SKIP\[valgrind\] reqinst: ' <<< "$out" || bad "reqinst with valgrind allowed to skip: rc=$rc ($(tail -n 1 <<< "$out"))"

# 5. 追跡のファイル
TOP=" .gitattributes .github .gitignore .komado.yaml .zed CHANGELOG.ja.md CHANGELOG.md CLAUDE.md DESIGN.ja.md DESIGN.md LICENSE-APACHE LICENSE-MIT NOTICE README.ja.md README.md bench bin bootstrap docs examples experiments fuzz lean llms.txt scripts src testdata "
stray() { # 標準入力 = 追跡のファイルの一覧。追跡に入れない物を1行ずつ出す
    awk -v top="$TOP" '{ n = split($0, p, "/"); t = p[1] }
        index(top, " " t " ") == 0 { print "top-level " t; next }
        /(^|\/)(sober-build-[^\/]*|sobercache-[^\/]*)\// { print "build cache " $0; next }
        /\.pack$/ && $0 !~ /^(src|bootstrap\/[^\/]+)\/compiler\/bake\/placeholder\.pack$/ { print "pack " $0 }' | awk '!seen[$0]++'
}
out=$(printf '%s\n' 0/sober-build-1/c7/sobercache-1/fd/x src/a/b.pack src/compiler/bake/placeholder.pack bootstrap/51-d/compiler/bake/placeholder.pack src/x/sobercache-2/y docs/a.md | stray)
[ "$out" = $'top-level 0\npack src/a/b.pack\nbuild cache src/x/sobercache-2/y' ] || bad "the tracked-file check on a made-up list: got [$out]"
tracked=$(git ls-files 2> /dev/null) && [ -n "$tracked" ] || bad "git ls-files gave no list (the tracked-file check needs the git work tree)"
nt=$(wc -l <<< "$tracked")
while read -r l; do [ -n "$l" ] && bad "tracked file that should not be in the repository: $l"; done < <(stray <<< "$tracked" | head -20)

# 6. 木の鍵
tl=$(mktemp -d)
bash -c 'exec -a scripts/gates.sh sleep 30' & holder=$!
sleep 0.2
mkdir "$tl/lock" && echo "$holder 00:00:00 --level 1" > "$tl/lock/owner"
out=$(tree_lock "$tl/lock" "--gate x"); rc=$?
[ $rc = 2 ] && grep -q '別の gates.sh が走っている' <<< "$out" && grep -q "^$holder " "$tl/lock/owner" || bad "tree_lock took a lock held by a live gates.sh: rc=$rc"
kill "$holder" 2> /dev/null; wait "$holder" 2> /dev/null
out=$(tree_lock "$tl/lock" "--gate x"); rc=$?
[ $rc = 0 ] && grep -q -- '--gate x' "$tl/lock/owner" || bad "tree_lock did not take over a lock whose owner is gone: rc=$rc ($out)"
rm -rf "$tl/lock"
out=$(tree_lock "$tl/lock" "--gate y"); rc=$?
[ $rc = 0 ] && [ -d "$tl/lock" ] && grep -q "^$$ " "$tl/lock/owner" || bad "tree_lock did not take a free lock (or wrote no pid): rc=$rc ($out)"
rm -rf "$tl"

# 7. 段の組み合わせ（gates.sh の独りの段・静かな段・ふつうの段）: 模擬のゲート（GATES_STAGESIM=1 — 1秒で通る）を、静かな段だけ・独りの段だけ・両方・
#    どちらでもない（ふつうの段だけ）の4つの組で回し、選んだゲートが全部結果を持って ALL PASS になること（12-20: 独りの段が空だと静かな段を待たずに要約へ進んだ）。
#    走っている gates.sh の中から回すので、木の鍵・ログ・記録の置き場を別にする（GATES_CACHE・GATES_RUNS・GATES_TIMES・GATES_STATUS）
st=$(mktemp -d); ns=0
for set in "stagesim_q1 stagesim_q2" "stagesim_s" "stagesim_q1 stagesim_q2 stagesim_s" "stagesim_p"; do
    # shellcheck disable=SC2086
    out=$(env GATES_STAGESIM=1 GATES_PREBUILT=1 GATES_CACHE="$st/c" GATES_RUNS="$st/runs" GATES_TIMES="$st/times" GATES_STATUS="$st/st.json" scripts/gates.sh --no-cache --gate $set 2>&1); rc=$?
    n=$(wc -w <<< "$set"); p=$(grep -cE "^  PASS stagesim_" <<< "$out")
    [ $rc = 0 ] && [ "$p" = "$n" ] && grep -q "^gates: ALL PASS" <<< "$out" || bad "stages: --gate $set — rc=$rc, $p of $n PASS ($(grep -E "^gates: FAIL|^  FAIL" <<< "$out" | head -3 | tr "\n" " "))"
    ns=$((ns + 1))
done
# ディスクの空き（gatelib.sh の disk_low・GATES_DISK_FAKE = 見るたびに1行ずつ読む空き MB）: 足りている間は通り、始めに足りなければ走らず、
#   途中だけ・終わりだけ足りない回は、ゲートが通っても FAIL で、記録（GATEMEMO_SHARED）を作らない
disksim() { # disksim <名前> <空きの列…>
    local d=$st/$1; shift
    mkdir -p "$d/memo"; cp -r "$st/c" "$d/c"; printf '%s\n' "$@" > "$d/free"
    env GATES_STAGESIM=1 GATES_PREBUILT=1 GATES_DISK_MIN_GB=20 GATEMEMO_SHARED="$d/memo" GATES_DISK_FAKE="$d/free" GATES_CACHE="$d/c" GATES_RUNS="$d/runs" GATES_TIMES="$d/times" GATES_STATUS="$d/st.json" scripts/gates.sh --no-cache --gate stagesim_p > "$d/out" 2>&1
    echo "rc=$? pass=$(grep -c '^  PASS stagesim_p' "$d/out") rec=$(find "$d/memo" -name '*.json' -path '*stagesim_p*' | wc -l) row=$(cut -f6 "$d/runs" 2> /dev/null)"
}
disksim dk0 90000 > "$st/dk0.r" & da=$!
disksim dk1 100 > "$st/dk1.r" & db=$!
disksim dk2 90000 100 90000 > "$st/dk2.r" & dc=$!
disksim dk3 90000 90000 100 > "$st/dk3.r" & dd=$!
disksim dk4 90000 90000 90000 100 > "$st/dk4.r" & de=$!   # 記録を書いた後に割る（見る回数は負荷で変わるので、記録の数は問わない）
wait "$da" "$db" "$dc" "$dd" "$de"
sed -i 's/ rec=[0-9]*//' "$st/dk4.r"
for c in "dk0|rc=0 pass=1 rec=1 row=ALL PASS" "dk1|rc=1 pass=0 rec=0 row=" "dk2|rc=1 pass=1 rec=0 row=FAIL" "dk3|rc=1 pass=1 rec=0 row=FAIL" "dk4|rc=1 pass=1 row=FAIL"; do
    [ "$(cat "$st/${c%%|*}.r")" = "${c#*|}" ] || bad "disk space ${c%%|*}: $(cat "$st/${c%%|*}.r"), want ${c#*|}"
done
# 空いた幅を --jobs に配る量（C-1）: 記録の幅（cpu ÷ wall）を置いた模擬のゲートで、配る・配らないを見る（幅の上限は 20 か 40 — どちらでも同じ答えになる幅にする）
#   --jobs 4（既定の --jobs は上限 GATES_JOBS_MAX と同じ 16 になる組があり、配っても値が変わらない）
#   (a) 独りの段・静かな段のゲート（幅 50）は並列の段の勘定に入れない: 幅 5 の stagesim_p に配る
#   (b) 並列の段でまだ始まっていないゲートの幅は残す: 先に始まる幅 2 の stagesim_p2 には、後の幅 40 の stagesim_p の分を残す（上限 40 でも 40 − 2 − 40 < 0）ので配らない
#   (a) と (b) は置き場を分けて同時に回す（互いをほかの gates.sh と見て上限は 20 になる — どちらの答えも変わらない）
#   どの置き場も、上の4つの組で建てた道具（$st/c/bin）を写して使う（置き場ごとに建て直すと、1回の費用が約9倍になる）
simjobs() {
    local d=$1; shift; mkdir -p "$d/c"; cp -r "$st/c/bin" "$d/c/"; printf '%s\n' "$@" | tr ' ' '\t' > "$d/times"
    env GATES_STAGESIM=1 GATES_PREBUILT=1 GATES_CACHE="$d/c" GATES_RUNS="$d/runs" GATES_TIMES="$d/times" GATES_STATUS="$d/st.json" scripts/gates.sh --no-cache --jobs 4 --gate $(printf '%s\n' "$@" | cut -d' ' -f1) 2>&1 | grep "^gates: --jobs raised"
}
simjobs "$st/a" "stagesim_p 1 5" "stagesim_q1 1 50" "stagesim_q2 1 50" "stagesim_s 1 50" > "$st/a.out" & pa=$!
simjobs "$st/b" "stagesim_p2 2 4" "stagesim_p 1 40" > "$st/b.out" & pb=$!
wait "$pa" "$pb"
out=$(cat "$st/a.out")
grep -q "stagesim_p " <<< "$out" || bad "jobs spread: the widths of the solo and quiet stages kept --jobs from the parallel stage (${out:-no --jobs raised line})"
out=$(cat "$st/b.out")
grep -q "stagesim_p2 " <<< "$out" && bad "jobs spread: stagesim_p2 got --jobs although the parallel stage has a not-started gate of width 40 ($out)"
#   (c) @jobmem の宣言のあるゲートは、空きメモリの半分に入る本数まで（下限4本）: 空き 24 GB・1本 1.5 GB なら8本、空き 6 GB なら4本（配らない）
#   (d) --jobs の既定は機械の半分まで（ゲート1本だけの時）
export GATES_JOBMEM="stagesim_p=1500"
GATES_MEMAVAIL_MB=24000 simjobs "$st/c1" "stagesim_p 1 2" > "$st/c1.out" & pa=$!
GATES_MEMAVAIL_MB=6000 simjobs "$st/c2" "stagesim_p 1 2" > "$st/c2.out" & pb=$!
wait "$pa" "$pb"
unset GATES_JOBMEM
grep -q "stagesim_p 8$" "$st/c1.out" || bad "jobs memory: 24 GB available at 1.5 GB a job did not give 8 jobs ($(cat "$st/c1.out"))"
[ -s "$st/c2.out" ] && bad "jobs memory: --jobs was raised with 6 GB available ($(cat "$st/c2.out"))"
out=$(env GATES_STAGESIM=1 GATES_PREBUILT=1 GATES_CACHE="$st/c" GATES_RUNS="$st/runs" GATES_TIMES="$st/dt" GATES_STATUS="$st/st.json" scripts/gates.sh --no-cache --gate stagesim_p 2>&1 | sed -n 's/^gates: summary.*--jobs \([0-9]*\),.*/\1/p')
half=$(( $(nproc) / 2 )); [ "$half" -ge 4 ] || half=4
[ -n "$out" ] && [ "$out" -le "$half" ] || bad "jobs default: one gate alone got --jobs ${out:-(no summary)} (more than half of the machine, $half)"
rm -rf "$st"

# 8. leanbin.sh の鍵: 小さい別の git の木（lean/ に2つのファイル・偽の lake）で、鍵の成分を1つずつ変えると鍵が変わること・汚れた木は共有しないこと・
#    .leankey が鍵と違えば --check が止めること（建てはしない）
lb=$(mktemp -d); nl=0
mkdir -p "$lb/scripts" "$lb/lean/.lake/build/bin" "$lb/bin"
cp scripts/leanbin.sh "$lb/scripts/"
printf "#!/bin/sh\necho \"Lake version \$LAKEV\"\n" > "$lb/bin/lake"; chmod +x "$lb/bin/lake"
( cd "$lb" && git init -q && printf "a\n" > lean/A.lean && printf "v1\n" > lean/lean-toolchain && git add lean && git -c user.email=t@t -c user.name=t commit -qm init ) || bad "leanbin: the test repo could not be made"
lbk() { ( cd "$lb" && PATH="$lb/bin:$PATH" LAKEV=${1:-1} scripts/leanbin.sh --key ); }
k0=$(lbk); nl=$((nl + 1))
[ "$(lbk 2)" != "$k0" ] || bad "leanbin: the key does not change with the lake version"
( cd "$lb" && printf "b\n" > lean/A.lean && git -c user.email=t@t -c user.name=t commit -qam a2 ); [ "$(lbk)" != "$k0" ] || bad "leanbin: the key does not change with a tracked lean/ source"
k1=$(lbk); ( cd "$lb" && printf "v2\n" > lean/lean-toolchain && git -c user.email=t@t -c user.name=t commit -qam tc ); [ "$(lbk)" != "$k1" ] || bad "leanbin: the key does not change with lean-toolchain"
( cd "$lb" && printf "c\n" > lean/A.lean ); [ "$(lbk)" = local ] || bad "leanbin: an uncommitted lean/ change does not turn the shared store off"
( cd "$lb" && git checkout -q -- lean && printf "x\n" > lean/New.lean ); [ "$(lbk)" = local ] || bad "leanbin: an untracked lean/ file does not turn the shared store off"
( cd "$lb" && mv lean/New.lean "$lb/New.away" && for e in sober-check sober-gen sober-extract; do printf "#!/bin/sh\n" > lean/.lake/build/bin/$e; chmod +x lean/.lake/build/bin/$e; done && echo wrong > lean/.lake/build/bin/.leankey )
( cd "$lb" && PATH="$lb/bin:$PATH" LAKEV=1 scripts/leanbin.sh --check > /dev/null 2>&1 ) && bad "leanbin: --check passed with a .leankey of another key"
( cd "$lb" && lbk > lean/.lake/build/bin/.leankey && PATH="$lb/bin:$PATH" LAKEV=1 scripts/leanbin.sh --check > /dev/null 2>&1 ) || bad "leanbin: --check failed with the right .leankey"
# 掃除: 写した後、7日使っていない鍵と、上限（ここでは 1 MB）を越えた分の古い鍵を消し、いま写した鍵は残す。ほかの木が写している間（共有ロック）は消さない
lst=$lb/.git/leanbin; k=$(lbk)
lbseed() {
    rm -rf "$lst"; mkdir -p "$lst/$k" "$lst/old" "$lst/big"
    for e in sober-check sober-gen sober-extract; do printf "#!/bin/sh\n" > "$lst/$k/$e"; chmod +x "$lst/$k/$e"; done
    head -c 2000000 /dev/zero > "$lst/big/blob"; touch -d "10 days ago" "$lst/old" "$lst/$k"; rm -f "$lb/lean/.lake/build/bin/.leankey"
}
lbseed
( cd "$lb" && PATH="$lb/bin:$PATH" LAKEV=1 LEANBIN_CAP_MB=100 scripts/leanbin.sh > /dev/null 2>&1 ) || bad "leanbin: the copy from the store failed"
[ -d "$lst/$k" ] && [ ! -e "$lst/old" ] && [ -e "$lst/big" ] || bad "leanbin: under the cap, pruning did not remove just the key unused for 7 days ($(ls "$lst" | tr '\n' ' '))"
[ -n "$(find "$lst/$k" -maxdepth 0 -mmin -5)" ] || bad "leanbin: copying did not renew the mtime of the key"
lbseed
( cd "$lb" && PATH="$lb/bin:$PATH" LAKEV=1 LEANBIN_CAP_MB=1 scripts/leanbin.sh > /dev/null 2>&1 ) || bad "leanbin: the copy from the store failed"
[ -d "$lst/$k" ] && [ ! -e "$lst/big" ] || bad "leanbin: over the cap, pruning kept the other key or removed the key just copied ($(ls "$lst" | tr '\n' ' '))"
lbseed
flock -s "$lst/prune.lock" sleep 30 & holder=$!
sleep 1
( cd "$lb" && PATH="$lb/bin:$PATH" LAKEV=1 LEANBIN_CAP_MB=1 scripts/leanbin.sh > /dev/null 2>&1 ) || bad "leanbin: the copy from the store failed while another tree held the store"
[ -e "$lst/old" ] && [ -e "$lst/big" ] || bad "leanbin: pruned while another tree held the shared lock of the store"
kill "$holder" 2> /dev/null; wait "$holder" 2> /dev/null
# --leanpath（sober-extract の Lean の環境）: 作業木の lib が新しければそれ・無ければ置き場の鍵の lib・どちらも無ければ 1。作業木の lib は通常の呼び出しで置き場へ写る
lbp() { ( cd "$lb" && PATH="$lb/bin:$PATH" LAKEV=1 scripts/leanbin.sh --leanpath 2> /dev/null ); }
rm -rf "$lst/$k/lib" "$lb/lean/.lake/build/lib"
lbp > /dev/null && bad "leanbin: --leanpath gave a path with no lib in the tree or the store"
mkdir -p "$lb/lean/.lake/build/lib/lean" && : > "$lb/lean/.lake/build/lib/lean/Extract.olean"
[ "$(lbp)" = "$lb/lean/.lake/build/lib/lean" ] || bad "leanbin: --leanpath did not give the tree's lib ($(lbp))"
( cd "$lb" && lbk > lean/.lake/build/bin/.leankey && PATH="$lb/bin:$PATH" LAKEV=1 scripts/leanbin.sh > /dev/null 2>&1 )
[ -f "$lst/$k/lib/lean/Extract.olean" ] || bad "leanbin: the tree's lib was not stored for the key"
rm -rf "$lb/lean/.lake/build/lib"
[ "$(lbp)" = "$lst/$k/lib/lean" ] || bad "leanbin: --leanpath did not fall back to the store's lib in a tree without .lake/build/lib ($(lbp))"
rm -rf "$lb"

# 10. gatelib.sh の ratchet_cmp: 内なら0・越えたら1・行が無ければ2・実測が線の半分より小さければ3（線が 2 を越える行だけ — 測る物の取り違えの見張り）
rc10=$(mktemp -d); mkdir -p "$rc10/scripts"; cp scripts/gatelib.sh "$rc10/scripts/"; printf 'a b 10\nc d 1\n' > "$rc10/lines"
rcs=$( ( cd "$rc10" && source scripts/gatelib.sh > /dev/null 2>&1; GATELIB_ROOT=$rc10; for x in "a b 9" "a b 11" "z z 1" "a b 4" "c d 0"; do ratchet_cmp lines $x > /dev/null; printf '%s ' $?; done ) )
[ "$rcs" = "0 1 2 3 0 " ] || bad "ratchet_cmp: return codes for within / over / no line / under half / a small count are '$rcs' (want '0 1 2 3 0 ')"
rm -rf "$rc10"

# 9. ratchet.ts retake の締め直しの候補: 写しの木（ratchet.ts・線の表の小さい写し・meas を決まった行で返す gatememo の代わり）で、
#    下がった線が候補に出ること・peak RSS は命令が下がった時だけ出ること・--tighten の時だけ書き換えること
rt=$(mktemp -d); mkdir -p "$rt/scripts" "$rt/bench"
cp scripts/ratchet.ts "$rt/scripts/"
printf 'if (process.argv[2] === "meas") process.stdout.write((process.env.FAKE_MEAS ?? "").replace(/;/g, "\\n") + "\\n");\n' > "$rt/scripts/gatememo.ts"
printf 'ring/hdr ireq 13196.5\n# x 取り直し: self/build3 rss 962 → 968（命令 184.426）\nself/build3 rss 968\nself/build3 inst 186.31\n' > "$rt/bench/ratchet.txt"
rtr() { ( cd "$rt" && FAKE_MEAS="$1" NODE_NO_WARNINGS=1 node --experimental-strip-types scripts/ratchet.ts retake ${2:-} 2>&1 ); }
out=$(rtr "ringinst c 0 bench/ratchet.txt ring/hdr ireq 12456;stages c 0 bench/ratchet.txt self/build3 rss 900;stages c 0 bench/ratchet.txt self/build3 inst 186" --dry-run)
grep -q "slack: bench/ratchet.txt ring/hdr ireq 13196.5 → 12458.0" <<< "$out" || bad "ratchet: a line 5% above the rule is not a candidate to tighten ($out)"
grep -q "slack: .*self/build3 (rss|inst)" -E <<< "$out" && bad "ratchet: a line within the rule, or a peak RSS line without fewer instructions, is a candidate ($out)"
out=$(rtr "stages c 0 bench/ratchet.txt self/build3 rss 900;stages c 0 bench/ratchet.txt self/build3 inst 180" --dry-run)
grep -q "slack: .*self/build3 rss 968 → 905" <<< "$out" || bad "ratchet: a peak RSS line with fewer instructions is not a candidate ($out)"
rtr "ringinst c 0 bench/ratchet.txt ring/hdr ireq 12456" > /dev/null
grep -q "^ring/hdr ireq 13196.5$" "$rt/bench/ratchet.txt" || bad "ratchet: retake without --tighten rewrote a line below the rule"
rtr "ringinst c 0 bench/ratchet.txt ring/hdr ireq 12456" --tighten > /dev/null
grep -q "^ring/hdr ireq 12458.0$" "$rt/bench/ratchet.txt" || bad "ratchet: --tighten did not rewrite the line ($(grep ring/ "$rt/bench/ratchet.txt"))"
printf "# tighten: no — test\nring/hdr ireq 13196.5\n" > "$rt/bench/ratchet.txt"
out=$(rtr "ringinst c 0 bench/ratchet.txt ring/hdr ireq 12456" --dry-run)
grep -q "slack: " <<< "$out" && bad "ratchet: a line marked # tighten: no is a candidate ($out)"
grep -q "1 lines kept by # tighten: no" <<< "$out" || bad "ratchet: the line kept by # tighten: no is not counted ($out)"
rm -rf "$rt"

# 10. 記録の clean（gatelib.sh の tree_clean）: 一時の git の木で、コミットした木 = clean・木の根のログ = clean・
#     ゲートが読む場所の追跡されていないファイル（列車の regen が作って足し忘れたゴールデンの形。train190）= dirty・追跡しているファイルの変更 = dirty
tc=$(mktemp -d)
( cd "$tc" && git init -q && mkdir -p testdata/astjson examples && echo a > examples/a.sober && echo x > testdata/astjson/a.asth && git add . && git -c user.name=t -c user.email=t@t commit -q -m t )
tcl() { ( cd "$tc" && tree_clean && echo clean || echo dirty ); }
[ "$(tcl)" = clean ] || bad "tree_clean: a committed tree is not clean"
touch "$tc/perf.data"; [ "$(tcl)" = clean ] || bad "tree_clean: a log at the root of the tree makes it dirty"
echo y > "$tc/testdata/astjson/b.asth"; [ "$(tcl)" = dirty ] || bad "tree_clean: an untracked golden under testdata leaves the tree clean"
rm "$tc/testdata/astjson/b.asth"; echo b >> "$tc/examples/a.sober"; [ "$(tcl)" = dirty ] || bad "tree_clean: a change to a tracked file leaves the tree clean"
rm -rf "$tc"

echo "gateenv: cant + need_perf (unusable / allowed$([ $hasperf = 1 ] && echo " / usable")) + need_valgrind + need_nofile + $nf gate scripts linted ($nl perf · $nv valgrind) + $ns stage shapes + 5 disk space runs + leanbin keys and pruning + ratchet tighten + ratchet_cmp codes + ringinst and reqinst end to end + $nt tracked files checked + tree lock, fail=$fail"
[ $fail = 0 ]
