#!/bin/bash
set -euo pipefail
OUT="${1:-ldap/02-users.ldif}"
ALICE_PW="${ALICE_PASSWORD:?set in .env}"
BOB_PW="${BOB_PASSWORD:?set in .env}"
CAROL_PW="${CAROL_PASSWORD:?set in .env}"
BIND_PW="${LDAP_BIND_PASSWORD:?set in .env}"
h() { slappasswd -h '{SSHA}' -s "$1"; }

cat > "$OUT" <<LDIF

dn: uid=alice,ou=students,ou=people,dc=campus,dc=local
objectClass: inetOrgPerson
objectClass: posixAccount
uid: alice
cn: Alice Hassan
sn: Hassan
mail: alice@campus.local
uidNumber: 10001
gidNumber: 10001
homeDirectory: /home/alice
userPassword: $(h "$ALICE_PW")

dn: uid=bob,ou=students,ou=people,dc=campus,dc=local
objectClass: inetOrgPerson
objectClass: posixAccount
uid: bob
cn: Bob Karim
sn: Karim
mail: bob@campus.local
uidNumber: 10002
gidNumber: 10001
homeDirectory: /home/bob
userPassword: $(h "$BOB_PW")

dn: uid=carol,ou=staff,ou=people,dc=campus,dc=local
objectClass: inetOrgPerson
objectClass: posixAccount
uid: carol
cn: Carol Ahmed
sn: Ahmed
mail: carol@campus.local
uidNumber: 20001
gidNumber: 20001
homeDirectory: /home/carol
userPassword: $(h "$CAROL_PW")

dn: cn=radbind,ou=services,dc=campus,dc=local
objectClass: simpleSecurityObject
objectClass: organizationalRole
cn: radbind
description: Read-only bind account used by FreeRADIUS. No write rights.
userPassword: $(h "$BIND_PW")
LDIF
echo "wrote $OUT"
