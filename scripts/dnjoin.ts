// 宛先構築の解析の判定（SOBER_DEST=new の build の stderr の dnew の行）と、計量（SOBER_DVFY_METER の実行の stderr の dvm3 の行）の突き合わせ。
//   node scripts/dnjoin.ts <dnewの行のファイル> <dvm3の行のファイル>
// 判定が「自分のregionで足りる」（new=in）の点で、作ったバイトのうち着いたバイトがあれば UNSOUND（終了1）。
// 計量の点に判定の行が無いもの（no-dnew）は数えるだけ（判定の点は番地を運ぶ式の確保に限る）。引数の誤りは終了2。
import { readFileSync } from "node:fs";

const [dnFile, dvFile] = process.argv.slice(2);
if (!dnFile || !dvFile) {
  console.error("usage: node scripts/dnjoin.ts <dnew> <dvm3>");
  process.exit(2);
}
const dn = new Map<string, string>();
for (const l of readFileSync(dnFile, "utf8").split("\n")) {
  const m = l.match(/^dnew \S+ (\S+) s\d+ %(-?\d+) .* new=(\S+) cur=\S+/);
  if (m) dn.set(`${m[1]} %${m[2]}`, m[3]);
}
let unsound = 0, inPts = 0, noDn = 0, pts = 0;
for (const l of readFileSync(dvFile, "utf8").split("\n")) {
  const m = l.match(/^dvm3 (@\S+|"[^"]+"|@"[^"]+") b\d+ %(-?\d+) (\S+) sz=\S+ (\d+) (\d+) (\d+) (\d+)$/);
  if (!m) continue;
  pts++;
  const k = `${m[1]} %${m[2]}`;
  const nv = dn.get(k);
  if (nv === undefined) { noDn++; continue; }
  if (nv !== "in") continue;
  inPts++;
  const made = +m[4], reached = made - +m[5] - +m[6];
  if (reached > 0) {
    unsound++;
    console.log(`UNSOUND ${k} cur=${m[3]} made=${made} reached=${reached}`);
  }
}
console.log(`dnjoin: 計量の点 ${pts}・判定が内 ${inPts}・判定の行が無い ${noDn}・UNSOUND ${unsound}`);
process.exit(unsound > 0 ? 1 : 0);
