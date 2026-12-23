// 受けと送りの期限の検査（scripts/slowcheck.sh）: testdata/slowcheck/srv.sober（conns: 4・頭1秒・本文2秒・送りの間隔1秒）に、
// 遅い攻撃の4つの形と、期限の内に終える正常な遅いクライアントを掛ける。期限で閉じるときは何も送らない（408も送らない）。
// 合否は経過時間の窓でなく、サーバーの台帳（期限で切った数 timeout・枠を取り戻した数 evicted・入れずに閉じた数 shed）と、
// 早く切らないこと（接続を始める前から測った下限 — サーバーの経過はこれより短いので、期限を守るサーバーでは必ず満たす）で見る。
// 閉じるのを待つ上限（CAP）はハングの保険だけ（期限が効かない形を捕まえる）
//   台帳は srv の見張りの task が書くファイル（--ledger-file — 問い合わせの接続を張らない）から読む
// --full: サーバーは天井が4本の予約で埋まる構成（SLOW_FULL）。読まない相手の接続が天井を越えて切られ、Ledgerのcutに数えられること・
// 同時に4本が（TLSなら握手から）通って切られないこと・待っている接続の借りがワーカーごとに単位1つまでであることを見る
// --gone: 待っている間に去った接続の検査（wait-gone・wait-gone-evict）だけ。slowcheck.sh が、見分けを外した版を捕まえることの確認に使う
//   node check.ts <port> [--tls] [--full] [--gone]
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import net from "node:net";
import tls from "node:tls";

const port = +process.argv[2];
const useTls = process.argv.includes("--tls");
const full = process.argv.includes("--full");
// --early <ms>: サーバーの頭の期限がms（SLOW_HEAD_MS — 本文の期限2秒より長い）。期限の輪で、頭の期限の区画に居る接続の本文の期限
// （頭の期限より前）が効くことと、頭の期限より前に切らないことだけを見る
const early = process.argv.includes("--early") ? +process.argv[process.argv.indexOf("--early") + 1] : 0;
// --host: 繋ぐ先の番地（既定 127.0.0.1。::1 で srv の SLOW_V6=1〔[::1] の listener〕を見る）
const host = process.argv.includes("--host") ? process.argv[process.argv.indexOf("--host") + 1] : "127.0.0.1";
// --ledger-file: srv の見張りの task が台帳を書くファイル（SLOW_LEDGER_FILE — 変わるたびに書き換える）。問い合わせの接続を張らないので、
// 検査する枠にも根の天井にも入らない
const ledgerFile = process.argv.includes("--ledger-file") ? process.argv[process.argv.indexOf("--ledger-file") + 1] : "";
const ledgerPort = ledgerFile ? 1 : 0;
// 1行 = "timeout shed tasks fail evicted waiting cut died borrowed workers admit seq"（seq = 検査が <台帳のファイル>.req に書いた番号 — fresh()。読みかけの書き換えに当たったら読み直す）
async function ledgerLine(): Promise<number[]> {
  for (let i = 0; ; i++) {
    try {
      const v = fs.readFileSync(ledgerFile, "utf8").trim().split(" ").map(Number);
      if (v.length === 12 && v.every((x) => Number.isFinite(x))) return v;
    } catch {}
    if (i > 600) throw new Error(`no ledger in ${ledgerFile}`);
    await sleep(50);
  }
}
const CAP = 30000;
const HEAD = 1000;
const BODY = 2000;
const SEND = 1000;
let failed = 0;
let passed = 0;

const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));

function connect(): Promise<net.Socket> {
  return new Promise((res, rej) => {
    const s: net.Socket = useTls
      ? tls.connect({ port, host, rejectUnauthorized: false, ALPNProtocols: ["http/1.1"] }, () => res(s))
      : net.connect(port, host, () => res(s));
    s.on("error", (e) => rej(e));
  });
}

function rawConnect(): Promise<net.Socket> {
  return new Promise((res, rej) => {
    const s = net.connect(port, host, () => res(s));
    s.on("error", (e) => rej(e));
  });
}

// 相手が閉じるまでの時間（ms）と受けたバイト数。limit msを過ぎたら -1
// t0 = 測り始め（既定は今。下限を見るときは接続を始める前の時刻を渡す）
function closedWithin(s: net.Socket, limit: number, t0 = Date.now()): Promise<{ ms: number; bytes: number }> {
  let bytes = 0;
  return new Promise((res) => {
    const tm = setTimeout(() => res({ ms: -1, bytes }), limit);
    s.on("data", (d: Buffer) => { bytes += d.length; });
    s.on("error", () => {});
    s.on("close", () => { clearTimeout(tm); res({ ms: Date.now() - t0, bytes }); });
  });
}

function check(name: string, ok: boolean, detail: string) {
  if (ok) {
    passed++;
    console.log(`ok   ${name}: ${detail}`);
  } else {
    failed++;
    console.log(`FAIL ${name}: ${detail}`);
  }
}

// クライアントの側で実際にかかった時間（負荷の下ではタイマーとイベントループが遅れる）: span = 最初の断片から最後の断片を送るまで・
// maxStall = 受けたデータを次に読むまでの最長（読みを止めた時間と、イベントループが回らなかった時間を含む）
// reads = 読んだ時刻（最初の読みからの ms）と大きさの最後の12件（落ちたときの調べの材料）
type Took = { span: number; maxStall: number; reads?: string[]; t0?: number };

// 1本の接続でリクエストを送り、レスポンスの本文を1つ読む（Content-Length）。pieces = 送る断片と、断片の間の待ち
async function exchange(s: net.Socket, pieces: string[], gap: number, readGap = 0, took?: Took): Promise<string> {
  let buf = Buffer.alloc(0);
  const done = new Promise<string>((res, rej) => {
    let last = 0;
    const on = (d: Buffer) => {
      const now = Date.now();
      if (took && last > 0) took.maxStall = Math.max(took.maxStall, now - last);
      if (took) { took.t0 ??= now; (took.reads ??= []).push(`${now - took.t0}:${d.length}`); if (took.reads.length > 12) took.reads.shift(); }
      last = now;
      buf = Buffer.concat([buf, d]);
      // 読みの止まりは読んだ大きさに比例（64 KiB あたり readGap ms — 平文の切片は約 64 KiB・TLS の切片は record の約 16 KiB。どちらも同じ速さで読む。
      // 切片ごとに同じ時間だと TLS の客は平文の4倍遅く、カーネルからの読みが送りの間隔の上限を越えるまとまりになる）
      if (readGap > 0) {
        s.pause();
        setTimeout(() => s.resume(), Math.max(1, Math.round((readGap * d.length) / 65536)));
      }
      const h = buf.indexOf("\r\n\r\n");
      if (h < 0) return;
      const m = /content-length: *(\d+)/i.exec(buf.subarray(0, h).toString());
      const n = m ? +m[1] : 0;
      if (buf.length >= h + 4 + n) {
        s.off("data", on);
        const out = buf.subarray(0, h + 4 + n).toString("latin1");
        buf = buf.subarray(h + 4 + n);
        res(out);
      }
    };
    s.on("data", on);
    s.on("close", () => rej(new Error(`closed after ${buf.length} bytes`)));
  });
  done.catch(() => {});
  const w0 = Date.now();
  for (let i = 0; i < pieces.length; i++) {
    if (i > 0) await sleep(gap);
    s.write(pieces[i]);
  }
  if (took) took.span = Date.now() - w0;
  return done;
}

// サーバーの台帳: timeout = 期限で切った接続の数・shed = 入れずに閉じた接続の数・tasks = 今いる接続のtaskの数（この問い合わせの接続を含む）
function ledgerConnect(): Promise<net.Socket> {
  return connect();
}
async function ledger(): Promise<{ timeout: number; shed: number; tasks: number; fail: number; evicted: number; waiting: number; admit: number }> {
  if (ledgerFile) {
    const [timeout, shed, tasks, fail, evicted, waiting, , , , , admit] = await ledgerLine();
    return { timeout, shed, tasks, fail, evicted, waiting, admit };
  }
  const s = await ledgerConnect();
  try {
    const r = await exchange(s, ["GET /ledger HTTP/1.1\r\nHost: x\r\n\r\n"], 0);
    const [timeout, shed, tasks, fail, evicted, waiting] = r.slice(r.indexOf("\r\n\r\n") + 4).trim().split(" ").map(Number);
    return { timeout, shed, tasks, fail, evicted, waiting: waiting ?? 0, admit: -1 };
  } finally {
    s.destroy();
  }
}

// 前の検査の接続のtaskが全部出るまで待つ（conns: 4 の枠が空いてから次を始める。空く前に繋ぐと、接続は入れずに閉じられ〔shed〕、
// 期限で閉じられたのと見分けがつかない）。時間ではなく、台帳のtasksが問い合わせの接続1本だけになることで待つ
let baseTasks = -1;
// 問いの後に見張りが読んだ台帳（番号を <台帳のファイル>.req に書き、その番号の行が出るまで待つ — 見張りが混雑で遅れても、前に書かれた古い行を返さない）
let seqN = 0;
async function fresh(): Promise<Awaited<ReturnType<typeof ledger>>> {
  if (!ledgerFile) return ledger();
  seqN += 1;
  fs.writeFileSync(`${ledgerFile}.req`, String(seqN));
  for (let i = 0; ; i++) {
    const v = await ledgerLine();
    if (v[11] >= seqN) return { timeout: v[0], shed: v[1], tasks: v[2], fail: v[3], evicted: v[4], waiting: v[5], admit: v[10] };
    if (i > 600) throw new Error("the ledger watcher did not answer");
    await sleep(5);
  }
}
async function quiesce() {
  for (let i = 0; i < 600; i++) {
    const l = await fresh();
    // 台帳が別の待ち受けなら、検査するプールの task は問い合わせを含まない（0 で空き）
    if (baseTasks < 0) baseTasks = ledgerPort ? 0 : l.tasks;
    if (l.tasks <= baseTasks) return;
    await sleep(50);
  }
  throw new Error("the server did not release the previous connections");
}

// 台帳が条件を満たすまで待つ（CAP まで — ハングの保険）。満たした台帳か、満たさなかった最後の台帳を返す
async function waitLedger(ok: (l: Awaited<ReturnType<typeof ledger>>) => boolean) {
  const t0 = Date.now();
  for (;;) {
    const l = await ledger();
    if (ok(l) || Date.now() - t0 > CAP) return l;
    await sleep(50);
  }
}

// 正常なクライアントの検査: クライアント自身が期限より長く止まった（負荷でタイマーが遅れた）ときは、サーバーが閉じてよいので判定に使わず、やり直す（5回まで）
async function legit(name: string, limit: number, f: (took: Took) => Promise<{ ok: boolean; detail: string }>) {
  let slow = 0;
  for (;;) {
    await quiesce();
    const took: Took = { span: 0, maxStall: 0 };
    const r = await f(took);
    const clientSlow = Math.max(took.span, took.maxStall) >= limit;
    if (r.ok || !clientSlow || slow >= 4) {
      check(name, r.ok, r.detail + (slow > 0 ? ` (redone ${slow}x: the client itself stalled past ${limit}ms)` : ""));
      return;
    }
    slow++;
  }
}

async function normal(name: string) {
  const s = await connect();
  try {
    const r = await exchange(s, ["GET / HTTP/1.1\r\nHost: x\r\n\r\n"], 0);
    check(name, r.startsWith("HTTP/1.1 200") && r.endsWith("ok\n"), r.split("\r\n")[0]);
  } catch (e) {
    check(name, false, String(e));
  }
  s.destroy();
}

// 攻撃の接続が期限で閉じられたこと: 0バイトで閉じた・台帳の timeout が本数ぶん増えた（shed は増えない）・下限（接続を始める前から測って floor 以上）。
// 台帳は閉じた後に数え終わっているとは限らないので、増えるまで待つ（CAP まで）
async function attacked(name: string, l0: Awaited<ReturnType<typeof ledger>>, rs: { ms: number; bytes: number }[], floor: number) {
  const l1 = await waitLedger((l) => l.timeout - l0.timeout >= rs.length);
  const ok = rs.every((r) => r.ms >= floor && r.bytes === 0) && l1.timeout - l0.timeout === rs.length && l1.shed === l0.shed;
  check(name, ok, rs.map((r) => `${r.ms}ms/${r.bytes}B`).join(" ") + ` · timeout +${l1.timeout - l0.timeout} shed +${l1.shed - l0.shed} (want ≥ ${floor}ms, 0 B, +${rs.length}, +0)`);
  return ok;
}

// 攻撃: 何も送らない接続4本（conns: 4を全部占める）。台帳の問い合わせは別の待ち受けなので、quiesce の後は枠が4本とも空いている
let idleTimed = 0;
async function idle() {
  const l0 = await ledger();
  const t0 = Date.now();
  const ss = await Promise.all([0, 1, 2, 3].map(() => connect().catch(() => null)));
  const rs = await Promise.all(ss.map((s) => (s ? closedWithin(s, CAP, t0) : Promise.resolve({ ms: -1, bytes: 0 }))));
  for (const s of ss) s?.destroy();
  if (await attacked("idle", l0, rs, HEAD)) idleTimed = 4;
  else idleTimed = (await ledger()).timeout - l0.timeout;
}

// 攻撃: 頭を200 msおきに1行ずつ送り続ける
async function slowHead() {
  const l0 = await ledger();
  const t0 = Date.now();
  const s = await connect();
  const w = closedWithin(s, CAP, t0);
  s.write("GET / HTTP/1.1\r\nHost: x\r\n");
  let stop = false;
  (async () => { while (!stop && !s.destroyed) { await sleep(200); if (!s.destroyed) s.write("X-A: b\r\n"); } })();
  const r = await w;
  stop = true;
  s.destroy();
  await attacked("slow-head", l0, [r], HEAD);
}

// 攻撃: 頭を送った後、本文を200 msおきに1バイト（本文の期限は頭を受け終えてから数える — 接続の前から測れば BODY 以上）
async function slowBody() {
  const l0 = await ledger();
  const t0 = Date.now();
  const s = await connect();
  s.write("POST /echo HTTP/1.1\r\nHost: x\r\nContent-Length: 1000\r\n\r\n");
  const w = closedWithin(s, CAP, t0);
  let stop = false;
  (async () => { while (!stop && !s.destroyed) { await sleep(200); if (!s.destroyed) s.write("a"); } })();
  const r = await w;
  stop = true;
  s.destroy();
  await attacked("slow-body", l0, [r], BODY);
}

// 攻撃: パイプラインで1 MiBのレスポンスを40本頼み、読まない。送りが進まなくなってから送りの間隔の上限で閉じられる。
// 読まないので相手の閉じは見えない。台帳の timeout が1増えるまで待ってから読み始め、全部（40 MiB）が届く前に接続が終わることで確かめる
async function unread() {
  const l0 = await ledger();
  const s = await connect();
  s.write("GET /big HTTP/1.1\r\nHost: x\r\n\r\n".repeat(40));
  s.pause();
  const l1 = await waitLedger((l) => l.timeout > l0.timeout);
  const r = await new Promise<{ end: boolean; bytes: number }>((res) => {
    let bytes = 0;
    const tm = setTimeout(() => res({ end: false, bytes }), CAP);
    s.on("data", (d: Buffer) => { bytes += d.length; });
    s.on("error", () => { clearTimeout(tm); res({ end: true, bytes }); });
    s.on("close", () => { clearTimeout(tm); res({ end: true, bytes }); });
    s.resume();
  });
  check("unread", r.end && r.bytes < 40 * 1048576 && l1.timeout - l0.timeout === 1, `${r.end ? "closed" : "open"} after ${(r.bytes / 1048576).toFixed(1)} MiB · timeout +${l1.timeout - l0.timeout}`);
  s.destroy();
}

// 攻撃（TLS）: ClientHelloの途中で止まる（recordの頭5バイトと本文の一部だけ）
async function partialHello() {
  const l0 = await ledger();
  const t0 = Date.now();
  const s = await rawConnect();
  const w = closedWithin(s, CAP, t0);
  s.write(Buffer.from([0x16, 0x03, 0x01, 0x01, 0x00, 0x01, 0x00, 0x00, 0xfc, 0x03, 0x03]));
  const r = await w;
  s.destroy();
  await attacked("tls-partial-hello", l0, [r], HEAD);
}

// 正常: 頭を0.75秒かけて送る（4断片・0.25秒おき）
async function legitSlowHead(took: Took) {
  const s = await connect();
  let out;
  try {
    const r = await exchange(s, ["GET / HT", "TP/1.1\r\nHo", "st: x\r\n", "\r\n"], 250, 0, took);
    out = { ok: r.startsWith("HTTP/1.1 200"), detail: r.split("\r\n")[0] };
  } catch (e) {
    out = { ok: false, detail: `${e} (client: longest gap between reads ${took.maxStall}ms, send span ${took.span}ms, last reads [ms:bytes] ${(took.reads ?? []).join(" ")}, closed at ${took.t0 ? Date.now() - took.t0 : -1}ms)` };
  }
  s.destroy();
  return out;
}

// 正常: 本文を1.2秒かけて送る（頭の後に4断片・0.4秒おき）
async function legitSlowBody(took: Took) {
  const s = await connect();
  let out;
  try {
    const r = await exchange(s, ["POST /echo HTTP/1.1\r\nHost: x\r\nContent-Length: 40\r\n\r\n", "a".repeat(10), "a".repeat(10), "a".repeat(10), "a".repeat(10)], 400, 0, took);
    out = { ok: r.startsWith("HTTP/1.1 200") && r.endsWith("40\n"), detail: r.split("\r\n")[0] };
  } catch (e) {
    out = { ok: false, detail: `${e} (client: longest gap between reads ${took.maxStall}ms, send span ${took.span}ms, last reads [ms:bytes] ${(took.reads ?? []).join(" ")}, closed at ${took.t0 ? Date.now() - took.t0 : -1}ms)` };
  }
  s.destroy();
  return out;
}

// 正常: /big をパイプラインで k 本頼み、64 KiB あたり 50 ms の速さで止まりながら全部読む。k は送りのバッファの上限（net.ipv4.tcp_wmem の3つ目）を越える分 —
// レスポンスの送りが送りのバッファに入りきらずに待ち、頭の期限（リクエストの前から数える）を過ぎても、読み続ける相手は切られない（送りの間隔の期限で数える）
const WMEM = (() => { try { return +fs.readFileSync("/proc/sys/net/ipv4/tcp_wmem", "utf8").trim().split(/\s+/)[2]; } catch { return 4194304; } })();
async function legitSlowPipeline(took: Took, fixedPause = false) {
  const k = Math.floor(WMEM / 1048576) + 1;
  const s = await connect();
  const want = k * 1048576;
  let body = 0, last = 0, closed = false;
  const t0 = Date.now();
  const done = new Promise<void>((res) => {
    s.on("data", (d: Buffer) => {
      const now = Date.now();
      if (last > 0) took.maxStall = Math.max(took.maxStall, now - last);
      last = now;
      body += d.length;
      // 止まる時間は読んだ大きさに比例（64 KiB あたり 50 ms — 平文の切片は約 64 KiB・TLS の切片は record の約 16 KiB。どちらも同じ速さで読む）
      s.pause();
      setTimeout(() => s.resume(), fixedPause ? 50 : Math.max(1, Math.round((50 * d.length) / 65536)));
      if (body >= want) res();
    });
    s.on("close", () => { closed = true; res(); });
  });
  s.write("GET /big HTTP/1.1\r\nHost: x\r\n\r\n".repeat(k));
  await done;
  s.destroy();
  return { ok: !closed || body >= want, detail: `${k} x /big (tcp_wmem max ${WMEM}): ${closed && body < want ? "closed" : "read"} ${body} bytes in ${Date.now() - t0}ms (longest gap between reads ${took.maxStall}ms)` };
}

// 正常: 1 MiBを少しずつ読む（64 KiB あたり0.3秒止まる。全体は送りの間隔の上限より長いが、送りは進み続ける）
async function legitSlowRead(took: Took) {
  const s = await connect();
  const t0 = Date.now();
  let out;
  try {
    const r = await exchange(s, ["GET /big HTTP/1.1\r\nHost: x\r\n\r\n"], 0, 300, took);
    out = { ok: r.startsWith("HTTP/1.1 200") && r.length > 1048576, detail: `${r.split("\r\n")[0]} in ${Date.now() - t0}ms` };
  } catch (e) {
    out = { ok: false, detail: `${e} (client: longest gap between reads ${took.maxStall}ms, send span ${took.span}ms, last reads [ms:bytes] ${(took.reads ?? []).join(" ")}, closed at ${took.t0 ? Date.now() - took.t0 : -1}ms)` };
  }
  s.destroy();
  return out;
}

// 正常: keep-aliveで0.8秒おきに4本（期限はレスポンスを送り終えるたびに張り直される）
async function legitKeepAlive(took: Took) {
  const s = await connect();
  let out = { ok: true, detail: "4 requests 0.8s apart" };
  try {
    for (let i = 0; i < 4; i++) {
      if (i > 0) {
        const t0 = Date.now();
        await sleep(800);
        took.span = Math.max(took.span, Date.now() - t0);
      }
      const r = await exchange(s, ["GET / HTTP/1.1\r\nHost: x\r\n\r\n"], 0);
      out.ok = out.ok && r.startsWith("HTTP/1.1 200");
    }
  } catch (e) {
    out = { ok: false, detail: `${e} (client: longest gap between reads ${took.maxStall}ms, send span ${took.span}ms, last reads [ms:bytes] ${(took.reads ?? []).join(" ")}, closed at ${took.t0 ? Date.now() - took.t0 : -1}ms)` };
  }
  s.destroy();
  return out;
}

// 正常: ハンドラが期限より長く走る・Delayedが期限より長く待つ
async function legitLong(path: string, body: string) {
  await quiesce();
  const s = await connect();
  try {
    const r = await exchange(s, [`GET ${path} HTTP/1.1\r\nHost: x\r\n\r\n`], 0);
    check(`legit-${path.slice(1)}`, r.startsWith("HTTP/1.1 200") && r.endsWith(body), r.split("\r\n")[0]);
  } catch (e) {
    check(`legit-${path.slice(1)}`, false, String(e));
    s.destroy();
    return;
  }
  // 長い待ちの後も、次の頭の期限の内のリクエストは通る（0.5秒置く。クライアントが頭の期限より長く止まったら、やり直しの外なので判定に使わない）
  const t0 = Date.now();
  await sleep(500);
  const stalled = Date.now() - t0 >= HEAD;
  try {
    const r2 = await exchange(s, ["GET / HTTP/1.1\r\nHost: x\r\n\r\n"], 0);
    check(`legit-${path.slice(1)}-next`, r2.startsWith("HTTP/1.1 200"), r2.split("\r\n")[0]);
  } catch (e) {
    check(`legit-${path.slice(1)}-next`, stalled, String(e) + (stalled ? ` (the client itself stalled past ${HEAD}ms — not judged)` : ""));
  }
  s.destroy();
}

// 受信バッファ: 1本の接続で約1 MiBのリクエストをpipelinedで読ませた後も、サーバーの側のソケットの受信バッファ（ss の rb）は
// SO_RCVBUF 64 KiB の値（カーネルが2倍した131072）のまま（自動調整で広がらない。ringの経路は累計32 KiBを越えた時点・epollの経路は受けた時点で置く）
// 受信バッファの固定: 1 MiB のパイプラインのリクエストを送り、レスポンスを全部読んだ後もサーバーの側の rb が 131072 のまま。
// 客自身が送りの間隔の上限より長く読みを止めた（負荷でイベントループが止まった）回は、サーバーが送りの期限で切ってよいので判定に使わず、やり直す（4回まで — legit と同じ）。
// やり直しの回に期限で切られた数は、台帳の照合（ledger-timeout）の期待に足す
let rcvbufCuts = 0;
async function rcvbuf() {
  for (let a = 0; ; a++) {
    if (a > 0) await quiesce();
    const l0 = await ledger();
    const s = await connect();
    let maxStall = 0, last = 0;
    let closed = "";
    try {
      const one = "GET / HTTP/1.1\r\nHost: x\r\n\r\n";
      const n = Math.ceil(1048576 / one.length);
      let buf = "";
      let got = 0;
      const done = new Promise<void>((res, rej) => {
        s.on("data", (d: Buffer) => {
          const now = Date.now();
          if (last > 0) maxStall = Math.max(maxStall, now - last);
          last = now;
          buf += d.toString("latin1");
          let i;
          while ((i = buf.indexOf("ok\n")) >= 0) { got++; buf = buf.slice(i + 3); }
          if (got >= n) res();
        });
        s.on("close", () => rej(new Error(`closed after ${got} responses (client: longest gap between reads ${maxStall}ms)`)));
      });
      done.catch(() => {});
      for (let k = 0; k < n; k += 256) s.write(one.repeat(Math.min(256, n - k)));
      await done;
      const out = execFileSync("ss", ["-tmnH", "state", "established", `( sport = :${port} )`]).toString();
      const rb = [...out.matchAll(/rb(\d+)/g)].map((m) => +m[1]);
      check("rcvbuf", rb.length >= 1 && rb.every((v) => v === 131072), `${n} requests, server rb=${rb.join(",")} (want 131072)${a > 0 ? ` (redone ${a}x: the client itself stalled past ${SEND}ms)` : ""}`);
    } catch (e) {
      closed = String(e);
    }
    s.destroy();
    if (!closed) return;
    if (maxStall < SEND || a >= 4) { check("rcvbuf", false, closed); return; }
    await quiesce();
    rcvbufCuts += (await ledger()).timeout - l0.timeout;
  }
}

// 入場が埋まったとき（reject: なし）: 何も送らない接続4本で conns: 4 を埋めた後に繋いだ2本は、閉じられずに列で待ち、
// 埋めた接続が切られて枠が空いた後に処理される（入場を待つ接続があるとき、rt が受けの無い入場済みの接続から切る。io_uring と epoll の経路で同じ）。
// 応答が返ることと、枠を取り戻した証拠（台帳の evicted の増え ≥ 1 — 期限で空くのを待つだけの形では増えない）を見る。期限で切った数の増えは記録だけ
// （サーバーが走査の間隔より長く止まると、取り戻す前に頭の期限が来うる）
async function waitFull() {
  const l0 = await ledger();
  const ss = await Promise.all([0, 1, 2, 3].map(() => rawConnect()));
  await waitLedger((l) => l.tasks >= 4);
  const t0 = Date.now();
  const rs = await Promise.all([0, 1].map(async () => {
    try {
      const s = await connect();
      const r = await exchange(s, ["GET / HTTP/1.1\r\nHost: x\r\n\r\n"], 0);
      s.destroy();
      return { ok: r.startsWith("HTTP/1.1 200") && r.endsWith("ok\n"), ms: Date.now() - t0, d: r.split("\r\n")[0] };
    } catch (e) {
      return { ok: false, ms: Date.now() - t0, d: String(e) };
    }
  }));
  for (const s of ss) s.destroy();
  // 台帳のファイルは見張りの task が書き換えるので、取り戻しの数えが載るまで読み直す（CAP まで — 取り戻さない形はここで捕まる）
  const l1 = await waitLedger((l) => l.evicted > l0.evicted);
  waitFullEvicted = l1.evicted - l0.evicted;
  check("wait-full", rs.every((r) => r.ok) && l1.evicted - l0.evicted >= 1, rs.map((r) => `${r.ms}ms ${r.d}`).join(" / ") + ` · evicted +${l1.evicted - l0.evicted} timeout +${l1.timeout - l0.timeout} (want 200 × 2, evicted ≥ +1)`);
}
let waitFullEvicted = 0;

// 待っている間に相手が去った接続: 何も送らずに RST で去った接続は、入場しても handler を走らせない（走らせると Recv が ECONNRESET を返し fail が1つ増える）。
// 枠は /gate のハンドラ4本で埋める。ハンドラの実行中の接続は枠の取り戻しに当たらないので、枠が空くのはこちらが門のファイルを作った後だけになり、
// リセットした接続が去る前に入場することは無い（何も送らない接続で埋めると、リセットの前に取り戻しが当たりうる。その接続は生きたまま入場し、fail に数えられるのが正しい）。
// 接続を積まない対照の回と fail の増えを比べる。リクエストを送ってから送る側だけを閉じた接続には応答する
// evict: 待つのはリセットした接続だけにし、門が開いた後も、埋めた4本を閉じずに黙らせておく。枠は、待っている接続のための取り戻し（evicted）か頭の期限でしか
// 空かず、どちらもハンドラが返った後、つまりリセットが終わった後にしか起きない。空いた枠に当たるのは、去った接続だけ。戻り値の evicted で、取り戻しで空いた回だったかを呼び手が見る
async function waitGone(withGone: boolean, evict = false): Promise<{ fail: number; evicted: number }> {
  const gate = `${ledgerFile}.gate`;
  fs.rmSync(gate, { force: true });
  const l0 = await ledger();
  const ss = await Promise.all([0, 1, 2, 3].map(() => rawConnect()));
  const held = ss.map((s) => exchange(s, ["GET /gate HTTP/1.1\r\nHost: x\r\n\r\n"], 0));
  await waitLedger((l) => l.tasks >= 4);
  const extra: Promise<unknown>[] = [];
  if (withGone) {
    const r = await rawConnect();
    const rc = new Promise<void>((res) => r.on("close", () => res()));
    r.resetAndDestroy();
    await rc;
  }
  if (withGone && !evict) {
    const f = await rawConnect();
    f.end();
    extra.push(closedWithin(f, CAP));
    const h = await rawConnect();
    let got = "";
    h.on("data", (d: Buffer) => { got += d.toString("latin1"); });
    const hc = new Promise<void>((res) => { h.on("close", () => res()); h.on("end", () => res()); });
    h.end("GET / HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n");
    extra.push(hc.then(() => check("wait-halfclose", got.startsWith("HTTP/1.1 200") && got.endsWith("ok\n"), got.split("\r\n")[0] || "no response")));
    // 積んだことは台帳の waiting で見る（去った接続は数えから外れうるので、半分閉じた2本 — f と h — が待つまで）
    await waitLedger((l) => l.waiting >= 2);
  }
  fs.writeFileSync(gate, "");
  await Promise.all(held);
  // 埋めた4本の頭の期限が先に来た回は、取り戻しの回にならない（どちらも起きなければ CAP まで待って抜ける）
  if (evict) await waitLedger((l) => l.evicted > l0.evicted || l.timeout > l0.timeout);
  for (const s of ss) s.destroy();
  await Promise.all(extra);
  // この回の接続（埋めた4本・去った接続・半分閉じた2本）が全部入場して出るまで待つ。台帳のファイルは見張りの task が書くので遅れうる。
  // tasks が 0 でも、まだ入場していない接続の失敗は載っていない（待っている接続を残して次の回へ進むと、その失敗が次の回に数えられる）。
  // 入場の累計で、この回の接続が全部入場したことを見る（srv の台帳の行は、入場の累計を tasks より先に読む）
  const n = l0.admit + 4 + (withGone ? (evict ? 1 : 3) : 0);
  await waitLedger((l) => l.admit >= n && l.tasks <= baseTasks);
  await quiesce();
  fs.rmSync(gate, { force: true });
  // 次の要求を待つ接続（埋めた4本）が、枠の取り戻しか頭の期限で切られた分。その handler は期限切れの誤りで終わって fail に数えられるので引く。
  // 残りがリセットした接続の handler の分
  const l1 = await ledger();
  const evicted = l1.evicted - l0.evicted;
  return { fail: l1.fail - l0.fail - evicted - (l1.timeout - l0.timeout), evicted };
}

// wait-gone = ハンドラが終わって空いた枠・wait-gone-evict = 取り戻しで空いた枠に、去った接続が当たる
async function goneChecks() {
  try {
    await quiesce();
    const d0 = (await waitGone(false)).fail;
    const d1 = (await waitGone(true)).fail;
    check("wait-gone", d1 === d0, `fail +${d1} with a reset connection, +${d0} without (want equal)`);
    // サーバーが取り戻しの間隔より長く止まると、先に頭の期限で枠が空く。その回は取り戻しの回として数えず、やり直す
    let n = 0;
    let e = await waitGone(true, true);
    while (e.fail === 0 && e.evicted === 0 && n < 9) { n++; e = await waitGone(true, true); }
    check("wait-gone-evict", e.fail === 0 && e.evicted >= 1, `fail +${e.fail} evicted +${e.evicted} with a reset connection (want 0 and ≥ 1)${n > 0 ? ` (redone ${n}x)` : ""}`);
  } catch (e) {
    check("wait-gone", false, String(e));
  }
}

// 各段の前に、前の段の接続のtaskが出るのを待つ（quiesce）
const step = async (f: () => Promise<void>) => { await quiesce(); await f(); };
// Ledgerの "cut died borrowed workers"
async function cutLedger(): Promise<number[]> {
  if (ledgerFile) return (await ledgerLine()).slice(6);
  const s = await ledgerConnect();
  try {
    const r = await exchange(s, ["GET /cut HTTP/1.1\r\nHost: x\r\n\r\n"], 0);
    return r.slice(r.indexOf("\r\n\r\n") + 4).trim().split(" ").map(Number);
  } finally {
    s.destroy();
  }
}

// 天井が埋まった構成: 読まない相手の接続（送りの列で予約を越えて伸びる）は天井を越えて切られ、cutに数えられる
async function unreadCut() {
  const [c0, d0] = await cutLedger();
  const s = await connect();
  const w = closedWithin(s, CAP);
  s.write("GET /big HTTP/1.1\r\nHost: x\r\n\r\n".repeat(40));
  s.pause();
  const r = await w;
  s.destroy();
  // 切った数は閉じた後に数え終わっているとは限らないので、増えるまで待つ（CAP まで）
  let c1 = c0, d1 = d0;
  for (const t1 = Date.now(); Date.now() - t1 <= CAP; await sleep(50)) { [c1, d1] = await cutLedger(); if (c1 > c0 && d1 > d0) break; }
  check("unread-cut", r.ms >= 0 && c1 - c0 === 1 && d1 - d0 === 1, `${r.ms}ms cut ${c0}→${c1} died ${d0}→${d1}`);
}

// 同時に4本（conns: 4の全部。TLSなら握手から同時）が応答を受け、どれも切られない。待っている間の借りは0
async function concurrent4() {
  // この段が見るのは、天井の内の同時4本が天井で切られないこと（cut が増えない）と、4本とも答えが返ること。
  // 頭の期限（TLS は握手を含めて SLOW_TLS_HW）で切られた回は、この段の問いの外なので、期限で切った数（timeout）の増えで見分けてやり直す（5回まで）
  for (let n = 0; ; n++) {
    const [c0] = await cutLedger();
    const t0 = (await ledger()).timeout;
    const ss: net.Socket[] = [];
    try {
      // 接続の失敗（切られた接続のリセット）は、その1本の失敗として数える
      const st = await Promise.allSettled([0, 1, 2, 3].map(async () => {
        const s = await connect();
        ss.push(s);
        return exchange(s, ["GET / HTTP/1.1\r\nHost: x\r\n\r\n"], 0);
      }));
      const all = st.map((r) => (r.status === "fulfilled" ? r.value : `error: ${r.reason}`));
      const ok = all.every((r) => r.startsWith("HTTP/1.1 200"));
      for (const s of ss) s.destroy();
      // 4本の task が全部出てから読む（出た後なら、切られた task は cut に数え終わっている）
      await quiesce();
      const [c1] = await cutLedger();
      const t1 = (await ledger()).timeout;
      if (!ok && c1 === c0 && t1 > t0 && n < 4) continue;
      check("concurrent-4", ok && c1 === c0, `${all.filter((r) => r.startsWith("HTTP/1.1 200")).length}/4 ok · cut ${c0}→${c1}${n > 0 ? ` (redone ${n}x: cut by the head deadline)` : ""}${ok ? "" : ` · ${all.filter((r) => !r.startsWith("HTTP/1.1 200")).map((r) => r.slice(0, 120)).join(" / ")}`}`);
      return;
    } catch (e) {
      for (const s of ss) s.destroy();
      check("concurrent-4", false, String(e));
      return;
    }
  }
}

// 握手と1リクエストの後に待っている接続3本と、/cutを読む1本: 借りを持てるのはワーカーが手元に持つtask（ワーカーごとに1本）だけで、
// 借りは単位1つ（64 KiB）に収まる。切り替えて待つtaskは借りを返す。借りの和 ≤ min(ワーカー数, 4) × 64 KiB
async function idleBorrow() {
  const ss = await Promise.all([0, 1, 2].map(() => connect()));
  await Promise.all(ss.map((s) => exchange(s, ["GET / HTTP/1.1\r\nHost: x\r\n\r\n"], 0)));
  // 応答の後に待ちへ切り替えた task は借りを返す。返し終えるまで待つ（CAP まで — 返さない形はここで捕まる）
  let b = 0, w = 0;
  for (const t1 = Date.now(); ; await sleep(50)) { [, , b, w] = await cutLedger(); if (b <= Math.min(w, 4) * 65536 || Date.now() - t1 > CAP) break; }
  check("idle-borrowed", b <= Math.min(w, 4) * 65536, `borrowed=${b} workers=${w}`);
  for (const s of ss) s.destroy();
  await quiesce();
}

// 頭の期限が長い構成: 頭を送った後に本文を少しずつ送る接続は、本文の期限（頭の期限より前）で切られる。何も送らない接続は、
// 頭の期限より前には切られず、頭の期限 + 許す遅れの内に切られる
// 頭は張った直後の訪問（区画 e + 2 — 約2秒以内）の後に送る: 本文の期限を書いた時点で、接続は頭の期限の区画に居る
async function earlyDeadlines() {
  const t0 = Date.now();
  const b = await connect();
  const ss = await Promise.all([0, 1].map(() => connect()));
  const ws = ss.map((s) => closedWithin(s, early + CAP, t0));
  await sleep(2500);
  b.write("POST /echo HTTP/1.1\r\nHost: x\r\nContent-Length: 1000\r\n\r\n");
  const wh = Date.now();
  const wb = closedWithin(b, early + CAP, t0);
  let stop = false;
  (async () => { while (!stop && !b.destroyed) { await sleep(200); if (!b.destroyed) b.write("a"); } })();
  const rb = await wb;
  stop = true;
  b.destroy();
  // 本文の期限が効いた = 頭の期限より前に閉じた（接続の前から測って early 未満 — 頭の期限はサーバーの経過で early 以上でしか効かない）。
  // 早く切らない = 頭を送ってから BODY 以上（50 ms は粗い時刻の切り捨ての分）
  const fromHead = rb.ms - (wh - t0);
  check("early-body", rb.ms >= 0 && rb.ms < early && fromHead >= BODY - 50 && rb.bytes === 0, `${fromHead}ms after the head · ${rb.ms}ms after connecting/${rb.bytes}B (want ≥ ${BODY - 50} and < head ${early}ms)`);
  const rs = await Promise.all(ws);
  for (const s of ss) s.destroy();
  check("early-idle", rs.every((r) => r.ms >= early && r.bytes === 0), rs.map((r) => `${r.ms}ms/${r.bytes}B`).join(" ") + ` (want ≥ head ${early}ms, 0 B)`);
}

if (early > 0) {
  await normal("normal-before");
  await earlyDeadlines();
  await normal("normal-after");
  console.log(`check: ${passed} passed, ${failed} failed`);
  process.exit(failed > 0 ? 1 : 0);
}

if (process.argv.includes("--gone")) {
  await normal("normal-before");
  await goneChecks();
  console.log(`check: ${passed} passed, ${failed} failed`);
  process.exit(failed > 0 ? 1 : 0);
}

if (full) {
  await normal("normal-before");
  await concurrent4();
  await idleBorrow();
  await unreadCut();
  await normal("normal-after-cut");
  await concurrent4();
  console.log(`check: ${passed} passed, ${failed} failed`);
  process.exit(failed > 0 ? 1 : 0);
}


await step(() => normal("normal-before"));
await step(idle);
await step(() => normal("normal-after-idle"));
await step(slowHead);
await step(slowBody);
await step(unread);
if (useTls) await step(partialHello);
await step(() => normal("normal-after-attacks"));
await step(rcvbuf);
// Ledger: 攻撃の接続（何も送らない4本・頭・本文・読まない〔・TLSのhandshakeの途中〕）は、どれもプールの節のtimeoutに数えられ、
// 枠に入れずに閉じた接続（shed）の数は idle の段で見た数と一致する（ほかの段の接続は shed されない）
try {
  await quiesce();
  const l = await ledger();
  const want = idleTimed + (useTls ? 4 : 3) + rcvbufCuts;
  check("ledger-timeout", l.timeout === want && l.shed === 0, `timeout=${l.timeout} shed=${l.shed} (want ${want} and 0)`);
} catch (e) {
  check("ledger-timeout", false, String(e));
}
await legit("legit-slow-head", HEAD, legitSlowHead);
await legit("legit-slow-body", BODY, legitSlowBody);
await legit("legit-slow-read", SEND, legitSlowRead);
await legit("legit-slow-pipeline", SEND, legitSlowPipeline);
// TLS: 切片（record 約 16 KiB）ごとに 50 ms 止まる遅い読み。サーバーの接続の task は深い深度で待ちながら region の上限を上げる。
// その後の wait-full で、待たせた接続の task がその深度へ入っても、前の task が上げた上限を自分の計上に数えず、天井で切られないこと（ledger-cut）
if (useTls) await legit("legit-slow-pipeline-fixed", SEND, (t) => legitSlowPipeline(t, true));
await legit("legit-keepalive", HEAD, legitKeepAlive);
await legitLong("/sleep", "slept\n");
await legitLong("/delay", "late\n");
await step(waitFull);
if (!useTls) await goneChecks();
try {
  await quiesce();
  const l = await ledger();
  check("wait-full-noshed", l.shed === 0, `shed=${l.shed} (want 0)`);
} catch (e) {
  check("wait-full-noshed", false, String(e));
}
// 天井に空きがある構成: 期限で切った接続のほかに、天井で切られた接続は無い
{
  const [c] = await cutLedger();
  check("ledger-cut", c === 0, `cut=${c}`);
}
console.log(`check: ${passed} passed, ${failed} failed`);
process.exit(failed > 0 ? 1 : 0);
