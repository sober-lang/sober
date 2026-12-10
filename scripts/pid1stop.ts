// pid1stopの本体（scripts/pid1stop.shから — 引数 = ビルドした実行ファイルの列）: 各実行ファイルにSIGTERM / SIGINTを送り、
// ① 非 PID 1: シグナルの死のまま（signalCode = SIGTERM / SIGINT — rt はハンドラを張らない・振る舞いは既定どおり）
// ② PID 1（unshare -rpf — 利用者の名前空間の pid ns の init）: 終了コード 143 / 130 で止まる（rt の入口が getpid() = 1 のときだけ張るハンドラ。止まるまでの時間は見ない）
import { spawn } from "node:child_process";
import { readFileSync } from "node:fs";

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
let fail = 0;
let n = 0;
function done(name: string, ok: boolean, detail: string) {
    n++;
    if (!ok) {
        fail++;
        console.log(`FAIL: ${name} — ${detail}`);
    }
}
function waitExit(p: ReturnType<typeof spawn>, ms: number): Promise<{ code: number | null; signal: string | null } | null> {
    return new Promise((resolve) => {
        const t = setTimeout(() => resolve(null), ms);
        p.on("exit", (code, signal) => {
            clearTimeout(t);
            resolve({ code, signal });
        });
    });
}
// 経過時間で決めない: シグナルは exec の後（非 PID 1）・rt がハンドラを張った後（PID 1 — /proc の SigCgt）に送り、止まるのを CAP（ハングの保険）まで待つ
const CAP = 30000;
async function execDone(pid: number, bin: string) {
    for (const t0 = Date.now(); Date.now() - t0 < CAP; await sleep(10)) {
        try { if (readFileSync(`/proc/${pid}/cmdline`, "utf8").startsWith(bin)) return; } catch { return; }
    }
}
async function handlerUp(pid: number, sig: string): Promise<number> {
    const bit = BigInt(sig === "SIGTERM" ? 15 : 2) - 1n;
    let kid = 0;
    for (const t0 = Date.now(); Date.now() - t0 < CAP; await sleep(10)) {
        try {
            kid = Number(readFileSync(`/proc/${pid}/task/${pid}/children`, "utf8").trim().split(/\s+/)[0]) || 0;
            if (kid > 0) {
                const m = /^SigCgt:\s*([0-9a-f]+)/m.exec(readFileSync(`/proc/${kid}/status`, "utf8"));
                if (m && ((BigInt("0x" + m[1]) >> bit) & 1n) === 1n) return kid;
            }
        } catch {}
    }
    return kid;
}
const env = { ...process.env, SOBER_WORKERS: "8" };
for (const bin of process.argv.slice(2)) {
    for (const [sig, code] of [["SIGTERM", 143], ["SIGINT", 130]] as [NodeJS.Signals, number][]) {
        const a = spawn(bin, [], { stdio: "ignore", env });
        await execDone(a.pid!, bin);
        a.kill(sig);
        const ra = await waitExit(a, CAP);
        if (!ra) a.kill("SIGKILL");
        done(`${bin} non-pid1 ${sig}`, ra?.signal === sig && ra.code === null, JSON.stringify(ra));
        const b = spawn("unshare", ["-rpf", "--kill-child", bin], { stdio: "ignore", env });
        const kid = await handlerUp(b.pid!, sig);
        process.kill(kid, sig);
        const rb = await waitExit(b, CAP);
        if (!rb) b.kill("SIGKILL");
        done(`${bin} pid1 ${sig}`, rb?.code === code, JSON.stringify(rb));
    }
}
console.log(`pid1stop: ${n} checks, fail=${fail}`);
process.exit(fail ? 1 : 0);
