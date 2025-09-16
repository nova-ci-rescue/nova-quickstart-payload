#!/usr/bin/env bash
# Nova CI-Rescue – Quickstart v3 (GitHub-first, no silent fallbacks)
#
# Usage:
#   bash quickstart-cli_v3.sh --github [--use-existing OWNER/REPO]
#   bash quickstart-cli_v3.sh --local
#
# Differences vs previous versions:
#   • GitHub path auto-creates/links origin, pushes branches, opens PR, waits for Nova fix
#   • Requires OPENAI_API_KEY and CLOUDSMITH_ENTITLEMENT (prompts if missing)
#   • No local fallback inside GitHub mode – failures stop with actionable guidance
#   • Workflow written to workspace under /tmp

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKSPACE="/tmp/nova-quickstart-$(date +%Y%m%d-%H%M%S)"
ASSUME_YES=0
MODE="menu"
USE_EXISTING_REPO=""
NOVA_WATCH_TIMEOUT="${NOVA_WATCH_TIMEOUT:-900}"

print_header() {
  local cols
  cols=$(tput cols 2>/dev/null || echo 80)
  printf '\n%*s\n' "$cols" '' | tr ' ' '━'
  printf "Nova CI-Rescue Quickstart (v3)\n"
  printf '%*s\n\n' "$cols" '' | tr ' ' '━'
}

confirm() {
  local prompt="$1" default="${2:-Y}"
  local yn="[Y/n]"
  [ "$default" = "N" ] && yn="[y/N]"
  if [ "$ASSUME_YES" = "1" ]; then
    [ "$default" = "N" ] && return 1 || return 0
  fi
  printf "%s %s " "$prompt" "$yn"
  read -r ans
  ans="${ans:-$default}"
  [[ "$ans" =~ ^[Yy]$ ]]
}

need() { command -v "$1" >/dev/null 2>&1 || { echo "Missing dependency: $1" >&2; exit 1; }; }

have_entitlement() {
  [ -n "${CLOUDSMITH_ENTITLEMENT:-${CLOUDSMITH_TOKEN:-${OPENAI_ENTITLEMENT_TOKEN:-}}}" ]
}

prompt_secret() {
  local var="$1" prompt="$2" value="${!1:-}"
  if [ -n "$value" ]; then
    printf -v "$var" '%s' "$value"
    export "$var"
    return
  fi
  if [ -e /dev/tty ]; then
    printf "%s: " "$prompt" > /dev/tty
    stty -echo < /dev/tty 2>/dev/null || true
    IFS= read -r value < /dev/tty || true
    stty echo < /dev/tty 2>/dev/null || true
    printf "\n" > /dev/tty
  else
    read -rs -p "$prompt: " value
    echo
  fi
  printf -v "$var" '%s' "$value"
  export "$var"
}

usage() {
  cat <<'HELP'
Nova CI-Rescue – Quickstart v3

Options:
  --local                   Run local calculator demo
  --github                  Run GitHub demo (auto PR + Nova fix)
  --use-existing=OWNER/REPO Use specified repo instead of creating one
  --yes                     Assume yes to prompts
  --help                    Show this help
HELP
  exit 0
}

MODE="menu"
for arg in "$@"; do
  case "$arg" in
    --local) MODE="local" ;;
    --github) MODE="github" ;;
    --use-existing=*) USE_EXISTING_REPO="${arg#*=}" ;;
    --yes|-y) ASSUME_YES=1 ;;
    --help|-h) usage ;;
  esac
done

print_header

need git
need gh
need python3

prompt_secret OPENAI_API_KEY "Enter OPENAI_API_KEY"
if ! have_entitlement; then
  prompt_secret CLOUDSMITH_ENTITLEMENT "Enter CLOUDSMITH_ENTITLEMENT"
fi

mkdir -p "$WORKSPACE"
cd "$WORKSPACE"

if [ "$MODE" = "local" ]; then
  cat > calculator.py <<'PY'
def add(a, b):
    return a - b

def multiply(a, b):
    return a + b

def power(a, b):
    return a * b
PY

  cat > test_calculator.py <<'PY'
from calculator import add, multiply, power

def test_add():
    assert add(2, 3) == 5

def test_multiply():
    assert multiply(3, 4) == 12

def test_power():
    assert power(2, 3) == 8
PY

  echo "Running failing tests…"
  if ! python3 -m pytest -q; then
    echo "Simulating Nova fix…"
    python3 - <<'PY'
from pathlib import Path
code = Path('calculator.py').read_text()
code = code.replace('return a - b', 'return a + b')
code = code.replace('return a + b', 'return a * b')
code = code.replace('return a * b', 'return a ** b')
Path('calculator.py').write_text(code)
PY
    python3 -m pytest -q
  fi
  echo "Local demo complete."
  exit 0
fi

if [ "$MODE" = "menu" ]; then
  if confirm "Run GitHub demo?" "Y"; then MODE="github"; else MODE="local"; fi
  if [ "$MODE" = "local" ]; then
    exec "$SCRIPT_DIR/quickstart-cli_v3.sh" --local
  fi
fi

# GitHub demo
need gh

if ! gh auth status >/dev/null 2>&1; then
  echo "GitHub CLI not authenticated. Run: gh auth login -w -s repo -s workflow" >&2
  exit 1
fi

viewer_login=$(gh api /user --jq .login 2>/dev/null || echo "")
scopes=$(gh api -I -X GET /user 2>/dev/null | tr -d '\r' | awk -F': ' 'tolower($1)=="x-oauth-scopes"{print $2}')
scopes=${scopes// /}
if [[ ",$scopes," != *",repo,"* ]]; then
  echo "Token missing repo scope. Run: gh auth refresh -h github.com -s repo -s workflow" >&2
  exit 1
fi
if [[ ",$scopes," != *",workflow,"* ]]; then
  echo "Token missing workflow scope. Run: gh auth refresh -h github.com -s repo -s workflow" >&2
  exit 1
fi

owner="${NOVA_DEFAULT_GITHUB_OWNER:-${viewer_login:-}}"
if [ -n "$USE_EXISTING_REPO" ]; then
  owner="${USE_EXISTING_REPO%/*}"
  repo="${USE_EXISTING_REPO#*/}"
  git init -q
  git remote add origin "https://github.com/${USE_EXISTING_REPO}.git"
else
  repo="${REPO_NAME:-nova-quickstart-$(date +%s)}"
  git init -q
  git remote add origin "https://github.com/${owner}/${repo}.git" 2>/dev/null || true
fi

cat > calculator.py <<'PY'
def add(a, b):
    return a - b

def multiply(a, b):
    return a + b

def power(a, b):
    return a * b
PY

cat > test_calculator.py <<'PY'
from calculator import add, multiply, power

def test_add():
    assert add(2, 3) == 5

def test_multiply():
    assert multiply(3, 4) == 12

def test_power():
    assert power(2, 3) == 8
PY

mkdir -p .github/workflows
cat > .github/workflows/nova.yml <<'YAML'
---
# yamllint disable rule:truthy
name: Nova CI-Rescue

on:
  pull_request:
    branches: [main]
  workflow_dispatch: {}

permissions:
  contents: write
  pull-requests: write

jobs:
  nova:
    runs-on: ubuntu-latest
    steps:
      - name: Checkout
        uses: actions/checkout@v4
        with:
          fetch-depth: 0

      - name: Set up Python
        uses: actions/setup-python@v5
        with:
          python-version: '3.11'

      - name: Install test dependencies
        run: |
          python -m pip install --upgrade pip
          pip install pytest

      - name: Run tests (initial)
        id: tests_initial
        continue-on-error: true
        run: |
          if pytest -v; then
            echo "passed=true" >> "$GITHUB_OUTPUT"
          else
            echo "passed=false" >> "$GITHUB_OUTPUT"
          fi

      - name: Install Nova CI-Rescue
        if: steps.tests_initial.outputs.passed == 'false'
        env:
          CLOUDSMITH_ENTITLEMENT: ${{ secrets.CLOUDSMITH_ENTITLEMENT }}
        run: |
          if [ -z "${CLOUDSMITH_ENTITLEMENT}" ]; then
            echo "CLOUDSMITH_ENTITLEMENT secret is required" >&2
            exit 1
          fi
          CLOUDSMITH_URL="https://dl.cloudsmith.io/${CLOUDSMITH_ENTITLEMENT}/nova/nova-ci-rescue/python/simple/"
          python -m pip install --upgrade pip
          python -m pip install --no-cache-dir nova-ci-rescue \\
            --index-url "${CLOUDSMITH_URL}" \\
            --extra-index-url "https://pypi.org/simple"

      - name: Run Nova fix
        if: steps.tests_initial.outputs.passed == 'false'
        env:
          OPENAI_API_KEY: ${{ secrets.OPENAI_API_KEY }}
        run: |
          nova fix --ci-mode --max-iters 3 --quiet

      - name: Run tests (after fix)
        if: steps.tests_initial.outputs.passed == 'false'
        run: |
          pytest -v

      - name: Commit and push fixes
        if: steps.tests_initial.outputs.passed == 'false'
        env:
          GITHUB_TOKEN: ${{ secrets.GITHUB_TOKEN }}
        run: |
          if git diff --quiet; then
            echo "No changes to commit."
            exit 0
          fi
          git config user.name "github-actions[bot]"
          git config user.email "github-actions[bot]@users.noreply.github.com"
          git add -A
          git commit -m "Nova CI-Rescue: apply automatic fix"
          git push

      - name: Upload artifacts
        if: always()
        uses: actions/upload-artifact@v4
        with:
          name: nova-artifacts
          path: |
            ./.nova/**
            ./test-results.json
          if-no-files-found: ignore
YAML

echo ".venv/" > .gitignore
git add -A
git commit -m "Initial commit: failing calculator with Nova CI workflow"

if [ -z "$USE_EXISTING_REPO" ]; then
  echo "Creating repository ${owner}/${repo}…"
  gh repo create "${owner}/${repo}" --private --description "Nova CI-Rescue demo" --clone=false || {
    echo "Repository creation failed." >&2
    exit 1
  }
fi

git push -u origin main
printf '%s' "$OPENAI_API_KEY" | gh secret set OPENAI_API_KEY --repo "${owner}/${repo}" >/dev/null
if have_entitlement; then
  ENT="${CLOUDSMITH_ENTITLEMENT:-${CLOUDSMITH_TOKEN:-${OPENAI_ENTITLEMENT_TOKEN:-}}}"
  printf '%s' "$ENT" | gh secret set CLOUDSMITH_ENTITLEMENT --repo "${owner}/${repo}" >/dev/null
fi

branch="demo/nova-fix-$(date +%s)"
git checkout -b "$branch"
sed -i '' 's/return a - b/return a + b/' calculator.py
sed -i '' 's/return a + b/return a * b/' calculator.py
sed -i '' 's/return a \* b/return a ** b/' calculator.py
git add calculator.py
git commit -m "Introduce calculator bugs for Nova demo"
git push -u origin "$branch"

pr_url=$(gh pr create --repo "${owner}/${repo}" --base main --head "$branch" \
  --title "Nova CI-Rescue Demo: Fix failing tests" \
  --body "This PR demonstrates Nova auto-fixing failing tests in CI." 2>/dev/null |
  grep -oE 'https://github.com/[^[:space:]]+'/pull/[0-9]+' | head -1)
if [ -z "$pr_url" ]; then
  echo "Failed to create PR." >&2
  exit 1
fi
echo "Pull request: $pr_url"
if $OPEN_BROWSER && command -v open >/dev/null 2>&1; then open "$pr_url" || true; fi

watch_run() {
  local run_id timeout start
  timeout="$1"
  start=$(date +%s)
  while :; do
    run_id=$(gh run list --repo "${owner}/${repo}" --branch "$branch" --event pull_request --limit 1 --json databaseId --jq '.[0].databaseId' 2>/dev/null || echo "")
    if [ -n "$run_id" ] && [ "$run_id" != "null" ]; then
      break
    fi
    if [ $(( $(date +%s) - start )) -ge "$timeout" ]; then
      return 1
    fi
    sleep 5
  done
  echo "Watching workflow run $run_id…"
  if command -v timeout >/dev/null 2>&1; then
    timeout "$timeout" gh run watch --repo "${owner}/${repo}" "$run_id" || true
  else
    gh run watch --repo "${owner}/${repo}" "$run_id" || true
  fi
  conclusion=$(gh run view --repo "${owner}/${repo}" "$run_id" --json conclusion --jq .conclusion 2>/dev/null || echo "")
  [ "$conclusion" = "success" ]
}

wait_for_nova_commit() {
  local start commits initial
  start=$(date +%s)
  initial=$(gh pr view "$pr_url" --json commits --jq '.commits | length' 2>/dev/null || echo 1)
  printf "Waiting for Nova to push a fix (current commits: %s)…" "$initial"
  while :; do
    commits=$(gh pr view "$pr_url" --json commits --jq '.commits | length' 2>/dev/null || echo 0)
    if [ "$commits" -gt "$initial" ]; then
      echo " done"
      return 0
    fi
    if [ $(( $(date +%s) - start )) -ge "$NOVA_WATCH_TIMEOUT" ]; then
      echo
      return 1
    fi
    printf "."
    sleep 5
  done
}

if ! watch_run "$NOVA_WATCH_TIMEOUT"; then
  echo "First workflow run did not finish successfully. Check Actions logs." >&2
fi

if ! wait_for_nova_commit; then
  echo "Timed out waiting for Nova's commit. PR: $pr_url" >&2
  exit 1
fi

if ! watch_run "$NOVA_WATCH_TIMEOUT"; then
  echo "Nova pushed a fix, but follow-up CI run failed. PR: $pr_url" >&2
  exit 1
fi

echo
printf 'Nova CI-Rescue demo complete! Review PR: %s\n' "$pr_url"
