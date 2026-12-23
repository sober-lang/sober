// segvcheck の自己点検の偽のサーバー: conn と同じ口（ready <port>・/tasks・/sleep・/deep・/ok）。/deep で fatal の行を書き、接続を全部切ってから2秒後に終わる
// （fatal を書いてから終わるまでの間に生死を見ると生きて見える — conn がその間を待つ事を、時刻の揺れに依らずに見る）
import http from "node:http";
const socks = new Set();
const srv = http.createServer((req, res) => {
  if (req.url === "/tasks") return res.end("9");
  if (req.url === "/sleep") return; // 答えない（眠る接続）
  if (req.url === "/deep") {
    process.stderr.write("fatal: invalid memory access at 0x0000000000000068 (pc 0x0) fatal\n");
    for (const s of socks) s.destroy();
    srv.close();
    setTimeout(() => process.exit(139), 2000);
    return;
  }
  res.end("ok");
});
srv.on("connection", (s) => { socks.add(s); s.on("close", () => socks.delete(s)); });
srv.listen(0, "127.0.0.1", () => console.log(`ready ${srv.address().port}`));
