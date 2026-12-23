// 測った値の記録（gitの共通ディレクトリの bench-vals.tsv・追記だけ）を読む・足す・同じ版の幅を出す。リリース前の比較（scripts/benchok.ts）はこの記録を直接読む。
//   node --experimental-strip-types scripts/benchvals.ts rec <commit40> <版の名前> <form> <ファイル…>   比較の台本（cmp3・h2s・h2lim）の出力の行を記録へ足す
//       行の頭に <版の名前> を含み rps= のある行を読む。配置と回は1語目の @<配置>-<回>。環境変数 ID=<種目>@<接続数> で行のIDを決められる
//       cfg は今の正の一覧（bench/release/matrix.tsv）の行の測り方から。正の一覧に無い行は断る
//   node --experimental-strip-types scripts/benchvals.ts backfill <正の一覧のコミット>   cfg の無い行に、そのコミットの matrix.tsv の行の cfg を埋めた写しを作る（元は書き換えない）
//   node --experimental-strip-types scripts/benchvals.ts swap <写し>                     写しを記録と入れ替える。元は bench-vals.tsv.pre-<日時> として残す
//   node --experimental-strip-types scripts/benchvals.ts widths [--regen]               同じ版の幅（bench/release/widths.tsv の形）を出す・--regen で書く
//   node --experimental-strip-types scripts/benchvals.ts cmp <旧> <新> [欄,…]            2つの版を行（id）と構成（form）ごとに並べる（前方一致）
// 1行 = 日時 commit= id= layout= rep= form= cfg= vals=<欄>=<値>;… src=。
// cfg = 行の測り方（種目・接続数・pipeline・req_per_conn・endpoint・道具）のhashの8桁。線と注は入れない（線を変えても記録は引き継ぐ）。
// form = この機械での配置の構成（頭の語 cmp3・h2s・h2lim-c1 などを構成の系統として比べる）。
import { readFileSync, writeFileSync, appendFileSync, existsSync, renameSync, copyFileSync } from "node:fs";
import { createHash } from "node:crypto";
import { execFileSync } from "node:child_process";

const git = (...a: string[]) => execFileSync("git", a, { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }).trim();
export const valsFile = () => process.env.BENCH_VALS ?? `${git("rev-parse", "--path-format=absolute", "--git-common-dir")}/bench-vals.tsv`;
export const WIDTHS = "bench/release/widths.tsv";

export type Meas = { test: string; conns: string; pipeline: string; reqPerConn: string; endpoint: string; tool: string };
export const cfgOf = (m: Meas) => createHash("sha256").update([m.test, m.conns, m.pipeline, m.reqPerConn, m.endpoint, m.tool].join("\t")).digest("hex").slice(0, 8);
// matrix.tsv の行から測り方を読む（列: id test conns pipeline req_per_conn endpoint tool …）
export const measOfLine = (c: string[]): Meas => ({ test: c[1], conns: c[2], pipeline: c[3], reqPerConn: c[4], endpoint: c[5], tool: c[6] });
export const matrixCfg = (text: string) => new Map(text.split("\n").filter((l) => l && !l.startsWith("#")).map((l) => l.split("\t")).filter((c) => !c[0].includes("/")).map((c) => [c[0], cfgOf(measOfLine(c))] as [string, string]));

export type Rec = { date: string; commit: string; id: string; layout: string; rep: string; form: string; fam: string; cfg: string; vals: Record<string, number>; src: string; line: string };
// 値の単位: 末尾 us はマイクロ秒・ms はミリ秒（マイクロ秒に直す）
const num = (v: string) => /us$/.test(v) ? +v.slice(0, -2) : /ms$/.test(v) ? +v.slice(0, -2) * 1000 : +v;
export function parseRec(line: string): Rec {
  const c = line.split("\t"), o: Record<string, string> = {};
  for (const x of c.slice(1)) { const i = x.indexOf("="); o[x.slice(0, i)] = x.slice(i + 1); }
  const vals = Object.fromEntries((o.vals ?? "").split(";").filter(Boolean).map((kv) => { const i = kv.indexOf("="); return [kv.slice(0, i), num(kv.slice(i + 1))]; }));
  return { date: c[0], commit: o.commit, id: o.id, layout: o.layout, rep: o.rep, form: o.form, fam: (o.form ?? "").split(":")[0], cfg: o.cfg ?? "", vals, src: o.src, line };
}
export const readRecs = (f = valsFile()): Rec[] => existsSync(f) ? readFileSync(f, "utf8").split("\n").filter(Boolean).map(parseRec) : [];

// 物差し（記録の欄の名前の違いをまとめる: cmp3 は inst_u・cyc_u・user_us、c1 は ins/req・cyc/req・user_us/req、run1 は inst_u/req・cyc_u/req・rss_hwm_kb）
export const METRIC: Record<string, (v: Record<string, number>) => number> = {
  rps: (v) => v.rps,
  inst: (v) => v.inst_u ?? v["ins/req"] ?? v["inst_u/req"],
  cyc: (v) => v.cyc_u ?? v["cyc/req"] ?? v["cyc_u/req"],
  cpu: (v) => (v.user_us ?? v["user_us/req"]) + (v.sys_us ?? v["sys_us/req"]),
  mean: (v) => v.mean, p50: (v) => v.p50, p99: (v) => v.p99, mpeak: (v) => v.mpeak ?? v.rss_hwm_kb,
  // json-comp の応答1つのバイト（ヘッダと本文・要求の巡回の平均）。本家の点は rps ×（最小のバイト ÷ 自分のバイト）の2乗
  bpr: (v) => v.bpr,
  // zrk の種目: p99s = 始め0.5秒を除いた定常の p99・p99h = 始め0.5秒の区間ごとの p99 の最大（cmp3.ts）
  p99s: (v) => v.p99s, p99h: (v) => v.p99h,
  rate: (v) => v.rate_ratio, bpc: (v) => v.mem_kib / v.held, cpureq: (v) => v.cpu_usec / v.n,
};
// 値が大きいほど良い物差し（ほかは小さいほど良い）
export const HIGHER = new Set(["rps", "rate"]);
// c1 の構成の rps は、サーバーが上限に届いた回（srv_util = 1.00）だけを使う
export const usable = (r: Rec, m: string) => !(m === "rps" && r.fam.endsWith("c1") && !(r.vals.srv_util >= 1));

const med = (x: number[]) => { const s = [...x].sort((a, b) => a - b), n = s.length; return n % 2 ? s[(n - 1) / 2] : (s[n / 2 - 1] + s[n / 2]) / 2; };
const avg = (x: number[]) => x.reduce((s, y) => s + y, 0) / x.length;
// 版の値 = 配置ごとの回の平均の中央値。n = 値のある配置の数
export function versionValue(rs: Rec[], m: string): { v: number; n: number } {
  const by: Record<string, number[]> = {};
  for (const r of rs) { if (!usable(r, m)) continue; const x = METRIC[m](r.vals); if (Number.isFinite(x)) (by[r.layout] ??= []).push(x); }
  const ls = Object.values(by).map(avg);
  return { v: ls.length ? med(ls) : NaN, n: ls.length };
}

// 同じ版の幅: 繰り返しのある（版・配置）ごとの (最大 − 最小) ÷ 平均（%）。キー = id・構成の系統・cfg
export function widthsOf(recs: Rec[]): Map<string, Record<string, number[]>> {
  const g = new Map<string, Rec[]>();
  for (const r of recs) { if (!r.cfg || r.cfg === "-") continue; const k = `${r.id}\t${r.fam}\t${r.cfg}\t${r.commit}\t${r.layout}`; g.set(k, [...(g.get(k) ?? []), r]); }
  const out = new Map<string, Record<string, number[]>>();
  for (const [k, rs] of g) {
    const key = k.split("\t").slice(0, 3).join("\t");
    for (const m of Object.keys(METRIC)) {
      const x = rs.filter((r) => usable(r, m)).map((r) => METRIC[m](r.vals)).filter(Number.isFinite);
      if (x.length < 2) continue;
      const o = out.get(key) ?? {}; (o[m] ??= []).push((Math.max(...x) - Math.min(...x)) / avg(x) * 100); out.set(key, o);
    }
  }
  return out;
}
export function widthsText(recs: Rec[]): string {
  const rows: string[] = [];
  for (const [k, ms] of [...widthsOf(recs)].sort(([a], [b]) => a < b ? -1 : 1))
    for (const [m, w] of Object.entries(ms)) rows.push([k, m, med(w).toFixed(2), Math.max(...w).toFixed(2), w.length].join("\t"));
  return "# 同じ版の幅（scripts/benchvals.ts widths --regen が bench-vals.tsv から書く・手で書かない）。幅 = 繰り返しのある（版・配置）ごとの (最大 − 最小) ÷ 平均 の中央値と最大（%）・n = その（版・配置）の数\n" +
    "# id\tform\tcfg\tmetric\tmedian\tmax\tn\n" + rows.join("\n") + "\n";
}
export type Width = { median: number; max: number; n: number };
export const readWidths = (text: string) => new Map(text.split("\n").filter((l) => l && !l.startsWith("#")).map((l) => l.split("\t"))
  .map(([id, form, cfg, m, a, b, n]) => [`${id}\t${form}\t${cfg}\t${m}`, { median: +a, max: +b, n: +n }] as [string, Width]));

function rec(commit: string, ver: string, form: string, files: string[]) {
  const cfgs = matrixCfg(readFileSync("bench/release/matrix.tsv", "utf8"));
  const f = valsFile();
  const key = (r: Rec) => [r.commit, r.id, r.layout, r.rep, r.form, r.src].join("\t");
  const have = new Set(readRecs(f).map(key));
  const now = new Date().toISOString().slice(0, 19);
  let n = 0, add = 0, skip = 0, bad = 0;
  for (const file of files) for (const l of readFileSync(file, "utf8").split("\n")) {
    if (!l.includes(ver) || !/rps=/.test(l)) continue;
    const kv = Object.fromEntries([...l.matchAll(/([a-z][a-z0-9_\/]*)=([\d.]+(?:us|ms)?)/g)].map((m) => [m[1], m[2]]));
    const w = l.split(/\s+/);
    const prof = process.env.ID ? process.env.ID.split("@")[0] : w[0].startsWith("c1") ? ({ bh2c: "baseline-h2c", bh2: "baseline-h2", jh2c: "json-h2c", st: "static-h2" } as Record<string, string>)[w[1]] : w[1];
    const conns = process.env.ID ? process.env.ID.split("@")[1] : kv.c ?? "1024";
    const m = /@(\d)-(\d+)(?:-(\d+))?/.exec(w[0]); const layout = m ? m[1] : "1"; const rep = m ? (m[3] ?? m[2]) : String(++n);
    const id = `${prof}@${conns}`, cfg = cfgs.get(id);
    if (!cfg) { console.error(`benchvals: 断った — 行 ${id} は正の一覧に無い: ${l.slice(0, 100)}`); bad++; continue; }
    const vals = Object.entries(kv).filter(([k]) => k !== "c").map(([k, v]) => `${k}=${v}`).join(";");
    const r = { commit, id, layout, rep, form, src: file } as Rec;
    if (have.has(key(r))) { skip++; continue; }
    have.add(key(r));
    appendFileSync(f, [now, `commit=${commit}`, `id=${id}`, `layout=${layout}`, `rep=${rep}`, `form=${form}`, `cfg=${cfg}`, `vals=${vals}`, `src=${file}`].join("\t") + "\n");
    add++;
  }
  console.log(`benchvals rec: ${files.length} ファイル・足した ${add} 行・既にあった ${skip} 行・断った ${bad} 行 → ${f}`);
  if (bad) process.exit(1);
}

// cfg の無い行に cfg を埋める。cfg は列の form= の後ろに置く（rec が書く形と同じ）
function backfill(ref: string) {
  const f = valsFile(), cfgs = matrixCfg(git("show", `${ref}:bench/release/matrix.tsv`));
  const out = `${f}.cfg-${new Date().toISOString().slice(0, 19).replace(/[-:]/g, "").replace("T", "-")}`;
  const lines = readFileSync(f, "utf8").split("\n").filter(Boolean);
  const per: Record<string, number> = {};
  const res = lines.map((l) => {
    const r = parseRec(l);
    if (r.cfg) return l;
    const cfg = cfgs.get(r.id) ?? "-";
    per[cfg === "-" ? `正の一覧に無い ${r.id}` : "埋めた"] = (per[cfg === "-" ? `正の一覧に無い ${r.id}` : "埋めた"] ?? 0) + 1;
    const c = l.split("\t"), i = c.findIndex((x) => x.startsWith("form="));
    return [...c.slice(0, i + 1), `cfg=${cfg}`, ...c.slice(i + 1)].join("\t");
  });
  writeFileSync(out, res.join("\n") + "\n");
  console.log(`benchvals backfill: ${lines.length} 行 → ${out}（${res.length} 行）・正の一覧 ${ref}`);
  for (const [k, n] of Object.entries(per).sort()) console.log(`  ${k}: ${n}`);
}
function swap(copy: string) {
  const f = valsFile(), a = readFileSync(f, "utf8").split("\n").filter(Boolean), b = readFileSync(copy, "utf8").split("\n").filter(Boolean);
  if (a.length !== b.length) { console.error(`benchvals swap: 行の数が違う（記録 ${a.length}・写し ${b.length}）。入れ替えない`); process.exit(1); }
  const bak = `${f}.pre-${new Date().toISOString().slice(0, 19).replace(/[-:]/g, "").replace("T", "-")}`;
  copyFileSync(f, bak); renameSync(copy, f);
  console.log(`benchvals swap: ${f} を写しと入れ替えた（${b.length} 行）・元 → ${bak}`);
}

function cmp(a: string, b: string, fl?: string) {
  const F = (fl ?? "rps,inst,cyc,cpu,p99,mean,mpeak").split(",");
  const all = readRecs(), A = all.filter((r) => r.commit.startsWith(a)), B = all.filter((r) => r.commit.startsWith(b));
  const keys = [...new Set([...A, ...B].map((r) => `${r.id}\t${r.form}`))].sort();
  for (const k of keys) {
    const [id, form] = k.split("\t");
    const ra = A.filter((r) => r.id === id && r.form === form), rb = B.filter((r) => r.id === id && r.form === form);
    const out: string[] = [];
    for (const m of F) {
      const va = versionValue(ra, m), vb = versionValue(rb, m);
      if (!va.n && !vb.n) continue;
      const fmt = (x: number) => Number.isFinite(x) ? String(+x.toFixed(1)) : "—";
      out.push(`${m} ${fmt(va.v)} → ${fmt(vb.v)}（${va.n && vb.n ? ((vb.v / va.v - 1) * 100).toFixed(2) + "%" : "—"}）`);
    }
    if (out.length) console.log(`${id} [${form}] 配置 旧${new Set(ra.map((r) => r.layout)).size} 新${new Set(rb.map((r) => r.layout)).size}: ${out.join(" | ")}`);
  }
}

if (import.meta.url === `file://${process.argv[1]}`) {
  process.chdir(new URL("..", import.meta.url).pathname);
  const [cmd, ...a] = process.argv.slice(2);
  if (cmd === "rec" && a.length >= 4) rec(a[0], a[1], a[2], a.slice(3));
  else if (cmd === "backfill" && a.length === 1) backfill(a[0]);
  else if (cmd === "swap" && a.length === 1) swap(a[0]);
  else if (cmd === "widths") { const t = widthsText(readRecs()); if (a[0] === "--regen") { writeFileSync(WIDTHS, t); console.log(`benchvals widths: ${WIDTHS}（${t.split("\n").filter((l) => l && !l.startsWith("#")).length} 行）を書いた`); } else process.stdout.write(t); }
  else if (cmd === "cmp" && a.length >= 2) cmp(a[0], a[1], a[2]);
  else { console.error("usage: benchvals.ts rec <commit40> <版の名前> <form> <ファイル…> | backfill <コミット> | swap <写し> | widths [--regen] | cmp <旧> <新> [欄,…]"); process.exit(2); }
}
