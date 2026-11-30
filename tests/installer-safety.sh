#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"

# Tor must be both ordered before the miner and verified before ExecStart.
grep -Fq 'After=network-online.target' "$ROOT/lib/miner.sh"
! grep -Fq 'After=network-online.target ${TOR_UNIT}' "$ROOT/lib/miner.sh"
grep -Fq 'systemctl restart --no-block meowkit.service' "$ROOT/lib/miner.sh"
grep -Fq 'systemctl show -p ActiveState --value meowkit.service' "$ROOT/lib/miner.sh"
grep -Fq 'while (( elapsed <= 480 ))' "$ROOT/lib/miner.sh"
grep -Fq 'ExecStartPre=/usr/local/sbin/meowkit-tor-check' "$ROOT/lib/miner.sh"
# Runtime Tor preflight must retry slow circuits; startup timeout must exceed its worst case.
grep -Fq 'max_attempts=8' "$ROOT/lib/miner.sh"
grep -Fq 'sleep 5' "$ROOT/lib/miner.sh"
grep -Fq 'TimeoutStartSec=240' "$ROOT/lib/miner.sh"
! grep -Fq 'ExecStartPre=-/usr/local/sbin/meowkit-hugepages' "$ROOT/lib/miner.sh"
grep -Fq 'Huge pages are prepared once by resource-watch --prepare' "$ROOT/lib/miner.sh"
grep -Fq -- '--prepare' "$ROOT/lib/miner.sh"
grep -Fq 'TimeoutStartSec=560' "$ROOT/lib/system.sh"
grep -Fq 'systemctl restart "$SERVICE" || true' "$ROOT/commands/resource-watch.sh"

# The generated service must define the exact variable used in ExecStart,
# and only remove systemd's conventional /dev/null mask (not arbitrary links).
grep -Fq 'MEOWKIT_THREADS=$THREADS' "$ROOT/lib/miner.sh"
grep -Fq 'MEOWKIT_THREADS=%s' "$ROOT/lib/miner.sh"
# systemd must expand the current EnvironmentFile thread count on every restart.
grep -Fq -- '--threads=\${MEOWKIT_THREADS}' "$ROOT/lib/miner.sh"
# Silent mode suppresses routine stdout but retains stderr for startup failures.
grep -Fq 'none) LOG_STDOUT=null; LOG_STDERR=journal ;;' "$ROOT/lib/miner.sh"
grep -Fq -- '--silent --show-error --fail --socks5-hostname' "$ROOT/lib/miner.sh"
grep -Fq '[[ $service_link == /dev/null ]]' "$ROOT/lib/miner.sh"
grep -Fq 'Refusing to replace unexpected service symlink' "$ROOT/lib/miner.sh"

# The CI-built, pinned XMRig binary ships with MeowKit and is validated before use.
grep -Fq "XMRIG_VERSION='6.26.0'" "$ROOT/lib/miner.sh"
grep -Fq "XMRIG_BUNDLE_DIR='vendor/xmrig/linux-x86_64'" "$ROOT/lib/miner.sh"
grep -Fq 'local bundle="$ROOT/$XMRIG_BUNDLE_DIR/$XMRIG_BUNDLE_NAME"' "$ROOT/lib/miner.sh"
grep -Fq 'verify_xmrig_candidate "$bundle" "$bundle_sums"' "$ROOT/lib/miner.sh"
grep -Fq 'Trying the MeowKit XMRig bundle through Tor.' "$ROOT/lib/miner.sh"
grep -Fq 'Trying the normal HTTPS download of the MeowKit XMRig bundle.' "$ROOT/lib/miner.sh"
grep -Fq 'No stock 1%-donation binary was installed.' "$ROOT/lib/miner.sh"
grep -Fq '"donate-level": 0' "$ROOT/lib/miner.sh"
grep -Fq '"donate-over-proxy": 0' "$ROOT/lib/miner.sh"
! grep -Fq 'git clone --quiet --depth 1 --branch "v$XMRIG_VERSION"' "$ROOT/lib/miner.sh"
! grep -Fq 'build-essential cmake libuv1-dev libhwloc-dev' "$ROOT/lib/tor.sh"
grep -Fq 'libuv1 libhwloc15' "$ROOT/lib/tor.sh"
test -s "$ROOT/vendor/xmrig/zero-donation.patch"
test -s "$ROOT/vendor/xmrig/LICENSE"
grep -Fq 'git apply ../vendor/xmrig/zero-donation.patch' "$ROOT/.github/workflows/ci.yml"
grep -Fq 'xmrig-build/xmrig-notls' "$ROOT/.github/workflows/ci.yml"
grep -Fq 'vendor/xmrig/linux-x86_64/meowkit-xmrig' "$ROOT/.github/workflows/ci.yml"
grep -Fq 'kDefaultDonateLevel = 0;' "$ROOT/.github/workflows/ci.yml"
grep -Fq 'kMinimumDonateLevel = 0;' "$ROOT/.github/workflows/ci.yml"
! grep -Fq 'for _ in {1..18}' "$ROOT/lib/tor.sh"
grep -Fq 'installation will not wait for Tor' "$ROOT/lib/tor.sh"
grep -Fq 'runuser -u debian-tor -- tor --verify-config' "$ROOT/lib/tor.sh"

# Automatic benchmarking is wired into fresh installs and can be requested manually.
grep -Fq 'meowkit-benchmark --install --max-threads="$TOTAL_THREADS"' "$ROOT/lib/miner.sh"
grep -Fq 'install -m 0755 "$ROOT/commands/benchmark.sh" /usr/local/sbin/meowkit-benchmark' "$ROOT/lib/system.sh"
grep -Fq 'ACTION == benchmark' "$ROOT/meowkit.sh"
grep -Fq -- '--bench="$BENCH_SIZE" --threads="$threads"' "$ROOT/commands/benchmark.sh"
grep -Fq "benchmark finished in " "$ROOT/commands/benchmark.sh"
grep -Fq 'At least one test failed; existing configuration was left unchanged.' "$ROOT/commands/benchmark.sh"
grep -Fq -- '--max-threads=*) MAX_THREADS=' "$ROOT/commands/benchmark.sh"
grep -Fq 'BIN=${MEOWKIT_XMRIG_BIN:-/usr/local/lib/meowkit/xmrig}' "$ROOT/commands/benchmark.sh"
grep -Fq "MEOWKIT_BIN='/usr/local/lib/meowkit/xmrig'" "$ROOT/lib/common.sh"
grep -Fq 'ExecStart=${MEOWKIT_BIN}' "$ROOT/lib/miner.sh"
! grep -Fq 'rm -f -- /usr/local/bin/meowkit-xmrig' "$ROOT/lib/miner.sh"

# The timer must not pull the miner in, and the watcher must not resurrect it.
! grep -Fq 'Wants=meowkit.service' "$ROOT/lib/system.sh"
grep -Fq 'Miner is not active; leaving it stopped.' "$ROOT/commands/resource-watch.sh"
grep -Fq 'ACTION == --prepare' "$ROOT/commands/resource-watch.sh"

# Restore must write a real newline, not a literal backslash-n.
grep -Fq "printf '%s\n' \"\$value\"" "$ROOT/commands/hugepages.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/meowkit" "$TMP/bin"
cat > "$TMP/meowkit/resource-profile.conf" <<'EOF'
BASE_THREADS=8
TOTAL_THREADS=8
VM_CPU_REDUCTION_PERCENT=50
SCHEDULE_ENABLED=0
DAY_START=08:00
DAY_END=16:00
DAY_PERCENT=40
TIMEZONE=UTC
RAM_PERCENT=75
EOF
cat > "$TMP/bin/qm" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
chmod +x "$TMP/bin/qm"
if MEOWKIT_DIR="$TMP/meowkit" PATH="$TMP/bin:$PATH" bash "$ROOT/commands/resource-watch.sh" --dry-run >"$TMP/out" 2>&1; then
  echo 'FAIL: watcher accepted a failed qm list command' >&2
  exit 1
fi
grep -Fq 'qm list failed; refusing to guess guest state.' "$TMP/out"
echo 'PASS installer safety checks: Tor gate, no miner resurrection, huge-page restore format, fail-closed VM detection'

# Runtime huge-page allocation must avoid 1 GiB compaction and bound 2 MiB writes.
grep -Fq 'Runtime allocation of 1 GiB pages can trigger lengthy synchronous memory' "$ROOT/commands/hugepages.sh"
grep -Fq 'timeout --signal=TERM --kill-after=2s 8s' "$ROOT/commands/hugepages.sh"
grep -Fq 'ONE_GB=0' "$ROOT/commands/hugepages.sh"
grep -Fq 'if (( TARGET_MB >= 2600 && ACTUAL1 >= 1 )); then ONE_GB=1; fi' "$ROOT/commands/hugepages.sh"
! grep -Fq ' > "$HP1"' "$ROOT/commands/hugepages.sh"

# The autobench installer retains the previous CPU profile choices and adds progress feedback.
grep -Fq '[2] Recommended — 75% baseline CPU' "$ROOT/meowkit.sh"
grep -Fq '[3] Shared host — 50% baseline CPU' "$ROOT/meowkit.sh"
grep -Fq '[4] Maximum — 100% baseline CPU' "$ROOT/meowkit.sh"
grep -Fq '[5] Custom — enter your own CPU, RAM, schedule and VM settings' "$ROOT/meowkit.sh"
grep -Fq 'progress_init 9' "$ROOT/lib/miner.sh"
grep -Fq 'All installation stages completed' "$ROOT/lib/common.sh"
grep -Fq 'Testing %s threads — elapsed %ss' "$ROOT/commands/benchmark.sh"
grep -Fq 'mining is NOT running' "$ROOT/lib/miner.sh"
