// resilience の記録（gitの共通ディレクトリの res-runs.tsv・RES_RUNS で替えられる）を足す・持ち運ぶ・並べる。記録だけで、合否の線は引かない。
//   node --experimental-strip-types scripts/resruns.ts add <版> <resilienceのJSON> [where]   JSONの攻撃のうち正の一覧（bench/release/resattacks.tsv）にあるものを1攻撃1行で足す。where = upstream（既定・本家のハーネス）か local（手元の客の写し）
//   node --experimental-strip-types scripts/resruns.ts import [ファイル（既定 標準入力）]      行を照合してから足す（別の機械から運ぶ）
//   node --experimental-strip-types scripts/resruns.ts export <版>                           その版の行を標準出力へ
//   node --experimental-strip-types scripts/resruns.ts table <前の版> <候補>                 2つの版の行を攻撃ごとに並べる（releaseok.sh が呼ぶ・終了コードは常に0）
//   node --experimental-strip-types scripts/resruns.ts --selftest
// 1行 = 版1つ × 攻撃1つ × 回1つ（7列）: 日時  ver=<40桁>  attack=<名前>  where=<upstream|local>  vals=<欄>=<値>;…  run=<回の名前>  src=<JSONの場所>
// vals の欄 = 本家のJSONにあるもの: verdict・peak（peak_mem_mb）・established・reaped・open_at_end・frames_sent・duration_s。
// 手元の客の写しが分けて数える欄（expired・srvclosed）は、JSONの client にあるときだけ足す（本家の回では空）。閉じた理由の欄は本家のJSONに無いので作らない
import { readFileSync, appendFileSync, existsSync } from "node:fs";
import { execFileSync } from "node:child_process";

const git = (...a: string[]) => execFileSync("git", a, { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }).trim();
const has = (c: string) => { try { git("cat-file", "-e", `${c}^{commit}`); return true; } catch { return false; } };
const lines = (t: string) => t.split("\n").filter((l) => l !== "" && !l.startsWith("#"));
const kv = (cols: string[]) => Object.fromEntries(cols.map((c) => { const i = c.indexOf("="); return i < 0 ? [c, ""] : [c.slice(0, i), c.slice(i + 1)]; }));

export type ResRun = { date: string; ver: string; attack: string; where: string; vals: Record<string, string>; run: string; src: string };
export const parseRes = (cols: string[]): ResRun => {
  const f = kv(cols.slice(1));
  const vals = Object.fromEntries((f.vals ?? "").split(";").filter(Boolean).map((p) => { const i = p.indexOf("="); return [p.slice(0, i), p.slice(i + 1)]; }));
  return { date: cols[0], ver: f.ver, attack: f.attack, where: f.where, vals, run: f.run, src: f.src };
};
const FIELDS = ["verdict", "peak", "liveness_fail_pct", "recovery_s", "server_cpu", "established", "reaped", "open_at_end", "frames_sent", "duration_s"];
const LOCAL = ["expired", "srvclosed"];

// 本家のJSON（attacks.<名前>）から行を作る。攻撃が正の一覧に無いものは飛ばす
export function rowsFromJson(j: any, ver: string, where: string, run: string, src: string, attacks: string[], date: string): string[] {
  const out: string[] = [];
  for (const a of attacks) {
    const x = j?.attacks?.[a]; if (!x) continue;
    const c = x.client ?? {};
    const v: Record<string, unknown> = { verdict: x.verdict, peak: x.peak_mem_mb, liveness_fail_pct: x.liveness_fail_pct, recovery_s: x.recovery_s, server_cpu: x.server_cpu_cores, established: c.established, reaped: c.reaped, open_at_end: c.open_at_end, frames_sent: c.frames_sent, duration_s: x.duration_s };
    for (const k of LOCAL) if (c[k] !== undefined) v[k] = c[k];
    const vals = Object.entries(v).filter(([, y]) => y !== undefined && y !== null).map(([k, y]) => `${k}=${y}`).join(";");
    out.push([date, `ver=${ver}`, `attack=${a}`, `where=${where}`, `vals=${vals}`, `run=${run}`, `src=${src}`].join("\t"));
  }
  return out;
}

// 行の照合。理由が空なら通す
export function check(l: string, attacks: Set<string>, hasCommit: (c: string) => boolean): string {
  const c = l.split("\t"); const r = parseRes(c);
  return c.length !== 7 ? `列の数が ${c.length}（7列）` :
    !/^\d{4}-\d\d-\d\d[_T]\d\d:\d\d(:\d\d)?$/.test(r.date) ? `日時の形が違う（${r.date}）` :
    !/^[0-9a-f]{40}$/.test(r.ver ?? "") ? "ver= は40桁" :
    !hasCommit(r.ver) ? "ver= のコミットがこのリポジトリに無い" :
    !attacks.has(r.attack) ? `attack=${r.attack} は正の一覧（bench/release/resattacks.tsv）に無い` :
    r.where !== "upstream" && r.where !== "local" ? `where=${r.where}（upstream か local）` :
    !r.vals.verdict ? "vals= に verdict が無い" :
    !r.run || !r.src ? "run= か src= が空" : "";
}

// 攻撃ごとに、前の版と候補の全部の回を並べる（peak は同じ版の幅が大きいので中央値にまとめない）
export function table(runs: ResRun[], attacks: string[], base: string, cand: string): string[] {
  const cols = [...FIELDS, ...LOCAL];
  const out = [`resilience（${attacks.length} 種類・記録だけ・線なし）: 前の版 ${base.slice(0, 12)} / 候補 ${cand.slice(0, 12)}`, `  攻撃\t版\t回\twhere\t${cols.join("\t")}`];
  for (const a of attacks) for (const [nm, v] of [["前", base], ["候補", cand]] as const) {
    const rs = runs.filter((r) => r.attack === a && r.ver === v);
    if (!rs.length) { out.push(`  ${a}\t${nm}\t-\t-\t記録なし`); continue; }
    for (const r of rs) out.push(`  ${a}\t${nm}\t${r.run}\t${r.where}\t${cols.map((k) => r.vals[k] ?? "").join("\t")}`);
  }
  return out;
}

function selftest(): string[] {
  const V = "a".repeat(40), W = "b".repeat(40), atk = ["rapid-reset", "ping-flood"], S = new Set(atk), hc = (c: string) => c === V || c === W;
  const j = { attacks: {
    "rapid-reset": { verdict: "survived", peak_mem_mb: 3103.3, duration_s: 45, client: { established: 16495, reaped: 8237, open_at_end: 8258, frames_sent: 369738114 } },
    "ping-flood": { verdict: "survived", peak_mem_mb: 400, duration_s: 45, client: { established: 10, reaped: 10, open_at_end: 0, frames_sent: 5, expired: 3, srvclosed: 7 } },
    "slow-read": { verdict: "survived", peak_mem_mb: 1, duration_s: 45, client: {} } } };
  const rows = rowsFromJson(j, V, "upstream", "r1", "/x.json", atk, "2026-12-12_09:00");
  const f: string[] = [];
  if (rows.length !== 2) f.push(`正の一覧の攻撃だけを行にする: ${rows.length} 行（期待 2）`);
  if (!rows[0]?.includes("vals=verdict=survived;peak=3103.3;established=16495;reaped=8237;open_at_end=8258;frames_sent=369738114;duration_s=45\t")) f.push(`欄の写し: ${rows[0]}`);
  if (rows[0]?.includes("expired=") || !rows[1]?.includes(";expired=3;srvclosed=7\t")) f.push("手元の欄は client にあるときだけ");
  for (const r of rows) { const e = check(r, S, hc); if (e) f.push(`作った行が照合を通らない: ${e}`); }
  const bad: [string, string][] = [
    ["列が足りない", rows[0].split("\t").slice(0, 6).join("\t")],
    ["版が無い", rows[0].replace(`ver=${V}`, `ver=${"c".repeat(40)}`)],
    ["攻撃が一覧に無い", rows[0].replace("attack=rapid-reset", "attack=slow-read")],
    ["where が違う", rows[0].replace("where=upstream", "where=x")],
  ];
  for (const [n, l] of bad) if (!check(l, S, hc)) f.push(`照合が断らない: ${n}`);
  const t = table(rows.map((l) => parseRes(l.split("\t"))), atk, V, W);
  if (!t.some((l) => l.startsWith("  rapid-reset\t前\tr1\tupstream\tsurvived\t3103.3\t"))) f.push("表に前の版の回が出ない");
  if (!t.some((l) => l === "  rapid-reset\t候補\t-\t-\t記録なし")) f.push("記録の無い版を「記録なし」と出さない");
  return f;
}

const attacksOf = () => lines(readFileSync("bench/release/resattacks.tsv", "utf8")).map((l) => l.split("\t")[0]);
export const resRunsFile = () => process.env.RES_RUNS ?? `${git("rev-parse", "--path-format=absolute", "--git-common-dir")}/res-runs.tsv`;

if (import.meta.url === `file://${process.argv[1]}`) {
  process.chdir(new URL("..", import.meta.url).pathname);
  const [cmd, a1, a2, a3] = process.argv.slice(2);
  const runs = resRunsFile();
  const have = () => new Set(existsSync(runs) ? lines(readFileSync(runs, "utf8")) : []);
  const put = (ls: string[], tag: string) => {
    const S = new Set(attacksOf()), h = have(); let n = 0, bad = 0;
    for (const l of ls) {
      const why = check(l, S, has);
      if (why) { console.error(`resruns: 断った — ${why}: ${l.slice(0, 120)}`); bad++; continue; }
      if (h.has(l)) continue;
      appendFileSync(runs, l + "\n"); h.add(l); n++;
    }
    console.log(`resruns: ${ls.length} 行のうち ${n} 行を足した（${tag}）→ ${runs}`);
    if (!ls.length) { console.error("resruns: 入力に行が無い"); process.exit(1); }
    process.exit(bad ? 1 : 0);
  };
  if (cmd === "--selftest") {
    const f = selftest();
    f.forEach((l) => console.log(`resruns selftest: NG — ${l}`));
    if (!f.length) console.log("resruns selftest: OK — 行の作り 3 件・照合 4 件・表 2 件");
    process.exit(f.length ? 1 : 0);
  } else if (cmd === "add" && a1 && a2) {
    let ver: string; try { ver = git("rev-parse", "--verify", `${a1}^{commit}`); } catch { console.error(`resruns: コミットが見つからない: ${a1}`); process.exit(2); }
    const where = a3 ?? "upstream", src = new URL(a2, `file://${process.env.PWD ?? process.cwd()}/`).pathname;
    const raw = readFileSync(src, "utf8"), j = JSON.parse(raw.slice(raw.indexOf("{"), raw.lastIndexOf("}") + 1));
    const d = new Date(), p = (n: number) => String(n).padStart(2, "0");
    const date = `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}_${p(d.getHours())}:${p(d.getMinutes())}`;
    put(rowsFromJson(j, ver, where, src.split("/").pop()!.replace(/\.json$/, ""), src, attacksOf(), date), src);
  } else if (cmd === "import") {
    put(lines(readFileSync(a1 && a1 !== "-" ? a1 : 0, "utf8")), "import");
  } else if (cmd === "export" && a1) {
    const v = git("rev-parse", a1);
    const out = existsSync(runs) ? lines(readFileSync(runs, "utf8")).filter((l) => parseRes(l.split("\t")).ver === v) : [];
    if (!out.length) { console.error(`resruns: ${v.slice(0, 12)} の記録が無い（${runs}）`); process.exit(1); }
    console.log(out.join("\n"));
  } else if (cmd === "table" && a1 && a2) {
    const rv = (r: string) => { try { return git("rev-parse", "--verify", `${r}^{commit}`); } catch { return r; } };
    const all = existsSync(runs) ? lines(readFileSync(runs, "utf8")).map((l) => parseRes(l.split("\t"))) : [];
    table(all, attacksOf(), rv(a1), rv(a2)).forEach((l) => console.log(l));
  } else {
    console.error("usage: resruns.ts add <版> <JSON> [upstream|local] | import [ファイル] | export <版> | table <前の版> <候補> | --selftest"); process.exit(2);
  }
}
