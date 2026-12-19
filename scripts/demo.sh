#!/bin/bash
# Presentation demo: four beats, paced by Enter.
#
# Sources .env itself, so it cannot fail with an empty shared secret in a
# fresh terminal - which looks exactly like a broken server on stage.
set -uo pipefail
cd "$(dirname "$0")/.."
[ -f .env ] || { echo "FATAL: no .env in $(pwd)"; exit 1; }
set -a; . ./.env; set +a
: "${TEST_SECRET:?TEST_SECRET missing from .env}"
: "${ALICE_PASSWORD:?ALICE_PASSWORD missing from .env}"

RAD=127.0.0.1
bar(){ printf '\n\033[1m=== %s ===\033[0m\n\n' "$1"; }
beat(){ printf '\n\033[2m-- press Enter --\033[0m'; read -r _; }

if ! ss -lunp 2>/dev/null | grep -q ':1812'; then
    echo "FATAL: RADIUS is not listening on UDP 1812."
    echo "  Run first:  sudo -E ./scripts/start-radius.sh"
    exit 1
fi

bar "1. The full suite: directory, RADIUS, 802.1X"
./tests/run-tests.sh
beat

bar "2. One user, correct password  (watch the RADIUS log window)"
echo "\$ radtest alice <password> $RAD 0 <secret>"
radtest alice "$ALICE_PASSWORD" "$RAD" 0 "$TEST_SECRET" | grep -E "^(Sent|Received)" || true
echo
echo "The LDAP bind for uid=alice appears in the debug log. The hash never left the directory."
beat

bar "3. Same user, wrong password"
echo "\$ radtest alice WrongPass $RAD 0 <secret>"
radtest alice WrongPass "$RAD" 0 "$TEST_SECRET" | grep -E "^(Sent|Received)" || true
beat

bar "4. Rogue access point: a server certificate we do not trust"
sed -e "s|REPLACE_ME|$ALICE_PASSWORD|" \
    -e 's|ca_cert="../certs/ca.pem"|ca_cert="/etc/ssl/certs/ca-certificates.crt"|' \
    tests/alice-ttls.conf.example > /tmp/demo-badca.conf
echo "Same credentials, correct in every way - but the CA does not match."
eapol_test -c /tmp/demo-badca.conf -a "$RAD" -p 1812 -s "$TEST_SECRET" 2>&1 | tail -1
echo
echo "Refused. That is the attack WPA-Enterprise exists to stop."
echo
