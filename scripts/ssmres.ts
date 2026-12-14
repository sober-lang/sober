// ssmres.ts <port> <接続の数> <多重度> <要求の数>: h2c（事前知識）で接続を張り、各接続で多重度の数だけ同時に /w を流して要求の数を送り終えたら、
// 全部の接続を一斉に閉じる。"done <成功の数>" を出す（scripts/parbudget.sh の⑲ — 共有の列の常駐）
import * as http2 from "node:http2";

const [port, nc, m, total] = process.argv.slice(2).map(Number);
let sent = 0, ok = 0;
const sessions: http2.ClientHttp2Session[] = [];
function one(s: http2.ClientHttp2Session): Promise<void> {
  return new Promise((res) => {
    if (s.destroyed || s.closed) return res();
    let r: http2.ClientHttp2Stream;
    try { r = s.request({ ":path": "/w" }); } catch { return res(); }
    r.on("response", (h) => { if (h[":status"] === 200) ok++; });
    r.on("data", () => {});
    r.on("end", () => res());
    r.on("error", () => res());
    r.end();
  });
}
async function lane(s: http2.ClientHttp2Session): Promise<void> {
  while (sent < total && !s.destroyed && !s.closed) {
    sent++;
    await one(s);
  }
}
const lanes: Promise<void>[] = [];
for (let i = 0; i < nc; i++) {
  const s = http2.connect(`http://127.0.0.1:${port}`);
  s.on("error", () => {});
  sessions.push(s);
  for (let j = 0; j < m; j++) lanes.push(lane(s));
}
await Promise.all(lanes);
for (const s of sessions) s.destroy();
console.log(`done ${ok}`);
