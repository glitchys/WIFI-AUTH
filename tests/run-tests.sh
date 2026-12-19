#!/bin/bash
# Three-layer verification suite.
#   Layer 1  directory only      - ldapsearch / ldapwhoami
#   Layer 2  RADIUS protocol     - radtest (PAP)
#   Layer 3  full 802.1X         - eapol_test (EAP-TTLS/PAP)
# Each layer is provable on its own, so a failure localises the fault.
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
[ -f .env ] && . ./.env

# No password fallbacks: a default here would be a committed credential.
RAD_IP=${RAD_IP:-127.0.0.1}
SECRET=${TEST_SECRET:?set TEST_SECRET in .env}
BIND_PW=${LDAP_BIND_PASSWORD:?set LDAP_BIND_PASSWORD in .env}
ALICE_PW=${ALICE_PASSWORD:?set ALICE_PASSWORD in .env}
BOB_PW=${BOB_PASSWORD:?set BOB_PASSWORD in .env}
CAROL_PW=${CAROL_PASSWORD:?set CAROL_PASSWORD in .env}
CA="$ROOT/certs/ca.pem"
BASE="dc=campus,dc=local"
BIND_DN="cn=radbind,ou=services,$BASE"

pass=0; fail=0
chk(){ if [ "$2" = "$3" ]; then echo "  PASS  $1"; pass=$((pass+1));
       else echo "  FAIL  $1 (got '$2', want '$3')"; fail=$((fail+1)); fi; }

echo "--- Layer 1: directory (ldapsearch / ldapwhoami) ---"
q(){ ldapsearch -x -H ldap://localhost -D "$BIND_DN" -w "$BIND_PW" -b "$BASE" -LLL "$@" 2>/dev/null; }
chk "radbind resolves uid=alice"        "$(q '(uid=alice)' dn | grep -c '^dn:')"            "1"
chk "radbind CANNOT read userPassword"  "$(q '(uid=alice)' userPassword | grep -c 'userPassword')" "0"
chk "anonymous bind is blocked"         "$(ldapsearch -x -H ldap://localhost -b "$BASE" -LLL '(uid=alice)' dn 2>/dev/null | grep -c '^dn:')" "0"
ldapwhoami -x -H ldap://localhost -D "uid=alice,ou=students,ou=people,$BASE" -w "$ALICE_PW" >/dev/null 2>&1
chk "alice binds with correct password" "$?" "0"
ldapwhoami -x -H ldap://localhost -D "uid=alice,ou=students,ou=people,$BASE" -w "WrongPass" >/dev/null 2>&1
chk "alice rejected with wrong password" "$?" "49"
chk "alice is in group 'students'" "$(q -b "ou=groups,$BASE" "(member=uid=alice,ou=students,ou=people,$BASE)" cn | grep -c '^cn: students')" "1"

echo "--- Layer 2: RADIUS protocol (radtest / PAP) ---"
# NOTE: radtest prints "Expected Access-Accept got Access-Reject" on a
# reject, so a naive grep for "Access-Accept" matches BOTH outcomes.
# Anchor on the "Received" line or every negative test silently passes.
t(){ radtest "$1" "$2" "$RAD_IP" 0 "$SECRET" 2>&1 | grep -qE "^Received Access-Accept" && echo accept || echo reject; }
chk "alice   + correct pw -> Accept" "$(t alice "$ALICE_PW")" "accept"
chk "alice   + wrong   pw -> Reject" "$(t alice WrongPass)"   "reject"
chk "bob     + correct pw -> Accept" "$(t bob "$BOB_PW")"     "accept"
chk "carol   + correct pw -> Accept" "$(t carol "$CAROL_PW")" "accept"
chk "mallory (no account) -> Reject" "$(t mallory AnyPass)"   "reject"
chk "empty password       -> Reject" "$(t alice '')"          "reject"

echo "--- Layer 3: 802.1X EAP-TTLS/PAP (eapol_test) ---"
# Build a live supplicant profile from the committed template.
mk(){ sed -e "s|REPLACE_ME|$1|" -e "s|ca_cert=\"../certs/ca.pem\"|ca_cert=\"$2\"|" \
        tests/alice-ttls.conf.example > "$3"; }
e(){ eapol_test -c "$1" -a "$RAD_IP" -p 1812 -s "$SECRET" 2>&1; }

mk "$ALICE_PW" "$CA" /tmp/ok.conf
out=$(e /tmp/ok.conf)
chk "alice EAP-TTLS/PAP -> SUCCESS" "$(echo "$out" | tail -1)" "SUCCESS"
# SUCCESS alone is not enough: without usable MPPE keys the AP cannot
# derive a session key, so the client would associate and then fail.
chk "MPPE session keys derived" "$(echo "$out" | grep -c 'MPPE keys OK: 1')" "1"

mk "WrongPass" "$CA" /tmp/bad.conf
chk "alice wrong pw -> FAILURE" "$(e /tmp/bad.conf | tail -1)" "FAILURE"

# Rogue-AP test: supplicant must refuse a server cert from an untrusted
# CA. This is the attack WPA-Enterprise exists to prevent.
mk "$ALICE_PW" "/etc/ssl/certs/ca-certificates.crt" /tmp/badca.conf
chk "untrusted CA (rogue AP) -> FAILURE" "$(e /tmp/badca.conf | tail -1)" "FAILURE"

echo; echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
