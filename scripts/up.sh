#!/bin/bash
# Bring the whole stack up with ONE command.
#
# Run as:  sudo /path/to/wifi-auth/scripts/up.sh
#
# Sources .env itself and uses absolute paths, so it does not matter
# which directory you are in or whether your shell has the environment
# loaded. That removes the two things that have broken this most often.
set -uo pipefail
REPO=$(cd "$(dirname "$0")/.." && pwd)
cd "$REPO"

[ "$(id -u)" -eq 0 ] || { echo "Run me with sudo:  sudo $0"; exit 1; }
[ -f .env ] || { echo "FATAL: no .env in $REPO"; exit 1; }
set -a; . ./.env; set +a

step(){ printf '\n\033[1m>>> %s\033[0m\n' "$1"; }

step "1/4  Directory"
./scripts/setup-ldap.sh   || { echo "FAILED at setup-ldap.sh"; exit 1; }

step "2/4  Certificates"
SRV=/etc/freeradius/3.0/certs/server.pem
if [ -s certs/ca.pem ] && [ -s "$SRV" ] \
   && openssl verify -CAfile certs/ca.pem "$SRV" >/dev/null 2>&1; then
    echo "[certs] existing CA still signs the server certificate - skipping"
    echo "[certs] (delete certs/ca.pem to force a rebuild)"
else
    ./scripts/setup-certs.sh || { echo "FAILED at setup-certs.sh"; exit 1; }
fi

step "3/4  RADIUS configuration"
./scripts/setup-radius.sh || { echo "FAILED at setup-radius.sh"; exit 1; }

step "4/4  Start RADIUS"
./scripts/start-radius.sh || { echo "FAILED at start-radius.sh"; exit 1; }

cat <<DONE

-----------------------------------------------------------
Stack is up. Next:

  ./tests/run-tests.sh                 the 16 tests
  ./scripts/demo.sh                    the presentation demo
  sudo tail -f /tmp/radius-debug.log   the live RADIUS log
-----------------------------------------------------------
DONE
