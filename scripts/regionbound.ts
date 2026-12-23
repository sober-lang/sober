// regionbound.sh の道具: コア（check --core-json-expanded）の、main の式から呼び出し（call・fnref の f）で届く Def と根の中の
// 「block と scope の数 − while の本体が block の数」を、2つ出す: `<少ない数> <多い数>`。
//   node --experimental-strip-types scripts/regionbound.ts <コアの JSON>
// 多い数 = 全部を数えた数。少ない数 = 分岐の木（型のパターンの switch）の中で、同じ中身の葉を1つと数えた数。コアの case は2分岐なので、
// `default: {}` の本体は、残りの variant の数だけ複製される。IR は1つのブロックを共有する。
// 葉の中身がパターンの束縛を使うなら、default の複製ではないので、まとめない。
import { readFileSync } from "node:fs";

type J = null | boolean | number | string | J[] | { [k: string]: J };
type N = { [k: string]: J };
const root = JSON.parse(readFileSync(process.argv[2], "utf8")) as N;
const defs = (root.defs ?? []) as J[];
delete root.defs;

const isNode = (x: J): x is N => x !== null && typeof x === "object" && !Array.isArray(x);
// 欄 key の下で増える束縛の数（desugar/par.sober の coreBinds と同じ）
const binds = (k: J, key: string): number => ((k === "let" || k === "scope") && (key === "body" || (k === "scope" && key === "e"))) || (k === "ifnil" && key === "some") || (k === "case" && key !== "e") ? 1 : 0;
const isInner = (x: J): x is N => isNode(x) && x.k === "case" && isNode(x.e) && x.e.k === "var" && x.e.i === 0;

// 葉 x（分岐の木の根から束縛 path 個の下）の中身の綴り。木の外の変数は、根から数えた番号にそろえる。block を持たないか、木の束縛を使うなら ""
function leafKey(x: J, path: number): string {
  let blocks = 0;
  const out: string[] = [];
  const work: [J, number, string][] = [[x, 0, ""]];
  while (work.length !== 0) {
    const [y, d, tag] = work.pop()!;
    out.push(tag);
    if (y === null || typeof y !== "object") { out.push(String(y)); continue; }
    if (Array.isArray(y)) { out.push(`[${y.length}`); for (const z of y) work.push([z, d, ","]); continue; }
    if (y.k === "var") {
      const i = y.i as number;
      if (i >= d && i - d < path) return "";
      out.push(i < d ? `v${i}` : `o${i - d - path}`);
      continue;
    }
    if (y.k === "block" || y.k === "scope") blocks++;
    out.push("{");
    for (const key in y) work.push([y[key], d + binds(y.k, key), `;${key}=`]);
  }
  return blocks === 0 ? "" : out.join("");
}

function count(merge: boolean): number {
  let n = 0;
  const seen = new Uint8Array(defs.length);
  const work: J[] = [root];
  // 木は深いので（入れ子の束縛）、再帰せずに積んで辿る
  while (work.length !== 0) {
    const x = work.pop() as J;
    if (x === null || typeof x !== "object") continue;
    if (Array.isArray(x)) { for (const y of x) if (y !== null && typeof y === "object") work.push(y); continue; }
    const k = x.k;
    if (merge && k === "case") {
      const keys = new Set<string>();
      const tree: [N, number][] = [[x, 0]];
      work.push(x.e);
      while (tree.length !== 0) {
        const [c, d] = tree.pop()!;
        for (const side of [c.l, c.r]) {
          if (isInner(side)) { tree.push([side, d + 1]); continue; }
          const s = leafKey(side, d + 1);
          if (s !== "" && keys.has(s)) continue;
          keys.add(s);
          work.push(side);
        }
      }
      continue;
    }
    if (k === "block" || k === "scope") n++;
    else if (k === "while" && (x.body as { k?: J } | undefined)?.k === "block") n--;
    else if (k === "call" || k === "fnref") { const f = x.f as number; if (!seen[f]) { seen[f] = 1; work.push(defs[f]); } }
    for (const key in x) { const y = x[key]; if (y !== null && typeof y === "object") work.push(y); }
  }
  return n;
}
console.log(`${count(true)} ${count(false)}`);
