// リリース前の比較の正の一覧 bench/release/matrix.tsv を作る・照合する。手で書かない。
// 源は2つ:
//   bench/httparena/meta.json の tests（entryが出る種目）
//   bench/release/profiles.tsv（本家の profiles.sh の写し〔本家の中の場所は bench/release/upstream.tsv〕。種目ごとの接続数の組と、本家の客の道具）
//   線は bench/release/widths.tsv（同じ版の幅・scripts/benchvals.ts widths --regen が書く）と bench/release/bound.tsv（rps の行の上限の側・手で書く）から作る
// 行 = 種目 × 接続数。行のID = <種目>@<接続数>。
//   node --experimental-strip-types scripts/benchmatrix.ts --regen   本家の作業コピーから profiles.tsv を写し直し、matrix.tsv を作り直す
//   node --experimental-strip-types scripts/benchmatrix.ts --check   matrix.tsv ≡ 生成。本家の作業コピーがあれば profiles.tsv ≡ 本家（無ければその照合だけ飛ばす）
// 本家の作業コピー = $HTTPARENA_UPSTREAM（既定 ~/projects/httparena-upstream）。
import { readFileSync, writeFileSync, existsSync } from "node:fs";
import { createHash } from "node:crypto";
import { cfgOf, readWidths, HIGHER, type Width } from "./benchvals.ts";

const META = "bench/httparena/meta.json";
const PROF = "bench/release/profiles.tsv";
const MATRIX = "bench/release/matrix.tsv";
const UP = process.env.HTTPARENA_UPSTREAM ?? `${process.env.HOME}/projects/httparena-upstream`;
// 本家の中の写す元の場所は bench/release/upstream.tsv に置く（本家のパスをこの本文に書かない — gatememo の言及の抽出がリポジトリのパスと読む）
const upRel = (k: string) => readFileSync("bench/release/upstream.tsv", "utf8").split("\n").map((l) => l.split("\t")).find((c) => c[0] === k)?.[1] ?? "";
const UP_PROF = `${UP}/${upRel("profiles")}`;

type Prof = { profile: string; pipeline: string; reqPerConn: string; conns: string[]; endpoint: string; tool: string };

// 物差しの種類: 本家の採点に合わせる（latency_score.py — 速さを固定する種目はCPU/リクエストと遅れで採点する）
const FIXED = new Set(["latency-1m", "latency-10k", "8gbit"]);
const kindOf = (p: Prof) => (p.endpoint.startsWith("connections-") ? "conn" : FIXED.has(p.endpoint) ? "fixed" : "rps");
// 種類ごとの物差し（判定か記録だけかは線の決め方で分ける）と、決まった線（幅に依らない）
const METRICS: Record<string, string[]> = { rps: ["rps", "inst", "cyc", "mpeak"], fixed: ["cpu", "inst", "mean", "p99"], conn: ["bpc", "cpureq", "p50", "p99"] };
// 種目だけの物差し（値だけを記録する）: json-comp の点は応答のバイトの2乗で割られる
const REC_ONLY: Record<string, string[]> = { "json-comp": ["bpr（応答のバイト）"] };
// 遅れを値だけの記録にする種類: 接続の種目の p50 と p99 は1回の幅が大きい（同じ版の2回で p99 が 53 と 644 µs）
const LAT_REC = new Set(["conn"]);
const FIXED_LINE: Record<string, string[]> = { rps: [], fixed: ["rate>=0.99"], conn: ["held=all"] };
// 定常の p99 で判定する行: 4秒の窓の p99 が始めの区間（クライアントの立ち上がりの遅れ）で決まる行。判定は p99s（始め0.5秒を除く）で行い、
// 窓の全体の p99 と始めの区間の p99h は、始めの区間の遅れの元が分かるまで値だけを記録する
// 幅の中央が5%を越えても線を引く物差し（ユーザー決定 12-19 12:26 — 決まりの例外は行と物差しの名前で書く）: latency-1m の p99s は
// 通しごとに水準が6〜17%動き（元は未特定 — 台帳 F-p99sdrift1）幅が5%を切らないが、記録だけにすると p99 が ms 級になる種類の退行を見る網が無くなる
const WIDE_OK: Record<string, { m: string; note: string }[]> = {
  "latency-1m@1024": [{ m: "p99s", note: "p99s: 通しごとに水準が6〜17%動く（元は未特定 — F-p99sdrift1）・数%の差はこの行では読めない" }],
};
const STEADY_P99 = new Set(["latency-1m@1024", "8gbit@512"]);
// 幅が無い物差しの線（仮）。ここに無い物差しは、幅が無ければ記録だけ
const DEFAULT: Record<string, number> = { rps: 1.0, inst: 1.0, cpu: 1.0, bpc: 1.0 };
const ROW_DEFAULT: Record<string, Record<string, number>> = { "8gbit@512": { mean: 10.0 }, "latency-10k@1024": { mean: 10.0 } };
// この機械での配置の構成（記録の form の頭の語）。HTTP/2 over TLS の種目は h2s・接続の種目は con1m（scripts/con1m.sh）・json は run1（4,096件の本文を POST する形。gcannon 0.15.0 以上）・ほかは cmp3。c1 の構成の行は h2lim-c1
const FORM_H2S = new Set(["baseline-h2", "static-h2"]);
const FORM_OF: Record<string, string> = { json: "run1" };
const C1 = ["baseline-h2c@1024", "json-h2c@1024", "baseline-h2@1024", "static-h2@1024"];
const BOUND = "bench/release/bound.tsv", WIDTHS = "bench/release/widths.tsv";
const tsvRows = (f: string) => existsSync(f) ? readFileSync(f, "utf8").split("\n").filter((l) => l && !l.startsWith("#")).map((l) => l.split("\t")) : [];
const ceil1 = (x: number) => Math.ceil(x * 10 - 1e-9) / 10;

// 線の決め方: 線 = max(幅の中央値 × 2, 1%)・幅が5%を越える物差しは記録だけ・rps は上限の側で決める（bound.tsv）
//   server → 幅から・client / db → −5% の見張り・未確認 → 記録だけ。幅の元の数 n が3未満の物差しと、幅が無く既定の線を使う物差しは注に出す
export function lineOf(id: string, kind: string, form: string, cfg: string, bound: string, W: Map<string, Width>): { line: string; rec: string; note: string } {
  const line = [...FIXED_LINE[kind]], rec: string[] = [], few: string[] = [], none: string[] = [], wideNotes: string[] = [];
  const base = id.split("/")[0];
  const steadyP99 = STEADY_P99.has(base);
  for (const m of METRICS[kind].map((m) => (m === "p99" && steadyP99 ? "p99s" : m))) {
    const w = W.get(`${base}\t${form}\t${cfg}\t${m}`);
    const op = HIGHER.has(m) ? ">=-" : "<=+";
    if (m === "rps" && bound !== "server") {
      if (bound === "client" || bound === "db") line.push("rps>=-5.0%");
      else rec.push(`rps（上限の側が${bound || "未確認"}）`);
      continue;
    }
    if (m === "mpeak") { rec.push("mpeak（線なし）"); continue; }
    if (LAT_REC.has(kind) && (m === "p50" || m === "p99")) { rec.push(`${m}（線なし）`); continue; }
    if (w) {
      if (w.n < 3) few.push(`${m}(n=${w.n})`);
      const wide = WIDE_OK[base]?.find((x) => x.m === m);
      if (w.median > 5 && !wide) { rec.push(`${m}（幅 ${w.median.toFixed(1)}%）`); continue; }
      if (w.median > 5 && wide) wideNotes.push(wide.note);
      line.push(`${m}${op}${ceil1(Math.max(w.median * 2, 1.0)).toFixed(1)}%`);
      continue;
    }
    const d = ROW_DEFAULT[base]?.[m] ?? DEFAULT[m];
    if (d === undefined) { rec.push(`${m}（幅が無い）`); continue; }
    none.push(m); line.push(`${m}${op}${d.toFixed(1)}%`);
  }
  rec.push(...(REC_ONLY[base.split("@")[0]] ?? []));
  if (steadyP99) rec.push("p99（窓の全体）", "p99h（始めの区間・元が未確定）");
  const note = [none.length ? `幅が無い・仮: ${none.join(",")}` : "", few.length ? `幅の元が少ない: ${few.join(",")}` : "", ...wideNotes].filter(Boolean).join("・");
  return { line: line.join(","), rec: rec.join(","), note };
}

// 本家の profiles.sh から PROFILES の行と endpoint_tool の対応を読む
function readUpstream(text: string): Map<string, Prof> {
  const tools: [string[], string][] = [];
  const body = /endpoint_tool\(\)\s*\{([\s\S]*?)\n\}/.exec(text)?.[1];
  if (!body) throw new Error(`${UP_PROF}: endpoint_tool が見つからない`);
  for (const m of body.matchAll(/^\s*([a-z0-9|*-]+)\)\s*echo\s+"([^"]+)"/gm)) tools.push([m[1].split("|"), m[2]]);
  const toolOf = (ep: string) => tools.find(([ks]) => ks.includes(ep))?.[1] ?? tools.find(([ks]) => ks.includes("*"))?.[1] ?? "";
  const out = new Map<string, Prof>();
  for (const m of text.matchAll(/^\s*\[([a-z0-9-]+)\]="([^"]*)"/gm)) {
    const [pipeline, reqPerConn, , conns, endpoint] = m[2].split("|");
    const ep = endpoint === "" ? m[1] : endpoint;
    out.set(m[1], { profile: m[1], pipeline, reqPerConn, conns: conns.split(","), endpoint: ep, tool: toolOf(endpoint) });
  }
  return out;
}

const tests = (): string[] => JSON.parse(readFileSync(META, "utf8")).tests;
const PROF_HEAD = "# profile\tpipeline\treq_per_conn\tconnections\tendpoint\ttool";
const profText = (ps: Prof[]) =>
  "# 本家（HttpArena）の " + upRel("profiles") + " の写し。meta.json の tests の種目だけ。scripts/benchmatrix.ts --regen が書く\n" +
  PROF_HEAD + "\n" + ps.map((p) => [p.profile, p.pipeline, p.reqPerConn, p.conns.join(","), p.endpoint, p.tool].join("\t")).join("\n") + "\n";

function readProf(): Map<string, Prof> {
  const out = new Map<string, Prof>();
  for (const l of readFileSync(PROF, "utf8").split("\n")) {
    if (l === "" || l.startsWith("#")) continue;
    const [profile, pipeline, reqPerConn, conns, endpoint, tool] = l.split("\t");
    out.set(profile, { profile, pipeline, reqPerConn, conns: conns.split(","), endpoint, tool });
  }
  return out;
}

function matrixText(ps: Map<string, Prof>): string {
  const bound = new Map(tsvRows(BOUND).map(([id, b]) => [id, b] as [string, string]));
  const W = readWidths(existsSync(WIDTHS) ? readFileSync(WIDTHS, "utf8") : "");
  const rows: string[] = [];
  for (const t of tests()) {
    const p = ps.get(t);
    if (!p) throw new Error(`${PROF} に種目 ${t} が無い（meta.json の tests にある）。scripts/benchmatrix.ts --regen で写し直す`);
    const k = kindOf(p);
    for (const c of p.conns) {
      const id0 = `${t}@${c}`;
      const cfg = cfgOf({ test: t, conns: c, pipeline: p.pipeline, reqPerConn: p.reqPerConn, endpoint: p.endpoint, tool: p.tool });
      for (const [id, form] of [[id0, k === "conn" ? "con1m" : FORM_OF[t] ?? (FORM_H2S.has(t) ? "h2s" : "cmp3")], ...(C1.includes(id0) ? [[`${id0}/c1`, "h2lim-c1"]] : [])]) {
        const b = k === "rps" ? bound.get(id) ?? "未確認" : "—";
        const l = lineOf(id, k, form, cfg, b, W);
        rows.push([id, t, c, p.pipeline, p.reqPerConn, p.endpoint, p.tool, k, form, cfg, b, l.line, l.rec, l.note].join("\t"));
      }
    }
  }
  return "# リリース前の比較の正の一覧（scripts/benchmatrix.ts --regen が書く・手で書かない）。源 = " + META + " の tests × " + PROF + "・線 = " + WIDTHS + " と " + BOUND + "\n" +
    "# 行の id の /c1 = c1 の構成（サーバー8論理CPU・srv_util = 1.00 の回だけ rps を使う）。form = 記録の構成の頭の語・cfg = 測り方の hash（scripts/benchvals.ts）\n" +
    "# id\ttest\tconns\tpipeline\treq_per_conn\tendpoint\ttool\tkind\tform\tcfg\tbound\tline\trec\tnote\n" + rows.join("\n") + "\n";
}

export const matrixHash = (text: string) => createHash("sha256").update(text).digest("hex").slice(0, 16);

const mode = process.argv[2];
if (mode === "--regen") {
  if (!existsSync(UP_PROF)) { console.error(`benchmatrix: 本家の作業コピーが無い: ${UP_PROF}`); process.exit(2); }
  const up = readUpstream(readFileSync(UP_PROF, "utf8"));
  const ps = tests().map((t) => { const p = up.get(t); if (!p) throw new Error(`本家に種目 ${t} が無い`); return p; });
  writeFileSync(PROF, profText(ps));
  const m = matrixText(readProf());
  writeFileSync(MATRIX, m);
  console.log(`benchmatrix: ${PROF}（${ps.length}種目）と ${MATRIX}（${m.split("\n").filter((l) => l && !l.startsWith("#")).length}行・hash ${matrixHash(m)}）を書いた`);
} else if (mode === "--check") {
  let bad = 0;
  if (existsSync(UP_PROF)) {
    const up = readUpstream(readFileSync(UP_PROF, "utf8"));
    const want = profText(tests().map((t) => up.get(t) ?? { profile: t, pipeline: "?", reqPerConn: "?", conns: ["?"], endpoint: "?", tool: "本家に無い" }));
    if (readFileSync(PROF, "utf8") !== want) { console.log(`benchmatrix: NG — ${PROF} が本家（${UP_PROF}）と違う。scripts/benchmatrix.ts --regen で写し直す`); bad++; }
  } else console.log(`benchmatrix: 本家の作業コピーが無いので、${PROF} と本家の照合は飛ばす（${UP_PROF}）`);
  const m = matrixText(readProf());
  if (!existsSync(MATRIX) || readFileSync(MATRIX, "utf8") !== m) { console.log(`benchmatrix: NG — ${MATRIX} が生成と違う。scripts/benchmatrix.ts --regen で作り直す`); bad++; }
  if (bad) process.exit(1);
  console.log(`benchmatrix: OK — ${MATRIX}（hash ${matrixHash(m)}）`);
} else if (import.meta.url === `file://${process.argv[1]}`) {
  console.error("usage: benchmatrix.ts --regen | --check"); process.exit(2);
}
