#!/usr/bin/env bash
# ctcheck（定数時間の静的な検査 — report-790 / 791）: std/cryptoの定数時間の関数を既定のbuild（x86の最適化のバックエンド・--passes）でビルドし、
# 関数ごとの条件分岐の列（j* — jmpを除く）とDIV / IDIVの数をゴールデンtestdata/ctcheck/expect.txtと照合する。最適化がmaskの選択を分岐に変えたり、
# 秘密に触る形に分岐が足されたりすると列が変わって赤になる（命令の検査・出力の検査では鳴らない退行のクラス）。ゴールデンの分岐はどれも公開の値（長さ・
# ループの添字・境界の検査）に依る — ゴールデンを書き直すときは差分の分岐が公開の値に依ることを機械語で検証してから（--regen）。
# neg* は規律を破った見本（秘密でif・早く抜ける比較・可変時間のrt.matchlenの呼び出し）で、検査が分岐を数えられること・可変時間の呼び出しを捕まえることの負例としてゴールデンに載る
#   scripts/ctcheck.sh [--regen]
# ゴールデンの並びを呼び手のロケールに依らせない
export LC_ALL=C.UTF-8
set -uo pipefail
cd "$(dirname "$0")/.."
S2=${STAGE2:-out/stage2/sober2}
D=testdata/ctcheck
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
OD=$(command -v objdump || ls -d /nix/store/*binutils*/bin/objdump | head -n1)
# 照合する関数 = testdata/ctcheck/funcs.txt（導出の表 T〔testdata/secretdump/std.txt — secretdump のゲートが木と同期〕+ 手書きの残置 + 負例）。
# 同期の照合: `@std…` と `-@…` の和 ≡ T・`+@…` ∩ T = ∅（funcs.txt が導出とずれたら赤）
T=$(grep ': secret ' testdata/secretdump/std.txt | sed 's/.*: secret /@/' | sort)
L=$(grep -E '^-?@std/' $D/funcs.txt | awk '{ print $1 }' | sed 's/^-//' | sort)
if [ "$T" != "$L" ]; then
    echo "ctcheck: FAIL — $D/funcs.txt と導出の表 T（testdata/secretdump/std.txt）がずれた:"; diff <(echo "$T") <(echo "$L") | head -20; exit 1
fi
for f in $(grep '^+@' $D/funcs.txt | awk '{ print $1 }' | sed 's/^+//'); do
    grep -qxF -- "$f" <<< "$T" && { echo "ctcheck: FAIL — 手書きの残置 $f が T に入った（funcs.txt の \`+@\` を \`@\` へ）"; exit 1; }
done
mapfile -t FUNCS < <(grep -E '^\+?@' $D/funcs.txt | awk '{ print $1 }' | sed 's/^+//')
# 在籍の判定は連想配列で（pipefail の下の `printf | grep -q` は grep が先に抜けると printf が SIGPIPE で落ち、照合する関数を黙って飛ばす）
declare -A INF
for f in "${FUNCS[@]}"; do INF[$f]=1; done
"$S2" build $D/app.sober --emit=elf --passes -o "$W/app" > /dev/null || { echo "ctcheck: FAIL build"; exit 1; }
"$S2" build $D/app.sober --emit=syms -o "$W/syms" > /dev/null || { echo "ctcheck: FAIL syms"; exit 1; }
# 最後の記号の終わり = 実行の LOAD の終わり（後ろに読み出し専用のデータが続きうるので、最後の関数だけ逆アセンブルを「ret / syscall の直後の nop の詰め・0 のバイト〔add [rax],al〕」で切る。
# 他の関数は次の記号まで — 全関数に切りを掛けると、関数の途中の ret の直後にループの頭の整列の nop が来た関数が途中で切れていた: report-858）
# 可変時間のrt（最初の食い違いで止まる — rt.matchlen〔binary.MatchLen・SIMD の核 段階1〕・rt.jclean〔jsonの文字列の書き出し — 段階2〕・rt.jcopy〔同じく — 写しながら探す〕）の番地: 照合する関数の機械語がこれを呼んだら赤
# （analyzer は秘密の値が binary.MatchLen に届く呼び出しを拒否する — その静的な保証の機械語の側の照合）
# （直の呼び出しと、展開されなかった std/binary.MatchLen への呼び出しの両方 — 番地の並び）
VT=$(awk '$2 == "@rt.matchlen" || $2 == "@std/binary.MatchLen" || $2 == "@rt.jclean" || $2 == "@rt.jcopy" { printf " 0x%x", strtonum("0x" $1) }' "$W/syms")
: > "$W/vt"
end=$(readelf -lW "$W/app" | awk '$1 == "LOAD" && $NF == "0x1000" && $(NF-1) == "E" { printf "%016x", strtonum($3) + strtonum($5); exit }')
# tls.Serveの接続の本体（std/internal/connのServeSecの本体。握手のopenConnを呼び、秘密の状態を k へ渡す）はELFではspawnの通し番号の記号kid#Nになる。番号は題材とstdで動くので、
# std/tls.openConnを呼ぶkid#をちょうど1つ探し、@std/tls.Serve/body の名前で照合する（funcs.txtの +@std/tls.Serve/body）
SO=$(awk '$2 == "@std/tls.openConn" { printf "0x%x", strtonum("0x" $1) }' "$W/syms")
BODY=$({ sort -k1,1 "$W/syms"; echo "$end ~end"; } | awk 'NR > 1 { print pa, $1, pn } { pa = $1; pn = $2 }' | while read -r a b n; do
    case "$n" in @kid#*) ;; *) continue ;; esac
    "$OD" -D -b binary -m i386:x86-64 -M intel --adjust-vma=0x400000 --start-address=0x$a --stop-address=0x$b "$W/app" | sed -n '8,$p' | cut -f3 \
        | awk -v t="$SO" '$1 == "call" && $2 == t { f = 1 } END { exit !f }' && echo "$n"
done)
[ -n "$SO" ] && [ "$(echo "$BODY" | grep -c .)" = 1 ] || { echo "ctcheck: FAIL — not exactly one task body (kid#) calls @std/tls.openConn: '${BODY//$'\n'/ }'"; exit 1; }
INF[$BODY]=1
{ sort -k1,1 "$W/syms"; echo "$end ~end"; } | awk 'NR > 1 { print pa, $1, pn } { pa = $1; pn = $2 }' | while read -r a b n; do
    [ -n "${INF[$n]:-}" ] || continue
    [ "$n" = "$BODY" ] && n=@std/tls.Serve/body
    "$OD" -D -b binary -m i386:x86-64 -M intel --adjust-vma=0x400000 --start-address=0x$a --stop-address=0x$b "$W/app" | sed -n '8,$p' | cut -f3 \
        | awk -v last="$([ "$b" = "$end" ] && echo 1)" 'last && ($1 == "nop" || $0 ~ /^add +BYTE PTR \[rax\],al/) && (p == "ret" || p == "syscall") { exit } NF { print; p = $1 }' > "$W/dis"
    jcc=$(awk '$1 ~ /^j/ && $1 != "jmp" { printf " %s", $1 }' "$W/dis")
    div=$(awk '$1 == "div" || $1 == "idiv" { n++ } END { print n + 0 }' "$W/dis")
    [ -n "$VT" ] && awk -v t="$VT " '$1 == "call" && index(t, " " $2 " ") { f = 1 } END { exit !f }' "$W/dis" && echo "$n" >> "$W/vt"
    echo "$n:${jcc:- -} | div=$div"
done | sort > "$W/got"
# 載るはずの関数が ELF に無い（名前の変更・消えた）なら赤
for f in "${FUNCS[@]}"; do grep -q "^$f:" "$W/got" || { echo "ctcheck: FAIL — $f not in the ELF"; exit 1; }; done
# 負例 @main.negPrefix（可変時間の rt.matchlen を呼ぶ見本）は捕まること・それ以外の関数は呼ばないこと
grep -qxF "@main.negPrefix" "$W/vt" || { echo "ctcheck: FAIL — the variable-time call check did not catch @main.negPrefix"; exit 1; }
if grep -qvxF "@main.negPrefix" "$W/vt"; then echo "ctcheck: FAIL — constant-time functions call the variable-time rt.matchlen / rt.jclean / rt.jcopy:"; grep -vxF "@main.negPrefix" "$W/vt"; exit 1; fi
# 中身を読む比べ（scripts/ctcls.ts — 比べのオペランドの葉に列の中身の読みがある分岐）の本数が、表 $D/contents.txt を越えないこと。--regen でも照らす
# （分岐の列が変わったときに、足された比べが公開の値だけに依ることを、期待値を書き直す前に確かめる。表は書き直さない）。負例 @main.negEqEarly・@main.negEqInl・@main.negDescRead は鳴ること。
# 照合するIRは関数の展開（irinl）の直後。展開で呼び手に入った呼び先の比べも数える。分岐の列（expect.txt）は全部のパスの後の機械語を見るので、展開より後のパスが足した分岐は列の側だけが捕まえる
"$S2" build $D/app.sober --emit=elf --passes --stop-after=inline --dump-ir -o "$W/app.ir" > /dev/null || { echo "ctcheck: FAIL build (ir)"; exit 1; }
CTCLS_COUNTS=1 node --experimental-strip-types scripts/ctcls.ts "$W/app.ir" "${FUNCS[@]}" > "$W/cls" || true
awk -v t=$D/contents.txt 'BEGIN { while ((getline l < t) > 0) if (l !~ /^#/) { split(l, f, " "); lim[f[1]] = f[2] } } $1 == "count" && $3 > (lim[$2] + 0) { print "  " $2 ": " $3 " > " (lim[$2] + 0) }' "$W/cls" > "$W/clsover"
if [ -s "$W/clsover" ]; then echo "ctcheck: FAIL — compares that read slice contents increased (scripts/ctcls.ts vs $D/contents.txt):"; cat "$W/clsover"; grep -v '^count ' "$W/cls" | head -20; exit 1; fi
for f in @main.negEqEarly @main.negEqInl @main.negDescRead; do
    awk -v f=$f '$1 == "count" && $2 == f && $3 > 0 { g = 1 } END { exit !g }' "$W/cls" || { echo "ctcheck: FAIL — the contents check did not catch $f"; exit 1; }
done
n=$(wc -l < "$W/got")
if [ "${1:-}" = --regen ]; then cp "$W/got" $D/expect.txt; echo "ctcheck: regen $n functions"; exit 0; fi
if ! diff -u $D/expect.txt "$W/got"; then echo "ctcheck: FAIL — conditional branches / DIV of constant-time functions changed ($n functions)"; exit 1; fi
echo "ctcheck: $n functions — conditional branches / DIV ≡ $D/expect.txt"
