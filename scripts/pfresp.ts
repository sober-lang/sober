// pfresp（profcov の実行の照合が使う）: httparena のサーバへ決まった要求の列を1本の keep-alive の接続で順に送り、レスポンスを全部受けて
// 標準出力へ書く（Date ヘッダの行は値を消す — 時計に依る）。プロファイルありとなしのサーバの出力をバイトで比べる。
//   node --experimental-strip-types scripts/pfresp.ts <port>
// 要求の列 = profgen.sh の題材（プロファイルの比を取った経路: pipeline・hdr・jsoncomp・bget・bpost・bchunk）と、/json/{件数}?m= の7本（gzip なしとあり）
import * as net from "node:net";

const reqs: string[] = [
  "GET /pipeline HTTP/1.1\r\nHost: localhost\r\n\r\n",
  "GET /baseline11?a=1&b=2 HTTP/1.1\r\nHost: localhost:8080\r\nUser-Agent: Mozilla/5.0 (X11; Linux x86_64; rv:128.0) Gecko/20100101 Firefox/128.0\r\n" +
    "Accept: text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8\r\nAccept-Language: en-US,en;q=0.5\r\nAccept-Encoding: identity\r\n" +
    "Connection: keep-alive\r\nCache-Control: no-cache\r\nPragma: no-cache\r\n\r\n",
  "GET /baseline11?a=13&b=42 HTTP/1.1\r\nHost: localhost:8080\r\n\r\n",
  "POST /baseline11?a=13&b=42 HTTP/1.1\r\nHost: localhost:8080\r\nContent-Length: 2\r\n\r\n20",
  "POST /baseline11?a=13&b=42 HTTP/1.1\r\nHost: localhost:8080\r\nTransfer-Encoding: chunked\r\n\r\n2\r\n20\r\n0\r\n\r\n",
];
for (const q of ["1?m=3", "5?m=7", "10?m=2", "15?m=5", "25?m=4", "40?m=8", "50?m=6"]) {
  reqs.push(`GET /json/${q} HTTP/1.1\r\nHost: localhost:8080\r\n\r\n`);
  reqs.push(`GET /json/${q} HTTP/1.1\r\nHost: localhost:8080\r\nAccept-Encoding: gzip, br\r\n\r\n`);
}

const port = Number(process.argv[2]);
const s = net.connect(port, "127.0.0.1");
let buf = Buffer.alloc(0);
let i = 0;
const out: Buffer[] = [];
// 1本のレスポンスの終わり（Content-Length か chunked の最後の 0 の塊）。まだ揃っていなければ -1
const end = (b: Buffer): number => {
  const h = b.indexOf("\r\n\r\n");
  if (h < 0) return -1;
  const head = b.subarray(0, h).toString("latin1");
  const cl = /content-length:\s*(\d+)/i.exec(head);
  if (cl) return b.length >= h + 4 + Number(cl[1]) ? h + 4 + Number(cl[1]) : -1;
  if (/transfer-encoding:\s*chunked/i.test(head)) { const z = b.indexOf("\r\n0\r\n\r\n", h); return z < 0 ? -1 : z + 7; }
  return h + 4;
};
s.on("connect", () => s.write(reqs[0]));
s.on("data", (d) => {
  buf = Buffer.concat([buf, d]);
  for (let e = end(buf); e >= 0; e = end(buf)) {
    const r = buf.subarray(0, e);
    buf = buf.subarray(e);
    out.push(Buffer.from(`== ${i}\n`), Buffer.from(r.toString("latin1").replace(/^(date:)[^\r]*/im, "$1 -"), "latin1"), Buffer.from("\n"));
    i++;
    if (i === reqs.length) { s.end(); process.stdout.write(Buffer.concat(out)); process.exit(0); }
    s.write(reqs[i]);
  }
});
s.on("close", () => { if (i !== reqs.length) { console.error(`pfresp: closed after ${i} of ${reqs.length} responses`); process.exit(1); } });
s.on("error", (e) => { console.error(`pfresp: ${e.message}`); process.exit(2); });
