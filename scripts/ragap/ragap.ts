// 最適との差の線: 関数ごとに、いまの割り当ての費用を損の4種類（spill・辺のコピー・2番地のコピー・入口の退避）で数え、spillは下界と並べる
//   node scripts/ragap/ragap.ts <dumpdir> <関数名>…   （RAGAP_LB=0 で下界を解かない。費用の列だけで、各1秒未満）
//   RAGAP_NOLB="<関数名> …" = 下界を解かない関数（下界の列は「-」）
// 頻度は静的な見積もり（8^深さ・4で頭打ち・冷たいブロックは1）で、決定的。
//   spill: L2のモデル（l2.ts）で数えた値。窓 = 熱いブロック（頻度が関数の最大の1/64以上）の、CFGでつながる成分。
//          変数がRAOPT_MAXVARを越える成分は、閾値を8倍にして割る。下界は緩和の双対と分枝限定の下界（未証明の窓も、下界としては正しい）
//   辺のコピー: 辺の並行コピーのうち、読み元と書き先がどちらもレジスタで違うもの（仮引数のコピーと割れた値のコピー）× 辺の頻度。下界は0
//   2番地のコピー: 結果が左の被演算子を上書きする演算で、結果と左の被演算子が違うレジスタにある所 × 頻度。可換の演算で右が結果と同じなら0。
//          吐く段が3番地の形で吐く所（addのlea・subの即値のlea・mulの即値のimul）は数えない。下界は0
//   退避: 使ったcallee-savedのレジスタ（機械の表の集合。.raのF行のcallee）の数 × 2（入口と出口）× 入口の頻度。下界は0
// 線 = 余分（いま − 下界）÷ 窓の命令の重み × 1000（千分率）。下界が0の関数でも有限で、割り当て器が良くなれば下がる
import { parse, names, freq, isReg, locVal, locAt, type Fn } from "./radump.ts";
import { liveness, type Live } from "./live.ts";
import { build, cost, violations, lagrange, repair, fromLoc, bnb } from "./l2.ts";

const NODES = Number(process.env.RAOPT_NODES ?? 50);
const IT = Number(process.env.RAOPT_IT ?? 100);
const MAXVAR = Number(process.env.RAOPT_MAXVAR ?? 4000);
const LB = process.env.RAGAP_LB !== "0";
const NOLB = new Set((process.env.RAGAP_NOLB ?? "").split(/\s+/).filter(Boolean));

// ir.soberの命令と演算の種類の番号
const OpBin = 2, OpPArith = 33;
const BAdd = 0, BSub = 1, BMul = 2, BAnd = 5, BOr = 6, BXor = 7, BShl = 8, BSar = 9, BFAdd = 10, BFSub = 11, BFMul = 12, BFDiv = 13;
const TWO = new Set([BAdd, BSub, BMul, BAnd, BOr, BXor, BShl, BSar, BFAdd, BFSub, BFMul, BFDiv]);
const COMM = new Set([BAdd, BMul, BAnd, BOr, BXor, BFAdd, BFMul]);

const ef = (fn: Fn, a: number, b: number) => Math.min(freq(fn.blocks[a]), freq(fn.blocks[b]));
const nins = (fn: Fn, k: number) => Math.max(0, (fn.blocks[k].bend - fn.blocks[k].bpos) / 2 - 1);

// 熱いブロックの集合を、CFGでつながる成分に分ける
function windows(fn: Fn, lv: Live, ks: number[], thr: number): number[][] {
  const hot = new Set(ks.filter((k) => freq(fn.blocks[k]) >= thr));
  const seen = new Set<number>();
  const out: number[][] = [];
  for (const k0 of [...hot].sort((a, b) => a - b)) {
    if (seen.has(k0)) continue;
    const comp: number[] = [];
    const st = [k0];
    seen.add(k0);
    while (st.length) {
      const k = st.pop()!;
      comp.push(k);
      for (const n of [...lv.succs[k], ...lv.preds[k]]) if (hot.has(n) && !seen.has(n)) { seen.add(n); st.push(n); }
    }
    out.push(comp.sort((a, b) => a - b));
  }
  return out;
}

function edgeCopies(fn: Fn, lv: Live): number {
  let copy = 0;
  const kOfBid = new Map(fn.blocks.map((b) => [b.bid, b.k]));
  const params = new Map<number, Set<number>>();   // 行き先k → 仮引数
  for (const ev of fn.evs) if (ev.kind === "A") { const s = kOfBid.get(ev.to!); if (s !== undefined) { if (!params.has(s)) params.set(s, new Set()); params.get(s)!.add(ev.param!); } }
  for (const ev of fn.evs) {
    if (ev.kind !== "A") continue;
    const s = kOfBid.get(ev.to!);
    if (s === undefined || fn.remat.has(ev.v)) continue;
    const a = locAt(fn, ev.v, fn.blocks[ev.k].bend), d = locAt(fn, ev.param!, fn.blocks[s].bpos);
    if (a !== null && d !== null && isReg(a) && isReg(d) && a !== d) copy += ef(fn, ev.k, s);
  }
  for (const k of fn.blocks.map((b) => b.k)) for (const s of lv.succs[k]) for (const v of lv.liveOut[k]) {
    if (!lv.liveIn[s].has(v) || params.get(s)?.has(v)) continue;
    const a = locAt(fn, v, fn.blocks[k].bend), d = locAt(fn, v, fn.blocks[s].bpos);
    if (a !== null && d !== null && isReg(a) && isReg(d) && a !== d) copy += ef(fn, k, s);
  }
  return copy;
}

function twoAddrCopies(fn: Fn): number {
  const ops = new Map<number, number[]>();   // 位置 → 使う値（被演算子の順）
  for (const ev of fn.evs) if (ev.kind === "U") { if (!ops.has(ev.pos)) ops.set(ev.pos, []); ops.get(ev.pos)!.push(ev.v); }
  let n = 0;
  for (const ev of fn.evs) {
    if (ev.kind !== "D" || (ev.op !== OpBin && ev.op !== OpPArith) || !TWO.has(ev.sub!) || ev.fuse === 3) continue;
    if (ev.op === OpPArith && ev.sub! < BFAdd) continue;
    const [a, b] = ops.get(ev.pos) ?? [];
    if (a === undefined || b === undefined) continue;
    const r = locAt(fn, ev.v, ev.pos), la = locAt(fn, a, ev.pos), lb = locAt(fn, b, ev.pos);
    if (r === null || !isReg(r) || la === null || !isReg(la) || la === r) continue;
    if (COMM.has(ev.sub!) && lb !== null && lb === r && a !== b) continue;
    const imm = lb === null || fn.remat.has(b);
    if (ev.op === OpBin && ev.flg === 0 && (ev.sub === BAdd || (ev.sub === BSub && imm))) continue;
    if (ev.op === OpBin && ev.sub === BMul && imm) continue;
    n += freq(fn.blocks[ev.k]);
  }
  return n;
}

export function gap(path: string, name: string, lb = LB) {
  const fn = parse(path, name);
  const lv = liveness(fn);
  const all = fn.blocks.map((b) => b.k);
  const maxf = Math.max(...fn.blocks.map((b) => freq(b)));
  let spillCur = 0, spillLb = 0, wsum = 0, nwin = 0, unproven = 0, skipped = 0;
  const todo: [number[], number][] = windows(fn, lv, all, Math.max(1, maxf / 64)).map((w) => [w, Math.max(1, maxf / 64)]);
  while (todo.length) {
    const [ks, thr] = todo.shift()!;
    const P = build(fn, ks);
    const nvar = [...P.segs.values()].reduce((s, x) => s + x.length, 0);
    if (nvar > MAXVAR) {
      if (thr * 8 > maxf) { skipped++; continue; }
      for (const w of windows(fn, lv, ks, thr * 8)) todo.push([w, thr * 8]);
      continue;
    }
    nwin++;
    for (const k of ks) wsum += freq(fn.blocks[k]) * nins(fn, k);
    const X0 = fromLoc(P, (v, pos) => { const l = locAt(fn, v, pos); return l !== null && isReg(l); });
    const c0 = cost(P, X0);
    spillCur += c0;
    if (!lb) continue;
    if (P.pts.length === 0) { spillLb += c0 === 0 ? 0 : Math.min(c0, lagrange(P, 1).lb); continue; }
    const { X } = lagrange(P, IT);
    const cands = [X0, repair(P, X), repair(P, X0)].filter((x) => !violations(P, x).length);
    cands.sort((x, y) => cost(P, x) - cost(P, y));
    const B = bnb(P, cost(P, cands[0]), cands[0], NODES, Math.min(IT, 60));
    spillLb += Math.min(c0, B.lb);
    if (!B.proven) unproven++;
  }
  const copy = edgeCopies(fn, lv);
  const two = twoAddrCopies(fn);
  const used = new Set<number>();
  for (const p of fn.pieces) if (p.s >= 0 && isReg(p.loc)) { const r = locVal(p.loc); if (Math.floor(fn.head.callee / 2 ** r) % 2 === 1) used.add(r); }
  const save = 2 * used.size * freq(fn.blocks[0]);
  const cur = spillCur + copy + two + save;
  const line = wsum > 0 ? 1000 * (cur - spillLb) / wsum : 0;
  return { name, spillCur, spillLb, copy, two, save, cur, wsum, line, nwin, unproven, skipped };
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const [dir, ...want] = process.argv.slice(2);
  const nm = names(dir);
  console.log(`関数\tspill\t辺のコピー\t2番地\t退避\tウィンドウの重み${LB ? "\tspillの下界\t差の比‰\tウィンドウ（未証明・飛ばし）" : ""}`);
  for (const n of want) {
    const p = nm.get(n);
    if (!p) { console.log(`${n}\t(なし)`); continue; }
    const lb = LB && !NOLB.has(n);
    const r = gap(p, n, lb);
    console.log(`${r.name}\t${r.spillCur}\t${r.copy}\t${r.two}\t${r.save}\t${r.wsum}${!LB ? "" : !lb ? "\t-\t-\t外した" : `\t${Math.round(r.spillLb)}\t${r.line.toFixed(2)}\t${r.nwin}（${r.unproven}・${r.skipped}）`}`);
  }
}
