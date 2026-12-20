#!/bin/bash
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
[ -f .env ] && . ./.env
: "${TEST_SECRET:?set TEST_SECRET in .env}"
: "${ALICE_PASSWORD:?set ALICE_PASSWORD in .env}"

RUN=/tmp/hwsim; mkdir -p "$RUN"
pass=0; fail=0
chk(){ if [ "$2" = "$3" ]; then echo "  PASS  $1"; pass=$((pass+1));
       else echo "  FAIL  $1 (got '$2', want '$3')"; fail=$((fail+1)); fi; }
has(){ grep -qE "$2" "$1" 2>/dev/null && echo yes || echo no; }

cleanup(){
    pkill -f "hostapd $RUN"             2>/dev/null
    pkill -x hostapd                    2>/dev/null
    pkill -f "wpa_supplicant -Dnl80211" 2>/dev/null
    pkill -x wpa_supplicant             2>/dev/null
    sleep 1
    rmmod mac80211_hwsim 2>/dev/null
}
trap cleanup EXIT

[ "$(id -u)" -eq 0 ] || { echo "FATAL: must run as root (needs CAP_SYS_MODULE)"; exit 1; }
for b in hostapd wpa_supplicant iw; do
    command -v "$b" >/dev/null || { echo "FATAL: $b not installed"; exit 1; }
done

echo "--- Setting up virtual radios ---"
systemctl stop wpa_supplicant 2>/dev/null || true
systemctl stop NetworkManager 2>/dev/null || true
cleanup 2>/dev/null

for i in $(seq 1 10); do
    lsmod 2>/dev/null | grep -q '^mac80211_hwsim' || break
    rmmod mac80211_hwsim 2>/dev/null
    sleep 0.5
done
if lsmod 2>/dev/null | grep -q '^mac80211_hwsim'; then
    echo "FATAL: mac80211_hwsim is loaded and will not unload."
    echo "  Something still holds the interfaces:"
    fuser -v /dev/rfkill 2>&1 | tail -5
    pgrep -a 'hostapd|wpa_supplicant' || true
    echo "  Kill those, or reboot the VM: limactl stop wifi-auth && limactl start wifi-auth"
    exit 1
fi

modprobe mac80211_hwsim radios=2 || {
    echo "FATAL: cannot load mac80211_hwsim."
    echo "  Docker Desktop's kernel does not ship it. Use a Lima or UTM"
    echo "  Ubuntu VM and run this there (see README)."
    exit 1; }
sleep 2
command -v rfkill >/dev/null && rfkill unblock all 2>/dev/null
ip link set wlan0 up 2>/dev/null
ip link set wlan1 down 2>/dev/null
chk "two virtual radios created" "$(ls /sys/class/ieee80211/ | wc -l)" "2"

sed "s|PLACEHOLDER_TEST_SECRET|$TEST_SECRET|g" hwsim/hostapd.conf > "$RUN/hostapd.conf"
sed -e "s|PLACEHOLDER_ALICE_PASSWORD|$ALICE_PASSWORD|" \
    -e "s|/opt/wifi-auth/certs/ca.pem|$ROOT/certs/ca.pem|" \
    hwsim/wpa_supplicant.conf > "$RUN/wpa.conf"
sed -e "s|PLACEHOLDER_ALICE_PASSWORD|WrongPass|" \
    -e "s|/opt/wifi-auth/certs/ca.pem|$ROOT/certs/ca.pem|" \
    hwsim/wpa_supplicant.conf > "$RUN/wpa-bad.conf"

if ! ss -lunp 2>/dev/null | grep -q ':1812'; then
    echo "FATAL: nothing is listening on UDP 1812."
    echo "  Start it first:  sudo -E ./scripts/start-radius.sh"
    exit 1
fi

echo "--- Starting hostapd (Authenticator) ---"
hostapd -dd "$RUN/hostapd.conf" > "$RUN/hostapd.log" 2>&1 &
for i in $(seq 1 30); do grep -q "AP-ENABLED" "$RUN/hostapd.log" && break; sleep 0.5; done
chk "hostapd brought the AP up" "$(has "$RUN/hostapd.log" 'AP-ENABLED')" "yes"
grep -q "AP-ENABLED" "$RUN/hostapd.log" || { echo "--- hostapd log ---"; tail -25 "$RUN/hostapd.log"; exit 1; }

echo "--- Associating (correct credentials) ---"
wpa_supplicant -Dnl80211 -iwlan1 -c "$RUN/wpa.conf" -dd > "$RUN/wpa.log" 2>&1 &
for i in $(seq 1 60); do grep -q "CTRL-EVENT-CONNECTED" "$RUN/wpa.log" && break; sleep 0.5; done

chk "supplicant reached CONNECTED" "$(has "$RUN/wpa.log" 'CTRL-EVENT-CONNECTED')" "yes"
chk "EAP authentication succeeded"  "$(has "$RUN/wpa.log" 'CTRL-EVENT-EAP-SUCCESS')" "yes"
state=$(wpa_cli -i wlan1 status 2>/dev/null | grep -oP '(?<=^wpa_state=).*')
chk "wpa_state is COMPLETED" "$state" "COMPLETED"
km=$(wpa_cli -i wlan1 status 2>/dev/null | grep -oP '(?<=^key_mgmt=).*')
case "$km" in "WPA2/IEEE 802.1X"*) ent=yes;; *) ent=no;; esac
chk "key_mgmt is WPA2 Enterprise, not PSK" "$ent" "yes"
chk "AP reports station connected" "$(has "$RUN/hostapd.log" 'AP-STA-CONNECTED')" "yes"
chk "AP saw RADIUS Access-Accept"  "$(has "$RUN/hostapd.log" 'Access-Accept|code=2')" "yes"

wpa_cli -i wlan1 terminate >/dev/null 2>&1; sleep 2

echo "--- Associating (wrong password - must fail) ---"
wpa_supplicant -Dnl80211 -iwlan1 -c "$RUN/wpa-bad.conf" -dd > "$RUN/wpa-bad.log" 2>&1 &
for i in $(seq 1 40); do grep -qE "CTRL-EVENT-EAP-FAILURE|CTRL-EVENT-CONNECTED" "$RUN/wpa-bad.log" && break; sleep 0.5; done
chk "wrong password -> EAP FAILURE" "$(has "$RUN/wpa-bad.log" 'CTRL-EVENT-EAP-FAILURE')" "yes"
chk "wrong password -> NOT connected" "$(has "$RUN/wpa-bad.log" 'CTRL-EVENT-CONNECTED')" "no"
pkill -f "wpa_supplicant -Dnl80211" 2>/dev/null

echo
echo "passed=$pass failed=$fail"
echo "logs: $RUN/hostapd.log  $RUN/wpa.log  $RUN/wpa-bad.log"
[ "$fail" -eq 0 ]
