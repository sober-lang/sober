// リリース前の比較の判定: 正の一覧（bench/release/matrix.tsv）の全部の行に、前の版と候補の測った値の記録があり、判定の物差しが線の内かを見る。
//   node --experimental-strip-types scripts/benchok.ts <前の版> <候補>
//   node --experimental-strip-types scripts/benchok.ts --selftest      判定を試しの記録で照合する（benchsync のゲートが回す）
// 記録 = gitの共通ディレクトリの bench-vals.tsv（BENCH_VALS で替えられる・scripts/benchvals.ts が書く）。前の版の値は記録から読み、候補だけを測る。
// 判定（行ごと）:
//   記録 = 行のID（/c1 の前まで）・cfg（測り方）・form の頭の語が行と一致する、前の版と候補それぞれの記録。cfg は免除（bench/release/waive.tsv）の行なら instead の tool= で測った形の cfg
//   版の値 = 配置ごとの回の平均の中央値（scripts/benchvals.ts versionValue）。比 = 候補 ÷ 前の版 − 1。rate = 達した速さの比（候補の rps ÷ 前の版の rps）・held は候補が全部を保ったか
//   線（line の列）の各項を満たす。越えた欄は bench/release/accept.tsv の行（ID・前の版・候補・欄・値が一致）があれば満たす。記録だけの物差し（rec の列）は値を出すだけ
//   rps を判定する行（c1 でない）は、前の版と候補の両方で配置が8以上。c1 の行の rps は srv_util = 1.00 の回だけを使い、その回が無ければ rps は記録だけ
//   候補に記録が無ければ、記録のある first-parent の祖先からの差が CHANGELOG だけのときその祖先の記録を使う
//   前の版が bench/release/base.tsv の行の commit で、vals の列があれば、前の版の記録は vals のコミットで引く（測った値を引き継いだ版）
// 出力: 行ごとに「判定: 欄=値（線）…」と「記録だけ: 欄=値…」を分けて出す。満たさない行があれば終了コード 1・引数の誤りは 2
import { readFileSync, existsSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { matrixHash } from "./benchmatrix.ts";
import { readRecs, versionValue, cfgOf, measOfLine, type Rec } from "./benchvals.ts";

const git = (...a: string[]) => execFileSync("git", a, { encoding: "utf8" }).trim();
const tsvText = (t: string) => t.split("\n").filter((l) => l !== "" && !l.startsWith("#")).map((l) => l.split("\t"));
const tsv = (f: string) => existsSync(f) ? tsvText(readFileSync(f, "utf8")) : [];
const kv = (cols: string[]) => Object.fromEntries(cols.map((c) => { const i = c.indexOf("="); return i < 0 ? [c, ""] : [c.slice(0, i), c.slice(i + 1)]; }));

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

export type Row = { id: string; test: string; tool: string; kind: string; form: string; cfg: string; line: string; rec: string; cols: string[] };
type Waive = { tool: string; reason: string; approved: string };
type Accept = { id: string; b: string; c: string; metric: string; value: string; approved: string };
export const readRows = (text: string): Row[] => tsvText(text).map((c) => ({ id: c[0], test: c[1], tool: c[6], kind: c[7], form: c[8], cfg: c[9], line: c[11] ?? "", rec: c[12] ?? "", cols: c }));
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

const pct = (a: number, b: number) => { const x = (b / a - 1) * 100; return `${x >= 0 ? "+" : ""}${x.toFixed(1)}%`; };
const keyOf = (c: string) => /^[a-z0-9_]+/.exec(c)?.[0] ?? c;

// 行の欄の値（前の版と候補の記録から）。返り値 = 欄 → 値の文字列・rps を記録だけに回した理由
function rowVals(row: Row, a: Rec[], b: Rec[], metrics: string[]): { vals: Record<string, string>; layouts: number; c1rps: string } {
  const vals: Record<string, string> = {};
  let c1rps = "";
  for (const m of metrics) {
    if (m === "rate") { const va = versionValue(a, "rps"), vb = versionValue(b, "rps"); if (va.n && vb.n) vals.rate = (vb.v / va.v).toFixed(4); continue; }
    if (m === "held") { const hs = b.map((r) => [r.vals.held, r.vals.conns]); if (hs.length) vals.held = hs.every(([h, c]) => h === c) ? "all" : `${Math.min(...hs.map(([h]) => h))}/${hs[0][1]}`; continue; }
    const va = versionValue(a, m), vb = versionValue(b, m);
    if (m === "rps" && row.form.endsWith("c1") && (!va.n || !vb.n)) { c1rps = "srv_util が 1.00 の回が無い"; continue; }
    if (va.n && vb.n) vals[m] = pct(va.v, vb.v);
  }
  const lay = (rs: Rec[]) => new Set(rs.map((r) => r.layout)).size;
  return { vals, layouts: Math.min(lay(a), lay(b)), c1rps };
}

// base = 前の版の記録を引くコミット・accBase = accept.tsv の前の版の列と照らすコミット（base.tsv の vals を使うときだけ違う）
export function judge(rows: Row[], recs: Rec[], waive: Map<string, Waive>, accept: Accept[], base: string, cand: string, accBase = base): { out: string[]; bad: string[] } {
  const out: string[] = [], bad: string[] = [];
  for (const row of rows) {
    const w = waive.get(row.id), tool = w?.tool ?? row.tool;
    const cfg = w ? cfgOf({ ...measOfLine(row.cols), tool }) : row.cfg;
    const base0 = row.id.split("/")[0];
    const sel = (c: string) => recs.filter((r) => r.commit === c && r.id === base0 && r.cfg === cfg && r.fam === row.form);
    const a = sel(base), b = sel(cand);
    const why: string[] = [], acc: string[] = [];
    const head = w ? `（免除: ${w.reason.slice(0, 40)}… → tool=${tool}・${w.approved}）` : "";
    const other = (c: string) => recs.some((r) => r.commit === c && r.id === base0) ? `・同じ行の別の測り方の記録はある` : "";
    if (!a.length) why.push(`前の版の記録が無い（cfg=${cfg}・form=${row.form}${other(base)}）`);
    if (!b.length) why.push(`候補の記録が無い（cfg=${cfg}・form=${row.form}${other(cand)}）`);
    if (why.length) { bad.push(row.id); out.push(`満たさない ${row.id}: ${why.join("・")}${head}`); continue; }
    const lineCl = row.line.split(",").filter(Boolean), recKeys = row.rec.split(",").filter(Boolean).map((x) => keyOf(x));
    const { vals, layouts, c1rps } = rowVals(row, a, b, [...new Set([...lineCl.map(keyOf), ...recKeys])]);
    const judged: string[] = [], recOnly: string[] = recKeys.filter((k) => vals[k] !== undefined).map((k) => `${k}=${vals[k]}`);
    for (const c of lineCl) {
      const k = keyOf(c);
      if (k === "rps" && c1rps) { recOnly.push(`rps（${c1rps}）`); continue; }
      const e = clause(c, vals);
      judged.push(`${k}=${vals[k] ?? "—"}（${c}）`);
      if (!e) continue;
      const ac = accept.find((x) => x.id === row.id && x.b === accBase && x.c === cand && x.metric === k && x.value === vals[k]);
      if (ac) acc.push(`${k}=${vals[k]} は承認済み（${ac.approved}）`); else why.push(e);
    }
    if (row.kind === "rps" && !row.form.endsWith("c1") && lineCl.some((c) => keyOf(c) === "rps") && layouts < 8) why.push(`配置 ${layouts}（8以上が要る）`);
    const body = `判定: ${judged.join(" ") || "なし"}・記録だけ: ${recOnly.join(" ") || "なし"}${acc.length ? "・" + acc.join("・") : ""}${head}`;
    if (why.length) { bad.push(row.id); out.push(`満たさない ${row.id}: ${why.join("・")}・${body}`); }
    else out.push(`満たす ${row.id}: ${body}`);
  }
  return { out, bad };
}

// 試しの記録での照合。期待と違えば理由の行を返す
function selftest(): string[] {
  const B = "b".repeat(40), C = "c".repeat(40), P = "a".repeat(40);
  const mrow = (id: string, kind: string, form: string, line: string, rec: string, tool = "gc") => {
    const [t, c] = id.split("/")[0].split("@"); const cols = [id, t, c, "1", "0", t, tool, kind, form];
    const cfg = cfgOf(measOfLine(cols));
    return { id, test: t, tool, kind, form, cfg, line, rec, cols: [...cols, cfg, "server", line, rec, ""] } as Row;
  };
  const rows = [mrow("r@10", "rps", "cmp3", "rps>=-1.0%,inst<=+1.0%", "cyc,mpeak"), mrow("f@5", "fixed", "cmp3", "rate>=0.99,cpu<=+1.0%,p99s<=+5.0%", "mean,p99,p99h", "zrk"),
    mrow("c@100", "conn", "con1m", "held=all,bpc<=+1.0%", "cpureq", "zrk"), mrow("h@20/c1", "rps", "h2lim-c1", "rps>=-1.0%,inst<=+1.0%", "")];
  const cfg = (id: string, tool?: string) => { const r = rows.find((x) => x.id === id)!; return tool ? cfgOf({ ...measOfLine(r.cols), tool }) : r.cfg; };
  let n = 0;
  const rec = (commit: string, id: string, form: string, vals: string, layout = String(n % 8 + 1), c = cfg(id.includes("@20") ? "h@20/c1" : id)) =>
    ({ date: "", commit, id: id.split("/")[0], layout: (n++, layout), rep: "1", form, fam: form.split(":")[0], cfg: c, vals: Object.fromEntries(vals.split(";").map((p) => { const i = p.indexOf("="); return [p.slice(0, i), +p.slice(i + 1)]; })), src: "x", line: "" }) as Rec;
  const eight = (commit: string, vals: string) => Array.from({ length: 8 }, (_, i) => rec(commit, "r@10", "cmp3:x", vals, String(i + 1)));
  const fixed = (commit: string, cpu: number, rps = 1000, p99s = 100, p99 = 200) => [rec(commit, "f@5", "cmp3:x", `rps=${rps};rate_ratio=1;user_us=${cpu};sys_us=0;mean=10;p99s=${p99s};p99=${p99};p99h=1000`, "1", cfg("f@5"))];
  const conn = (commit: string, mem: number, held = 100) => [rec(commit, "c@100", "con1m:x", `held=${held};conns=100;mem_kib=${mem};cpu_usec=10;n=10`, "1", cfg("c@100"))];
  const c1 = (commit: string, rps: number, util: number) => [rec(commit, "h@20/c1", "h2lim-c1:x", `rps=${rps};ins/req=100;cyc/req=50;srv_util=${util}`, "1")];
  const base = [...eight(B, "rps=1000;inst_u=100;cyc_u=50"), ...fixed(B, 10), ...conn(B, 1000), ...c1(B, 1000, 1)];
  const good = [...base, ...eight(C, "rps=1000;inst_u=100;cyc_u=60"), ...fixed(C, 10), ...conn(C, 1000), ...c1(C, 1000, 1)];
  const without = (id: string, commit = C) => good.filter((r) => !(r.commit === commit && r.id === id.split("/")[0]));
  const waive = readWaive([]);
  const cases: [string, Rec[], Accept[], string[], Map<string, Waive>?][] = [
    ["満たす（記録だけの cyc は +20% でも満たす）", good, [], []],
    ["候補の記録が無い", without("r@10"), [], ["r@10"]],
    ["前の版の記録が無い", without("r@10", B), [], ["r@10"]],
    ["cfg が違う記録を選ばない", [...without("r@10"), ...eight(C, "rps=1000;inst_u=100;cyc_u=50").map((r) => ({ ...r, cfg: "deadbeef" }))], [], ["r@10"]],
    ["form の系統が違う記録を選ばない", [...without("r@10"), ...eight(C, "rps=1000;inst_u=100;cyc_u=50").map((r) => ({ ...r, fam: "h2s" }))], [], ["r@10"]],
    ["線を越えて承認なし", [...without("f@5"), ...fixed(C, 10.2)], [], ["f@5"]],
    ["線を越えて承認あり", [...without("f@5"), ...fixed(C, 10.2)], [{ id: "f@5", b: B, c: C, metric: "cpu", value: "+2.0%", approved: "user" }], []],
    ["承認の値が違う", [...without("f@5"), ...fixed(C, 10.3)], [{ id: "f@5", b: B, c: C, metric: "cpu", value: "+2.0%", approved: "user" }], ["f@5"]],
    ["rate = 候補の rps ÷ 前の版の rps（rate_ratio ではない）", [...without("f@5"), ...fixed(C, 10, 980)], [], ["f@5"]],
    ["定常の p99s で判定する（窓の全体の p99 は記録だけ）", [...without("f@5"), ...fixed(C, 10, 1000, 100, 400)], [], []],
    ["定常の p99s が線を越える", [...without("f@5"), ...fixed(C, 10, 1000, 106)], [], ["f@5"]],
    ["配置が8に足りない", [...without("r@10"), ...eight(C, "rps=1000;inst_u=100;cyc_u=50").slice(0, 4)], [], ["r@10"]],
    ["接続を全部保てない", [...without("c@100"), ...conn(C, 1000, 90)], [], ["c@100"]],
    ["c1: srv_util < 1.00 の回の rps は判定しない", [...without("h@20/c1"), ...c1(C, 500, 0.8)], [], []],
    ["c1: srv_util = 1.00 の回の rps は判定する", [...without("h@20/c1"), ...c1(C, 500, 1)], [], ["h@20/c1"]],
    ["免除: instead の道具の cfg の記録を使う", [...without("c@100"), ...conn(C, 1000).map((r) => ({ ...r, cfg: cfg("c@100", "gcannon") })), ...conn(B, 1000).map((r) => ({ ...r, cfg: cfg("c@100", "gcannon") }))],
      [], [], readWaive([["c@100", "tool=gcannon", "代える", "user"]])],
  ];
  const fails: string[] = [];
  for (const [name, recs, acc, want, wv] of cases) {
    const got = judge(rows, recs, wv ?? waive, acc, B, C).bad;
    if (got.join(",") !== want.join(",")) fails.push(`${name}: 満たさない行 [${got.join(",")}]（期待 [${want.join(",")}]）`);
  }
  // base.tsv の vals: 記録は B で引き、accept.tsv は版のコミット P で照らす
  if (judge(rows, [...without("f@5"), ...fixed(C, 10.2)], waive, [{ id: "f@5", b: P, c: C, metric: "cpu", value: "+2.0%", approved: "user" }], B, C, P).bad.length) fails.push("vals: accept.tsv を版のコミットで照らさない");
  const o = judge(rows, good, waive, [], B, C).out.find((l) => l.startsWith("満たす r@10:")) ?? "";
  if (!(o.includes("判定: rps=+0.0%（rps>=-1.0%）") && o.includes("記録だけ: cyc=+20.0%"))) fails.push(`出力: 判定と記録だけを分けて出さない（${o}）`);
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
    if (!f.length) console.log("benchok selftest: OK — 判定の照合 16 件・vals 1 件・出力 1 件・引き継ぎ 2 件");
    process.exit(f.length ? 1 : 0);
  }
  if (process.argv.length !== 4) { console.error("usage: benchok.ts <前の版> <候補> | --selftest"); process.exit(2); }
  const rev = (r: string) => { try { return git("rev-parse", "--verify", `${r}^{commit}`); } catch { console.log(`benchok: NG — コミットが見つからない: ${r}`); process.exit(2); } };
  const base0 = rev(process.argv[2]), cand0 = rev(process.argv[3]);
  const bv = tsv("bench/release/base.tsv").find((c) => c[1] === base0 && c[2]);
  const base = bv ? rev(bv[2]) : base0;
  const mtext = readFileSync("bench/release/matrix.tsv", "utf8");
  const recs = readRecs();
  const { cand, note } = resolveCand(cand0, (c) => recs.some((r) => r.commit === c),
    git("rev-list", "--first-parent", "--max-count=50", `${cand0}^`).split("\n").filter(Boolean), (a) => git("diff", "--name-only", a, cand0).split("\n").filter(Boolean));
  const rows = readRows(mtext);
  console.log(`benchok: 行 ${rows.length}・正の一覧 hash ${matrixHash(mtext)}・前の版 ${base0.slice(0, 12)}${bv ? `（値は ${base.slice(0, 12)} の記録・base.tsv の vals）` : ""}・候補 ${cand0.slice(0, 12)}${note}`);
  const { out, bad } = judge(rows, recs, readWaive(tsv("bench/release/waive.tsv")), readAccept(tsv("bench/release/accept.tsv")), base, cand, base0);
  out.forEach((l) => console.log(l));
  console.log(bad.length ? `benchok: NG — ${bad.length} 行が満たさない` : `benchok: OK — ${rows.length} 行とも満たす`);
  process.exit(bad.length ? 1 : 0);
}
