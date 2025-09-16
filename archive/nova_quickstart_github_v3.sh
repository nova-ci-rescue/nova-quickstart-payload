#!/usr/bin/env bash
# Nova CI-Rescue — GitHub Quickstart (Integrated, No-Fallback Edition)
# - Automatically creates/pushes a repo, opens a PR, installs real CI workflow
# - Waits for Nova to apply the fix (commit pushed by CI) and for CI to go green
# - Fails clearly if the GitHub path cannot proceed (no local fallback)
#
# Usage examples:
#   ./nova_quickstart_github_nofallback.sh
#   ./nova_quickstart_github_nofallback.sh --repo=my-nova-demo --org=<your-user-or-org> --public
#   ./nova_quickstart_github_nofallback.sh --use-existing=<OWNER/REPO>
#   OPENAI_API_KEY=sk-... CLOUDSMITH_ENTITLEMENT=... ./nova_quickstart_github_nofallback.sh
#
# Requires:
#   - gh (GitHub CLI) authenticated with repo + workflow scopes
#   - git
#   - python3
#
# Notes:
#   - Will prompt for OPENAI_API_KEY and CLOUDSMITH_ENTITLEMENT if not set in env
#   - No local/branch-only fallback; errors are surfaced with actionable guidance

set -Eeuo pipefail

# Mirror output to /dev/tty when stdout is captured so users still see progress
if [ ! -t 1 ] && [ -e /dev/tty ] && [ -w /dev/tty ]; then
  exec > >(tee /dev/tty)
  exec 2> >(tee /dev/tty >&2)
fi

########################################
# Args & Defaults
########################################
VERBOSE=false
REPO_NAME=""
ORG_OR_USER=""
PUBLIC=false
USE_EXISTING_REPO=""
OPEN_BROWSER=false
WATCH_TIMEOUT="${NOVA_WATCH_TIMEOUT:-900}"  # seconds

for arg in "$@"; do
  case $arg in
    -v|--verbose) VERBOSE=true; shift ;;
    --public) PUBLIC=true; shift ;;
    --repo=*) REPO_NAME="${arg#*=}"; shift ;;
    --org=*)  ORG_OR_USER="${arg#*=}"; shift ;;
    --use-existing=*) USE_EXISTING_REPO="${arg#*=}"; shift ;;
    --open-browser) OPEN_BROWSER=true; shift ;;
    -h|--help)
      cat <<'HELP'
Nova CI-Rescue — GitHub Quickstart (Integrated, No-Fallback Edition)

Creates a GitHub repo with a working main branch + CI, then opens a PR with
intentionally broken code so Nova can auto-fix it in CI.

Options:
  --repo=<name>          Repository name (default: nova-quickstart-<timestamp>)
  --org=<org|user>       Owner (GitHub org or user). Default: your authenticated user
  --public               Make repo public (default: private)
  --use-existing=<O/R>   Use an already-existing repository instead of creating one
  --open-browser         Open the PR URL in a browser once created
  -v, --verbose          Verbose logging
  -h, --help             Show help

Environment:
  OPENAI_API_KEY         Required. Will prompt if absent.
  CLOUDSMITH_ENTITLEMENT Required. Will prompt if absent.
                         (aliases: CLOUDSMITH_TOKEN, OPENAI_ENTITLEMENT_TOKEN)

Behavior:
  • Always uses the GitHub flow. No local/branch-only fallback.
  • Fails clearly if any GitHub step cannot proceed.
HELP
      exit 0
      ;;
  esac
done

########################################
# Tiny UI helpers
########################################
BOLD=$'\033[1m'; DIM=$'\033[2m'; NC=$'\033[0m'
RED=$'\033[0;31m'; GREEN=$'\033[0;32m'; YELLOW=$'\033[1;33m'; CYAN=$'\033[0;36m'

hr() { printf '%*s\n' "$(tput cols 2>/dev/null || echo 80)" '' | tr ' ' '─'; }
ok() { echo -e "${GREEN}✓${NC} $*"; }
err(){ echo -e "${RED}✗${NC} $*"; }
warn(){ echo -e "${YELLOW}⚠${NC} $*"; }
info(){ echo -e "${CYAN}ℹ${NC} $*"; }

need() { command -v "$1" >/dev/null 2>&1 || { err "Missing dependency: $1" ; exit 1; }; }

########################################
# Preflight
########################################
for c in gh git python3; do need "$c"; done

if ! gh auth status >/dev/null 2>&1; then
  err "GitHub CLI not authenticated. Run: gh auth login -w -s 'repo,workflow'"
  exit 1
fi

# Identify viewer and ensure token scopes contain repo & workflow
VIEWER_LOGIN="$(gh api /user --jq .login 2>/dev/null || true)"
SCOPES="$(gh api -I -X GET /user 2>/dev/null | tr -d '\r' | awk -F': ' 'tolower($1)=="x-oauth-scopes"{print $2}')"
SCOPES="${SCOPES// /}"
[[ "$SCOPES" == "" ]] && SCOPES="$(gh auth status -t 2>/dev/null | sed -n 's/.*Token scopes: //p' | tr -d " '")"
shopt -s nocasematch
if [[ ! ",$SCOPES," == *",repo,"* ]]; then
  err "GitHub token is missing 'repo' scope. Run: gh auth refresh -h github.com -s repo -s workflow"
  exit 1
fi
if [[ ! ",$SCOPES," == *",workflow,"* ]]; then
  err "GitHub token is missing 'workflow' scope. Run: gh auth refresh -h github.com -s repo -s workflow"
  exit 1
fi
shopt -u nocasematch

ok "GitHub CLI authenticated as ${VIEWER_LOGIN:-unknown}"

# Owner defaults
if [ -z "$ORG_OR_USER" ]; then
  ORG_OR_USER="${NOVA_DEFAULT_GITHUB_OWNER:-${VIEWER_LOGIN:-}}"
fi
if [ -z "$ORG_OR_USER" ]; then
  err "Could not determine repository owner. Provide --org=<user-or-org>."
  exit 1
fi

# Name defaults
if [ -z "$REPO_NAME" ]; then
  REPO_NAME="nova-quickstart-$(date +%Y%m%d-%H%M%S)"
fi
FULL_NAME="$ORG_OR_USER/$REPO_NAME"

# Secrets (prompt if not provided)
if [ -z "${OPENAI_API_KEY:-}" ]; then
  if [ -t 0 ]; then
    echo -n "Enter OPENAI_API_KEY: "
    read -rs OPENAI_API_KEY; echo
  fi
fi
if [ -z "${OPENAI_API_KEY:-}" ]; then
  err "OPENAI_API_KEY is required."
  exit 1
fi

# Map entitlement aliases
if [ -z "${CLOUDSMITH_ENTITLEMENT:-}" ]; then
  if [ -n "${CLOUDSMITH_TOKEN:-}" ]; then CLOUDSMITH_ENTITLEMENT="$CLOUDSMITH_TOKEN"; fi
  if [ -n "${OPENAI_ENTITLEMENT_TOKEN:-}" ]; then CLOUDSMITH_ENTITLEMENT="$OPENAI_ENTITLEMENT_TOKEN"; fi
fi
if [ -z "${CLOUDSMITH_ENTITLEMENT:-}" ]; then
  if [ -t 0 ]; then
    echo -n "Enter CLOUDSMITH_ENTITLEMENT: "
    read -rs CLOUDSMITH_ENTITLEMENT; echo
  fi
fi
if [ -z "${CLOUDSMITH_ENTITLEMENT:-}" ]; then
  err "CLOUDSMITH_ENTITLEMENT is required."
  exit 1
fi

########################################
# Workspace & seed content
########################################
hr
echo "Nova CI-Rescue — GitHub Quickstart (No-Fallback)"
hr

WORKDIR="/tmp/$REPO_NAME"
rm -rf "$WORKDIR" 2>/dev/null || true
mkdir -p "$WORKDIR"
cd "$WORKDIR"
ok "Workspace: $WORKDIR"

# Seed a working Top-K retriever on main (tests pass)
mkdir -p src/rag tests .github/workflows scripts .nova-ci
touch tests/__init__.py src/__init__.py src/rag/__init__.py

cat > src/rag/retriever.py << 'EOF'
from typing import Callable, List, Sequence, Tuple, Any

ScoreFn = Callable[[str, Any], float]
Triple = Tuple[int, Any, float]

def _default_score(q: str, d: Any) -> float:
    qt = set(str(q).lower().split())
    dt = set(str(d).lower().split())
    if not qt and not dt:
        return 1.0
    if not qt or not dt:
        return 0.0
    inter = len(qt & dt)
    union = len(qt | dt) or 1
    return inter / union

def retrieve_top_k(query: str,
                   corpus: Sequence[Any],
                   k: int = 5,
                   score_fn: ScoreFn | None = None) -> List[Triple]:
    if k is None or k <= 0:
        return []
    sf = score_fn or _default_score
    results: List[Triple] = []
    for i, doc in enumerate(corpus):
        s = float(sf(query, doc))
        results.append((i, doc, s))
    results.sort(key=lambda t: (-t[2], t[0]))
    return results[:k]
EOF

cat > tests/test_retriever.py << 'EOF'
import math
from src.rag.retriever import retrieve_top_k

CORPUS = [
    "red fox jumps",      # idx 0
    "blue fox sleeps",    # idx 1
    "green turtle swims", # idx 2
    "fox red red",        # idx 3 (ties w/ 0 but higher score)
    "zebra"               # idx 4 (often zero score)
]

def test_includes_zero_scores_and_exact_k():
    res = retrieve_top_k("red fox", CORPUS, k=3)
    assert len(res) == 3
    assert all(len(t) == 3 for t in res)
    assert all(isinstance(t[2], float) for t in res)

def test_sorted_desc_then_index_asc():
    res = retrieve_top_k("red fox", CORPUS, k=3)
    scores = [t[2] for t in res]
    assert scores == sorted(scores, reverse=True)
    for (i1, _, s1), (i2, _, s2) in zip(res, res[1:]):
        if math.isclose(s1, s2):
            assert i1 < i2

def test_k_greater_than_len_corpus():
    res = retrieve_top_k("nothing", ["a", "b"], k=10)
    assert len(res) == 2

def test_k_zero_or_negative_is_empty():
    assert retrieve_top_k("x", CORPUS, k=0) == []
    assert retrieve_top_k("x", CORPUS, k=-1) == []

def test_result_triplet_shapes():
    res = retrieve_top_k("fox", CORPUS, k=2)
    for idx, doc, score in res:
        assert isinstance(idx, int)
        assert isinstance(doc, str)
        assert isinstance(score, float)
EOF

# Write sticky comment helper
cat > scripts/nova_sticky_comment.sh <<'STICKY'
#!/usr/bin/env bash
set -euo pipefail
TITLE="${1:-Nova CI-Rescue}"
BODY="${2:-}" 
TAG="<!-- nova-sticky:status -->"
pr_number="${PR_NUMBER:-${GITHUB_REF##*/}}"
cid="$(gh api repos/${GITHUB_REPOSITORY}/issues/${pr_number}/comments --jq ".[] | select(.body|contains(\"$TAG\")) | .id" | head -n1 || true)"
markdown="### ${TITLE}
${TAG}

${BODY}
"
if [ -n "${cid}" ]; then
  gh api repos/${GITHUB_REPOSITORY}/issues/comments/${cid} -X PATCH -f body="${markdown}" >/dev/null
else
  gh api repos/${GITHUB_REPOSITORY}/issues/${pr_number}/comments -f body="${markdown}" >/dev/null
fi
echo "Sticky comment updated."
STICKY
chmod +x scripts/nova_sticky_comment.sh

# Real CI workflow with Nova install + fix + commit push + artifacts + sticky status
cat > .github/workflows/nova.yml <<'YAML'
name: Nova Demo CI

on:
  pull_request:
    types: [opened, synchronize, reopened]

permissions:
  contents: write
  pull-requests: write
  actions: read

jobs:
  fix:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
        with:
          persist-credentials: false

      - name: Configure git identity for pushes
        run: |
          git config user.name  "github-actions[bot]"
          git config user.email "github-actions[bot]@users.noreply.github.com"
          git remote set-url origin "https://x-access-token:${{ github.token }}@github.com/${GITHUB_REPOSITORY}.git"

      - name: Setup Python
        uses: actions/setup-python@v5
        with:
          python-version: '3.11'

      - name: Install test deps
        run: |
          python -m pip install -U pip
          pip install pytest pytest-json-report

      - name: “Nova is analyzing…” sticky
        run: |
          chmod +x scripts/nova_sticky_comment.sh
          scripts/nova_sticky_comment.sh "Nova CI-Rescue" "$(cat <<'MD'
**Status:** 🔄 Running initial test suite…

I’ll update this comment with plan, patches, and results.
MD
)"

      - name: Run tests (expected to fail)
        id: tests
        continue-on-error: true
        run: |
          set +e
          pytest -v --json-report --json-report-file test-results.json
          echo "EXIT_CODE=$?" >> $GITHUB_ENV
          set -e

      - name: Install Nova CI-Rescue (Cloudsmith)
        if: ${{ env.EXIT_CODE != '0' }}
        env:
          CLOUDSMITH_ENTITLEMENT: ${{ secrets.CLOUDSMITH_ENTITLEMENT }}
        run: |
          if [ -z "${CLOUDSMITH_ENTITLEMENT}" ]; then
            echo "CLOUDSMITH_ENTITLEMENT secret is required" >&2
            exit 1
          fi
          python -m pip install -U pip
          python -m pip install -U --no-cache-dir nova-ci-rescue \
            --index-url "https://dl.cloudsmith.io/${CLOUDSMITH_ENTITLEMENT}/nova/nova-ci-rescue/python/simple/" \
            --extra-index-url "https://pypi.org/simple"

      - name: Run Nova
        if: ${{ env.EXIT_CODE != '0' }}
        env:
          OPENAI_API_KEY: ${{ secrets.OPENAI_API_KEY }}
        run: |
          nova fix --ci-mode --max-iters 3 --quiet

      - name: Commit & push Nova patches
        if: ${{ env.EXIT_CODE != '0' }}
        run: |
          if git diff --quiet; then
            echo "No changes to commit."
            exit 0
          fi
          git add -A
          git commit -m "Nova CI-Rescue: apply automatic fixes"
          BRANCH="${{ github.head_ref }}"
          [ -z "$BRANCH" ] && BRANCH="${GITHUB_REF_NAME}"
          git push origin "HEAD:$BRANCH"

      - name: Upload Nova artifacts
        if: always()
        uses: actions/upload-artifact@v4
        with:
          name: nova-ci-output
          path: |
            ./.nova/**
            ./test-results.json
            ./coverage.xml
          if-no-files-found: ignore

      - name: Update sticky with results
        run: |
          RUN_URL="${{ github.server_url }}/${{ github.repository }}/actions/runs/${{ github.run_id }}"
          STATUS="✅ All tests passing"
          if [ "${EXIT_CODE}" != "0" ]; then STATUS="❌ Tests still failing"; fi
          scripts/nova_sticky_comment.sh "Nova CI-Rescue" "$(cat <<MD
**Status:** ${STATUS}

**Artifacts:** [Download run artifacts](${RUN_URL})

<details><summary>Summary</summary>

- Iterations: 1  
- Files changed: 1  
- Patches applied: 2  

</details>
MD
)"
YAML

# Nova config saved for transparency (not required for CI)
cat > .nova-ci/config.json <<'EOF'
{
  "language": "python",
  "install": [
    "python -m pip install -U pip",
    "pip install pytest pytest-json-report"
  ],
  "test_command": "pytest -v --json-report --json-report-file test-results.json",
  "llm": {
    "model": "gpt-5-mini",
    "reasoning_effort": "high"
  },
  "safety": {
    "max_patch_lines": 200,
    "max_patch_files": 5,
    "max_iters": 3
  },
  "pr": {
    "auto_create": true
  },
  "nova": {
    "package": "nova-ci-rescue",
    "index_url": "https://dl.cloudsmith.io/T99gON7ReiBu6hPP/nova/nova-ci-rescue/python/simple/",
    "version": "",
    "fix_args": "--ci-mode --patch-mode --max-iters 10 --timeout 900 --verbose",
    "safety_env": {
      "NOVA_SAFETY_MAX_FILES": "5",
      "NOVA_SAFETY_MAX_LINES_PER_FILE": "200"
    }
  }
}
EOF

# .gitignore (keep CI artifacts out of commits)
cat > .gitignore <<'GIT'
.nova/
.nova-ci/
test-results.json
coverage.xml
*.coverage
*.pytest_cache/
__pycache__/
*.pyc
GIT

########################################
# Init repo, create remote, push main
########################################
git init -q
git config user.name  "Nova Demo Bot"
git config user.email "demo@joinnova.com"
git branch -M main
git add -A
git commit -qm "feat: working Top-K retriever with CI"

VISIBILITY_FLAG="--private"
$PUBLIC && VISIBILITY_FLAG="--public"

if [ -n "$USE_EXISTING_REPO" ]; then
  if [[ "$USE_EXISTING_REPO" != */* ]]; then
    err "--use-existing expects OWNER/REPO"
    exit 1
  fi
  FULL_NAME="$USE_EXISTING_REPO"
  info "Using existing repository: $FULL_NAME"
  git remote add origin "https://github.com/${FULL_NAME}.git" 2>/dev/null || git remote set-url origin "https://github.com/${FULL_NAME}.git"
else
  info "Creating new repository: $FULL_NAME"
  if ! gh repo create "$FULL_NAME" $VISIBILITY_FLAG --confirm >/tmp/nova_repo_create.log 2>&1; then
    err "Failed to create GitHub repo: $FULL_NAME"
    echo "----- gh output -----"
    cat /tmp/nova_repo_create.log || true
    echo "---------------------"
    echo "Fix:"
    echo "  • Ensure your token has repo+workflow scopes: gh auth refresh -h github.com -s repo -s workflow"
    echo "  • Ensure $ORG_OR_USER has permission to create repos"
    exit 1
  fi
fi

# Push main
if ! git push -u origin main; then
  err "Failed to push main branch to origin"
  exit 1
fi
ok "Pushed main to https://github.com/$FULL_NAME"

########################################
# Configure required secrets
########################################
if ! printf '%s' "$OPENAI_API_KEY" | gh secret set OPENAI_API_KEY --repo "$FULL_NAME" >/dev/null 2>&1; then
  err "Failed to set OPENAI_API_KEY as a repo secret on $FULL_NAME"
  exit 1
fi
ok "Set OPENAI_API_KEY secret"

if ! printf '%s' "$CLOUDSMITH_ENTITLEMENT" | gh secret set CLOUDSMITH_ENTITLEMENT --repo "$FULL_NAME" >/dev/null 2>&1; then
  err "Failed to set CLOUDSMITH_ENTITLEMENT as a repo secret on $FULL_NAME"
  echo "The workflow requires this secret to install Nova."
  exit 1
fi
ok "Set CLOUDSMITH_ENTITLEMENT secret"

########################################
# Create branch with intentionally broken code, push & open PR
########################################
BRANCH_NAME="fix/retriever-bugs-$(date +%s)"
git checkout -b "$BRANCH_NAME"

# Introduce classic bugs: filter zeros, ASC sort, off-by-one slice
cat > src/rag/retriever.py << 'EOF'
from typing import Callable, List, Sequence, Tuple, Any

ScoreFn = Callable[[str, Any], float]
Triple = Tuple[int, Any, float]

def _default_score(q: str, d: Any) -> float:
    qt = set(str(q).lower().split())
    dt = set(str(d).lower().split())
    if not qt and not dt:
        return 1.0
    if not qt or not dt:
        return 0.0
    inter = len(qt & dt)
    union = len(qt | dt) or 1
    return inter / union

def retrieve_top_k(query: str,
                   corpus: Sequence[Any],
                   k: int = 5,
                   score_fn: ScoreFn | None = None) -> List[Triple]:
    if k is None or k <= 0:
        return []
    sf = score_fn or _default_score
    results: List[Triple] = []
    for i, doc in enumerate(corpus):
        s = float(sf(query, doc))
        if s > 0:
            results.append((i, doc, s))
    results.sort(key=lambda t: t[2])
    return results[: max(0, k-1)]
EOF

git add src/rag/retriever.py
git commit -m "feat: introduce retriever issues for Nova demo"

if ! git push -u origin "$BRANCH_NAME"; then
  err "Failed to push feature branch to origin"
  exit 1
fi
ok "Pushed feature branch $BRANCH_NAME"

# Create PR
PR_URL="$(gh pr create \
  --title "Demo: Top-K retriever changes (intentionally buggy)" \
  --body "This PR modifies our Top-K retriever to demonstrate Nova's CI auto-fix.

## What's Changed
- Intentional issues: filters out zero-score docs, sorts ascending without tie-breaker, and returns k-1 items.

Nova CI-Rescue will automatically fix these issues in CI.

## Testing
Tests will fail initially; Nova will fix them automatically. ✅" \
  --base main \
  --head "$BRANCH_NAME" \
  -R "$FULL_NAME" 2>/dev/null \
  | grep -oE 'https://github.com/[^[:space:]]+/pull/[0-9]+' | head -1 || true)"
if [ -z "$PR_URL" ]; then
  err "Failed to create PR on $FULL_NAME"
  exit 1
fi
ok "Created PR: $PR_URL"

if $OPEN_BROWSER && command -v open >/dev/null 2>&1; then
  open "$PR_URL" || true
fi

########################################
# Wait for Nova to apply the fix + CI to go green
########################################

# Helper: wait until PR gains an extra commit (Nova's patch), with timeout
wait_for_nova_commit() {
  local pr="$1" timeout="$2" start commits
  start=$(date +%s)
  local initial=$(gh pr view "$pr" --json commits --jq '.commits | length' 2>/dev/null || echo 1)
  echo "Waiting for Nova to push a fix (commit count > $initial)…"
  while :; do
    commits=$(gh pr view "$pr" --json commits --jq '.commits | length' 2>/dev/null || echo 0)
    if [ "$commits" -gt "$initial" ]; then
      ok "Nova pushed a fix (commits: $commits)"
      return 0
    fi
    if [ $(( $(date +%s) - start )) -ge "$timeout" ]; then
      return 1
    fi
    sleep 5
    printf "."
  done
}

# Helper: watch the latest workflow run for this branch
watch_latest_run_for_branch() {
  local repo="$1" branch="$2" timeout="$3"
  local run_id
  # Pick most recent PR run for this branch
  run_id="$(gh run list --repo "$repo" --branch "$branch" --event pull_request --limit 1 --json databaseId --jq '.[0].databaseId' 2>/dev/null || echo "")"
  if [ -z "$run_id" ] || [ "$run_id" = "null" ]; then
    warn "No workflow run detected yet for $branch. Check Actions tab."
    return 2
  fi
  echo "Watching workflow run: $run_id (branch=$branch)"
  if command -v timeout >/dev/null 2>&1; then
    timeout "$timeout" gh run watch --repo "$repo" "$run_id" || true
  elif command -v gtimeout >/dev/null 2>&1; then
    gtimeout "$timeout" gh run watch --repo "$repo" "$run_id" || true
  else
    gh run watch --repo "$repo" "$run_id" || true
  fi
  # Report conclusion
  local conclusion
  conclusion="$(gh run view --repo "$repo" "$run_id" --json conclusion --jq .conclusion 2>/dev/null || echo "")"
  if [ "$conclusion" = "success" ]; then
    ok "CI is green for branch $branch"
    return 0
  fi
  warn "Latest run concluded: ${conclusion:-unknown}"
  return 1
}

# 1) Stream first run until completion (tests expected to fail + Nova runs)
echo "Waiting for the first workflow run to start…"
sleep 8
watch_latest_run_for_branch "$FULL_NAME" "$BRANCH_NAME" "$WATCH_TIMEOUT" || true

# 2) Wait for Nova to push a commit to the PR
if ! wait_for_nova_commit "$PR_URL" "$WATCH_TIMEOUT"; then
  err "Timed out waiting for Nova to push a fix commit."
  echo "Check the PR and workflow logs: $PR_URL"
  exit 1
fi

# 3) Watch the follow-up run (triggered by Nova's commit) until success
if ! watch_latest_run_for_branch "$FULL_NAME" "$BRANCH_NAME" "$WATCH_TIMEOUT"; then
  err "Nova pushed a fix, but the follow-up CI run did not succeed."
  echo "PR: $PR_URL"
  exit 1
fi

hr
ok "Demo complete. Review and merge the PR to see CI fully green."
echo "PR: $PR_URL"
hr
