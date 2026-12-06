// 同時に少しずつ届く大きい本文の検査: n本の接続が、それぞれ大きさbodyの本文のPOSTを、chバイトずつiv ms間隔で送る（mode = cl: Content-Length・
// chunked: chバイトのchunkの列・h2: HTTP/2〔h2c〕の接続1本にストリーム1本で、chバイトずつのDATA・h2cl: h2にcontent-lengthを付けた形）。全部の接続が最後の1バイト（chunkedは終わりのchunk）の手前まで送ったら、サーバー（pid）のRssAnonの増えを読み、
// 残りを送って全部の応答（本文の長さ）を待つ。全部が受け終え、1本あたりの増えが本文のlim倍以下なら0で終わる
//   node bodyconc.ts <port> <pid> <mode> <n> <body> <ch> <iv> <lim>
import net from "node:net";
import http2 from "node:http2";
import { readFileSync } from "node:fs";
const [port, pid, mode, nS, bS, cS, iS, limS] = process.argv.slice(2);
const n = +nS, body = +bS, ch = +cS, iv = +iS, lim = +limS;
const anon = () => +(readFileSync(`/proc/${pid}/status`, "utf8").match(/RssAnon:\s+(\d+)/)![1]) * 1024;
const get = (path: string) => new Promise<string>((res) => {
  const s = net.connect(+port, "127.0.0.1", () => s.write(`GET ${path} HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n`));
  let d = ""; s.on("data", (b) => { d += b.toString(); }); s.on("close", () => res(d.split("\r\n\r\n")[1] ?? "")); s.on("error", () => res(""));
});
// 温める（ワーカーのスロットとページの初回の確保を数えない）
for (let i = 0; i < 8; i++) await get("/led");
const a0 = anon();
const junk = Buffer.alloc(ch, 0x61);
let held = 0;
let release: () => void = () => {};
const gate = new Promise<void>((r) => { release = r; });
const one = () => new Promise<string>((res) => {
  const s = net.connect(+port, "127.0.0.1");
  let d = "";
  s.on("data", (b) => { d += b.toString(); const i = d.indexOf("\r\n\r\n"); if (i >= 0 && d.length > i + 4) { s.destroy(); res(d.slice(i + 4)); } });
  s.on("close", () => res(d === "" ? "closed" : d));
  s.on("error", () => {});
  s.on("connect", () => {
    s.write(`POST / HTTP/1.1\r\nHost: x\r\n` + (mode === "cl" ? `Content-Length: ${body}` : `Transfer-Encoding: chunked`) + `\r\n\r\n`);
    // 最後に送る分: clは本文の最後の1バイト・chunkedは終わりのchunk
    let left = mode === "cl" ? body - 1 : body;
    const step = () => {
      if (left === 0) {
        if (++held === n) setTimeout(() => release(), 300);
        gate.then(() => s.write(mode === "cl" ? "a" : "0\r\n\r\n"));
        return;
      }
      const c = Math.min(ch, left);
      s.write(mode === "cl" ? junk.subarray(0, c) : Buffer.concat([Buffer.from(c.toString(16) + "\r\n"), junk.subarray(0, c), Buffer.from("\r\n")]));
      left -= c;
      setTimeout(step, iv);
    };
    step();
  });
});
// HTTP/2: 最後の1バイトを残して送り、門が開いたら送り終える
const oneH2 = () => new Promise<string>((res) => {
  const c = http2.connect(`http://127.0.0.1:${port}`);
  c.on("error", () => {});
  const r = c.request(mode === "h2cl" ? { ":method": "POST", ":path": "/", "content-length": `${body}` } : { ":method": "POST", ":path": "/" });
  let d = "";
  r.on("data", (b) => { d += b.toString(); });
  r.on("end", () => { c.close(); res(d); });
  r.on("error", () => { c.destroy(); res("closed"); });
  let left = body - 1;
  const step = () => {
    if (left === 0) {
      if (++held === n) setTimeout(() => release(), 300);
      gate.then(() => r.end(junk.subarray(0, 1)));
      return;
    }
    const k = Math.min(ch, left);
    r.write(junk.subarray(0, k));
    left -= k;
    setTimeout(step, iv);
  };
  step();
});
const all = Array.from({ length: n }, mode === "h2" || mode === "h2cl" ? oneH2 : one);
await gate;
const per = (anon() - a0) / n;
const got = await Promise.all(all);
const bad = got.filter((g) => g !== `${body}`).length;
const v = `bodyconc ${mode}: ${n} conns × ${body} B in ${ch} B / ${iv} ms, done ${n - bad}/${n}, anon +${(per / body).toFixed(2)}× body per conn (limit ${lim}×), borrowed ${await get("/led")}`;
if (bad > 0 || per > lim * body) { console.log(`FAIL ${v}`); process.exit(1); }
console.log(`ok ${v}`);
process.exit(0);
