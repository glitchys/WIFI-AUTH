#!/bin/bash
# Start FreeRADIUS in debug mode and prove it is actually listening.
#
# Running it with "freeradius -X &" hides the failure: the shell reports
# a job number, the process dies, and every later test fails with no
# obvious cause. This waits for readiness and prints the real error.
set -uo pipefail
cd "$(dirname "$0")/.."
LOG=${RADIUS_LOG:-/tmp/radius-debug.log}

# A packaged freeradius may be running under systemd and holding 1812.
systemctl stop freeradius 2>/dev/null || true
pkill -f "freeradius -X" 2>/dev/null || true
pkill -x freeradius 2>/dev/null || true
sleep 1

echo "[radius] starting (log: $LOG)"
freeradius -X > "$LOG" 2>&1 &
for i in $(seq 1 60); do
    grep -q "Ready to process requests" "$LOG" && break
    kill -0 $! 2>/dev/null || break
    sleep 0.5
done

if grep -q "Ready to process requests" "$LOG"; then
    echo "[radius] up and listening on UDP 1812/1813"
    exit 0
fi

echo "[radius] FATAL: did not start. Last lines of $LOG:"
echo "---------------------------------------------------"
grep -iE "error|fatal|failed|cannot|refus|in use" "$LOG" | tail -10
echo "--- tail ---"
tail -15 "$LOG"
exit 1
