#!/bin/zsh
# Launches build/Daisywheel.app in the background, lets it settle, samples it with `top` while idle,
# then quits it. Reports average CPU %, idle wakeups/s and memory against the budget.
# For comparison: Alcove / NotchNook idle at about 0.1–0.3 % CPU; Tangerine about 0.3 wakeups/s.
# Usage: scripts/energy-check.sh [idle-seconds=60] [settle-seconds=10] [shelf]
#   shelf: also opens the Shelf (one item) and starts a watch folder (in the app's own container), then measures idle.
set -euo pipefail
cd "$(dirname "$0")/.."
APP="$PWD/build/Daisywheel.app"
IDLE="${1:-60}"; SETTLE="${2:-10}"; STEP=10
pgrep -x Daisywheel >/dev/null && { echo "Daisywheel is already running; quit it first."; exit 1; }

# -g: stay in the background. -onboarded YES (argument domain, not saved) keeps the first-run window off screen.
EXTRA=(); [[ "${3:-}" == "shelf" ]] && EXTRA=(-energyShelf YES -energyWatch YES)
open -g "$APP" --args -onboarded YES "${EXTRA[@]}"
for _ in {1..50}; do PID="$(pgrep -x Daisywheel || true)"; [[ -n "$PID" ]] && break; sleep 0.1; done
[[ -n "${PID:-}" ]] || { echo "app did not start"; exit 1; }
trap 'kill "$PID" 2>/dev/null || true' EXIT
echo "pid $PID ${EXTRA:+(shelf open + watch folder on)}; settling ${SETTLE}s, then sampling ${IDLE}s idle (don't touch the mouse meanwhile for a clean reading)"
sleep "$SETTLE"

N=$(( IDLE / STEP + 1 ))
OUT="$(top -l "$N" -s "$STEP" -stats pid,cpu,idlew,power,mem -pid "$PID")"
# Rows for our pid, one per sample: PID %CPU IDLEW POWER MEM. Sample 1 has no interval, so skip it for CPU.
ROWS="$(awk -v p="$PID" '$1==p' <<<"$OUT")"
echo "$ROWS" | sed 's/^/  sample: /'
awk -v idle="$IDLE" -v step="$STEP" '
  { cpu[NR]=$2; w[NR]=$3; pw[NR]=$4; mem=$5 }
  END {
    for (i=2;i<=NR;i++) { c+=cpu[i]; p+=pw[i] }
    n=NR-1; dw=w[NR]-w[1]
    # IDLEW is a running total in some top builds and a per-interval count in others: report both readings.
    tot=0; for (i=2;i<=NR;i++) tot+=w[i]
    rate_total = dw/idle; rate_sum = tot/idle
    printf "avg CPU: %.2f %%   avg POWER: %.2f   mem: %s\n", c/n, p/n, mem
    printf "idle wakeups/s: %.2f (if IDLEW is cumulative) / %.2f (if per interval)\n", rate_total, rate_sum
    printf "budget: CPU <= 0.1 %% %s | wakeups <= 0.3/s (target 0) %s\n", (c/n<=0.1?"PASS":"FAIL"), ((rate_total<=0.3 && rate_sum<=0.3)?"PASS":"CHECK")
  }' <<<"$ROWS"
FP="$(footprint "$PID" 2>/dev/null | grep -m1 -i 'footprint' || true)"; [[ -n "$FP" ]] && echo "footprint: $FP"
kill "$PID"; trap - EXIT
echo "quit pid $PID"
