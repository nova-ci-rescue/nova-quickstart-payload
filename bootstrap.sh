#!/usr/bin/env bash
set -euo pipefail

RELEASE="v0.1.0"
OWNER_REPO="nova-ci-rescue/nova-quickstart-payload"
BASE="https://github.com/${OWNER_REPO}/releases/download/${RELEASE}"

ARCHIVE_BASENAME="nova-quickstart.tar.gz"
ARCHIVE="/tmp/${ARCHIVE_BASENAME}"
CHECKSUM="/tmp/${ARCHIVE_BASENAME}.sha256"

curl -fsSL "$BASE/${ARCHIVE_BASENAME}" -o "$ARCHIVE"
curl -fsSL "$BASE/${ARCHIVE_BASENAME}.sha256" -o "$CHECKSUM"

# Robust checksum verification (avoids filename dependency in -c)
EXPECTED_HASH="$(cut -d' ' -f1 "$CHECKSUM" | tr -d '\r\n')"
ACTUAL_HASH="$(shasum -a 256 "$ARCHIVE" | awk '{print $1}')"
if [ -z "$EXPECTED_HASH" ] || [ "$EXPECTED_HASH" != "$ACTUAL_HASH" ]; then
  echo "Checksum mismatch" >&2
  echo "Expected: $EXPECTED_HASH" >&2
  echo "Actual:   $ACTUAL_HASH" >&2
  exit 1
fi

WORKDIR="$(mktemp -d)"
tar -xzf "$ARCHIVE" -C "$WORKDIR"
exec bash "$WORKDIR/quickstart/quickstart-cli.sh" "$@"
