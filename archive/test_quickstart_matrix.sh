#!/usr/bin/env bash
# Helper to exercise Nova quickstart scenarios sequentially.
# Prompts before each run so you can skip as needed.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEFAULT_OPEN_BROWSER=${DEFAULT_OPEN_BROWSER:-false}

ask() {
  local msg="$1" default="${2:-Y}" ans
  local prompt="[Y/n]"
  [ "$default" = "N" ] && prompt="[y/N]"
  read -r -p "$msg $prompt " ans || ans="$default"
  ans="${ans:-$default}"
  [[ "$ans" =~ ^[Yy]$ ]]
}

run_or_skip() {
  local description="$1" shift_cmd="$2"; shift
  if ask "$description" "Y"; then
    echo "→ $shift_cmd"
    (cd "$ROOT_DIR" && eval "$shift_cmd")
  else
    echo "Skipped: $shift_cmd"
  fi
}

cat <<'PREFACE'
Nova Quickstart Test Matrix
---------------------------
This script can run the following scenarios:
  1) Local demo
  2) GitHub demo (auto-create repo)
  3) GitHub demo using an existing repo (requires --use-existing)

Ensure OPENAI_API_KEY and CLOUDSMITH_ENTITLEMENT are exported when running
GitHub scenarios. Each step prompts before executing and aborts on failure.
PREFACE

run_or_skip "Run local demo?" "bash quickstart-cli_v4.sh --local --yes"

run_or_skip "Run GitHub demo (auto-create repo)?" "bash quickstart-cli_v4.sh --github --yes ${DEFAULT_OPEN_BROWSER:+--open-browser}"

echo "\nFor use-existing scenario, provide OWNER/REPO (leave empty to skip)."
read -r -p "Existing repo (OWNER/REPO): " EXISTING || EXISTING=""
if [ -n "$EXISTING" ]; then
  run_or_skip "Run GitHub demo on existing repo?" "bash quickstart-cli_v4.sh --github --use-existing=$EXISTING --yes ${DEFAULT_OPEN_BROWSER:+--open-browser}"
else
  echo "Skipping existing repo scenario."
fi

