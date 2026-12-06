// SOBER_RADUMPのダンプ（<dir>/<関数の番号>.ra。src/compiler/lower/radump.sober）の読み手。行の形はradump.soberのxRaDumpが正
import { readFileSync, readdirSync } from "node:fs";

// fq = プロファイルの比（入口 = 64・Qの行）。Qの行が無いブロックは undefined
export type Blk = { k: number; bid: number; bpos: number; bend: number; dep: number; cold: number; term: number; succ: number[]; fq?: number };
export type Piece = {
  k: number; v: number; s: number; e: number; pwt: number; wt: number; wc: number; hu: number; fcls: number;
  pfix: number; porig: number; loc: number; pnx: number; hP: number; hA1: number; hA2: number; hOp: number;
};
// Dのsub・fuse・flgは、OpBinとOpPArithの演算の種類と、吐く段の融合の印（xF.fuse・xF.flg）
export type Ev = { kind: "D" | "U" | "UF" | "UG" | "T" | "A"; v: number; pos: number; k: number; op?: number; sub?: number; fuse?: number; flg?: number; to?: number; param?: number };
export type Fn = {
  head: Record<string, number>; name: string; blocks: Blk[]; pieces: Piece[]; remat: Map<number, number>; fold: Set<number>;
  spills: number[]; evs: Ev[]; cp: number[];   // cp = 呼び出しの位置（跨ぐ部分区間はcallee-savedの5本だけ）
  rp: number[];                                // r11を作業に使う命令の位置（触れる部分区間はr11を使えない）
  byV: Map<number, Piece[]>;                   // 値 → 部分区間（始まりの順）
};

// 格納場所の符号: 下位ビット1 = レジスタ（番号 = l >> 1。16以上はxmm）・0 = フレーム
export const isReg = (l: number) => (l & 1) === 1;
export const locVal = (l: number) => l >> 1;

export function parse(path: string, name = ""): Fn {
  const fn: Fn = { head: {}, name, blocks: [], pieces: [], remat: new Map(), fold: new Set(), spills: [], evs: [], cp: [], rp: [], byV: new Map() };
  for (const line of readFileSync(path, "utf8").split("\n")) {
    if (!line) continue;
    const t = line.split(" ");
    const n = t.slice(1).map(Number);
    switch (t[0]) {
      case "N": if (!fn.name) fn.name = line.slice(2); break;
      case "F":
        for (const kv of t.slice(2)) { const [a, b] = kv.split("="); fn.head[a] = Number(b); }
        fn.head.fnref = Number(t[1]);
        break;
      case "B": fn.blocks.push({ k: n[0], bid: n[1], bpos: n[2], bend: n[3], dep: n[4], cold: n[5], term: n[6], succ: n.slice(7) }); break;
      case "Q": fn.blocks[n[0]].fq = n[1]; break;
      case "CP": fn.cp = n.filter((x) => !Number.isNaN(x)); break;
      case "RP": fn.rp = n.filter((x) => !Number.isNaN(x)); break;
      case "P":
        fn.pieces.push({ k: n[0], v: n[1], s: n[2], e: n[3], pwt: n[4], wt: n[5], wc: n[6], hu: n[7], fcls: n[8], pfix: n[9], porig: n[10], loc: n[11], pnx: n[12], hP: n[13], hA1: n[14], hA2: n[15], hOp: n[16] });
        break;
      case "V": if (n[1]) fn.remat.set(n[0], n[1]); if (n[2]) fn.fold.add(n[0]); break;
      case "S": fn.spills = n.filter((x) => !Number.isNaN(x)); break;
      case "D": fn.evs.push({ kind: "D", v: n[0], pos: n[1], k: n[2], op: n[3], sub: n[4], fuse: n[5], flg: n[6] }); break;
      case "U": case "UF": case "UG": case "T": fn.evs.push({ kind: t[0] as "U" | "UF" | "UG" | "T", v: n[0], pos: n[1], k: n[2] }); break;
      case "A": fn.evs.push({ kind: "A", v: n[0], pos: n[1], k: n[2], to: n[3], param: n[4] }); break;
    }
  }
  for (const p of fn.pieces) {
    if (p.s < 0) continue;
    if (!fn.byV.has(p.v)) fn.byV.set(p.v, []);
    fn.byV.get(p.v)!.push(p);
  }
  for (const ps of fn.byV.values()) ps.sort((a, b) => a.s - b.s);
  return fn;
}

// 関数名 → .raのパス（各.raの先頭のN行から引く）
export function names(dir: string): Map<string, string> {
  const m = new Map<string, string>();
  for (const f of readdirSync(dir)) {
    if (!f.endsWith(".ra")) continue;
    const head = readFileSync(`${dir}/${f}`, "utf8").split("\n", 1)[0];
    if (head.startsWith("N ")) m.set(head.slice(2), `${dir}/${f}`);
  }
  return m;
}

// ブロックの静的な頻度（割り当て器の重みと同じ: 8^深さ・4で頭打ち・冷たいブロックは1）
export const freq = (b: Blk) => b.cold ? 1 : [1, 8, 64, 512, 4096][Math.min(Math.max(b.dep, 0), 4)];
// 置き場の段の頻度: 入口 = 64 の目盛り。プロファイルの比があれば比、無ければ静的な頻度の64倍
export const freq64 = (b: Blk) => b.fq ?? 64 * freq(b);

// 位置posで値vが居る格納場所（部分区間の外ならnull）
export function locAt(fn: Fn, v: number, pos: number): number | null {
  for (const p of fn.byV.get(v) ?? []) if (p.s <= pos && pos <= p.e) return p.loc;
  return null;
}
