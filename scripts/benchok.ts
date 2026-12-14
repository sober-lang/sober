// リリース前の比較の判定: 正の一覧（bench/release/matrix.tsv）の全部の行に、前の版と候補の比較の記録があり、物差しの欄が埋まり、線の内かを見る。
//   node --experimental-strip-types scripts/benchok.ts <前の版> <候補>
//   node --experimental-strip-types scripts/benchok.ts --selftest      判定を試しの記録で照合する（benchsync のゲートが回す）
// 記録 = gitの共通ディレクトリの bench-runs.tsv（BENCH_RUNS で替えられる・scripts/benchruns.ts が書く）。1行 = 比較1回 × 行1つ:
//   日時  base=<40桁>  cand=<40桁>  id=<種目>@<接続数>  tool=  form=  kind=  vals=<欄>=<値>;…  layouts=<配置の数>  matrix=<正の一覧のハッシュ>  src=<生の値の場所>
// 欄の値は線と同じ単位で書く: rps・cpu・mean・bpc・cpureq・p50・p99・mpeak（サーバーの cgroup の memory.peak・記録だけで線なし）= 前の版との比（+1.9%）。rate = 達した速さの比（候補 ÷ 前の版・0.998）。held = all か <保った数>/<本数>。
// 判定（行ごと）:
//   記録 = 前の版・候補・行のID・正の一覧のハッシュが一致する最後の行。候補に記録が無ければ、記録のある first-parent の祖先からの差が CHANGELOG だけのときその祖先の記録を使う
//   道具 = 記録の tool= が正の一覧の道具と一致する（免除 bench/release/waive.tsv の行は、instead の tool= と一致する）
//   線 = 正の一覧の line の各項を満たす。越えた欄は bench/release/accept.tsv の行（ID・前の版・候補・欄・値が一致）があれば満たす
//   rps の行は layouts ≥ 8
// 種目が同じで接続数の違う記録（縮めた実行）は行を満たさない。form= が same でない記録は、最後に一覧で出す（NGにはしない）。
// 出力の頭に行の数と正の一覧のハッシュ。行ごとに「満たす」か「満たさない（理由）」。満たさない行があれば終了コード 1・引数の誤りは 2
import { readFileSync, existsSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { matrixHash } from "./benchmatrix.ts";

const git = (...a: string[]) => execFileSync("git", a, { encoding: "utf8" }).trim();
const tsvText = (t: string) => t.split("\n").filter((l) => l !== "" && !l.startsWith("#")).map((l) => l.split("\t"));
const tsv = (f: string) => existsSync(f) ? tsvText(readFileSync(f, "utf8")) : [];
const kv = (cols: string[]) => Object.fromEntries(cols.map((c) => { const i = c.indexOf("="); return i < 0 ? [c, ""] : [c.slice(0, i), c.slice(i + 1)]; }));

export type Run = { date: string; base: string; cand: string; id: string; tool: string; form: string; kind: string; vals: Record<string, string>; layouts: number; matrix: string; src: string };
export const parseRun = (cols: string[]): Run => {
  const f = kv(cols.slice(1));
  const vals = Object.fromEntries((f.vals ?? "").split(";").filter(Boolean).map((p) => { const i = p.indexOf("="); return [p.slice(0, i), p.slice(i + 1)]; }));
  return { date: cols[0], base: f.base, cand: f.cand, id: f.id, tool: f.tool, form: f.form, kind: f.kind, vals, layouts: Number(f.layouts), matrix: f.matrix, src: f.src };
};
export const runsFile = () => process.env.BENCH_RUNS ?? `${git("rev-parse", "--path-format=absolute", "--git-common-dir")}/bench-runs.tsv`;

// 線の1項: <欄><比較><値>。値の % は比の百分率、無ければそのままの数、all は held の全部
const num = (s: string) => s.endsWith("%") ? Number(s.slice(0, -1)) : Number(s);
function clause(c: string, vals: Record<string, string>): string | null {
  const m = /^([a-z0-9_]+)(>=|<=|=)(.+)$/.exec(c);
  if (!m) return `線の項を読めない（${c}）`;
  const [, k, op, want] = m; const got = vals[k];
  if (got === undefined || got === "") return `欄 ${k} が空`;
  if (op === "=") return got === want ? null : `${k}=${got}（線 ${c}）`;
  const g = num(got), w = num(want);
  if (Number.isNaN(g)) return `欄 ${k} の値を読めない（${got}）`;
  return (op === ">=" ? g >= w : g <= w) ? null : `${k}=${got}（線 ${c}）`;
}

type Row = { id: string; test: string; tool: string; kind: string; line: string };
type Waive = { tool: string; reason: string; approved: string };
type Accept = { id: string; b: string; c: string; metric: string; value: string; approved: string };
export const readRows = (text: string): Row[] => tsvText(text).map(([id, test, , , , , tool, kind, line]) => ({ id, test, tool, kind, line }));
const readWaive = (t: string[][]) => new Map(t.map(([id, instead, reason, approved]) => [id, { tool: kv([instead]).tool, reason, approved }] as [string, Waive]));
const readAccept = (t: string[][]): Accept[] => t.map(([id, b, c, metric, value, , approved]) => ({ id, b, c, metric, value, approved }));

// 候補に記録が無ければ、差が CHANGELOG だけの最も近い記録のある祖先（releaseok.sh と同じ引き継ぎ）
export function resolveCand(cand: string, hasRuns: (c: string) => boolean, ancestors: string[], diff: (a: string) => string[]): { cand: string; note: string } {
  if (hasRuns(cand)) return { cand, note: "" };
  for (const a of ancestors) {
    if (!hasRuns(a)) continue;
    const d = diff(a);
    if (d.length && d.every((f) => /^CHANGELOG(\.ja)?\.md$/.test(f))) return { cand: a, note: `（${cand.slice(0, 12)} は ${a.slice(0, 12)} の記録を引き継ぐ・差は ${d.join(" ")} だけ）` };
    break;
  }
  return { cand, note: "" };
}

// 行ごとの判定。返り値 = 出力の行と、満たさない行のID
export function judge(rows: Row[], runs: Run[], waive: Map<string, Waive>, accept: Accept[], base: string, cand: string, hash: string): { out: string[]; bad: string[] } {
  const out: string[] = [], bad: string[] = [], forms: string[] = [];
  const mineAll = runs.filter((r) => r.base === base && r.cand === cand);
  for (const row of rows) {
    const w = waive.get(row.id), tool = w?.tool ?? row.tool;
    const mine = mineAll.filter((r) => r.id === row.id && r.matrix === hash);
    const r = mine.filter((x) => x.tool === tool).at(-1);
    const why: string[] = [], acc: string[] = [];
    if (!r) {
      const other = mine.length ? `道具が違う記録だけ（${[...new Set(mine.map((x) => x.tool))].join(",")}・求める tool=${tool}）` : "記録が無い";
      const shr = [...new Set(mineAll.filter((x) => x.id !== row.id && x.id.startsWith(`${row.test}@`)).map((x) => x.id))];
      const stale = mineAll.some((x) => x.id === row.id && x.matrix !== hash) ? "・正の一覧のハッシュが違う記録はある" : "";
      why.push(other + (shr.length ? `・縮めた行だけ（${shr.join(" ")}）` : "") + stale);
    } else {
      if (r.kind !== row.kind) why.push(`kind=${r.kind}（正の一覧は ${row.kind}）`);
      if (row.kind === "rps" && !(r.layouts >= 8)) why.push(`layouts=${r.layouts}（8以上が要る）`);
      for (const c of row.line.split(",")) {
        const e = clause(c, r.vals); if (!e) continue;
        const k = /^[a-z0-9_]+/.exec(c)?.[0] ?? c;
        const a = accept.find((x) => x.id === row.id && x.b === base && x.c === cand && x.metric === k && x.value === r.vals[k]);
        if (a) acc.push(`${k}=${r.vals[k]} は承認済み（${a.approved}）`); else why.push(e);
      }
      if (r.form !== "same") forms.push(`  ${row.id}: ${r.form}`);
    }
    const head = w ? `（免除: ${w.reason.slice(0, 40)}… → tool=${tool}・${w.approved}）` : "";
    if (why.length) { bad.push(row.id); out.push(`満たさない ${row.id}: ${why.join("・")}${head}`); }
    else {
      // rps の行のメモリの最大は記録だけ（線なし）: 欄が無い記録は「記録なし」と出す
      const mp = row.kind === "rps" && r!.vals.mpeak === undefined ? " mpeak=記録なし" : "";
      out.push(`満たす ${row.id}: ${Object.entries(r!.vals).map(([k, v]) => `${k}=${v}`).join(" ")}${mp}${acc.length ? "・" + acc.join("・") : ""}${head}`);
    }
  }
  if (forms.length) out.push(`本家と違う形の記録（NGにはしない）:\n${forms.join("\n")}`);
  return { out, bad };
}

// 試しの記録での照合。期待と違えば理由の行を返す
function selftest(): string[] {
  const B = "b".repeat(40), C = "c".repeat(40), P = "a".repeat(40), H = "0123456789abcdef";
  const rows = readRows([
    "r@10\tr\t10\t1\t0\tr\tgc\trps\trps>=-1.0%\t",
    "f@5\tf\t5\t1\t0\tf\tzrk\tfixed\trate>=0.99,cpu<=+1.0%,mean<=+10.0%\t",
    "c@100\tc\t100\t1\t0\tc\tzrk\tconn\theld=all,bpc<=+1.0%\t",
  ].join("\n"));
  const run = (id: string, tool: string, kind: string, vals: string, layouts = 8, cand = C) =>
    parseRun(["2026-12-10_00:00", `base=${B}`, `cand=${cand}`, `id=${id}`, `tool=${tool}`, "form=same", `kind=${kind}`, `vals=${vals}`, `layouts=${layouts}`, `matrix=${H}`, "src=x"]);
  const good = [run("r@10", "gc", "rps", "rps=-0.5%"), run("f@5", "zrk", "fixed", "rate=1.0;cpu=+0.5%;mean=+2.0%"), run("c@100", "gcannon", "conn", "held=all;bpc=+0.3%")];
  const waive = readWaive([["c@100", "tool=gcannon", "代える", "user"]]);
  const cases: [string, Run[], Accept[], string[]][] = [
    ["満たす", good, [], []],
    ["行が無い", good.filter((r) => r.id !== "r@10"), [], ["r@10"]],
    ["縮めた行だけ", [...good.filter((r) => r.id !== "c@100"), run("c@50", "gcannon", "conn", "held=all;bpc=+0.0%")], [], ["c@100"]],
    ["線を越えて承認なし", [good[0], run("f@5", "zrk", "fixed", "rate=1.0;cpu=+1.9%;mean=+2.0%"), good[2]], [], ["f@5"]],
    ["行ごとの線（mean）", [good[0], run("f@5", "zrk", "fixed", "rate=1.0;cpu=+0.5%;mean=+12.0%"), good[2]], [], ["f@5"]],
    ["線を越えて承認あり", [good[0], run("f@5", "zrk", "fixed", "rate=1.0;cpu=+1.9%;mean=+2.0%"), good[2]], [{ id: "f@5", b: B, c: C, metric: "cpu", value: "+1.9%", approved: "user" }], []],
    ["承認の値が違う", [good[0], run("f@5", "zrk", "fixed", "rate=1.0;cpu=+2.5%;mean=+2.0%"), good[2]], [{ id: "f@5", b: B, c: C, metric: "cpu", value: "+1.9%", approved: "user" }], ["f@5"]],
    ["免除の道具でない", [good[0], good[1], run("c@100", "zrk", "conn", "held=all;bpc=+0.3%")], [], ["c@100"]],
    ["配置が8に足りない", [run("r@10", "gc", "rps", "rps=+0.5%", 4), good[1], good[2]], [], ["r@10"]],
    ["欄が空", [good[0], run("f@5", "zrk", "fixed", "rate=1.0;mean=+2.0%"), good[2]], [], ["f@5"]],
  ];
  const fails: string[] = [];
  for (const [name, runs, acc, want] of cases) {
    const got = judge(rows, runs, waive, acc, B, C, H).bad;
    if (got.join(",") !== want.join(",")) fails.push(`${name}: 満たさない行 [${got.join(",")}]（期待 [${want.join(",")}]）`);
  }
  // rps の行のメモリの最大（mpeak）は記録だけ: 欄が無ければ「記録なし」と出し、値が大きくても満たす
  const o1 = judge(rows, good, waive, [], B, C, H);
  if (!o1.out.some((l) => l.startsWith("満たす r@10:") && l.includes("mpeak=記録なし"))) fails.push("mpeak: 欄の無い rps の記録で「記録なし」と出さない");
  const o2 = judge(rows, [run("r@10", "gc", "rps", "rps=-0.5%;mpeak=+25.0%"), good[1], good[2]], waive, [], B, C, H);
  if (o2.bad.length || !o2.out.some((l) => l.startsWith("満たす r@10:") && l.includes("mpeak=+25.0%") && !l.includes("記録なし"))) fails.push("mpeak: 値のある記録を並べないか、線として扱う");
  // 引き継ぎ: 候補 C に記録が無く、祖先 P に記録があって差が CHANGELOG だけなら P / ほかのファイルが混じれば引き継がない
  const has = (c: string) => c === P;
  if (resolveCand(C, has, [P], () => ["CHANGELOG.md", "CHANGELOG.ja.md"]).cand !== P) fails.push("引き継ぎ: CHANGELOG だけの差で祖先の記録を使わない");
  if (resolveCand(C, has, [P], () => ["CHANGELOG.md", "src/x.sober"]).cand !== C) fails.push("引き継ぎ: CHANGELOG のほかの差でも祖先の記録を使う");
  return fails;
}

if (import.meta.url === `file://${process.argv[1]}`) {
  process.chdir(new URL("..", import.meta.url).pathname);
  if (process.argv[2] === "--selftest") {
    const f = selftest();
    f.forEach((l) => console.log(`benchok selftest: NG — ${l}`));
    if (!f.length) console.log("benchok selftest: OK — 判定の照合 10 件・mpeak 2 件・引き継ぎ 2 件");
    process.exit(f.length ? 1 : 0);
  }
  if (process.argv.length !== 4) { console.error("usage: benchok.ts <前の版> <候補> | --selftest"); process.exit(2); }
  const rev = (r: string) => { try { return git("rev-parse", "--verify", `${r}^{commit}`); } catch { console.log(`benchok: NG — コミットが見つからない: ${r}`); process.exit(2); } };
  const base = rev(process.argv[2]), cand0 = rev(process.argv[3]);
  const mtext = readFileSync("bench/release/matrix.tsv", "utf8"), hash = matrixHash(mtext);
  const all = tsv(runsFile()).map(parseRun).filter((r) => r.base === base);
  const { cand, note } = resolveCand(cand0, (c) => all.some((r) => r.cand === c),
    git("rev-list", "--first-parent", "--max-count=50", `${cand0}^`).split("\n").filter(Boolean), (a) => git("diff", "--name-only", a, cand0).split("\n").filter(Boolean));
  const rows = readRows(mtext);
  console.log(`benchok: 行 ${rows.length}・正の一覧 hash ${hash}・前の版 ${base.slice(0, 12)}・候補 ${cand0.slice(0, 12)}${note}`);
  const { out, bad } = judge(rows, all, readWaive(tsv("bench/release/waive.tsv")), readAccept(tsv("bench/release/accept.tsv")), base, cand, hash);
  out.forEach((l) => console.log(l));
  console.log(bad.length ? `benchok: NG — ${bad.length} 行が満たさない` : `benchok: OK — ${rows.length} 行とも満たす`);
  process.exit(bad.length ? 1 : 0);
}
