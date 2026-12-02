#!/usr/bin/env bash
# Create a stable self-signed code-signing identity for the dev loop.
#
# Why: `make app` signs the bundle so it can read Secrets from the login
# keychain. Ad-hoc signing (`codesign --sign -`) mints a fresh code identity
# on every rebuild, so the keychain ACL's "Always Allow" never sticks and
# `make relaunch` re-prompts for the login password every time. A stable,
# named identity makes every rebuild the same principal — see
# docs/adr/0004-stable-dev-codesigning-identity.md.
#
# Idempotent: if the identity already exists this script is a no-op.

set -euo pipefail

IDENTITY="Orchestrator Dev"
KEYCHAIN="${HOME}/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning "${KEYCHAIN}" 2>/dev/null \
    | grep -qF "${IDENTITY}"; then
    echo "Code-signing identity '${IDENTITY}' already present — nothing to do."
    exit 0
fi

echo "Creating self-signed code-signing identity '${IDENTITY}'…"

WORKDIR="$(mktemp -d)"
trap 'rm -rf "${WORKDIR}"' EXIT
KEY="${WORKDIR}/key.pem"
CRT="${WORKDIR}/cert.pem"
P12="${WORKDIR}/identity.p12"
P12_PASS="orchestrator-dev"

# Self-signed cert with the codeSigning extended-key-usage. macOS codesign
# requires the EKU; without it `codesign` rejects the identity.
openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "${KEY}" -out "${CRT}" -days 3650 \
    -subj "/CN=${IDENTITY}" \
    -addext "extendedKeyUsage=codeSigning" \
    -addext "keyUsage=digitalSignature" >/dev/null 2>&1

openssl pkcs12 -export \
    -inkey "${KEY}" -in "${CRT}" \
    -out "${P12}" -name "${IDENTITY}" \
    -passout "pass:${P12_PASS}" >/dev/null 2>&1

# Import key + cert into the login keychain. -T codesign lets the codesign
# tool use the private key without a per-invocation password prompt.
security import "${P12}" \
    -k "${KEYCHAIN}" \
    -P "${P12_PASS}" \
    -T /usr/bin/codesign >/dev/null

# Trust the cert for code signing. We trust it in the *user* domain (login
# keychain) — that is enough for codesign to accept it as a valid anchor for
# locally-built apps, and it needs no sudo / no System-keychain change.
security add-trusted-cert \
    -r trustRoot \
    -p codeSign \
    -k "${KEYCHAIN}" \
    "${CRT}"

# Allow codesign to read the key non-interactively in this and future runs.
security set-key-partition-list \
    -S apple-tool:,apple: \
    -s -k "" "${KEYCHAIN}" >/dev/null 2>&1 || true

echo "Done. '${IDENTITY}' is ready — 'make app' will now sign with it."
echo "First run of the rebuilt app will prompt once per Secrets item;"
echo "click 'Always Allow' and it will stay silent across future rebuilds."
