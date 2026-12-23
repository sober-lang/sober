// 接続だけがあって要求の無いサーバーの起床の数。node idle.ts <port> <pid> <接続の数>:
// 接続を張って1回ずつ要求し、応答を受けてから2.5秒待ち（張った直後の1回の見回りが済む）、次の3秒の、全スレッドの自発的な切り替えの数を出す
import fs from "node:fs";
import net from "node:net";

const [port, pid, conns] = process.argv.slice(2).map(Number);
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
const wakes = () =>
  fs
    .readdirSync(`/proc/${pid}/task`)
    .map((t) => Number(/\nvoluntary_ctxt_switches:\s*(\d+)/.exec(fs.readFileSync(`/proc/${pid}/task/${t}/status`, "utf8"))![1]))
    .reduce((a, b) => a + b, 0);
const open = () =>
  new Promise<net.Socket>((ok, ng) => {
    const c = net.connect(port, "127.0.0.1", () => c.write("GET / HTTP/1.1\r\nHost: x\r\n\r\n"));
    c.once("data", () => ok(c));
    c.once("error", ng);
  });
const cs = await Promise.all(Array.from({ length: conns }, open));
let closed = 0;
for (const c of cs) c.on("close", () => closed++);
await sleep(2500);
const a = wakes();
await sleep(3000);
const b = wakes();
console.log(`idle conns=${cs.length} closed=${closed} wakes=${b - a}`);
process.exit(0);
