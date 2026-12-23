#!/usr/bin/env bash
# parbudget（段階6 P5-2・language.md 11 節「予算とadmission」）: 入場できない子の逐次への縮退が観測を変えないこと・
# 計上が天井を守ること。scripts/schedfuzz.list の例（split の証人を除く）と Skynet（小）を、天井 SOBER_BUDGET_MB ∈ {0〔極小 — give: 以外は全部縮退〕,
# 2〔小〕, 既定} × ワーカー {1, 2, 8} で走らせ、観測（stdout・終了コード・`#` で始まらないstderr）をワーカー1・既定の天井のゴールデンと照合する
# （死ぬ例のワーカー2以上はexit + 死因のstderrだけ — schedfuzzと同じ決定）。SOBER_PAR_STATS=1の `#par admit` の行で
#   ① 計上の高水位 peak_bytes ≤ 天井（超過〔over — give: の子は常に入場〕が 0 の実行だけ）② 終わりの計上 held_bytes = held_tasks = 0（返し漏れ — 名前つきプールの節の
#   `#par pool` のused / tasksも — 段階6 P5-4）
#   天井で死んだ実行（死因 RegionExceeded{cause: budget} — language.md 11 節「天井で死ぬ」）は照合から外し、数だけ出す
#   ③ 天井0の実行の縮退の数の和 > 0（検査が縮退のパスを踏んだ証人）④〜⑥ inlineの約束（縮退分の記帳 — 下のtestdata/parbudget/inline.soberの節）
#   ⑦〜⑪ waitの約束（宣言 = 本当の上限・待ちの決定性・上界 > 天井を明示するpanic — testdata/parbudget/wait{,_over}.soberの節）
#   ⑫ wait × deadline（期限は待ちを切らない・子は期限を継ぐ — testdata/parbudget/wait_deadline.sober の節）
# ミューテーションの自己検査: 7 = 終わりで台帳へ返さない（② で鳴る）・8 = 縮退した子の罠を張らない（子の死が親の死に化ける — 死因の照合で鳴る）
#   ・109 = 借りた分を返さない（⑬）・108 = scopeの節でも死ぬ（⑭）
#   ⑬〜⑮ 天井の約束（testdata/parbudget/ceiling.soberの節）・⑯ 小さい根の天井（testdata/parbudget/smallroot.soberの節・ミュータント217）
#   ⑰ 待ち受けのループの和の検査（testdata/parbudget/loops.soberの節・ミュータント218・219・cgroupに書けない環境ではSKIP）
#   ⑱ プールの入場は根も見る（testdata/parbudget/rootshed.soberの節・ミュータント220）
#   ⑲ 共有の列の常駐（testdata/parbudget/ssmres.soberの節・ミュータントssm-nocount・ssm-notrim・ssm-always）
#   全体の上限が0の実行（SOBER_BUDGET_MB=0）で別の期待を持つ例は testdata/parbudget/<名前>.budget0.out と照合する（examples/task_shed.sober — 大きいプールも全部 shed）
#   scripts/parbudget.sh
set -uo pipefail
cd "$(dirname "$0")/.."
S2=${STAGE2:-out/stage2/sober2}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
fail=0
n=0
inl0=0
cut=0
ARGS=""
obs() {   # obs <bin> <out> [env…] — 観測 + `#par` の行を <out>.par へ
    local b=$1 o=$2 ec=0
    shift 2
    env "$@" timeout 60 "$b" $ARGS > "$o" 2> "$o.err" || ec=$?
    echo "exit=$ec" >> "$o"
    grep -v '^#' "$o.err" >> "$o"
    grep '^#par' "$o.err" > "$o.par"
}
deathobs() { sed -n '/^exit=/,$p' "$1"; }
field() { grep '^#par admit' "$1" | tr ' ' '\n' | sed -n "s/^$2=//p"; }
cap() { grep '^#par root' "$1" | tr ' ' '\n' | sed -n 's/^cap=//p'; }
check() {   # check <name> <bin>（実引数は ARGS）
    local e=$1 bin=$2
    shift 2
    obs "$bin" "$W/base" SOBER_WORKERS=1 "$@"
    deathobs "$W/base" > "$W/base.d"
    local dies=0
    grep -qx 'exit=0' "$W/base" || dies=1
    for b in 0 2 ""; do
        for w in 1 2 8; do
            obs "$bin" "$W/run" SOBER_WORKERS=$w SOBER_PAR_STATS=1 ${b:+SOBER_BUDGET_MB=$b} "$@"
            local same=0
            # 天井で死んだ実行（予約を越えて借りようとしてプールか根の天井を越えた — 小さい天井では正しい結果）は照合から外して数える
            if grep -q "RegionExceeded{cause: budget}" "$W/run" && ! grep -q "RegionExceeded{cause: budget}" "$W/base"; then
                cut=$((cut + 1)); continue
            fi
            # 全体の上限が0の実行で別の期待を持つ例（testdata/parbudget/<名前>.budget0.out — SpawnInは根であふれたら Shed を返すので、
            # 通常の基準と値が違うのが正しい）: W 1・2・8 とも期待のファイルと同じ出力
            exp0=testdata/parbudget/$(basename "${e%.sober}").budget0.out
            if [ "$b" = 0 ] && [ -f "$exp0" ]; then
                cmp -s "$exp0" "$W/run" && same=1
                [ $same = 0 ] && { echo "FAIL: $e with SOBER_BUDGET_MB=0 (SOBER_WORKERS=$w) differs from $exp0"; diff "$exp0" "$W/run" | head -6; fail=$((fail + 1)); }
                same=1
            elif [ $dies = 1 ] && [ "$w" != 1 ]; then
                deathobs "$W/run" > "$W/run.d"; cmp -s "$W/base.d" "$W/run.d" && same=1
            else
                cmp -s "$W/base" "$W/run" && same=1
            fi
            if [ $same = 0 ]; then
                echo "FAIL: $e splits (SOBER_BUDGET_MB=${b:-既定} SOBER_WORKERS=$w)"; diff "$W/base" "$W/run" | head -6; fail=$((fail + 1))
            fi
            local pk ov hb ht c inl
            pk=$(field "$W/run.par" peak_bytes); ov=$(field "$W/run.par" over); hb=$(field "$W/run.par" held_bytes); ht=$(field "$W/run.par" held_tasks)
            c=$(cap "$W/run.par"); inl=$(field "$W/run.par" inline)
            if [ -z "$pk" ]; then
                # std/task を使っても spawn しない終わり方（死ぬ例は印字の前に終わる）— 台帳の行が無ければ照合だけ
                continue
            fi
            if [ "$ov" = 0 ] && [ "$pk" -gt "$c" ]; then
                echo "FAIL: $e peak_bytes $pk > cap $c (SOBER_BUDGET_MB=${b:-既定} W=$w)"; fail=$((fail + 1))
            fi
            if [ $dies = 0 ] && { [ "$hb" != 0 ] || [ "$ht" != 0 ]; }; then
                echo "FAIL: $e ledger not returned: held_bytes=$hb held_tasks=$ht (SOBER_BUDGET_MB=${b:-既定} W=$w)"; fail=$((fail + 1))
            fi
            # 名前つきプールの節（段階6 P5-4 — `#par pool <id> … used=… tasks=…`）も終わりに全部返っていること
            if [ $dies = 0 ] && grep -Eq '^(used|tasks)=[^0]' <<< "$(grep '^#par pool ' "$W/run.par" | tr ' ' '\n')"; then
                echo "FAIL: $e pool ledger not returned (SOBER_BUDGET_MB=${b:-既定} W=$w)"; grep '^#par pool ' "$W/run.par" | head -3; fail=$((fail + 1))
            fi
            [ "$b" = 0 ] && inl0=$((inl0 + inl))
        done
    done
}
# 実行ファイルはビルドするたびに別の名前（カーネル6.18ではM:Nの実行の直後に同じパスへ書くとETXTBSY — report-660）
while read -r e mark; do
    # stdの単体テストの行（test: — schedfuzzだけが回す）は除く
    case "$e" in ''|'#'*|test:*) continue ;; esac
    [ "$mark" = split ] && continue
    n=$((n + 1))
    "$S2" build "$e" --emit=elf -o "$W/bin.$n" > /dev/null 2>&1 || { echo "FAIL: build $e"; fail=$((fail + 1)); continue; }
    chmod +x "$W/bin.$n"
    check "$e" "$W/bin.$n"
done < scripts/schedfuzz.list
# Skynet（小 — 葉 1 万）
n=$((n + 1))
"$S2" build bench/skynet/main.sober --emit=elf -o "$W/sky" > /dev/null 2>&1 || { echo "FAIL: build skynet"; fail=$((fail + 1)); }
chmod +x "$W/sky"
ARGS=10000
check "skynet 10000" "$W/sky"
ARGS=""
if [ "$inl0" -le 0 ]; then
    echo "FAIL: no child was inlined under SOBER_BUDGET_MB=0 — the net does not reach the fallback path"; fail=$((fail + 1))
fi
# inlineの約束（language.md 11 節「縮退分の記帳と約束の段階」— フェーズ3の ②）: testdata/parbudget/inline.sober（天井64 MB・子の宣言16 MB・実使用 約 14 MB × 32）を
# W 2 / 8 で 2 回ずつ。実使用 = 最大 RSS − `base` の最大 RSS。④ 台帳の計上の高水位（縮退の記帳込み — peak_all）≥ 実使用 ⑤ 実使用 ≤ 天井 + 子の宣言（縮退 1 段分）
# ⑥ 縮退が起きた（inline > 0 — 検査が記帳のパスを踏んだ証人）。waitの約束（宣言 ≥ 実使用）の検査はフェーズ3の ③
"$S2" build testdata/parbudget/inline.sober --emit=elf -o "$W/inl" > /dev/null 2>&1 || { echo "FAIL: build testdata/parbudget/inline.sober"; fail=$((fail + 1)); }
chmod +x "$W/inl"
SOBER_WORKERS=8 /usr/bin/time -f "%M" -o "$W/inl.base" "$W/inl" base > /dev/null 2>&1
ib=$(cat "$W/inl.base")
inlw=0
for w in 2 8; do
    for _ in 1 2; do
        SOBER_WORKERS=$w SOBER_PAR_STATS=1 /usr/bin/time -f "%M" -o "$W/inl.rss" "$W/inl" > "$W/inl.out" 2> "$W/inl.par" || { echo "FAIL: inline W$w run"; fail=$((fail + 1)); continue; }
        used=$(( ($(tail -n 1 "$W/inl.rss") - ib) * 1024 ))
        pa=$(field "$W/inl.par" peak_all); il=$(field "$W/inl.par" inline)
        [ -n "$pa" ] && [ "$pa" -ge "$used" ] || { echo "FAIL: inline W$w — ledger peak (with inlined children) $pa < used $used"; fail=$((fail + 1)); }
        [ "$used" -le $(( (64 + 16) * 1048576 )) ] || { echo "FAIL: inline W$w — used $used > budget + one inlined child (80 MiB)"; fail=$((fail + 1)); }
        inlw=$(( inlw + ${il:-0} ))
    done
done
[ "$inlw" -gt 0 ] || { echo "FAIL: inline — no child was inlined (the net does not reach the recorded fallback)"; fail=$((fail + 1)); }
# waitの約束（language.md 11 節「wait」— フェーズ3の ③）: testdata/parbudget/wait.sober（inline.soberと同じ形をwait: trueで）をW 1 / 2 / 8 × 2回。
# ⑦ 実使用 ≤ 天井（宣言 = 本当の上限）⑧ 縮退 0 ⑨ 出力が W1 と一致（待ちは遅らせるだけ）⑩ 待ちが起きた（#par admit waits の和 > 0）
# ⑪ 負例testdata/parbudget/wait_over.sober（宣言16 MB > waitの天井8 MB）はW 1 / 8ともexit 101 + 明示の文面
"$S2" build testdata/parbudget/wait.sober --emit=elf -o "$W/wt" > /dev/null 2>&1 || { echo "FAIL: build testdata/parbudget/wait.sober"; fail=$((fail + 1)); }
chmod +x "$W/wt"
SOBER_WORKERS=8 /usr/bin/time -f "%M" -o "$W/wt.base" "$W/wt" base > /dev/null 2>&1
wb=$(cat "$W/wt.base")
SOBER_WORKERS=1 "$W/wt" > "$W/wt.ref" 2> /dev/null
waits=0
for w in 1 2 8; do
    for _ in 1 2; do
        SOBER_WORKERS=$w SOBER_PAR_STATS=1 timeout 60 /usr/bin/time -f "%M" -o "$W/wt.rss" "$W/wt" > "$W/wt.out" 2> "$W/wt.par" || { echo "FAIL: wait W$w run"; fail=$((fail + 1)); continue; }
        cmp -s "$W/wt.ref" "$W/wt.out" || { echo "FAIL: wait W$w — output differs from W1"; fail=$((fail + 1)); }
        used=$(( ($(tail -n 1 "$W/wt.rss") - wb) * 1024 ))
        [ "$used" -le $(( 64 * 1048576 )) ] || { echo "FAIL: wait W$w — used $used > budget (64 MiB)"; fail=$((fail + 1)); }
        il=$(field "$W/wt.par" inline); [ "${il:-x}" = 0 ] || { echo "FAIL: wait W$w — a direct child was inlined ($il)"; fail=$((fail + 1)); }
        waits=$(( waits + $(field "$W/wt.par" waits) ))
    done
done
[ "$waits" -gt 0 ] || { echo "FAIL: wait — no spawn waited (the net does not reach the wait path)"; fail=$((fail + 1)); }
"$S2" build testdata/parbudget/wait_over.sober --emit=elf -o "$W/wo" > /dev/null 2>&1 || { echo "FAIL: build testdata/parbudget/wait_over.sober"; fail=$((fail + 1)); }
chmod +x "$W/wo"
for w in 1 8; do
    ec=0; SOBER_WORKERS=$w timeout 20 "$W/wo" > /dev/null 2> "$W/wo.err" || ec=$?
    [ "$ec" = 101 ] && grep -q '^panic: budget: is larger than the ceiling of the wait: scope (the child can never be admitted) at wait_over.sober:9:24$' "$W/wo.err" || { echo "FAIL: wait_over W$w — exit $ec: $(head -c 200 "$W/wo.err")"; fail=$((fail + 1)); }
done
# wait × deadline（フェーズ3の ④ — language.md 28 節「デッドライン」）: testdata/parbudget/wait_deadline.sober（wait.soberのscopeにdeadline: 0）をW 1 / 2 / 8。
# ⑫ 期限は待ちを切らない — 全部の子が完走して出力 = wait.soberのW1の値 × 2 + 32（子のioのインターフェースは32本ともTimeout — 期限は子へ継がれる）・縮退0・待ちの和 > 0
"$S2" build testdata/parbudget/wait_deadline.sober --emit=elf -o "$W/wd" > /dev/null 2>&1 || { echo "FAIL: build testdata/parbudget/wait_deadline.sober"; fail=$((fail + 1)); }
chmod +x "$W/wd"
wdx=$(( $(cat "$W/wt.ref") * 2 + 32 ))
dwaits=0
for w in 1 2 8; do
    SOBER_WORKERS=$w SOBER_PAR_STATS=1 timeout 60 "$W/wd" > "$W/wd.out" 2> "$W/wd.par" || { echo "FAIL: wait_deadline W$w run"; fail=$((fail + 1)); continue; }
    [ "$(cat "$W/wd.out")" = "$wdx" ] || { echo "FAIL: wait_deadline W$w — output $(head -c 40 "$W/wd.out") ≠ $wdx"; fail=$((fail + 1)); }
    il=$(field "$W/wd.par" inline); [ "${il:-x}" = 0 ] || { echo "FAIL: wait_deadline W$w — a direct child was inlined ($il)"; fail=$((fail + 1)); }
    dwaits=$(( dwaits + $(field "$W/wd.par" waits) ))
done
[ "$dwaits" -gt 0 ] || { echo "FAIL: wait_deadline — no spawn waited"; fail=$((fail + 1)); }
# 天井の約束（language.md 11 節「予算と admission」— 工程2の順序4）: testdata/parbudget/ceiling.sober をW 1 / 8。
# ⑬ プールの天井を越えて伸びる子は死に、Ledgerのdied = cut = 1・借りて返す子は2回とも生きる ⑭ scopeのbudget:の節は記帳だけ（死なない・borrowOverScope = 1）
# ⑮ 縮退した子の使用量は親の計上 — 天井1 MiBのプールでは親が死に、8 MiBでは生きる。⑮' 縮退の記帳は借りの判定に数えない — 天井の内の子は生き、
# 天井を越える子は死んで親は生きる・子の死は親の節のcutとdiedに数える（fallback）。⑮'' その後に親が予約の内で伸びても親は生きる — 死んだ子の分は、断られた量も使った量も親の計上に残らない（after。天井と伸ばす量の組ごとに1プロセス）。ミュータントdead-child-keep（使った分を返さない — afterの親が死ぬ）・109（借りた分を返さない — ⑬の2回目が死ぬ）・108（scopeの節でも死ぬ — ⑭）
"$S2" build testdata/parbudget/ceiling.sober --emit=elf -o "$W/ceil" > /dev/null 2>&1 || { echo "FAIL: build testdata/parbudget/ceiling.sober"; fail=$((fail + 1)); }
chmod +x "$W/ceil"
ceilx() {   # ceilx <mode> → 期待する出力（1行に）
    case "$1" in
    pool) echo "0 14995 119995 119995 1 1" ;;
    scope) echo "786429 0 1" ;;
    inline) echo "0 786429 1 0" ;;
    fallback) echo "2997 -11 0 0 1 1" ;;
    esac
}
for w in 1 8; do
    for m in pool scope inline fallback; do
        # 標準出力だけを期待と比べる。プールの節で切ったときは、標準エラーに原因とbudget: の目安の1行が出る（それ以外の行は無い）
        got=$(SOBER_WORKERS=$w timeout 60 "$W/ceil" $m 2> "$W/ceil.err" | tr "\n" " " | sed "s/ $//")
        [ "$got" = "$(ceilx $m)" ] || { echo "FAIL: ceiling $m W$w — got [$got] want [$(ceilx $m)]"; fail=$((fail + 1)); }
        grep -qv '^sober: a task died at the memory ceiling of pool [0-9]* (ceiling [0-9]* bytes, in use [0-9]* bytes, borrowed [0-9]* bytes)\. .* to at least [0-9]* KiB' "$W/ceil.err" && { echo "FAIL: ceiling $m W$w — stderr: $(head -c 200 "$W/ceil.err")"; fail=$((fail + 1)); }
        [ "$m" != pool ] || grep -q '^sober: a task died at the memory ceiling' "$W/ceil.err" || { echo "FAIL: ceiling pool W$w — no memory-ceiling line on stderr"; fail=$((fail + 1)); }
    done
done
for w in 1 8; do
    for c in 80 96 160 192; do
        for grow in 1000 2000 5000; do
            got=$(SOBER_WORKERS=$w timeout 60 "$W/ceil" after $c $grow 2> /dev/null | tr "\n" " " | sed "s/ $//")
            [ "$got" = "$grow 1 1" ] || { echo "FAIL: ceiling after $c KiB + $grow W$w — got [$got] want [$grow 1 1]"; fail=$((fail + 1)); }
        done
    done
done
for m in "109 pool" "108 scope"; do
    set -- $m
    "$S2" build testdata/parbudget/ceiling.sober --emit=elf --rt-mutant=$1 -o "$W/ceil.m$1" > /dev/null 2>&1 || { echo "FAIL: build ceiling mutant $1"; fail=$((fail + 1)); continue; }
    chmod +x "$W/ceil.m$1"
    got=$(SOBER_WORKERS=1 timeout 60 "$W/ceil.m$1" $2 2> /dev/null | tr "\n" " " | sed "s/ $//")
    [ "$got" != "$(ceilx $2)" ] || { echo "FAIL: mutant $1 (ceiling $2) was not caught"; fail=$((fail + 1)); }
done
"$S2" build testdata/parbudget/ceiling.sober --emit=elf --rt-mutant=dead-child-keep -o "$W/ceil.mk" > /dev/null 2>&1 || { echo "FAIL: build ceiling mutant dead-child-keep"; fail=$((fail + 1)); }
got=$(SOBER_WORKERS=1 timeout 60 "$W/ceil.mk" after 96 2000 2> /dev/null | tr "\n" " " | sed "s/ $//")
[ "$got" = "0 2 2" ] || { echo "FAIL: mutant dead-child-keep (ceiling after) — got [$got] want the parent's death [0 2 2]"; fail=$((fail + 1)); }
# ミューテーションの自己検査（1件で足りる — 最初の割れで打ち切り）
for m in "7 examples/task_steal.sober" "8 examples/task_die.sober"; do
    set -- $m
    "$S2" build "$2" --emit=elf -o "$W/bin.m$1" > /dev/null 2>&1 && "$S2" build "$2" --emit=elf --rt-mutant=$1 -o "$W/mut.$1" > /dev/null 2>&1 || { echo "FAIL: build mutant $1 $2"; fail=$((fail + 1)); continue; }
    chmod +x "$W/bin.m$1" "$W/mut.$1"
    obs "$W/bin.m$1" "$W/base" SOBER_WORKERS=1
    caught=0
    for w in 1 2; do
        obs "$W/mut.$1" "$W/run" SOBER_WORKERS=$w SOBER_PAR_STATS=1 SOBER_BUDGET_MB=0
        cmp -s "$W/base" "$W/run" || { caught=1; break; }
        obs "$W/mut.$1" "$W/run" SOBER_WORKERS=$w SOBER_PAR_STATS=1
        hb=$(field "$W/run.par" held_bytes)
        cmp -s "$W/base" "$W/run" || { caught=1; break; }
        [ -n "$hb" ] && [ "$hb" != 0 ] && { caught=1; break; }
    done
    if [ $caught = 0 ]; then
        echo "FAIL: mutant $1 ($2) was not caught — the budget net does not see the broken rt"; fail=$((fail + 1))
    fi
done
# taskのチャンク（TCB）が使い回されていること（手元のチェーンを丸ごとまとめた形はチャンクを1つのワーカーが抱え、新しいチャンクのmmapが入力に比例した）:
# SkynetをW8で1万 / 100万task走らせ、新しいチャンクの数（#par tasksのtcb_mmaps）が4倍以内（使い回せていれば同じ桁 — 直した形で1.8倍）
"$S2" build bench/skynet/main.sober --emit=elf -o "$W/sky2" > /dev/null 2>&1 || { echo "FAIL: build bench/skynet"; fail=$((fail + 1)); }
chmod +x "$W/sky2"
tm=()
for k in 10000 1000000; do
    SOBER_WORKERS=8 SOBER_PAR_STATS=1 "$W/sky2" "$k" > "$W/sky.out" 2> "$W/sky.par" || { echo "FAIL: skynet $k"; fail=$((fail + 1)); }
    tm+=("$(grep '^#par tasks' "$W/sky.par" | tr ' ' '\n' | sed -n 's/^tcb_mmaps=//p')")
done
if [ -z "${tm[0]}" ] || [ -z "${tm[1]}" ] || [ "${tm[1]}" -gt $(( 4 * ${tm[0]} )) ]; then
    echo "FAIL: task blocks are not reused — tcb_mmaps ${tm[0]:-?} (10^4 tasks) → ${tm[1]:-?} (10^6 tasks)"; fail=$((fail + 1))
fi
# 協調形（ワーカー1）のspawnの木が深さ優先に走ること: Skynet（葉10万・深さ5）をW1で走らせ、生きているtaskの数の最大（#par tasksのlive_peak）が
# 各段10本 × 深さ × 2 = 100以下（深さ優先なら深さの桁で5。幅優先に崩れると葉の桁になる）。ミュータント100（親を実行待ちの列の後ろへ積む）で7,000本を越える
skylive() {   # skylive <bin> → live_peak
    SOBER_WORKERS=1 SOBER_PAR_STATS=1 timeout 60 "$1" 100000 2>&1 > /dev/null | grep '^#par tasks' | tr ' ' '\n' | sed -n 's/^live_peak=//p'
}
lp=$(skylive "$W/sky2")
if [ -z "$lp" ] || [ "$lp" -gt 100 ]; then echo "FAIL: skynet W1 live_peak ${lp:-?} > 100: the cooperative spawn tree is not depth-first"; fail=$((fail + 1)); fi
"$S2" build bench/skynet/main.sober --emit=elf --rt-mutant=100 -o "$W/sky.m100" > /dev/null 2>&1 || { echo "FAIL: build skynet mutant 100"; fail=$((fail + 1)); }
chmod +x "$W/sky.m100"
lpm=$(skylive "$W/sky.m100")
if [ -z "$lpm" ] || [ "$lpm" -le 100 ]; then echo "FAIL: mutant 100 (breadth-first cooperative spawn) was not caught: live_peak ${lpm:-?}"; fail=$((fail + 1)); fi
# ⑯ 小さい根の天井（testdata/parbudget/smallroot.sober）: プールを作っても根が天井を越えず、子は縮退しない（ワーカー11・天井64 MiB／
# ワーカー32・64 MiB／ワーカー64・16 MiB）。ミュータント217（返したスロットの常駐の固定の項を天井と比べない定数に戻す）では、ワーカー32・64 MiBで8本とも縮退する
"$S2" build testdata/parbudget/smallroot.sober --emit=elf -o "$W/sr" > /dev/null 2>&1 && "$S2" build testdata/parbudget/smallroot.sober --emit=elf --rt-mutant=217 -o "$W/sr.m217" > /dev/null 2>&1 || { echo "FAIL: build smallroot"; fail=$((fail + 1)); }
chmod +x "$W/sr" "$W/sr.m217"
for wb in 11:64 32:64 64:16; do
    got=$(SOBER_WORKERS=${wb%%:*} SOBER_BUDGET_MB=${wb##*:} timeout 60 "$W/sr" | tr '\n' ' ')
    [ "$got" = "inline 0 fits true r 0 " ] || { echo "FAIL: smallroot W${wb%%:*} ${wb##*:} MiB — got [$got]"; fail=$((fail + 1)); }
done
got=$(SOBER_WORKERS=32 SOBER_BUDGET_MB=64 timeout 60 "$W/sr.m217" | tr '\n' ' ')
[ "$got" = "inline 8 fits false r 0 " ] || { echo "FAIL: mutant 217 (fixed residency term) was not caught — got [$got]"; fail=$((fail + 1)); }
# ⑰ 待ち受けのループの和の検査（testdata/parbudget/loops.sober・ワーカー32）: メモリ制限をcgroupで掛けて起動する。
#   66 MiBではServe 1本で終了コード102と原因の1行（32 loops for 1 listener）・1行の値で起動すると200・Serve 4本は1行の値だけでは
#   2〜4本目のどれかで102（32 × 本数 loops — 何本目かはServeの始まりの順で決まる）・1行の値 + 3 × 増分で4つのポートが200。ミュータント218（許す量を無限に — 66 MiBで102にならない）・
#   219（必要な最小から余白を落とす — 1行の値で起動しても102）。走る環境: 自分のcgroupの親にmemoryのコントローラがあり書ける所（サーバーの列車）。
#   書けない環境（sekiの中・GitHubの実行機）では、理由つきのSKIPの行を出して通す
cgUp=/sys/fs/cgroup$(sed -n 's/^0:://p' /proc/self/cgroup 2>/dev/null)
cgP=${PARBUDGET_CGROUP:-$(dirname "$cgUp")}
lpr=""
if [ ! -w "$cgP" ] || ! grep -qw memory "$cgP/cgroup.subtree_control" 2>/dev/null; then
    lpr="SKIP (no writable cgroup with the memory controller at $cgP)"
    echo "parbudget: ⑰ $lpr"
else
    "$S2" build testdata/parbudget/loops.sober --emit=elf -o "$W/lp" > /dev/null 2>&1 && "$S2" build testdata/parbudget/loops.sober --emit=elf --rt-mutant=218 -o "$W/lp.m218" > /dev/null 2>&1 && "$S2" build testdata/parbudget/loops.sober --emit=elf --rt-mutant=219 -o "$W/lp.m219" > /dev/null 2>&1 || { echo "FAIL: build loops"; fail=$((fail + 1)); }
    chmod +x "$W/lp" "$W/lp.m218" "$W/lp.m219"
    # lpRun <実行ファイル> <MiB> <Serveの数> <exit|run>: cgroupの中で起動し、終了コード（走っていれば run）を $W/lp.rc・標準エラーを $W/lp.err・
    # readyのポートへのcurlの応答を $W/lp.codes に置く。経過時間の窓では決めない:
    #   exit = 終わるのを待つ（102の段 — 和の検査はlistenerを登録したServeが必ず通るので、越える構成は必ず終わる）
    #   run = Serveの数の ready か終了を待ち、走っていれば全部のポートへ curl する。200 が返ったポートの Serve は和の検査を通り過ぎている
    #         （検査は登録の直後・受け付けの前）ので、全部が 200 なら後から終わることはない。その後に生きているかを見る
    # 待ちの上限（60秒）はハングの保険だけ（越えたら run として記す — exit の段では FAIL になる）
    lpRun() {
        cg=$cgP/parbudget-lp-$$
        mkdir "$cg" && echo $(($2 * 1048576)) > "$cg/memory.max" || { echo "FAIL: cgroup $cg"; fail=$((fail + 1)); }
        { echo 0 > "$cg/memory.swap.max"; } 2> /dev/null
        : > "$W/lp.out"
        sh -c "echo \$\$ > $cg/cgroup.procs; SOBER_WORKERS=32 exec $1 $3" > "$W/lp.out" 2> "$W/lp.err" &
        lpid=$!
        t=0
        if [ "$4" = exit ]; then
            while [ $t -lt 600 ] && kill -0 $lpid 2> /dev/null; do sleep 0.1; t=$((t + 1)); done
        else
            while [ $t -lt 600 ] && kill -0 $lpid 2> /dev/null && [ "$(grep -c '^ready' "$W/lp.out")" -lt "$3" ]; do sleep 0.1; t=$((t + 1)); done
        fi
        : > "$W/lp.codes"
        : > "$W/lp.diag"
        # 待ちの上限まで終わらない・ready が揃わないときの記録（止まりかけの見当を次に確かめる — report-bld-207）: cgroup の memory.events と
        # memory.stat の一部、プロセスの State と VmRSS。FAIL の行に添える
        if kill -0 $lpid 2> /dev/null && { [ $t -ge 600 ] || [ "$(grep -c '^ready' "$W/lp.out")" -lt "$3" ]; }; then
            { echo "waited $((t / 10)) s, ready $(grep -c '^ready' "$W/lp.out")/$3"
              echo "events: $(tr '\n' ' ' < "$cg/memory.events" 2> /dev/null)"
              echo "stat: $(grep -E '^(anon|file|kernel|sock|pgmajfault|workingset_refault_file|pgscan|pgsteal) ' "$cg/memory.stat" 2> /dev/null | tr '\n' ' ')"
              echo "proc: $(grep -E '^(State|VmRSS):' /proc/$lpid/status 2> /dev/null | tr -s '\t ' ' ' | tr '\n' ' ')"; } > "$W/lp.diag"
        fi
        if kill -0 $lpid 2> /dev/null; then
            [ "$4" = run ] && for p in $(sed -n 's/^ready //p' "$W/lp.out"); do curl -s --max-time 30 -o /dev/null -w '%{http_code}\n' "http://127.0.0.1:$p/" >> "$W/lp.codes"; done
        fi
        if kill -0 $lpid 2> /dev/null; then
            echo run > "$W/lp.rc"
            kill $lpid; wait $lpid 2> /dev/null
        else
            wait $lpid; echo $? > "$W/lp.rc"
        fi
        rmdir "$cg"
    }
    # 1行から「at least Z MiB」と「plus S MiB」を読む
    lpLeast() { sed -n 's/.*at least \([0-9]*\) MiB (plus \([0-9]*\) MiB.*/\1 \2/p' "$W/lp.err"; }
    lpRun "$W/lp" 66 1 exit
    set -- $(lpLeast); z=${1:-0}; st=${2:-0}
    { [ "$(cat "$W/lp.rc")" = 102 ] && grep -q '^sober: memory limit too small: listen loops need .* (32 loops for 1 listener, ' "$W/lp.err" && [ "$z" -gt 66 ] && [ "$st" -gt 0 ]; } || { echo "FAIL: loops 66 MiB 1 Serve — rc $(cat "$W/lp.rc") [$(head -c 300 "$W/lp.err")]"; fail=$((fail + 1)); }
    lpRun "$W/lp" "$z" 1 run
    { [ "$(cat "$W/lp.rc")" = run ] && [ "$(tr '\n' ' ' < "$W/lp.codes")" = "200 " ]; } || { echo "FAIL: loops at the printed $z MiB 1 Serve — rc $(cat "$W/lp.rc") codes [$(tr '\n' ' ' < "$W/lp.codes")] [$(head -c 300 "$W/lp.err")] {$(tr '\n' ';' < "$W/lp.diag")}"; fail=$((fail + 1)); }
    lpRun "$W/lp" "$z" 4 exit
    # 止まる listener は2本目以降のどれか（Serveは並んで始まるので、ある Serve が数える時点の登録の数は始まりの順で決まる — 2本目の検査の前に3本目が
    # 登録すれば3本で数える）。保証は「1本なら入る値で、4本は和で止まる」ことで、何本目で止まるかではない。本数とループの数（ワーカー32 × 本数）の整合は見る
    lk=$(sed -n 's/.*(\([0-9]*\) loops for \([0-9]*\) listeners, .*/\1 \2/p' "$W/lp.err")
    lks=${lk#* }
    { [ "$(cat "$W/lp.rc")" = 102 ] && [ -n "$lk" ] && set -- $lk && [ "$2" -ge 2 ] && [ "$2" -le 4 ] && [ "$1" = $((32 * $2)) ]; } || { echo "FAIL: loops at $z MiB 4 Serves should stop at the 2nd to 4th listener — rc $(cat "$W/lp.rc") [$(head -c 300 "$W/lp.err")] {$(tr '\n' ';' < "$W/lp.diag")}"; fail=$((fail + 1)); }
    lpRun "$W/lp" $((z + 3 * st)) 4 run
    { [ "$(cat "$W/lp.rc")" = run ] && [ "$(tr '\n' ' ' < "$W/lp.codes")" = "200 200 200 200 " ]; } || { echo "FAIL: loops at $((z + 3 * st)) MiB 4 Serves — rc $(cat "$W/lp.rc") codes [$(tr '\n' ' ' < "$W/lp.codes")] [$(head -c 300 "$W/lp.err")] {$(tr '\n' ';' < "$W/lp.diag")}"; fail=$((fail + 1)); }
    lpRun "$W/lp.m218" 66 1 run
    [ "$(cat "$W/lp.rc")" != 102 ] || { echo "FAIL: mutant 218 (no limit on the listen loops) was not caught"; fail=$((fail + 1)); }
    lpRun "$W/lp.m219" 66 1 exit
    set -- $(lpLeast); z5=${1:-0}
    lpRun "$W/lp.m219" "$z5" 1 run
    # 捕まらない = 余白なしの値で起動して ready を出し、応答した（200）。60秒たって生きているだけ（止まりかけて応答しない）は、表示の値で動かないので捕まえた側
    { [ "$(cat "$W/lp.rc")" = run ] && [ "$(tr '\n' ' ' < "$W/lp.codes")" = "200 " ]; } && { echo "FAIL: mutant 219 (least memory limit without the slack) was not caught — runs and serves at $z5 MiB"; fail=$((fail + 1)); }
    [ -s "$W/lp.diag" ] && echo "parbudget: ⑰ mutant 219 at $z5 MiB did not serve within the wait (counted as caught): $(tr '\n' ';' < "$W/lp.diag")"
    lpr="1 Serve 66 MiB → 102 (least $z MiB, +$st MiB per listener) · 4 Serves at the least → 102 at listener ${lks:-?} · at least + 3 × step → 200 × 4 (mutants 218, 219)"
fi
# ⑱ プールの入場は根も見る（testdata/parbudget/rootshed.sober）: 根の天井64 MiBで、天井の大きいプールに宣言4 MiBの子を64本。
#   W 1 / 8 とも、shedが起き（shed true）、根の計上は天井を越えない（fits true）。ミュータント220（根であふれたら超過で入場）では全部入って天井を越える
"$S2" build testdata/parbudget/rootshed.sober --emit=elf -o "$W/rs" > /dev/null 2>&1 && "$S2" build testdata/parbudget/rootshed.sober --emit=elf --rt-mutant=220 -o "$W/rs.m220" > /dev/null 2>&1 || { echo "FAIL: build rootshed"; fail=$((fail + 1)); }
chmod +x "$W/rs" "$W/rs.m220"
for w in 1 8; do
    got=$(SOBER_WORKERS=$w SOBER_BUDGET_MB=64 timeout 60 "$W/rs" | tr '\n' ' ')
    [ "$got" = "shed true fits true r 0 " ] || { echo "FAIL: rootshed W$w — got [$got]"; fail=$((fail + 1)); }
done
got=$(SOBER_WORKERS=8 SOBER_BUDGET_MB=64 timeout 60 "$W/rs.m220" | tr '\n' ' ')
[ "$got" = "shed false fits false r 0 " ] || { echo "FAIL: mutant 220 (over-admission at the root) was not caught — got [$got]"; fail=$((fail + 1)); }
# ⑲ 共有の列の常駐（testdata/parbudget/ssmres.sober・scripts/ssmres.ts）: h2cの待つ子を64接続 × 多重度8で2万要求流して一斉に閉じ、期限でServeを止めて
#   `#par admit` を読む。手元の列の上限を2本（SOBER_SMALL_LOCAL）にして共有の列へ移す道を通し、根の天井32 MiB（共有の列の上限2 MiB）・ワーカー4で:
#   共有の列の項目の常駐の和（ssm_res）= 数えた和（ssm_cnt）・0 < ssm_res ≤ 上限（ssm_cap）。自己点検: ssm-nocount（数えない）は ssm_cnt ≠ ssm_res・
#   ssm-notrim（上限を越えても返さない）は ssm_res > ssm_cap・ssm-always（移す分を常に返す — 直す前の形）は ssm_res = 0
ssmrun() {
    local bin=$1 port="" p
    : > "$W/ssm.out"
    SOBER_PAR_STATS=1 SSMRES_MS=4000 SOBER_WORKERS=4 SOBER_SMALL_LOCAL=2 SOBER_BUDGET_MB=32 timeout 60 "$bin" > "$W/ssm.out" 2>&1 &
    p=$!
    for _ in $(seq 100); do port=$(sed -n 's/^ready //p' "$W/ssm.out"); [ -n "$port" ] && break; sleep 0.1; done
    timeout 60 node --experimental-strip-types --no-warnings scripts/ssmres.ts "$port" 64 8 20000 > "$W/ssm.cl" 2>&1
    wait $p
    grep -oE 'ssm_(res|cnt|cap)=[0-9]+' "$W/ssm.out" | sed 's/.*=//' | tr '\n' ' '
}
ssmr=""
for m in ok ssm-nocount ssm-notrim ssm-always; do
    o=""; [ $m = ok ] || o="--rt-mutant=$m"
    "$S2" build testdata/parbudget/ssmres.sober --emit=elf $o -o "$W/ssm.$m" > /dev/null 2>&1 || { echo "FAIL: build ssmres $m"; fail=$((fail + 1)); continue; }
    chmod +x "$W/ssm.$m"
    read -r res cnt cap <<< "$(ssmrun "$W/ssm.$m")"
    ssmr="$ssmr $m=${res:-?}/${cnt:-?}/${cap:-?}"
    [ -n "${cap:-}" ] || { echo "FAIL: ssmres $m printed no #par admit ssm fields ($(tail -c 300 "$W/ssm.out" | tr '\n' ' '))"; fail=$((fail + 1)); continue; }
    case $m in
        ok) { [ "$res" = "$cnt" ] && [ "$res" -gt 0 ] && [ "$res" -le "$cap" ]; } || { echo "FAIL: ssmres: shared list residency $res B, counted $cnt B, cap $cap B (want equal, > 0, ≤ cap)"; fail=$((fail + 1)); } ;;
        ssm-nocount) [ "$cnt" != "$res" ] || { echo "FAIL: mutant ssm-nocount was not caught — residency $res B counted $cnt B"; fail=$((fail + 1)); } ;;
        ssm-notrim) [ "$res" -gt "$cap" ] || { echo "FAIL: mutant ssm-notrim was not caught — residency $res B ≤ cap $cap B"; fail=$((fail + 1)); } ;;
        ssm-always) [ "$res" = 0 ] || { echo "FAIL: mutant ssm-always was not caught — residency $res B"; fail=$((fail + 1)); } ;;
    esac
done
echo "parbudget: $n programs × budget {0, 2 MiB, default} × workers {1, 2, 8} + 5 mutants + ceiling promise + small root (mutant 217) + listen loops [$lpr] + root shed (mutant 220) + shared small-slot residency [res/cnt/cap$ssmr] + inline promise (inlined $inlw) + wait promise (waits $waits) + wait × deadline (waits $dwaits), inlined under budget 0 = $inl0, runs cut at the ceiling = $cut, tcb_mmaps ${tm[0]:-?} → ${tm[1]:-?}, skynet W1 live_peak $lp (mutant 100: $lpm), fail=$fail"
[ $fail = 0 ]
