// mirgen.ts: src/compiler/x86/x86.sober の符号化の関数から、MIRの命令を書く関数と符号化の分岐（src/compiler/lower/mirop.sober）を生成する。
//   node scripts/mirgen.ts          # 書き直す
//   node scripts/mirgen.ts --check  # 生成物が最新かを見る（違えば終了コード1）
// 命令の種類の番号は x86.sober の関数の並び順。位置を返す関数（rel32 / rel8 の位置）は、位置の印（mcHereD）を返す。
// 手で書く関数（位置・後埋め・整列・nop）は mir.sober にあり、ここでは生成しない。
import { readFileSync, writeFileSync } from "node:fs";

const SRC = "src/compiler/x86/x86.sober";
const OUT = "src/compiler/lower/mirop.sober";
// 手で書くもの（mir.sober）
const SKIP = new Set(["Here", "PatchImm32", "PatchRel32", "PatchRel8", "AlignTo", "Nop"]);
// 最初の番号（それより前は mir.sober の疑似命令）
const BASE = 32;

type Fn = { name: string; args: { name: string; ty: string; orig: string }[]; ret: boolean; delta: number };

const src = readFileSync(SRC, "utf8");
const lines = src.split("\n");
const fns: Fn[] = [];
for (let i = 0; i < lines.length; i++) {
    const m = /^func ([A-Z]\w*)\(c mut table\.Table\[byte\]((?:, \w+ (?:int|bool))*)\)( int)? \{$/.exec(lines[i]);
    if (!m) continue;
    if (SKIP.has(m[1])) continue;
    const args = m[2] === "" ? [] : m[2].slice(2).split(", ").map((a, k) => { const [orig, ty] = a.split(" "); return { name: `a${k}`, ty, orig }; });
    let delta = 0;
    if (m[3]) {
        // 本体の最後の return が `Here(mut c) - k` の形であること
        let j = i + 1;
        while (!/^}/.test(lines[j])) j++;
        const r = /^\s*return Here\(mut c\) - (\d+)$/.exec(lines[j - 1]);
        if (!r) throw new Error(`${m[1]}: 位置を返す形が読めない: ${lines[j - 1]}`);
        delta = -Number(r[1]);
    }
    fns.push({ name: m[1], args, ret: !!m[3], delta });
}
// 公開の関数で生成しなかったもの（形の読めないもの）があれば止める
for (const l of lines) {
    const m = /^func ([A-Z]\w*)\(/.exec(l);
    if (m && !SKIP.has(m[1]) && !fns.some((f) => f.name === m[1])) throw new Error(`${m[1]}: 引数の形が読めない: ${l}`);
}

const val = (a: { name: string; ty: string }) => (a.ty === "bool" ? `if ${a.name} { 1 } else { 0 }` : a.name);
const arg = (a: { ty: string }, k: number) => (a.ty === "bool" ? `c.m[k + ${k}] == 1` : `c.m[k + ${k}]`);

let out = `package lower

// 生成物（scripts/mirgen.ts）。手で直さない: x86.soberの符号化の関数を足したり引数を変えたら、\`node scripts/mirgen.ts\` で作り直す。
// m〈名前〉 = x86.〈名前〉 と同じ引数でMIRの命令を1つ書く（MIRが立っていなければ、その場で符号化する）。mcEncOp = 命令を1つ符号化する

import "x86"

`;
// 種類の番号は語の数の順に振る（mcOpLenが番号の範囲の比較だけで語の数を返せる — 命令の列をなめる所で毎命令引く）
const byLen = [...fns].sort((x, y) => x.args.length - y.args.length);
const num = new Map(byLen.map((f, i) => [f.name, BASE + i]));
out += `// 種類の番号の始め（これより小さい番号は疑似命令）\nconst MOP_FIRST = ${BASE}\n`;
for (const f of byLen) out += `const MOP_${f.name} = ${num.get(f.name)}\n`;
out += "\n";
for (const [i, f] of fns.entries()) {
    const params = ["c mut XCode", ...f.args.map((a) => `${a.name} ${a.ty}`)].join(", ");
    const call = `x86.${f.name}(${["mut c.b", ...f.args.map((a) => a.name)].join(", ")})`;
    const words = [`MOP_${f.name}`, ...f.args.map(val)];
    out += `func m${f.name}(${params})${f.ret ? " int" : ""} {\n`;
    out += `    if c.on {\n`;
    out += `        mcIns(mut c, ${words.length})\n`;
    words.forEach((w, k) => { out += `        c.m[c.n - ${words.length - k}] = ${w}\n`; });
    if (f.ret) out += `        return mcHereD(mut c, ${f.delta})\n`;
    out += `    }${f.ret ? "" : " else {"}\n`;
    out += f.ret ? `    return ${call}\n` : `        ${call}\n    }\n`;
    out += `}\n\n`;
    void i;
}
out += `// 位置kの命令（種類op）を符号化し、次の命令の位置を返す。疑似命令はmcEncPseudo
func mcEncOp(c mut XCode, op int, k int) int {
    switch op {
`;
for (const f of fns) {
    const call = `x86.${f.name}(${["mut c.b", ...f.args.map((a, j) => arg(a, j + 1))].join(", ")})`;
    out += `    case MOP_${f.name}:\n`;
    out += f.ret ? `        _ = ${call}\n` : `        ${call}\n`;
    out += `        return k + ${f.args.length + 1}\n`;
}
out += `    }
    return mcEncPseudo(mut c, op, k)
}
`;
// 被演算子の役割: 引数の名前で決める。GPR = reg・r・dst・src・base・index・loR・hiR（xmm = x・y・ほかは即値か変位か条件）。
// 書く被演算子: dst（cmpを除く）・loR・hiR・r（xmmからGPRへ移す命令とsetcc）・regを書き換える命令のreg・xchgとxaddのsrc。
// 暗黙に書くレジスタ（mul・idiv・cqo・rep・syscall・callほか）は機械の表（mach.sober）
const GPR = new Set(["reg", "r", "dst", "src", "base", "index", "loR", "hiR"]);
const regDef = /^(MovReg|PopReg|AddRegImm|SubRegImm|OrRegImm|AndRegImm|NegReg|ShlReg|ShrReg|SarReg)/;
const isDef = (f: Fn, a: { orig: string }) =>
    (a.orig === "dst" && !/^Cmp/.test(f.name)) || a.orig === "loR" || a.orig === "hiR" || a.orig === "r" ||
    (a.orig === "reg" && regDef.test(f.name)) || (a.orig === "src" && /^(XchgMemReg|LockXaddMemReg)$/.test(f.name));
const mask = (f: Fn, p: (a: { orig: string }) => boolean) => f.args.reduce((m, a, k) => (GPR.has(a.orig) && p(a) ? m | (1 << (k + 1)) : m), 0);
const emitMask = (fn: string, doc: string, p: (f: Fn, a: { orig: string }) => boolean) => {
    out += `\n// ${doc}\nfunc ${fn}(op int) int {\n    switch op {\n`;
    for (const f of fns) {
        const m = mask(f, (a) => p(f, a));
        if (m !== 0) out += `    case MOP_${f.name}:\n        return ${m}\n`;
    }
    out += `    }\n    return 0\n}\n`;
};
// 暗黙に書くGPR（被演算子に出ないもの）。番号はx86の番号。callは、呼び出し規約で保たれないGPRを全部
const R = { rax: 0, rcx: 1, rdx: 2, rbx: 3, rsp: 4, rbp: 5, rsi: 6, rdi: 7, r8: 8, r9: 9, r10: 10, r11: 11 };
const callClob = [R.rax, R.rcx, R.rdx, R.rsi, R.rdi, R.r8, R.r9, R.r10, R.r11];
const IMPLICIT: Record<string, number[]> = {
    LockCmpxchgMemReg: [R.rax], Rdtscp: [R.rax, R.rcx, R.rdx], Rdtsc: [R.rax, R.rdx], Cpuid: [R.rax, R.rbx, R.rcx, R.rdx],
    RepStosq: [R.rcx, R.rdi], RepMovsb: [R.rcx, R.rsi, R.rdi], RepMovsq: [R.rcx, R.rsi, R.rdi],
    SetccCl: [R.rcx], AndAlCl: [R.rax], OrAlCl: [R.rax], Cqo: [R.rdx], SetccAl: [R.rax], MovzxRaxAl: [R.rax],
    MulReg: [R.rax, R.rdx], ImulReg1: [R.rax, R.rdx], IdivReg: [R.rax, R.rdx],
    Syscall: [R.rax, R.rcx, R.r11], CallRel32: callClob, CallReg: callClob,
    PushReg: [R.rsp], PopReg: [R.rsp], Leave: [R.rsp, R.rbp],
};
for (const k of Object.keys(IMPLICIT)) if (!fns.some((f) => f.name === k)) throw new Error(`IMPLICIT: ${k} が無い`);
out += `\n// 種類opの命令が暗黙に書くGPRの集合（ビットr = レジスタr。被演算子に出るものは mcDefMask）\nfunc mcImplicitDef(op int) int {\n    switch op {\n`;
for (const f of fns) {
    const rs = IMPLICIT[f.name];
    if (rs) out += `    case MOP_${f.name}:\n        return ${rs.reduce((m, r) => m | (1 << r), 0)}\n`;
}
out += `    }\n    return 0\n}\n`;
{
    // 語の数ごとの番号の終わり（番号は語の数の順）
    const ends: [number, number][] = [];
    byLen.forEach((f, i) => {
        const w = f.args.length + 1;
        if (ends.length > 0 && ends[ends.length - 1][1] === w) ends[ends.length - 1][0] = BASE + i + 1;
        else ends.push([BASE + i + 1, w]);
    });
    const arms = ends.slice(0, -1).map(([e, w]) => ` else if op < ${e} { ${w} }`).join("");
    out += `\n// 種類opの命令の語の数（種類の語を含む）。疑似命令はmcPseudoLen\nfunc mcOpLen(op int) int {\n`;
    out += `    return if op < MOP_FIRST { mcPseudoLen(op) }${arms} else { ${ends[ends.length - 1][1]} }\n}\n`;
}
emitMask("mcGprMask", "種類opの命令の語のうち、GPRの被演算子の位置（ビットk = 命令の語k。語0は種類）。疑似命令は0", () => true);
emitMask("mcDefMask", "種類opの命令が書くGPRの被演算子の位置（mcGprMaskと同じ形。暗黙に書くレジスタは含まない）", isDef);

if (process.argv.includes("--check")) {
    const cur = readFileSync(OUT, "utf8");
    if (cur !== out) { console.error(`mirgen: ${OUT} が古い（node scripts/mirgen.ts で作り直す）`); process.exit(1); }
    console.log("mirgen: ok");
} else {
    writeFileSync(OUT, out);
    console.log(`mirgen: ${fns.length} 命令 → ${OUT}`);
}
