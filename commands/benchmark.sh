#!/usr/bin/env bash
# MeowKit per-thread RandomX benchmark. Runs locally in XMRig stress mode;
# no pool connection or share submission is involved.
set -Eeuo pipefail

D=${MEOWKIT_DIR:-/etc/meowkit}
BIN=${MEOWKIT_XMRIG_BIN:-/usr/local/bin/meowkit-xmrig}
CFG=${MEOWKIT_CONFIG:-$D/config.json}
LOG_DIR=${MEOWKIT_BENCH_LOG_DIR:-/var/log/meowkit}
SERVICE=${MEOWKIT_SERVICE:-meowkit.service}
DURATION=${MEOWKIT_BENCH_DURATION:-60}
WARMUP=${MEOWKIT_BENCH_WARMUP:-10}
POLL=${MEOWKIT_BENCH_POLL:-1}
MODE=apply
MAX_THREADS=''
while (($#)); do
  case "$1" in
    --install) MODE=install ;;
    --apply) MODE=apply ;;
    --max-threads) shift; MAX_THREADS=${1:?Missing maximum thread count} ;;
    --help|-h)
      echo "Usage: $0 [--install|--apply] [--max-threads N]"
      exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done

[[ $DURATION =~ ^[0-9]+$ ]] && (( DURATION >= 1 && DURATION <= 3600 )) || { echo 'Invalid benchmark duration.' >&2; exit 2; }
[[ $WARMUP =~ ^[0-9]+$ ]] && (( WARMUP <= 300 )) || { echo 'Invalid benchmark warm-up.' >&2; exit 2; }
[[ $POLL =~ ^[0-9]+([.][0-9]+)?$ ]] || { echo 'Invalid benchmark polling interval.' >&2; exit 2; }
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
if [[ $MODE == apply ]] && command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet "$SERVICE"; then
  WAS_ACTIVE=1
  echo '[MeowKit benchmark] Stopping the miner temporarily.'
  systemctl stop "$SERVICE"
fi

CURRENT_PID=''
restart_previous() {
  if [[ -n $CURRENT_PID ]]; then
    kill "$CURRENT_PID" 2>/dev/null || true
    wait "$CURRENT_PID" 2>/dev/null || true
    CURRENT_PID=''
  fi
  if (( WAS_ACTIVE )); then
    echo '[MeowKit benchmark] Restoring the previously running miner.'
    systemctl start "$SERVICE" || echo '[MeowKit benchmark] WARNING: the miner did not restart; inspect systemctl status.' >&2
  fi
}
trap restart_previous EXIT INT TERM

STAMP=$(date -u +%Y%m%dT%H%M%SZ)
LOG="$LOG_DIR/benchmark-$STAMP.log"
TMP=$(mktemp -d "$D/.benchmark.XXXXXX")
trap 'rm -rf -- "$TMP"; restart_previous' EXIT INT TERM
{
  echo 'MeowKit Auto-Benchmark'
  echo "Date (UTC): $STAMP"
  echo "CPU: $(awk -F: '/model name/ {sub(/^[[:space:]]+/,"",$2); print $2; exit}' /proc/cpuinfo 2>/dev/null || echo unknown)"
  echo "Maximum available threads: $MAX_THREADS"
  echo "Warm-up: ${WARMUP}s"
  echo "Measured duration per thread count: ${DURATION}s"
  echo
} | tee "$LOG"

BEST_THREADS=0
BEST_HPS=0
for ((threads=START_THREADS; threads<=MAX_THREADS; threads++)); do
  OUT="$TMP/xmrig-$threads.log"
  echo "[MeowKit benchmark] Testing $threads threads..." | tee -a "$LOG"
  "$BIN" --config="$CFG" --stress --threads="$threads" --print-time=1 --no-color --no-title >"$OUT" 2>&1 &
  CURRENT_PID=$!

  # Wait for XMRig to finish RandomX initialisation and print its first speed row.
  ready=0
  for ((waited=0; waited<180; waited++)); do
    if grep -Eq 'speed 10s/60s/15m[[:space:]]+[0-9]' "$OUT"; then ready=1; break; fi
    if ! kill -0 "$CURRENT_PID" 2>/dev/null; then break; fi
    sleep 1
  done
  if (( ! ready )); then
    echo "$threads threads = FAILED (XMRig did not produce a hashrate report)" | tee -a "$LOG"
    cat "$OUT" >> "$LOG"
    kill "$CURRENT_PID" 2>/dev/null || true
    wait "$CURRENT_PID" 2>/dev/null || true
    CURRENT_PID=''
    break
  fi

  (( WARMUP > 0 )) && sleep "$WARMUP"
  BEFORE=$(grep -Ec 'speed 10s/60s/15m[[:space:]]+[0-9]' "$OUT" || true)
  sleep "$DURATION"
  kill "$CURRENT_PID" 2>/dev/null || true
  wait "$CURRENT_PID" 2>/dev/null || true
  CURRENT_PID=''

  # XMRig's first speed column is its rolling 10-second RandomX hashrate.
  # Average the reports emitted during the measured window to smooth jitter.
  HPS=$(sed -nE 's/.*speed 10s\/60s\/15m[[:space:]]+([0-9]+([.][0-9]+)?)[[:space:]].*/\1/p' "$OUT" |
    awk -v skip="$BEFORE" 'NR>skip {sum+=$1; n++} END {if(n>=1) printf "%.2f",sum/n; else exit 1}') || HPS=''
  if [[ ! $HPS =~ ^[0-9]+([.][0-9]+)?$ ]]; then
    echo "$threads threads = FAILED (no usable speed samples)" | tee -a "$LOG"
    cat "$OUT" >> "$LOG"
    break
  fi
  printf '%s threads = %s H/s\n' "$threads" "$HPS" | tee -a "$LOG"
  if awk -v a="$HPS" -v b="$BEST_HPS" 'BEGIN{exit !(a>b)}'; then
    BEST_HPS=$HPS
    BEST_THREADS=$threads
  fi
done

if (( BEST_THREADS < 1 )); then
  echo '[MeowKit benchmark] No successful thread-count tests; existing configuration was left unchanged.' | tee -a "$LOG"
  exit 1
fi

{
  echo
  echo "Best result: $BEST_THREADS threads = $BEST_HPS H/s"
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
result = os.path.join(directory, "benchmark-result.conf")
fd, tmp = tempfile.mkstemp(prefix=".benchmark-result.", dir=directory)
with os.fdopen(fd, "w", encoding="utf-8") as f:
    f.write(f"BEST_THREADS={best}\nBEST_HPS={float(sys.argv[2]) if False else 0}\n")
os.chmod(tmp, 0o600); os.replace(tmp, result)
PY
# Store the exact winner in the small result file for the installer/CLI.
printf 'BEST_THREADS=%s\nBEST_HPS=%s\nLOG_FILE=%s\n' "$BEST_THREADS" "$BEST_HPS" "$LOG" > "$D/benchmark-result.conf"
chmod 600 "$D/benchmark-result.conf"

echo "[MeowKit benchmark] Selected $BEST_THREADS threads ($BEST_HPS H/s). Full log: $LOG"
if [[ $MODE == apply && -x /usr/local/sbin/meowkit-resource-watch ]]; then
  /usr/local/sbin/meowkit-resource-watch --prepare
  systemctl daemon-reload
  if (( WAS_ACTIVE )); then
    WAS_ACTIVE=0
    systemctl start "$SERVICE"
  fi
fi
