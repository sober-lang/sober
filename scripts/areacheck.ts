// areacheck.ts <srv> <syms> — 接続のtaskのエリアの保存則の検査（scripts/areacheck.shから）。
// srv（testdata/areacheck/srv.soberのELF）を子で起こし（/proc/pid/memを読むため — ptrace_scope=1は子孫だけ）、接続のtaskに4つのパス
// （普通に返る・ディープスリープの後に返る・panicで死ぬ・Serveの期限でスリープしたまま捨てられる）を踏ませ、相ごとに静まった所で全チャンクのTC_AREAと
// 全ワーカーのWK_AREA（rt.mnのMN_WKの列から — symsの `=rt.mn` 行）を読む。保存則 = 所有エリアの多重集合が「チャンクのスタックの領域の頂上
// （チャンクのページ0の底）の全部 ∪ ワーカーのエリア〔ガードの上の1 MiBの写像〕の全部」とちょうど一致（数 = チャンクの数 + W・重複なし・持ち主のないエリアなし）。
// 定数はsrc/compiler/lowerのconstから引く。印字: 相ごとに1行・最後に "areacheck-ok swapped-max <交換済みのチャンクの最大> shallow-max <シャロースリープしているチャンクの最大> … band <帯の要素の最大>" か "areacheck-bad <理由>"
import * as net from "node:net";
import * as fs from "node:fs";
import { spawn, spawnSync } from "node:child_process";

const [srv, symf] = process.argv.slice(2);
const W = +(process.env.AC_WORKERS ?? "2");
// AC_FAR=1: 本体の太い形（srvのargv[3] = far — 遠いパス）。AC_ARG: argv[3]をそのまま（edge-in / edge-out — 帯の判定の境の題材）。AC_REF=1: エリアを使わないELF（ミュータント66 — 段1の前のスタックの形）— 保存則は見ず署名だけ
const FAR = process.env.AC_FAR === "1", REF = process.env.AC_REF === "1";
const LDIR = "src/compiler/lower";
const src = fs.readdirSync(LDIR).filter((f) => f.endsWith(".sober") && !f.endsWith("_test.sober")).map((f) => fs.readFileSync(`${LDIR}/${f}`, "utf8")).join("\n");
const cache = new Map<string, number>();
function cval(name: string): number {
  if (cache.has(name)) return cache.get(name)!;
  const m = new RegExp(`^const ${name} = ([^/\\n]+)`, "m").exec(src);
  if (!m) throw new Error(`const ${name} not found`);
  const e = m[1].trim().replace(/[A-Z][A-Z0-9_]*/g, (n) => String(cval(n)));
  if (!/^[0-9+\-*/() ]+$/.test(e)) throw new Error(`const ${name}: cannot evaluate ${m[1].trim()}`);
  const v = Function(`return (${e})`)() as number;
  cache.set(name, v);
  return v;
}
// TCBのワードの定数（lowerの全ファイルの const TC_…）が重ならないこと: 範囲の印（TC_WORDS = 記録の語数・TC_SAVE〜TC_END = 退避の列）を除いた
// ワードは互いに違い、退避の列に入らない（2つのbranchが同じ空きのワードを取ると、片方の値がもう片方を上書きする — 定数の値だけでは見えない）。
// 深度0の退避の対（TC_SAVE・TC_SAVE + 1）は列に数えない: 退避は基底 + 1から（slotRange・taskHandover・昇格の移し）なので、どの経路も書かない。
// 遅延task化のTC_LAZYCがその1語目を使う
{
  const marks = new Set(["TC_WORDS", "TC_SAVE", "TC_END"]);
  const names = [...src.matchAll(/^const (TC_[A-Z0-9_]+) = /gm)].map((m) => m[1]).filter((n) => !marks.has(n));
  const at = new Map<number, string[]>();
  for (const n of names) { const v = cval(n); at.set(v, [...(at.get(v) ?? []), n]); }
  const lo = cval("TC_SAVE") + 2, hi = cval("TC_END");
  const clash = [...at.entries()].filter(([v, ns]) => ns.length > 1 || (v >= lo && v < hi)).map(([v, ns]) => `word ${v}: ${ns.join(" · ")}`);
  if (clash.length) { console.log(`areacheck-bad TCB word constants overlap [${clash.join(" / ")}] (save array ${lo}..${hi - 1})`); process.exit(1); }
}
const TC_AREA = cval("TC_AREA"), TC_ONW = cval("TC_ONW"), SPARK = cval("AREA_SPARK"), ROOM = cval("TCB_TOP_ROOM"), STACK = cval("TASK_STACK"), GUARD = cval("TASK_GUARD");
const HEAD = cval("TASK_HEAD"), TC_ENTRY = cval("TC_ENTRY");
// 帯の要素（task.sober bandNew — フラグつきの接続のtask）: [ガード | ページ0 | 頭のAWIN_OFFまで]。スタックの領域を持たず、対のエリア（TC_PAIR）を別の写像に持つ
const AWIN_OFF = cval("AWIN_OFF"), TC_PAIR = cval("TC_PAIR"), RAW = cval("AREA_RAW");
// TCBの記録の末尾のページ（ページ0の次からTC_ENDまで — 深い深度の退避の列）: 浅い深度だけを使う接続のtaskでは常駐しない。spawnごとに書くワードを
// 退避の列の後ろに置くと、接続ごとにここが1ページ常駐する（接続あたりの常駐の退行 — 命令数のゲートには出ない）
const TAIL = Math.floor((ROOM + 8 * (cval("TC_SAVE") + 2 * (cval("MAX_DEPTH") + 1)) - 1) / 4096);
// エリアの予約ページ（task.sober）: フィールドrのWSP_AREA・深度BASE + 1 + rの退避の対（TC_SAVE + 2k = 表の基底〔予約ページの偽の基底〕・+1 = bump）
const TC_WSP = cval("TC_WSP"), TC_SAVE = cval("TC_SAVE"), TC_BASE = cval("TC_BASE"), TC_SLOTSZ = cval("TC_SLOTSZ");
const WSP_AREA = cval("WSP_AREA"), WIN_N = cval("WIN_N"), WIN_SZ = cval("WIN_SZ");
const MN_N = cval("MN_N"), MN_WK = cval("MN_WK"), WK_AREA = cval("WK_AREA");
const mnLine = fs.readFileSync(symf, "utf8").split("\n").find((l) => l.endsWith(" =rt.mn"));
if (!mnLine) { console.log("areacheck-bad no =rt.mn line in syms (SOBER_SYMS_MN=1)"); process.exit(1); }
const MN = parseInt(mnLine.split(" ")[0], 16);
// シャロースリープしているチャンクの数の相ごとの最大（TC_ONWのAREA_SPARK — 受けでスリープする接続）
let smx = 0;
// エリアの予約ページの深度を見た数の相ごとの最大（0ならエリアの予約ページが使われていない）
let awMax = 0;
// 帯の要素の数の相ごとの最大（本体がページ0に入る題材は > 0・遠いパスの題材は0 — task.sober bandFits）
let bandMax = 0;
// 機械語の範囲（シャロースリープの記し — TCBのワード0に本体の戻り先が残る: シャロースリープしているチャンクと、記して普通に返ったチャンク）
const codeHi = Math.max(...fs.readFileSync(symf, "utf8").split("\n").filter((l) => /^[0-9a-f]+ /.test(l)).map((l) => parseInt(l.split(" ")[0], 16)));

// stderrはファイルへ: rtが印字してから終わるので、接続の切れを見た時点で読めば理由が必ず入っている（パイプのdataの届く順に依らない）
const errf = `${srv}.stderr`;
const efd = fs.openSync(errf, "w");
const errText = (): string => { try { return fs.readFileSync(errf, "utf8"); } catch { return ""; } };
const p = spawn(srv, [process.env.AC_SERVE_MS ?? "6000", process.env.AC_HOLD_MS ?? "3000", ...(process.env.AC_ARG ? [process.env.AC_ARG] : FAR ? ["far"] : [])],
  { env: { ...process.env, SOBER_WORKERS: String(W), SOBER_PAR_STATS: "1" }, stdio: ["ignore", "pipe", efd] });
const pid = p.pid!;
let out = "";
p.stdout.on("data", (d) => { out += d; });
const exited = new Promise<number>((r) => p.on("exit", (c) => r(c ?? -1)));
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
// 待ちの途中でサーバーが終わっていれば（照合のビルドの破れ = exit 103 など）、時間切れを待たずにその場で落とす
function gone(what: string) {
  if (p.exitCode !== null || p.signalCode !== null) bad(`server exited while waiting for ${what} (exit ${p.exitCode ?? p.signalCode})`);
}
async function until(f: () => boolean, ms: number, what: string) {
  for (let t = 0; t < ms; t += 20) { if (f()) return; gone(what); await sleep(20); }
  bad(`timeout waiting for ${what}`);
}
// サーバーのスレッドが全部スリープ（S）しているか（ワーカーが走らせるtaskが無い — 接続のtaskは全部止まっている）
function idle(): boolean {
  try {
    return fs.readdirSync(`/proc/${pid}/task`).every((t) => / S /.test(fs.readFileSync(`/proc/${pid}/task/${t}/stat`, "utf8").replace(/^\d+ \(.*\)/, "")));
  } catch { return false; }
}
// 署名を読む前に、サーバーが静まるのを待つ（時間ではなく、全スレッドがスリープしたまま3回続けて見えること。負荷の下では、決めた時間の後でも
// 接続のtaskが止まる途中・終わる途中のことがあり、その途中のスタックのページが署名に入る）
async function quiet(what: string) {
  let n = 0;
  for (let t = 0; t < 20000; t += 10) { n = idle() ? n + 1 : 0; if (n >= 3) return; gone(`the server to settle (${what})`); await sleep(10); }
  bad(`timeout waiting for the server to settle (${what})`);
}
// サーバーが開いているソケットの数（接続のtaskの出口がfdを閉じる — 客が閉じた接続のtaskが終わったことの目印）
function socks(): number {
  try { return fs.readdirSync(`/proc/${pid}/fd`).filter((f) => { try { return fs.readlinkSync(`/proc/${pid}/fd/${f}`).startsWith("socket:"); } catch { return false; } }).length; }
  catch { return -1; }
}
// 読みの最中の判定は投げるだけにする（snap が、サーバーが動かずに読めたかを見てから判定する）
class Unsettled extends Error {}
let probing = false;
// 答えや状態の時間切れの記録（AC_DUMP = 書く先。判定は変えない）: 待っている接続・スレッドごとの状態とCPU時間（0.5秒おいて2回）・wchan・syscall・
// 飛行記録の末尾。時間切れが決まった後にだけ取る
const conns: Conn[] = [];
function dumpState(why: string) {
  const f = process.env.AC_DUMP;
  if (!f || !why.startsWith("timeout")) return;
  const threads = () => fs.readdirSync(`/proc/${pid}/task`).map((t) => {
    const rd = (n: string) => { try { return fs.readFileSync(`/proc/${pid}/task/${t}/${n}`, "utf8").trim(); } catch (e) { return String((e as NodeJS.ErrnoException).code); } };
    const st = rd("stat").replace(/^\d+ \(.*\) /, "").split(" ");
    return `tid ${t} state ${st[0]} cpu ${+st[11] + +st[12]} wchan ${rd("wchan")} syscall ${rd("syscall")}`;
  });
  const o = [why, ...conns.filter((c) => c.wait).map((c) => `waiting: local port ${c.lport} path ${c.path} closed ${c.closed} buffered ${c.buf.length}`)];
  try {
    o.push("threads:", ...threads());
    Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 500);
    o.push("threads after 0.5 s:", ...threads(), `sockets ${socks()}`);
  } catch (e) { o.push(String(e)); }
  const fl = process.env.SOBER_FLIGHT;
  if (fl) {
    for (const a of [["--anomaly"], []]) {
      const r = spawnSync("node", ["--experimental-strip-types", "--no-warnings", "scripts/flight.ts", fl, ...a], { encoding: "utf8", timeout: 5000, maxBuffer: 1 << 28 });
      o.push(`flight ${a.join(" ")}:`, ...(r.stdout ?? "").trimEnd().split("\n").slice(-60));
    }
  }
  fs.writeFileSync(f, o.join("\n") + "\n");
}
// サーバーのServeの期限（argv[1] ms）は、段 (c) で眠ったままの接続を捨てるための物。負荷で段の進みが遅れ、(c) の前に期限が来ると、接続が閉じて
// 途中の段の答えがnullになる。サーバーの誤りではないので、areacheck-late と出し、呼び手（areacheck.sh の run）が期限を延ばして回し直す。
// AC_FINAL=1（回し直しの回）では、いつもどおりareacheck-badと出す
const SERVE_MS = +(process.env.AC_SERVE_MS ?? "6000");
let readyAt = 0, wantExpire = false;
// 期限までの残りが margin ms を切っていたら、areacheck-late で終える
function lateIf(margin: number, why: string) {
  if (process.env.AC_FINAL === "1" || readyAt === 0 || Date.now() - readyAt < SERVE_MS - margin) return;
  console.log(`areacheck-late the Serve deadline (${SERVE_MS} ms) came before the expiry phase: ${why.replace(/\s+/g, " ")}`);
  p.kill("SIGKILL");
  process.exit(1);
}
function bad(why: string): never {
  if (probing) throw new Unsettled(why);
  if (!wantExpire) lateIf(100, why);
  dumpState(why);
  // 理由は1行で出す（areacheck.sh は最後の1行で判定する。答えの本文に改行が入ると、捕まえた変異が「捕まらない」に見える）
  // 照合のビルドのrtが印字した破れ（exit 103の理由）は、どの相の症状で落ちたかに依らず添える。areacheck.shはこの印で照合の検出を見分ける
  const rc = /^(?:aw|area)-check: .*$/m.exec(errText());
  console.log(`areacheck-bad ${why.replace(/\r/g, "\\r").replace(/\n/g, "\\n")}${rc ? ` [rt ${rc[0]}]` : ""}`);
  p.kill("SIGKILL");
  process.exit(1);
}

// サーバーが計測の途中で止まった（変異が検査に捕まった・落ちた）ときの/procの読みの失敗は、理由つきのbadにする。変異の走行では捕まえたに数え、
// 素の走行と検査だけの走行（91）ではareacheck.shがFAILにする。サーバーが生きているのに読めないのは計測の側の不具合なので、そのまま投げる
function serverGone(): boolean {
  try { return /^\d+ \(.*\) Z /.test(fs.readFileSync(`/proc/${pid}/stat`, "utf8")); } catch { return true; }
}
// サーバーの全スレッドのコンテキストスイッチの数の和（読みの前後で同じなら、読んでいる間サーバーは動いていない）
function ctxsw(): number {
  let n = 0;
  for (const t of fs.readdirSync(`/proc/${pid}/task`)) {
    const st = fs.readFileSync(`/proc/${pid}/task/${t}/status`, "utf8");
    n += +(/\bvoluntary_ctxt_switches:\s*(\d+)/.exec(st)?.[1] ?? 0) + +(/nonvoluntary_ctxt_switches:\s*(\d+)/.exec(st)?.[1] ?? 0);
  }
  return n;
}
const sleepSync = (ms: number) => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
// 読みは1語ずつで、サーバーが読みの間に動く（エリアの交換が読みの途中に入る）と、保存則が崩れたように見える。読みの前後でサーバーの
// スイッチの数が変わっていたら、静まるのを待って読み直し、動かずに読めた回だけで判定する（50回で読めなければ、最後の回で判定する）
function snap(tag: string): number {
  try {
    for (let a = 0; ; a++) {
      const c0 = ctxsw(), lines: string[] = [];
      const log = console.log;
      probing = true;
      console.log = (...x: unknown[]) => { lines.push(x.join(" ")); };
      let r = 0, why: string | null = null;
      try { r = snapRaw(tag); } catch (e) { if (!(e instanceof Unsettled)) throw e; why = e.message; } finally { probing = false; console.log = log; }
      if (ctxsw() !== c0 && a < 50) {
        for (let q = 0, t = 0; q < 3 && t < 20000; t += 10) { q = idle() ? q + 1 : 0; sleepSync(10); }
        continue;
      }
      for (const l of lines) console.log(l);
      if (why !== null) bad(why);
      return r;
    }
  } catch (e) {
    if (e instanceof Unsettled || !serverGone()) throw e;
    bad(`server stopped during the measurement at ${tag} (${(e as NodeJS.ErrnoException).code ?? e}; exit ${p.exitCode ?? p.signalCode ?? "pending"}): ${errText().trim().replace(/\n+/g, " | ").slice(0, 200)}`);
  }
}

// 静まった所の所有エリアを読んで保存則を見る → 交換済み（所有エリアが自分の領域でない）チャンクの数
function snapRaw(tag: string): number {
  const maps = fs.readFileSync(`/proc/${pid}/maps`, "utf8").split("\n").map((l) => /^([0-9a-f]+)-([0-9a-f]+) (\S+)/.exec(l)).filter((m) => m !== null)
    .map((m) => ({ s: parseInt(m![1], 16), e: parseInt(m![2], 16), perm: m![3] }));
  const chunkTops: number[] = [], wkTops: number[] = [], cands: number[] = [], band = new Set<number>(), merged: number[] = [];
  maps.forEach((m, i) => {
    if (m.perm !== "rw-p") return;
    const guarded = i > 0 && maps[i - 1].e === m.s && maps[i - 1].perm === "---p" && maps[i - 1].e - maps[i - 1].s >= GUARD;
    if (!guarded) return;
    // チャンクとワーカーのエリアは同じ並び（エリアの予約ページが頂上 + AWIN_OFFに来る）— ページ0のTCBの入口のワードで分ける（ワーカーのエリアのページ0は触らない）
    if (m.e - m.s === STACK + 4096 + HEAD) cands.push(m.s + STACK);
    else if (m.e - m.s === STACK) wkTops.push(m.e);
    else if (m.e - m.s === AWIN_OFF) { chunkTops.push(m.s); band.add(m.s); }
    // どの形の大きさでもない: 頂上の側で、隣の同じ旗の無名の写像とVMAで結合している（下はガードなので、始まりは自分の写像の始まり）。中身で分ける
    else merged.push(m.s);
  });
  const starts = new Set(maps.filter((m, i) => m.perm === "rw-p" && i > 0 && maps[i - 1].e === m.s && maps[i - 1].perm === "---p").map((m) => m.s));
  const mem = fs.openSync(`/proc/${pid}/mem`, "r"), pm = fs.openSync(`/proc/${pid}/pagemap`, "r");
  const word = (a: number) => { const b = Buffer.alloc(8); fs.readSync(mem, b, 0, 8, a); return Number(b.readBigUInt64LE(0)); };
  for (const h of cands) { if (word(h + ROOM + 8 * TC_ENTRY) !== 0) chunkTops.push(h); else wkTops.push(h); }
  // 結合した写像: 帯の要素（ページ0が始まりにあり、入口のワードが立ち、対のエリアがガードの上の写像の頂上）→ チャンク（スタックの領域の上のページ0の
  // 入口のワードが立つ）→ どちらでもなければエリア（ページ0を触らない）。エリアの始まりの語はスタックの底なので、帯の判定には対のエリアの形も要る
  for (const b of merged) {
    const pair = word(b + ROOM + 8 * TC_PAIR);
    if (word(b + ROOM + 8 * TC_ENTRY) !== 0 && starts.has(pair - STACK)) { chunkTops.push(b); band.add(b); }
    else if (word(b + STACK + ROOM + 8 * TC_ENTRY) !== 0) chunkTops.push(b + STACK);
    else wkTops.push(b + STACK);
  }
  // 署名: スリープしているチャンクごとの「スタックの深さ（TCB − 退避rsp）: 常駐のページ（ページ0からの相対 −4〜10）」の多重集合 — スリープしている接続のスタックの形
  const sig = new Map<string, number>();
  // ページ0より下（−4〜−1）は自分のスタックの領域の頂上 = 帯の要素では対のエリアの頂上（連続のチャンクと同じ座標にそろえる）
  const pages = (h: number) => { const lo = band.has(h) ? word(h + ROOM + 8 * TC_PAIR) : h;
    const b = Buffer.alloc(8 * 15); fs.readSync(pm, b, 0, 8 * 4, (lo / 4096 - 4) * 8); fs.readSync(pm, b, 8 * 4, 8 * 11, (h / 4096) * 8);
    const r: number[] = []; for (let i = 0; i < 15; i++) if (b.readBigUInt64LE(i * 8) >> 63n) r.push(i - 4); return r.join(","); };
  const n = word(MN + 8 * MN_N);
  const held: number[] = [];
  let swapped = 0;
  let shallow = 0;
  const strays: string[] = [];
  let tailRes = 0;
  const awBad: string[] = [], d0Bad: string[] = [];
  const pairs = new Set<number>();
  let awSeen = 0;
  for (const h of chunkTops) {
    const own = band.has(h) ? word(h + ROOM + 8 * TC_PAIR) : h; if (band.has(h)) pairs.add(own);
    const a = REF ? h : word(h + ROOM + 8 * TC_AREA); held.push(a); if (a !== own) swapped++;
    // 退避rsp（TCBのワード0 — 止まった / 終わったtaskが最後にスタックを離れた点）は持つエリアの中。自分の領域を持つときだけページ0も
    // （連続の形 — ページ0から下へ続く）。本体の後に持つエリアへ戻らない終わりのパスは、交換で他人の持ち物になったページ0で止まる
    if (word(h + ROOM + 8 * TC_ONW) & SPARK) shallow++;
    { const b = Buffer.alloc(8 * TAIL); fs.readSync(pm, b, 0, b.length, (h / 4096 + 1) * 8); for (let i = 0; i < TAIL; i++) if (b.readBigUInt64LE(i * 8) >> 63n) { tailRes++; break; } }
    const w0 = word(h + ROOM);
    const rsp = w0 <= codeHi ? 0 : w0;
    const inArea = rsp >= a - STACK && rsp < a, onPage0 = a === h && rsp >= h && rsp < h + ROOM;
    // ページ0より512 B以上深く止まっているチャンク（スリープしている接続 — 終わったチャンクは出口形でエリアの頂上のすぐ下に止まる）
    // 未ガードのエリアを持ったまま終わった帯の要素（AREA_RAW — 最後の切り替えで交換しない）: 退避rspはワーカーのエリアに残る
    const deadRaw = band.has(h) && (word(h + ROOM + 8 * TC_ONW) & RAW) !== 0;
    if (rsp !== 0 && !deadRaw && h + ROOM - rsp >= ROOM + 512) { const k = `${h + ROOM - rsp}:${pages(h)}`; sig.set(k, (sig.get(k) ?? 0) + 1); }
    if (rsp !== 0 && !inArea && !onPage0 && !deadRaw) strays.push(`${h.toString(16)}:rsp ${rsp.toString(16)} area ${a.toString(16)}`);
    // エリアの予約ページの不変条件: シャロースリープしているtaskの予約ページの深度は全部空（ディープスリープしているtaskの予約ページの中身が守られることは /holdの答えが見る）
    const T = h + ROOM, wsp = BigInt.asUintN(64, BigInt(word(T + 8 * TC_WSP))), base = word(T + 8 * TC_BASE), sz = word(T + 8 * TC_SLOTSZ);
    // 深度0の退避の対（語TC_SAVE・TC_SAVE + 1）は退避に使わない（上の重なりの照合の前提）。止まっているtaskでは、1語目（遅延task化の
    // TC_LAZYC — 昇格前の子が居る間だけ非0で、その間の親は走っている）も2語目も0。退避を基底から書く変更が入ると、スロットの番地が入る
    if (word(T + 8 * TC_SAVE) !== 0 || word(T + 8 * (TC_SAVE + 1)) !== 0) d0Bad.push(`${h.toString(16)}:${word(T + 8 * TC_SAVE).toString(16)},${word(T + 8 * (TC_SAVE + 1)).toString(16)}`);
    for (let r = 0; r < WIN_N; r++) {
      if (((wsp >> BigInt(16 * (WIN_N - 1 - r))) & BigInt(WSP_AREA)) === 0n) continue;
      const k = base + 1 + r, sb = word(T + 8 * (TC_SAVE + 2 * k)), bump = word(T + 8 * (TC_SAVE + 2 * k + 1));
      if (word(T + 8 * TC_ONW) & SPARK) { if (bump !== sb + sz - WIN_SZ) awBad.push(`${h.toString(16)}:shallow r${r} not empty`); }
      awSeen++;
    }
  }
  // 起きていないワーカー（表が0 — rt.mn_growの前）は飛ばす: 保存則のワーカーの数は起きたワーカーの数
  let woke = 0;
  const DIAGWK: number[] = [];
  for (let k = 0; k < n; k++) { const wp = word(MN + 8 * (MN_WK + k)); if (wp !== 0) { const a = word(wp + 8 * WK_AREA); held.push(a); DIAGWK[k] = a; woke++; } }
  fs.closeSync(mem); fs.closeSync(pm);
  console.log(`sig ${tag} ${[...sig.entries()].sort((x, y) => (x[0] < y[0] ? -1 : 1)).map(([k, c]) => `${c}×[${k}]`).join(" ")}`);
  if (REF) return 0;
  const line = `${tag}: chunks ${chunkTops.length} (band ${band.size}) workers ${n} woken ${woke} worker-areas ${wkTops.length - band.size} swapped ${swapped} shallow ${shallow} left-off-area ${strays.length} tcb-tail ${tailRes} merged ${merged.length}`;
  console.log(line);
  // 写像の形だけでは、ワーカーのエリアと帯の要素の対のエリアを分けられない（どちらもページ0を触らない）。数で見る。
  // エリアを持つのは起きたワーカーだけ（rt.mn_growは負荷に応じて起こすので、題材によっては全部は起きない）
  if (n !== W || woke < 1 || wkTops.length !== woke + band.size) {
    // 診断: 起きたワーカーのエリアの頂上ごとに、それを含む写像（番地・大きさ・権限・下のガード）
    const diag: string[] = [];
    for (let k = 0; k < n; k++) {
      const wp = DIAGWK[k]; if (!wp) continue;
      const m = maps.findIndex((x) => x.s < wp && wp <= x.e);
      diag.push(m < 0 ? `wk${k} ${wp.toString(16)}: no map` : `wk${k} ${wp.toString(16)}: map ${maps[m].s.toString(16)}-${maps[m].e.toString(16)} ${maps[m].perm} size ${maps[m].e - maps[m].s} below ${m > 0 ? `${maps[m - 1].perm} ${maps[m - 1].e - maps[m - 1].s}${maps[m - 1].e === maps[m].s ? "" : " gap"}` : "none"}`);
    }
    // 写像の形で数えたワーカーのエリアのうち、表に無いもの（数えすぎの側）と、その上下の写像
    const fmt = (i: number) => i < 0 || i >= maps.length ? "none" : `${maps[i].s.toString(16)}-${maps[i].e.toString(16)} ${maps[i].perm} ${maps[i].e - maps[i].s}`;
    const inTab = new Set(DIAGWK.filter((a) => a));
    for (const t of wkTops) if (!inTab.has(t) && !pairs.has(t)) { const i = maps.findIndex((x) => x.s < t && t <= x.e); diag.push(`extra ${t.toString(16)}: below ${fmt(i - 1)} | map ${fmt(i)} | above ${fmt(i + 1)}`); }
    for (const a of inTab) { const i = maps.findIndex((x) => x.s < a && a <= x.e); diag.push(`wk-area ${a.toString(16)}: below ${fmt(i - 1)} | map ${fmt(i)} | above ${fmt(i + 1)}`); }
    bad(`${line} — expected ${woke} woken workers (of ${W}) with one area each [${diag.join(" · ")}]`);
  }
  if (tailRes) bad(`${tag}: ${tailRes} chunks hold a resident page of the TCB record past page 0 (pages 1..${TAIL}) — a word written per spawn sits behind the save array`);
  if (strays.length) bad(`${tag}: a chunk left its stack outside the area it holds [${strays.slice(0, 3).join(" · ")}]`);
  if (d0Bad.length) bad(`${tag}: ${d0Bad.length} chunks wrote the depth-0 save pair [${d0Bad.slice(0, 3).join(" · ")}]`);
  if (awBad.length) bad(`${tag}: area window invariant broken [${awBad.slice(0, 3).join(" · ")}]`);
  awMax = Math.max(awMax, awSeen);
  bandMax = Math.max(bandMax, band.size);
  const want = new Set([...chunkTops.filter((h) => !band.has(h)), ...wkTops]);
  const seen = new Map<number, number>();
  for (const a of held) seen.set(a, (seen.get(a) ?? 0) + 1);
  const dup = [...seen.entries()].filter(([, c]) => c > 1).map(([a]) => a.toString(16));
  const stray = [...seen.keys()].filter((a) => !want.has(a)).map((a) => a.toString(16));
  const orphan = [...want].filter((a) => !seen.has(a)).map((a) => a.toString(16));
  if (dup.length || stray.length || orphan.length)
    bad(`${tag}: conservation broken — held twice [${dup.slice(0, 4)}] · not an area [${stray.slice(0, 4)}] · held by nobody [${orphan.slice(0, 4)}]`);
  smx = Math.max(smx, shallow);
  return swapped;
}

// keep-aliveの接続1本（リクエスト → レスポンスの本文〔Content-Length〕・閉じられたらnull）
// リクエスト1つの答えの待ちの上限（正常な実行の最長は約0.5秒・Serveの期限で捨てられる接続の答え〔null〕はAC_SERVE_MS以内 — その3倍以上）
const GET_MS = 3 * Math.max(5000, +(process.env.AC_SERVE_MS ?? "6000"));
const SLOW = +(process.env.AC_SLOW ?? "0");
class Conn {
  s: net.Socket; buf = ""; closed = false; wait: ((v: string | null) => void) | null = null;
  lport = 0; path = "";
  constructor(port: number) {
    conns.push(this);
    this.s = net.connect(port, "127.0.0.1");
    this.s.on("connect", () => { this.lport = this.s.localPort ?? 0; });
    this.s.on("data", (d) => { this.buf += d.toString("latin1"); this.pump(); });
    this.s.on("close", () => { this.closed = true; this.pump(); });
    this.s.on("error", () => {});
  }
  pump() {
    if (!this.wait) return;
    const i = this.buf.indexOf("\r\n\r\n");
    if (i >= 0) {
      const m = /content-length:\s*(\d+)/i.exec(this.buf.slice(0, i));
      const n = m ? +m[1] : 0;
      if (this.buf.length >= i + 4 + n) {
        const st = this.buf.slice(9, 12), body = this.buf.slice(i + 4, i + 4 + n);
        this.buf = this.buf.slice(i + 4 + n);
        const w = this.wait; this.wait = null; w(`${st} ${body}`); return;
      }
    }
    if (this.closed) { const w = this.wait; this.wait = null; w(null); }
  }
  get(path: string): Promise<string | null> {
    return this.answer(path, () => this.s.write(`GET ${path} HTTP/1.1\r\nHost: x\r\n\r\n`));
  }
  // リクエストをcutバイトで割って送る（前半を送った後ms待って後半 — 受けのregionに途中のリクエストを持ったまま待つ）
  split(path: string, cut: number, ms: number): Promise<string | null> {
    const q = `GET ${path} HTTP/1.1\r\nHost: x\r\n\r\n`;
    return this.answer(path, () => { this.s.write(q.slice(0, cut)); setTimeout(() => this.s.write(q.slice(cut)), ms); });
  }
  // 答え1つを待つ（GET_MSを越えたらbad — 答えずに止まったサーバ〔ミュータントの未定義の動作でありうる〕を待ち続けて外側のtimeoutに切られ、結果が空になるのを防ぐ）
  answer(path: string, send: () => void): Promise<string | null> {
    this.path = path;
    if (this.closed) return Promise.resolve(null);   // もう閉じた接続には答えが来ない（closeの出来事は済んでいる）
    return new Promise((r) => {
      const t = setTimeout(() => bad(`timeout waiting for the answer to ${path}`), GET_MS);
      // AC_SLOW（検査の検査用）: 答えを受けるのを遅らせる
      this.wait = (v) => { clearTimeout(t); if (SLOW > 0) setTimeout(() => r(v), SLOW); else r(v); };
      send();
    });
  }
}

async function main() {
  await until(() => /^ready \d+/m.test(out), 5000, "ready");
  readyAt = Date.now();
  const port = +/^ready (\d+)/m.exec(out)![1];
  const N = 16, ROUNDS = 3;
  const cs = Array.from({ length: N }, () => new Conn(port));
  // (a) 普通に返る（keep-aliveのリクエスト → 接続のtaskは受けのディープスリープで止まる）
  for (let r = 0; r < ROUNDS; r++) {
    const rs = await Promise.all(cs.map((c) => c.get("/ok")));
    if (rs.some((x) => x !== "200 ok")) bad(`/ok answered ${rs.find((x) => x !== "200 ok")}`);
  }
  await sleep(200);
  await quiet("parked");
  let mx = snap("parked");
  // 客が閉じた接続は handler が普通に返って task が終わる（終わってfdが閉じるまで待つ — 終わる途中のtaskが後の相の署名に残らない）
  const s0 = socks();
  for (const c of cs.splice(12)) c.s.destroy();
  await until(() => socks() === s0 - 4, 20000, "the tasks of the 4 closed connections to end");
  await sleep(200);
  await quiet("returned");
  mx = Math.max(mx, snap("returned"));
  // (d) ディープスリープの後に返る（待ちの最中と後）
  const sl = Promise.all(cs.slice(0, 8).map((c) => c.get("/sleep/800")));
  await sleep(300);
  await quiet("deep-wait");
  mx = Math.max(mx, snap("deep-wait"));
  const rs = await sl;
  if (rs.some((x) => x !== "200 800")) bad(`/sleep/800 answered ${rs.find((x) => x !== "200 800")}`);
  const r2 = await Promise.all(cs.map((c) => c.get("/ok")));
  if (r2.some((x) => x !== "200 ok")) bad(`/ok after the sleep answered ${r2.find((x) => x !== "200 ok")}`);
  await sleep(200);
  await quiet("after-deep-wait");
  mx = Math.max(mx, snap("after-deep-wait"));
  // ディープスリープの後の受けは所有エリアとワーカーのエリアを交換してからシャロースリープする（LedgerのparkSwap）
  const led = await cs[0].get("/ledger");
  const swaps = +(/parkSwap=(\d+)/.exec(led ?? "")?.[1] ?? "-1");
  if (swaps < 0) bad(`/ledger answered ${led}`);
  // もう一度ディープスリープ（交換してシャロースリープした接続がワーカーのエリアの上でスリープする — 退避rspは持つエリアの中）
  const sl2 = Promise.all(cs.slice(0, 8).map((c) => c.get("/sleep/600")));
  await sleep(300);
  mx = Math.max(mx, snap("deep-again"));
  const rs2 = await sl2;
  if (rs2.some((x) => x !== "200 600")) bad(`/sleep/600 answered ${rs2.find((x) => x !== "200 600")}`);
  // (e) エリアの予約ページ: ディープスリープする接続（/hold — 受けのregionの中身 = pathを持ってスリープする）と、シャロースリープしてウェイクアップする接続（/okの連打 — ウェイクアップした点で
  // ワーカーのエリアが替わっていれば予約ページの深度を付け替える）が同じワーカーで混ざる。スリープしていた側のpathが答えにそのまま返る
  const hold = Promise.all(cs.slice(0, 6).map((c, i) => c.get(`/hold/400/h${i}x${"y".repeat(40 * i)}`)));
  for (let r = 0; r < 12; r++) {
    const ro = await Promise.all(cs.slice(6, 12).map((c) => c.get("/ok")));
    if (ro.some((x) => x !== "200 ok")) bad(`/ok beside /hold answered ${ro.find((x) => x !== "200 ok")}`);
  }
  const hr = await hold;
  hr.forEach((x, i) => { if (x !== `200 /hold/400/h${i}x${"y".repeat(40 * i)}`) bad(`/hold answered ${x} (area window content lost while sleeping deep)`); });
  // (g) 予約ページから小さいスロットへ移った深度（大きい本文）は、リクエストの後で空ならシャロースリープする — parkDeepWinが増えない
  // 本文は送り場のチャンク（16 KiB）を越える大きさにする: 越えない応答は頭と本文が送り場へ直に集まり、本文をoutへ積まないので、outの深度が予約ページから移らない
  const pdw0 = +(/parkDeepWin=(\d+)/.exec((await cs[0].get("/ledger")) ?? "")?.[1] ?? "-1");
  for (let r = 0; r < 5; r++) {
    const rb = await Promise.all(cs.slice(0, 6).map((c) => c.get("/big/20000")));
    if (rb.some((x) => x === null || x.length !== 4 + 20000)) bad(`/big/20000 answered ${rb.find((x) => x === null || x.length !== 4 + 20000)?.slice(0, 40)}`);
  }
  const pdw1 = +(/parkDeepWin=(\d+)/.exec((await cs[0].get("/ledger")) ?? "")?.[1] ?? "-1");
  if (pdw1 !== pdw0) bad(`parkDeepWin ${pdw0} → ${pdw1} over /big — a depth moved out of the area window parked deep while empty`);
  // (f) 途中のリクエストを受けのregionに持ったまま待つ接続（エリアの予約ページの深度に中身 — シャロースリープせずディープスリープする: LedgerのparkDeepWin）。待っている間に
  // 同じワーカーで /okを連打して、その予約ページを次のtaskが使う
  const part = Promise.all(cs.slice(0, 6).map((c, i) => c.split(`/hold/100/p${i}${"z".repeat(30 * i)}`, 20 + 7 * i, 400)));
  await sleep(150);
  mx = Math.max(mx, snap("partial"));
  for (let r = 0; r < 12; r++) {
    const ro = await Promise.all(cs.slice(6, 12).map((c) => c.get("/ok")));
    if (ro.some((x) => x !== "200 ok")) bad(`/ok beside a partial request answered ${ro.find((x) => x !== "200 ok")}`);
  }
  const pr0 = await part;
  pr0.forEach((x, i) => { if (x !== `200 /hold/100/p${i}${"z".repeat(30 * i)}`) bad(`a split request answered ${x} (the partial request in the area window was overwritten)`); });
  const led2 = await cs[0].get("/ledger");
  const pdw = +(/parkDeepWin=(\d+)/.exec(led2 ?? "")?.[1] ?? "-1");
  // (h) 縮退: 入場できない子（scopeの天井より大きい宣言）をhandlerの上でその場で走らせる。子は孫2本をJoinし、深くスリープし、自分のサーバへ繋いで答えを
  // 受けて待つ。子の待ちは親の接続のtaskの待ち。子の本体の入口がエリアの付け替えをすると、親の枠のあるエリアを交換で渡すか上書きして、答えが壊れるか返らない
  const inl = Promise.all(cs.slice(0, 8).map((c) => c.get(`/inl/300/${port}`)));
  await sleep(200);
  mx = Math.max(mx, snap("inline-wait"));
  const ir = await inl;
  if (ir.some((x) => x !== `200 ${300 * 80 + 1}`)) bad(`/inl/300 answered ${ir.find((x) => x !== `200 ${300 * 80 + 1}`)} (a child run in place on a connection task)`);
  await sleep(200);
  mx = Math.max(mx, snap("inline-after"));
  // (b) panicで死ぬ（エリアの上のスタックで死んで罠へ戻る）
  const ps = Array.from({ length: 6 }, () => new Conn(port));
  await Promise.all(ps.map((c) => c.get("/ok")));
  const pr = await Promise.all(ps.map((c) => c.get("/panic")));
  if (pr.some((x) => x !== null && !x.startsWith("500"))) bad(`/panic answered ${pr.find((x) => x !== null && !x.startsWith("500"))}`);
  await sleep(200);
  mx = Math.max(mx, snap("died"));
  // (c) スリープしたままServeの期限で捨てられる
  const ls = Array.from({ length: 6 }, () => new Conn(port));
  await Promise.all(ls.map((c) => c.get("/ok")));
  lateIf(400, "no time left for the expiry phase");
  wantExpire = true;
  for (const c of ls) void c.get("/sleep/60000");
  await sleep(300);
  mx = Math.max(mx, snap("long-wait"));
  await until(() => /^drained/m.test(out), 20000, "drained");
  await sleep(300);
  mx = Math.max(mx, snap("discarded"));
  for (const c of [...cs, ...ps, ...ls]) c.s.destroy();
  const code = await exited;
  const err = errText();
  const af = /area_far=(\d+)/.exec(err);
  if (code !== 0) bad(`server exit ${code} (${err.slice(0, 200)})`);
  console.log(`areacheck-ok swapped-max ${mx} shallow-max ${smx} area_far ${af ? af[1] : "none"} parkswap ${swaps} awin ${awMax} deepwin ${pdw} band ${bandMax}`);
  process.exit(0);
}
main();
