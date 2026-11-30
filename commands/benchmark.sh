#!/usr/bin/env bash
# MeowKit per-thread RandomX benchmark using XMRig's finite offline benchmark.
# Every thread count completes the same 250K-hash workload; no pool is contacted.
set -Eeuo pipefail
umask 077

D=${MEOWKIT_DIR:-/etc/meowkit}
BIN=${MEOWKIT_XMRIG_BIN:-/usr/local/lib/meowkit/xmrig}
CFG=${MEOWKIT_CONFIG:-$D/config.json}
LOG_DIR=${MEOWKIT_BENCH_LOG_DIR:-/var/log/meowkit}
SERVICE=${MEOWKIT_SERVICE:-meowkit.service}
BENCH_SIZE=250K
MAX_WAIT=${MEOWKIT_BENCH_TIMEOUT:-900}
MODE=apply
MAX_THREADS=''
while (($#)); do
  case "$1" in
    --install) MODE=install ;;
    --apply) MODE=apply ;;
    --max-threads)
      shift
      (($#)) || { echo 'Missing maximum thread count.' >&2; exit 2; }
      MAX_THREADS=$1
      ;;
    --max-threads=*) MAX_THREADS=${1#*=} ;;
    --help|-h)
      echo "Usage: $0 [--install|--apply] [--max-threads N]"
      exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done

[[ $MAX_WAIT =~ ^[0-9]+$ ]] && (( MAX_WAIT >= 30 && MAX_WAIT <= 7200 )) || { echo 'Invalid benchmark timeout (use 30-7200 seconds).' >&2; exit 2; }
if [[ $MODE == apply && $EUID -ne 0 ]]; then echo 'Run as root.' >&2; exit 1; fi
[[ -x $BIN ]] || { echo "XMRig binary not found or not executable: $BIN" >&2; exit 1; }
[[ -r $CFG ]] || { echo "XMRig configuration not found: $CFG" >&2; exit 1; }
command -v flock >/dev/null 2>&1 || { echo 'flock is required.' >&2; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo 'python3 is required.' >&2; exit 1; }

if [[ -z $MAX_THREADS ]]; then MAX_THREADS=$(nproc 2>/dev/null || nproc --all); fi
[[ $MAX_THREADS =~ ^[1-9][0-9]*$ ]] || { echo 'Could not detect a valid maximum CPU thread count.' >&2; exit 1; }
(( MAX_THREADS <= 4096 )) || { echo 'Detected thread count is implausibly high; refusing to benchmark.' >&2; exit 1; }
START_THREADS=4
(( MAX_THREADS < 4 )) && START_THREADS=1

mkdir -p "$D" "$LOG_DIR"
exec 9>"$D/.benchmark.lock"
flock -n 9 || { echo 'Another MeowKit benchmark is already running.' >&2; exit 1; }

WAS_ACTIVE=0
CURRENT_PID=''
TMP=''
stop_benchmark_process() {
  if [[ -n $CURRENT_PID ]]; then
    kill -INT "$CURRENT_PID" 2>/dev/null || true
    for _ in {1..5}; do
      kill -0 "$CURRENT_PID" 2>/dev/null || break
      sleep 0.2
    done
    kill -TERM "$CURRENT_PID" 2>/dev/null || true
    wait "$CURRENT_PID" 2>/dev/null || true
    CURRENT_PID=''
  fi
}
restart_previous() {
  stop_benchmark_process
  if (( WAS_ACTIVE )); then
    echo '[MeowKit benchmark] Restoring the previously running miner.'
    systemctl start "$SERVICE" || echo '[MeowKit benchmark] WARNING: the miner did not restart; inspect systemctl status.' >&2
  fi
}
cleanup() { [[ -z $TMP ]] || rm -rf -- "$TMP"; restart_previous; }
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [[ $MODE == apply ]] && command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet "$SERVICE"; then
  WAS_ACTIVE=1
  echo '[MeowKit benchmark] Stopping the miner temporarily.'
  systemctl stop "$SERVICE"
fi

STAMP=$(date -u +%Y%m%dT%H%M%SZ)
LOG="$LOG_DIR/benchmark-$STAMP.log"
TMP=$(mktemp -d "$D/.benchmark.XXXXXX")
{
  echo 'MeowKit Auto-Benchmark'
  echo "Date (UTC): $STAMP"
  echo "CPU: $(awk -F: '/model name/ {sub(/^[[:space:]]+/,"",$2); print $2; exit}' /proc/cpuinfo 2>/dev/null || echo unknown)"
  echo "Maximum available threads: $MAX_THREADS"
  echo "Offline benchmark workload: $BENCH_SIZE hashes per thread count"
  echo "Maximum wait per thread count: ${MAX_WAIT}s"
  echo 'Measurement: XMRig-reported completed benchmark average; dataset initialisation is excluded.'
  echo 'Network: offline; no mining pool connection or share submission.'
  echo
} | tee "$LOG"

BEST_THREADS=0
BEST_HPS=0
FAILED=0
for ((threads=START_THREADS; threads<=MAX_THREADS; threads++)); do
  OUT="$TMP/xmrig-$threads.log"
  completed=$((threads - START_THREADS))
  total_tests=$((MAX_THREADS - START_THREADS + 1))
  test_percent=$((completed * 100 / total_tests))
  echo "[MeowKit benchmark] [${test_percent}%] Starting test $((completed + 1))/$total_tests: $threads threads..." | tee -a "$LOG"
  "$BIN" --config="$CFG" --bench="$BENCH_SIZE" --threads="$threads" --no-color >"$OUT" 2>&1 &
  CURRENT_PID=$!

  # Offline benchmark mode prints this only after all requested hashes finish.
  # Do not infer readiness from a backend-specific READY log line.
  FINISHED=0
  for ((waited=0; waited<MAX_WAIT; waited++)); do
    if grep -Fq 'benchmark finished in ' "$OUT"; then FINISHED=1; break; fi
    if ! kill -0 "$CURRENT_PID" 2>/dev/null; then break; fi
    if (( waited % 5 == 0 )); then
      printf '[MeowKit benchmark] Testing %s threads — elapsed %ss (waiting for completed workload)\n' "$threads" "$waited"
    fi
    sleep 1
  done

  if (( ! FINISHED )); then
    if kill -0 "$CURRENT_PID" 2>/dev/null; then
      REASON="timed out after ${MAX_WAIT}s before the offline benchmark completed"
    else
      REASON='XMRig exited before reporting a completed benchmark'
    fi
    echo "$threads threads = FAILED ($REASON)" | tee -a "$LOG"
    stop_benchmark_process
    cat "$OUT" >> "$LOG"
    FAILED=1
    break
  fi

  # XMRig v6.26.0 reports the completed workload's elapsed-time average:
  # "benchmark finished in 62.500 seconds (4000.0 h/s) hash sum = ..."
  HPS=$(sed -nE 's/.*benchmark finished in [0-9.]+ seconds \(([0-9.]+) h\/s\).*/\1/p' "$OUT" | tail -n 1)
  HASH_SUM=$(sed -nE 's/.*hash sum = ([[:xdigit:]]{16}).*/\1/p' "$OUT" | tail -n 1)
  stop_benchmark_process
  cat "$OUT" >> "$LOG"

  EXPECTED_HASH=7D6054757BB08A63
  (( threads == 1 )) && EXPECTED_HASH=90A15B799486F3EB
  if [[ $HASH_SUM != "$EXPECTED_HASH" ]]; then
    echo "$threads threads = FAILED (XMRig checksum mismatch: expected $EXPECTED_HASH, got ${HASH_SUM:-missing})" | tee -a "$LOG"
    FAILED=1
    break
  fi

  if [[ ! $HPS =~ ^[0-9]+([.][0-9]+)?$ ]] || ! awk -v h="$HPS" 'BEGIN { exit !(h > 0) }'; then
    echo "$threads threads = FAILED (could not parse XMRig's completed benchmark result)" | tee -a "$LOG"
    FAILED=1
    break
  fi

  KHPS=$(awk -v h="$HPS" 'BEGIN { printf "%.3f", h/1000 }')
  printf '%s threads = %s H/s (%s kH/s)\n' "$threads" "$HPS" "$KHPS" | tee -a "$LOG"
  finished_percent=$(((threads - START_THREADS + 1) * 100 / total_tests))
  echo "[MeowKit benchmark] [${finished_percent}%] Completed $((threads - START_THREADS + 1))/$total_tests thread-count tests." | tee -a "$LOG"
  if awk -v a="$HPS" -v b="$BEST_HPS" 'BEGIN{exit !(a>b)}'; then
    BEST_HPS=$HPS
    BEST_THREADS=$threads
  fi
done

# Never apply a partial result: every requested thread count must complete.
if (( FAILED || BEST_THREADS < 1 )); then
  echo '[MeowKit benchmark] At least one test failed; existing configuration was left unchanged.' | tee -a "$LOG"
  exit 1
fi

{
  echo
  BEST_KHPS=$(awk -v h="$BEST_HPS" 'BEGIN { printf "%.3f", h/1000 }')
  echo "Best result: $BEST_THREADS threads = $BEST_HPS H/s ($BEST_KHPS kH/s)"
} | tee -a "$LOG"

# Persist the winner as the baseline. Existing schedule/VM policies remain
# intact and can still reduce this baseline when their configured conditions apply.
python3 - "$D" "$BEST_THREADS" "$MAX_THREADS" <<'PY'
import os, re, sys, tempfile
directory, best, maximum = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
profile = os.path.join(directory, "resource-profile.conf")
if os.path.isfile(profile):
    with open(profile, encoding="utf-8") as f:
        lines = f.read().splitlines()
    values = {}
    for line in lines:
        if "=" in line and re.fullmatch(r"[A-Z0-9_]+", line.split("=", 1)[0]):
            k, v = line.split("=", 1)
            values[k] = v
    values["BASE_THREADS"] = str(best)
    values["TOTAL_THREADS"] = str(maximum)
    values["CPU_PERCENT"] = str(max(1, min(100, best * 100 // maximum)))
    keys = ["BASE_THREADS", "TOTAL_THREADS", "CPU_PERCENT", "RAM_PERCENT",
            "VM_CPU_REDUCTION_PERCENT", "SCHEDULE_ENABLED", "DAY_START",
            "DAY_END", "DAY_PERCENT", "TIMEZONE"]
    content = "".join(f"{k}={values[k]}\n" for k in keys if k in values)
    fd, tmp = tempfile.mkstemp(prefix=".resource-profile.", dir=directory)
    with os.fdopen(fd, "w", encoding="utf-8") as f: f.write(content)
    os.chmod(tmp, 0o600); os.replace(tmp, profile)
huge = os.path.join(directory, "hugepages.conf")
if os.path.isfile(huge):
    with open(huge, encoding="utf-8") as f: lines=f.read().splitlines()
    lines = [re.sub(r"^THREADS=.*$", f"THREADS={best}", line) for line in lines]
    fd, tmp = tempfile.mkstemp(prefix=".hugepages.", dir=directory)
    with os.fdopen(fd, "w", encoding="utf-8") as f: f.write("\n".join(lines)+"\n")
    os.chmod(tmp, 0o600); os.replace(tmp, huge)
PY
printf 'BEST_THREADS=%s\nBEST_HPS=%s\nLOG_FILE=%s\n' "$BEST_THREADS" "$BEST_HPS" "$LOG" > "$D/benchmark-result.conf"
chmod 600 "$D/benchmark-result.conf"

echo "[MeowKit benchmark] Selected $BEST_THREADS threads ($BEST_HPS H/s). Full log: $LOG"
if [[ $MODE == apply && -x /usr/local/sbin/meowkit-resource-watch ]]; then
  /usr/local/sbin/meowkit-resource-watch --prepare
  systemctl daemon-reload
  if (( WAS_ACTIVE )); then
    systemctl start "$SERVICE"
    WAS_ACTIVE=0
  fi
fi
