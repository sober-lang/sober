// stackcheck の客: <port> <conns> <n> [--tls] [--again <ms>] [--cap <ms>] [--stall <port>]
// conns本の接続で、keep-aliveのbaselineの3形（GET・POST Content-Length・POST chunked — benchのget / post_cl / post_chunkedと同じ形）をn往復ずつ送って閉じる。--tls ならTLSで（握手から）。
// --again <ms>: 全部閉じた後に、新しいconns本の接続で「1往復 → ms待つ → 1往復 → サーバーが閉じるのを待つ」を行う。返却の走査（rdl.sober rdlTrim）が2回の待ちのどちらにも来れば、
// 2回目の返却が要求の最中の深さreq_hwを読む。
//   返却は期限の輪の区画の訪問でだけ起き、最初の訪問は接続が輪に入ってから約1秒後で、その直前の約0.27秒に走っていない接続だけを返す。最初の訪問が1回目の待ちに入る条件は、
//   1往復目が早く終わること。張り始めからprobeMaxを越えて1往復目が終わった接続が1本でもあれば、全部閉じて新しい接続で張り直す（probeTries回まで）。
//   最後の待ちは時間で切らず、サーバーが受けの期限（headWait）の満了で閉じるのを待つ。満了は輪の走査の訪問で、返却はその訪問の先頭で走る。
// --cap <ms>（既定4000）: 最後の要求からその時間を過ぎて閉じられた接続は数えない（上限の時間）
// --stall <port>: 上限の時間に閉じられていない接続があれば、その時点の記録を標準エラーへ出す:
//   stall lport=<客の側のport> end=open（閉じられていない接続ごと）・平文の<port>の /ledger の本文（ledger: の行 — サーバーをSOBER_CONN_DUMPで立てれば、
//   その読みで接続のtaskの状態がサーバーの標準エラーに出る）・環境変数STACKCHECK_STALLのシェルの文の出力（サーバーのスレッドとソケットの状態）
// サーバーが閉じた接続はどれも end lport=<port> ms=<最後の要求からの時間> を標準エラーへ
// 印字: ok <往復の数>（張り直した組は数えない）。--again なら closed <上限の時間までにサーバーが閉じた本数> と
//   probe <ok | slow> <組ごとの、1往復目がいちばん遅い接続の時間（ms）…>。slow = どの組も条件を満たさなかった（待ちは測っていない）
// STACKCHECK_SLOW=<ms>x<k>（開発用）: 最初のk組の1往復目を遅らせる
import { connect as pconnect } from "node:net";
import { execSync } from "node:child_process";
import { get } from "node:http";
import { connect as tconnect } from "node:tls";
const [port, conns, n] = process.argv.slice(2, 5).map(Number);
const opt = (name: string, def: number) => { const i = process.argv.indexOf(name); return i > 0 ? Number(process.argv[i + 1]) : def; };
const useTls = process.argv.includes("--tls");
const again = opt("--again", 0), cap = opt("--cap", 4000), stallPort = opt("--stall", 0);
const probeMax = 250, probeTries = 3;
const [slowMs, slowSets] = (process.env.STACKCHECK_SLOW ?? "0x0").split("x").map(Number);
const reqs = [
  "GET /baseline11?a=13&b=42 HTTP/1.1\r\nHost: x\r\n\r\n",
  "POST /baseline11?a=13&b=42 HTTP/1.1\r\nHost: x\r\nContent-Length: 2\r\n\r\n20",
  "POST /baseline11?a=13&b=42 HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n2\r\n20\r\n0\r\n\r\n",
];
let ok = 0;

// 接続を1本張り、応答1つ（Content-Lengthの本文まで）ごとにonResponseを呼ぶ
function dial(onReady: () => void, onResponse: () => void) {
  const s = useTls ? tconnect({ port, host: "127.0.0.1", rejectUnauthorized: false }) : pconnect(port, "127.0.0.1");
  let buf = "";
  s.on(useTls ? "secureConnect" : "connect", onReady);
  s.on("data", d => {
    buf += d.toString();
    const k = buf.indexOf("\r\n\r\n");
    if (k < 0) return;
    const m = /Content-Length: (\d+)/i.exec(buf), end = k + 4 + (m ? +m[1] : 0);
    if (buf.length >= end) { buf = buf.slice(end); onResponse(); }
  });
  s.on("error", () => {});
  return s;
}

// conns本の接続でn往復ずつ送って閉じる
function trips(): Promise<void> {
  return new Promise(done => {
    let left = conns;
    for (let c = 0; c < conns; c++) {
      let i = 0;
      const next = () => { if (i < n) s.write(reqs[i++ % 3]); else s.end(); };
      const s = dial(next, () => { ok++; next(); });
      s.on("close", () => { if (--left === 0) done(); });
    }
  });
}

type Conn = { s: ReturnType<typeof dial>; lport: number; first: number; last: number; ended: boolean };

// conns本を張って1往復ずつ送る。全部の応答が届いたら、その接続の列を返す
function firstTrips(delay: number): Promise<Conn[]> {
  return new Promise(done => {
    let left = conns;
    const cs: Conn[] = [];
    for (let c = 0; c < conns; c++) {
      const t0 = Date.now();
      const s = dial(() => { x.lport = (s as any).localPort; setTimeout(() => s.write(reqs[0]), delay); }, () => {
        ok++;
        if (x.first < 0) { x.first = Date.now() - t0; if (--left === 0) done(cs); }
      });
      const x: Conn = { s, lport: 0, first: -1, last: 0, ended: false };
      cs.push(x);
    }
  });
}

const closedAll = (cs: Conn[]) => Promise.all(cs.map(x => new Promise<void>(r => { if (x.s.closed) r(); else x.s.on("close", () => r()); })));

function stall(cs: Conn[]) {
  const open = cs.filter(x => !x.ended);
  if (open.length === 0) return;
  for (const x of open) console.error(`stall lport=${x.lport} end=open`);
  get({ host: "127.0.0.1", port: stallPort, path: "/ledger", timeout: 2000 }, r => {
    let b = "";
    r.on("data", d => (b += d));
    r.on("end", () => {
      for (const l of b.split("\n")) if (l) console.error(`ledger: ${l}`);
      if (process.env.STACKCHECK_STALL) { try { console.error(execSync(process.env.STACKCHECK_STALL, { shell: "/bin/bash", timeout: 5000 }).toString().trimEnd()); } catch (e) { console.error(`stall: ${e}`); } }
    });
  }).on("error", e => console.error(`ledger: ${e}`));
}

// 1往復を終えた接続で、again ms待つ → 1往復 → サーバーが閉じるのを待つ。上限の時間までに閉じられた本数を返す
async function waits(cs: Conn[]): Promise<number> {
  await new Promise(r => setTimeout(r, again));
  let closed = 0;
  for (const x of cs) {
    x.s.on("end", () => { const ms = Date.now() - x.last; x.ended = true; if (ms <= cap) closed++; console.error(`end lport=${x.lport} ms=${ms}`); });
    x.last = Date.now();
    x.s.write(reqs[0]);
  }
  const timer = stallPort > 0 ? setTimeout(() => stall(cs), cap) : undefined;
  await closedAll(cs);
  clearTimeout(timer);
  return closed;
}

await trips();
if (again > 0) {
  const worst: number[] = [];
  let closed = 0, fast = false;
  while (!fast && worst.length < probeTries) {
    const cs = await firstTrips(worst.length < slowSets ? slowMs : 0);
    worst.push(Math.max(...cs.map(x => x.first)));
    fast = worst[worst.length - 1] <= probeMax;
    if (fast) { closed = await waits(cs); } else { ok -= conns; for (const x of cs) x.s.end(); await closedAll(cs); }
  }
  console.log(`ok ${ok}\nclosed ${closed}\nprobe ${fast ? "ok" : "slow"} ${worst.join(" ")}`);
} else console.log(`ok ${ok}`);
