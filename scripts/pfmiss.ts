// プロファイルの指紋の外れを、関数の重みで数える（profcovのゲート）:
//   node scripts/pfmiss.ts <プロファイル> <重みの表> <blkmapの出力> <線（0.01% 単位）>
// 外れた関数 = プロファイルに行のある関数の鍵のうち、今のビルド（blkmapの blkfn の行）に同じ鍵と指紋の関数が無いもの。
// 外れの重み = 題材ごとに外れた関数の重み（scripts/profgen.sh が書く <プロファイル>.w）を足し、題材の中で最も大きい値。
// 線を越えたら終了1。出力: 1行目 = 要約（pfmiss <外れの数> <外れの重み> <題材>）、続けて外れた関数を重みの大きい順に1行ずつ（  <重み> <関数の鍵>）。
// 重みの表がプロファイルの関数と揃わない（取り直しの後に表を写し忘れた）ときは終了2。
import { readFileSync } from "node:fs";

const [profP, wP, mapP, lineS] = process.argv.slice(2);
const LINE = Number(lineS);
const lines = (p: string) => readFileSync(p, "utf8").split("\n").filter((l) => l.length > 0);

// プロファイルの行: <f|w> <指紋1> <指紋2> <数> … <関数の鍵>（fの組は1欄・wの組は2欄）
const prof = new Map<string, string>();
for (const l of lines(profP).slice(1)) {
  const p = l.split(" ");
  const n = Number(p[3]);
  const key = p.slice(4 + (p[0] === "w" ? 2 : 1) * n).join(" ");
  prof.set(key, `${p[1]} ${p[2]}`);
}
const wl = lines(wP);
const subj = wl[0].split(" ").slice(2);
const weight = new Map<string, number[]>();
for (const l of wl.slice(1)) {
  const p = l.split(" ");
  weight.set(p.slice(subj.length).join(" "), p.slice(0, subj.length).map(Number));
}
const absent = [...prof.keys()].filter((k) => !weight.has(k));
if (absent.length > 0 || weight.size !== prof.size) {
  console.log(`pfmiss: 重みの表がプロファイルと揃わない（プロファイル ${prof.size} 関数・表 ${weight.size} 関数・表に無い ${absent.length}: ${absent.slice(0, 3).join(", ")}）`);
  process.exit(2);
}
const built = new Set<string>();
for (const l of lines(mapP)) {
  const p = l.split(" ");
  if (p[0] === "blkfn") built.add(`${p[2]} ${p[3]} ${p.slice(4).join(" ")}`);
}
const miss = [...prof.entries()].filter(([k, fp]) => !built.has(`${fp} ${k}`)).map(([k]) => k);
const sums = subj.map((_, i) => miss.reduce((s, k) => s + weight.get(k)![i], 0));
const top = sums.reduce((b, x, i) => (x > sums[b] ? i : b), 0);
const pct = (x: number) => `${(x / 100).toFixed(2)}%`;
console.log(`pfmiss ${miss.length} ${pct(sums[top] ?? 0)} ${subj[top] ?? "-"}`);
const wmax = (k: string) => Math.max(...weight.get(k)!);
for (const k of miss.sort((a, b) => wmax(b) - wmax(a) || (a < b ? -1 : 1))) console.log(`  ${pct(wmax(k))} ${k}`);
process.exit((sums[top] ?? 0) > LINE ? 1 : 0);
