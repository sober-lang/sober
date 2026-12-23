#!/usr/bin/env bash
# 型付けの撹拌の検査（インクリ + 並列のマイルストーン 段階4 R0 — report-1216 / 1217）: buildの判定と機械語が、表層型検査器（desugar.TypeAll）の
# 関数の順にも、Init / TypeAll の後のヒープの番地にも依らないこと（段 4 の区画化 — 型の表を package ごとの区画へ移す — の前提）。
# オプション = `SOBER_TYORDER` rev / pkgrev / shuf:<シード>（typer.soberのtyPlan — InitとTypeAllのpackageの順〔依存の後順の中の選び方〕と
# package の中の関数・const・ファイルの順・証人 `#tyorder typed=… ord=…`）と
# `SOBER_TYPADA` / `SOBER_TYPADB`（lower.sober の tyPad — Init の後 / TypeAll の後にヒープへ 0 を積む・証人 `#typad`）。
# 判定 = 既定の順と 5 つの変種（rev・pkgrev・shuf:7・下駄 777 / 333・脱糖器のメモを切る SOBER_DESUGAR_MEMO=0）で、終了コード・stderr（`#` の証人の行を除く）・ELF がバイト一致。
# benchの題材のcheckの監査の記録（SOBER_DKAUDIT=1 の A の行）が、脱糖器のメモあり・なしでバイト一致（監査の間はメモを通らない）。
# pkgrev / shufは段階4 R2（Init / TypeAllのpackage単位の分割 — 区画の中身がpackageの順で変わる）で戻した（report-1225）
# 母集団: 自己build（compiler/ + std/ の木 — オプションの証人も見る: revのordが出ている・#typadが2行）+ benchの題材 + examples
# （既定は4本に1本 — 並びの添字mod 4 = 0・拒否の例も含む・`--every` で全数）。gatesではdesugar / lowerの範囲の検査（--fullには入れない —
# --full の wall を決める selfpar と CPU を取り合い、線 10 分を越えた — report-1217 4.1 節）
# 宣言の相の監査（R2 — 全部の build に SOBER_TYAUDIT=1）: typed の点で late = 0・rout = 0・扉の監査（R3 — tycanon.sober）door = body = xents = 0（audit）
# ミューテーション3つ（検査が特定すること）: m1 = 宣言の相を外し、呼び出しの結果の型のmemo（yFnResults）を最初の呼び手のpackageの文脈で求める（順で値が変わる）・
# m2 = オプションを効かなくする（tyPlanがオプションを読まない — 証人が出ず、健全なコンパイラのrevのordと食い違う）・m3 = 宣言の相を外すだけ
# （出力は変わらない — 監査のlateが特定する）
# 使い方: scripts/tyorder.sh [--every] [--no-mutants]
set -uo pipefail
# 答えの再生は切る（この検査は関数単位キャッシュの当否を見る）
export SOBER_CHECK_REPLAY=0
cd "$(dirname "$0")/.."
ROOT=$PWD
every=0
mutants=1
for a in "$@"; do
    case "$a" in
        --every) every=1 ;;
        --no-mutants) mutants=0 ;;
        *) echo "tyorder: unknown argument $a" >&2; exit 2 ;;
    esac
done
scripts/stage2.sh --quiet || exit 1
S2=$ROOT/out/stage2/sober2
J=${JOBS:-4}
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/tree" "$W/r"
cp -r src/compiler/. "$W/tree/"
cp -r src/std "$W/tree/std"
entries=()
k=0
for f in examples/*.sober; do
    if [ "$every" = 1 ] || [ $((k % 4)) = 0 ]; then entries+=("$f"); fi
    k=$((k + 1))
done
for f in bench/*/main.sober; do entries+=("$f"); done
VARS=(rev pkgrev shuf:7 pad memo)
# キャッシュを混ぜる段の変種（memo は脱糖器のメモを切るだけで、配置先の当たりの切り口に関わらない）
CMVARS=(rev pkgrev shuf:7 pad)
venv() { # $1 = 変種 — env の引数
    case "$1" in
        base) ;;
        pad) echo "SOBER_TYPADA=777 SOBER_TYPADB=333" ;;
        memo) echo "SOBER_DESUGAR_MEMO=0" ;;
        *) echo "SOBER_TYORDER=$1" ;;
    esac
}
# audit <err> <名前> <変種> — 宣言の相の監査（SOBER_TYAUDIT の typed の行 — R2）: 宣言の相の外で埋まった memo（late）が 0・区画の境が
# package の順に並ぶ（rout = 0）。load で落ちた題材は行が無い（見ない）
audit() {
    local l
    l=$(grep '^#tyaudit typed ' "$1" | head -1)
    [ -z "$l" ] && return 0
    case "$l" in
        *" door=0 body=0 xents=0 "*" late=0 "*" rout=0 "*) return 0 ;;
    esac
    echo "  $2: $3 — the declaration phase audit failed ($(echo "$l" | grep -o 'door=[0-9]* body=[0-9]* xents=[0-9]*\|late=[0-9]* regions=[0-9]* rout=[0-9]*' | tr '\n' ' '))"
    return 1
}
# one <cwd> <src> <名前> <コンパイラ> <作業の接頭> <追加フラグ> — 0 = 一致・1 = 割れた（行を出す）
one() {
    local cwd=$1 src=$2 name=$3 cc=$4 o=$5 fl=$6 v rc0 rc
    (cd "$cwd" && env SOBER_TYAUDIT=1 $(venv base) "$cc" build "$src" --emit=elf $fl -o "$o.base" > "$o.base.err" 2>&1)
    rc0=$?
    grep -v '^#' "$o.base.err" > "$o.base.msg"
    # コンパイラが落ちた（終了コードが0でも1〔拒否〕でもない）なら、どの順でも同じ落ち方でも赤
    if [ $rc0 != 0 ] && [ $rc0 != 1 ]; then echo "  $name: base — the build did not finish (exit $rc0): $(grep -m1 . "$o.base.msg" | head -c 200)"; return 1; fi
    audit "$o.base.err" "$name" base || return 1
    for v in "${VARS[@]}"; do
        (cd "$cwd" && env SOBER_TYAUDIT=1 $(venv "$v") "$cc" build "$src" --emit=elf $fl -o "$o.v" > "$o.v.err" 2>&1)
        rc=$?
        grep -v '^#' "$o.v.err" > "$o.v.msg"
        audit "$o.v.err" "$name" "$v" || return 1
        if [ $rc != $rc0 ] || ! cmp -s "$o.base.msg" "$o.v.msg"; then
            echo "  $name: $v — the verdict differs (exit $rc0 → $rc: $(head -c 160 "$o.v.msg" | tr '\n' ' '))"
            return 1
        fi
        if [ $rc0 = 0 ] && ! cmp -s "$o.base" "$o.v"; then
            echo "  $name: $v — the ELF differs ($(cmp "$o.base" "$o.v" | head -1))"
            return 1
        fi
        [ "$v" = pad ] || [ "$v" = memo ] || grep '^#tyorder' "$o.v.err" | sed "s/^/$v /" >> "$o.wit"
        [ "$v" = pad ] && grep -c '^#typad' "$o.v.err" | sed 's/^/pad /' >> "$o.wit"
    done
    return 0
}
# 例題・bench は JOBS 本ずつ並べる（結果は 1 本ごとのファイル）
i=0
for e in "${entries[@]}"; do
    while [ "$(jobs -rp | wc -l)" -ge "$J" ]; do wait -n || true; done
    ( one . "$e" "$e" "$S2" "$W/r/$i" "" > "$W/r/$i.out"; echo $? > "$W/r/$i.rc" ) &
    i=$((i + 1))
done
wait
fail=0
n=$i
for ((x = 0; x < n; x++)); do
    if [ "$(cat "$W/r/$x.rc")" != 0 ]; then cat "$W/r/$x.out"; echo "FAIL: ${entries[$x]} depends on the typing order or heap addresses"; fail=$((fail + 1)); fi
done
# 自己build + オプションの証人
rm -f "$W/self.wit"
if one "$W/tree" app src/compiler/app "$S2" "$W/self" --passes > "$W/self.out"; then
    nd=$(grep '^[a-z:0-9]* #tyorder typed=[0-9]* ord=[0-9]' "$W/self.wit" | awk '{print $4}' | sort -u | wc -l)
    np=$(grep '^pad ' "$W/self.wit" | awk '{print $2}')
    [ "$nd" = 3 ] || { echo "FAIL: self build — the order ports did not take effect ($(tr '\n' ' ' < "$W/self.wit"))"; fail=$((fail + 1)); }
    [ "$np" = 2 ] || { echo "FAIL: self build — the heap pad ports did not take effect"; fail=$((fail + 1)); }
else
    cat "$W/self.out"; echo "FAIL: self build depends on the typing order or heap addresses"; fail=$((fail + 1))
fi
n=$((n + 1))
# 配置先の当たりを撹拌の中で混ぜる（段階5 R3 — 配置先の切り口 γ）: 変種ごとに空の配置先へ元の木を冷でビルドし、編集した木（elfに関数1つ —
# elfとelfに依存するpackageが外れ・残りは当たり）を温でビルドする。温のELFが編集した木のキャッシュなしの既定の順のbuildと一致し、γ に
# 当たりと外れが混ざること。pkgrev は当たりを別の package の順で読み戻す（鍵に入らない撹拌）・rev / shuf は鍵が分かれる（同じ変種の中で混ぜる）
rm -rf "$W/ed"; cp -r "$W/tree" "$W/ed"
printf '\nfunc TyOrderEdit(x int) int {\n    return x + 3\n}\n' >> "$W/ed/elf/elf.sober"
if (cd "$W/ed" && env -u SOBER_VERIFY -u SOBER_CACHE_VERIFY "$S2" build app --emit=elf --passes -o "$W/ed.ref" > "$W/ed.log" 2>&1); then
    for v in base "${CMVARS[@]}"; do
        rm -rf "$W/cm"
        (cd "$W/tree" && env -u SOBER_VERIFY -u SOBER_CACHE_VERIFY SOBER_CACHE="$W/cm" SOBER_BUILD_CACHE=1 $(venv "$v") "$S2" build app --emit=elf --passes -o "$W/cm.cold" > "$W/cm.log" 2>&1) || { echo "FAIL: cache mix $v: cold build: $(grep -v '^#' "$W/cm.log" | head -c 200)"; fail=$((fail + 1)); continue; }
        (cd "$W/ed" && env -u SOBER_VERIFY -u SOBER_CACHE_VERIFY SOBER_CACHE="$W/cm" SOBER_BUILD_CACHE=1 SOBER_CACHE_STAT=1 $(venv "$v") "$S2" build app --emit=elf --passes -o "$W/cm.warm" > "$W/cm.log" 2>&1) || { echo "FAIL: cache mix $v: warm build: $(grep -v '^#' "$W/cm.log" | head -c 200)"; fail=$((fail + 1)); continue; }
        g=$(sed -nE 's|^cache: alpha .* gamma ([0-9]+)/([0-9]+) .*|\1 \2|p' "$W/cm.log" | head -1)
        read -r ga gn <<< "${g:-0 0}"
        if ! cmp -s "$W/ed.ref" "$W/cm.warm"; then echo "FAIL: cache mix $v: the warm ELF differs from the uncached build"; fail=$((fail + 1))
        elif [ "$ga" -le 0 ] || [ "$ga" -ge "$gn" ]; then echo "FAIL: cache mix $v: gamma did not mix hits and misses (gamma $ga/$gn)"; fail=$((fail + 1))
        else echo "  cache mix $v: gamma $ga/$gn — ELF identical"; fi
    done
else
    echo "FAIL: cache mix: the edited tree did not build: $(head -c 200 "$W/ed.log")"; fail=$((fail + 1))
fi
# 脱糖器のメモと監査の記録: 監査の口（SOBER_DKAUDIT=1）の間はメモを通らないので、benchの題材のcheckが積む監査の行（A）が
# メモあり・なし（SOBER_DESUGAR_MEMO=0）でバイト一致する（ワーカー1本 — 並列の範囲の子は行を書く順が揺れる）
na=0
nat=0
for e in bench/*/main.sober; do
    for m in 1 0; do
        env SOBER_WORKERS=1 SOBER_BUILD_CACHE=0 SOBER_CHECK_CACHE=0 SOBER_CHECK_REPLAY=0 SOBER_DKAUDIT=1 SOBER_DESUGAR_MEMO=$m "$S2" check "$e" > /dev/null 2> "$W/aud$m.err"
    done
    a1=$(grep -c '^A ' "$W/aud1.err")
    nat=$((nat + a1))
    if ! cmp -s "$W/aud1.err" "$W/aud0.err"; then echo "FAIL: $e: the audit records differ with the desugar memo on and off ($a1 vs $(grep -c '^A ' "$W/aud0.err") lines)"; fail=$((fail + 1))
    fi
    na=$((na + 1))
done
# 単独の check が脱糖の誤りで止まる題材（pgstub）は行を出さない。全部で 0 なら監査が効いていない
[ "$nat" -gt 0 ] || { echo "FAIL: the def-key audit wrote no records on any bench entry"; fail=$((fail + 1)); }
nm=0
if [ "$mutants" = 1 ]; then
    # mutant <名前> <ファイル> <sedの式> <grepの形> — ミュータントのコンパイラで自己buildを回して割れる（判定・ELF・証人）なら捕まえた
    mutant() {
        local name=$1 file=$2 expr=$3 pat=$4
        rm -rf "$W/mt"; mkdir -p "$W/mt"; cp -r "$W/tree/." "$W/mt/"
        grep -q -- "$pat" "$W/mt/$file" || { echo "FAIL: mutant $name: the form was not found in $file"; fail=$((fail + 1)); return; }
        sed -i -- "$expr" "$W/mt/$file"
        cmp -s "$W/tree/$file" "$W/mt/$file" && { echo "FAIL: mutant $name: the edit did not apply to $file"; fail=$((fail + 1)); return; }
        (cd "$W/mt" && "$S2" build app --emit=elf --passes -o "$W/mc-$name" > "$W/mlog" 2>&1) || { echo "FAIL: mutant $name build: $(head -c 200 "$W/mlog")"; fail=$((fail + 1)); return; }
        chmod +x "$W/mc-$name"
        rm -f "$W/m.wit"
        if one "$W/tree" app src/compiler/app "$W/mc-$name" "$W/m" --passes > "$W/mout"; then
            if [ "$(grep '^rev ' "$W/m.wit" | awk '{print $4}')" = "$(grep '^rev ' "$W/self.wit" | awk '{print $4}')" ]; then
                echo "FAIL: mutant $name was not caught"; fail=$((fail + 1))
            else
                echo "  mutant $name caught by the witness: $(tr '\n' ' ' < "$W/m.wit")"
            fi
        else
            echo "  mutant $name caught by $(sed 's/^  //' "$W/mout" | head -1)"
        fi
        nm=$((nm + 1))
    }
    mutant m1-memo-context desugar/typer.sober 's/^            yDeclPre(mut st, hget(mut st, st.ty.ford + 1 + j))$/            _ = j/;s/yResults(mut st, yTeList(mut st, fnPkg(mut st, fi), -1, fnResults(mut st, fi)))/yResults(mut st, yTeList(mut st, if st.ypk >= 0 { st.ypk } else { fnPkg(mut st, fi) }, -1, fnResults(mut st, fi)))/' 'yTeList(mut st, fnPkg(mut st, fi), -1, fnResults'
    mutant m3-no-decl-phase desugar/typer.sober 's/^            yDeclPre(mut st, hget(mut st, st.ty.ford + 1 + j))$/            _ = j/' '^            yDeclPre(mut st, hget(mut st, st.ty.ford + 1 + j))$'
    mutant m2-port-off desugar/typer.sober 's/^    mode, seed := tyOrderMode()$/    mode, seed := 0, 0/' '^    mode, seed := tyOrderMode()$'
fi
echo "tyorder: $n entries × {rev, pkgrev, shuf:7, heap pad, desugar memo off} — verdict and ELF identical, audit records identical on $na entries, $nm mutants, fail=$fail"
[ "$fail" = 0 ]
