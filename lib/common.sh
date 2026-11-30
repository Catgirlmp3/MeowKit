#!/usr/bin/env bash
MEOWKIT_VERSION='2.1.0'
MEOWKIT_DIR='/etc/meowkit'
MEOWKIT_BIN='/usr/local/lib/meowkit/xmrig'
MEOWKIT_SERVICE='/etc/systemd/system/meowkit.service'
WORKDIR=''
CURRENT_STEP='startup'
MODE=${MODE:-quiet}
CPU_PERCENT=${CPU_PERCENT:-75}
CPU_PERCENT_EXPLICIT=${CPU_PERCENT_EXPLICIT:-0}
LOG_MODE=${LOG_MODE:-normal}

PROGRESS_TOTAL=0
PROGRESS_DONE=0
PROGRESS_CURRENT=''
PROGRESS_FAILED=0
progress_init() {
  PROGRESS_TOTAL=${1:-1}
  PROGRESS_DONE=0
  PROGRESS_CURRENT='Preflight checks'
  PROGRESS_FAILED=0
  progress_render "Starting"
}
progress_render() {
  local message=$1 percent=0 width=20 filled empty bar remainder
  (( PROGRESS_TOTAL > 0 )) && percent=$((PROGRESS_DONE * 100 / PROGRESS_TOTAL))
  filled=$((percent * width / 100))
  empty=$((width - filled))
  printf -v bar '%*s' "$filled" ''
  printf -v remainder '%*s' "$empty" ''
  bar=${bar// /#}
  remainder=${remainder// /-}
  printf '[MeowKit] [%3d%%] [%s%s] %s\n' "$percent" "$bar" "$remainder" "$message"
}
progress_complete() {
  [[ -n $PROGRESS_CURRENT ]] || return 0
  (( PROGRESS_DONE < PROGRESS_TOTAL )) && ((PROGRESS_DONE+=1))
  progress_render "Completed: $PROGRESS_CURRENT"
  PROGRESS_CURRENT=''
}
progress_finish() {
  progress_complete
  if (( PROGRESS_FAILED )); then
    progress_render 'Setup finished with a service/startup failure; inspect the error above'
  else
    PROGRESS_DONE=$PROGRESS_TOTAL
    progress_render 'All installation stages completed'
  fi
}
progress_fail() {
  PROGRESS_FAILED=1
  progress_render "FAILED: $*"
}

log() { [[ ${MODE:-quiet} == verbose ]] && printf '[MeowKit] %s\n' "$*"; return 0; }
info() { printf '[+] %s\n' "$*"; }
warn() { printf '[!] %s\n' "$*" >&2; }
cleanup_temp() {
  if [[ -n ${WORKDIR:-} && -d ${WORKDIR:-} ]]; then rm -rf -- "$WORKDIR" || true; fi
}
on_interrupt() {
  printf '\n[!] Interrupted by Ctrl+C. Cleaning temporary files; managed services/configuration were not rolled back.\n' >&2
  cleanup_temp
  exit 130
}
trap on_interrupt INT TERM
on_exit() { local rc=$?; cleanup_temp; ((rc == 0)) || log "Exited with status $rc"; return 0; }
trap on_exit EXIT

fail() {
  local message=$*
  progress_fail "$message" 2>/dev/null || true
  printf '\n[!] MEOWKIT ERROR\nStep: %s\nProblem: %s\n' "$CURRENT_STEP" "$message" >&2
  printf 'No unsafe fallback was attempted. Correct the issue and rerun; existing managed files were left in place where possible.\n' >&2
  cleanup_temp
  exit 1
}
require_cmd() { command -v "$1" >/dev/null 2>&1 || fail "Required command is missing: $1"; }
begin_step() {
  progress_complete
  CURRENT_STEP=$1
  PROGRESS_CURRENT=$1
  progress_render "Working: $1"
  log "$1"
}
make_workdir() { WORKDIR=$(mktemp -d /tmp/meowkit.XXXXXX) || fail 'Could not create temporary working directory.'; chmod 700 "$WORKDIR" || fail 'Could not secure temporary working directory.'; }
