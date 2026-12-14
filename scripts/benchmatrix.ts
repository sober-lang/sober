// リリース前の比較の正の一覧 bench/release/matrix.tsv を作る・照合する。手で書かない。
// 源は2つ:
//   bench/httparena/meta.json の tests（entryが出る種目）
//   bench/release/profiles.tsv（本家の profiles.sh の写し〔本家の中の場所は bench/release/upstream.tsv〕。種目ごとの接続数の組と、本家の客の道具）
// 行 = 種目 × 接続数。行のID = <種目>@<接続数>。
//   node --experimental-strip-types scripts/benchmatrix.ts --regen   本家の作業コピーから profiles.tsv を写し直し、matrix.tsv を作り直す
//   node --experimental-strip-types scripts/benchmatrix.ts --check   matrix.tsv ≡ 生成。本家の作業コピーがあれば profiles.tsv ≡ 本家（無ければその照合だけ飛ばす）
// 本家の作業コピー = $HTTPARENA_UPSTREAM（既定 ~/projects/httparena-upstream）。
import { readFileSync, writeFileSync, existsSync } from "node:fs";
import { createHash } from "node:crypto";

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
const LINE: Record<string, string> = { rps: "rps>=-1.0%", fixed: "rate>=0.99,cpu<=+1.0%", conn: "held=all,bpc<=+1.0%" };
// 行ごとに足す線と注記（キー = 行のID）。fixed の平均の遅れは、同じ版どうしの幅が小さい行だけに線を引く
const ROW_LINE: Record<string, string> = { "8gbit@512": "mean<=+10.0%", "latency-10k@1024": "mean<=+10.0%" };
const ROW_NOTE: Record<string, string> = { "latency-1m@1024": "meanは記録だけ（同じ版どうしの幅が数百倍）" };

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
  const rows: string[] = [];
  for (const t of tests()) {
    const p = ps.get(t);
    if (!p) throw new Error(`${PROF} に種目 ${t} が無い（meta.json の tests にある）。scripts/benchmatrix.ts --regen で写し直す`);
    const k = kindOf(p);
    for (const c of p.conns) {
      const id = `${t}@${c}`;
      rows.push([id, t, c, p.pipeline, p.reqPerConn, p.endpoint, p.tool, k, [LINE[k], ROW_LINE[id]].filter(Boolean).join(","), ROW_NOTE[id] ?? ""].join("\t"));
    }
  }
  return "# リリース前の比較の正の一覧（scripts/benchmatrix.ts --regen が書く・手で書かない）。源 = " + META + " の tests × " + PROF + "\n" +
    "# id\ttest\tconns\tpipeline\treq_per_conn\tendpoint\ttool\tkind\tline\tnote\n" + rows.join("\n") + "\n";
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
