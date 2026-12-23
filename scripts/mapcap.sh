#!/usr/bin/env bash
# mapcap: 新しい接続の task のチャンクが作れないとき（写像の数の上限 vm.max_map_count に届いた形 — 開発用 SOBER_MAPCAP で模造）、Serve はその接続だけを
# 断り、入場済みの接続は応答し続けること（rt.task_new_in の失敗は呼んだ受け付けのループを死なせず、その子だけの shed）。
#   ① testdata/mapcap/main.sober を SOBER_MAPCAP=300 で走らせ、scripts/mapcap.ts が接続を足していって断られる接続を20本出した後、保持した接続の全部に
#      GET をもう1回送り、全部が 200 で答える（ワーカー4 × 経路 {自動〔ring〕, SOBER_IO=1〔epoll〕}）
#   ② 自己点検: ミュータント120（SpawnIn でもチャンクの失敗で死ぬ — 直しの前の形）では、保持した接続の一部しか答えない
#   ③ 写像の数: SOBER_MAPCAP なしで3,000本を保持したとき、サーバーの写像（/proc/<pid>/maps の行）の増えが100未満（task のチャンクとエリアは
#      アリーナから切り出し、ガードは MADV_GUARD_INSTALL で置くので、写像は接続の数に依らない）。カーネルが MADV_GUARD_INSTALL を持たない（6.13 より前）なら
#      ③ は飛ばす。自己点検: ミュータント121（ガードを常に mprotect で置く）では増えが3,000以上
#   ④ ページテーブル: ③と同じ3,000本で、VmPTEの増えが1本あたり512 B未満。全部を閉じて張り直した後も。自己点検: ミュータント184（帯の対のエリアにいつもガードを置く）・
#      185（taskの終わりが未ガードのエリアの上を走る）で越える（③と同じくMADV_GUARD_INSTALLのあるカーネルだけ）
#   ⑤ メモリ制限（cgroupで512 MiB）の中で conns: 1,000,000 の Serve へ接続を張り続ける: 殺されず（oom_kill 0）、断り、新しい接続に答える。
#      自己点検: ミュータント220（根であふれたら超過で入場）では殺される。cgroupに書けない環境ではSKIP
#   scripts/mapcap.sh
set -uo pipefail
cd "$(dirname "$0")/.."
S2=${STAGE2:-out/stage2/sober2}
source scripts/gatelib.sh
# サーバーは接続を3,000本持つので、fd の soft の上限を上げる（多くの環境の既定は1024で、届くと受け付けが止まり本数も台帳も崩れる）
need_nofile mapcap 4096; rc=$?
[ $rc = 2 ] && exit 1
[ $rc = 1 ] && exit 0
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
fail=0
"$S2" build testdata/mapcap/main.sober --emit=elf --passes -o "$W/ok" > "$W/b.log" 2>&1 || { echo "mapcap: FAIL build ($(head -c 200 "$W/b.log"))"; exit 1; }
"$S2" build testdata/mapcap/main.sober --emit=elf --passes --rt-mutant=120 -o "$W/m120" > "$W/b.log" 2>&1 || { echo "mapcap: FAIL build mutant 120 ($(head -c 200 "$W/b.log"))"; exit 1; }
# run <bin> [env…] → mapcap.ts の出力（held H shed S recheck R）
run() {
    local bin=$1
    shift
    # 出力のファイルは起動の前に親が切り詰める（`> 出力 &` の切り詰めは子の側で走るので、親の ready の読みが先に走ると前のサーバーのポートを読む）
    : > "$W/srv.out"
    env "$@" SOBER_MAPCAP=300 "$bin" > "$W/srv.out" 2>&1 &
    local p=$! port=""
    for _ in $(seq 600); do port=$(sed -n 's/^ready //p' "$W/srv.out"); [ -n "$port" ] && break; sleep 0.1; done
    [ -n "$port" ] && timeout 120 node --experimental-strip-types --no-warnings scripts/mapcap.ts "$port"
    kill $p 2> /dev/null; wait $p 2> /dev/null
}
for io in "" 1; do
    got=$(run "$W/ok" SOBER_WORKERS=4 ${io:+SOBER_IO=$io})
    read -r _ h _ s _ r <<< "$got"
    if [ -z "${r:-}" ] || [ "$h" -le 0 ] || [ "$s" -le 0 ] || [ "$r" != "$h" ]; then
        echo "mapcap: FAIL SOBER_IO=${io:-auto}: $got (want shed > 0 and recheck = held)"; fail=1
    fi
    echo "  SOBER_IO=${io:-auto}: $got" >> "$W/sum"
done
got=$(run "$W/m120" SOBER_WORKERS=4)
read -r _ h _ s _ r <<< "$got"
if [ -n "${r:-}" ] && [ "$r" = "$h" ]; then
    echo "mapcap: FAIL mutant 120 not caught: $got"; fail=1
fi
# vmas <bin>: SOBER_MAPCAP なしで3,000本を保持したときの写像の行の増えと、ページテーブル（VmPTE）の増えの1本あたりのバイト数。
# ページテーブルは、全部を閉じて3,000本を張り直した後（チャンクの再利用 — taskの終わりの道）にももう一度見る
vmas() {
    : > "$W/srv.out"
    SOBER_WORKERS=4 "$1" > "$W/srv.out" 2>&1 &
    local p=$! port="" m0 m1 t0 t1 t2 h out=""
    for _ in $(seq 600); do port=$(sed -n 's/^ready //p' "$W/srv.out"); [ -n "$port" ] && break; sleep 0.1; done
    m0=$(wc -l < /proc/$p/maps)
    t0=$(awk '/^VmPTE/ {print $2}' /proc/$p/status)
    for round in 1 2; do
        mkfifo "$W/in"
        : > "$W/hold.out"
        node --experimental-strip-types --no-warnings scripts/mapcap.ts "$port" hold 3000 < "$W/in" > "$W/hold.out" 2>&1 &
        h=$!
        exec 7> "$W/in"
        for _ in $(seq 600); do grep -q held "$W/hold.out" && break; sleep 0.1; done
        if [ $round = 1 ]; then
            m1=$(wc -l < /proc/$p/maps); t1=$(awk '/^VmPTE/ {print $2}' /proc/$p/status); out=$(cat "$W/hold.out")
        else
            t2=$(awk '/^VmPTE/ {print $2}' /proc/$p/status)
        fi
        exec 7>&-
        wait $h; rm -f "$W/in"
        # 閉じた接続のtaskが終わるのを待つ（Serveが読みの0を見てから — /tasks が問い合わせの1本だけになるまで。300 × 0.1 秒はハングの保険）
        for _ in $(seq 300); do [ "$(curl -s --max-time 5 "http://127.0.0.1:$port/tasks")" = 1 ] && break; sleep 0.1; done
    done
    kill $p 2> /dev/null; wait $p 2> /dev/null
    echo "$out maps +$((m1 - m0)) pte/conn $(((t1 - t0) * 1024 / 3000)) churn $(((t2 - t0) * 1024 / 3000))"
}
guard=$(uname -r | awk -F. '{print ($1 > 6 || ($1 == 6 && $2 >= 13)) ? 1 : 0}')
if [ "$guard" = 1 ]; then
    for m in 121 184 185; do
        "$S2" build testdata/mapcap/main.sober --emit=elf --passes --rt-mutant=$m -o "$W/m$m" > "$W/b.log" 2>&1 || { echo "mapcap: FAIL build mutant $m"; exit 1; }
    done
    va=$(vmas "$W/ok"); vm=$(vmas "$W/m121")
    da=$(echo "$va" | sed -n 's/.*maps +\([0-9]*\).*/\1/p'); dm=$(echo "$vm" | sed -n 's/.*maps +\([0-9]*\).*/\1/p')
    [[ "$va" == "held 3000 "* ]] && [ "${da:-999999}" -lt 100 ] || { echo "mapcap: FAIL vmas: $va (want held 3000 and maps +< 100)"; fail=1; }
    [ "${dm:-0}" -ge 3000 ] || { echo "mapcap: FAIL mutant 121 not caught: $vm"; fail=1; }
    # ページテーブル（task.sober bandNew — 接続のtaskのページ0は帯に密に並び、対のエリアのガードはその上で初めて走るときまで置かない）: 1本あたり512 B未満・張り直しの後も。
    # 自己点検: ミュータント184（対のエリアにいつもガードを置く）は張ったときに、185（taskの終わりが未ガードのエリアの上を走る）は張り直しの後に越える
    pa=$(echo "$va" | sed -n 's/.*pte\/conn \([0-9-]*\) churn \([0-9-]*\)/\1 \2/p'); read -r pa1 pa2 <<< "$pa"
    [ "${pa1:-99999}" -lt 512 ] && [ "${pa2:-99999}" -lt 512 ] || { echo "mapcap: FAIL page tables: $va (want pte/conn and churn < 512)"; fail=1; }
    v184=$(vmas "$W/m184"); v185=$(vmas "$W/m185")
    p184=$(echo "$v184" | sed -n 's/.*pte\/conn \([0-9-]*\) .*/\1/p'); p185=$(echo "$v185" | sed -n 's/.*churn \([0-9-]*\)/\1/p')
    [ "${p184:-0}" -ge 512 ] || { echo "mapcap: FAIL mutant 184 not caught: $v184"; fail=1; }
    [ "${p185:-0}" -ge 512 ] || { echo "mapcap: FAIL mutant 185 not caught: $v185"; fail=1; }
    echo "  vmas: $va · mutant 121: $vm · mutant 184: $v184 · mutant 185: $v185" >> "$W/sum"
else
    echo "  vmas: skipped (kernel $(uname -r) < 6.13 — no MADV_GUARD_INSTALL)" >> "$W/sum"
fi
# ⑤ メモリ制限の中で張られ続ける接続（testdata/mapcap/mem.sober・conns: 1,000,000）: cgroupのメモリ制限512 MiBで起動し、120,000本（直す前に殺された本数の約2倍）まで張る。
#   緑の条件: oom_kill 0・サーバーが生きている（張った接続を閉じた後の新しい GET に 200）・断った接続がある（lost > 0）・
#   攻撃の間の新しい正常な接続が 200 か断り（閉じる）で決着する（probe ok か shed — 決着までの時間は見ず、30秒はハングの保険）。
#   断るのは、全体の上限で SpawnIn が Shed を返すため。自己点検: ミュータント220（根であふれたら超過で入場）では殺される（oom_kill > 0）。
#   頭を途中まで送って待つ接続（head・25,000本）でも同じ。待つ接続の数えが、触ったページと2つの深度のページテーブルを含むため。
#   待つ接続の数えが実際のメモリを下回らないことは、天井に届かない本数（頭の途中で待つ接続 3,000本・ワーカー4）を張り、台帳の計上（GET /used）の増えと
#   cgroup の memory.current の増えを比べて見る（数え ÷ 実際 ≥ 1。正しい形は約1.3）。自己点検: ミュータント223（本物のスロットも使った量だけを数える）では1を下回る（約0.78）。
#   head は殺されるかでなく、断りが出た後のピーク（memory.peak ÷ memory.max）で判定する。待つ接続の数えは実際のメモリを下回らないので、正しい形のピークは制限より十分下にある。
#   GET /sleep の後に送り続ける接続（send・8,000本）でも同じ。リングが尽きて読みの張りが外れた接続を受信の上界で数え、入らない接続は shutdown(2) で断るため。
#   自己点検: ミュータント222（張りが外れても数えない）では殺される。send では眠っているハンドラが接続を持ち続けるので、張った接続を閉じた後の新しい GET は
#   200 か、3秒の内の断り（curl の時間切れでない）でよい。自己点検: ミュータント230（全体の上限で待つ受け入れ）では、攻撃の間の新しい接続が30秒で決着しない（probe timeout）か、先にメモリが尽きてOOMで殺される。
#   大きいファイル（64 MiB・2 MiB）を要求して応答を読まない接続（big64・big2・400本）: 16 KiB を越える送りを積んだ接続を送信の上界で数え、入らない接続は
#   shutdown(2) で断る。天井が送りの数えで埋まった後の接続は、送りの前（Static の読みの借り）で空きを待つので、shed は出ないことがある（数えの検査はミュータント231が担う）。攻撃の間の新しい接続は決着し（probe）、閉じた後の GET は 200。2 MiB は送りが送信バッファに収まって完了する形で、次の受けまで数えたまま残す。自己点検: ミュータント231（数えない）では殺される。
#   数え始めは送りの累計（送信バッファが空と分かった点から）なので、1回の送りが16 KiB以下の形も同じ: GET /stream（4 KiB の送りの連続）・h2c の64 MiB（窓を広げて読まない — DATA は16 KiBずつ）。各400本。上限での数えが働いたことは、断った数（ledger の shed — > 0 になるまで30秒まで読み直す）か、攻撃の間に送りの上界で数えた接続（held の送りの側 > 0）で見る（上限が埋まった後の接続は、断られずに空きを待つこともある）。
#   送りの段（big64・big2・stream・h2c とそのミュータント）は、ringの経路とepollの経路（SOBER_IO=1）の両方で回す（数えの点が経路ごとに別）。自己点検: ミュータント229（累計を足さず
#   1回の送りの長さだけを見る）では殺される。
#   GET /nap（5秒眠る）の後に送り続ける接続（nap・8,000本）: ハンドラが終わった後に新しい GET /ledger が 200 になり（back — 30秒まで読み直す）、断った数が Ledger の shed に出る（> 0）。head と send はワーカー4で走らせる（待つ接続の縮めはワーカーが複数のときだけ効く — ゲートの既定はワーカー1）。
#   走る環境: 自分のcgroupの親にmemoryのコントローラがあり書け、fdのsoftの上限を200,000まで上げられる所（サーバーの列車）。ほかでは照合できない条件（cgroup・nofile）として FAIL。SOBER_GATES_ALLOW_SKIP に条件の名前があれば SKIP[条件] の行を出して通す
cgUp=/sys/fs/cgroup$(sed -n 's/^0:://p' /proc/self/cgroup 2>/dev/null)
cgP=${MAPCAP_CGROUP:-$(dirname "$cgUp")}
if [ ! -w "$cgP" ] || ! grep -qw memory "$cgP/cgroup.subtree_control" 2>/dev/null; then
    cant mapcap cgroup "the memory-limit step ⑤ (no writable cgroup with the memory controller at $cgP)" || fail=1
    echo "  ⑤ not run (cgroup)" >> "$W/sum"
elif need_nofile mapcap 200000; nf=$?; [ $nf != 0 ]; then
    [ $nf = 1 ] || fail=1
    echo "  ⑤ not run (nofile)" >> "$W/sum"
else
    "$S2" build testdata/mapcap/mem.sober --emit=elf --passes -o "$W/mem" > "$W/b.log" 2>&1 && "$S2" build testdata/mapcap/mem.sober --emit=elf --passes --rt-mutant=220 -o "$W/mem220" > "$W/b.log" 2>&1 \
        && "$S2" build testdata/mapcap/mem.sober --emit=elf --passes --rt-mutant=222 -o "$W/mem222" > "$W/b.log" 2>&1 \
        && "$S2" build testdata/mapcap/mem.sober --emit=elf --passes --rt-mutant=rcv-noroot -o "$W/memrnr" > "$W/b.log" 2>&1 \
        && "$S2" build testdata/mapcap/mem.sober --emit=elf --passes --rt-mutant=223 -o "$W/mem223" > "$W/b.log" 2>&1 \
        && "$S2" build testdata/mapcap/mem.sober --emit=elf --passes --rt-mutant=230 -o "$W/mem230" > "$W/b.log" 2>&1 \
        && "$S2" build testdata/mapcap/mem.sober --emit=elf --passes --rt-mutant=231 -o "$W/mem231" > "$W/b.log" 2>&1 \
        && "$S2" build testdata/mapcap/mem.sober --emit=elf --passes --rt-mutant=229 -o "$W/mem229" > "$W/b.log" 2>&1 || { echo "mapcap: FAIL build mem ($(head -c 200 "$W/b.log"))"; exit 1; }
    mkdir -p "$W/www" && head -c 67108864 /dev/zero > "$W/www/f64" && head -c 2097152 /dev/zero > "$W/www/f2"
    # memRun <実行ファイル> <hold|head|send|nap|big64|big2> <本数> [poll|until] → "live L lost N probe P back B ledger S oom_kill K alive 0|1 code C rc R shed D"
    #   （code と rc = 張った接続を閉じた後の新しい GET の応答の番号と curl の終了コード。28 は3秒の時間切れ）
    memRun() {
        local cg=$cgP/mapcap-mem-$$ p port="" got code=000 rc=-
        mkdir "$cg" && echo $((512 * 1048576)) > "$cg/memory.max" || { echo "cgroup-fail"; return; }
        { echo 0 > "$cg/memory.swap.max"; } 2> /dev/null
        # 出力のファイルは起動の前に親が切り詰める（前の段のサーバー〔OOMで殺されたものを含む〕のポートを読まない — 上の run と同じ）
        : > "$W/mem.out"
        sh -c "echo \$\$ > $cg/cgroup.procs; MAPCAP_DIR=$W/www exec $1" > "$W/mem.out" 2>&1 &
        p=$!
        for _ in $(seq 600); do port=$(sed -n 's/^ready //p' "$W/mem.out"); [ -n "$port" ] && break; sleep 0.1; done
        # until（ミュータントの段）: 攻撃の接続を、サーバーが殺されるか張り終えてから60秒まで持ち続ける（mapcap.ts の MAPCAP_UNTIL_MS）。60秒で殺されなければ捕まらなかったとする
        got=$([ -n "$port" ] && MAPCAP_UNTIL_MS=$([ "${4:-}" = until ] && echo 60000) timeout 120 node --experimental-strip-types --no-warnings scripts/mapcap.ts "$port" flood "$2" "$3")
        local hm; hm=$(sed -n 's/^held //p' <<< "$got"); got=$(head -1 <<< "$got")
        # 張った接続を閉じた後の新しい GET: 閉じた接続の task が終わって枠が空くまでの時間は負荷で延びるので、200 になるまで読み直す（30秒まで — ハングの保険）。
        # send は眠っているハンドラが接続を持ち続けるので、断り（curl の時間切れでない終わり）でも決着とし、最初の答えで止める
        local t1
        for t1 in $(seq 60); do
            kill -0 $p 2> /dev/null || break
            code=$(curl -s --max-time 3 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$port/"); rc=$?
            [ "$code" = 200 ] && break
            [ "$2" = send ] && [ "$rc" != 28 ] && break
            sleep 0.5
        done
        local alive=0; kill -0 $p 2> /dev/null && alive=1
        # ledgerのshed: $4 = poll なら、shed > 0 になるまで200 msごとに読み直す（30秒まで。断るまでにサーバーが送りを進める時間は並走の負荷で延びるので、
        # 時間の窓でなく状態で決める — 読まない相手への送りの累計は上限を必ず越える形の段だけで使う）
        local sd
        sd=$(kill -0 $p 2> /dev/null && curl -s --max-time 2 "http://127.0.0.1:$port/ledger" | sed -n 's/^shed=//p')
        if [ "${4:-}" = poll ]; then
            local t
            for t in $(seq 150); do
                [ "${sd:-0}" -gt 0 ] 2> /dev/null && break
                kill -0 $p 2> /dev/null || break
                sleep 0.2
                sd=$(curl -s --max-time 2 "http://127.0.0.1:$port/ledger" | sed -n 's/^shed=//p')
            done
        fi
        # 攻撃の後の rcvHeld/sndHeld（end）: 閉じた接続の数えが外れるまでの時間は負荷で延びるので、0/0 になるまで読み直す（30秒まで — 戻らない形を捕まえる）
        local he="" t2
        for t2 in $(seq 150); do
            kill -0 $p 2> /dev/null || break
            he=$(curl -s --max-time 2 "http://127.0.0.1:$port/held")
            [ "$he" = 0/0 ] && break
            sleep 0.2
        done
        echo "${got:-no-output} oom_kill $(awk '$1 == "oom_kill" {print $2}' "$cg/memory.events") alive $alive code $code rc $rc shed $sd held ${hm:--} end $he"
        # 記録（report-bld-207）: cgroup のメモリの最大と、ソケットのバッファの分。呼び手は1行を位置で読むので、別のファイルに置き、⑤ の行に添える
        echo "peak $(cat "$cg/memory.peak" 2> /dev/null || echo -) sock $(awk '$1 == "sock" {print $2}' "$cg/memory.stat" 2> /dev/null)" > "$W/memx"
        kill $p 2> /dev/null; wait $p 2> /dev/null
        rmdir "$cg"
    }
    probeOk() { [ "$1" = ok ] || [ "$1" = shed ]; }
    mg=$(memRun "$W/mem" hold 120000)
    read -r _ l _ n _ pr _ _ _ _ _ k _ a _ c _ <<< "$mg"
    [ "${k:-1}" = 0 ] && [ "${a:-0}" = 1 ] && [ "${c:-}" = 200 ] && [ "${n:-0}" -gt 0 ] && probeOk "${pr:-}" || { echo "mapcap: FAIL ⑤: $mg [$(cat "$W/memx" 2> /dev/null)] (want oom_kill 0, alive 1, code 200, lost > 0, probe ok or shed)"; fail=1; }
    echo "  ⑤ 512 MiB: $mg [$(cat "$W/memx" 2> /dev/null)]" >> "$W/sum"
    mg=$(memRun "$W/mem220" hold 120000)
    read -r _ l _ n _ _ _ _ _ _ _ k _ <<< "$mg"
    [ "${k:-0}" -gt 0 ] || { echo "mapcap: FAIL ⑤ mutant 220 not caught: $mg [$(cat "$W/memx" 2> /dev/null)]"; fail=1; }
    echo "  ⑤ mutant 220: $mg [$(cat "$W/memx" 2> /dev/null)]" >> "$W/sum"
    for st in "head 25000 -" "send 8000 222"; do
        read -r md nn mu <<< "$st"
        mg=$(memRun "env SOBER_WORKERS=4 $W/mem" "$md" "$nn")
        read -r _ l _ n _ pr _ _ _ _ _ k _ a _ c _ rc _ sd _ <<< "$mg"
        # head のピークのしきい値 85%: 正しい形は 65.2〜73.3%（単独5回・並走2回）。
        # 80%を越えるようになったら、数えの余白が減ったという意味なので、しきい値を上げずに原因を見る
        pk=$(sed -n 's/^peak \([0-9]*\).*/\1/p' "$W/memx" 2> /dev/null)
        if [ "$md" = head ]; then
            [ "${sd:-0}" -gt 0 ] 2> /dev/null && [ "${pk:-x}" -le $((512 * 1048576 * 85 / 100)) ] 2> /dev/null \
                || { echo "mapcap: FAIL ⑤ head peak: $mg [$(cat "$W/memx" 2> /dev/null)] (want ledger shed > 0 and peak <= 85% of 512 MiB)"; fail=1; }
        fi
        # send: 眠っているハンドラの接続は読まれない受信バッファを実際に持ち、数えたまま全体の上限を埋めるので、閉じた後の新しい GET は断られてよい（待たないこと）
        [ "${k:-1}" = 0 ] && [ "${a:-0}" = 1 ] && probeOk "${pr:-}" && { [ "${c:-}" = 200 ] || { [ "$md" = send ] && [ "${rc:-28}" != 28 ]; }; } && [ "${n:-0}" -gt 0 ] \
            || { echo "mapcap: FAIL ⑤ $md: $mg [$(cat "$W/memx" 2> /dev/null)] (want oom_kill 0, alive 1, probe ok or shed, code 200 or for send a refusal within 3 s, lost > 0)"; fail=1; }
        echo "  ⑤ $md 512 MiB: $mg [$(cat "$W/memx" 2> /dev/null)]" >> "$W/sum"
        [ "$mu" = - ] && continue
        mg=$(memRun "env SOBER_WORKERS=4 $W/mem$mu" "$md" "$nn")
        read -r _ l _ n _ _ _ _ _ _ _ k _ <<< "$mg"
        [ "${k:-0}" -gt 0 ] || { echo "mapcap: FAIL ⑤ mutant $mu not caught: $mg [$(cat "$W/memx" 2> /dev/null)]"; fail=1; }
        echo "  ⑤ mutant $mu: $mg [$(cat "$W/memx" 2> /dev/null)]" >> "$W/sum"
    done
    # cntRun <実行ファイル> → "held N count C real R ratio P"（C・R = 1本あたりの数えと実際のバイト・P = 数え ÷ 実際の百分率。読めなければ P は空）
    cntRun() {
        local cg=$cgP/mapcap-cnt-$$ p h port="" n="" u0 u1 m0 m1
        mkdir "$cg" && echo $((512 * 1048576)) > "$cg/memory.max" || { echo "cgroup-fail"; return; }
        used() { curl -s --max-time 10 "http://127.0.0.1:$port/used" | sed -n 's/^used=//p'; }
        : > "$W/cnt.out"; : > "$W/cnth.out"
        sh -c "echo \$\$ > $cg/cgroup.procs; SOBER_WORKERS=4 exec $1" > "$W/cnt.out" 2>&1 &
        p=$!
        for _ in $(seq 600); do port=$(sed -n 's/^ready //p' "$W/cnt.out"); [ -n "$port" ] && break; sleep 0.1; done
        # 最初の問い合わせで、遅れて作る分（ワーカーの起動など）を済ませてから基準を読む
        used > /dev/null; sleep 0.5; u0=$(used); m0=$(cat "$cg/memory.current")
        mkfifo "$W/cnt.in"
        node --experimental-strip-types --no-warnings scripts/mapcap.ts "$port" headhold 3000 < "$W/cnt.in" > "$W/cnth.out" 2>&1 &
        h=$!
        exec 7> "$W/cnt.in"
        for _ in $(seq 600); do grep -q held "$W/cnth.out" && break; sleep 0.1; done
        n=$(sed -n 's/^held //p' "$W/cnth.out")
        # 張り終えた接続が全部、受けの待ちに入って数えが落ち着くまで読み直す（同じ値が2回続くまで。60 × 0.5 秒はハングの保険）
        u1=$(used); for _ in $(seq 60); do sleep 0.5; local u=$u1; u1=$(used); [ -n "$u1" ] && [ "$u" = "$u1" ] && break; done
        m1=$(cat "$cg/memory.current")
        exec 7>&-; wait $h; rm -f "$W/cnt.in"; kill $p 2> /dev/null; wait $p 2> /dev/null; rmdir "$cg" 2> /dev/null
        if [ "${n:-0}" -gt 0 ] && [ -n "$u0" ] && [ -n "$u1" ] && [ "$m1" -gt "$m0" ]; then
            echo "held $n count $(((u1 - u0) / n)) real $(((m1 - m0) / n)) ratio $(((u1 - u0) * 100 / (m1 - m0)))"
        else
            echo "held ${n:--} count - real - ratio"
        fi
    }
    cg1=$(cntRun "$W/mem"); cg2=$(cntRun "$W/mem223"); r1=${cg1##*ratio}; r1=${r1# }; r2=${cg2##*ratio}; r2=${r2# }
    [[ "$cg1" == "held 3000 "* ]] && [ "${r1:-0}" -ge 100 ] || { echo "mapcap: FAIL ⑤ count: $cg1 (want held 3000 and ratio >= 100: the ledger counts at least what a waiting connection really takes)"; fail=1; }
    [[ "$cg2" == "held 3000 "* ]] && [ -n "$r2" ] && [ "$r2" -lt 100 ] || { echo "mapcap: FAIL ⑤ mutant 223 not caught: $cg2 (want ratio < 100)"; fail=1; }
    echo "  ⑤ count: $cg1 · mutant 223: $cg2" >> "$W/sum"
    # send をepollの経路（SOBER_IO=1）でも: 読みを張らない接続の受信の上界は、Serveの節でなく全体の上限（根）に数えるので、
    # 眠っているハンドラの接続はメモリ制限の内で根の天井に止まる（殺されない・新しい接続は断られる）。ミュータント rcv-noroot（根にも足さない）では、
    # 8,000本 × 受信の上界136 KiB ≈ 1 GiB が512 MiBを越えて殺される
    mg=$(memRun "env SOBER_WORKERS=4 SOBER_IO=1 $W/mem" send 8000)
    read -r _ l _ n _ pr _ _ _ _ _ k _ a _ c _ rc _ <<< "$mg"
    [ "${k:-1}" = 0 ] && [ "${a:-0}" = 1 ] && probeOk "${pr:-}" && [ "${n:-0}" -gt 0 ] \
        || { echo "mapcap: FAIL ⑤ send epoll: $mg [$(cat "$W/memx" 2> /dev/null)] (want oom_kill 0, alive 1, probe ok or shed, lost > 0)"; fail=1; }
    echo "  ⑤ send epoll 512 MiB: $mg [$(cat "$W/memx" 2> /dev/null)]" >> "$W/sum"
    mg=$(memRun "env SOBER_WORKERS=4 SOBER_IO=1 $W/memrnr" send 8000)
    read -r _ l _ n _ _ _ _ _ _ _ k _ <<< "$mg"
    [ "${k:-0}" -gt 0 ] || { echo "mapcap: FAIL ⑤ mutant rcv-noroot (send epoll) not caught: $mg [$(cat "$W/memx" 2> /dev/null)]"; fail=1; }
    echo "  ⑤ mutant rcv-noroot send epoll: $mg [$(cat "$W/memx" 2> /dev/null)]" >> "$W/sum"
    mg=$(memRun "env SOBER_WORKERS=4 $W/mem230" send 8000)
    read -r _ l _ n _ pr _ _ _ _ _ k _ <<< "$mg"
    # 待つ受け入れの誤りは、時間の窓が足りれば攻撃の間の新しい接続が決着しない（timeout）形で、メモリが先に尽きればOOMで殺される形で表に出る（並走の負荷で後者になる）
    [ "${pr:-}" = timeout ] || [ "${k:-0}" -gt 0 ] || { echo "mapcap: FAIL ⑤ mutant 230 not caught: $mg [$(cat "$W/memx" 2> /dev/null)]"; fail=1; }
    echo "  ⑤ mutant 230: $mg [$(cat "$W/memx" 2> /dev/null)]" >> "$W/sum"
    mg=$(memRun "env SOBER_WORKERS=4 $W/mem" nap 8000)
    read -r _ l _ n _ pr _ bk _ sh _ k _ a _ <<< "$mg"
    [ "${k:-1}" = 0 ] && [ "${a:-0}" = 1 ] && probeOk "${pr:-}" && [ "${bk:-never}" != never ] && [ "${bk:-}" != - ] && [ "${sh:-0}" -gt 0 ] 2> /dev/null \
        || { echo "mapcap: FAIL ⑤ nap: $mg [$(cat "$W/memx" 2> /dev/null)] (want oom_kill 0, alive 1, probe ok or shed, back within 30 s, ledger shed > 0)"; fail=1; }
    echo "  ⑤ nap 512 MiB: $mg [$(cat "$W/memx" 2> /dev/null)]" >> "$W/sum"
    # Ledgerの rcvHeld: 天井を埋めない本数（400本）で、読まないハンドラへ送り続ける。受信用のリングが尽きて張りが外れた接続が数えられ（途中 > 0）、
    # ハンドラが終わって閉じた後は0へ戻る（天井を埋める段では、読む接続も張りが外れた時点で断られるので読めない）
    mg=$(memRun "env SOBER_WORKERS=4 $W/mem" nap 400)
    read -r _ l _ n _ pr _ bk _ sh _ k _ a _ c _ _ _ sd _ hm _ he <<< "$mg"
    [ "${k:-1}" = 0 ] && [ "${hm%%/*}" -gt 0 ] 2> /dev/null && [ "${he:-}" = 0/0 ] \
        || { echo "mapcap: FAIL ⑤ held nap: $mg [$(cat "$W/memx" 2> /dev/null)] (want oom_kill 0, rcvHeld > 0 during the attack, 0/0 after)"; fail=1; }
    echo "  ⑤ held nap 400: $mg [$(cat "$W/memx" 2> /dev/null)]" >> "$W/sum"
    # 送りの数えを外したミュータント（231 = 数えない・229 = 累計を足さず1回の送りの長さだけを見る）の判定: 殺された（oom_kill > 0）か、
    # 攻撃の間の /held が読めて送りの側（sndHeld）が0なら捕まえた。読めず殺されてもいない回は、どちらとも決めずにFAILにする。
    # 送りの側が0はミュータントでだけ成り立つ: 正しい形は、送りの累計が WB_MAX（16 KiB）を越えた接続を数える（sndCharge）。この段の応答は
    # 2 MiB 以上で、読まない相手の受信の窓（読まない間は自動調整されない — 既定 128 KiB）より大きいので、送信バッファが空になる点（数えを戻す点）に
    # 着かず、数えは攻撃の間ずっと残る。231 は数えの点を通らず、229 は1回の送りが16 KiB以下（stream の4 KiB・h2c の DATA 16 KiB）では数えない。
    # どちらも溜まりの大きさ（カーネルの送信バッファの自動調整で揺れる）と時間に依らない
    mutCaught() {
        local name=$1 st=$2 mg=$3 k hm
        k=$(sed -n "s/.* oom_kill \\([0-9]*\\) .*/\\1/p" <<< "$mg"); hm=$(sed -n "s/.* held \\([^ ]*\\) end.*/\\1/p" <<< "$mg")
        [ "${k:-0}" -gt 0 ] 2> /dev/null && return 0
        if [ "${hm:--}" = - ] || [ -z "${hm#*/}" ]; then
            echo "mapcap: FAIL ⑤ mutant $name ($st): not killed and /held unreadable during the attack — cannot judge: $mg [$(cat "$W/memx" 2> /dev/null)]"; return 1
        fi
        [ "${hm#*/}" = 0 ] && return 0
        echo "mapcap: FAIL ⑤ mutant $name ($st) not caught: not killed and sndHeld ${hm#*/} > 0 during the attack: $mg [$(cat "$W/memx" 2> /dev/null)]"; return 1
    }
    # 正しい形の送りの段: 攻撃の間の数えが読めて、送りの側 > 0（上の判定の対の側。読む接続は処理中の要求〔GET /watch〕を持ち続けるので、天井が埋まっても切られない）
    sndPos() { [ "${1:--}" != - ] && [ "${1#*/}" -gt 0 ] 2> /dev/null; }
    # 判定の自己検査（ゲートが走るたびに）: 記録した観測の行に、期待の判定が出ること。殺された・殺されないで送りの側0（mapcap.20261215-202310 の
    # 捕まえなかった行と同じ形 — 新しい判定では捕まえる）は捕まえた、殺されないで送りの側 > 0・/held が読めないのは捕まえない（FAIL）
    for ob in "0|live 784 lost 16 probe shed back - ledger - oom_kill 1 alive 0 code 000 rc - shed  held - end " \
              "0|live 400 lost 0 probe ok back - ledger - oom_kill 0 alive 1 code 200 rc 0 shed 0 held 0/0 end 0/0" \
              "1|live 400 lost 0 probe ok back - ledger - oom_kill 0 alive 1 code 200 rc 0 shed 0 held 0/5 end 0/0" \
              "1|live 400 lost 0 probe ok back - ledger - oom_kill 0 alive 1 code 200 rc 0 shed 0 held - end 0/0"; do
        want=${ob%%|*}; got=0
        mutCaught self check "${ob#*|}" > /dev/null || got=1
        [ "$got" = "$want" ] || { echo "mapcap: FAIL ⑤ self-check of the mutant judgement: want $want got $got for: ${ob#*|}"; fail=1; }
    done
    # 送りの数えは、ringの経路とepollの経路（SOBER_IO=1 — ringの無い配備: Dockerの既定のseccomp）で別の点に置くので、両方で見る（io = 空 / epoll）
    for io in "" epoll; do
    for md in big64 big2; do
        ev="SOBER_WORKERS=4${io:+ SOBER_IO=1}"
        mg=$(memRun "env $ev $W/mem" $md 400)
        read -r _ l _ n _ pr _ _ _ _ _ k _ a _ c _ _ _ sd _ hm _ he <<< "$mg"
        [ "${k:-1}" = 0 ] && [ "${a:-0}" = 1 ] && probeOk "${pr:-}" && [ "${c:-}" = 200 ] \
            || { echo "mapcap: FAIL ⑤ $md${io:+ $io}: $mg [$(cat "$W/memx" 2> /dev/null)] (want oom_kill 0, alive 1, probe ok or shed, code 200)"; fail=1; }
        # Ledgerの sndHeld: 途中は送りの溜まった接続が数えられ（> 0）、閉じた後は0へ戻る
        sndPos "${hm:-}" || { echo "mapcap: FAIL ⑤ held $md${io:+ $io}: $mg [$(cat "$W/memx" 2> /dev/null)] (want sndHeld > 0 during the attack)"; fail=1; }
        [ "${he:-}" = 0/0 ] || { echo "mapcap: FAIL ⑤ held $md${io:+ $io}: $mg [$(cat "$W/memx" 2> /dev/null)] (want sndHeld 0/0 after the attack)"; fail=1; }
        echo "  ⑤ $md${io:+ $io} 512 MiB: $mg [$(cat "$W/memx" 2> /dev/null)]" >> "$W/sum"
        # ミュータント231: big2 は上の mutCaught で判定する。big64 は、数えないと溜まりが上限を越えて殺されることの確かめとして、殺されることだけを見る。
        # 1本あたりの溜まりはカーネルの送信バッファの自動調整で揺れるので、本数（1,600）で上限を越える側へ置く
        mg=$(memRun "env $ev $W/mem231" $md $([ $md = big64 ] && echo 1600 || echo 400) until)
        read -r _ l _ n _ _ _ _ _ _ _ k _ <<< "$mg"
        if [ $md = big64 ]; then
            [ "${k:-0}" -gt 0 ] || { echo "mapcap: FAIL ⑤ mutant 231 ($md${io:+ $io}) not killed: $mg [$(cat "$W/memx" 2> /dev/null)]"; fail=1; }
        else
            mutCaught 231 "$md${io:+ $io}" "$mg" || fail=1
        fi
        echo "  ⑤ mutant 231 $md${io:+ $io}: $mg [$(cat "$W/memx" 2> /dev/null)]" >> "$W/sum"
    done
    done
    # 1回の送りが16 KiB以下の形（h2c は proto: Both）。TLS の段は置かない: 64 MiB を読まない相手を1,200本にしても、数えない形（ミュータント229）が
    # 殺されない（cgroup 512 MiB で最大278 MB — 鳴らない段は何も確かめない）
    for io in "" epoll; do
    for md in stream h2c; do
        ev="SOBER_WORKERS=4${io:+ SOBER_IO=1}"
        [ $md = h2c ] && ev="$ev MAPCAP_PROTO=both"
        mg=$(memRun "env $ev $W/mem" $md 400 poll)
        read -r _ l _ n _ pr _ _ _ _ _ k _ a _ c _ _ _ sd _ hm _ he <<< "$mg"
        # 上限での数えが働いたこと: 断った（ledger shed > 0）か、攻撃の間に送りの上界で数えた接続がある（held の送りの側 > 0）。上限が埋まった後の接続は、
        # 断られずに空きを待つこともある（big64・big2 と同じ — どちらになるかは接続が送りを始める順で決まる）ので、shed だけを求めない
        sh2=0; [ "${sd:-0}" -gt 0 ] 2> /dev/null && sh2=1
        [ "${hm:--}" != - ] && [ "${hm#*/}" -gt 0 ] 2> /dev/null && sh2=1
        [ "${k:-1}" = 0 ] && [ "${a:-0}" = 1 ] && probeOk "${pr:-}" && [ "${c:-}" = 200 ] && [ $sh2 = 1 ] \
            || { echo "mapcap: FAIL ⑤ $md${io:+ $io}: $mg [$(cat "$W/memx" 2> /dev/null)] (want oom_kill 0, alive 1, probe ok or shed, code 200, ledger shed > 0 or sndHeld > 0 during the attack)"; fail=1; }
        sndPos "${hm:-}" || { echo "mapcap: FAIL ⑤ held $md${io:+ $io}: $mg [$(cat "$W/memx" 2> /dev/null)] (want sndHeld > 0 during the attack)"; fail=1; }
        [ "${he:-}" = 0/0 ] || { echo "mapcap: FAIL ⑤ held $md${io:+ $io}: $mg [$(cat "$W/memx" 2> /dev/null)] (want sndHeld 0/0 after the attack)"; fail=1; }
        echo "  ⑤ $md${io:+ $io} 512 MiB: $mg [$(cat "$W/memx" 2> /dev/null)]" >> "$W/sum"
        mg=$(memRun "env $ev $W/mem229" $md 400 until)
        mutCaught 229 "$md${io:+ $io}" "$mg" || fail=1
        echo "  ⑤ mutant 229 $md${io:+ $io}: $mg [$(cat "$W/memx" 2> /dev/null)]" >> "$W/sum"
    done
    done
fi
echo "mapcap: $(tr '\n' ' ' < "$W/sum")· mutant 120: ${got:-no output}, fail=$fail"
exit $fail
