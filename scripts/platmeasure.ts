// platmeasure.ts [<木>] [--summary]: プラットフォームの差を埋めるコードの物差し。読みだけ。
//   node --experimental-strip-types scripts/platmeasure.ts            表を全部
//   node --experimental-strip-types scripts/platmeasure.ts . --summary  ゲートaxesが読む3行（plat/leak lines N・plat/sysnum sites N・plat/oldsys sites N）
// plat/leak = 後ろの段の外への漏れの行（下の(3)）。plat/sysnum = syscallの番号の直書き（rtとstdの和 — 下の1-3）。
// plat/oldsys = aarch64に無い古いsyscall（open・stat・fork など — *at・statx・clone などの形がある）を使う所（rtとstdの和 — 下の1-3b）。上限はbench/ratchet.txt
// 出すもの: (1) x86_64に依る箇所 (2) Linuxに依る箇所 (3) 境界の外へ漏れている行 — どれもファイルと行数で。
// 「後ろの段」= src/compiler/x86・src/compiler/elf・src/compiler/tools/x86encdump と、lower の中で import "x86" か x86の後ろの段の型（xF・XCode）を使うファイル。
// コードの行 = 「//」から後ろを除いて空でない行（文字列の中の // は数え誤りうる — 目安）。_test.sober は数えない。
import { readFileSync, readdirSync, statSync } from "node:fs";
import { join, relative } from "node:path";

const argv = process.argv.slice(2);
const summary = argv.includes("--summary");
const T = argv.find((a) => !a.startsWith("--")) ?? ".";
const out: string[] = [];
const log = (x: string) => { if (!summary) out.push(x); };
const files: string[] = [];
const walk = (d: string) => {
  for (const n of readdirSync(d)) {
    const p = join(d, n);
    if (statSync(p).isDirectory()) walk(p);
    else if (n.endsWith(".sober") && !n.endsWith("_test.sober")) files.push(p);
  }
};
walk(join(T, "src/compiler"));
walk(join(T, "src/std"));
const rel = (p: string) => relative(join(T, "src"), p);
const src = new Map(files.map((f) => [f, readFileSync(f, "utf8").split("\n")]));
const code = (l: string) => { const i = l.indexOf("//"); return (i >= 0 ? l.slice(0, i) : l).trim(); };

// ── 後ろの段の集合
const backend = new Set<string>();
for (const [f, ls] of src) {
  const r = rel(f);
  if (r.startsWith("compiler/x86/") || r.startsWith("compiler/elf/") || r.startsWith("compiler/tools/x86encdump/")) backend.add(f);
  else if (r.startsWith("compiler/lower/") && ls.some((l) => /^import "x86"$/.test(l) || /\bmut xF\b|\bXCode\b|\be xF\b/.test(l))) backend.add(f);
}
const sum = (fs: Iterable<string>) => { let n = 0, c = 0; for (const f of fs) { const ls = src.get(f)!; n += ls.length; c += ls.filter((l) => code(l) !== "").length; } return [n, c]; };

log("# (1) x86_64に依る箇所");
log("## 1-1 後ろの段のファイル（行 / コードの行）");
for (const f of [...backend].sort((a, b) => src.get(b)!.length - src.get(a)!.length)) log(`${src.get(f)!.length}\t${src.get(f)!.filter((l) => code(l) !== "").length}\t${rel(f)}`);
const [bn, bc] = sum(backend);
log(`計\t${bn}\t${bc}\t(${backend.size} files)`);

// 手書きの機械語の本体（後ろの段の中で、IRを通らず機械語を直に組む関数）
log("## 1-2 手書きの機械語の本体（関数と行数）");
const bodyRe = /^func ((?!xFuncBody)x\w*Body|xUtf8Pre|xCountB\w*|xCrcFold\w*|xScanB\w*|xTrap\w*|xTStart\w*|xShArm|xShLand|xAreaProlog|xClone\w*)\(/;
let hb = 0;
for (const f of backend) {
  const ls = src.get(f)!;
  for (let i = 0; i < ls.length; i++) {
    const m = bodyRe.exec(ls[i]);
    if (!m) continue;
    let j = i + 1; while (j < ls.length && !/^}/.test(ls[j])) j++;
    hb += j - i + 1;
    log(`${j - i + 1}\t${m[1]}\t${rel(f)}:${i + 1}`);
  }
}
log(`計\t${hb}`);

// syscallの番号の直書き（rt = lowerのsyscall(mut st, listN(mut st, iconst(mut st, N) と std = sysCall / rawCall(N, …)）
log("## 1-3 syscallの番号の直書き（x86_64のLinuxのABIの番号）");
const nums = new Map<string, Map<number, number>>();
let rtLit = 0, rtVar = 0, stdLit = 0, stdVar = 0;
for (const [f, ls] of src) {
  const r = rel(f);
  for (const l of ls) {
    const c = code(l);
    if (r.startsWith("compiler/lower/")) {
      // 包み（urSys）と、引数の列を先に組む形（HeapSet(…, args + 1, iconst(…, N))・o0 := iconst(…, 257)）も直書きに数える
      for (const m of c.matchAll(/\burSys\(mut st, (\d+),|HeapSet\(mut st\.d, (?:args|margs|eargs|wargs|oargs) \+ 1, iconst\(mut st, (\d+)\)\)|\b[oa]0 := iconst\(mut st, (257|9)\)$/g)) {
        const v = +(m[1] ?? m[2] ?? m[3]); rtLit++; if (!nums.has("rt")) nums.set("rt", new Map()); nums.get("rt")!.set(v, (nums.get("rt")!.get(v) ?? 0) + 1);
      }
      for (const m of c.matchAll(/\bsyscall\(mut st, list\d\(mut st, (iconst\(mut st, (\d+)\))?/g)) {
        if (m[2] !== undefined) { rtLit++; const k = "rt"; if (!nums.has(k)) nums.set(k, new Map()); nums.get(k)!.set(+m[2], (nums.get(k)!.get(+m[2]) ?? 0) + 1); } else rtVar++;
      }
    } else if (r.startsWith("std/")) {
      for (const m of c.matchAll(/\b(sysCall|rawCall)\((\d+)?/g)) {
        if (/^func /.test(c)) continue;
        if (m[2] !== undefined) { stdLit++; const k = "std"; if (!nums.has(k)) nums.set(k, new Map()); nums.get(k)!.set(+m[2], (nums.get(k)!.get(+m[2]) ?? 0) + 1); } else stdVar++;
      }
    }
  }
}
for (const [k, m] of nums) log(`${k}: 番号の直書き ${k === "rt" ? rtLit : stdLit}か所・番号の種類 ${m.size}（${[...m.keys()].sort((a, b) => a - b).join(" ")}）`);
log(`rt: 番号が直書きでない呼び出し ${rtVar}か所・std: ${stdVar}か所`);

// aarch64に無い古いsyscallを使う所（rt = sysNr(mut st, "SYS_…")・std = 定数の宣言の外の SYS_… の参照）
log("## 1-3b aarch64に無い古いsyscallを使う所");
const oldRe = /\bSYS_(OPEN|CREAT|STAT|LSTAT|FSTAT|POLL|SELECT|PIPE|ACCESS|DUP2|FORK|VFORK|RENAME|MKDIR|RMDIR|LINK|UNLINK|SYMLINK|READLINK|CHMOD|CHOWN|LCHOWN|UTIMES|GETDENTS|EPOLL_WAIT|EPOLL_CREATE|EVENTFD|SIGNALFD|INOTIFY_INIT|ALARM|PAUSE|TIME)\b/g;
const old: string[] = [];
for (const [f, ls] of src) {
  const r = rel(f);
  if (!r.startsWith("compiler/lower/") && !r.startsWith("std/")) continue;
  ls.forEach((l, i) => {
    const c = code(l);
    if (/^const SYS_/.test(c)) return;
    if (r.startsWith("compiler/lower/")) { for (const m of c.matchAll(/\bsysNr\(mut st, "(SYS_\w+)"\)/g)) if (new RegExp(oldRe.source).test(m[1])) old.push(`${m[1]}\t${r}:${i + 1}`); }
    else for (const m of c.matchAll(oldRe)) old.push(`SYS_${m[1]}\t${r}:${i + 1}`);
  });
}
for (const x of old) log(x);
log(`計\t${old.length}`);

// 原子のopとロック（TSOに頼る公開と取得の目安 — 素のstore / loadの公開は機械的に数えられないので、原子のopとロックの解放の数を目安に出す）
log("## 1-4 メモリの順序（TSO）の目安: 原子のopとロックの解放の呼び出し（rtのlower）");
const atomRe = /\b(atomicXadd|atomicCas|atomicXchg|atomicMax|spinLock|lockGive)\(mut st/g;
const ac = new Map<string, number>(); let tsoComment = 0;
for (const [f, ls] of src) {
  if (!rel(f).startsWith("compiler/lower/") || backend.has(f)) continue;
  for (const l of ls) {
    for (const m of code(l).matchAll(atomRe)) ac.set(m[1], (ac.get(m[1]) ?? 0) + 1);
    if (/TSO/.test(l)) tsoComment++;
  }
}
log([...ac].map(([k, v]) => `${k} ${v}`).join("・") + `・計 ${[...ac.values()].reduce((a, b) => a + b, 0)}`);
log(`TSOに触れる注記の行: ${tsoComment}`);

// SIMDと機械の機能のIRのop（後ろの段の外で使っている所 = 漏れ）・stdの機械に依る組み込み
log("## 1-5 SIMDと機械の機能");
const simdOps = /\b(OpScanB|OpPMem|OpPArith|OpCrcFold|OpFsAddr|OpCpuid|OpRdtsc)\b/;
const mi = ["cpuaes", "cpumulx", "sha256blk", "montmul", "montsqr", "mmsel", "cycles", "clmul", "crcfold", "scanb"];
const stdIntr = new Map<string, string[]>();
for (const [f, ls] of src) {
  if (!rel(f).startsWith("std/")) continue;
  ls.forEach((l, i) => { const m = /@intrinsic\("(\w+)"\)/.exec(l); if (m && mi.includes(m[1])) { const k = m[1]; if (!stdIntr.has(k)) stdIntr.set(k, []); stdIntr.get(k)!.push(`${rel(f)}:${i + 1}`); } });
}
for (const [k, v] of stdIntr) log(`std @intrinsic("${k}"): ${v.join(" ")}`);

// ── (2) Linux
log("\n# (2) Linuxに依る箇所（後ろの段の外。行 = その語を含むコードの行）");
const lin: [string, RegExp][] = [
  ["io_uring", /\b(io_uring|IORING_\w+|SQE|CQE|PBUF_RING)\b|\buring\b|\bUR_[A-Z]+|\bur(Add|Reap\w*|Sub\w*|Enter|Get\w*|Ring\w*|Sq\w*|Cq\w*)\(/],
  ["epoll", /\bepoll|\bep[A-Z]\w*\(|EPOLL/],
  ["futex", /futex/i],
  ["/proc・/sys", /"\/proc\/|"\/sys\//],
  ["cgroup", /\bcgroup|memory\.(max|current|high)|cpu\.max\b/],
  ["madvise・mmap・mprotect（syscallの番号 28・9・10・11）", /madvise|MADV_|\bmmap|MAP_[A-Z]|mprotect|PROT_[A-Z]/],
  ["clone・スレッド", /CLONE_|\bxClone\b|rtClone/],
  ["シグナル", /sigaction|sigaltstack|SIGSEGV|rt_sig|SA_RESTORER|ucontext/],
  ["vDSO・auxv", /vdso|auxv|AT_SYSINFO/i],
  ["prlimit・rlimit", /prlimit|RLIMIT/],
];
for (const [name, re] of lin) {
  const per = new Map<string, number>();
  for (const [f, ls] of src) { if (backend.has(f)) continue; const n = ls.filter((l) => re.test(code(l))).length; if (n > 0) per.set(rel(f), n); }
  const tot = [...per.values()].reduce((a, b) => a + b, 0);
  const top = [...per].sort((a, b) => b[1] - a[1]).slice(0, 6).map(([k, v]) => `${k} ${v}`).join("・");
  log(`${name}: ${tot}行・${per.size}ファイル（多い順: ${top}）`);
}

// ── (3) 境界の外への漏れ
log("\n# (3) 境界の外へ漏れている行（後ろの段の外のコードの行で、x86の語を含むもの）");
const x86re = /\b(rbp|rsp|rax|rbx|rcx|rdx|rsi|rdi|xmm\d*|imm32|rdtsc|rdtscp|lfence|cpuid|movsb|movsq|x86|SSE\d?|PCLMUL\w*|AES[-_]?NI|EM_X86_64)\b|fs:\[|\bOp(ScanB|PMem|PArith|CrcFold|FsAddr)\b|\bTCB_TOP_ROOM\b/;
// ミュータントの一覧（compiler/lower/mutants.sober）は数えない: 説明の表で、docに判定するゲートの名前（x86など）を書く
const leak = new Map<string, number>();
for (const [f, ls] of src) {
  if (backend.has(f) || rel(f) === "compiler/lower/mutants.sober") continue;
  const n = ls.filter((l) => x86re.test(code(l))).length;
  if (n > 0) leak.set(rel(f), n);
}
for (const [k, v] of [...leak].sort((a, b) => b[1] - a[1])) log(`${v}\t${k}`);
log(`計\t${[...leak.values()].reduce((a, b) => a + b, 0)}\t(${leak.size} files)`);
if (summary) {
    console.log(`plat/leak lines ${[...leak.values()].reduce((a, b) => a + b, 0)}`);
    console.log(`plat/sysnum sites ${rtLit + stdLit}`);
    console.log(`plat/oldsys sites ${old.length}`);
} else console.log(out.join("\n"));
