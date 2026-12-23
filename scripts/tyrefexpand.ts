// コアの JSON の型の表（先頭の "tys" と {"k":"tref","i":n}）を展開して、表なしの形（SOBER_COREJSON_NOREF=1 の出力）と同じバイト列にする。
// 綴りのまま置き換える（JSON.parse は 2^53 を越える整数の精度を落とすので通さない）。表の要素は前の要素だけを参照できる
// （前を指さない参照・範囲の外・表の無い参照は誤り — 終了コード 1）。
//   node --experimental-strip-types scripts/tyrefexpand.ts <in.json> [out.json]
import * as fs from "node:fs";
const s = fs.readFileSync(process.argv[2], "utf8");
const fail = (m: string): never => { console.error(`tyrefexpand: ${m}`); process.exit(1); };
const ref = /\{"k":"tref","i":(-?\d+)\}/g;
const subst = (x: string, tab: string[]): string => x.replace(ref, (_m, n: string) => {
  const i = Number(n);
  if (!Number.isInteger(i) || i < 0 || i >= tab.length) fail(`tref ${n} is not a preceding entry of tys`);
  return tab[i];
});
// 位置 i の値（object / 配列 / 文字列 / 数）の終わり
const end = (i: number): number => {
  if (s[i] !== "{" && s[i] !== "[") { let j = i; while (j < s.length && !",]}".includes(s[j])) j++; return j; }
  let d = 0;
  for (let j = i; j < s.length; j++) {
    const c = s[j];
    if (c === '"') { j++; while (s[j] !== '"') { if (s[j] === "\\") j++; j++; } }
    else if (c === "{" || c === "[") d++;
    else if (c === "}" || c === "]") { d--; if (d === 0) return j + 1; }
  }
  return fail("unterminated value");
};
const head = '{"tys":[';
let out: string;
if (s.startsWith(head)) {
  const tab: string[] = [];
  let i = head.length;
  if (s[i] === "]") fail("empty tys");
  while (true) {
    const e = end(i);
    tab.push(subst(s.slice(i, e), tab));
    if (s[e] === ",") { i = e + 1; continue; }
    if (s[e] !== "]") fail("tys is not an array of values");
    i = e + 1;
    break;
  }
  if (s[i] !== ",") fail("nothing after tys");
  const rest = "{" + s.slice(i + 1);
  // 表なしの形: defs が空で根の式だけなら、素の式
  const bare = rest.startsWith('{"defs":[],"e":') ? rest.slice('{"defs":[],"e":'.length, rest.lastIndexOf("}")) + rest.slice(rest.lastIndexOf("}") + 1) : rest;
  out = subst(bare, tab);
} else {
  if (ref.test(s)) fail("tref without tys");
  out = s;
}
if (process.argv[3]) fs.writeFileSync(process.argv[3], out); else process.stdout.write(out);
