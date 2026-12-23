// reqinst の道具（scripts/reqinst.sh が呼ぶ）。
//   node scripts/reqinst.ts cli <port> <バッチの数> <題材> [<バッチの大きさ> [<サーバーのpid>]]   1接続で題材のリクエストを16本（既定）ずつバッチで送り、バッチのレスポンスを受けてから次のバッチ（pipelined -p 16の形・1ならkeep-aliveのリクエスト1本ずつ）
//   node scripts/reqinst.ts acct <cg少> <cg多> <バッチの差> [<番地の表> [<起きる回数>]]  callgrind（--dump-instr=yes）2本の差から「命令/リクエスト 熱い 64 B 行の数」を1行で
//     番地の表（--emit=syms）があれば、CLOCKED の関数（要求でなく時間の経過で走る）の命令を数えない
//     <起きる回数> = 要求1本でサーバーが眠りから起きる回数。あれば、それを越えて起きた分（タイマー）の費用 WAKE を差し引く
// 題材 = 下のSUBJの鍵（asyncdbだけは別のサーバ〔bench/asyncdb〕と代役のPG〔bench/pgstub〕を相手に測る — scripts/reqinst.sh）。足すときはSUBJにリクエストを1本・bench/ratchet.txtに `srv/<鍵> ireq` と `srv/<鍵> hot64` の2行（bench/httparena/README.mdのreqinstの節）
import * as net from "node:net";
import * as tls from "node:tls";
import { readdirSync, readFileSync } from "node:fs";

const SUBJ: Record<string, string> = {
  // ヘッダ1行の最小のリクエスト（HttpArenaのpipelinedの種目の形）
  pipeline: "GET /pipeline HTTP/1.1\r\nHost: localhost\r\n\r\n",
  // ヘッダ8行のリクエスト（ブラウザの頭の形）— 頭の行ごとの費用はこちらでしか見えない
  hdr: "GET /baseline11?a=1&b=2 HTTP/1.1\r\nHost: localhost:8080\r\nUser-Agent: Mozilla/5.0 (X11; Linux x86_64; rv:128.0) Gecko/20100101 Firefox/128.0\r\n" +
    "Accept: text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8\r\nAccept-Language: en-US,en;q=0.5\r\nAccept-Encoding: identity\r\n" +
    "Connection: keep-alive\r\nCache-Control: no-cache\r\nPragma: no-cache\r\n\r\n",
  // async-db の 20 行（std/pg のプールから準備済みの文で読み、行を JSON に — 相手は代役の PG）
  asyncdb: "GET /async-db?min=10&max=50&limit=20 HTTP/1.1\r\nHost: localhost\r\n\r\n",
  // json の 10 件（方針〔Route.cache〕のある行で、本文が約 1.9 KB。応答の本文のコピーが1回増えると、本文のバイト数だけ命令が増える）
  json: "GET /json/10?m=8 HTTP/1.1\r\nHost: localhost:8080\r\n\r\n",
  // json-comp の 40 件（gzipの符号器 — サーバは DATASET_PATH の表を読む）。scripts/profgen.sh の題材（bench/ratchet.txt には行が無いので reqinst.sh は回さない）
  jsoncomp: "GET /json/40?m=8 HTTP/1.1\r\nHost: localhost:8080\r\nAccept-Encoding: gzip, br\r\n\r\n",
  // HttpArena の baseline の3本（GET・本文 2 B の Content-Length と chunked の POST）。scripts/profgen.sh の題材（keep-alive で1本ずつ送る — bench/ratchet.txt には行が無いので reqinst.sh は回さない）
  bget: "GET /baseline11?a=13&b=42 HTTP/1.1\r\nHost: localhost:8080\r\n\r\n",
  bpost: "POST /baseline11?a=13&b=42 HTTP/1.1\r\nHost: localhost:8080\r\nContent-Length: 2\r\n\r\n20",
  bchunk: "POST /baseline11?a=13&b=42 HTTP/1.1\r\nHost: localhost:8080\r\nTransfer-Encoding: chunked\r\n\r\n2\r\n20\r\n0\r\n\r\n",
  // 本文 10,240 B を TLS の port へ（8gbit の受けの形）。要求は1本ずつ送り、サーバーが受け口を空にして眠ってから次を送る（idle）: 16本を続けて送ると、
  // サーバーが読んだ時点で届いている量が負荷で変わり、受けの切れ目の数（持ち越しの写しと頭の読み直し）で命令数が動く。応答は /parse の "ok" だけ:
  // 10 KB を送る応答（/echo）は、送りの部分書き込みの回数が並走の負荷で変わって命令数が揺れる（report-bld-207・208）。封じる計算は reqinst.sh の段 seal が見る。
  // tls* の題材は TLS で繋ぐ（reqinst.sh が証明書を渡して tls-ready の port を読む）
  tlsrecv: "POST /parse HTTP/1.1\r\nHost: localhost:8081\r\nContent-Type: application/octet-stream\r\nContent-Length: 10240\r\n\r\n" + "echo-body:".repeat(1024),
  // 同じ要求を CUT のバイトで2つの record に分け、サーバーが前の分を読んで眠ってから残りを送る: 受けの途中で切れた要求の経路（持ち越し・頭の読み直し）を、切れ目を固定して測る
  tlscut: "POST /parse HTTP/1.1\r\nHost: localhost:8081\r\nContent-Type: application/octet-stream\r\nContent-Length: 10240\r\n\r\n" + "echo-body:".repeat(1024),
  // HTTP/2 の題材（h2*）: /json の 10 件を 16 ストリームずつ。フレームの列は h2batch が作り、ここの値は要求のパス。h2c = prior knowledge（HttpArena の json-h2c の形）・
  // h2t = TLS の上（ALPN で h2）。束はサーバーが眠ってから送る（idle）: 応答を受けてすぐ送ると、サーバーが眠る前に次の束が届く回があり、眠る回数で命令数が動く
  h2cjson: "/json/10?m=8",
  h2tjson: "/json/10?m=8",
};
const BATCH = 16;
const CUT = 5000;
// 検証用: TLS の題材の要求ごとに足す待ち（ミリ秒）。混んで計測が延びた回を作り、値が動かないことを見る
const SLOW = +(process.env.REQINST_SLOW ?? 0);

// サーバーが、この接続に届いた分を全部読んで（受け口の列が空）、全部のスレッドが眠るまで待つ
async function idle(port: number, mine: number, pid: number): Promise<void> {
  const hex = (n: number) => n.toString(16).toUpperCase().padStart(4, "0");
  const key = ` 0100007F:${hex(port)} 0100007F:${hex(mine)} `;
  for (let i = 0; i < 100000; i++) {
    // スレッドの状態を先に見る: /proc/net/tcp は、ほかのゲートが接続を何万本も張っている間は読むのが遅い
    if (readdirSync(`/proc/${pid}/task`).every((t) => readFileSync(`/proc/${pid}/task/${t}/stat`, "latin1").split(") ")[1][0] === "S")) {
      const l = readFileSync("/proc/net/tcp", "latin1").split("\n").find((x) => x.includes(key));
      if (l !== undefined && l.trim().split(/\s+/)[4].endsWith(":00000000")) return;
    }
    await new Promise((r) => setImmediate(r));
  }
  console.error("reqinst: サーバーが眠らない（受け口の列が空にならないか、スレッドが動き続けている）");
  process.exit(1);
}

// HTTP/2 の1束: 新しいストリームの HEADERS を bsz 本。1本目の要求だけ :path と :authority を動的表に入れ、後は全部のヘッダを索引で送る（h2load と同じ形）。
// 前の束で受けた DATA のバイト数を、接続の WINDOW_UPDATE で束の頭に返す（束ごとに1フレーム）
function h2batch(path: string, sid: number, bsz: number, credit: number): Buffer {
  const fr = (type: number, flags: number, id: number, body: Buffer) => {
    const h = Buffer.alloc(9);
    h.writeUIntBE(body.length, 0, 3); h[3] = type; h[4] = flags; h.writeUInt32BE(id, 5);
    return Buffer.concat([h, body]);
  };
  const lit = (idx: number, v: string) => Buffer.concat([Buffer.from([0x40 | idx, v.length]), Buffer.from(v, "latin1")]);
  const out: Buffer[] = [];
  // 接続の始め: 前置き・SETTINGS（ストリームの窓 1 MiB）
  if (sid === 1) out.push(Buffer.from("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n", "latin1"), fr(4, 0, 0, Buffer.from([0, 4, 0, 16, 0, 0])));
  if (credit > 0) { const w = Buffer.alloc(4); w.writeUInt32BE(credit, 0); out.push(fr(8, 0, 0, w)); }
  for (let i = 0; i < bsz; i++) {
    const id = sid + 2 * i;
    const block = id === 1 ? Buffer.concat([Buffer.from([0x82, 0x86]), lit(4, path), lit(1, "localhost:8082")]) : Buffer.from([0x82, 0x86, 0xbf, 0xbe]);
    out.push(fr(1, 5, id, block)); // END_STREAM | END_HEADERS
  }
  return Buffer.concat(out);
}

function h2cli(port: number, batches: number, path: string, bsz: number, pid: number, isTls: boolean): void {
  const s = isTls ? tls.connect({ port, host: "127.0.0.1", rejectUnauthorized: false, ALPNProtocols: ["h2"] }) : net.connect(port, "127.0.0.1");
  let left = batches, got = 0, sid = 1, credit = 0, buf = Buffer.alloc(0);
  const send = async () => { await idle(port, s.localPort!, pid); s.write(h2batch(path, sid, bsz, credit)); sid += 2 * bsz; credit = 0; };
  const die = (m: string) => { console.error(`reqinst: ${m}`); process.exit(1); };
  s.on(isTls ? "secureConnect" : "connect", () => void setTimeout(() => void send(), 50));
  s.on("data", (d: Buffer) => {
    buf = Buffer.concat([buf, d]);
    while (buf.length >= 9) {
      const len = buf.readUIntBE(0, 3), type = buf[3], flags = buf[4];
      if (buf.length < 9 + len) break;
      const body = buf.subarray(9, 9 + len);
      buf = buf.subarray(9 + len);
      if (type === 1) {
        // 接続の最初の応答だけ、動的表の大きさの更新（001xxxxx）が前に付く
        let i = 0;
        if ((body[0] & 0xe0) === 0x20) { i = 1; if ((body[0] & 0x1f) === 0x1f) while ((body[i++] & 0x80) !== 0); }
        if (body[i] !== 0x88) die("200 でない応答（HEADERS の始めが :status 200 の索引でない）");
      }
      if (type === 3 || type === 7) die(`サーバーが ${type === 3 ? "RST_STREAM" : "GOAWAY"} を送った`);
      if (type === 4 && (flags & 1) === 0) s.write(Buffer.from([0, 0, 0, 4, 1, 0, 0, 0, 0]));
      if (type === 0) credit += len;
      if (type <= 1 && (flags & 1) !== 0 && ++got === bsz) {
        got = 0;
        if (--left === 0) { s.end(); return; }
        void send();
      }
    }
  });
  s.on("close", () => { if (left !== 0) console.error(`reqinst: 残り ${left} 束で切れた`); process.exit(left === 0 ? 0 : 1); });
  s.on("error", (e) => { console.error(e); process.exit(2); });
}

function cli(port: number, batches: number, subj: string, bsz: number, pid: number): void {
  const one = SUBJ[subj];
  if (one === undefined) { console.error(`reqinst: 題材 ${subj} が無い（${Object.keys(SUBJ).join(" ")}）`); process.exit(2); }
  if (subj.startsWith("h2")) { h2cli(port, batches, one, bsz, pid, subj.startsWith("h2t")); return; }
  const batch = one.repeat(bsz);
  const isTls = subj.startsWith("tls");
  const s = isTls ? tls.connect({ port, host: "127.0.0.1", rejectUnauthorized: false }) : net.connect(port, "127.0.0.1");
  // tls* は要求を1本ずつ（本数は束の形と同じ）
  if (isTls) { batches *= bsz; bsz = 1; }
  const send = async () => {
    if (!isTls) { s.write(batch); return; }
    if (SLOW > 0) await new Promise((r) => setTimeout(r, SLOW));
    await idle(port, s.localPort!, pid);
    if (subj !== "tlscut") { s.write(one); return; }
    s.write(one.slice(0, CUT));
    await new Promise((r) => setImmediate(r));
    await idle(port, s.localPort!, pid);
    s.write(one.slice(CUT));
  };
  let left = batches, got = 0, buf = "";
  // TLS の最初の要求は、客の Finished が出てサーバーがそれを読み終えてから送る。secureConnect の時点では Finished がまだ出ていないことがあり、
  // 一緒に届いた回だけ、サーバーが handshake の残りを写して持ち越しの席を確保する（1回で約30万命令）
  s.on(isTls ? "secureConnect" : "connect", () => (isTls ? void setTimeout(() => void send(), 50) : void send()));
  s.on("data", (d) => {
    buf += d.toString("latin1");
    let i;
    while ((i = buf.indexOf("\r\n\r\n")) >= 0) {
      const head = buf.slice(0, i);
      if (!/^HTTP\/1\.1 200 /.test(head)) { console.error(`reqinst: 200 でない応答: ${head.split("\r\n")[0]}`); process.exit(1); }
      const m = /content-length:\s*(\d+)/i.exec(head);
      const cl = m ? +m[1] : 0;
      if (buf.length < i + 4 + cl) break;
      buf = buf.slice(i + 4 + cl);
      got++;
      if (got === bsz) { got = 0; left--; if (left === 0) { s.end(); return; } void send(); }
    }
  });
  s.on("close", () => { if (left !== 0) console.error(`reqinst: 残り ${left} 束で切れた`); process.exit(left === 0 ? 0 : 1); });
  s.on("error", (e) => { console.error(e); process.exit(2); });
}

// callgrind の番地ごとの自己の命令数（.pair/tools/cgacct.ts の parse と同じ読み方 — calls= の次の行は呼び先の包括の費用なので数えない）
function selfCost(path: string): Map<number, number> {
  const self = new Map<number, number>();
  let last = 0, skipNext = false;
  const pos = (t: string): number => {
    if (t === "*") return last;
    const sign = t[0] === "+" ? 1 : t[0] === "-" ? -1 : 0;
    const u = sign === 0 ? t : t.slice(1);
    const v = parseInt(u, u.startsWith("0x") ? 16 : 10);
    return sign === 0 ? v : last + sign * v;
  };
  for (const line of readFileSync(path, "utf8").split("\n")) {
    const c0 = line[0];
    if (c0 === "0" || c0 === "+" || c0 === "-" || c0 === "*") {
      const f = line.split(" ");
      last = pos(f[0]);
      if (skipNext) { skipNext = false; continue; }
      self.set(last, (self.get(last) ?? 0) + Number(f[f.length - 1]));
    } else if (line.startsWith("calls=")) skipNext = true;
  }
  return self;
}

// 要求でなく時間の経過で走る関数: 期限の走査のタイマー（約0.27秒ごと）。並走の負荷で計測が延びると、延びた秒数に比例して命令が足される
const CLOCKED = "@rt.rdl_tick";
// タイマーでサーバーが1回余分に起きる費用（CLOCKED の自己の分を除く。epoll_wait から戻り、待ちへ戻るまで）。計測を約215秒に延ばした回（REQINST_SLOW）と
// ふつうの回の差を、余分に起きた回数で割った値（2026-12-22・4回で 771〜781）。余分に起きるのはふつう3〜30回なので、この値が2割ずれても要求あたり1〜2命令
const WAKE = 775;
// 起動から最初の要求までに起きる回数は、起動ごとに 4〜7 回の間で動く（12回の記録・2026-12-23）。余分に起きるタイマーが無いサーバーでは、束の少ない回の方が
// 起動で多く起きると、余分が負になる。その時も同じ単価で補正する（負なら足す）。要求ごとに起きる回数が変わる退行は要求の数の単位で動くので、この幅では隠れない
const START_WAKES = 8;

const entry = (syms: [number, string][], name: string, path: string): [number, number] => {
  const i = syms.findIndex((x) => x[1] === name);
  if (i < 0) { console.error(`reqinst: 番地の表に ${name} が無い（${path}）。名前が変わったなら scripts/reqinst.ts を直す`); process.exit(1); }
  return [syms[i][0], syms[i + 1]?.[0] ?? Infinity];
};

// CLOCKED の命令を外す。返り値 = サーバーが眠りから起きた回数（rt.ep_poll の入口の命令の実行回数）
function dropClocked(self: Map<number, number>, path: string): number {
  const s = readFileSync(path, "utf8").trim().split("\n").map((l) => l.split(" ")).map(([a, n]) => [parseInt(a, 16), n] as [number, string]).sort((x, y) => x[0] - y[0]);
  const [lo, hi] = entry(s, CLOCKED, path), [poll] = entry(s, "@rt.ep_poll", path);
  for (const ad of [...self.keys()]) if (ad >= lo && ad < hi) self.delete(ad);
  return self.get(poll) ?? 0;
}

function acct(a: string, b: string, k: number, syms?: string, wakes?: number): void {
  const sa = selfCost(a), sb = selfCost(b);
  const na = syms !== undefined ? dropClocked(sa, syms) : 0, nb = syms !== undefined ? dropClocked(sb, syms) : 0;
  const n = k * BATCH;
  let ta = 0, tb = 0;
  for (const v of sa.values()) ta += v;
  for (const v of sb.values()) tb += v;
  if (wakes !== undefined) {
    const extra = nb - na - wakes * n;
    // 余分が要求の数の半分を越えるのは、要求で起きる回数が変わった形（差し引くと退行を隠す）
    if (!(extra >= -START_WAKES && extra <= n / 2)) { console.error(`reqinst: 起きた回数 ${nb - na} が、要求 ${n} × ${wakes} と合わない（要求で起きる回数が変わった）`); process.exit(1); }
    tb -= WAKE * extra;
    console.error(`reqinst: タイマーで余分に起きた ${extra} 回の分（要求あたり ${((WAKE * extra) / n).toFixed(1)} 命令）を差し引いた`);
  }
  // 熱い64 B行 = リクエストあたり0.45回以上実行された命令を含む行。回数は16本のバッチの刻み（1/16）で並ぶので、境目を刻みの間に置く
  // （0.5ちょうど〔バッチの半分のリクエストで通る行〕を境目にすると、計測の揺れで0.495 / 0.500を往復して数が出入りする）
  const hot = new Set<number>();
  for (const [ad, v] of sb) if ((v - (sa.get(ad) ?? 0)) / n >= 0.45) hot.add(Math.floor(ad / 64));
  const ireq = (tb - ta) / n;
  if (!Number.isFinite(ireq)) { console.error(`reqinst: 命令/リクエストを計算できない（${ireq}）`); process.exit(1); }
  console.log(`ireq ${ireq.toFixed(1)} hot64 ${hot.size}`);
}

const [mode, ...rest] = process.argv.slice(2);
if (mode === "cli") cli(+rest[0], +rest[1], rest[2], rest[3] === undefined ? BATCH : +rest[3], +(rest[4] ?? 0));
else if (mode === "acct") acct(rest[0], rest[1], +rest[2], rest[3], rest[4] === undefined ? undefined : +rest[4]);
else { console.error("reqinst.ts cli <port> <束> <題材> | acct <cg少> <cg多> <束の差> [<番地の表>]"); process.exit(2); }
