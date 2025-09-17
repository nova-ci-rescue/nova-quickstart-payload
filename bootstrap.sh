#!/usr/bin/env bash
set -euo pipefail

RELEASE="v0.1.0"
BASE="https://github.com/nova-ci-rescue/nova-quickstart-payload/releases/download/${RELEASE}"
ARCHIVE="/tmp/nova-quickstart-${RELEASE}.tar.gz"
CHECKSUM="/tmp/nova-quickstart-${RELEASE}.sha256"

curl -fsSL "$BASE/nova-quickstart.tar.gz" -o "$ARCHIVE"
curl -fsSL "$BASE/nova-quickstart.tar.gz.sha256" -o "$CHECKSUM"
shasum -a 256 -c "$CHECKSUM"

WORKDIR="$(mktemp -d)"
tar -xzf "$ARCHIVE" -C "$WORKDIR"
exec bash "$WORKDIR/quickstart/quickstart-cli.sh" "$@"
