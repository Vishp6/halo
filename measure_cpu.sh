#!/usr/bin/env bash
# Samples Vishy Island Pro's CPU and memory use.
#   ./measure_cpu.sh            12 samples, 5 s apart (about 1 minute)
#   ./measure_cpu.sh 20 3       20 samples, 3 s apart
# Run it once with nothing playing (island collapsed), then again with music
# playing, to compare.
set -euo pipefail
SAMPLES="${1:-12}"
INTERVAL="${2:-5}"
PID="$(pgrep -x VishyIslandPro || true)"
if [[ -z "$PID" ]]; then
  echo "Vishy Island Pro isn't running. Open it first." >&2
  exit 1
fi
echo "PID $PID: $SAMPLES samples every ${INTERVAL}s"
printf '%-10s %6s %9s\n' "time" "%cpu" "rss_MB"
total=0
for ((i = 1; i <= SAMPLES; i++)); do
  read -r cpu rss < <(ps -o %cpu=,rss= -p "$PID")
  printf '%-10s %6s %9.1f\n' "$(date +%H:%M:%S)" "$cpu" "$(echo "$rss / 1024" | bc -l)"
  total="$(echo "$total + $cpu" | bc -l)"
  [[ $i -lt $SAMPLES ]] && sleep "$INTERVAL"
done
printf 'average %%cpu: %.2f\n' "$(echo "$total / $SAMPLES" | bc -l)"
echo "Tip: 'top -pid $PID -stats pid,cpu,idlew,power' shows wakeups and energy impact."
