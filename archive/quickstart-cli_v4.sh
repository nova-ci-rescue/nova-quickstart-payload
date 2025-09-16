#!/usr/bin/env bash
# Nova CI-Rescue Quickstart v4 — integrates gh-wireup helpers (GitHub-first)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/scripts/gh-wireup.sh"

ASSUME_YES=0
MODE="menu"
USE_EXISTING_REPO=""
OPEN_BROWSER=false
WORKSPACE="/tmp/nova-quickstart-$(date +%Y%m%d-%H%M%S)"
DEMO_BRANCH_NAME="demo/nova-fix-$(date +%s)"
NOVA_WATCH_TIMEOUT="${NOVA_WATCH_TIMEOUT:-900}"

usage() {
  cat <<'HELP'
Nova CI-Rescue Quickstart v4

Options:
  --github                  Run GitHub demo (default menu prompts)
  --local                   Run local calculator demo
  --use-existing=OWNER/REPO Push into existing repository (requires git remote access)
  --open-browser            Auto-open PR in browser
  --yes                     Skip interactive confirmations
  --help                    Show this help

Environment:
  OPENAI_API_KEY            Required for Nova
  CLOUDSMITH_ENTITLEMENT    Required for installing nova-ci-rescue
HELP
  exit 0
}

for arg in "$@"; do
  case "$arg" in
    --github) MODE="github" ;;
    --local) MODE="local" ;;
    --use-existing=*) USE_EXISTING_REPO="${arg#*=}" ;;
    --open-browser) OPEN_BROWSER=true ;;
    --yes|-y) ASSUME_YES=1 ;;
    --help|-h) usage ;;
  esac
done

printf '\n================ Nova CI-Rescue Quickstart v4 ================\n\n'

need() { command -v "$1" >/dev/null 2>&1 || { echo "Missing dependency: $1" >&2; exit 1; }; }
need python3
need git

prompt_secret() {
  local var="$1" prompt="$2" value="${!1:-}"
  if [ -n "$value" ]; then
    export "$var"="$value"
    return
  fi
  if [ -e /dev/tty ]; then
    printf "%s: " "$prompt" > /dev/tty
    stty -echo < /dev/tty 2>/dev/null || true
    IFS= read -r value < /dev/tty || true
    stty echo < /dev/tty 2>/dev/null || true
    printf "\n" > /dev/tty
  elif [ -t 0 ]; then
    read -rs -p "$prompt: " value
    echo
  else
    echo "Error: No TTY for secret prompt. Export $var." >&2
    exit 1
  fi
  [ -z "$value" ] && { echo "Error: $var cannot be empty." >&2; exit 1; }
  export "$var"="$value"
}

open_url() {
  local url="$1"
  if command -v gh >/dev/null 2>&1; then
    gh pr view "$url" --web >/dev/null 2>&1 && return 0
  fi
  case "$(uname)" in
    Darwin) command -v open >/dev/null 2>&1 && open "$url" >/dev/null 2>&1 && return 0 ;;
  esac
  if command -v xdg-open >/dev/null 2>&1; then
    xdg-open "$url" >/dev/null 2>&1 && return 0
  fi
  if command -v powershell.exe >/dev/null 2>&1; then
    powershell.exe -NoProfile -Command "Start-Process '$url'" >/dev/null 2>&1 && return 0
  fi
  if command -v start >/dev/null 2>&1; then
    start "$url" >/dev/null 2>&1 && return 0
  fi
  echo "Open this URL in your browser: $url"
  return 1
}

if [ "$MODE" = "menu" ]; then
  printf "Select demo mode:\n  1) GitHub (PR auto-fix)\n  2) Local\n"
  if [ "$ASSUME_YES" = "1" ]; then
    MODE="github"
  else
    read -r -p "Choose [1/2]: " ans
    [ "$ans" = "2" ] && MODE="local" || MODE="github"
  fi
fi

if [ "$MODE" = "local" ]; then
  mkdir -p "$WORKSPACE"
  cd "$WORKSPACE"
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
  python3 -m pytest -q || true
  python3 - <<'PY'
from pathlib import Path
code = Path('calculator.py').read_text()
code = code.replace('return a - b', 'return a + b')
code = code.replace('return a + b', 'return a * b')
code = code.replace('return a * b', 'return a ** b')
Path('calculator.py').write_text(code)
PY
  echo "Running tests after simulated fix…"
  python3 -m pytest -q
  echo "Local demo complete. Workspace: $WORKSPACE"
  exit 0
fi

# GitHub path
need gh
prompt_secret OPENAI_API_KEY "Enter your OpenAI API key"
prompt_secret CLOUDSMITH_ENTITLEMENT "Enter your Cloudsmith entitlement token"

mkdir -p "$WORKSPACE"
cd "$WORKSPACE"

# Create sample project (main branch is correct; feature branch introduces bugs)
cat > calculator.py <<'PY'
def add(a, b):
    return a + b

def multiply(a, b):
    return a * b

def power(a, b):
    return a ** b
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
cp "$SCRIPT_DIR/.github/workflows/nova.yml" .github/workflows/nova.yml

echo ".venv/" > .gitignore

git init -q
git branch -M main

git add -A
git commit -m "Initial commit: working calculator with Nova CI workflow"

git checkout -b "$DEMO_BRANCH_NAME"
cat > calculator.py <<'PY'
def add(a, b):
    return a - b

def multiply(a, b):
    return a + b

def power(a, b):
    return a * b
PY

git add calculator.py
git commit -m "Introduce calculator bugs for Nova demo"

git checkout main

# GitHub automation
NOVA_GITHUB_OWNER="${NOVA_DEFAULT_GITHUB_OWNER:-}"  # optional override
if [ -n "$USE_EXISTING_REPO" ];
then
  REPO_OWNER="${USE_EXISTING_REPO%/*}"
  REPO_NAME="${USE_EXISTING_REPO#*/}"
  REPO_URL="https://github.com/${REPO_OWNER}/${REPO_NAME}.git"
  gh_check_auth
  gh repo view "$REPO_OWNER/$REPO_NAME" >/dev/null 2>&1 || { echo "Repo $USE_EXISTING_REPO not accessible." >&2; exit 1; }
else
  gh_check_auth
  gh_create_repo
fi

push_branches
set_github_secrets
open_pull_request

# Open PR if requested
if $OPEN_BROWSER; then
  open_url "$PR_URL" || true
else
  echo "PR: $PR_URL"
fi

# Watch CI runs
watch_ci_run "$NOVA_WATCH_TIMEOUT" || true

# Wait for Nova commit
start_ts=$(date +%s)
initial_commits=$(gh pr view "$PR_URL" --json commits --jq '.commits | length' 2>/dev/null || echo 1)
while :; do
  commits=$(gh pr view "$PR_URL" --json commits --jq '.commits | length' 2>/dev/null || echo 0)
  if [ "$commits" -gt "$initial_commits" ]; then
    echo "Nova pushed a fix commit."
    break
  fi
  if [ $(( $(date +%s) - start_ts )) -ge "$NOVA_WATCH_TIMEOUT" ]; then
    echo "Timed out waiting for Nova commit. PR: $PR_URL"
    exit 1
  fi
  sleep 5
  printf "."
done

watch_ci_run "$NOVA_WATCH_TIMEOUT" || true

echo
echo "Nova CI-Rescue demo complete! Review PR: $PR_URL"
echo "Workspace: $WORKSPACE"
