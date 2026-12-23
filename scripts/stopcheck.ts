// stopcheckの本体（scripts/stopcheck.shから — 引数 = testdata/stopcheck/server.soberの実行ファイル・証明書・鍵）: Serveの止め方と停止のリクエスト
// （language.md 27節「停止のリクエスト」・28節「Serveの止め方」）を、段階ごとに外から見る。ringとepollの経路・ワーカー1と4で同じことを確かめる。
// 時間の境目は、最大の待ち（既定8秒）と比べられる粗さ（秒）でだけ見る
import { spawn, type ChildProcess } from "node:child_process";
import { readdirSync, readFileSync, readlinkSync } from "node:fs";
import { connect, type Socket } from "node:net";
import * as http2 from "node:http2";
import * as tls from "node:tls";

const [bin, cert, key, only] = process.argv.slice(2);
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
let n = 0;
let fail = 0;
function ok(name: string, good: boolean, detail: unknown) {
    n++;
    if (!good) {
        fail++;
        console.log(`FAIL: ${name}: ${typeof detail === "string" ? detail : JSON.stringify(detail)}`);
    }
}

type Exit = { code: number | null; signal: string | null; ms: number };
// 起こしたサーバー全部。段が例外で抜けても、検査が終わる時（シグナルで止められた時も）に残りを SIGKILL で止める。
// 止めないと、要求を待つサーバー（cond の形など）が孤児になって残る
const live = new Set<ChildProcess>();
function killAll() {
    for (const p of live) {
        try {
            p.kill("SIGKILL");
        } catch {}
    }
}
process.on("exit", killAll);
for (const sig of ["SIGTERM", "SIGINT", "SIGHUP"] as const) process.on(sig, () => { killAll(); process.exit(1); });
class Server {
    out = "";
    ports: number[] = [];
    p: ChildProcess;
    exit: Promise<Exit>;
    t0 = 0;
    pid1: boolean;
    constructor(args: string[], env: Record<string, string>, pid1 = false, exe = bin) {
        this.pid1 = pid1;
        const e = { ...process.env, ...env };
        this.p = pid1 ? spawn("unshare", ["-rpf", "--kill-child", exe, ...args], { env: e }) : spawn(exe, args, { env: e });
        this.p.stdout!.on("data", (d) => (this.out += d));
        this.p.stderr!.on("data", (d) => (this.out += d));
        live.add(this.p);
        this.exit = new Promise((r) => this.p.on("close", (code, signal) => { live.delete(this.p); r({ code, signal, ms: Date.now() - this.t0 }); }));
    }
    async up(k = 1) {
        for (let i = 0; i < 1000; i++) {
            this.ports = [...this.out.matchAll(/^port (\d+)$/gm)].map((m) => Number(m[1]));
            if (this.ports.length >= k) break;
            await sleep(10);
        }
        // listenの行の後、Serveかos.Terminatedの待ちに入るまで
        await sleep(200);
        return this;
    }
    // シグナルを送る先（pid1 = unshareの子）
    pid(): number {
        return this.pid1 ? Number(readFileSync(`/proc/${this.p.pid}/task/${this.p.pid}/children`, "utf8").trim().split(" ")[0]) : this.p.pid!;
    }
    kill(sig: NodeJS.Signals = "SIGTERM") {
        if (this.t0 === 0) this.t0 = Date.now();
        try {
            process.kill(this.pid(), sig);
        } catch (e) {
            // 止める前に終わっていた: 何を出して終わったかを残す
            throw new Error(`${e} — the server had already ended: code ${this.p.exitCode} signal ${this.p.signalCode}, output [${this.out.slice(-300)}]`);
        }
    }
    async end(cap = 15000): Promise<Exit | string> {
        const r = await Promise.race([this.exit, sleep(cap).then(() => "timeout")]);
        if (r === "timeout") this.p.kill("SIGKILL");
        return r as Exit | string;
    }
}

// tls.Serveは使うportを返さないので、こちらで選ぶ。OSが外向きの接続に割り当てたportと重なると待ち受けに失敗する（EADDRINUSE = 98）ので、その時だけ選び直す
async function tlsUp(mode: string, drain: string, env: Record<string, string>): Promise<[Server, number]> {
    for (let i = 0; ; i++) {
        const port = 20000 + Math.floor(Math.random() * 12000);
        const s = await new Server([mode, drain, cert, key, String(port)], env).up();
        if (i >= 9 || !s.out.includes("returned other 98")) return [s, port];
        await s.end();
    }
}

// 接続1本: 届いたバイト列と、閉じ方（fin・rst）を覚える
class Conn {
    got = "";
    closed = "";
    s: Socket;
    done: Promise<void>;
    constructor(port: number, s?: Socket) {
        this.s = s ?? connect(port, "127.0.0.1");
        this.s.on("data", (d) => (this.got += d.toString("latin1")));
        this.s.on("end", () => (this.closed ||= "fin"));
        this.s.on("error", () => (this.closed ||= "rst"));
        this.done = new Promise((r) => this.s.on("close", () => r()));
    }
    get(path: string, more = "") {
        this.s.write(`GET ${path} HTTP/1.1\r\nHost: x\r\n${more}\r\n`);
    }
    async until(s: string) {
        for (let i = 0; i < 500 && !this.got.endsWith(s); i++) await sleep(10);
    }
    async ends(ms = 12000): Promise<string> {
        await Promise.race([this.done, sleep(ms)]);
        return this.closed;
    }
}
const refused = (port: number) =>
    new Promise<boolean>((r) => {
        const s = connect(port, "127.0.0.1");
        s.on("connect", () => (s.destroy(), r(false)));
        s.on("error", () => r(true));
    });
const bySig = (x: Exit | string, sig: string) => typeof x !== "string" && x.signal === sig;

// サーバーの接続の受け付けの累計（/admits — この問い合わせの接続も数える）。問い合わせの接続は応答を読んだら閉じる
function admits(port: number): Promise<number> {
    return new Promise((res, rej) => {
        let got = "";
        const c = connect(port, "127.0.0.1", () => c.write("GET /admits HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"));
        c.on("data", (d) => (got += d.toString("latin1")));
        c.on("error", rej);
        c.on("close", () => res(Number(got.slice(got.indexOf("\r\n\r\n") + 4))));
    });
}

// a0（問い合わせ1回目の値）の後に繋いだ k 本の接続が受け付けられるまで待つ。問い合わせは1回ごとに自分の分だけ累計を増やすので、それを引いて数える
async function accepted(port: number, a0: number, k: number) {
    for (let i = 1; ; i++) {
        if ((await admits(port)) - a0 - i >= k) return;
        if (i > 3000) throw new Error("the connections were not accepted");
        await sleep(5);
    }
}

// http.server.Serve を通らない段（Serve の無い形・生のTCP・別の実行ファイル）
const noServe = new Set(["raw", "sleep", "wait", "log"]);
async function variant(tag: string, env: Record<string, string>) {
    const T = (name: string, f: () => Promise<void>) => ((only && name !== only) || (env.STOPCHECK_SERVE && noServe.has(name)) ? Promise.resolve() : f().catch((e) => ok(`${tag} ${name}`, false, String(e))));
    await T("idle", async () => {
        // 要求を待つだけの接続（何も送っていない・1回答えた後）はFINで閉じ、プロセスはすぐシグナルで死ぬ
        const s = await new Server(["plain", "-1"], env).up();
        // a と b が受け付けられ、b の応答が届いてから止める（受け付けの前の接続はカーネルが RST で閉じる — cond の段の注記）
        const a0 = await admits(s.ports[0]);
        const a = new Conn(s.ports[0]);
        const b = new Conn(s.ports[0]);
        b.get("/fast");
        await accepted(s.ports[0], a0, 2);
        await b.until("fast");
        s.kill();
        const r = await s.end();
        ok(`${tag} idle: exit`, bySig(r, "SIGTERM") && (r as Exit).ms < 3000, r);
        ok(`${tag} idle: fin`, (await a.ends()) === "fin" && (await b.ends()) === "fin" && b.got.includes("200 OK") && !b.got.includes("Connection: close"), [a.closed, b.closed, b.got]);
    });
    await T("slow", async () => {
        // 処理中の要求は最後まで答え、Connection: close を付けて閉じる。止め始めた後の接続は断る
        const s = await new Server(["plain", "-1"], env).up();
        const a = new Conn(s.ports[0]);
        a.get("/slow");
        await sleep(200);
        s.kill("SIGINT");
        await sleep(150);
        ok(`${tag} slow: refused`, await refused(s.ports[0]), "connected");
        const r = await s.end();
        ok(`${tag} slow: answered`, (await a.ends()) === "fin" && /Connection: close/i.test(a.got) && a.got.endsWith("slow"), a.got + a.closed);
        ok(`${tag} slow: exit`, bySig(r, "SIGINT") && (r as Exit).ms < 4000, r);
    });
    await T("partial", async () => {
        // 要求を受けている途中: 受け終えてから答えて閉じる
        const s = await new Server(["plain", "-1"], env).up();
        const a = new Conn(s.ports[0]);
        const b = new Conn(s.ports[0]);
        a.s.write("POST /echo HTTP/1.1\r\nHost: x\r\nContent-Length: 10\r\n\r\nhello");
        b.s.write("GET /fast HT");
        await sleep(200);
        s.kill();
        await sleep(300);
        a.s.write("world");
        b.s.write("TP/1.1\r\nHost: x\r\n\r\n");
        const r = await s.end();
        ok(`${tag} partial: body`, (await a.ends()) === "fin" && /Connection: close/i.test(a.got) && a.got.endsWith("got 10"), a.got + a.closed);
        ok(`${tag} partial: head`, (await b.ends()) === "fin" && /Connection: close/i.test(b.got) && b.got.endsWith("fast"), b.got + b.closed);
        ok(`${tag} partial: exit`, bySig(r, "SIGTERM"), r);
    });
    await T("cut", async () => {
        // 終わらないstreamの応答は、期限で切れてプロセスが死ぬ
        const s = await new Server(["plain", "1000"], env).up();
        const a = new Conn(s.ports[0]);
        a.get("/stream");
        await sleep(200);
        s.kill();
        const r = await s.end();
        ok(`${tag} cut: exit`, bySig(r, "SIGTERM") && (r as Exit).ms >= 900 && (r as Exit).ms < 5000, r);
    });
    await T("zero", async () => {
        const s = await new Server(["plain", "0"], env).up();
        const a = new Conn(s.ports[0]);
        a.get("/slow");
        await sleep(200);
        s.kill();
        const r = await s.end();
        ok(`${tag} zero: exit`, bySig(r, "SIGTERM") && (r as Exit).ms < 500 && a.got === "", [r, a.got]);
    });
    await T("twice", async () => {
        // 2回目のシグナルですぐ死ぬ
        const s = await new Server(["plain", "-1"], env).up();
        const a = new Conn(s.ports[0]);
        a.get("/stream");
        await sleep(200);
        s.kill();
        await sleep(500);
        s.kill("SIGINT");
        const r = await s.end();
        ok(`${tag} twice: exit`, bySig(r, "SIGINT") && (r as Exit).ms < 3000, r);
    });
    await T("spin", async () => {
        // 計算で塞がったワーカーがあっても、期限でプロセスが死ぬ
        const s = await new Server(["plain", "1000"], env).up();
        const a = new Conn(s.ports[0]);
        a.get("/spin");
        await sleep(200);
        s.kill();
        const r = await s.end();
        ok(`${tag} spin: exit`, bySig(r, "SIGTERM") && (r as Exit).ms < 5000, r);
    });
    await T("spin-all", async () => {
        // 全部のワーカーが計算で塞がっていても、2回目のシグナルで死ぬ（期限は遠い）・期限でも死ぬ
        for (const [drain, twice] of [["60000", true], ["1000", false]] as const) {
            const s = await new Server(["plain", drain], env).up();
            for (let i = 0; i < 32; i++) new Conn(s.ports[0]).get("/spin");
            await sleep(500);
            s.kill();
            if (twice) {
                await sleep(300);
                s.kill("SIGINT");
            }
            const r = await s.end();
            ok(`${tag} spin-all: ${twice ? "second signal" : "limit"}`, bySig(r, twice ? "SIGINT" : "SIGTERM") && (r as Exit).ms < 3000, r);
        }
    });
    await T("alarm", async () => {
        // os.Alarmは、Serveの下でも、既定の段階の途中（期限は遠い）でも、SIGALRMでプロセスを終わらせる
        for (const term of [false, true]) {
            const s = await new Server(["alarm", "60000"], env).up();
            new Conn(s.ports[0]).get("/spin");
            await sleep(200);
            if (term) s.kill();
            const r = await Promise.race([s.end(), sleep(5000).then(() => "alive")]);
            ok(`${tag} alarm${term ? " in drain" : ""}`, typeof r !== "string" && bySig(r, "SIGALRM"), r);
            if (typeof r === "string") s.kill("SIGKILL");
        }
    });
    await T("term", async () => {
        // stop: os.Terminated: 流し切ってからServeがnilを返し、mainの終わりで終わる
        const s = await new Server(["term", "-1"], env).up();
        const a = new Conn(s.ports[0]);
        const b = new Conn(s.ports[0]);
        a.get("/slow");
        await sleep(200);
        s.kill();
        const r = await s.end();
        ok(`${tag} term: returned`, typeof r !== "string" && r.code === 0 && r.ms < 4000 && s.out.includes("returned nil") && s.out.includes("main ok"), [r, s.out]);
        ok(`${tag} term: answered`, (await a.ends()) === "fin" && /Connection: close/i.test(a.got) && a.got.endsWith("slow") && (await b.ends()) === "fin", a.got + a.closed + b.closed);
    });
    await T("term-cut", async () => {
        // stop: で止まるときの期限: 残りの接続の待ちを切って、Serveは返る
        const s = await new Server(["term", "1000"], env).up();
        const a = new Conn(s.ports[0]);
        a.get("/stream");
        await sleep(200);
        s.kill();
        const r = await s.end();
        ok(`${tag} term-cut`, typeof r !== "string" && r.code === 0 && r.ms >= 900 && r.ms < 5000 && s.out.includes("returned nil"), [r, s.out]);
    });
    await T("cond", async () => {
        const s = await new Server(["cond", "-1"], env).up();
        // b が受け付けられてから止める。受け付けの前に止めると、b はワーカーごとの listener の待ち行列に残り、閉じた時にカーネルが RST を返す
        // （止め方の文面どおり — この段が見るのは受け付け済みの接続の FIN）。受け付けたことは、問い合わせ1回ごとに1つ増える入場の累計から b の分を引いて見る
        const a0 = await admits(s.ports[0]);
        const b = new Conn(s.ports[0]);
        await accepted(s.ports[0], a0, 1);
        const a = new Conn(s.ports[0]);
        a.get("/stop");
        s.t0 = Date.now();
        const r = await s.end();
        const bEnd = await b.ends();
        ok(`${tag} cond`, typeof r !== "string" && r.code === 0 && r.ms < 5000 && s.out.includes("returned nil") && a.got.endsWith("fast") && bEnd === "fin", [r, s.out, a.got, bEnd]);
    });
    await T("cond-sig", async () => {
        // 自分の条件で止めるサーバーにシグナル: 待つ者がいないので既定の段階を踏む
        const s = await new Server(["cond", "-1"], env).up();
        const a = new Conn(s.ports[0]);
        a.get("/slow");
        await sleep(200);
        s.kill();
        const r = await s.end();
        ok(`${tag} cond-sig`, bySig(r, "SIGTERM") && a.got.endsWith("slow") && !s.out.includes("returned"), [r, s.out, a.got]);
    });
    await T("other", async () => {
        // 別のtaskがos.Terminatedで待つ: Serveは走り続け、2回目のシグナルですぐ死ぬ
        const s = await new Server(["other", "-1"], env).up();
        s.kill();
        await sleep(400);
        const a = new Conn(s.ports[0]);
        a.get("/fast");
        await sleep(300);
        ok(`${tag} other: alive`, a.got.endsWith("fast"), a.got + s.out);
        s.kill();
        const r = await s.end();
        ok(`${tag} other: exit`, bySig(r, "SIGTERM") && (r as Exit).ms < 3000, r);
    });
    await T("die", async () => {
        // stop: の関数のpanicは、流し切った後に呼び手のpanicになる
        const s = new Server(["die", "-1"], env);
        s.t0 = Date.now();
        const r = await s.end();
        ok(`${tag} die`, typeof r !== "string" && !s.out.includes("returned") && r.ms < 6000, [r, s.out]);
    });
    await T("raw", async () => {
        // 生のTCPのハンドラの待ちは処理中と数える: 期限まで待つ
        const s = await new Server(["raw", "1000"], env).up();
        const a = new Conn(s.ports[0]);
        a.s.write("x");
        await sleep(200);
        s.kill();
        await sleep(300);
        a.s.write("y");
        const r = await s.end();
        ok(`${tag} raw`, bySig(r, "SIGTERM") && (r as Exit).ms >= 900 && (r as Exit).ms < 5000 && a.got === "xy", [r, a.got]);
    });
    await T("two", async () => {
        // Serveが2つ: 両方が終わってから死ぬ
        const s = await new Server(["two", "300"], env).up(2);
        const cs = s.ports.map((p) => new Conn(p));
        for (const c of cs) c.get("/slow");
        await sleep(200);
        s.kill();
        const r = await s.end();
        ok(`${tag} two`, bySig(r, "SIGTERM") && cs.filter((c) => c.got.endsWith("slow")).length >= 1 && (r as Exit).ms < 4000, [r, cs.map((c) => c.got)]);
    });
    await T("sleep", async () => {
        const s = await new Server(["sleep", "-1"], env).up();
        s.kill();
        const r = await s.end();
        ok(`${tag} sleep`, bySig(r, "SIGTERM") && (r as Exit).ms < 1000, r);
    });
    await T("wait", async () => {
        const s = await new Server(["wait", "-1"], env).up();
        s.kill();
        const r = await s.end();
        ok(`${tag} wait`, typeof r !== "string" && r.code === 0 && s.out.includes("returned 1") && s.out.includes("after"), [r, s.out]);
    });
    await T("gone", async () => {
        // 包むscopeの期限で終わるServe: stop: の待ちを切って返る
        const s = new Server(["gone", "-1"], env);
        s.t0 = Date.now();
        const r = await s.end();
        ok(`${tag} gone`, typeof r !== "string" && r.code === 0 && s.out.includes("returned expired") && r.ms < 5000, [r, s.out]);
    });
    if (process.env.STOPCHECK_PID1 === "1")
        await T("pid1", async () => {
            // PID 1: 処理中の要求に答えてから、終了コード143か130で終わる
            for (const [sig, code] of [["SIGTERM", 143], ["SIGINT", 130]] as [NodeJS.Signals, number][]) {
                const s = await new Server(["plain", "-1"], env, true).up();
                const a = new Conn(s.ports[0]);
                a.get("/slow");
                await sleep(200);
                s.kill(sig);
                const r = await s.end();
                ok(`${tag} pid1 ${sig}`, typeof r !== "string" && r.code === code && r.ms < 4000 && a.got.endsWith("slow"), [r, a.got]);
            }
        });
    await T("h2", async () => {
        // HTTP/2: GOAWAY（NO_ERROR）・処理中のストリームには答える・遊んでいる接続は閉じる
        const s = await new Server(["plain", "-1"], env).up();
        const url = `http://127.0.0.1:${s.ports[0]}`;
        const go: number[] = [];
        const mk = () => {
            const c = http2.connect(url);
            c.on("error", () => {});
            c.on("goaway", (code: number) => go.push(code));
            return c;
        };
        const a = mk();
        const b = mk();
        const get = (c: http2.ClientHttp2Session, path: string) =>
            new Promise<string>((r) => {
                let t = "";
                const q = c.request({ ":path": path });
                q.on("data", (d) => (t += d));
                q.on("end", () => r(t));
                q.on("error", () => r("error"));
            });
        const f = await get(b, "/fast");
        const slow = Promise.all([get(a, "/slow"), get(a, "/slow")]);
        await sleep(200);
        s.kill();
        const got = await slow;
        const r = await s.end();
        await sleep(100);
        ok(`${tag} h2: streams`, f === "fast" && got.join() === "slow,slow", [f, got]);
        ok(`${tag} h2: goaway`, go.length === 2 && go.every((c) => c === 0), go);
        ok(`${tag} h2: exit`, bySig(r, "SIGTERM") && (r as Exit).ms < 4000, r);
        a.destroy();
        b.destroy();
    });
    await T("big", async () => {
        // 送っている途中の大きい応答: 期限で途中で切れ、Content-Lengthに足りない
        const s = await new Server(["term", "1000"], env).up();
        const a = new Conn(s.ports[0]);
        a.get("/big");
        await sleep(400);
        a.s.pause();
        s.kill();
        const r = await s.end();
        a.s.resume();
        await a.ends();
        ok(`${tag} big`, typeof r !== "string" && r.code === 0 && r.ms < 6000 && s.out.includes("returned nil") && a.closed !== "" && a.got.length > 0, [r, s.out, a.closed, a.got.length]);
    });
    await T("log", async () => {
        // print.Logの記録は死ぬ前に書き出す・os.Runの子はシグナルを止めずに始まる
        for (const pid1 of process.env.STOPCHECK_PID1 === "1" ? [false, true] : [false]) {
            const s = await new Server([], env, pid1, `${bin}-log`).up();
            const a = new Conn(s.ports[0]);
            a.get("/hello");
            await a.until("ok");
            s.kill();
            const r = await s.end();
            const died = pid1 ? typeof r !== "string" && r.code === 143 : bySig(r, "SIGTERM");
            ok(`${tag} log pid1=${pid1}`, died && s.out.includes('"path":"/hello"') && /SigBlk:\s*0{16}/.test(s.out), [r, s.out]);
        }
    });
    await T("notify", async () => {
        // TLS: 答え終えた接続にはclose_notifyを送る・期限で切れた接続には送らない（相手は途中で切れたと分かる）
        for (const [path, want] of [["/slow", true], ["/stream", false]] as [string, boolean][]) {
            const [s, port] = await tlsUp("tlsterm", "1000", env);
            const c = spawn("openssl", ["s_client", "-connect", `127.0.0.1:${port}`, "-msg", "-ign_eof"]);
            live.add(c);
            c.on("close", () => live.delete(c));
            let t = "";
            c.stdout.on("data", (d) => (t += d));
            c.stderr.on("data", (d) => (t += d));
            const gone = new Promise((r) => (c.on("close", r), c.on("error", r)));
            c.stdin.on("error", () => {});
            c.stdin.write(`GET ${path} HTTP/1.1\r\nHost: x\r\n\r\n`);
            await sleep(400);
            s.kill();
            const r = await s.end();
            await Promise.race([gone, sleep(3000)]);
            c.kill();
            ok(`${tag} notify ${path}`, typeof r !== "string" && r.code === 0 && /<<< [^\n]*close_notify/.test(t) === want && t.includes("200 OK"), [r, t.slice(-600)]);
        }
    });
    await T("tls-silent", async () => {
        // つないだだけの接続はすぐFINで閉じ、終わりを延ばさない。1バイトでも送った接続は、期限まで待つ
        for (const part of [false, true]) {
            const [s, port] = await tlsUp("tls", part ? "1500" : "60000", env);
            const c = connect(port, "127.0.0.1");
            let how = "";
            c.on("end", () => (how = "fin"));
            c.on("error", (e) => (how ||= String(e)));
            if (part) c.write(Buffer.from([0x16]));
            await sleep(300);
            s.kill();
            const r = await s.end();
            // 閉じた知らせが客に届くまで（混んだ機械では遅れる）
            for (let i = 0; i < 200 && how === ""; i++) await sleep(10);
            const ms = typeof r === "string" ? -1 : r.ms;
            ok(`${tag} tls-silent${part ? " started" : ""}`, bySig(r, "SIGTERM") && (part ? ms > 1200 && ms < 4000 : ms < 1000 && how === "fin"), [r, how]);
        }
    });
    await T("tls", async () => {
        const [s, port] = await tlsUp("tls", "-1", env);
        const mk = () => new Conn(port, tls.connect({ port, host: "127.0.0.1", rejectUnauthorized: false }));
        const a = mk();
        const b = mk();
        a.get("/slow");
        b.get("/fast");
        await sleep(300);
        s.kill();
        const r = await s.end();
        ok(`${tag} tls: answered`, (await a.ends()) === "fin" && /Connection: close/i.test(a.got) && a.got.endsWith("slow"), a.got + a.closed);
        ok(`${tag} tls: idle`, (await b.ends()) === "fin" && b.got.endsWith("fast"), b.got + b.closed);
        ok(`${tag} tls: exit`, bySig(r, "SIGTERM") && (r as Exit).ms < 4000, r);
    });
}

const vs: [string, Record<string, string>][] = [
    ["ring-w4", { SOBER_WORKERS: "4" }],
    ["ring-w1", { SOBER_WORKERS: "1" }],
    ["epoll-w4", { SOBER_WORKERS: "4", SOBER_NET: "1" }],
    ["epoll-w1", { SOBER_WORKERS: "1", SOBER_NET: "1" }],
    ["serve-ring-w4", { SOBER_WORKERS: "4", STOPCHECK_SERVE: "1" }],
    ["serve-epoll-w1", { SOBER_WORKERS: "1", SOBER_NET: "1", STOPCHECK_SERVE: "1" }],
];
// プロセス pid が待ち受けている TCP の port（まだ無ければ 0）: 自分の fd の socket の inode を、/proc/net/tcp の LISTEN の行（状態 0A）と照らす
function listenPort(pid: number): number {
    const own = new Set<string>();
    try {
        for (const d of readdirSync(`/proc/${pid}/fd`)) {
            try {
                const m = /^socket:\[(\d+)\]$/.exec(readlinkSync(`/proc/${pid}/fd/${d}`));
                if (m) own.add(m[1]);
            } catch {}
        }
    } catch {
        return 0;
    }
    for (const l of readFileSync("/proc/net/tcp", "utf8").split("\n").slice(1)) {
        const c = l.trim().split(/\s+/);
        if (c[3] === "0A" && own.has(c[9])) return parseInt(c[1].split(":")[1], 16);
    }
    return 0;
}

// ガイドの例を起動し、要求への答えと、SIGTERM で終わることを見る（経路は既定・ワーカーは既定の数）
async function example(name: string, asks: [string, string][], out: (port: string) => string) {
    if (only && only !== "examples") return;
    const s = new Server([], {}, false, `${bin}-${name}`);
    let port = 0;
    for (let i = 0; i < 1000 && port === 0; i++) {
        await sleep(10);
        port = listenPort(s.p.pid!);
    }
    if (port === 0) return ok(`example ${name}: listen`, false, s.out);
    for (const [path, want] of asks) {
        const r = await fetch(`http://127.0.0.1:${port}${path}`).then(async (r) => `${r.status} ${await r.text()}`, String);
        ok(`example ${name} ${path}`, r === want, r);
    }
    s.kill();
    const r = await s.end();
    ok(`example ${name}: exit`, bySig(r, "SIGTERM") && (r as Exit).ms < 3000, r);
    ok(`example ${name}: output`, s.out === out(String(port)), s.out);
}

await Promise.all([
    ...vs.map(([t, e]) => variant(t, e)),
    example("web_server_handle", [["/a/b", "200 GET /a/b\n"]], (p) => `listening on port ${p}\n`),
    example("web_server_serve", [["/", "200 hello"], ["/api/status", '200 {"ok":true}'], ["/none", "404 "]], () => ""),
]);
console.log(`stopcheck: ${n} checks, fail=${fail}`);
process.exit(fail ? 1 : 0);
