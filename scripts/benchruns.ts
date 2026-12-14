// 比較の記録（gitの共通ディレクトリの bench-runs.tsv・形は scripts/benchok.ts の頭）を足す・持ち運ぶ。
//   node --experimental-strip-types scripts/benchruns.ts import [ファイル（既定 標準入力）]   行を照合してから記録へ足す（比較の台本はこの口で書く）
//   node --experimental-strip-types scripts/benchruns.ts export <前の版> <候補>             その組の行を標準出力へ（リリースの判定に使った記録を残す・別の機械へ運ぶ）
// import の照合: 11列・日時・base= と cand= が40桁でこのリポジトリにある・id= が正の一覧の行・kind= がその行と一致・tool= と form= が空でない・
// vals= が <欄>=<値> の並び・layouts= が数・matrix= が16桁・src= が空でない。同じ行が既にあれば足さない。終了コード: 0 = OK・1 = 断った行がある・2 = 引数の誤り
import { readFileSync, appendFileSync, existsSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { parseRun, runsFile } from "./benchok.ts";

process.chdir(new URL("..", import.meta.url).pathname);
const git = (...a: string[]) => execFileSync("git", a, { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }).trim();
const has = (c: string) => { try { git("cat-file", "-e", `${c}^{commit}`); return true; } catch { return false; } };
const runs = runsFile();
const lines = (t: string) => t.split("\n").filter((l) => l !== "" && !l.startsWith("#"));
const [cmd, a1, a2] = process.argv.slice(2);

if (cmd === "import") {
  const kinds = new Map(lines(readFileSync("bench/release/matrix.tsv", "utf8")).map((l) => { const c = l.split("\t"); return [c[0], c[7]]; }));
  const have = new Set(existsSync(runs) ? lines(readFileSync(runs, "utf8")) : []);
  let n = 0, bad = 0, seen = 0;
  for (const l of lines(readFileSync(a1 && a1 !== "-" ? a1 : 0, "utf8"))) {
    seen++;
    const c = l.split("\t"); const r = parseRun(c);
    const why =
      c.length !== 11 ? `列の数が ${c.length}（11列）` :
      !/^\d{4}-\d\d-\d\d[_T]\d\d:\d\d(:\d\d)?$/.test(r.date) ? `日時の形が違う（${r.date}）` :
      !/^[0-9a-f]{40}$/.test(r.base ?? "") || !/^[0-9a-f]{40}$/.test(r.cand ?? "") ? "base= と cand= は40桁" :
      !has(r.base) || !has(r.cand) ? "base= か cand= のコミットがこのリポジトリに無い" :
      !kinds.has(r.id) && !/^[a-z0-9-]+@\d+$/.test(r.id ?? "") ? `id= の形が違う（${r.id}）` :
      kinds.has(r.id) && kinds.get(r.id) !== r.kind ? `kind=${r.kind}（正の一覧の ${r.id} は ${kinds.get(r.id)}）` :
      !r.tool || !r.form ? "tool= か form= が空" :
      !Object.keys(r.vals).length ? "vals= が空" :
      Number.isNaN(r.layouts) ? "layouts= が数でない" :
      !/^[0-9a-f]{16}$/.test(r.matrix ?? "") ? "matrix= は16桁" :
      !r.src ? "src= が空" : "";
    if (why) { console.error(`benchruns: 断った — ${why}: ${l.slice(0, 120)}`); bad++; continue; }
    if (have.has(l)) continue;
    appendFileSync(runs, l + "\n"); have.add(l); n++;
  }
  console.log(`benchruns: ${seen} 行のうち ${n} 行を足した → ${runs}`);
  if (!seen) { console.error("benchruns: 入力に行が無い"); process.exit(1); }
  process.exit(bad ? 1 : 0);
} else if (cmd === "export" && a1 && a2) {
  const b = git("rev-parse", a1), c = git("rev-parse", a2);
  const out = existsSync(runs) ? lines(readFileSync(runs, "utf8")).filter((l) => { const r = parseRun(l.split("\t")); return r.base === b && r.cand === c; }) : [];
  if (!out.length) { console.error(`benchruns: ${b.slice(0, 12)} → ${c.slice(0, 12)} の記録が無い（${runs}）`); process.exit(1); }
  console.log(out.join("\n"));
} else {
  console.error("usage: benchruns.ts import [ファイル] | export <前の版> <候補>"); process.exit(2);
}
