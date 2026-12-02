#!/bin/bash
# Prints the SHA-1 of the valid code-signing identity named "$1" that expires
# last, or nothing when there is none.
#
# Xcode can mint a second "Apple Development: …" certificate with the same
# name, and `codesign --sign '<name>'` then fails as "ambiguous". Signing by
# hash avoids that. Either certificate keeps keychain ACLs and TCC grants: the
# designated requirement matches the certificate's CN, not its hash (ADR 0004).
set -euo pipefail
# Only the system tools, in the C locale. Either difference made every
# certificate's end date fail to parse, so nothing was printed and
# `make install` fell through to an ad-hoc signature (a new keychain and TCC
# principal on every install): nix's GNU `date` (first on PATH) has no `-j`,
# and `date -f "%b"` reads month names in the time locale ("oct." in ro_RO).
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
export LC_ALL=C
name="$1"
best_hash=""
best_end=0
while read -r hash; do
    pem=$(security find-certificate -a -Z -p -c "$name" 2>/dev/null \
        | awk -v h="$hash" '/^SHA-1 hash:/ { keep = ($3 == h) } keep && /BEGIN CERT/,/END CERT/ { if (keep) print }')
    [ -n "$pem" ] || continue
    end=$(date -j -f "%b %e %T %Y %Z" "$(printf '%s\n' "$pem" | openssl x509 -noout -enddate | cut -d= -f2)" +%s 2>/dev/null || echo 0)
    if [ "$end" -gt "$best_end" ]; then best_end=$end; best_hash=$hash; fi
done < <(security find-identity -v -p codesigning | grep -F "\"$name\"" | awk '{print $2}')
printf '%s' "$best_hash"
