#!/usr/bin/env bash
# Create a Pivot client site from template-client-site, up to its first production deploy.
#
#   scripts/new-client.sh <name>        e.g. scripts/new-client.sh acme
#
# Makes pivot-strategic-advisors/client-<name>-site (private) with a Worker named <name>-site,
# clones it into the current directory, sets the two Cloudflare secrets (you paste them when
# asked; they are never echoed or passed as arguments), asks how Claude agent work is billed,
# commits the setup (Worker name, agent billing in CLAUDE.md, template self-check removed) to
# main, and waits for that first deploy of the placeholder site.
#
# The setup goes straight to main, not through a pull request, because Cloudflare can only
# preview a Worker that already exists: the first deploy creates it. Every pull request after
# that gets a preview link.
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

step "Setup commit on main"
git fetch --quiet origin
if ! git diff --quiet || ! git diff --cached --quiet; then
  die "$DIR has uncommitted changes; commit or stash them first"
fi
git checkout --quiet main
git merge --quiet --ff-only origin/main || die "local main in $DIR has diverged from GitHub"
if grep -q '"name": "REPLACE_ME"' wrangler.jsonc; then
  sed -i.bak "s/\"name\": \"REPLACE_ME\"/\"name\": \"$WORKER\"/" wrangler.jsonc && rm wrangler.jsonc.bak
  grep -q "\"name\": \"$WORKER\"" wrangler.jsonc || die "could not set the Worker name in wrangler.jsonc"
  [ ! -e .github/workflows/template-check.yml ] || git rm --quiet .github/workflows/template-check.yml
  # build.py's own tests run in the template only (template-check.yml, just removed).
  [ ! -e tests/test_build.py ] || git rm --quiet tests/test_build.py
  billing_line='^Agent billing: `ASK`$'
  if grep -q "$billing_line" CLAUDE.md; then
    echo "How is Claude agent work on this site billed?"
    echo "  1) plugin (API)   engineering-roles agents, per token on the Anthropic API key"
    echo "  2) subscription   main session only, on the Claude subscription"
    while :; do
      read -r -p "Choose 1 or 2: " choice
      case $choice in
        1) BILLING='plugin (API)'; break ;;
        2) BILLING='subscription'; break ;;
      esac
    done
    sed -i.bak "s/$billing_line/Agent billing: \`$BILLING\`/" CLAUDE.md && rm CLAUDE.md.bak
    grep -qx "Agent billing: \`$BILLING\`" CLAUDE.md || die "could not set Agent billing in CLAUDE.md"
    git add CLAUDE.md
  else
    echo "CLAUDE.md has no 'Agent billing: \`ASK\`' line; billing not set"
  fi
  python3 scripts/build.py
  git add wrangler.jsonc
  git commit --quiet -m "Set up $WORKER" -m "Worker name $WORKER; agent billing ${BILLING:-unset}; template self-check removed."
  git push --quiet origin main
  echo "pushed $(git rev-parse --short HEAD)"
else
  echo "already set up"
fi
SHA=$(git rev-parse HEAD)

step "First deploy (a few minutes)"
run=""
for _ in $(seq 1 40); do
  run=$(gh run list -R "$REPO" --workflow Deploy --commit "$SHA" --json databaseId -q '.[0].databaseId')
  [ -n "$run" ] && break
  sleep 3
done
[ -n "$run" ] || die "no Deploy run started for $SHA; see https://github.com/$REPO/actions"
gh run watch "$run" -R "$REPO" --exit-status --interval 15 >/dev/null \
  || die "the deploy failed; see https://github.com/$REPO/actions/runs/$run"
url=$(gh run view "$run" -R "$REPO" --log 2>/dev/null | grep -oE 'https://[a-z0-9.-]+\.workers\.dev' | head -1 || true)

cat <<EOF

Done.
  Repository: https://github.com/$REPO
  Live (placeholder site): ${url:-see the "Deploy to Cloudflare" step in https://github.com/$REPO/actions/runs/$run}

Next: RUNBOOK.md step 3. Every pull request from now on gets a preview link.
EOF
