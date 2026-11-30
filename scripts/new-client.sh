#!/usr/bin/env bash
# Create a Pivot client site from template-client-site, up to its first preview.
#
#   scripts/new-client.sh <name>        e.g. scripts/new-client.sh acme
#
# Makes pivot-strategic-advisors/client-<name>-site (private) with a Worker named <name>-site,
# clones it into the current directory, sets the two Cloudflare secrets (you paste them when
# asked; they are never echoed or passed as arguments), and opens a setup pull request.
# It waits for that pull request's checks and prints the preview link.
#
# It does not merge. Merging the setup pull request is the first production deploy.
# Safe to re-run: steps that are already done are skipped.
#
# Before running: create the site's Cloudflare token (RUNBOOK.md, step 1).
set -euo pipefail

ORG=pivot-strategic-advisors
TEMPLATE=$ORG/template-client-site

die() { echo "new-client: $*" >&2; exit 1; }
step() { printf '\n== %s\n' "$*"; }

[ $# -eq 1 ] || die "usage: $0 <name>   (lowercase letters, digits and dashes, e.g. acme)"
NAME=$1
[[ $NAME =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]] || die "'$NAME': use lowercase letters, digits and single dashes"
[ ${#NAME} -le 40 ] || die "'$NAME' is too long (40 characters at most)"
REPO=$ORG/client-$NAME-site
DIR=client-$NAME-site
WORKER=$NAME-site

for cmd in gh git python3 npm jq; do
  command -v "$cmd" >/dev/null || die "$cmd is not installed"
done
gh auth status >/dev/null 2>&1 || die "gh is not logged in (run: gh auth login)"

step "Repository $REPO"
if gh repo view "$REPO" >/dev/null 2>&1; then
  echo "already exists"
else
  gh repo create "$REPO" --template "$TEMPLATE" --private \
    --description "Website for $NAME (from template-client-site)" >/dev/null
  echo "created"
fi
# Creating from a template copies the files asynchronously; wait until main has them.
for _ in $(seq 1 30); do
  gh api "repos/$REPO/contents/wrangler.jsonc" >/dev/null 2>&1 && break
  sleep 2
done
gh api "repos/$REPO/contents/wrangler.jsonc" >/dev/null 2>&1 || die "$REPO has no wrangler.jsonc after 60s"

step "Local clone ./$DIR"
if [ -d "$DIR/.git" ]; then
  echo "already cloned"
else
  gh repo clone "$REPO" "$DIR" -- --quiet
fi
cd "$DIR"

step "Cloudflare secrets"
existing=$(gh secret list -R "$REPO" --json name -q '.[].name')
for secret in CLOUDFLARE_API_TOKEN CLOUDFLARE_ACCOUNT_ID; do
  if grep -qx "$secret" <<<"$existing"; then
    echo "$secret already set"
  else
    echo "Paste $secret for this site, then press Enter (input is hidden):"
    gh secret set "$secret" -R "$REPO"   # reads the value from the prompt, never from argv
  fi
done

step "Setup pull request"
BRANCH=setup
pr=$(gh pr list -R "$REPO" --head "$BRANCH" --state open --json number -q '.[0].number')
if [ -n "$pr" ]; then
  echo "already open: #$pr"
else
  git fetch --quiet origin
  git checkout --quiet -B "$BRANCH" origin/main
  sed -i.bak "s/\"name\": \"REPLACE_ME\"/\"name\": \"$WORKER\"/" wrangler.jsonc && rm wrangler.jsonc.bak
  grep -q "\"name\": \"$WORKER\"" wrangler.jsonc || die "could not set the Worker name in wrangler.jsonc"
  git rm --quiet .github/workflows/template-check.yml
  python3 scripts/build.py
  git add wrangler.jsonc
  git commit --quiet -m "Set up $WORKER" -m "Worker name $WORKER; template self-check removed."
  git push --quiet -u origin "$BRANCH"
  gh pr create -R "$REPO" --base main --head "$BRANCH" --title "Set up $WORKER" \
    --body "Sets the Worker name and removes the template's self-check. The placeholder site deploys when this merges, which is the first production deploy. Replace the content in follow-up pull requests." >/dev/null
  pr=$(gh pr list -R "$REPO" --head "$BRANCH" --state open --json number -q '.[0].number')
  echo "opened #$pr"
fi

step "Checks on #$pr (a few minutes)"
# `gh pr checks --watch` errors if no checks have registered yet, so wait for the first one.
for _ in $(seq 1 30); do
  [ "$(gh pr view "$pr" -R "$REPO" --json statusCheckRollup -q '.statusCheckRollup | length')" -gt 0 ] && break
  sleep 3
done
gh pr checks "$pr" -R "$REPO" --watch --interval 15 || die "checks failed; see https://github.com/$REPO/pull/$pr"

preview=$(gh pr view "$pr" -R "$REPO" --json comments \
  -q '[.comments[].body | select(startswith("Preview of this change:"))] | last // ""' \
  | grep -oE 'https://[^ )]+' || true)
[ -n "$preview" ] || die "checks passed but no preview link was posted on #$pr"

cat <<EOF

Done.
  Repository:   https://github.com/$REPO
  Pull request: https://github.com/$REPO/pull/$pr
  Preview:      $preview

Next: merge #$pr to deploy production, then carry on from RUNBOOK.md step 4.
EOF
