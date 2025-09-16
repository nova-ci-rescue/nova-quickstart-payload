#!/usr/bin/env bash
# gh-wireup.sh — Wire up GitHub for Nova quickstart
# - Adds/creates origin
# - Pushes main + current branch
# - Sets OPENAI_API_KEY (+ CLOUDSMITH_ENTITLEMENT if present)
# - Creates/locates PR and watches Actions with timeout/polling

set -euo pipefail

USE_EXISTING=""
VISIBILITY="--private"
WATCH_SECS=600

while [ $# -gt 0 ]; do
  case "$1" in
    --use-existing=*) USE_EXISTING="${1#*=}";;
    --use-existing) shift; USE_EXISTING="${1:-}";;
    --public)  VISIBILITY="--public";;
    --private) VISIBILITY="--private";;
    --timeout=*) WATCH_SECS="${1#*=}";;
    -h|--help)
      cat <<HELP
Usage: ${0##*/} [--use-existing OWNER/REPO] [--public|--private] [--timeout=SECS]
Run from inside the quickstart workspace to wire GitHub automatically.
HELP
      exit 0;;
    *)
      echo "Unknown arg: $1" >&2
      exit 2;;
  esac
  shift || true
done

have() { command -v "$1" >/dev/null 2>&1; }
need() { have "$1" || { echo "Missing dependency: $1" >&2; exit 1; }; }
strip_slug() { sed -E 's#(.*/|.*:)([^/]+/[^/]+?)(\.git)?$#\2#'; }

ensure_auth() {
  need gh; need git
  gh auth status >/dev/null 2>&1 || {
    echo "GitHub CLI not authenticated."
    echo "Run: gh auth login -w -s repo -s workflow"
    exit 1
  }
}

prompt_secret() {
  local value="${!1:-}" prompt="$2"
  [ -n "$value" ] && { echo "$value"; return; }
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
  echo "$value"
}

watch_run() {
  local run_id="$1" repo="$2" secs="$WATCH_SECS"
  if have timeout;  then timeout  "$secs" gh run watch -R "$repo" "$run_id" || true; return; fi
  if have gtimeout; then gtimeout "$secs" gh run watch -R "$repo" "$run_id" || true; return; fi
  echo "Polling run for up to ${secs}s…"
  local start
  start=$(date +%s)
  while :; do
    local status conclusion
    status=$(gh run view -R "$repo" "$run_id" --json status --jq .status 2>/dev/null || echo "")
    conclusion=$(gh run view -R "$repo" "$run_id" --json conclusion --jq .conclusion 2>/dev/null || echo "")
    [ -n "$status" ] && echo "  • status: $status${conclusion:+, conclusion: $conclusion}"
    [ "$status" = "completed" ] && break
    [ $(( $(date +%s) - start )) -ge "$secs" ] && { echo "Timed out. Check Actions page."; break; }
    sleep 3
  done
}

ensure_auth

git rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo "Run inside the quickstart git repo." >&2; exit 1; }

CURR_BRANCH=$(git rev-parse --abbrev-ref HEAD)
if [ "$CURR_BRANCH" = "HEAD" ]; then
  echo "Detached HEAD; checkout your demo branch and re-run." >&2
  exit 1
fi
if [[ "$CURR_BRANCH" =~ ^(main|master)$ ]]; then
  NEW="demo/nova-fix-$(date +%s)"
  git switch -c "$NEW"
  CURR_BRANCH="$NEW"
  echo "Switched to feature branch: $CURR_BRANCH"
fi

git show-ref --verify --quiet refs/heads/main || git branch main

if git remote get-url origin >/dev/null 2>&1; then
  REPO_FULL=$(git remote get-url origin | strip_slug)
  echo "Using existing origin: $REPO_FULL"
else
  if [ -n "$USE_EXISTING" ]; then
    [[ "$USE_EXISTING" == */* ]] || { echo "Invalid --use-existing (need OWNER/REPO)" >&2; exit 1; }
    git remote add origin "https://github.com/$USE_EXISTING.git"
    REPO_FULL="$USE_EXISTING"
    echo "Linked origin → $REPO_FULL"
  else
    OWNER=$(gh api user --jq .login)
    NAME="nova-demo-$(date +%s)"
    echo "Creating repo: $OWNER/$NAME ($VISIBILITY)"
    gh repo create "$OWNER/$NAME" "$VISIBILITY" --confirm >/dev/null
    git remote add origin "https://github.com/$OWNER/$NAME.git"
    REPO_FULL="$OWNER/$NAME"
    echo "Created origin → $REPO_FULL"
  fi
fi

echo "Pushing branches to origin…"
git push -u origin main >/dev/null 2>&1 || true
git push -u origin "$CURR_BRANCH"

echo "Configuring secrets…"
OPENAI_VALUE=$(prompt_secret OPENAI_API_KEY "Enter OPENAI_API_KEY (sk-…)")
[ -n "$OPENAI_VALUE" ] && printf %s "$OPENAI_VALUE" | gh secret set OPENAI_API_KEY -R "$REPO_FULL" >/dev/null \
  && echo "  ✓ OPENAI_API_KEY"
ENT_VALUE="${CLOUDSMITH_ENTITLEMENT:-${CLOUDSMITH_TOKEN:-}}"
if [ -n "$ENT_VALUE" ]; then
  printf %s "$ENT_VALUE" | gh secret set CLOUDSMITH_ENTITLEMENT -R "$REPO_FULL" >/dev/null \
    && echo "  ✓ CLOUDSMITH_ENTITLEMENT"
else
  echo "  ℹ CLOUDSMITH_ENTITLEMENT not provided (skipped)"
fi

PR_URL=$(gh pr view -R "$REPO_FULL" --head "$CURR_BRANCH" --json url --jq .url 2>/dev/null || true)
if [ -z "$PR_URL" ]; then
  PR_URL=$(gh pr create -R "$REPO_FULL" --base main --head "$CURR_BRANCH" \
            --title "Nova CI-Rescue Demo: Fix failing tests" \
            --body "PR opened by gh-wireup.sh so Actions can run Nova.")
fi
echo "Pull request: $PR_URL"

echo "Waiting for CI to start…"
sleep 8
RUN_ID=$(gh run list -R "$REPO_FULL" --limit 1 --json databaseId --jq '.[0].databaseId' 2>/dev/null || echo "")
if [ -n "$RUN_ID" ] && [ "$RUN_ID" != "null" ]; then
  echo "Actions: https://github.com/$REPO_FULL/actions/runs/$RUN_ID"
  watch_run "$RUN_ID" "$REPO_FULL"
else
  echo "No workflow run detected yet."
  echo "Check Actions: https://github.com/$REPO_FULL/actions"
fi

echo "Done."
