#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
TMP=$(mktemp -d)
trap 'rm -rf -- "$TMP"' EXIT
mkdir -p "$TMP/meowkit" "$TMP/logs"
printf '{}\n' > "$TMP/meowkit/config.json"
cat > "$TMP/meowkit/resource-profile.conf" <<'EOF'
BASE_THREADS=4
TOTAL_THREADS=6
CPU_PERCENT=66
RAM_PERCENT=75
VM_CPU_REDUCTION_PERCENT=50
SCHEDULE_ENABLED=1
DAY_START=08:00
DAY_END=16:00
DAY_PERCENT=40
TIMEZONE=UTC
EOF
cat > "$TMP/meowkit/hugepages.conf" <<'EOF'
RAM_PERCENT=75
THREADS=4
HOST_RESERVE_MB=2048
EOF
cat > "$TMP/fake-xmrig" <<'PY'
#!/usr/bin/env python3
import sys, time
threads = next(int(arg.split("=", 1)[1]) for arg in sys.argv if arg.startswith("--threads="))
rate = {4: 400, 5: 500, 6: 450}.get(threads, threads * 100)
print(f"[test] cpu READY threads {threads}/{threads}", flush=True)
while True:
    print(f"[test] speed 10s/60s/15m {rate}.00 {rate}.00 {rate}.00 H/s", flush=True)
    time.sleep(0.05)
PY
chmod +x "$TMP/fake-xmrig"

MEOWKIT_DIR="$TMP/meowkit" \
MEOWKIT_CONFIG="$TMP/meowkit/config.json" \
MEOWKIT_XMRIG_BIN="$TMP/fake-xmrig" \
MEOWKIT_BENCH_LOG_DIR="$TMP/logs" \
MEOWKIT_BENCH_DURATION=1 \
MEOWKIT_BENCH_WARMUP=0 \
bash "$ROOT/commands/benchmark.sh" --install --max-threads=6 > "$TMP/output"

grep -qx 'BEST_THREADS=5' "$TMP/meowkit/benchmark-result.conf"
grep -qx 'BEST_HPS=500.00' "$TMP/meowkit/benchmark-result.conf"
grep -qx 'BASE_THREADS=5' "$TMP/meowkit/resource-profile.conf"
grep -qx 'THREADS=5' "$TMP/meowkit/hugepages.conf"
grep -Fq '4 threads = 400.00 H/s' "$TMP/logs/"benchmark-*.log
grep -Fq '5 threads = 500.00 H/s' "$TMP/logs/"benchmark-*.log
grep -Fq '6 threads = 450.00 H/s' "$TMP/logs/"benchmark-*.log
grep -Fq 'Best result: 5 threads = 500.00 H/s' "$TMP/logs/"benchmark-*.log
echo 'PASS auto-benchmark tests every thread count and persists the highest-hashrate winner'
