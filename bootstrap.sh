#!/usr/bin/env bash
set -euo pipefail

RELEASE="v0.1.0"
OWNER_REPO="nova-ci-rescue/nova-quickstart-payload"
BASE="https://github.com/${OWNER_REPO}/releases/download/${RELEASE}"

# Use filenames that match the checksum content
ARCHIVE_BASENAME="nova-quickstart.tar.gz"
ARCHIVE="/tmp/${ARCHIVE_BASENAME}"
CHECKSUM="/tmp/${ARCHIVE_BASENAME}.sha256"

curl -fsSL "$BASE/${ARCHIVE_BASENAME}" -o "$ARCHIVE"
curl -fsSL "$BASE/${ARCHIVE_BASENAME}.sha256" -o "$CHECKSUM"

# Verify checksum from the same directory the checksum expects
(cd /tmp && shasum -a 256 -c "${CHECKSUM}")

WORKDIR="$(mktemp -d)"
tar -xzf "$ARCHIVE" -C "$WORKDIR"
exec bash "$WORKDIR/quickstart/quickstart-cli.sh" "$@"
