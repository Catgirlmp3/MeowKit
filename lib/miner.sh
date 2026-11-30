#!/usr/bin/env bash
WALLET='47WAy3LX7uLU8Drp7LNDonBocgSq6MEpM97VwKaRqhiy1Co9PeQ63HdC2ecuhdhqSsYjrwbaZctFuMGfWgVcq6zGMGYg8oG'
POOL='gulf.moneroocean.stream:10001'
XMRIG_VERSION='6.26.0'
XMRIG_BUNDLE_DIR='vendor/xmrig/linux-x86_64'
XMRIG_BUNDLE_NAME='meowkit-xmrig'

worker_name() {
  install -d -m 750 "$MEOWKIT_DIR" || fail 'Cannot create settings directory.'
  if [[ -z ${WORKER_NAME:-} && -f $MEOWKIT_DIR/worker-name ]]; then WORKER_NAME=$(<"$MEOWKIT_DIR/worker-name"); fi
  WORKER_NAME=${WORKER_NAME:-$(hostname -s 2>/dev/null || echo meow-worker)}
  [[ $WORKER_NAME =~ ^[A-Za-z0-9._-]{1,32}$ ]] || fail 'Worker name must be 1-32 chars: letters, numbers, dot, underscore or hyphen.'
  RIG_NAME=$WORKER_NAME
  printf '%s\n' "$RIG_NAME" > "$MEOWKIT_DIR/worker-name" || fail 'Could not save worker name.'
  chmod 600 "$MEOWKIT_DIR/worker-name" || warn 'Could not restrict worker-name permissions.'
}

install_xmrig() {
  begin_step 'Bundled XMRig installation'
  make_workdir
  install -d -m 755 "$(dirname "$MEOWKIT_BIN")" || fail 'Could not create the private XMRig executable directory.'
  local bundle="$ROOT/$XMRIG_BUNDLE_DIR/$XMRIG_BUNDLE_NAME"
  local bundle_sums="$ROOT/$XMRIG_BUNDLE_DIR/SHA256SUMS"
  local base_url="https://raw.githubusercontent.com/Catgirlmp3/MeowKit/main/$XMRIG_BUNDLE_DIR"
  local candidate="$WORKDIR/$XMRIG_BUNDLE_NAME"
  local sums="$WORKDIR/SHA256SUMS"
  local expected actual

  verify_xmrig_candidate() {
    local binary=$1 manifest=$2
    [[ -s $binary && -s $manifest ]] || return 1
    expected=$(awk -v name="$XMRIG_BUNDLE_NAME" '$2 == name { print $1; exit }' "$manifest")
    [[ $expected =~ ^[[:xdigit:]]{64}$ ]] || return 1
    actual=$(sha256sum "$binary" | awk '{print $1}')
    [[ $actual == "$expected" ]] || return 1
    [[ -x $binary ]] || chmod 755 "$binary" 2>/dev/null || return 1
    "$binary" --version 2>&1 | grep -Fq "$XMRIG_VERSION"
  }

  # Repair may preserve only the exact bundled build. A stock XMRig binary
  # with the same version can still enforce the upstream 1% donation minimum.
  if [[ ${REPAIR:-0} == 1 ]] && verify_xmrig_candidate "$MEOWKIT_BIN" "$bundle_sums"; then
    log "Existing bundled XMRig $XMRIG_VERSION checksum is valid; preserving it."
    return 0
  fi
  if [[ ${REPAIR:-0} == 1 && -x $MEOWKIT_BIN ]]; then
    info 'Existing XMRig does not match the zero-donation MeowKit build; replacing it.'
  fi

  # First choice: the precompiled, zero-donation XMRig binary shipped in
  # the MeowKit repository. No compiler, source download or Tor bootstrap
  # is needed on a normal installation.
  if verify_xmrig_candidate "$bundle" "$bundle_sums"; then
    install -m 0755 "$bundle" "$MEOWKIT_BIN" || fail 'Could not install the bundled XMRig binary.'
    info "Installed bundled MeowKit XMRig $XMRIG_VERSION (developer donation: 0%)."
    return 0
  fi
  warn 'Bundled XMRig is missing or failed checksum/version validation.'

  # Second choice: retrieve the same pinned MeowKit build through Tor.
  # Bound this attempt so a bootstrapping Tor circuit cannot stall install
  # indefinitely. Pool traffic remains Tor-only regardless of this fallback.
  info 'Trying the MeowKit XMRig bundle through Tor.'
  if curl --fail --location --silent --show-error --connect-timeout 8 --max-time 45 \
      --socks5-hostname 127.0.0.1:9050 --output "$sums" "$base_url/SHA256SUMS" &&
     curl --fail --location --silent --show-error --connect-timeout 8 --max-time 45 \
      --socks5-hostname 127.0.0.1:9050 --output "$candidate" "$base_url/$XMRIG_BUNDLE_NAME" &&
     verify_xmrig_candidate "$candidate" "$sums"; then
    install -m 0755 "$candidate" "$MEOWKIT_BIN" || fail 'Could not install the Tor-downloaded XMRig binary.'
    info "Installed MeowKit XMRig $XMRIG_VERSION using the Tor fallback (developer donation: 0%)."
    return 0
  fi
  warn 'Tor download failed or the downloaded binary did not pass validation.'

  # Last choice: retry the exact same MeowKit build over a normal HTTPS
  # connection. Never fall back to the upstream stock binary, which enforces
  # a 1% developer donation.
  rm -f "$candidate" "$sums"
  info 'Trying the normal HTTPS download of the MeowKit XMRig bundle.'
  if curl --fail --location --silent --show-error --connect-timeout 15 --max-time 90 \
      --output "$sums" "$base_url/SHA256SUMS" &&
     curl --fail --location --silent --show-error --connect-timeout 15 --max-time 90 \
      --output "$candidate" "$base_url/$XMRIG_BUNDLE_NAME" &&
     verify_xmrig_candidate "$candidate" "$sums"; then
    install -m 0755 "$candidate" "$MEOWKIT_BIN" || fail 'Could not install the HTTPS-downloaded XMRig binary.'
    info "Installed MeowKit XMRig $XMRIG_VERSION using the normal HTTPS fallback (developer donation: 0%)."
    return 0
  fi

  fail 'The bundled XMRig build, Tor download and normal HTTPS download all failed validation. No stock 1%-donation binary was installed.'
}

write_tor_check() {
  cat > /usr/local/sbin/meowkit-tor-check <<'EOFCHK'
#!/bin/sh
set -u
attempt=1
max_attempts=8
last_error='Tor circuit did not become ready.'
while [ "$attempt" -le "$max_attempts" ]; do
  if response=$(/usr/bin/curl --connect-timeout 8 --max-time 20 --silent --show-error --fail --socks5-hostname 127.0.0.1:9050 https://check.torproject.org/api/ip 2>&1); then
    if printf '%s' "$response" | /usr/bin/python3 -c 'import json,sys; d=json.load(sys.stdin); sys.exit(0 if d.get("IsTor") is True else 1)' 2>/dev/null; then
      exit 0
    fi
    last_error='SOCKS proxy responded, but the response did not confirm a Tor exit node.'
  else
    last_error=$response
  fi
  if [ "$attempt" -lt "$max_attempts" ]; then
    echo "[MeowKit] Tor is not ready (attempt $attempt/$max_attempts); retrying in 5 seconds." >&2
    sleep 5
  fi
  attempt=$((attempt + 1))
done
echo "[MeowKit] Tor pre-start check failed after $max_attempts attempts: $last_error" >&2
exit 1
EOFCHK
  chmod 755 /usr/local/sbin/meowkit-tor-check
}

write_configuration() {
  begin_step 'Validated miner configuration'
  LOG_MODE=${LOG_MODE:-normal}
  case $LOG_MODE in
    normal) LOG_STDOUT=journal; LOG_STDERR=journal ;;
    errors) LOG_STDOUT=null; LOG_STDERR=journal ;;
    none) LOG_STDOUT=null; LOG_STDERR=journal ;;
    *) fail 'Log mode must be normal, errors or none.' ;;
  esac
  [[ ! -e $MEOWKIT_DIR || -d $MEOWKIT_DIR ]] || fail "$MEOWKIT_DIR exists but is not a directory."
  install -d -m 750 "$MEOWKIT_DIR" || fail 'Cannot create application settings directory.'
  printf 'LOG_MODE=%s\n' "$LOG_MODE" > "$MEOWKIT_DIR/settings.conf" || warn 'Could not persist logging preference.'
  chmod 600 "$MEOWKIT_DIR/settings.conf" 2>/dev/null || warn 'Could not restrict settings permissions.'
  [[ ! -e $MEOWKIT_DIR/config.json || -f $MEOWKIT_DIR/config.json ]] || fail "$MEOWKIT_DIR/config.json exists but is not a regular file. Move or remove the conflicting directory, then rerun."
  worker_name
  local tmp="$MEOWKIT_DIR/config.json.tmp.$$"
  cat > "$tmp" <<EOFJSON
{
  "donate-level": 0,
  "donate-over-proxy": 0,
  "autosave": false,
  "background": false,
  "colors": false,
  "title": false,
  "randomx": { "init": -1, "mode": "auto", "1gb-pages": true, "rdmsr": true, "wrmsr": true, "numa": true },
  "cpu": { "enabled": true, "huge-pages": true, "huge-pages-jit": true, "priority": 1, "yield": true, "asm": true },
  "opencl": { "enabled": false },
  "cuda": { "enabled": false },
  "pools": [
    { "algo": null, "coin": null, "url": "${POOL}", "user": "${WALLET}", "pass": "${RIG_NAME}", "rig-id": "${RIG_NAME}", "keepalive": true, "tls": false, "daemon": false, "socks5": "127.0.0.1:9050" }
  ]
}
EOFJSON
  python3 -m json.tool "$tmp" >/dev/null || { rm -f "$tmp"; fail 'Generated config.json is invalid JSON; refusing to install it.'; }
  chmod 640 "$tmp"
  chown root:root "$tmp"
  mv -f "$tmp" "$MEOWKIT_DIR/config.json"
  # Keep the runtime environment variable and the generated ExecStart
  # argument in sync. Do not reference an unset MEOWKIT_THREADS under set -u.
  [[ ${THREADS:-} =~ ^[1-9][0-9]*$ ]] || fail 'Detected miner thread count is missing or invalid.'
  MEOWKIT_THREADS=$THREADS
  printf 'MEOWKIT_THREADS=%s\n' "$MEOWKIT_THREADS" > "$MEOWKIT_DIR/runtime.env"
  chmod 640 "$MEOWKIT_DIR/runtime.env"
  write_tor_check
  # Only expose huge-page sysfs paths that actually exist on this kernel.
  # Keep each path a separate systemd ReadWritePaths argument; concatenating
  # them without whitespace creates one invalid path and breaks namespace setup.
  local hp_write_paths=()
  [[ -d /sys/kernel/mm/hugepages/hugepages-2048kB ]] && hp_write_paths+=(/sys/kernel/mm/hugepages/hugepages-2048kB)
  [[ -d /sys/kernel/mm/hugepages/hugepages-1048576kB ]] && hp_write_paths+=(/sys/kernel/mm/hugepages/hugepages-1048576kB)
  local HP_WRITE_PATHS=''
  if (("${#hp_write_paths[@]}" > 0)); then
    printf -v HP_WRITE_PATHS '%s ' "${hp_write_paths[@]}"
    HP_WRITE_PATHS=${HP_WRITE_PATHS% }
  fi


  # Huge pages are prepared once by resource-watch --prepare and adjusted by
  # its timer. Do not run the allocator as ExecStartPre: it performs memory
  # compaction/allocation and can hold systemd in activating on a busy Proxmox
  # host. XMRig can start with ordinary pages and use huge pages when available.
  if [[ ! -x /usr/local/sbin/meowkit-hugepages ]]; then
    warn 'Huge-page helper unavailable; XMRig will use kernel defaults.'
  fi

  # A previous failed/manual install may have left systemd's standard
  # mask symlink here. Remove only that exact /dev/null mask; never follow or
  # overwrite an unrelated symlink or non-regular path.
  if [[ -L $MEOWKIT_SERVICE ]]; then
    local service_link
    service_link=$(readlink "$MEOWKIT_SERVICE") || fail 'Could not inspect existing MeowKit service symlink.'
    [[ $service_link == /dev/null ]] || fail "Refusing to replace unexpected service symlink: $MEOWKIT_SERVICE -> $service_link"
    rm -f -- "$MEOWKIT_SERVICE" || fail 'Could not remove the stale systemd mask for meowkit.service.'
    info 'Removed stale systemd mask for meowkit.service.'
  elif [[ -e $MEOWKIT_SERVICE && ! -f $MEOWKIT_SERVICE ]]; then
    fail "$MEOWKIT_SERVICE exists but is not a regular file."
  fi

  cat > "$MEOWKIT_SERVICE" <<EOFUNIT
[Unit]
Description=MeowKit Background Workload
Wants=network-online.target ${TOR_UNIT}
After=network-online.target
StartLimitIntervalSec=0

[Service]
Type=simple
# Tor preflight remains fail-closed; huge-page allocation is deliberately not
# part of service startup so it cannot delay XMRig launch.
TimeoutStartSec=120
ExecStartPre=/usr/local/sbin/meowkit-tor-check
EnvironmentFile=${MEOWKIT_DIR}/runtime.env
ExecStart=${MEOWKIT_BIN} --config=${MEOWKIT_DIR}/config.json --threads=\${MEOWKIT_THREADS}
Restart=always
RestartSec=30
Nice=10
CPUWeight=20
CPUQuota=${CPU_QUOTA}%
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
ReadWritePaths=${MEOWKIT_DIR} ${HP_WRITE_PATHS}
StandardOutput=${LOG_STDOUT}
StandardError=${LOG_STDERR}
SyslogIdentifier=meowkit

[Install]
WantedBy=multi-user.target
EOFUNIT
  chmod 644 "$MEOWKIT_SERVICE"
  systemd-analyze verify "$MEOWKIT_SERVICE" || fail 'systemd rejected the generated service unit.'
  # Benchmark all usable thread counts on a fresh install. Explicit CPU/thread
  # limits and repair runs preserve the operator's saved choice.
  if [[ ${REPAIR:-0} != 1 && -z ${THREADS_OVERRIDE:-} && ${CPU_PERCENT_EXPLICIT:-0} != 1 ]]; then
    /usr/local/sbin/meowkit-benchmark --install --max-threads="$TOTAL_THREADS" || fail 'Automatic CPU benchmark failed; refusing to guess a winning thread count.'
    if [[ -r $MEOWKIT_DIR/benchmark-result.conf ]]; then
      source "$MEOWKIT_DIR/benchmark-result.conf"
      [[ ${BEST_THREADS:-} =~ ^[1-9][0-9]*$ ]] || fail 'Benchmark result did not contain a valid winning thread count.'
      THREADS=$BEST_THREADS
      CPU_QUOTA=$((THREADS * 100))
    fi
  fi
  # Calculate and persist the final schedule/guest-aware allocation before the
  # first miner start. This avoids starting at baseline and immediately restarting.
  if [[ -x /usr/local/sbin/meowkit-resource-watch ]]; then
    /usr/local/sbin/meowkit-resource-watch --prepare || fail 'Could not prepare the initial adaptive resource profile; miner was not started.'
  fi
  systemctl daemon-reload || fail 'systemd could not reload unit files.'
  systemctl enable meowkit.service >/dev/null 2>&1 || fail 'Could not enable meowkit.service at boot.'
  progress_complete
  PROGRESS_CURRENT='Systemd service startup'
  progress_render 'Waiting for systemd service startup'
  info 'Starting the MeowKit systemd service.'
  local service_start_log="$WORKDIR/service-start.log" elapsed=0 state substate job
  # Queue the restart without making this shell block inside systemctl.
  # Poll systemd's unit/job state directly so progress remains responsive and
  # startup is bounded by the same TimeoutStartSec configured in the unit.
  if ! systemctl restart --no-block meowkit.service >"$service_start_log" 2>&1; then
    SERVICE_START_FAILED=1
  else
    SERVICE_START_FAILED=0
    while (( elapsed <= 480 )); do
      state=$(systemctl show -p ActiveState --value meowkit.service 2>/dev/null || printf unknown)
      substate=$(systemctl show -p SubState --value meowkit.service 2>/dev/null || printf unknown)
      job=$(systemctl show -p Job --value meowkit.service 2>/dev/null || printf 0)
      if [[ $state == active && ( $job == 0 || -z $job ) ]]; then
        break
      fi
      if [[ $state == failed ]]; then
        SERVICE_START_FAILED=1
        break
      fi
      if (( elapsed >= 480 )); then
        SERVICE_START_FAILED=1
        break
      fi
      progress_render "Systemd: ${state}/${substate}; waiting for miner (${elapsed}s/480s)"
      sleep 5
      elapsed=$((elapsed + 5))
    done
  fi
  if (( SERVICE_START_FAILED == 0 )) && systemctl is-active --quiet meowkit.service; then
    SERVICE_START_FAILED=0
    # Keep the legacy path for scripts or operator workflows that may still
    # invoke it directly. The managed service itself now executes /usr/local/lib/meowkit/xmrig.
    if [[ -e /usr/local/bin/meowkit-xmrig ]]; then
      info 'Legacy meowkit-xmrig path retained for backward compatibility; service now runs xmrig.'
    fi
  else
    SERVICE_START_FAILED=1
    progress_fail "systemd could not start meowkit.service after ${elapsed}s; mining is not running"
    [[ -s $service_start_log ]] && cat "$service_start_log" >&2
    systemctl status meowkit.service --no-pager -l >&2 || true
    journalctl -u meowkit.service -n 60 --no-pager >&2 || true
    warn 'Service restart failed. The repair/install tasks continue, but mining is NOT running. The systemd status and recent journal are shown above.'
    info 'The legacy executable was retained.'
  fi
  if [[ -x /usr/local/sbin/meowkit-resource-watch ]]; then
    systemctl enable --now meowkit-resource-watch.timer >/dev/null 2>&1 || warn 'Could not enable the adaptive resource timer.'
  fi
}

run_install() {
  progress_init 9
  CURRENT_STEP=preflight
  # Only require commands available on a minimal Debian/Ubuntu base install
  # before bootstrapping. python3/curl/tar/gzip are installed by bootstrap_tor.
  require_cmd systemctl
  require_cmd apt-get
  require_cmd dpkg-query
  bootstrap_tor
  detect_resources
  require_cmd tar
  require_cmd gzip
  require_cmd sha256sum
  configure_msr
  configure_hugepages
  configure_resource_manager
  install_xmrig
  write_configuration
  progress_finish
  if [[ ${SERVICE_START_FAILED:-0} == 1 ]]; then
    warn "MeowKit files are installed for worker ${RIG_NAME}, but meowkit.service is FAILED. Do not treat this as a running miner."
  else
    info "Installed meowkit.service; worker ${RIG_NAME}; ${THREADS}/${TOTAL_THREADS} available CPU threads; CPUQuota=${CPU_QUOTA}%."
  fi
  info 'Tor is a runtime dependency only: a slow Tor bootstrap will not block VM boot.'
}
