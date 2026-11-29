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
import sys
threads = next(int(arg.split("=", 1)[1]) for arg in sys.argv if arg.startswith("--threads="))
rate = {4: 400, 5: 500, 6: 450}.get(threads, threads * 100)
elapsed = 250000 / rate
print(f"[test] bench start benchmark hashes 250K algo rx/0", flush=True)
print(f"[test] cpu READY threads {threads}/{threads}", flush=True)
print(f"[test] bench benchmark finished in {elapsed:.3f} seconds ({rate:.1f} h/s) hash sum = 7D6054757BB08A63", flush=True)
PY
chmod +x "$TMP/fake-xmrig"

MEOWKIT_DIR="$TMP/meowkit" \
MEOWKIT_CONFIG="$TMP/meowkit/config.json" \
MEOWKIT_XMRIG_BIN="$TMP/fake-xmrig" \
MEOWKIT_BENCH_LOG_DIR="$TMP/logs" \
MEOWKIT_BENCH_TIMEOUT=30 \
bash "$ROOT/commands/benchmark.sh" --install --max-threads=6 > "$TMP/output"

grep -qx 'BEST_THREADS=5' "$TMP/meowkit/benchmark-result.conf"
grep -qx 'BEST_HPS=500.0' "$TMP/meowkit/benchmark-result.conf"
grep -qx 'BASE_THREADS=5' "$TMP/meowkit/resource-profile.conf"
grep -qx 'THREADS=5' "$TMP/meowkit/hugepages.conf"
grep -Fq '4 threads = 400.0 H/s' "$TMP/logs/"benchmark-*.log
grep -Fq '5 threads = 500.0 H/s' "$TMP/logs/"benchmark-*.log
grep -Fq '6 threads = 450.0 H/s' "$TMP/logs/"benchmark-*.log
grep -Fq 'Best result: 5 threads = 500.0 H/s' "$TMP/logs/"benchmark-*.log
# A bad checksum in a later thread count must not persist a partial winner.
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
rm -f "$TMP/meowkit/benchmark-result.conf"
cat > "$TMP/fake-xmrig-bad-checksum" <<'PY'
#!/usr/bin/env python3
import sys
threads = next(int(arg.split("=", 1)[1]) for arg in sys.argv if arg.startswith("--threads="))
rate = {4: 400, 5: 500, 6: 450}[threads]
checksum = "BADBADBADBADBAD1" if threads == 6 else "7D6054757BB08A63"
elapsed = 250000 / rate
print(f"[test] bench benchmark finished in {elapsed:.3f} seconds ({rate:.1f} h/s) hash sum = {checksum}", flush=True)
PY
chmod +x "$TMP/fake-xmrig-bad-checksum"
if MEOWKIT_DIR="$TMP/meowkit" \
   MEOWKIT_CONFIG="$TMP/meowkit/config.json" \
   MEOWKIT_XMRIG_BIN="$TMP/fake-xmrig-bad-checksum" \
   MEOWKIT_BENCH_LOG_DIR="$TMP/logs" \
   MEOWKIT_BENCH_TIMEOUT=30 \
   bash "$ROOT/commands/benchmark.sh" --install --max-threads=6 > "$TMP/failure-output"; then
  echo 'FAIL benchmark accepted a bad checksum' >&2
  exit 1
fi
grep -Fq 'checksum mismatch' "$TMP/failure-output"
grep -qx 'BASE_THREADS=4' "$TMP/meowkit/resource-profile.conf"
grep -qx 'THREADS=4' "$TMP/meowkit/hugepages.conf"
[[ ! -e "$TMP/meowkit/benchmark-result.conf" ]]
echo 'PASS auto-benchmark rejects bad checksums without persisting partial results'

