#!/usr/bin/env bash
# 計測の写し: entry（main.sober）に、task.Ledger の窓の値を stderr へ1行ずつ出す task を足した写しを書く。entry の本体には計測の行を置かない。
#   bench/httparena/ledger.sh <出力の .sober>      写しを書く（同じディレクトリに置くと main.prof もそのまま使える）
# 写しのサーバーは、環境変数 LEDGER_MS（ミリ秒・既定 1000）ごとに
#   ledger maxWait=<ns> waits=<n> shallow=<n> deep=<n> deepWin=<n> swap=<n>
# を stderr へ出す（どれも読むと 0 に戻る窓の値）。ほかの動きは entry と同じ（entry の main を appMain に名前を替えて、その横で走らせる）
set -eu
out=${1:?usage: bench/httparena/ledger.sh <出力の .sober>}
src="$(dirname "$0")/main.sober"
grep -q '^func main() int {$' "$src" || { echo "ledger.sh: main.sober に 'func main() int {' が無い" >&2; exit 1; }
{
    sed 's/^func main() int {$/func appMain() int {/' "$src"
    cat <<'EOF'

// measuring copy (bench/httparena/ledger.sh): the entry runs as appMain beside a task that prints the run queue's window
// values from task.Ledger every LEDGER_MS milliseconds (default 1000)
func ledgerLoop(ms int) error? {
    while true {
        os.Sleep(ms)
        l := task.Ledger()
        io.WriteStderr(bytes("ledger maxWait=${l.maxWait} waits=${l.waits} shallow=${l.parkShallow} deep=${l.parkDeep} deepWin=${l.parkDeepWin} swap=${l.parkSwap}\n"))?
    }
    return nil
}

func main() int {
    ms := numOr(os.Getenv("LEDGER_MS") catch nil, 1000)
    _, se := task.Run((s task.Scope) => {
        _ = task.Spawn(s, () => if ledgerLoop(ms) == nil { 0 } else { 1 })
        rc := appMain()
        stop("the entry returned ${rc}")
        0
    })
    return if se != nil { 1 } else { 0 }
}
EOF
} > "$out"
