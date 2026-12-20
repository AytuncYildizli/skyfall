#!/usr/bin/env bash
# Run a command and kill it if its resident memory exceeds a limit.
#
#   scripts/memguard.sh [--limit-mb N] -- command [args...]
#
# Default limit: 6144 MB. Checks every 50 ms. On breach it captures a 1-second
# stack sample to $TMPDIR/memguard-<pid>.txt (for diagnosis), kills the process,
# prints the peak, and exits with status 137. Otherwise it exits with the
# command's own status. Use it for every model or voice benchmark run: a
# runaway allocation once consumed ~100 GB and forced the machine to be quit.
set -uo pipefail

limit_mb=6144
if [[ "${1:-}" == "--limit-mb" ]]; then
  limit_mb="$2"
  shift 2
fi
if [[ "${1:-}" == "--" ]]; then
  shift
fi
if [[ $# -eq 0 ]]; then
  echo "usage: scripts/memguard.sh [--limit-mb N] -- command [args...]" >&2
  exit 2
fi

# The whole process tree under the command, not just the direct child: a
# wrapper script (a bench runner, a CI step) spawns the model process one
# level down and would otherwise be measured at a few MB.
tree_pids() {
  echo "$1"
  local child
  for child in $(pgrep -P "$1" 2>/dev/null); do
    tree_pids "$child"
  done
}

tree_rss_kb() {
  local total=0 p rss_kb
  for p in $(tree_pids "$1"); do
    # Digits only: a process being reaped can hand ps output that is not a
    # clean number, and that used to reach the arithmetic as a syntax error
    # (round 11b item 6).
    rss_kb=$(ps -o rss= -p "$p" 2>/dev/null | tr -cd '0-9')
    [[ -n "$rss_kb" ]] && total=$((total + rss_kb))
  done
  echo "$total"
}

"$@" &
pid=$!
limit_kb=$((limit_mb * 1024))
peak_kb=0

cleanup() {
  kill -9 $(tree_pids "$pid") 2>/dev/null
}
trap cleanup INT TERM

while kill -0 "$pid" 2>/dev/null; do
  rss_kb=$(tree_rss_kb "$pid")
  if [[ -n "$rss_kb" ]]; then
    (( rss_kb > peak_kb )) && peak_kb=$rss_kb
    if (( rss_kb > limit_kb )); then
      kill -STOP "$pid" 2>/dev/null
      sample_file="${TMPDIR:-/tmp}/memguard-${pid}.txt"
      /usr/bin/sample "$pid" 1 -file "$sample_file" >/dev/null 2>&1
      kill -9 $(tree_pids "$pid") 2>/dev/null
      wait "$pid" 2>/dev/null
      echo "memguard: killed pid $pid at $((rss_kb / 1024)) MB (limit ${limit_mb} MB); stack sample: $sample_file" >&2
      exit 137
    fi
  fi
  sleep 0.05
done

wait "$pid"
status=$?
echo "memguard: peak $((peak_kb / 1024)) MB" >&2
exit "$status"
