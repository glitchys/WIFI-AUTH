# Cloud-Hosted Enterprise Wi-Fi Authentication (IEEE 802.1X)

WPA2/WPA3-Enterprise authentication against a cloud-hosted OpenLDAP
directory via FreeRADIUS. Each user authenticates with individual
credentials; no shared PSK.

## Status

| Layer | State |
|---|---|
| OpenLDAP DIT, ACLs, salted `{SSHA}` credentials | Working, verified |
| FreeRADIUS + LDAP bind-as-user | Working, verified |
| TLS certificate chain (own CA) | Working, verified |
| EAP-TTLS/PAP 802.1X handshake | Working, verified (`MPPE keys OK`) |
| Physical AP (Authenticator) | **Not done — needs hardware** |
| Cloud VPC deployment | Not done — runs locally so far |
| Dynamic VLAN assignment (stretch) | Not done — groups are in place for it |

`tests/run-tests.sh` → 14/14 passing.

## Architecture

```
  iPhone / Mac            Access Point              Cloud VM
  (Supplicant)   <-->    (Authenticator)   <-->   (Auth Server)
                          802.1X / EAPOL          UDP 1812/1813
                                                        |
                                                        | ldaps 636
                                                        v
                                                   OpenLDAP
                                                 (private subnet)
```

## Key design decision: EAP-TTLS/PAP + bind-as-user

The directory stores only salted `{SSHA}` hashes. SSHA is one-way, so
RADIUS can never obtain a "known good" password to compare against.
That rules out PEAP-MSCHAPv2, which needs a reversible or NT hash.

Instead:

1. The outer EAP-TTLS tunnel is established using the server certificate.
   The client's real username never crosses the air in cleartext — only
   the anonymous outer identity does.
2. Inside the tunnel, PAP carries the cleartext password.
3. FreeRADIUS binds as the read-only `radbind` account **only to resolve
   `uid` → DN**, then re-binds as that DN with the supplied password.

The password hash never leaves the directory, and `radbind` is denied
read access to `userPassword` by ACL. Verified by test.

## Directory tree

```
dc=campus,dc=local
├── ou=people
│   ├── ou=students     (alice, bob)
│   └── ou=staff        (carol)
├── ou=groups           (students, staff, wifi-users)
└── ou=services         (radbind — read-only, non-admin)
```

## Layout

```
ldap/     LDIF: structure, ACLs, groups
radius/   FreeRADIUS configs (secrets replaced by ${VARS})
scripts/  gen-users.sh — generates salted hashes, no cleartext committed
tests/    run-tests.sh — 3-layer verification suite
certs/    CA public cert only; keys are gitignored
```

## Verification layers

| Layer | Tool | What it proves |
|---|---|---|
| Directory | `ldapsearch`, `ldapwhoami` | DIT, ACLs, hashing |
| RADIUS | `radtest` | PAP → LDAP bind path |
| 802.1X | `eapol_test` | Full EAP-TTLS handshake + MPPE key derivation |

The rogue-AP test (`wrong CA → FAILURE`) proves the supplicant rejects a
server certificate it does not trust — the attack WPA-Enterprise exists
to stop.

## Running it

Requires Docker Desktop or OrbStack. macOS cannot run FreeRADIUS/slapd
natively in any usable way, so everything runs in a Linux container.

```bash
cp .env.example .env     # then change every value
docker compose build     # ~2 min; DH param generation is the slow part
docker compose run --rm radius          # brings the stack up, runs the suite
```

Expect `passed=16 failed=0`.

Other modes:

```bash
docker compose run --rm radius shell    # stack up, interactive shell
docker compose run --rm radius serve    # stack up, tail the debug log
```

## How to test

Three layers, each provable on its own, so a failure localises the fault.

**Layer 1 — directory only.** No RADIUS involved.

```bash
ldapsearch -x -H ldap://localhost -D cn=radbind,ou=services,dc=campus,dc=local \
  -w "$LDAP_BIND_PASSWORD" -b dc=campus,dc=local -LLL "(uid=alice)" dn

# must return NOTHING - proves the ACL hides the hash from RADIUS
ldapsearch ... "(uid=alice)" userPassword

ldapwhoami -x -H ldap://localhost \
  -D uid=alice,ou=students,ou=people,dc=campus,dc=local -w "$ALICE_PASSWORD"
```

**Layer 2 — RADIUS protocol.** No Wi-Fi involved.

```bash
radtest alice "$ALICE_PASSWORD" 127.0.0.1 0 "$TEST_SECRET"   # Access-Accept
radtest alice WrongPass         127.0.0.1 0 "$TEST_SECRET"   # Access-Reject
```

**Layer 3 — full 802.1X.** No access point involved.

```bash
eapol_test -c tests/alice-ttls.conf -a 127.0.0.1 -p 1812 -s "$TEST_SECRET"
```

Check for `SUCCESS` **and** `MPPE keys OK: 1`. The MPPE line is the one
that matters: it means usable WPA2-Enterprise session keys were derived.
`SUCCESS` with `mismatch: 1` means the handshake completed but the keys
are useless, and a real client would associate and then drop.

The rogue-AP test (untrusted CA → `FAILURE`) proves the supplicant
refuses a server certificate it does not trust. That is the attack
WPA-Enterprise exists to prevent, and it is worth demonstrating live.

**Always debug with `freeradius -X` running.** The reject reason appears
only in that log, never in the `radtest` output.

### Test harness gotcha

`radtest` prints `Expected Access-Accept got Access-Reject` on a reject,
so a naive `grep "Access-Accept"` matches **both** outcomes and every
negative test silently passes. The suite anchors on `^Received
Access-Accept`. This bug was live in an earlier version of the suite and
reported 3 false passes.

## What is left

1. **Access point.** TP-Link Deco does not support WPA2-Enterprise /
   RADIUS. Needs an Omada EAP, an OpenWrt router, or a Pi with hostapd.
2. **Cloud deployment.** Move RADIUS and LDAP to separate subnets in a
   VPC; open UDP 1812/1813 to the AP's public IP only; keep 389/636
   private; enable `start_tls` in `radius/mods-available/ldap`.
3. **Dynamic VLAN.** Groups already carry the VLAN mapping; add
   `Tunnel-Type`, `Tunnel-Medium-Type`, `Tunnel-Private-Group-ID`.

## Gotchas hit during the build

- Ubuntu ships FreeRADIUS pointed at the **snakeoil** certificate. Every
  supplicant rejects it with `unknown_ca`. Must repoint `tls-common`.
- `make destroycerts` deletes the `dh` file and `make` does not
  regenerate it; EAP then fails to initialise.
- The `ldap` and `Auth-Type LDAP` blocks appear in **both** `authorize`
  and `post-auth`. Enabling the wrong one gives
  `No Auth-Type found: rejecting the user` with no other clue.
- Certs generated as root are unreadable by the `freerad` user.
