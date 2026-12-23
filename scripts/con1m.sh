#!/usr/bin/env bash
# 接続の種目（connections-1m）を本家と同じ形で1回測り、測った値の記録（bench-vals.tsv・scripts/benchvals.ts rec）へ足す。
#   scripts/con1m.sh <サーバーのELF> <その版のcommit（40桁）> [回の番号（既定1）]
# 本家の形 = 本家の scripts/lib/tools/gcannon.sh の connections-1m と _gcannon_hold_run（conn_hold.py）: 1024本から10万本ずつ100万本まで増やし
#   （--ramp・--ramp-p99 1s・--ramp-tries 3）、rate 250000・addr-span 32・connect-limit 64・settle 5s・窓 10s・warmup-max 60s。
#   conn_hold.py は本家の作業コピー（$HTTPARENA_UPSTREAM・既定 ~/projects/httparena-upstream）のものを使う。gcannon は podman のイメージ（$GCANNON_IMAGE・0.12.0 以上）
# 本家と違うところ（記録の form に書く）: CPU はサーバー 0-7,16-23・客 8-15,24-31（本家は128スレッドの機械でサーバーに 0-31,64-95）。
#   podman は rootless（cgroupfs）で --cpuset-cpus が効かないので taskset で縛る
# サーバーは自分の cgroup の親の下に作る1回ごとの cgroup で起こし、conn_hold.py に cpu.stat を渡す（窓のサーバーCPUとメモリーを本家と同じ数え方で取る）。
# 記録の欄: rps・held（保った本数）・conns（目標の本数）・mem_kib（窓のサーバーのメモリー）・cpu_usec（窓のサーバーCPU）・n（窓の要求の数）・p50・p99
# 排他の枠で回す（約5分）: .pair/tools/gq.sh --excl -t 10 <レーン> scripts/con1m.sh …
set -u
cd "$(dirname "$0")/.."
[ $# -ge 2 ] || { echo "usage: scripts/con1m.sh <サーバーのELF> <commit40> [回の番号]" >&2; exit 2; }
ELF=$1 COMMIT=$2 REP=${3:-1}
[[ "$COMMIT" =~ ^[0-9a-f]{40}$ ]] || { echo "con1m: commit は40桁で書く: $COMMIT" >&2; exit 2; }
UP=${HTTPARENA_UPSTREAM:-$HOME/projects/httparena-upstream}
IMAGE=${GCANNON_IMAGE:-localhost/gcannon:latest}
O=${CON1M_OUT:-$(mktemp -d)}; mkdir -p "$O"
SRV_CPUS=0-7,16-23; CLI_CPUS=8-15,24-31; THREADS=16
CONNS=1000000; RATE=250000; ADDRS=32; CLIMIT=64
START=1024; STEP=100000; WINDOW=10; SETTLE=5; WARM=60; P99=1s; TRIES=3
FORM="con1m:srv$SRV_CPUS:cli$CLI_CPUS:ramp$START+$STEP:w${WINDOW}x$TRIES"
ulimit -n 2097152
own=$(sed -n 's/^0:://p' /proc/self/cgroup)
CG=$(dirname "/sys/fs/cgroup$own")/con1m-$$
mkdir "$CG" || { echo "con1m: cgroup を作れない（$CG）— サーバーのCPUとメモリーが取れないので測らない" >&2; exit 1; }
cp "$ELF" "$O/srv" && chmod +x "$O/srv"
sh -c "echo \$\$ > $CG/cgroup.procs; exec taskset -c $SRV_CPUS $O/srv" > "$O/srv.out" 2> "$O/srv.err" &
SP=$!
up=0
for i in $(seq 50); do curl -s -o /dev/null "http://127.0.0.2:8080/baseline11?a=1&b=2" && { up=1; break; }; sleep 0.2; done
[ $up = 1 ] || { echo "con1m: サーバーが 127.0.0.2:8080 で応えない" >&2; kill $SP; exit 1; }
steps=$(( (CONNS - START + STEP - 1) / STEP + 1 ))
limit=$(( steps * (WARM + SETTLE + TRIES * WINDOW) + 300 ))
prefix=(taskset -c $CLI_CPUS podman --cgroup-manager=cgroupfs run --rm --network host --security-opt seccomp=unconfined
        --ulimit memlock=-1:-1 --ulimit nofile=2097152:2097152 "$IMAGE")
timeout $limit python3 "$UP/scripts/conn_hold.py" \
    --profile connections-1m --conns $CONNS --rate $RATE --port 8080 \
    --probe "127.0.0.2,127.0.0.$ADDRS" --span "127.0.0.1-127.0.0.$ADDRS" \
    --cpu-stat "$CG/cpu.stat" --server-mem 16g --kib-per-conn 4 --kernel-kib-per-conn 8 \
    -- "${prefix[@]}" --args-- "http://127.0.0.1:8080/baseline11?a=1&b=2" \
    -c $CONNS -t $THREADS -d ${WINDOW}s --ramp $START --ramp-step +$STEP --ramp-p99 $P99 --ramp-tries $TRIES \
    --rate $RATE --addr-span $ADDRS --connect-limit $CLIMIT --warmup-max ${WARM}s --settle ${SETTLE}s --json \
    > "$O/hold.json" 2> "$O/hold.err"
rc=$?
kill $SP; wait $SP 2> /dev/null
rmdir "$CG" 2> /dev/null
echo "con1m: conn_hold rc=$rc・出力 $O"
[ $rc = 0 ] || { tail -5 "$O/hold.err" >&2; exit 1; }
# 記録の行（benchvals.ts rec が読む形: 1語目 @<配置>-<回>・<版の名前> と rps= を含む）
python3 - "$O/hold.json" "$REP" > "$O/rec.txt" <<'PY' || { echo "con1m: hold.json を読めない" >&2; exit 1; }
import json, sys
d = json.load(open(sys.argv[1])); rep = sys.argv[2]
mem, cpu = d.get("server_mem_kib"), d.get("server_cpu_usec")
if mem is None or cpu is None: sys.exit("server_mem_kib / server_cpu_usec が空（cgroup の cpu.stat を読めなかった）")
n = round(d["rps"] * d["duration_s"])
print(f"@1-{rep} connections-1m con1m rps={d['rps']} held={d['connections_reached']} conns={d['connections']} mem_kib={mem} cpu_usec={cpu} n={n} p50={d['latency_us']['p50']}us p99={d['latency_us']['p99']}us")
PY
cat "$O/rec.txt"
ID=connections-1m@1000000 node --experimental-strip-types scripts/benchvals.ts rec "$COMMIT" con1m "$FORM" "$O/rec.txt"
