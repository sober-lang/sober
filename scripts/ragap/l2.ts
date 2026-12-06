// spillのモデル（L2）: 窓（ブロックの集合）の中で働くGPRの値v × 生きているブロックbに x[v,b] ∈ {reg, mem} を置く。ブロックの中では置き場が変わらない
// （割り当て器が区間を割る点もブロックの頭なので同じ粒度）。レジスタの名前は見ない（reg ↔ regのコピーは0）。
//   費用: memのブロックの中の使用ごとにfreq(b)・mem → regの辺ごとにfreq(辺)（load）・値がどこかでmemなら定義で1回store
//   （窓の外で既にmemなら0）。reg → memの辺は0（spill先は既に正しい）
//   制約: 窓のブロックの中の各点で、regの値の数 ≤ k（点 = ブロックの中で生きる区間の始まり）。呼び出しを跨ぐ値は5本まで
//   境界: 窓の外の置き場は、いまの割り当てに固定
// 下界: 容量の制約のラグランジュ緩和。値ごとの部分問題は二値の劣モジュラ（単項・辺の項・「どこかでmem」のOR項）なので最小カットで厳密に解け、
//   双対の値は最適が証明できなくても下界として正しい。分枝限定は打ち切ったとき、残った節の下界の最小を返す
// freq(辺) = min(freq(前), freq(後)) の近似
import { freq, isReg, locAt, type Fn } from "./radump.ts";
import { liveness, windowOf, type Live } from "./live.ts";

type Seg = { v: number; k: number; a: number; b: number };   // ブロックkの中の生存 [a, b)（位置の2倍の座標）
export type Prob = {
  fn: Fn; lv: Live; ks: number[]; W: Set<number>; vals: number[]; kcap: number;
  segs: Map<number, Seg[]>;                                    // 値 → 窓の中のブロックごとの生存
  pts: { k: number; p: number; vs: number[]; cap?: number }[];  // 容量を越えうる点だけ。cap = 呼び出しの点
  memCost: Map<string, number>;                                 // `${v},${k}` → memのときの中の費用
  edges: { v: number; from: number; to: number; f: number }[];  // 窓の中の辺で、vが両端で生きるもの
  inB: { v: number; k: number; f: number; outsideReg: boolean }[];
  outB: { v: number; k: number; f: number; outsideReg: boolean }[];
  storeF: Map<number, number>;                                  // 値 → どこかでmemのときのstoreの費用
};

const key = (v: number, k: number) => `${v},${k}`;
const ef = (fn: Fn, a: number, b: number) => Math.min(freq(fn.blocks[a]), freq(fn.blocks[b]));

export function build(fn: Fn, ks: number[]): Prob {
  const lv = liveness(fn);
  const w = windowOf(fn, lv, ks);
  const fc = new Map(fn.pieces.filter((p) => p.k === p.v).map((p) => [p.v, p.fcls]));
  const vals = w.vals.filter((v) => fc.get(v) === 0);
  const W = w.W;
  const segs = new Map<number, Seg[]>();
  const memCost = new Map<string, number>();
  for (const v of vals) {
    const us = lv.uses.get(v) ?? [];
    const out: Seg[] = [];
    for (const k of ks) {
      const b = fn.blocks[k];
      const defHere = lv.defK.get(v) === k;
      const lin = lv.liveIn[k].has(v), lout = lv.liveOut[k].has(v);
      const usesHere = us.filter((u) => u.k === k);
      if (!lin && !defHere && usesHere.length === 0) continue;
      const defPos = defHere ? (fn.evs.find((e) => e.kind === "D" && e.v === v)?.pos ?? b.bpos) : b.bpos;
      const s = lin ? b.bpos : defPos;
      const e = lout ? b.bend : Math.max(s, ...usesHere.map((u) => u.pos));
      out.push({ v, k, a: 2 * s, b: e > s ? 2 * e : 2 * s + 1 });
      // mem のときの中の費用: 使用ごとに load（定義の store は storeF で 1 回）
      memCost.set(key(v, k), usesHere.length * freq(b));
    }
    if (out.length) segs.set(v, out);
  }
  const vs = [...segs.keys()];
  // 圧の点
  const pts: Prob["pts"] = [];
  for (const k of ks) {
    const here = vs.flatMap((v) => segs.get(v)!.filter((s) => s.k === k));
    const starts = [...new Set(here.map((s) => s.a))];
    for (const p of starts) {
      const live = here.filter((s) => s.a <= p && p < s.b).map((s) => s.v);
      if (live.length > Number(process.env.RAOPT_K ?? 11)) pts.push({ k, p, vs: live });
    }
    // 呼び出しの点: 跨ぐ値（始まり < 位置 < 終わり。xCrossCallと同じ）は5本まで
    for (const c of fn.cp ?? []) {
      if (c < fn.blocks[k].bpos || c > fn.blocks[k].bend) continue;
      const cross = here.filter((s) => s.a < 2 * c && 2 * c < s.b).map((s) => s.v);
      if (cross.length > 5) pts.push({ k, p: 2 * c + 1, vs: cross, cap: 5 });
    }
  }
  // 窓の中の辺
  const edges: Prob["edges"] = [];
  for (const k of ks) for (const s of lv.succs[k]) {
    if (!W.has(s)) continue;
    for (const v of vs) {
      const a = segs.get(v)!.some((x) => x.k === k), b = segs.get(v)!.some((x) => x.k === s);
      if (a && b && lv.liveOut[k].has(v) && lv.liveIn[s].has(v)) edges.push({ v, from: k, to: s, f: ef(fn, k, s) });
    }
  }
  // 境界（外の置き場はいまの割り当て）
  const inB: Prob["inB"] = [], outB: Prob["outB"] = [];
  for (const [p, k] of w.inE) for (const v of vs) if (lv.liveIn[k].has(v) && lv.liveOut[p].has(v)) {
    const l = locAt(fn, v, fn.blocks[p].bend);
    inB.push({ v, k, f: ef(fn, p, k), outsideReg: l !== null && isReg(l) });
  }
  for (const [k, s] of w.outE) for (const v of vs) if (lv.liveOut[k].has(v) && lv.liveIn[s].has(v)) {
    const l = locAt(fn, v, fn.blocks[s].bpos);
    outB.push({ v, k, f: ef(fn, k, s), outsideReg: l !== null && isReg(l) });
  }
  // storeの費用: 窓の外でvが生きているブロックのどこかで、いまの割り当てがmemなら0（そこで既にstore済み）。そうでなければ定義のブロックのfreq
  const storeF = new Map<number, number>();
  for (const v of vs) {
    let outsideMem = false;
    for (const b of fn.blocks) {
      if (W.has(b.k) || !(lv.liveIn[b.k].has(v) || lv.liveOut[b.k].has(v))) continue;
      const l = locAt(fn, v, b.bpos) ?? locAt(fn, v, b.bend);
      if (l !== null && !isReg(l)) { outsideMem = true; break; }
    }
    const dk = lv.defK.get(v) ?? 0;
    storeF.set(v, outsideMem ? 0 : freq(fn.blocks[dk]));
  }
  return { fn, lv, ks, W, vals: vs, kcap: Number(process.env.RAOPT_K ?? 11), segs, pts, memCost, edges, inB, outB, storeF };
}

// 置き場の割り当て（v → k → reg?）の費用
export function cost(P: Prob, X: Map<string, boolean>): number {
  let c = 0;
  for (const v of P.vals) {
    let anyMem = false;
    for (const s of P.segs.get(v)!) if (!X.get(key(v, s.k))) { c += P.memCost.get(key(v, s.k))!; anyMem = true; }
    for (const e of P.edges) if (e.v === v && !X.get(key(v, e.from)) && X.get(key(v, e.to))) c += e.f;
    for (const b of P.inB) if (b.v === v && !b.outsideReg && X.get(key(v, b.k))) c += b.f;
    for (const b of P.outB) if (b.v === v && !X.get(key(v, b.k)) && b.outsideReg) c += b.f;
    if (anyMem) c += P.storeF.get(v)!;
  }
  return c;
}

export function violations(P: Prob, X: Map<string, boolean>) {
  return P.pts.filter((pt) => pt.vs.filter((v) => X.get(key(v, pt.k))).length > (pt.cap ?? P.kcap));
}

// 最小カット（Dinic）。値1本の部分問題に使う
class Flow {
  n: number; to: number[] = []; cap: number[] = []; head: number[]; nxt: number[] = [];
  constructor(n: number) { this.n = n; this.head = new Array(n).fill(-1); }
  add(u: number, v: number, c: number) {
    this.to.push(v); this.cap.push(c); this.nxt.push(this.head[u]); this.head[u] = this.to.length - 1;
    this.to.push(u); this.cap.push(0); this.nxt.push(this.head[v]); this.head[v] = this.to.length - 1;
  }
  maxflow(s: number, t: number) {
    let f = 0;
    for (;;) {
      const lev = new Array(this.n).fill(-1); lev[s] = 0; const q = [s];
      for (let i = 0; i < q.length; i++) for (let e = this.head[q[i]]; e >= 0; e = this.nxt[e]) if (this.cap[e] > 1e-9 && lev[this.to[e]] < 0) { lev[this.to[e]] = lev[q[i]] + 1; q.push(this.to[e]); }
      if (lev[t] < 0) return f;
      const it = [...this.head];
      const dfs = (u: number, push: number): number => {
        if (u === t) return push;
        for (; it[u] >= 0; it[u] = this.nxt[it[u]]) {
          const e = it[u], v = this.to[e];
          if (this.cap[e] > 1e-9 && lev[v] === lev[u] + 1) { const d = dfs(v, Math.min(push, this.cap[e])); if (d > 0) { this.cap[e] -= d; this.cap[e ^ 1] += d; return d; } }
        }
        return 0;
      };
      for (let d; (d = dfs(s, Infinity)) > 0;) f += d;
    }
  }
  // sの側（到達可能）
  side(s: number) { const seen = new Array(this.n).fill(false); seen[s] = true; const q = [s]; for (let i = 0; i < q.length; i++) for (let e = this.head[q[i]]; e >= 0; e = this.nxt[e]) if (this.cap[e] > 1e-9 && !seen[this.to[e]]) { seen[this.to[e]] = true; q.push(this.to[e]); } return seen; }
}

// 値vの部分問題: 節 = ブロック（sの側 = reg）+ 補助z（sの側 = 「どこかでmem」でない）。点ごとのλをregのときに払う
function solveValue(P: Prob, v: number, lam: Map<string, number>, fix?: Map<string, boolean>): Map<number, boolean> {
  const sg = P.segs.get(v)!;
  const idx = new Map(sg.map((s, i) => [s.k, i]));
  const n = sg.length + 3, S = n - 3, T = n - 2, Z = n - 1;
  const INF = 1e15;
  const G2 = new Flow(n);
  sg.forEach((s, i) => {
    let pen = 0;
    for (const pt of P.pts) if (pt.k === s.k && pt.vs.includes(v)) pen += lam.get(`${pt.k},${pt.p}`) ?? 0;
    let mem = P.memCost.get(key(v, s.k))!;
    for (const b of P.inB) if (b.v === v && b.k === s.k && !b.outsideReg) pen += b.f;
    for (const b of P.outB) if (b.v === v && b.k === s.k && b.outsideReg) mem += b.f;
    const f = fix?.get(key(v, s.k));
    G2.add(S, i, f === true ? INF : mem);
    G2.add(i, T, f === false ? INF : pen);
    G2.add(Z, i, INF);
  });
  for (const e of P.edges) if (e.v === v) G2.add(idx.get(e.to)!, idx.get(e.from)!, e.f);
  // 境界で外がreg・中がmem（入り）と、中がreg・外がmem（出）も「どこかでmem」。前者はiがmemで既にZを引く。後者は外のmemをstoreFの0の判定に任せる
  G2.add(S, Z, P.storeF.get(v)!);
  G2.maxflow(S, T);
  const side = G2.side(S);
  return new Map(sg.map((s, i) => [s.k, side[i]]));
}

export function lagrange(P: Prob, iters: number, fix?: Map<string, boolean>, lam0?: Map<string, number>) {
  const lam = new Map<string, number>(lam0 ?? []);
  let best = -Infinity, bestX: Map<string, boolean> | null = null, bestLam = new Map<string, number>();
  let step = 0;
  const maxC = Math.max(1, ...[...P.memCost.values()]);
  for (let it = 0; it < iters; it++) {
    const X = new Map<string, boolean>();
    for (const v of P.vals) for (const [k, r] of solveValue(P, v, lam, fix)) X.set(key(v, k), r);
    // 双対の値 = Σ 値の費用（λの項を含む）− Σ λ k
    let dual = cost(P, X);
    for (const pt of P.pts) {
      const l = lam.get(`${pt.k},${pt.p}`) ?? 0;
      dual += l * (pt.vs.filter((v) => X.get(key(v, pt.k))).length - (pt.cap ?? P.kcap));
    }
    if (dual > best) { best = dual; bestX = X; bestLam = new Map(lam); }
    step = (lam0 ? maxC / 4 : maxC) / (1 + it) ** 0.7;
    for (const pt of P.pts) {
      const g = pt.vs.filter((v) => X.get(key(v, pt.k))).length - (pt.cap ?? P.kcap);
      const id = `${pt.k},${pt.p}`;
      lam.set(id, Math.max(0, (lam.get(id) ?? 0) + step * g / Math.max(1, pt.vs.length)));
    }
  }
  return { lb: best, X: bestX!, lam: bestLam };
}

// 修復: 違反の点から、memにしたときの増分の小さい値をmemへ移し、空きのある所へregを戻す
export function repair(P: Prob, X0: Map<string, boolean>, fix?: Map<string, boolean>): Map<string, boolean> {
  const X = new Map(X0);
  for (let guard = 0; guard < 10000; guard++) {
    const vio = violations(P, X);
    if (!vio.length) break;
    const pt = vio[0];
    const base = cost(P, X);
    let bestV = -1, bestD = Infinity;
    for (const v of pt.vs) {
      if (!X.get(key(v, pt.k)) || fix?.get(key(v, pt.k)) === true) continue;
      X.set(key(v, pt.k), false);
      const d = cost(P, X) - base;
      X.set(key(v, pt.k), true);
      if (d < bestD) { bestD = d; bestV = v; }
    }
    if (bestV < 0) return X; // 固定で直せない
    X.set(key(bestV, pt.k), false);
  }
  // 戻す（局所改善。1つずつregにして、得で違反しないもの）
  for (let pass = 0; pass < 3; pass++) {
    let improved = false;
    for (const v of P.vals) for (const s of P.segs.get(v)!) {
      const kk = key(v, s.k);
      if (X.get(kk) || fix?.get(kk) === false) continue;
      const base = cost(P, X);
      X.set(kk, true);
      if (violations(P, X).length || cost(P, X) >= base) X.set(kk, false); else improved = true;
    }
    if (!improved) break;
  }
  return X;
}

// 分枝限定: 緩和の解で最も違反の大きい点の、regの値のうち「memにしたときの中の費用」が最も大きいものを分ける
export function bnb(P: Prob, ub0: number, X0: Map<string, boolean>, maxNodes: number, iters: number) {
  let ub = ub0, bestX = X0, nodes = 0, pruned = 0, open = 0;
  const root = lagrange(P, iters);
  let rootLb = root.lb;
  const stack: { fix: Map<string, boolean>; lam: Map<string, number> }[] = [{ fix: new Map(), lam: root.lam }];
  let globalLb = Infinity; // 打ち切ったときに残った節の下界の最小
  while (stack.length) {
    if (nodes >= maxNodes) { for (const nd of stack) globalLb = Math.min(globalLb, lagrange(P, 30, nd.fix, nd.lam).lb); open += stack.length; break; }
    const nd = stack.pop()!;
    nodes++;
    const r = nodes === 1 ? root : lagrange(P, iters, nd.fix, nd.lam);
    if (r.lb >= ub - 1e-6) { pruned++; continue; }
    const XR = repair(P, r.X, nd.fix);
    if (!violations(P, XR).length) { const c = cost(P, XR); if (c < ub) { ub = c; bestX = XR; } }
    const vio = violations(P, r.X);
    let pt: Prob["pts"][number] | undefined, cand: number[] = [];
    if (vio.length) {
      pt = vio.sort((a, b) => b.vs.filter((v) => r.X.get(key(v, b.k))).length - a.vs.filter((v) => r.X.get(key(v, a.k))).length)[0];
      cand = pt.vs.filter((v) => r.X.get(key(v, pt!.k)) && nd.fix.get(key(v, pt!.k)) === undefined);
    } else {
      // 緩和の解が実行可能: 費用が下界と一致すれば最適。でなければλ > 0で余りのある点（相補性の破れ）のmemの値で分ける
      const c = cost(P, r.X);
      if (c < ub) { ub = c; bestX = r.X; }
      if (c <= r.lb + 1e-6) continue;
      const slack = P.pts.filter((q) => (r.lam.get(`${q.k},${q.p}`) ?? 0) > 1e-9 && q.vs.filter((v) => r.X.get(key(v, q.k))).length < (q.cap ?? P.kcap))
        .sort((a, b) => (r.lam.get(`${b.k},${b.p}`) ?? 0) - (r.lam.get(`${a.k},${a.p}`) ?? 0));
      for (const q of slack) { cand = q.vs.filter((v) => !r.X.get(key(v, q.k)) && nd.fix.get(key(v, q.k)) === undefined); if (cand.length) { pt = q; break; } }
    }
    if (!pt || !cand.length) { open++; globalLb = Math.min(globalLb, r.lb); continue; } // 分けられない節は未証明として残す
    const v = cand.sort((a, b) => P.memCost.get(key(b, pt!.k))! - P.memCost.get(key(a, pt!.k))!)[0];
    const kk = key(v, pt.k);
    stack.push({ fix: new Map([...nd.fix, [kk, true]]), lam: r.lam });
    stack.push({ fix: new Map([...nd.fix, [kk, false]]), lam: r.lam });
  }
  const lb = open ? Math.min(globalLb, ub) : ub;
  return { ub, lb: Math.max(lb, rootLb), bestX, nodes, pruned, proven: open === 0 };
}

// 置き場の写像からのX
export function fromLoc(P: Prob, regOf: (v: number, pos: number) => boolean): Map<string, boolean> {
  const X = new Map<string, boolean>();
  // 区間の始まりの位置（2倍の座標 → 位置）で引く。ブロックの中で生まれて死ぬ一時値は、ブロックの頭にも終わりにも居ない
  for (const v of P.vals) for (const s of P.segs.get(v)!) X.set(key(v, s.k), regOf(v, s.a >> 1));
  return X;
}

