// mapcap.ts <port> [hold <n> | headhold <n> | flood <hold|head|send> <n>]: hold なら n 本を張って1回ずつ GET し、"held <n>" を出して標準入力が閉じるまで待つ（写像の数を数える側が読む）。
// 無ければ: 接続を1本ずつ足し（keep-alive で GET を1回）、応答の無い接続（閉じられた・2秒で応答なし）が20本出るか4,000本で止める。
// その後、応答のあった接続の全部へ同時に GET をもう1回送り、全部が 200 で答えるかを数える。出力 = "held <H> shed <S> recheck <R>"
import net from "node:net";
import tls from "node:tls";
const port = Number(process.argv[2]);
const req = "GET /t HTTP/1.1\r\nHost: x\r\n\r\n";
function ask(s: net.Socket): Promise<boolean> {
  return new Promise((res) => {
    let done = false;
    const fin = (v: boolean) => { if (!done) { done = true; clearTimeout(t); s.off("data", onData); s.off("close", onClose); res(v); } };
    const onData = (b: Buffer) => fin(b.toString().startsWith("HTTP/1.1 200"));
    const onClose = () => fin(false);
    const t = setTimeout(() => fin(false), 2000);
    s.on("data", onData); s.on("close", onClose);
    s.write(req);
  });
}
function open(): Promise<net.Socket | null> {
  return new Promise((res) => {
    const s = net.connect(port, "127.0.0.1");
    s.on("error", () => res(null));
    s.once("connect", async () => res((await ask(s)) ? s : (s.destroy(), null)));
  });
}
if (process.argv[3] === "flood") {
  // flood <hold|head|send|nap> <最大本数>: 100 msごとに2,500本ずつ張り（送り元を127.0.0.2〜9に散らす）、hold は張るだけ・head は頭を途中まで
  // （終わりの空行なしで7,000バイト）送って止める。send は GET /sleep（サーバーは応答の前に600秒眠る）の後に送り続ける（100 msごとに200本ずつ）。
  // nap は send と同じ形で GET /nap（5秒眠る）を送る。big64・big2 は GET /big/f64（64 MiB）・/big/f2（2 MiB）を送って応答を読まない（100 msごとに200本ずつ）。
  // tls64 は big64 を TLS（環境変数 MAPCAP_TLS_PORT のポート・張れるまで待つ）で・stream は GET /stream（4 KiB の送りの連続）を送って読まない。
  // h2c は HTTP/2 の前置きの後に、窓を最大に広げて（SETTINGS_INITIAL_WINDOW_SIZE・接続の WINDOW_UPDATE）GET /big/f64 を送り、最初の応答で
  // SETTINGS の ACK を返してから読むのをやめる（DATA は相手の既定の MAX_FRAME_SIZE 16 KiB ずつ）。
  // 環境変数 MAPCAP_UNTIL_MS（ミュータントの段）: 張り終えてから5秒で閉じずに、攻撃の接続が全部閉じる（サーバーが殺された）か、張り終えてからこのミリ秒数まで持ち続ける。
  // サーバーの送りの速さは並走の負荷で変わるので、溜まりが天井に届くかを時間の窓でなく状態で決める
  // 張り終えて1秒の後に、新しい正常な接続（送り元127.0.0.10）を1本張って GET / を送り、3秒の内の決着を見る
  // （ok = 200・shed = 応答の頭が200でないか、何も返さずに閉じられた・timeout = 3秒で決着なし）。
  // nap では、最後に張れた接続の5秒後（ハンドラが終わる時）から100 msごとに新しい接続で GET /ledger を送り、最初の200までのミリ秒（1秒で無ければ never）と
  // その応答の shed を見る。ほかの形では back と ledger は "-"。
  // 出力 = "live <生きている本数> lost <閉じられた・張れなかった本数> probe <ok|shed|timeout> back <ms|never|-> ledger <shed|->"
  const mode = process.argv[4], max = Number(process.argv[5]);
  let live = 0, lost = 0, opened = 0;
  const head = "GET / HTTP/1.1\r\nHost: x\r\nX-Pad: " + "a".repeat(7000);
  const junk = Buffer.alloc(65536, 97);
  const pumps = mode === "send" || mode === "nap";
  const big = mode === "big64" || mode === "h2c" ? "f64" : mode === "big2" ? "f2" : mode === "tls64" ? "f64" : "";
  const tport = Number(process.env.MAPCAP_TLS_PORT ?? 0);
  if (mode === "tls64") {
    // TLS の待ち受けは平文の後に立つ: 張れるまで 100 ms ごとに試し直す（5秒まで）
    for (let i = 0; i < 50; i++) {
      const ok = await new Promise<boolean>((r) => {
        const c = tls.connect({ port: tport, host: "127.0.0.1", rejectUnauthorized: false }, () => { c.destroy(); r(true); });
        c.on("error", () => r(false));
      });
      if (ok) break;
      await new Promise((r) => setTimeout(r, 100));
    }
  }
  const frame = (type: number, flags: number, sid: number, p: Buffer) => {
    const h = Buffer.alloc(9);
    h.writeUIntBE(p.length, 0, 3); h[3] = type; h[4] = flags; h.writeUInt32BE(sid, 5);
    return Buffer.concat([h, p]);
  };
  const u32 = (v: number) => { const b = Buffer.alloc(4); b.writeUInt32BE(v); return b; };
  const h2req = Buffer.concat([
    Buffer.from("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n"),
    frame(4, 0, 0, Buffer.concat([Buffer.from([0, 4]), u32(0x7fffffff)])),
    frame(8, 0, 0, u32(0x7fffffff - 65535)),
    // :method GET・:scheme http・:path /big/f64（名前の索引4の名前つきの直値）・:authority x（索引1）
    frame(1, 5, 1, Buffer.concat([Buffer.from([0x82, 0x86, 0x04, 8]), Buffer.from("/big/f64"), Buffer.from([0x01, 1]), Buffer.from("x")])),
  ]);
  // 台帳を読む接続を攻撃の前に張り、数えを書き続ける応答（GET /watch）を始めておく。攻撃の間は天井が埋まり、新しい接続は断られる。
  // 張っただけで何も頼んでいない接続は、入場の空きを待つ接続やストリームがあると、枠を取り戻すためにサーバーが切る。処理中の要求を持つ接続は切られない
  let heldLine = "", onHeld: (() => void) | null = null;
  const hc = await new Promise<net.Socket | null>((r) => {
    const c = net.connect({ port, host: "127.0.0.1", localAddress: "127.0.0.12" });
    let buf = "";
    c.once("connect", () => c.write("GET /watch HTTP/1.1\r\nHost: x\r\n\r\n"));
    c.on("data", (b) => {
      buf += b;
      const ls = [...buf.matchAll(/(?:^|\n)(\d+\/\d+)\n/g)];
      if (ls.length === 0) return;
      heldLine = ls[ls.length - 1][1];
      buf = buf.slice(-32);
      r(c); onHeld?.();
    });
    c.on("error", () => r(null));
    c.on("close", () => r(null));
  });
  // 頼んだ後に届いた最初の行（サーバーが読んだ値）。8秒はハングの保険
  const askHeld = () => new Promise<string>((res) => {
    if (!hc || hc.destroyed) { res("-"); return; }
    const t = setTimeout(() => { onHeld = null; res("-"); }, 8000);
    onHeld = () => { clearTimeout(t); onHeld = null; res(heldLine); };
  });
  // 送り続ける段の1接続の送る量の上限: 全部の接続で 1.5 GiB。書けるだけ書くと、クライアントの送信バッファ（1接続で最大 tcp_wmem の上限 = 4 MiB）が
  // 機械全体のTCPのメモリの上限を使い切り、並走のゲートの接続の受信データをカーネルが捨てる。8,000本でも1接続 196 KiB で、サーバーの受信の上界（136 KiB）を越える
  const pumpMax = Math.floor((1536 * 1048576) / max);
  const per = pumps || big || mode === "stream" ? 200 : 2500;
  let lastUp = 0;
  const one = () => {
    const la = "127.0.0." + (2 + (opened++ % 8));
    const s: net.Socket = mode === "tls64"
      ? tls.connect({ port: tport, host: "127.0.0.1", localAddress: la, rejectUnauthorized: false })
      : net.connect({ port, host: "127.0.0.1", localAddress: la });
    let up = false;
    s.on(mode === "tls64" ? "secureConnect" : "connect", () => {
      up = true; live++; lastUp = Date.now();
      if (mode === "head") s.write(head);
      if (mode === "h2c") {
        s.write(h2req);
        s.once("data", () => { s.write(frame(4, 1, 0, Buffer.alloc(0))); s.pause(); });
      } else if (mode === "stream") {
        s.write("GET /stream HTTP/1.1\r\nHost: x\r\n\r\n"); s.pause();
      } else if (big) { s.write(`GET /big/${big} HTTP/1.1\r\nHost: x\r\n\r\n`); s.pause(); }
      if (pumps) {
        s.write(`GET /${mode === "nap" ? "nap" : "sleep"} HTTP/1.1\r\nHost: x\r\n\r\n`);
        let left = pumpMax;
        const pump = () => { while (left > 0 && s.writable) { left -= junk.length; if (!s.write(junk)) break; } };
        s.on("drain", pump); pump();
      }
    });
    s.on("error", () => {});
    s.on("close", () => { if (up) live--; lost++; });
  };
  await new Promise<void>((r) => {
    const t = setInterval(() => {
      for (let i = 0; i < per && opened < max; i++) one();
      if (opened >= max) { clearInterval(t); r(); }
    }, 100);
  });
  // 新しい接続を1本張って path を GET し、ms の内の決着を返す（ok は応答の本文つき）
  const fresh = (path: string, src: string, ms: number) => new Promise<{ v: string; body: string }>((res) => {
    const c = net.connect({ port, host: "127.0.0.1", localAddress: src });
    let buf = "", done = false;
    const fin = (v: string) => { if (!done) { done = true; clearTimeout(t); c.destroy(); res({ v, body: buf.slice(buf.indexOf("\r\n\r\n") + 4) }); } };
    const t = setTimeout(() => fin("timeout"), ms);
    c.on("connect", () => c.write(`GET ${path} HTTP/1.1\r\nHost: x\r\n\r\n`));
    c.on("data", (b) => {
      buf += b;
      if (!buf.startsWith("HTTP/1.1 200")) { if (buf.includes("\r\n")) fin("shed"); return; }
      const h = buf.indexOf("\r\n\r\n"), m = /content-length: *(\d+)/i.exec(buf);
      if (h >= 0 && m && buf.length >= h + 4 + Number(m[1])) fin("ok");
    });
    c.on("close", () => fin("shed"));
    c.on("error", () => fin("shed"));
  });
  const tOpen = Date.now(), tEnd = tOpen + 5000;
  await new Promise((r) => setTimeout(r, 1000));
  // 攻撃の間の新しい接続は、入場か断りで決着する（待たせ続けない）。決着までの時間は負荷で延びるので、30秒はハングの保険だけ
  // （待つ受け入れ〔ミュータント230〕では、攻撃の接続が残る間は決着しない）
  const probe = (await fresh("/", "127.0.0.10", 30000)).v;
  // 攻撃の途中の台帳の rcvHeld/sndHeld（攻撃の前に張った接続で読み、2行目に出す — 呼び手が分けて読む）
  const held = await askHeld();
  hc?.destroy();
  let back = "-", ledger = "-";
  if (mode === "nap") {
    // ハンドラ（5秒眠る）が終わった後、新しい GET /ledger が 200 になる（back = ハンドラの終わりの見込みからの ms）。
    // 戻るまでの時間は負荷で延びるので窓では決めず、30秒まで読み直す（戻らない形を捕まえる）
    const t0 = lastUp + 5000;
    await new Promise((r) => setTimeout(r, Math.max(0, t0 - Date.now())));
    back = "never";
    while (back === "never" && Date.now() - t0 < 30000) {
      const r = await fresh("/ledger", "127.0.0.11", 5000);
      if (r.v === "ok") { back = String(Date.now() - t0); ledger = r.body.replace(/^shed=/, ""); }
      else await new Promise((r) => setTimeout(r, 100));
    }
  } else {
    await new Promise((r) => setTimeout(r, Math.max(0, tEnd - Date.now())));
    const until = Number(process.env.MAPCAP_UNTIL_MS || 0);
    // サーバーが殺されても、攻撃の接続の数え（live）はすぐには0にならない（12-19 の実測: 殺された回も live 400 のまま60秒を待ち切っていた）。
    // 1秒ごとに新しい接続を試し、断られたら（ECONNREFUSED — 待ち受けが無い = サーバーが居ない）待つのをやめる。判定は呼び手が memory.events で決める
    const gone = () => new Promise<boolean>((r) => { const c = net.connect(port, "127.0.0.1"); c.on("connect", () => { c.destroy(); r(false); }); c.on("error", (e: any) => r(e.code === "ECONNREFUSED")); });
    for (let k = 1; until > 0 && live > 0 && Date.now() < tOpen + until; k++) {
      await new Promise((r) => setTimeout(r, 100));
      if (k % 10 === 0 && (await gone())) break;
    }
  }
  console.log(`live ${live} lost ${lost} probe ${probe} back ${back} ledger ${ledger}`);
  console.log(`held ${held}`);
  process.exit(0);
}
if (process.argv[3] === "headhold") {
  // headhold <n>: n 本を張り、頭を途中まで（終わりの空行なしで7,000バイト）送って止め、"held <張れた本数>" を出して標準入力が閉じるまで待つ
  const n = Number(process.argv[4]);
  const head = "GET / HTTP/1.1\r\nHost: x\r\nX-Pad: " + "a".repeat(7000);
  const one = () => new Promise<net.Socket | null>((res) => {
    const s = net.connect(port, "127.0.0.1");
    s.on("error", () => res(null));
    s.once("connect", () => s.write(head, () => res(s)));
  });
  const hs: (net.Socket | null)[] = [];
  for (let i = 0; i < n; i += 100) hs.push(...(await Promise.all(Array.from({ length: Math.min(100, n - i) }, () => one()))));
  console.log(`held ${hs.filter((x) => x).length}`);
  process.stdin.resume();
  await new Promise((r) => process.stdin.once("end", r));
  process.exit(0);
}
if (process.argv[3] === "hold") {
  const n = Number(process.argv[4]);
  const hs: (net.Socket | null)[] = [];
  for (let i = 0; i < n; i += 100) hs.push(...(await Promise.all(Array.from({ length: Math.min(100, n - i) }, () => open()))));
  console.log(`held ${hs.filter((x) => x).length}`);
  process.stdin.resume();
  await new Promise((r) => process.stdin.once("end", r));
  process.exit(0);
}
const held: net.Socket[] = [];
let shed = 0;
for (let i = 0; i < 4000 && shed < 20; i++) {
  const s = await open();
  if (s) held.push(s); else shed++;
}
const ok = (await Promise.all(held.map((s) => ask(s)))).filter((v) => v).length;
console.log(`held ${held.length} shed ${shed} recheck ${ok}`);
for (const s of held) s.destroy();
process.exit(0);
