// parkres.ts <bin> <need> <max> [K=V…]: testdata/parkres のサーバーを環境 K=V で起こし、頭を途中まで（7,000バイト）送って待つ接続を1本ずつ張って閉じ、
// 張っている間の Ledger の used の増えを見る（scripts/parkres.sh ⑥の自己点検）。待つ接続の縮めはワーカーごとの溜めに入り、そのワーカーで根の節の子が返るまで
// 台帳へ反映されない（PARKRES_FLUSH=1 のサーバーは 200 ms ごとに根の子を1本走らせる — 走ったワーカーの溜めだけが反映される）。そこで、増えが予約の
// 全体（73,728 B）より小さい回だけを「反映された回」として集め、need 回集まるか max 回張ったら止める。反映された回の増えは配置に依らず決まる
// （PARK_RES + 持ち続ける分）。張る前の台帳に別の未反映の量（8 KiB）が残っていて、張っている間に反映されることがあるので、閉じた後の差が0でない回は
// 反映された回に数えない（最初の1本は数えない — 起動の直後に多い）。
// 出力 = "flushed <反映された回の増え（カンマ区切り）> back <閉じた後の差（カンマ区切り — 全部の回）> tries <張った本数>"
import { spawn } from "node:child_process";
import net from "node:net";
const [bin, needS, maxS, ...envs] = process.argv.slice(2);
const RES = 73728;
const env = { ...process.env, ...Object.fromEntries(envs.map((e) => [e.slice(0, e.indexOf("=")), e.slice(e.indexOf("=") + 1)])) };
const p = spawn(bin, [], { env, stdio: ["ignore", "pipe", "inherit"] });
let buf = "", port = 0, last = 0, n = 0;
p.stdout.on("data", (b) => {
  buf += b;
  for (let i = buf.indexOf("\n"); i >= 0; i = buf.indexOf("\n")) {
    const l = buf.slice(0, i);
    buf = buf.slice(i + 1);
    if (l.startsWith("ready ")) port = Number(l.slice(6));
    if (l.startsWith("ledger ")) { last = Number(l.split(" ")[1]); n++; }
  }
});
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
// k 回先の ledger の行の used（反映は根の子の後なので、張った後の2行目からは反映済みの値）
const ticks = async (k: number) => { const n0 = n; for (let w = 0; n < n0 + k && w < 500; w++) await sleep(20); return last; };
for (let w = 0; !port && w < 500; w++) await sleep(20);
const head = "GET / HTTP/1.1\r\nHost: x\r\nX-Pad: " + "a".repeat(7000);
const flushed: number[] = [], back: number[] = [];
let t = 0;
for (; t <= Number(maxS) && flushed.length < Number(needS); t++) {
  const u0 = await ticks(3);
  const s = await new Promise<net.Socket | null>((res) => {
    const s = net.connect(port, "127.0.0.1");
    s.on("error", () => res(null));
    s.once("connect", () => s.write(head, () => res(s)));
  });
  if (!s) break;
  const u1 = await ticks(3);
  s.destroy();
  const u2 = await ticks(3);
  if (t === 0) continue;
  if (u1 - u0 < RES && u2 === u0) flushed.push(u1 - u0);
  back.push(u2 - u0);
}
console.log(`flushed ${flushed.join(",") || "-"} back ${back.join(",") || "-"} tries ${t - 1}`);
p.kill();
process.exit(0);
