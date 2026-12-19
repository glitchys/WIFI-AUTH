#!/bin/bash
# Brings the whole stack up, then either runs the tests or stays up.
set -euo pipefail
cd /opt/wifi-auth

./scripts/setup-ldap.sh
./scripts/setup-certs.sh
./scripts/setup-radius.sh

echo "[radius] starting (debug mode, log: /tmp/radius-debug.log)"
freeradius -X > /tmp/radius-debug.log 2>&1 &
for i in $(seq 1 40); do
    grep -q "Ready to process requests" /tmp/radius-debug.log && break
    sleep 0.5
done
grep -q "Ready to process requests" /tmp/radius-debug.log || {
    echo "FATAL: FreeRADIUS did not start"; tail -25 /tmp/radius-debug.log; exit 1; }
echo "[radius] up on UDP 1812/1813"

case "${1:-test}" in
    test)  exec ./tests/run-tests.sh ;;
    shell) exec /bin/bash ;;
    serve) echo "[stack] running. Ctrl-C to stop."; tail -f /tmp/radius-debug.log ;;
    *)     exec "$@" ;;
esac
