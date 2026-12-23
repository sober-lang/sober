// core-json の出力（標準入力）から、`check --emit=kindshape` と同じ形を作る（scripts/kindinfer.sh が使う）:
// kinds の配列と型変数の kd の中の旗を全部 false にし、改行を除く。--emit=kindshape は core-json と同じ脱糖と検査を回し、kind の書き方だけが違う
let s = "";
process.stdin.setEncoding("utf8");
process.stdin.on("data", (c: string) => (s += c)).on("end", () => {
    const off = (m: string) => m.replace(/true/g, "false");
    process.stdout.write(s.replace(/"kinds":\[[^\]]*\]/g, off).replace(/"kd":\{[^}]*\}/g, off).replace(/\n/g, ""));
});
