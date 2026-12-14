// h2gather.ts <port> <path> <波の数>: h2c の接続 1 本で、要求 32 本を同時に送る波を順に送り、"ok=<応答の数（本文に0xA5〔SOBER_MUX_POISONの塗り〕がある応答は数えない）> bytes=<本文のバイトの和>" を出す（fusecheck の集める送りの節）
import http2 from "node:http2";
const [port, path, wavesS] = process.argv.slice(2);
const s = http2.connect(`http://127.0.0.1:${port}`);
s.on("error", () => {});
let ok = 0, bytes = 0;
for (let w = 0; w < Number(wavesS); w++) {
  await Promise.all(Array.from({ length: 32 }, () => new Promise<void>((res) => {
    const q = s.request({ ":path": path });
    let n = 0;
    let bad = false;
    q.on("data", (d: Buffer) => { n += d.length; bad ||= d.includes(0xa5); });
    q.on("end", () => { if (!bad) ok++; bytes += n; res(); });
    q.on("error", () => res());
    q.end();
  })));
}
console.log(`ok=${ok} bytes=${bytes}`);
s.close();
