// ブロック単位の生存（SSAのlive-in / live-outの不動点）と、窓の中で働く値
import type { Fn } from "./radump.ts";

export type Live = {
  kOfBid: Map<number, number>;
  preds: number[][]; succs: number[][];          // 吐く順のkで
  liveIn: Set<number>[]; liveOut: Set<number>[];
  defK: Map<number, number>;                     // 値 → 定義のブロックk（関数の引数は0）
  uses: Map<number, { k: number; pos: number; kind: string }[]>; // 値 → 使用（U / UF / T / A）
};

export function liveness(fn: Fn): Live {
  const n = fn.blocks.length;
  const kOfBid = new Map(fn.blocks.map((b) => [b.bid, b.k]));
  const succs = fn.blocks.map((b) => b.succ.map((s) => kOfBid.get(s)!).filter((x) => x !== undefined));
  const preds: number[][] = Array.from({ length: n }, () => []);
  succs.forEach((ss, k) => ss.forEach((s) => preds[s].push(k)));
  const defK = new Map<number, number>();
  const uses = new Map<number, { k: number; pos: number; kind: string }[]>();
  const useIn: Set<number>[] = Array.from({ length: n }, () => new Set());
  for (const ev of fn.evs) {
    if (ev.kind === "D") { if (!defK.has(ev.v)) defK.set(ev.v, ev.k); continue; }
    if (ev.kind === "UG") continue; // 融合したgepの値（区間を持たない）
    if (!uses.has(ev.v)) uses.set(ev.v, []);
    uses.get(ev.v)!.push({ k: ev.k, pos: ev.pos, kind: ev.kind });
  }
  for (const [v, us] of uses) for (const u of us) if (defK.get(v) !== u.k) useIn[u.k].add(v);
  // 定義のブロックの中の使用は上向きに露出しない（SSAなので定義が先）。ループの頭の仮引数も頭で定義され、頭の中の使用は定義の後
  const liveIn: Set<number>[] = useIn.map((s) => new Set(s));
  const liveOut: Set<number>[] = Array.from({ length: n }, () => new Set());
  let changed = true;
  while (changed) {
    changed = false;
    for (let k = n - 1; k >= 0; k--) {
      for (const s of succs[k]) for (const v of liveIn[s]) {
        // 行き先の仮引数は行き先で定義（辺の実引数Aは前任の使用として数え済み）
        if (defK.get(v) === s) continue;
        if (!liveOut[k].has(v)) { liveOut[k].add(v); changed = true; }
      }
      for (const v of liveOut[k]) if (defK.get(v) !== k && !liveIn[k].has(v)) { liveIn[k].add(v); changed = true; }
    }
  }
  return { kOfBid, preds, succs, liveIn, liveOut, defK, uses };
}

// 窓（kの集合）の中で働く値（生きている・定義される）と境界の辺
export function windowOf(fn: Fn, lv: Live, ks: number[]) {
  const W = new Set(ks);
  const vals = new Set<number>();
  for (const k of ks) {
    for (const v of lv.liveIn[k]) vals.add(v);
    for (const v of lv.liveOut[k]) vals.add(v);
  }
  for (const [v, k] of lv.defK) if (W.has(k)) vals.add(v);
  for (const [v, us] of lv.uses) for (const u of us) if (W.has(u.k)) vals.add(v);
  // 区間を持たない値（remat・融合したgep）は圧に入らない
  const inPiece = new Set(fn.pieces.filter((p) => p.s >= 0).map((p) => p.v));
  const live = [...vals].filter((v) => inPiece.has(v) && !fn.remat.has(v) && !fn.fold.has(v));
  const inE: [number, number][] = [], outE: [number, number][] = [];
  for (const k of ks) {
    for (const p of lv.preds[k]) if (!W.has(p)) inE.push([p, k]);
    for (const s of lv.succs[k]) if (!W.has(s)) outE.push([k, s]);
  }
  return { W, vals: live, inE, outE };
}

