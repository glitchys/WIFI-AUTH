#!/bin/bash
set -euo pipefail
REPO=$(cd "$(dirname "$0")/.." && pwd)
CERTDIR=/etc/freeradius/3.0/certs
cd "$CERTDIR"

sed -i '49,$ s/^organizationName.*=.*/organizationName = Campus Wireless/;
        49,$ s/^commonName.*=.*/commonName = Campus Wireless CA/;
        49,$ s/^emailAddress.*=.*/emailAddress = noc@campus.local/' ca.cnf
sed -i '49,$ s/^organizationName.*=.*/organizationName = Campus Wireless/;
        49,$ s/^commonName.*=.*/commonName = radius.campus.local/;
        49,$ s/^emailAddress.*=.*/emailAddress = noc@campus.local/' server.cnf
sed -i '47,$ s/^organizationName.*=.*/organizationName	= Campus Wireless/;
        47,$ s/^commonName.*=.*/commonName		= alice@campus.local/;
        47,$ s/^emailAddress.*=.*/emailAddress		= alice@campus.local/' client.cnf
sed -i 's/^default_days.*=.*/default_days = 1825/' ca.cnf server.cnf client.cnf

echo "[certs] generating CA + server + client certificates"
make destroycerts >/dev/null 2>&1 || true
make >/dev/null 2>&1 || true

if [ ! -f dh ]; then
    echo "[certs] generating DH parameters (slow, ~1 min)"
    openssl dhparam -out dh 2048 >/dev/null 2>&1
fi

chown -R freerad:freerad "$CERTDIR"
chmod 640 "$CERTDIR"/*.pem "$CERTDIR"/dh 2>/dev/null || true
chmod 644 "$CERTDIR"/ca.pem

for f in ca.pem server.pem dh; do
    [ -s "$CERTDIR/$f" ] || { echo "[certs] FATAL: $f missing"; exit 1; }
done
openssl verify -CAfile ca.pem server.pem >/dev/null || { echo "[certs] FATAL: chain does not verify"; exit 1; }

mkdir -p "$REPO/certs" && cp ca.pem "$REPO/certs/ca.pem"
echo "[certs] CA published to $REPO/certs/ca.pem"
echo "[certs] ok - chain verifies"
