// ctcls: 定数時間の関数の条件分岐の比べを、オペランドの葉まで分類する（ctcheck.sh の --regen の前の確かめ・負例の自己検査）。
//   node --experimental-strip-types scripts/ctcls.ts <IRのファイル（関数の展開の直後 — --emit=elf --passes --stop-after=inline --dump-ir）> <関数名…>
// 関数ごとに condbr の比べを引き、オペランドを定義・ブロックの引数（入る値の全部）を通って葉までたどる。葉の種類:
//   const（定数）・arg（関数の実引数の語）・hdr（列のヘッダの語・構造体の語 — 番地 + 定数の語の読み）・meta（rt の大域とその表 — 根が wkaddr / global の番地の読み）・call（呼び出しの結果）・addr（番地）・depth・
//   byte（1バイトの読み — 列の中身）・elem（番地 + 変数の添字の先の語の読み — 列の中身の語）
// byte か elem の葉を持つ比べがあれば、その比べを出して終了コード 1（CTCLS_COUNTS=1 なら関数ごとに「count 関数 本数」の行も出す）。IR に無い関数は名前を出して飛ばす（終了コードに数えない）。
// 限り: 整数の実引数（arg）は秘密かどうかを見分けない（@main.negSelectIf の形は捕まえない — analyzer の範囲）
const fs = require('fs');
// rt の管理の大域（taskの記述子・regionの表・スロットの表）。ここから定数の位置で読んだポインタの先の、定数の位置の欄も meta にする
const RT_DESC = new Set(['@rt.task', '@rt.meta', '@rt.slots']);
const [file, ...fns] = process.argv.slice(2);
const text: string = fs.readFileSync(file, 'utf8');
let bad = 0;
for (const fn of fns) {
  const start = text.indexOf(`\nfunc ${fn}(`);
  if (start < 0) { console.log(`ctcls: ${fn}: not in the IR (skipped)`); continue; }
  const body = text.slice(start + 1, text.indexOf('\n}\n', start + 1));
  const lines = body.split('\n');
  const def = new Map<string, string>();
  const params = new Map<string, string[]>();
  const bparam = new Map<string, string[]>();
  for (const l of lines) {
    const m = l.match(/^(b\d+)\((.*)\):$/);
    if (m) { const ps = m[2].split(',').map(x => x.trim().split(' ')[0]); bparam.set(m[1], ps); for (const p of ps) params.set(p, []); continue; }
    const d = l.match(/^\s+(%\d+) = (.*)$/);
    if (d) def.set(d[1], d[2]);
  }
  for (const l of lines) {
    if (/^b\d+\(/.test(l)) continue;
    for (const m of l.matchAll(/(b\d+)\(([^)]*)\)/g)) {
      const ps = bparam.get(m[1]); if (!ps) continue;
      m[2].split(',').map(x => x.trim()).forEach((a, i) => { if (ps[i]) params.get(ps[i])!.push(a); });
    }
  }
  // 番地の根（gep・add・itop・ptoi を遡った先）が rt の大域（wkaddr・global）か — region の表を深度で添字する読み（btip・bump）は rt の表
  const rootGlobal = (v: string): boolean => { for (let k = 0; k < 16; k++) { const r = def.get(v); if (!r) return false; if (/^(wkaddr|globaladdr|global) /.test(r)) return true; const g = r.match(/^(?:gep\.(?:word|byte)|add|itop|ptoi) (%\d+)/); if (!g) return false; v = g[1]; } return false; };
  const isConst = (v: string) => !v.startsWith('%') || (def.get(v) ?? '').startsWith('const');
  // rt の記述子の欄の読み: 番地が「RT_DESC の大域から定数の位置で読んだポインタ」+ 定数の位置（taskの記述子のスタックの境界・regionの表の上限など）。
  // たどるのは定数の添字の gep・定数の add・itop・ptoi だけで、ポインタの読みは1回まで（記述子が指す先の列の中身は含めない）
  const constChain = (v: string): string | null => {
    for (let k = 0; k < 16; k++) {
      const r = def.get(v); if (!r) return null;
      if (/^(wkaddr|load\S*) /.test(r)) return v;
      const g = r.match(/^(?:gep\.(?:word|byte)|add) (%\d+), (\S+)$/);
      if (g) { if (!isConst(g[2])) return null; v = g[1]; continue; }
      const c = r.match(/^(?:itop|ptoi) (%\d+)$/); if (!c) return null; v = c[1];
    }
    return null;
  };
  const rtGlobal = (v: string | null): boolean => { const m = v === null ? null : (def.get(v) ?? '').match(/^wkaddr (@\S+)$/); return !!m && RT_DESC.has(m[1]); };
  const rtDesc = (addr: string): boolean => {
    const b = constChain(addr); if (b === null) return false;
    if (rtGlobal(b)) return true;
    const m = def.get(b)!.match(/^load\S* (%\d+)\[\d+\]$/);
    return !!m && rtGlobal(constChain(m[1]));
  };
  const leaves = (v: string, seen: Set<string>): Set<string> => {
    const out = new Set<string>();
    if (seen.has(v)) return out; seen.add(v);
    if (!v.startsWith('%')) { out.add('const'); return out; }
    if (params.has(v)) { for (const a of params.get(v)!) for (const x of leaves(a, seen)) out.add(x); return out; }
    const r = def.get(v); if (r === undefined) { out.add('arg'); return out; }
    const op = r.split(' ')[0];
    if (op === 'const') { out.add('const'); return out; }
    if (op.startsWith('load')) { const m = r.match(/^load\S* (%\d+)\[\d+\]$/); if (m && rtDesc(m[1])) { out.add('meta'); return out; } }
    if (/^load(8|\.u8|\.i8)/.test(op)) { out.add('byte'); return out; }
    if (op.startsWith('load')) {
      const m = r.match(/^load\S* (%\d+)\[(\d+)\]/);
      if (!m) { out.add('elem'); return out; }
      const base = def.get(m[1]) ?? '';
      if (rootGlobal(m[1]) || base.startsWith('wkaddr') || base.startsWith('globaladdr') || base.startsWith('global')) { out.add('meta'); return out; }
      const g = base.match(/^gep\.(word|byte) (%\d+), (\S+)/);
      if (g) { out.add(g[1] === 'word' && isConst(g[3]) ? 'hdr' : 'elem'); return out; }
      out.add(base.startsWith('itop') || base.startsWith('add') ? 'elem' : 'hdr'); return out;
    }
    if (op === 'call') { out.add('call'); return out; }
    if (op === 'slotaddr' || op === 'wkaddr' || op === 'globaladdr' || op.startsWith('region.')) { out.add(op === 'region.depth' ? 'depth' : 'addr'); return out; }
    for (const a of r.slice(op.length).split(/[ ,]+/).filter(x => x.startsWith('%'))) for (const x of leaves(a, seen)) out.add(x);
    if (out.size === 0) out.add('const');
    return out;
  };
  // 値の範囲 [lo, hi]（分からなければ null）。1バイトの読み = 0〜255・定数・and / or / xor / シフト / 足し算 / 引き算を追う。ブロックの引数は入る値の範囲の和（循環は null）
  const BIG = 2 ** 62;
  const rangeOf = (v: string, seen: Set<string>): [number, number] | null => {
    if (!v.startsWith('%')) { const c = Number(v); return Number.isFinite(c) ? [c, c] : null; }
    if (seen.has(v)) return null;
    const s2 = new Set(seen); s2.add(v);
    if (params.has(v)) {
      const ins = params.get(v)!; if (ins.length === 0) return null;
      let lo = BIG, hi = -BIG;
      for (const a of ins) { const r = rangeOf(a, s2); if (!r) return null; lo = Math.min(lo, r[0]); hi = Math.max(hi, r[1]); }
      return [lo, hi];
    }
    const r = def.get(v); if (r === undefined) return null;
    const op = r.split(' ')[0];
    const args = r.slice(op.length).split(',').map(x => x.trim()).filter(Boolean);
    if (op === 'const') { const c = Number(args[0]); return Number.isFinite(c) ? [c, c] : null; }
    if (/^load(8|\.u8)/.test(op)) return [0, 255];
    const A = () => rangeOf(args[0], s2), B = () => rangeOf(args[1], s2);
    const pow2 = (h: number) => { let m = 1; while (m <= h) m *= 2; return m - 1; };
    if (op === 'and_' || op === 'and') { const a = A(), b = B(); if (a && a[0] >= 0 && b && b[0] >= 0) return [0, Math.min(a[1], b[1])]; if (a && a[0] >= 0) return [0, a[1]]; if (b && b[0] >= 0) return [0, b[1]]; return null; }
    if (op === 'or_' || op === 'or' || op === 'xor') { const a = A(), b = B(); if (a && b && a[0] >= 0 && b[0] >= 0) return [0, pow2(Math.max(a[1], b[1]))]; return null; }
    if (op === 'sar' || op === 'shr') { const a = A(), b = B(); if (a && b && a[0] >= 0 && b[0] === b[1] && b[0] >= 0 && b[0] < 63) return [Math.floor(a[0] / 2 ** b[0]), Math.floor(a[1] / 2 ** b[0])]; return null; }
    if (op === 'shl') { const a = A(), b = B(); if (a && b && a[0] >= 0 && b[0] === b[1] && b[0] >= 0 && a[1] * 2 ** b[0] < BIG) return [a[0] * 2 ** b[0], a[1] * 2 ** b[0]]; return null; }
    if (op === 'add') { const a = A(), b = B(); return a && b && Math.abs(a[1]) + Math.abs(b[1]) < BIG ? [a[0] + b[0], a[1] + b[1]] : null; }
    if (op === 'sub') { const a = A(), b = B(); return a && b && Math.abs(a[1]) + Math.abs(b[0]) < BIG ? [a[0] - b[1], a[1] - b[0]] : null; }
    return null;
  };
  // 比べの結果が範囲だけで決まるか（どの入力でも同じ向き）
  const decided = (op: string, a: [number, number] | null, b: [number, number] | null): boolean => {
    if (!a || !b) return false;
    const u = op.startsWith('u'); if (u && (a[0] < 0 || b[0] < 0)) return false;
    const o = u ? op.slice(1) : op;
    if (o === 'lt' || o === 'ge') return a[1] < b[0] || a[0] >= b[1];
    if (o === 'gt' || o === 'le') return a[0] > b[1] || a[1] <= b[0];
    if (o === 'eq' || o === 'ne') return a[1] < b[0] || a[0] > b[1] || (a[0] === a[1] && b[0] === b[1]);
    return false;
  };
  let n = 0, nb = 0, nd = 0;
  for (const l of lines) {
    const m = l.match(/^\s+condbr (%\d+),/); if (!m) continue;
    const c = def.get(m[1]) ?? '?'; const op = c.split(' ')[0];
    const lv = c.slice(op.length).split(',').map(x => x.trim()).filter(Boolean).map(o => [...leaves(o, new Set())].sort().join('+'));
    n++;
    if (!lv.some(x => /byte|elem/.test(x))) continue;
    const ops = c.slice(op.length).split(',').map(x => x.trim()).filter(Boolean);
    if (ops.length === 2 && decided(op, rangeOf(ops[0], new Set()), rangeOf(ops[1], new Set()))) { nd++; if (process.env.CTCLS_VERBOSE) console.log(`ctcls: ${fn}: ${m[1]} = ${c} — decided by the value range`); continue; }
    nb++; console.log(`ctcls: ${fn}: ${m[1]} = ${c} — leaves {${lv.join('} {')}}`);
  }
  if (nb > 0) bad++;
  if (process.env.CTCLS_COUNTS) console.log(`count ${fn} ${nb}`);
  if (process.env.CTCLS_VERBOSE) console.log(`ctcls: ${fn}: ${n} compares, ${nb} read the contents, ${nd} decided by the value range`);
}
process.exit(bad > 0 ? 1 : 0);
