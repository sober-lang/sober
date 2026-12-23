// 線（上限値の表 bench/ratchet.txt・scripts/framestat.list・scripts/ragap.list）の取り直し。いまの木の鍵に当たるゲートの記録の実測（gatememo.ts meas）から、
// 越えた線を標準の規則で引き直す。ゲートを走らせた後に、ゲートの外で明示に呼ぶ（ゲートの実行中は木を書き換えない）。
//
//   node scripts/ratchet.ts retake [--approve] [--tighten] [--dry-run] [ゲート…]   （ゲートの指定なし = scripts/gatedeps.txt の @lines の全部）
//
// 規則（線の種類ごと — 各ゲートの冒頭の注と同じ）:
//   bench/ratchet.txt の srv/* と ring/* の ireq = 実測 + 2・srv/* の hot64 = 実測・ほかの行 = 実測 × 1.005
//   scripts/framestat.list・scripts/ragap.list = 実測 × 1.01
//   どれも線の小数の桁に切り上げる
// 越えが2%を超える線（実測 > 上限 × 1.02）は書き換えず「要承認」として出し、終了1。--approve のときだけ書き換える（人間の承認を得た後）。
// 取り直した行の直前に、決まった形のコメントを1行足す。標準出力の終わりに、コミットメッセージの内訳の下書きを出す。
// 下がった線: 実測を同じ規則で引いた値が、いまの線 × (1 − TIGHTEN_GAP) より低い行を「締め直しの候補」として一覧に出す（線が実測より高いと、その差の分の退行が鳴らない）。
// 書き換えは --tighten のときだけ（人間が一覧を見て決めた後）。線の直前の注の行に「# tighten: no <理由>」がある行は候補に出さない（版ごとに動く行）。peak RSS の線は、同じ記録の命令が前に線を決めたときより下がっていなければ候補にしない（揺れで締めない）。
// peak RSS の線（下の RSS_PAIR）は、同じ記録の命令の実測が、前にその線を決めたときの命令（取り直しのコメントの「命令 X」）より増えていなければ上げない
// （stages の peak RSS は2回取って低い方でも、命令が同じコミットで 5 MB 前後動く — × 1.005 の余白と同じ幅で、引き上げが続く形になっていた。report-bld-216）。
// 上げたときは、コメントに今の命令を残す（次の取り直しの比べる先）
import { execFileSync } from "node:child_process";
import * as fs from "node:fs";
import * as path from "node:path";

const ROOT = path.resolve(path.dirname(new URL(import.meta.url).pathname), "..");
const NUM = /^-?\d+(\.\d+)?$/;
const APPROVE_OVER = 0.02;
const TIGHTEN_GAP = 0.01; // 締め直しの候補 = 規則で引いた値が線より 1% を越えて低い行（規則の余白〔× 1.005・+2〕より大きい差だけ）
// peak RSS の線 → 同じゲートの記録の命令の線（RSS の引き上げは命令が増えたときだけ）
const RSS_PAIR: Record<string, string> = { "bench/ratchet.txt self/build3 rss": "self/build3 inst" };

type Meas = { gate: string; commit: string; ec: number; file: string; item: string; col: string; v: number; vs: string };

function rule(file: string, item: string, col: string): { name: string; f: (v: number) => number } {
    if (file === "scripts/framestat.list" || file === "scripts/ragap.list") return { name: "実測 × 1.01", f: (v) => v * 1.01 };
    if (/^(srv|ring)\//.test(item) && col === "ireq") return { name: "実測 + 2", f: (v) => v + 2 };
    if (/^srv\//.test(item) && col === "hot64") return { name: "実測", f: (v) => v };
    if (item === "check/httparena" && col === "rss") return { name: "実測 × 1.10", f: (v) => v * 1.1 };
    return { name: "実測 × 1.005", f: (v) => v * 1.005 };
}
const decimals = (s: string) => (s.includes(".") ? s.split(".")[1].length : 0);
function ceilTo(x: number, d: number): string {
    const p = 10 ** d;
    return (Math.ceil(x * p - 1e-9) / p).toFixed(d);
}

function readMeas(gates: string[]): Meas[] {
    const out = execFileSync("node", ["--experimental-strip-types", path.join(ROOT, "scripts/gatememo.ts"), "meas", ...gates], {
        encoding: "utf8", env: { ...process.env, NODE_NO_WARNINGS: "1" }, stdio: ["ignore", "pipe", "inherit"], maxBuffer: 1 << 26,
    });
    return out.split("\n").filter(Boolean).map((l) => {
        const [gate, commit, ec, file, item, col, vs] = l.split(" ");
        return { gate, commit, ec: Number(ec), file, item, col, v: Number(vs), vs };
    });
}

function retake(args: string[]): number {
    const approve = args.includes("--approve"), dry = args.includes("--dry-run"), tighten = args.includes("--tighten");
    const gates = args.filter((a) => !a.startsWith("--"));
    const meas = readMeas(gates);
    const date = new Date().toLocaleString("sv").slice(0, 10);
    const files = new Map<string, string[]>();
    const lines = (f: string) => {
        if (!files.has(f)) files.set(f, fs.readFileSync(path.join(ROOT, f), "utf8").split("\n"));
        return files.get(f)!;
    };
    const done: string[] = [], held: string[] = [], slack: string[] = [], tightened: string[] = [];
    let kept = 0;
    const seen = new Set<string>();
    for (const m of meas) {
        const k = `${m.file} ${m.item} ${m.col}`;
        if (seen.has(k)) continue;
        seen.add(k);
        const ls = lines(m.file);
        // ratchet_cmp と同じ行 = 項目と欄が一致する最初のコメントでない行
        const i = ls.findIndex((l) => { const r = l.trim().split(/\s+/); return !l.trim().startsWith("#") && r[0] === m.item && r[1] === m.col; });
        if (i < 0) { held.push(`${k}: 線の行が無い（実測 ${m.vs} — 行を足すのは人間が決める）`); continue; }
        const r = ls[i].trim().split(/\s+/);
        const old = r[2];
        if (!NUM.test(old)) { held.push(`${k}: 上限が数でない（${old}）`); continue; }
        if (!(m.v > Number(old))) {
            const ru = rule(m.file, m.item, m.col);
            const nw = ceilTo(ru.f(m.v), decimals(old));
            if (!(Number(nw) < Number(old) * (1 - TIGHTEN_GAP))) continue;
            // 線の直前の注の行に「# tighten: no」があれば候補に出さない（版ごとに動く行 — irtext・lltext の maxfile など）
            let keep = false;
            for (let j = i - 1; j >= 0 && ls[j].trim().startsWith("#"); j--) if (/^#\s*tighten:\s*no\b/.test(ls[j].trim())) { keep = true; break; }
            if (keep) { kept++; continue; }
            const pair = RSS_PAIR[k];
            if (pair !== undefined) {
                const mi = meas.find((x) => x.gate === m.gate && x.commit === m.commit && x.file === m.file && x.item === pair.split(" ")[0] && x.col === pair.split(" ")[1]);
                let prev: number | undefined;
                for (let j = i - 1; j >= 0 && ls[j].trim().startsWith("#"); j--) {
                    const c = ls[j].match(/命令 ([\d.]+)/);
                    if (c) { prev = Number(c[1]); break; }
                }
                if (mi === undefined || prev === undefined || !(mi.v < prev)) continue;
            }
            const pct = ((1 - m.v / Number(old)) * 100).toFixed(2);
            const what = `${m.file} ${m.item} ${m.col} ${old} → ${nw}（実測 ${m.vs}・線より −${pct}%・${ru.name}・${m.gate} の ${m.commit.slice(0, 9)} の記録）`;
            if (!tighten) { slack.push(what); continue; }
            let n = 0;
            ls[i] = ls[i].replace(/(\S+)/g, (t) => (n++ === 2 ? nw : t));
            ls.splice(i, 0, `# ${date} 締め直し（scripts/ratchet.ts retake --tighten・${ru.name}）: ${m.item} ${m.col} ${old} → ${nw}（実測 ${m.vs}・−${pct}%）`);
            tightened.push(what);
            continue;
        }
        const over = m.v / Number(old) - 1;
        const ru = rule(m.file, m.item, m.col);
        const nw = ceilTo(ru.f(m.v), decimals(old));
        const pct = (over * 100).toFixed(2);
        const what = `${m.file} ${m.item} ${m.col} ${old} → ${nw}（実測 ${m.vs}・超え +${pct}%・${ru.name}・${m.gate} の ${m.commit.slice(0, 9)} の記録）`;
        const pair = RSS_PAIR[k];
        let instNote = "";
        if (pair !== undefined) {
            const mi = meas.find((x) => x.gate === m.gate && x.commit === m.commit && x.file === m.file && x.item === pair.split(" ")[0] && x.col === pair.split(" ")[1]);
            // 前にこの線を決めたときの命令（線の直前のコメントの列で、いちばん近い「命令 X」）
            let prev: number | undefined;
            for (let j = i - 1; j >= 0 && ls[j].trim().startsWith("#"); j--) {
                const c = ls[j].match(/命令 ([\d.]+)/);
                if (c) { prev = Number(c[1]); break; }
            }
            if (mi === undefined) { held.push(`${k}: 同じ記録に ${pair} の実測が無い（命令が動いたか分からないので上げない）`); continue; }
            if (prev !== undefined && !(mi.v > prev)) { held.push(`${k}: 命令が動いていない（${pair} ${mi.vs} ≤ 前に線を決めたときの ${prev}）— peak RSS の揺れの見込みで上げない（実測 ${m.vs} > ${old}）`); continue; }
            instNote = `・命令 ${mi.vs}`;
        }
        if (over > APPROVE_OVER && !approve) { held.push(`要承認 ${what}`); continue; }
        // 値の列だけを置き換える（行の残りの空白・ref の印はそのまま）
        let n = 0;
        ls[i] = ls[i].replace(/(\S+)/g, (t) => (n++ === 2 ? nw : t));
        ls.splice(i, 0, `# ${date} 取り直し（scripts/ratchet.ts retake・${ru.name}・${over > APPROVE_OVER ? "承認済み" : "事後承認"}）: ${m.item} ${m.col} ${old} → ${nw}（実測 ${m.vs}・+${pct}%${instNote}）`);
        done.push(what);
    }
    if (!dry) for (const [f, ls] of files) if ([...done, ...tightened].some((d) => d.startsWith(`${f} `))) fs.writeFileSync(path.join(ROOT, f), ls.join("\n"));
    console.log(`ratchet retake: ${meas.length} measurements, ${done.length} lines retaken${dry ? " (dry run — not written)" : ""}, ${held.length} held`);
    for (const h of held) console.log(`  held: ${h}`);
    if (slack.length || kept) {
        console.log(`ratchet retake: ${slack.length} lines are below the rule by more than ${TIGHTEN_GAP * 100}% — candidates to tighten (written only with --tighten)${kept ? ` · ${kept} lines kept by # tighten: no` : ""}:`);
        for (const s of slack) console.log(`  slack: ${s}`);
    }
    if (tightened.length) {
        console.log("\n-- commit message draft (tightened) --");
        console.log("上限値の締め直し（scripts/ratchet.ts retake --tighten）:");
        for (const d of tightened) console.log(`- ${d}`);
    }
    if (done.length) {
        console.log("\n-- commit message draft --");
        console.log(`上限値の取り直し（scripts/ratchet.ts retake・${over2(done) ? "2%超を含む — 承認済み" : "事後承認を求める"}）:`);
        for (const d of done) console.log(`- ${d}`);
    }
    return held.some((h) => h.startsWith("要承認")) ? 1 : 0;
}
const over2 = (done: string[]) => done.some((d) => { const m = d.match(/超え \+([\d.]+)%/); return m !== null && Number(m[1]) > APPROVE_OVER * 100; });

const [cmd, ...rest] = process.argv.slice(2);
switch (cmd) {
    case "retake": process.exit(retake(rest));
    default: console.error("usage: ratchet.ts retake [--approve] [--dry-run] [gate…]"); process.exit(2);
}
