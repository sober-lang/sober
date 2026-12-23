# ゲートの小道具（scripts/*.sh が source する — 単体で実行しない）。
#
# 1. 並列の仕事（par_*）: ループの 1 回分を背景で走らせ、同時数を $JOBS（既定 1 = 従来どおり直列）で抑える。
#    各仕事の stdout は番号つきのファイルに受け、par_wait で番号順に吐く（出力の順は直列と同じ）。
#    仕事は自分専用の作業ディレクトリ（par_run が $PAR_W に入れて渡す）だけを使うこと
# 2. 差分スキップ（cache_*）: 入力の内容ハッシュが前回の成功時と同じなら照合を飛ばす。$GATECACHE が空なら何もしない
#    （単体実行の既定は従来どおり毎回照合 — scripts/gates.sh が GATECACHE を立てる）
# 3. 共有ビルド（tool_bin）: $SELFHOST_BIN に gates.sh が 1 回だけビルドした compiler/tools/* があればそれを使い、無ければ自分でビルドする（主の sober = stage2 で —
#    compiler/ は凍結したZigの範囲を越えうる。ブートストラップチェーンの決定 reaudit round 3〜4）
# 4. 起点の木（boot_src）: scripts/boot.commitのコミットのcompiler/ とstd/ を展開した格納場所。compiler/ を入力にするZig ≡ Soberの照合は
#    ここのcompiler/ を入力にする（凍結コーパスと同じ考え方 — 起点はstage1がビルドできるのでZig版が読める。決定2026-09-28）
#    展開した木には scripts/alpha16.ts を掛ける: 局所名 keys の α 改名（決定 16 の導入のため。意味不変 — 決定 2026-09-30、ユーザー確認待ち）

# 5. ゲートの環境（gate_env）: gates.shがexportする既定を、まだ値の無い変数にだけ入れる（LC_ALLだけは、gates.shと同じく上書きする）。W1を前提にするスクリプト（obs・optdiff・elfeq）を
#    単独で呼んでも、gates.sh経由と同じ結果にする。値はgates.shの冒頭とSOBER_VERIFYの行に合わせる。ワーカー数を自分で掛けるスクリプトは呼ばない
# 6. 照合できない条件（cant・need_perf・need_valgrind・need_nofile）: 道具・権限・CPUの機能・CPUの数が足りず照合できないゲートは、明示して外さない限りFAIL。
#    外すのはSOBER_GATES_ALLOW_SKIP（条件の名前を空白区切り。例: "perf cpus"）。外した照合は `SKIP[条件] ゲート: 照合しなかったもの` の行を出し、
#    gates.shの要約はALL PASSではなくPASS with N skippedと、外したゲートと条件の名前を出す。条件の名前の一覧はgateenv.shのCONDS

# ゴールデンの並び（sort・ls・glob）を呼び手のロケールに依らせない（読み込んだスクリプト全部に効く）
export LC_ALL=C.UTF-8
GATELIB_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

# 上限値（線）との比較: ratchet_cmp <線のファイル（ルートからの相対）> <項目> <欄> <実測>。線のファイルの「項目 欄 上限」の行の上限と比べる。
# 実測 ≤ 上限なら0・超えたら1・行が無ければ2。上限は RATCHET_LIM に残す（呼び手が文面に使う）。比べた実測は $GATE_MEAS（gates.sh がゲートごとに渡す）に
# 「ファイル 項目 欄 実測」で1行足す — gatememo の記録に残り、線の値だけが変わったコミットでは再実行せずに記録の実測で判定し直す（scripts/gatememo.ts）。
# 線を読むゲート（scripts/gatedeps.txt の @lines）は、線の上限をこの関数だけで比べる（自分で上限を読んで比べると、再判定に乗らない）
ratchet_cmp() {
    local f=$1 it=$2 c=$3 v=$4
    RATCHET_LIM=$(awk -v k="$it" -v c="$c" '$1 !~ /^#/ && $1 == k && $2 == c { print $3; exit }' "$GATELIB_ROOT/$f")
    [ -n "${GATE_MEAS:-}" ] && echo "$f $it $c $v" >> "$GATE_MEAS"
    [ -n "$RATCHET_LIM" ] || return 2
    # 3 = 実測が線の半分より小さい・線が 2 を越える行だけ（0〜2 の数えの行は半分の比べに意味が無い）（線が古いだけでなく、測る物を取り違えた見込み — 12-21 の golden/astjson maxfile は表のファイルを測り、線が1か月何も守っていなかった）。
    # 赤の文はここで出す。呼び手は赤として数える
    if awk -v a="$v" -v b="$RATCHET_LIM" 'BEGIN { exit !(b + 0 > 2 && a * 2 < b + 0) }'; then
        echo "FAIL: ratchet — $f $it $c = $v は線 $RATCHET_LIM の半分より小さい（測る物を取り違えていないか。線が古いだけなら scripts/ratchet.ts retake --tighten）"
        return 3
    fi
    awk -v a="$v" -v b="$RATCHET_LIM" 'BEGIN { exit !(a > b) }' && return 1
    return 0
}
# 線との比較のほかの検査が全部通ったときに呼ぶ（本体の緑の印）。gates.sh は、線だけが赤のゲートの実測もこの印があるときだけ記録に残す
meas_body_ok() { [ -n "${GATE_MEAS:-}" ] && echo "#body-ok" >> "$GATE_MEAS"; return 0; }

# 照合できない条件 $2の扱いを決める（$1 = ゲート名・$3 = 照合しなかったもの〔英語の短い句〕）。SOBER_GATES_ALLOW_SKIPに $2があれば
# SKIPの行を出して0（呼び手はその照合を飛ばす）。無ければFAILの行を出して1（呼び手はFAILにする）
cant() {
    case " ${SOBER_GATES_ALLOW_SKIP:-} " in
        *" $2 "*) echo "SKIP[$2] $1: $3"; return 0 ;;
    esac
    echo "$1: FAIL: $2 is not available, so $3 cannot be checked (set SOBER_GATES_ALLOW_SKIP=$2 to skip it explicitly)"
    return 1
}

# IPv6のループバック（::1）が使えるか。0 = 使える・1 = 外した（SKIPの行を出した）・2 = 使えない（FAILの行を出した）
need_ipv6() { # $1 = ゲート名・$2 = 照合しなかったもの
    if [ -r /proc/net/if_inet6 ] && grep -q '^00000000000000000000000000000001 ' /proc/net/if_inet6; then
        return 0
    fi
    cant "$1" ipv6 "$2" && return 1
    return 2
}

# perfを探してPERFに入れる（PERF → PATH → /nix/store）。0 = 使える・1 = 外した（SKIPの行を出した）・2 = 使えない（FAILの行を出した）
need_perf() { # $1 = ゲート名・$2 = 照合しなかったもの（省略時the instruction ratchets）
    PERF=${PERF:-$(command -v perf || ls -d /nix/store/*-perf-linux-*/bin/perf 2> /dev/null | sort -V | tail -n 1)}
    if [ -n "$PERF" ] && "$PERF" stat -x, -e instructions:u -o /dev/null -- true > /dev/null 2>&1; then
        return 0
    fi
    cant "$1" perf "${2:-the instruction ratchets}" && return 1
    return 2
}

# valgrindを探してVGに入れる（VALGRIND → PATH → /nix/store）。戻り値はneed_perfと同じ
need_valgrind() { # $1 = ゲート名・$2 = 照合しなかったもの
    VG=${VALGRIND:-$(command -v valgrind || ls -d /nix/store/*-valgrind-[0-9]*/bin/valgrind 2> /dev/null | sort -V | tail -n 1)}
    if [ -n "$VG" ] && "$VG" --version > /dev/null 2>&1; then
        return 0
    fi
    cant "$1" valgrind "${2:-the instruction ratchets}" && return 1
    return 2
}

# 開けるfdの数（RLIMIT_NOFILE）のsoftの値を、$2以上にする（hardの範囲で上げる）。戻り値はneed_perfと同じ（条件の名前はnofile）。
# 足りないと、io_uringの固定ファイルの表（4096枠）の登録が失敗して表を使わない経路に落ち、多数の接続を張る題材はdialが失敗する。どちらも黙って結果が変わる
pinn() { # $1 = CPUの数。peak RSS を測るコマンドの前置き（taskset -c <許されたCPUの最初のn個>）。カーネルのRSSの計数はCPUごとに差分を持ち、
    # peak（ru_maxrss）はその近似の読みで記録される — CPUの間を移ると、触ったCPUの数に比例して数 MB 低めに揺れる。1つのCPUに縛れば、
    # 同じ仕事の peak は毎回同じ値になる（W1）。n個に縛れば、揺れは n個の分（1つあたり 256 KB）までに収まる
    echo "taskset -c $(taskset -pc $$ | sed 's/.*: //' | tr ',' '\n' | awk -F- '{ if (NF == 2) for (i = $1; i <= $2; i++) print i; else print $1 }' | head -n "$1" | paste -sd,)"
}
pin1() { pinn 1; }
need_nofile() { # $1 = ゲート名・$2 = 要る数
    local cur hard
    cur=$(ulimit -Sn); hard=$(ulimit -Hn)
    [ "$cur" = unlimited ] && return 0
    [ "$cur" -ge "$2" ] && return 0
    if [ "$hard" = unlimited ] || [ "$hard" -ge "$2" ]; then
        ulimit -Sn "$2" && return 0
    fi
    cant "$1" nofile "the gate (RLIMIT_NOFILE soft=$cur hard=$hard < $2)" && return 1
    return 2
}

# 木の鍵（gates.sh の始め）: $1 = 鍵のディレクトリ・$2 = 持ち主の行に書く引数。取れれば0。生きている gates.sh が持っていれば、理由を出して2。
# 持ち主が死んでいる（pid が無いか gates.sh でない）鍵は取り直す。鍵を外すのは呼び手（gates.sh の EXIT の trap）
tree_lock() {
    local d=$1 owner opid
    if ! mkdir "$d" 2> /dev/null; then
        owner=$(cat "$d/owner" 2> /dev/null)
        opid=${owner%% *}
        if [ -n "$opid" ] && [ -d "/proc/$opid" ] && grep -qa 'gates\.sh' "/proc/$opid/cmdline" 2> /dev/null; then
            echo "gates: 止めた — この木で別の gates.sh が走っている（pid・始めた時刻・引数: $owner）"
            echo "  理由: ログ（scripts/.gatecache/logs）と記録の印と道具の置き場を木の中で共有するので、並べると後から始めた実行が先の実行のログを消し、先の実行のゲートが理由の行なしで落ちる"
            echo "  次にすること: 先の実行が終わってから回すか、別の作業木で回す"
            return 2
        fi
        rm -rf "$d"
        mkdir "$d" || { echo "gates: 止めた — 木の鍵（$d）を取れない"; return 2; }
    fi
    echo "$$ $(date +%H:%M:%S) $2" > "$d/owner"
}

gate_env() {
    export LC_ALL=C.UTF-8
    export SOBER_HASH_SEED=${SOBER_HASH_SEED:-0}
    export SOBER_DATE_SEC=${SOBER_DATE_SEC:-784111777}
    export SOBER_WORKERS=${SOBER_WORKERS:-1}
    export SOBER_BUILD_CACHE=${SOBER_BUILD_CACHE:-0}
    export SOBER_CHECK_CACHE=${SOBER_CHECK_CACHE:-0}
    export SOBER_CHECK_REPLAY=${SOBER_CHECK_REPLAY:-0}
    export SOBER_LOWER_SPLIT=${SOBER_LOWER_SPLIT:-1}
    export SOBER_VERIFY=${SOBER_VERIFY:-each}
}

# ── 並列 ──

par_init() { # $1 = 作業の親ディレクトリ
    PAR_DIR=$1/par
    mkdir -p "$PAR_DIR"
    PAR_N=0
    PAR_MAX=${JOBS:-1}
}

par_run() { # 残り = 実行するコマンド（関数でよい）。$PAR_W に専用の作業ディレクトリ
    while [ "$(jobs -rp | wc -l)" -ge "$PAR_MAX" ]; do wait -n || true; done
    PAR_N=$((PAR_N + 1))
    local k
    k=$(printf '%06d' "$PAR_N")
    mkdir -p "$PAR_DIR/w$k"
    # 仕事が途中で落ちた（set -e 等）ら、結果の行が無いまま終わるので fail を足す
    ( PAR_W=$PAR_DIR/w$k; "$@" || { echo "FAIL: job exited $?: $*"; echo "@@ fail"; } ) > "$PAR_DIR/o$k" 2>&1 &
}

par_wait() { # 全部待って、出力を番号順に吐く（出力のファイルは消す — 次の par_run の組に備える）
    wait || true
    local f
    for f in "$PAR_DIR"/o*; do
        [ -e "$f" ] || continue
        cat "$f"
        rm -f "$f"
    done
    rm -rf "$PAR_DIR"/w*
}

# par_count TAG ファイル: 仕事が吐いた「@@ TAG」行の数（集計用 — 各仕事は結果を @@ ok / @@ rej / @@ fail 等の 1 行で吐く）
par_count() {
    grep -c "^@@ $1\$" "$2" || true
}

# ── 差分スキップ ──

cache_key() { # 引数 = 入力のファイル / ディレクトリ。内容ハッシュ（パスと中身）
    find "$@" -type f -not -path '*/.gatecache/*' 2> /dev/null | LC_ALL=C sort | xargs -d '\n' sha256sum | sha256sum | cut -d' ' -f1
}

# rel_key: cache_key と同じ。ただし木の中のパスは木のルートからの相対で数える — 中身が同じなら worktree が違っても同じ値（木の外のパスは絶対のまま）
rel_key() {
    local a args=()
    for a in "$@"; do case "$a" in "$GATELIB_ROOT"/*) args+=("${a#"$GATELIB_ROOT"/}") ;; *) args+=("$a") ;; esac; done
    (cd "$GATELIB_ROOT" && cache_key "${args[@]}")
}

# 道具の鍵（gatememo の鍵の #tools の成分 — GATEMEMO_TKEY）: 道具は主のsober（stage2 + stage1の正規バックエンド）でビルドするので、その2つと源で決める。
# gates.sh と releaseok.sh（合成）が同じ式で鍵を作るために1か所に置く
gates_tkey() {
    echo "$(rel_key "$GATELIB_ROOT/src/stage1/zig-out/bin/sober" "$GATELIB_ROOT/out/stage2/sober2" src/compiler src/std) o1=${SOBER_O1:-}"
}

cache_hit() { # $1 = ゲート名、残り = 入力。一致なら 0（呼び手は SKIP を出して抜ける）。キーは $CACHE_KEY に残す
    [ -n "${GATECACHE:-}" ] || return 1
    local name=$1
    shift
    CACHE_KEY=$(cache_key "$@")
    CACHE_FILE=$GATECACHE/$name.key
    [ -f "$CACHE_FILE" ] && [ "$(cat "$CACHE_FILE")" = "$CACHE_KEY" ]
}

cache_store() { # 成功時に呼ぶ（cache_hit の後）
    [ -n "${GATECACHE:-}" ] && [ -n "${CACHE_KEY:-}" ] || return 0
    mkdir -p "$GATECACHE"
    echo "$CACHE_KEY" > "$CACHE_FILE"
}

# ── 共有ビルド ──

tool_bin() { # $1 = tool名（src/compiler/tools/<name>）、$2 = 格納場所。主のsober（bin/sober = stage2 + 正規バックエンド）でビルド（$SELFHOST_BINにあればそれをコピーする）
    if [ -n "${SELFHOST_BIN:-}" ] && [ -x "$SELFHOST_BIN/$1" ]; then
        cp "$SELFHOST_BIN/$1" "$2"
        return 0
    fi
    (cd "$GATELIB_ROOT/src/compiler" && "$GATELIB_ROOT/bin/sober" build "tools/$1/main.sober" -o "$2")
}

slot_eq() { # $1 = Zig 版（使い回し前）、$2 = Sober 版の IR / .ll。スロットの宣言と番号を除いて一致なら 0（S-1 — lower のスロットの使い回し。
    # Zig ≡ Sober のバイト照合はスロットの分だけずれる設計 — 照合の中身は scripts/slotmap.ts の冒頭）
    node "$GATELIB_ROOT/scripts/slotmap.ts" "$1" "$2"
}

boot_commit() { grep -v '^#' "$GATELIB_ROOT/bootstrap/chain.txt" | awk 'NF { print $1; exit }'; }   # ブートストラップチェーンの1ステージ目（bootstrap/<ステージ> — 公開準備便 ①）

boot_src() { # 起点のコミットの木（<格納場所>/compiler・<格納場所>/std）を展開して格納場所を出す。起点ごとに1回だけ展開（並行に呼ばれても壊れない — 展開してからmv）
    local c d t
    c=$(boot_commit)
    d=$GATELIB_ROOT/out/stage2/boot/src-$c-a16
    if [ ! -d "$d" ]; then
        mkdir -p "$GATELIB_ROOT/out/stage2/boot"
        t=$(mktemp -d "$GATELIB_ROOT/out/stage2/boot/.src.XXXXXX")
        cp -r "$GATELIB_ROOT/bootstrap/$c/compiler" "$GATELIB_ROOT/bootstrap/$c/std" "$t/" || { rm -rf "$t"; echo "boot_src: bootstrap/$c not found" >&2; return 1; }
        # 局所名 keys の α 改名（決定 16 の導入のため — 起点は keys が組み込みになる前の木。意味は不変・Zig と Sober に同じ改名済みの入力を渡す）
        node --experimental-strip-types "$GATELIB_ROOT/scripts/alpha16.ts" "$t" > /dev/null || { rm -rf "$t"; echo "boot_src: alpha16 failed" >&2; return 1; }
        mv -T "$t" "$d" 2> /dev/null || rm -rf "$t"
    fi
    echo "$d"
}

# ── Lean のバッチ（sober-check --batch — 1 行 1 入力の NDJSON、出力も 1 行ずつ）──
# 1 件ずつ sober-check を起動する代わりに、入力を集めて $JOBS 本のバッチに分けて流す。出力の各行は 1 件ずつの実行の stdout と
# バイト一致する（scripts/leanbatch.sh が回帰検査）。入力の改行は空白へ（JSON では同じ値・parse error の位置もずれない）

lean_key() { # 入力ファイルのパス → 出力の格納場所のキー
    printf '%s' "$1" | sha1sum | cut -c1-16
}

# LEAN_BIG（バイト — 既定 64 MiB）を超える入力は Lean の sober-check が 1 本で数 GB を食う（338 MB の入力で 7 GB — Json の木とコアの項）。
# 大物どうしが別のチャンクで同時に走ると山が足し算になる（memguard の kill の常連だった）ので、大物は専用のチャンク 1 本に集めて直列に流す
lean_big() { # $1 = 入力ファイル。LEAN_BIG を超えれば 0
    [ "$(stat -c %s "$1")" -gt "${LEAN_BIG:-67108864}" ]
}

# 所要の記録と比べられない回の印: ゲートがログに「cost-note: <理由>」の行を出すと、gates.sh はその回の命令数を記録と比べず、記録も上書きしない
# （覚えが外れて仕事が増えた回の値を記録にすると、次の回の増えが隠れる）。値 = 理由（行が無ければ空）
cost_note() { # $1 = ゲートのログ
    sed -n '/^cost-note: /{s///p;q}' "$1" 2> /dev/null
}

# 所要の警告が比べる値: ゲートの命令数の履歴（カンマ区切り・新しい物が後ろ）の、2番目に大きい値（1つならその値・空なら空）。
# 最後の値と比べると、待ちの空回りで2つの大きさを行き来するゲート（h2spec・stopcheck）が、小さい回の次に必ず鳴る。最大でなく2番目なのは、1回だけの増えが次からの増えを隠さないため
inst_ref() { # $1 = 履歴
    tr ',' '\n' <<< "$1" | grep -E '^[0-9]+$' | sort -rn | head -2 | tail -1
}

lean_batch() { # $1 = 入力ファイルの一覧（1行1パス）、$2 = 出力の格納場所。各入力の判定を $2/<lean_key>.outへ（1件ずつのstdoutと同じ形）。
    # LEAN_MODE（既定 --batch）でバッチのモードを替える（--shape-batch = 形の検査）
    local list=$1 out=$2 k=${JOBS:-1} c f chk=${SOBER_CHECK:-$GATELIB_ROOT/lean/.lake/build/bin/sober-check}
    mkdir -p "$out/.chunk"
    # 判定の覚え（LEAN_MEMO_DIR があるときだけ — 呼ぶゲートが渡す）: 鍵 = バッチのモード + sober-check の像のハッシュ + 入力の中身のハッシュ。
    # 判定は入力と検査器だけで決まるので、同じ鍵の判定は前に実際に回した結果を使う。覚えに書くのは、この回で実際に sober-check に通した判定だけ
    # （覚えから写した判定は書き戻さない — 誰も回していない結果が連鎖しない）。元の回は <鍵>.src（LEAN_MEMO_SRC — 先端と時刻）。数は $out/.memo.stat
    local mk=() mhit=0 mrun=0
    if [ -n "${LEAN_MEMO_DIR:-}" ]; then
        mkdir -p "$LEAN_MEMO_DIR"
        local ch key
        ch=$(sha256sum < "$chk" | cut -c1-16)
        : > "$out/.chunk/miss.list"
        while IFS= read -r f; do
            key=$(printf '%s %s ' "${LEAN_MODE:---batch}" "$ch" | cat - "$f" | sha256sum | cut -c1-32)
            if [ -f "$LEAN_MEMO_DIR/$key" ]; then cp "$LEAN_MEMO_DIR/$key" "$out/$(lean_key "$f").out"; mhit=$((mhit + 1))
            else echo "$f" >> "$out/.chunk/miss.list"; mk+=("$key"); mrun=$((mrun + 1)); fi
        done < "$list"
        list=$out/.chunk/miss.list
    fi
    : > "$out/.chunk/big.list"
    : > "$out/.chunk/small.list"
    while IFS= read -r f; do
        if lean_big "$f"; then echo "$f" >> "$out/.chunk/big.list"; else echo "$f" >> "$out/.chunk/small.list"; fi
    done < "$list"
    local n
    n=$(wc -l < "$out/.chunk/small.list")
    [ "$k" -le "$n" ] || k=$n
    [ "$k" -ge 1 ] || k=0
    local chunks=()
    for c in $(seq 0 $((k - 1))); do
        awk -v k="$k" -v c="$c" 'NR % k == c' "$out/.chunk/small.list" > "$out/.chunk/$c.list"
        chunks+=("$c")
    done
    if [ -s "$out/.chunk/big.list" ]; then
        mv "$out/.chunk/big.list" "$out/.chunk/big0.list"
        chunks+=(big0)
    fi
    for c in "${chunks[@]}"; do
        (
            while IFS= read -r f; do tr '\n' ' ' < "$f"; echo; done < "$out/.chunk/$c.list" | "$chk" "${LEAN_MODE:---batch}" > "$out/.chunk/$c.res"
        ) &
    done
    wait
    for c in "${chunks[@]}"; do
        paste -d '\n' "$out/.chunk/$c.list" "$out/.chunk/$c.res" | while IFS= read -r f && IFS= read -r r; do
            printf '%s\n' "$r" > "$out/$(lean_key "$f").out"
        done
    done
    if [ -n "${LEAN_MEMO_DIR:-}" ]; then
        local i=0
        while IFS= read -r f; do
            if [ -f "$out/$(lean_key "$f").out" ]; then
                cp "$out/$(lean_key "$f").out" "$LEAN_MEMO_DIR/${mk[$i]}.tmp.$" && mv -f "$LEAN_MEMO_DIR/${mk[$i]}.tmp.$" "$LEAN_MEMO_DIR/${mk[$i]}"
                echo "${LEAN_MEMO_SRC:-?} $(date +%F_%T)" > "$LEAN_MEMO_DIR/${mk[$i]}.src"
            fi
            i=$((i + 1))
        done < "$list"
        echo "hit $mhit run $mrun" > "$out/.memo.stat"
    fi
    rm -rf "$out/.chunk"
}

lean_result() { # $1 = 入力ファイル、$2 = lean_batchの格納場所（空なら1件ずつ起動 — 単体実行の従来経路）。判定をstdoutへ
    if [ -n "${2:-}" ] && [ -f "$2/$(lean_key "$1").out" ]; then
        cat "$2/$(lean_key "$1").out"
    else
        "${SOBER_CHECK:-$GATELIB_ROOT/lean/.lake/build/bin/sober-check}" < "$1" || true
    fi
}

lean_stub() { # $1 = 格納場所。`sober check` に渡すSOBER_CHECKの差し替え: Zigが検査器へ渡すJSONを $LEANCAPへコピーし、仮の判定を返す
    printf '#!/usr/bin/env bash\ncat > "$LEANCAP"\necho "{\\"pending\\":true}"\n' > "$1/lean-stub"
    chmod +x "$1/lean-stub"
    echo "$1/lean-stub"
}

# ── 主役交代（R39）: 主の sober と stage1 ──
# $SOBER  = 主のsober（bin/sober — stage2 のフロントエンド〜lower ＋ 凍結した Zig の正規バックエンド）。「コンパイラとして使う」側とゴールデンの生成元
# $STAGE1 = 凍結した Zig 版（src/stage1/zig-out/bin/sober）。「Zig を正として Sober と比べる」側（凍結コーパスの差分）と Zig にしか無い機能の側
# 既定は各スクリプトが `SOBER=${SOBER:-$ROOT/bin/sober}` / `STAGE1=${STAGE1:-$ROOT/src/stage1/zig-out/bin/sober}` で立てる

stage2_key() { # stage2を新しくして（古ければ作り直す）、その入力ハッシュのファイルのパスを出す（ゴールデンの差分スキップの鍵に混ぜる）
    "$GATELIB_ROOT/scripts/stage2.sh" --quiet >&2 || return 1
    echo "$GATELIB_ROOT/out/stage2/.key"
}

# ── テキストのゴールデン（irtext・lltext・corejson — docs/golden.md）: 表は testdata/<ゲート>/、全文は out/gold/<ir|ll|core>/（gitの外） ──
# 表 = scripts/goldtab.ts（題材ごとに関数の名前・ハッシュ・行数・バイト数。1行目は全文のハッシュ）。全文を入力に読むゲート（llcheck・leanbatchなど）は
# `scripts/<ゲート>.sh --gen` で全文を最新にしてから gold_rlock を取って out/gold/<種類>/ を読む。全文の鍵が合っていれば作り直さない

gold_key() { # $1 = 生成のスクリプト。全文の鍵 = stage2・bin/sober・スクリプト・入力の木（ゴールデンの表を除く）・出力に効く環境
    local s2
    s2=$(stage2_key) || return 1
    {
        cat "$s2"
        sha256sum "$GATELIB_ROOT/bin/sober" "$1" | cut -d' ' -f1
        (cd "$GATELIB_ROOT" && find examples testdata src/std -type f -not -path 'testdata/irtext/*' -not -path 'testdata/lltext/*' \
            -not -path 'testdata/corejson/*' -not -path 'testdata/astjson/*' | LC_ALL=C sort | xargs -d '\n' sha256sum)
        # どちらの値も無い環境（ゲートの外から直に呼んだとき）でも鍵を計算する。grep の「一致なし」で pipefail が関数を落とさないように
        { env | grep -E '^SOBER_(DATE_SEC|HASH_SEED)=' || true; } | LC_ALL=C sort
    } | sha256sum | cut -d' ' -f1
}

gold_snap() { # $1 = ir / ll / core → 標準出力に、out/gold/<種類>/ の全文のハードリンクを並べたdir（同じファイルシステム — out/gold の下）。
    # 共有ロックは並べる間だけ持つ。gold_publish はdirの付け替え（mv）で置き換え、ファイルを書き換えないので、並べたリンクの中身は後の置き換えで変わらない。
    # 全文を長く読むゲートは、これで鍵を早く外す（共有ロックを持ったまま長く走ると、書き出し〔排他〕が待ち続ける — F-goldlock1）。dirを消すのは呼び手
    local d
    mkdir -p "$GATELIB_ROOT/out/gold"
    d=$(mktemp -d "$GATELIB_ROOT/out/gold/.snap-$1.XXXXXX") || return 1
    ( flock -s 8 && cp -l "$GATELIB_ROOT/out/gold/$1/"* "$d/" ) 8> "$GATELIB_ROOT/out/gold/.$1.lock" || { rm -rf "$d"; return 1; }
    echo "$d"
}

gold_rlock() { # $1 = ir / ll / core。全文を読む間、置き換えを待たせる（fd 8 の共有ロック — 呼び手のプロセスが終われば外れる）
    mkdir -p "$GATELIB_ROOT/out/gold"
    exec 8> "$GATELIB_ROOT/out/gold/.$1.lock"
    flock -s 8
}

gold_publish() { # $1 = ir / ll / core、$2 = 生成した全文のdir（out/gold の下）、$3 = 鍵。原子的に置き換える
    local d=$GATELIB_ROOT/out/gold/$1
    echo "$3" > "$2/.key"
    (
        flock 9
        rm -rf "$d.old"
        [ -e "$d" ] && mv "$d" "$d.old"
        mv "$2" "$d"
        rm -rf "$d.old"
    ) 9> "$GATELIB_ROOT/out/gold/.$1.lock"
}

# gold_text_main <ir|ll|core> <ゲートの名前> <スクリプト> [--regen|--list|--gen]: irtext.sh・lltext.sh・corejson.sh の本体
#   引数なし = 全題材を2回生成して決定性を確かめ、全文を out/gold/ に置き、表を testdata/<ゲート> と比べる
#   --regen = 同じく生成して、表を testdata/<ゲート> に書く・--gen = 全文が古ければ作り直すだけ（読み手のゲートが呼ぶ）
# 呼び手が定義する関数: gold_emit <entry> <出力> = 1題材の全文を書く（必須）。gold_job_check <entry> <全文> = 題材ごとの追加の検査（FAIL: の行を出す）・
# gold_post <全文のdir> = 全題材の後の追加の検査（失敗で非0）。後の2つは無くてよく、--gen では呼ばない
gold_text_main() {
    local kind=$1 gate=$2 self=$3 mode=${4:-}
    local GOLDEN=testdata/$gate ext=$1
    [ "$kind" = core ] && ext=json
    gold_entries() {
        ls examples/*.sober
        for d in testdata/*/app; do echo "$d"; done
        ls testdata/pool/*.sober
    }
    if [ "$mode" = --list ]; then
        gold_entries
        return 0
    fi
    [ -x "$SOBER" ] || { echo "error: $SOBER not found"; return 1; }
    if [ -z "$mode" ] && cache_hit "$gate" "$SOBER" "$(stage2_key)" "$self" examples testdata src/std; then
        echo "SKIP: inputs unchanged since the last pass (scripts/.gatecache/$gate.key)"
        return 0
    fi
    local key full tmp lk
    key=$(gold_key "$self") || return 1
    mkdir -p "$GATELIB_ROOT/out/gold"
    if [ "$mode" = --gen ]; then
        # 生成の間は排他（並んで呼ばれても1回だけ作る）。取った後にもう一度鍵を見る
        exec 7> "$GATELIB_ROOT/out/gold/.$kind.gen"
        flock 7
        if [ -f "$GATELIB_ROOT/out/gold/$kind/.key" ] && [ "$(cat "$GATELIB_ROOT/out/gold/$kind/.key")" = "$key" ]; then
            exec 7>&-
            return 0
        fi
    fi
    full=$(mktemp -d "$GATELIB_ROOT/out/gold/.$kind.XXXXXX")
    tmp=$(mktemp -d)
    # shellcheck disable=SC2064
    trap "rm -rf '$tmp' '$full'" EXIT
    : > "$full/EXCLUDED.txt"
    local fail=0 n
    JOBS=${JOBS:-$(nproc)}
    par_init "$tmp"
    gold_job() { # $1 = entry
        local e=$1 k
        k=$(echo "$e" | tr '/' '_')
        k=${k%.sober}
        if ! gold_emit "$e" "$full/$k.$ext" 2> "$PAR_W/err"; then
            rm -f "$full/$k.$ext"
            echo "@@ excl $e: $(head -n 1 "$PAR_W/err")"
            return 0
        fi
        if [ "$mode" != --gen ]; then
            gold_emit "$e" "$PAR_W/again"
            cmp -s "$full/$k.$ext" "$PAR_W/again" || echo "FAIL: $e: output is not deterministic"
            if declare -F gold_job_check > /dev/null; then gold_job_check "$e" "$full/$k.$ext"; fi
        fi
        echo "@@ ok"
    }
    # testdata/golden_skip.txtのentryはゴールデンを作らない（--listは絞らない — 他のゲートが全entryを読む）
    while IFS= read -r e; do par_run gold_job "$e"; done < <(gold_entries | grep -vxF -f <(grep -v "^#" testdata/golden_skip.txt))
    par_wait > "$tmp/res"
    grep '^@@ excl ' "$tmp/res" | sed 's/^@@ excl //' > "$full/EXCLUDED.txt" || true
    if grep '^FAIL' "$tmp/res"; then fail=1; fi
    n=$(grep -c '^@@ ok' "$tmp/res" || true)
    # 除外の理由の列はゴールデンの文面を保つ（生成元の診断文 — excluded_keep）
    excluded_keep "$full/EXCLUDED.txt" "$GOLDEN/EXCLUDED.txt" ": "
    mkdir -p "$tmp/tab"
    # 表は題材を分けて並列に作る（コアJSONは1プロセスで約90秒）
    (cd "$full" && ls | grep "\.$ext\$") | xargs -r -n 40 -P "$JOBS" node "$GATELIB_ROOT/scripts/goldtab.ts" tab "$kind" "$full" "$tmp/tab" > /dev/null || fail=1
    cp "$full/EXCLUDED.txt" "$tmp/tab/"
    if [ "$mode" != --gen ] && declare -F gold_post > /dev/null; then gold_post "$full" || fail=1; fi
    [ "$fail" = 0 ] || return 1
    gold_publish "$kind" "$full" "$key"
    if [ "$mode" = --gen ]; then
        exec 7>&-
        return 0
    fi
    if [ "$mode" = --regen ]; then
        rm -rf "$GOLDEN"
        mkdir -p "$GOLDEN"
        cp -r "$tmp/tab/." "$GOLDEN/"
        echo "regenerated $GOLDEN ($n entries, $(wc -l < "$GOLDEN/EXCLUDED.txt") excluded; full text in out/gold/$kind)"
        return 0
    fi
    [ -d "$GOLDEN" ] || { echo "error: $GOLDEN not found (--regen)"; return 1; }
    if ! diff -r "$GOLDEN" "$tmp/tab" > "$tmp/diff"; then
        echo "FAIL: $kind text differs from $GOLDEN（表の差の題材 $(grep -c '^diff -r\|^Only in' "$tmp/diff")）"
        echo "  (生成元のどこかが変わった。意図した変更なら --regen。変わった関数の全文の差分 = scripts/golddiff.sh HEAD $kind <題材>)"
        head -n 40 "$tmp/diff"
        return 1
    fi
    [ -z "$mode" ] && cache_store
    echo "OK: $n entries match $GOLDEN (deterministic, $(wc -l < "$GOLDEN/EXCLUDED.txt") excluded)"
}

frozen_list() { # $1 = scripts/frozen/<name>.list の name。コメントと空行を除き、消えたパスの行を飛ばして出す（飛ばした数は stderr へ）。
    # compiler/ の行は起点の木（boot_src）の中の絶対パスに読み替える — compiler/ は凍結後の言語で書かれうるので、凍結の入力は起点の中身
    local f=$GATELIB_ROOT/scripts/frozen/$1.list p gone=0 bs=""
    while IFS= read -r p; do
        case "$p" in '#'*|'') continue ;; esac
        case "$p" in compiler/*) [ -n "$bs" ] || bs=$(boot_src); p=$bs/$p ;; esac
        if [ -e "$GATELIB_ROOT/$p" ] || [ -e "$p" ]; then echo "$p"; else gone=$((gone + 1)); fi
    done < "$f"
    [ "$gone" = 0 ] || echo "frozen/$1.list: $gone entries no longer exist (skipped)" >&2
}

frozen_lower() { # $1 = frozen_list の name。lower 側のゲート用: scripts/frozen/lower-retired.list の entry を除いて出す（退役の理由はリストのコメント）
    local r=$GATELIB_ROOT/scripts/frozen/lower-retired.list
    frozen_list "$1" | grep -vxF -f <(grep -v '^#' "$r" | grep -v '^$')
}

check_retired() { # $1 = entry。scripts/frozen/check-retired.list に載っていれば 0（check 側の Zig ≡ Sober の照合を飛ばす）
    grep -qxF "$1" "$GATELIB_ROOT/scripts/frozen/check-retired.list"
}

tool_retired() { # $1 = tool 名。scripts/frozen/lower-retired.list に compiler/tools/<名前> があれば 0（lower 側の道具の自己適用の照合を飛ばす）
    grep -qxF "compiler/tools/$1" "$GATELIB_ROOT/scripts/frozen/lower-retired.list"
}

beyond_stage1() { # $1 = IRテキスト。stage1（凍結したZig）のIRの語彙を越えるop（floatの段階2026-10-04 — fadd… / feq… / fsqrt / fofint / ftoint）を
    # 含めば 0。その entry の stage1 との照合（elfeq / passes / errtrace）を飛ばす — 凍結以来はじめて IR テキストの語彙が増えた。新しい語彙の entry は
    # obs・optdiff・Sober生成のゴールデン（irtext / lltext）・Goの比較用の実装が見る（「Zig ≡ Soberの差分は凍結コーパスだけで見る」の規約どおり）
    # 段階6 P3a-2aで2度目の拡張: taskの罠（`= trap ` と `unwind` — compiler/lower/trap.sober）
    # 段階6 P3b-1で3度目: taskの切替（`tswitch` / `tstart` — compiler/lower/task.sober）
    # 段階6 P4-3 / P4-4で4度目: %fsの番地・不可分の命令・スレッドの生成（`wkaddr` / `atomic.*` / `fence` / `pause` / `clone`）— 段階6 P6-1で
    # 5度目（ハッシュタスク2026-10-09）: 積の上位 `mulhi`（mapのハッシュmum — string鍵のmapを使うentryは全部この語彙の外になる）
    # compiler/ 自身が std/task を使い始めて、コンパイラ自身の IR がこの語彙を越えた（stages の cross・errtrace の自己適用が踏んだ）
    # 6度目（TLSタスク796）: AES-GCMのチャンク（`aes.cpu` / `aes.key` / `aes.ctr` / `aes.ghash` — compiler/lower/aes.sober）
    # 7度目（RSAの続き — report-864）: 多倍長のチャンク（`mm.cpu` / `mm.mul` — compiler/lower/mulx.sober）
    # 8度目（deflate v2）: 狭いワードの読み書き（`load16` / `store16` / `load32` / `store32` — pool.ScratchのLoadRaw16等）
    # 9度目（ログのフェーズ①）: vDSOの呼び出し `vcall`（print.Logの時刻 — std/taskを使わないプログラムにも現れる）
    grep -qE '= (fadd|fsub|fmul|fdiv|fsqrt|fofint|ftoint|feq|fne|flt|fle|fgt|fge|trap|wkaddr|atomic\.[a-z]+|clone|mulhi|aes\.[a-z]+|mm\.[a-z]+|load16|load32) |= vcall\(|^ *(unwind|tswitch |tstart |fence|pause|fsaddr |atomic\.|clone |store16 |store32 )' "$1"
}

neg_beyond_stage1() { # $1 = 負例のentry（testdata/loader_neg/<名前>/app）。その負例の格納場所にマークbeyond_stage1（中身 = 理由）があれば0 —
    # stage1（凍結した Zig）が持たない拒否の規則（mut 実引数の排他 2026-10-05 — stage1 は受理する）の負例。stage1 との照合はせず、Sober が拒否することだけを見る
    [ -f "$(dirname "$1")/beyond_stage1" ]
}

obs_frozen() { # 凍結 entries（scripts/frozen/entries.list）のうち obs の期待値（.out）を持つものを obs.sh の名前で出す（examples/X.sober → X、testdata/D/app → そのまま）
    local e
    frozen_list entries 2>/dev/null | while IFS= read -r e; do
        case "$e" in
            examples/*.sober) [ -f "${e%.sober}.out" ] && basename "$e" .sober ;;
            */app) [ -f "$e.out" ] && echo "$e" ;;
        esac
    done
}

zig_frozen() { # obs_frozenからscripts/frozen/zig-excluded.listのentryを除く（タグzigの列 — stage1がビルドできる凍結コーパス。G1）
    local x
    x=$(grep -v '^#' "$GATELIB_ROOT/scripts/frozen/zig-excluded.list" | grep -v '^$')
    obs_frozen | grep -vxF -e "${x:-//}"
}

stdin_of() { # $1 = 例の .out を除いたパス → 実行の標準入力（例の .in があればそれ・無ければ /dev/null）
    if [ -f "$1.in" ]; then echo "$1.in"; else echo /dev/null; fi
}

zigtest_judge() { # $1 = zig build test のログ。赤のテスト名の集合が scripts/frozen/zigtest-expected-fail.list の宣言と一致すれば 0（G1）
    local want got
    want=$(grep -v '^#' "$GATELIB_ROOT/scripts/frozen/zigtest-expected-fail.list" | grep -v '^$' | sort -u)
    got=$(grep -oE "^error: '[^']+' failed" "$1" | sed -E "s/^error: '(.*)' failed$/\1/" | sort -u)
    if grep -qE '\.zig:[0-9]+:[0-9]+: error:' "$1"; then echo "zigtest: a compile step failed (not a test)"; return 1; fi
    if [ "$want" = "$got" ]; then echo "zigtest: $(echo "$got" | grep -c .) declared failures (scripts/frozen/zigtest-expected-fail.list), no others"; return 0; fi
    echo "zigtest: failures differ from scripts/frozen/zigtest-expected-fail.list"
    comm -13 <(echo "$want") <(echo "$got") | sed 's/^/  new failure: /'
    comm -23 <(echo "$want") <(echo "$got") | sed 's/^/  declared but passing (remove the line): /'
    return 1
}

excluded_keep() { # $1 = 生成し直したEXCLUDED、$2 = ゴールデンのEXCLUDED、$3 = 区切り（タブか ': '）。
    # 除外の集合（パス）は生成元の判定を正とし、理由の列はゴールデンに同じパスがあればゴールデンの文面を保つ（理由は生成元の診断文 — ZigとSoberで文面が違う。
    # 集合が一致すればバイトも一致する）。結果を $1 に書き戻す
    [ -f "$2" ] || return 0
    awk -v sep="$3" 'NR == FNR { i = index($0, sep); if (i) old[substr($0, 1, i - 1)] = $0; next }
        { i = index($0, sep); k = i ? substr($0, 1, i - 1) : $0; print (k in old) ? old[k] : $0 }' "$2" "$1" > "$1.keep" && mv "$1.keep" "$1"
}

# died <終了コード> <対象> <コマンドの名前> [<stderr のファイル>]: コンパイラが落ちた（panic = 102・シグナル・時間切れなど — 0〔できた〕でも1〔拒否〕でもない）なら
# FAIL の行を出して0・そうでなければ1。負例を飛ばすゲートが、落ちた対象まで「拒否した」と数えて黙って飛ばさないために使う
died() {
    [ "$1" != 0 ] && [ "$1" != 1 ] || return 1
    echo "FAIL: $2: $3 did not finish (exit $1)${4:+: $(grep -m1 . "$4" 2> /dev/null | head -c 200)}"
}

# omit_judge <ゲート名> <例外の一覧> <試した対象の一覧> <飛ばした対象の一覧>: check / build が失敗して飛ばした対象を照合する。
# 失敗してよいのは、testdata/checkverdict のゴールデン（entry ごとの check の出力と終了コード）で check が拒否する対象（exit≠0）だけ。
# ゴールデンの無い対象と exit=0 の対象の失敗は FAIL。例外は一覧のファイルに書く（1 行 1 対象・# から行末はコメント — 一覧にあるのに失敗しなかった・もう対象でない行も FAIL）。
# 拒否される対象の成功は FAIL にしない（check が拒否しても build は通る対象がある）。呼ぶゲートは testdata/checkverdict を宣言に含める
omit_judge() {
    local g=$1 list=$2 tried=$3 got=$4 w f=0 e gf
    w=$(mktemp -d)
    { [ -f "$list" ] && sed 's/#.*//; s/[[:space:]]*$//' "$list" | grep .; } | LC_ALL=C sort -u > "$w/want"
    LC_ALL=C sort -u "$got" > "$w/got"
    LC_ALL=C sort -u "$tried" > "$w/tried"
    : > "$w/rej"
    while read -r e; do
        gf=$GATELIB_ROOT/testdata/checkverdict/$(echo "$e" | tr '/' '_').txt
        [ -f "$gf" ] && ! grep -qx 'exit=0' "$gf" && echo "$e" >> "$w/rej"
    done < "$w/tried"
    LC_ALL=C sort -u "$w/rej" -o "$w/rej"
    LC_ALL=C sort -u "$w/rej" "$w/want" > "$w/allowed"
    while read -r e; do echo "FAIL: $g: check / build of $e failed (check accepts it in testdata/checkverdict, and it is not listed in $list)"; f=1; done < <(LC_ALL=C comm -13 "$w/allowed" "$w/got")
    while read -r e; do
        if grep -qxF "$e" "$w/tried"; then echo "FAIL: $g: $e is listed in $list but did not fail (remove it from the list)"
        else echo "FAIL: $g: $e is listed in $list but is no longer a target (remove it from the list)"; fi
        f=1
    done < <(LC_ALL=C comm -23 "$w/want" "$w/got")
    echo "$g: omitted $(wc -l < "$w/got") of $(wc -l < "$w/tried") targets whose check / build failed ($(LC_ALL=C comm -12 "$w/got" "$w/rej" | wc -l) of the $(wc -l < "$w/rej") targets rejected by check in testdata/checkverdict, $(LC_ALL=C comm -12 "$w/got" "$w/want" | wc -l) listed in $list)"
    rm -rf "$w"
    return $f
}

# 作業木が clean か（gates.sh の記録の clean の欄）: 追跡しているファイルに変更が無く、ゲートが読む場所（GATES_SEEN）に追跡されていない
# ファイル（.gitignore の外）も無い。追跡し忘れた生成物（列車の regen が作った新しい例のゴールデンなど）を読んで通った回を、
# 追跡したファイルだけの木の結果として記録しない。木の根に置いた計測のログ（perf.data など）は数えない
GATES_SEEN=(src testdata examples docs scripts bench lean bin README.md README.ja.md)
tree_clean() {
    [ -z "$(git status --porcelain --untracked-files=no 2> /dev/null)" ] &&
        [ -z "$(git status --porcelain --untracked-files=all -- "${GATES_SEEN[@]}" 2> /dev/null | grep '^?? ')" ]
}

# ディスクの空きが下限を割った場所があれば「場所 空きMB 下限MB」を1行出して0・無ければ1。引数 = 見る場所（ファイルシステムの中のどこでもよい）。
# 満杯だと、sober の println などが書き込みの失敗を捨てて終了コード0で終わり、ゲートが欠けた出力を読んで通りうる。
# 下限 = GATES_DISK_MIN_GB（既定 20）と、そのファイルシステムの大きさの1/10の小さい方（tmpfs のような小さい場所）。df が読めない場所も、割ったと数える
# GATES_DISK_FAKE=<ファイル> = 空き（MB）を df の代わりにファイルの先頭の行から読み、読んだ行を消す（最後の1行は残す — 検査用）
disk_low() {
    local min=$(( ${GATES_DISK_MIN_GB:-20} * 1024 )) a
    if [ -n "${GATES_DISK_FAKE:-}" ]; then
        a=$(head -n 1 "$GATES_DISK_FAKE"); [ "$(wc -l < "$GATES_DISK_FAKE")" -le 1 ] || sed -i 1d "$GATES_DISK_FAKE"
        [ "$a" -lt "$min" ] && echo "(fake) $a $min"
        return
    fi
    for a in "$@"; do
        df -P -BM -- "$a" 2> /dev/null | awk -v p="$a" -v min="$min" 'NR == 2 { n = 1; l = int(($2 + 0) / 10); if (l > min) l = min; if ($4 + 0 < l) { print $6, $4 + 0, l; low = 1 } }
            END { if (!n) { print p, 0, min; low = 1 } exit !low }' && return 0
    done
    return 1
}
