#!/bin/bash
# =====================================================================
# REAL 802.1X ASSOCIATION TEST - all three roles, no hardware.
#
#   Supplicant     wpa_supplicant on wlan1   (stands in for the iPhone)
#   Authenticator  hostapd on wlan0          (the AP you don't own)
#   Auth Server    FreeRADIUS -> OpenLDAP
#
# mac80211_hwsim provides two virtual radios. mac80211 treats them as
# ordinary hardware, and frames are really encrypted over the virtual
# air interface - so this exercises the genuine EAPOL state machine,
# 4-way handshake and PMK derivation, not a mock.
#
# What this does NOT prove: real RF, real driver quirks, and the iPhone's
# own supplicant. Those need an actual AP.
#
# REQUIRES: root, and a kernel with mac80211_hwsim (Ubuntu generic has
# it). Will NOT work in Docker Desktop's LinuxKit VM - use a Lima/UTM
# Ubuntu VM. See README.
# =====================================================================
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
# Count-based checks break when a line is logged twice. Ask yes/no.
has(){ grep -qE "$2" "$1" 2>/dev/null && echo yes || echo no; }

cleanup(){
    # Kill broadly, not just our own command lines: anything still
    # holding wlan0 stops the next run from configuring the driver.
    pkill -f "hostapd $RUN"             2>/dev/null
    pkill -x hostapd                    2>/dev/null
    pkill -f "wpa_supplicant -Dnl80211" 2>/dev/null
    pkill -x wpa_supplicant             2>/dev/null
    sleep 1
    rmmod mac80211_hwsim 2>/dev/null
}
trap cleanup EXIT

# ---------- preflight ----------
[ "$(id -u)" -eq 0 ] || { echo "FATAL: must run as root (needs CAP_SYS_MODULE)"; exit 1; }
for b in hostapd wpa_supplicant iw; do
    command -v "$b" >/dev/null || { echo "FATAL: $b not installed"; exit 1; }
done

echo "--- Setting up virtual radios ---"
# Anything that manages interfaces will grab wlan0 the moment hwsim
# creates it, and hostapd then dies with "Could not configure driver
# mode" / "Match already configured".
systemctl stop wpa_supplicant 2>/dev/null || true
systemctl stop NetworkManager 2>/dev/null || true
cleanup 2>/dev/null

# Reusing radios left over from a previous run keeps that run's frame
# registrations, which is the same failure. Force a clean reload: the
# radios must be NEW, not merely present.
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
ip link set wlan1 down 2>/dev/null   # supplicant brings it up itself
chk "two virtual radios created" "$(ls /sys/class/ieee80211/ | wc -l)" "2"

# ---------- render configs with real secrets ----------
sed "s|PLACEHOLDER_TEST_SECRET|$TEST_SECRET|g" hwsim/hostapd.conf > "$RUN/hostapd.conf"
sed -e "s|PLACEHOLDER_ALICE_PASSWORD|$ALICE_PASSWORD|" \
    -e "s|/opt/wifi-auth/certs/ca.pem|$ROOT/certs/ca.pem|" \
    hwsim/wpa_supplicant.conf > "$RUN/wpa.conf"
sed -e "s|PLACEHOLDER_ALICE_PASSWORD|WrongPass|" \
    -e "s|/opt/wifi-auth/certs/ca.pem|$ROOT/certs/ca.pem|" \
    hwsim/wpa_supplicant.conf > "$RUN/wpa-bad.conf"

# ---------- is the Authentication Server even running? ----------
# Without this the run fails at "no Access-Accept" and reads as a
# wireless fault when RADIUS simply is not listening.
if ! ss -lunp 2>/dev/null | grep -q ':1812'; then
    echo "FATAL: nothing is listening on UDP 1812."
    echo "  Start it first:  sudo -E ./scripts/start-radius.sh"
    exit 1
fi

# ---------- start the Authenticator ----------
echo "--- Starting hostapd (Authenticator) ---"
hostapd -dd "$RUN/hostapd.conf" > "$RUN/hostapd.log" 2>&1 &
for i in $(seq 1 30); do grep -q "AP-ENABLED" "$RUN/hostapd.log" && break; sleep 0.5; done
chk "hostapd brought the AP up" "$(has "$RUN/hostapd.log" 'AP-ENABLED')" "yes"
grep -q "AP-ENABLED" "$RUN/hostapd.log" || { echo "--- hostapd log ---"; tail -25 "$RUN/hostapd.log"; exit 1; }

# ---------- associate (correct credentials) ----------
echo "--- Associating (correct credentials) ---"
wpa_supplicant -Dnl80211 -iwlan1 -c "$RUN/wpa.conf" -dd > "$RUN/wpa.log" 2>&1 &
for i in $(seq 1 60); do grep -q "CTRL-EVENT-CONNECTED" "$RUN/wpa.log" && break; sleep 0.5; done

chk "supplicant reached CONNECTED" "$(has "$RUN/wpa.log" 'CTRL-EVENT-CONNECTED')" "yes"
chk "EAP authentication succeeded"  "$(has "$RUN/wpa.log" 'CTRL-EVENT-EAP-SUCCESS')" "yes"
state=$(wpa_cli -i wlan1 status 2>/dev/null | grep -oP '(?<=^wpa_state=).*')
chk "wpa_state is COMPLETED" "$state" "COMPLETED"
# wpa_supplicant reports "WPA2/IEEE 802.1X/EAP", not the bare string.
# Match the prefix: what matters is 802.1X rather than WPA2-PSK.
km=$(wpa_cli -i wlan1 status 2>/dev/null | grep -oP '(?<=^key_mgmt=).*')
case "$km" in "WPA2/IEEE 802.1X"*) ent=yes;; *) ent=no;; esac
chk "key_mgmt is WPA2 Enterprise, not PSK" "$ent" "yes"
# The AP's own view: the station is authorized, i.e. the 4-way handshake
# completed using a PMK derived from the EAP exchange.
chk "AP reports station connected" "$(has "$RUN/hostapd.log" 'AP-STA-CONNECTED')" "yes"
chk "AP saw RADIUS Access-Accept"  "$(has "$RUN/hostapd.log" 'Access-Accept|code=2')" "yes"

wpa_cli -i wlan1 terminate >/dev/null 2>&1; sleep 2

# ---------- negative: wrong password must NOT associate ----------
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
