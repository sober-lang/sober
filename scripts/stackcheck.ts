// stackcheck の客: keep-alive の baseline の 3 形（GET・POST Content-Length・POST chunked — bench の get / post_cl / post_chunked と同じ形）を conns 本の接続で n 往復ずつ。--tls ならTLSで（握手から）。
// --idle <ms> なら、n 往復の後に接続を開いたまま ms 待ってから閉じる（待っている接続のエリアの死んだページを返す走査を通す。rdl.sober rdlTrim）。
// --again <ms> なら、n 往復の後に ms 待ってから、もう1往復してから --idle に入る（待ち → 要求 → 待ち。2回目のtrimが要求の最中の深さ req_hw を読む）。往復の数は n + 1
// --idle server なら、最後の往復の後は自分から閉じず、サーバーが受けの期限（headWait）の満了で閉じるのを待つ。満了は期限の輪の走査の訪問で、rdlTrimはその訪問の
// 先頭で走るので、閉じられた接続はその後の走査の訪問を受けている（時間の長さではなく、サーバーの走査を条件に待つ）。--cap <ms>（既定4000）= 最後の要求からその時間を過ぎて閉じられた接続は数えない（上限の時間）。
// --stall <port>: 上限の時間（最後の接続の最後の要求 + cap）に閉じられていない接続があれば、止まった時点の記録を標準エラーへ出す:
//   stall lport=<客の側のport> end=open（閉じられていない接続ごと）・plainの<port>の /ledger の本文（ledger: の行 — サーバーをSOBER_CONN_DUMPで立てれば、
//   その読みで接続のtaskの状態がサーバーの標準エラーに出る）・環境変数STACKCHECK_STALLのシェルの文の出力（サーバーのスレッドとソケットの状態）
// 閉じられた接続はどれも end lport=<port> ms=<最後の要求からの時間> を標準エラーへ
// 印字: ok <往復の数> と closed <上限の時間までにサーバーが閉じた本数>
import { connect as pconnect } from "node:net";
import { execSync } from "node:child_process";
import { get } from "node:http";
import { connect as tconnect } from "node:tls";
const [port, conns, n] = process.argv.slice(2, 5).map(Number);
const useTls = process.argv.includes("--tls");
const ia = process.argv.indexOf("--idle");
const byServer = ia > 0 && process.argv[ia + 1] === "server";
const idle = ia > 0 && !byServer ? Number(process.argv[ia + 1]) : 0;
const ca = process.argv.indexOf("--cap");
const cap = ca > 0 ? Number(process.argv[ca + 1]) : 4000;
const ga = process.argv.indexOf("--again");
const again = ga > 0 ? Number(process.argv[ga + 1]) : 0;
const reqs = [
  "GET /baseline11?a=13&b=42 HTTP/1.1\r\nHost: x\r\n\r\n",
  "POST /baseline11?a=13&b=42 HTTP/1.1\r\nHost: x\r\nContent-Length: 2\r\n\r\n20",
  "POST /baseline11?a=13&b=42 HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked\r\n\r\n2\r\n20\r\n0\r\n\r\n",
];
const sa = process.argv.indexOf("--stall");
const stallPort = sa > 0 ? Number(process.argv[sa + 1]) : 0;
let done = 0, ok = 0, closed = 0, finals = 0, lastMax = 0;
let stallTimer: ReturnType<typeof setTimeout> | undefined;
const ends: boolean[] = [], lports: number[] = [];
const stall = () => {
  const open = ends.map((e, c) => (e ? -1 : c)).filter(c => c >= 0);
  if (open.length === 0) return;
  for (const c of open) console.error(`stall lport=${lports[c]} end=open`);
  get({ host: "127.0.0.1", port: stallPort, path: "/ledger", timeout: 2000 }, r => {
    let b = "";
    r.on("data", d => (b += d));
    r.on("end", () => {
      for (const l of b.split("\n")) if (l) console.error(`ledger: ${l}`);
      if (process.env.STACKCHECK_STALL) { try { console.error(execSync(process.env.STACKCHECK_STALL, { shell: "/bin/bash", timeout: 5000 }).toString().trimEnd()); } catch (e) { console.error(`stall: ${e}`); } }
    });
  }).on("error", e => console.error(`ledger: ${e}`));
};
for (let c = 0; c < conns; c++) {
  const s = useTls ? tconnect({ port, host: "127.0.0.1", rejectUnauthorized: false }) : pconnect(port, "127.0.0.1");
  let i = 0, buf = "", last = 0;
  ends.push(false); lports.push(0);
  const final = () => { last = Date.now(); lastMax = Math.max(lastMax, last); if (++finals === conns && byServer && stallPort > 0) stallTimer = setTimeout(stall, lastMax + cap - Date.now()); };
  const next = () => {
    if (i === n && again > 0) { i++; setTimeout(() => { final(); s.write(reqs[0]); }, again); return; }
    if (i >= n) { if (byServer) return; if (idle > 0) setTimeout(() => s.end(), idle); else s.end(); return; }
    s.write(reqs[i % 3]); i++;
  };
  s.on(useTls ? "secureConnect" : "connect", () => { lports[c] = (s as any).localPort; next(); });
  s.on("data", d => { buf += d.toString(); const k = buf.indexOf("\r\n\r\n"); if (k >= 0) { const m = /Content-Length: (\d+)/i.exec(buf); const len = m ? +m[1] : 0; if (buf.length >= k + 4 + len) { buf = buf.slice(k + 4 + len); ok++; next(); } } });
  s.on("end", () => { ends[c] = true; if (byServer && i > n && Date.now() - last <= cap) closed++; if (byServer) console.error(`end lport=${lports[c]} ms=${Date.now() - last}`); });
  s.on("close", () => { if (++done === conns) clearTimeout(stallTimer); if (done === conns) console.log(byServer ? `ok ${ok}\nclosed ${closed}` : `ok ${ok}`); });
  s.on("error", () => {});
}
