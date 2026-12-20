#!/usr/bin/env bash
# Create a persistent local code-signing identity for macOS TCC development.
# This identity is trusted only in the current user's keychain and is not for
# app distribution or notarization.
set -euo pipefail

identity_name="Skyfall Local Development"
keychain="$(security default-keychain -d user | sed 's/^[[:space:]]*//; s/[[:space:]]*$//; s/^"//; s/"$//')"

if security find-identity -v -p codesigning 2>/dev/null | grep -Fq "\"$identity_name\""; then
	echo "==> $identity_name already exists in the user keychain"
	exit 0
fi

umask 077
temporary_directory="$(mktemp -d "${TMPDIR:-/tmp}/skyfall-codesign.XXXXXX")"
trap 'rm -rf "$temporary_directory"' EXIT
private_key="$temporary_directory/skyfall-local-codesign.key"
certificate="$temporary_directory/skyfall-local-codesign.crt"
identity_bundle="$temporary_directory/skyfall-local-codesign.p12"
bundle_password="$(openssl rand -hex 24)"

echo "==> generating a local-only signing certificate"
openssl req -x509 -newkey rsa:3072 -nodes -days 3650 \
	-subj "/CN=$identity_name" \
	-addext "basicConstraints=critical,CA:TRUE" \
	-addext "keyUsage=critical,digitalSignature,keyCertSign,cRLSign" \
	-addext "extendedKeyUsage=codeSigning" \
	-keyout "$private_key" -out "$certificate"

echo "==> importing identity into $keychain"
openssl pkcs12 -export -in "$certificate" -inkey "$private_key" \
	-out "$identity_bundle" -passout "pass:$bundle_password" -name "$identity_name"
security import "$identity_bundle" -k "$keychain" -f pkcs12 \
	-P "$bundle_password" -T /usr/bin/codesign
security add-trusted-cert -r trustRoot -p codeSign -k "$keychain" "$certificate"

if ! security find-identity -v -p codesigning 2>/dev/null | grep -Fq "\"$identity_name\""; then
	echo "local signing identity was imported but is not valid for code signing" >&2
	exit 1
fi
echo "==> ready: $identity_name"
