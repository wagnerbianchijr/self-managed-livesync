#!/usr/bin/env bash
#
# protect-main.sh — apply branch protection to `main` via the GitHub API.
#
# Idempotent: re-running re-applies the same settings.
#
# Required env:
#   GITHUB_TOKEN   Personal access token with `repo` scope. Generate at
#                  https://github.com/settings/tokens
#
# Optional env:
#   REPO           owner/name (default: detected from `git remote get-url origin`)
#
# Settings applied:
#   - Require PRs to merge into main (no direct pushes, even for admins).
#   - Require all four PR Checks jobs to pass.
#   - Require branches to be up-to-date with main before merging.
#   - Require conversation resolution before merging.
#   - Block force pushes to main.
#   - Block deletion of main.
#
# To loosen any of these, edit the JSON payload below and re-run.
#
set -euo pipefail

if [[ -z "${GITHUB_TOKEN:-}" ]]; then
  echo "ERROR: GITHUB_TOKEN is not set." >&2
  echo "Generate a token at https://github.com/settings/tokens (scope: repo)" >&2
  echo "and export it before running:" >&2
  echo "  export GITHUB_TOKEN=ghp_xxxxxxxxxxxxxxxxxxxx" >&2
  exit 1
fi

# Resolve owner/repo
if [[ -z "${REPO:-}" ]]; then
  remote_url=$(git remote get-url origin 2>/dev/null || true)
  if [[ -z "$remote_url" ]]; then
    echo "ERROR: not in a git repo and REPO is not set." >&2
    exit 1
  fi
  # Normalise both https and ssh remote URLs
  REPO=$(echo "$remote_url" | sed -E 's#^(https://github\.com/|git@github\.com:)##; s#\.git$##')
fi

if [[ ! "$REPO" =~ ^[^/]+/[^/]+$ ]]; then
  echo "ERROR: REPO must be in 'owner/name' form, got: ${REPO}" >&2
  exit 1
fi

API="https://api.github.com/repos/${REPO}/branches/main/protection"

# Required status check contexts must match the `name:` field of each job
# in .github/workflows/pr-checks.yml exactly.
read -r -d '' PAYLOAD <<'JSON' || true
{
  "required_status_checks": {
    "strict": true,
    "contexts": [
      "Bash syntax",
      "ShellCheck (errors only)",
      "--help smoke tests",
      "Bogus flag is rejected"
    ]
  },
  "enforce_admins": true,
  "required_pull_request_reviews": {
    "dismiss_stale_reviews": false,
    "require_code_owner_reviews": false,
    "required_approving_review_count": 0
  },
  "restrictions": null,
  "allow_force_pushes": false,
  "allow_deletions": false,
  "required_conversation_resolution": true,
  "required_linear_history": false,
  "block_creations": false,
  "lock_branch": false,
  "allow_fork_syncing": false
}
JSON

echo "Applying branch protection to ${REPO}:main..."
echo "Required checks: Bash syntax, ShellCheck (errors only), --help smoke tests, Bogus flag is rejected"

response=$(curl -sS -w "\n%{http_code}" \
  -X PUT \
  -H "Accept: application/vnd.github+json" \
  -H "Authorization: Bearer ${GITHUB_TOKEN}" \
  -H "X-GitHub-Api-Version: 2022-11-28" \
  -d "$PAYLOAD" \
  "$API")

http_code=$(echo "$response" | tail -n 1)
body=$(echo "$response" | sed '$d')

if [[ "$http_code" == "200" ]]; then
  echo "OK — branch protection applied to ${REPO}:main"
elif [[ "$http_code" == "404" ]]; then
  echo "ERROR: 404 from ${API}" >&2
  echo "Either the token lacks 'repo' scope, the repo name is wrong, or the 'main' branch does not exist." >&2
  echo "Body: $body" >&2
  exit 1
else
  echo "ERROR: HTTP ${http_code} from GitHub API" >&2
  echo "Body: $body" >&2
  exit 1
fi

# Verify by reading back the protection settings
echo ""
echo "Current protection settings on ${REPO}:main:"
curl -sS \
  -H "Accept: application/vnd.github+json" \
  -H "Authorization: Bearer ${GITHUB_TOKEN}" \
  -H "X-GitHub-Api-Version: 2022-11-28" \
  "$API" | python3 -c "
import json, sys
data = json.load(sys.stdin)
print(f\"  required PRs:                 {bool(data.get('required_pull_request_reviews'))}\")
print(f\"  approving reviews required:   {data.get('required_pull_request_reviews', {}).get('required_approving_review_count', 0)}\")
print(f\"  required status checks:\")
for ctx in data.get('required_status_checks', {}).get('contexts', []):
    print(f\"    - {ctx}\")
print(f\"  strict (must be up to date):  {data.get('required_status_checks', {}).get('strict', False)}\")
print(f\"  enforce on admins:            {data.get('enforce_admins', {}).get('enabled', False)}\")
print(f\"  allow force pushes:           {data.get('allow_force_pushes', {}).get('enabled', False)}\")
print(f\"  allow deletions:              {data.get('allow_deletions', {}).get('enabled', False)}\")
print(f\"  conversation resolution req'd:{data.get('required_conversation_resolution', {}).get('enabled', False)}\")
"
