#!/usr/bin/env bash
# Give a client edit-and-preview access to their own website repository.
#
#   ./onboard-client.sh <site> <client-github-login>            # check only, changes nothing
#   ./onboard-client.sh <site> <client-github-login> --apply    # make the changes
#   ./onboard-client.sh <site> <client-github-login> --remove   # take the client's access away
#
#   <site> is the short name in client-<site>-site, e.g. "redtail".
#
# Run it on your own computer, signed in to GitHub as an owner of the org (gh auth login).
# For the message to send the client, set CLIENT_GUIDE (their how-to link) and PREVIEW_HOST
# (the Cloudflare workers.dev subdomain, e.g. name.workers.dev) in the environment.
#
# Safe to run again: each step checks first and only changes what is missing.
# A && ok || warn is safe here: ok, did and warn only print, so they never fail.
# shellcheck disable=SC2015
set -euo pipefail

ORG="${ORG:-pivot-strategic-advisors}"
STAFF_TEAM="${STAFF_TEAM:-client-sites}"   # Pivot staff team; clients never go in it
PREVIEW_HOST="${PREVIEW_HOST:-}"           # no default: this repo is public
CLIENT_GUIDE="${CLIENT_GUIDE:-}"           # no default: each client gets their own how-to

usage() { sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
[ $# -ge 2 ] || usage
SITE="$1"; CLIENT="$2"; MODE="${3:-check}"
case "$MODE" in check|--apply|--remove) ;; *) usage ;; esac
REPO="client-${SITE}-site"
R="repos/$ORG/$REPO"

ok()   { printf '  \033[32mok\033[0m    %s\n' "$*"; }
todo() { printf '  \033[33mdo\033[0m    %s\n' "$*"; TODO=$((TODO+1)); }
did()  { printf '  \033[36mdone\033[0m  %s\n' "$*"; }
warn() { printf '  \033[31mnote\033[0m  %s\n' "$*"; WARN=$((WARN+1)); }
fail() { printf '\n\033[31mStopped:\033[0m %s\n' "$*"; exit 1; }
head1() { printf '\n%s\n' "$*"; }
TODO=0; WARN=0
apply() { [ "$MODE" = "--apply" ]; }

# GET that prints the body, or nothing (and returns 1) on any error.
get() { local out; out=$(gh api "$@" 2>/dev/null) || return 1; printf '%s\n' "$out"; }
# HTTP status of a GET, e.g. 200, 404.
status() { gh api -i "$1" 2>/dev/null | head -1 | awk '{print $2}' || true; }

# ---------------------------------------------------------------------------
head1 "1. Who is running this"
command -v gh >/dev/null || fail "Install the GitHub CLI first: https://cli.github.com"
command -v jq >/dev/null || fail "Install jq first: https://jqlang.org"
ME=$(get user --jq .login) || fail "Not signed in. Run: gh auth login"
ROLE=$(get "orgs/$ORG/memberships/$ME" --jq .role || true)
[ "$ROLE" = "admin" ] || fail "$ME is not an owner of $ORG (role: ${ROLE:-unknown}). Sign in as an owner."
ok "signed in as $ME, owner of $ORG"

# ---------------------------------------------------------------------------
head1 "2. The repository: $ORG/$REPO"
REPO_JSON=$(get "$R") || fail "Repository $ORG/$REPO not found."
[ "$(echo "$REPO_JSON" | jq -r .private)" = "true" ] && ok "private" || warn "repository is public"
[ "$(echo "$REPO_JSON" | jq -r .default_branch)" = "main" ] && ok "default branch is main" || warn "default branch is not main; the preview rules in CLAUDE.md assume main"

for f in CLAUDE.md AGENTS.md README.md .github/workflows/deploy.yml; do
  [ "$(status "$R/contents/$f")" = "200" ] && ok "has $f" || warn "missing $f"
done
if get -H "Accept: application/vnd.github.raw" "$R/contents/CLAUDE.md" | grep -q "Never merge"; then
  ok "CLAUDE.md has the preview rules (draft pull request, preview link, never merge)"
else
  warn "CLAUDE.md lacks the preview rules; copy 'Showing the change' from template-client-site"
fi

SECRETS=$(get "$R/actions/secrets" --jq '[.secrets[].name]|join(" ")' || echo "")
for s in CLOUDFLARE_API_TOKEN CLOUDFLARE_ACCOUNT_ID; do
  case " $SECRETS " in *" $s "*) ok "secret $s is set" ;; *) warn "secret $s is missing, so previews and publishing will fail" ;; esac
done

# The preview address uses the Cloudflare worker name from wrangler.jsonc.
WORKER=$(get -H "Accept: application/vnd.github.raw" "$R/contents/wrangler.jsonc" | sed -n 's/^ *"name": *"\([^"]*\)".*/\1/p' | head -1 || true)
[ -n "$WORKER" ] && ok "Cloudflare worker: $WORKER" || { warn "no worker name in wrangler.jsonc"; WORKER="${SITE}-site"; }
[ "$WORKER" != "REPLACE_ME" ] || warn "the site isn't set up yet (wrangler.jsonc name is REPLACE_ME); run new-client.sh first"

# Tidy settings that make the client's experience simpler. Harmless to the pipeline.
WANT='{"delete_branch_on_merge":true,"allow_forking":false,"has_wiki":false,"has_projects":false}'
HAVE=$(echo "$REPO_JSON" | jq -c '{delete_branch_on_merge,allow_forking,has_wiki,has_projects}')
# Send only the settings that differ: GitHub rejects allow_forking (HTTP 422) when the org already
# forbids forking private repos, even when the value sent is false.
CHANGE=$(jq -cn --argjson w "$WANT" --argjson h "$HAVE" '$w | with_entries(select(.value != $h[.key]))')
if [ "$CHANGE" = "{}" ]; then ok "repository settings tidy"
elif apply; then gh api -X PATCH "$R" --input - <<<"$CHANGE" >/dev/null; did "repository settings: $CHANGE"
else todo "set repository settings: $CHANGE"; fi

# ---------------------------------------------------------------------------
head1 "3. The client: $CLIENT"
USER_JSON=$(get "users/$CLIENT") || fail "No GitHub user called $CLIENT."
ok "GitHub account exists ($(echo "$USER_JSON" | jq -r '.name // "no display name"'))"

MEMBER_STATE=$(get "orgs/$ORG/memberships/$CLIENT" --jq '.state + " " + .role' || echo "none")
case "$MEMBER_STATE" in
  "active member") ok "org member (base permission 'none' means they see only what they are given)";;
  "pending "*)     warn "org invitation not yet accepted. They must turn on two-factor authentication first, or GitHub will not let them in.";;
  "active admin")  warn "$CLIENT is an org OWNER. A client should not be; change them to Member in org People.";;
  *)               ok "not an org member; they will be an outside collaborator on this one repository";;
esac

TEAMS=$(get "orgs/$ORG/teams/$STAFF_TEAM/memberships/$CLIENT" --jq .state || echo "")
[ -z "$TEAMS" ] && ok "not in the staff team '$STAFF_TEAM'" \
  || warn "$CLIENT is in the staff team '$STAFF_TEAM', which can edit every client's site. Remove them from it."

# ---------------------------------------------------------------------------
if [ "$MODE" = "--remove" ]; then
  head1 "4. Removing access"
  gh api -X DELETE "$R/collaborators/$CLIENT" >/dev/null 2>&1 && did "removed $CLIENT from $REPO" || ok "$CLIENT had no direct access to $REPO"
  for id in $(get "$R/invitations" --jq ".[]|select(.invitee.login==\"$CLIENT\")|.id" || true); do
    gh api -X DELETE "$R/invitations/$id" >/dev/null && did "cancelled pending invitation"
  done
  echo; echo "Also sign out their Claude sessions if needed: they keep no GitHub access once removed."
  exit 0
fi

head1 "4. Access to their own site"
# 'push' is GitHub's Write role: enough to create branches and open pull requests (which is what
# makes a preview), but not to change settings, secrets or who has access.
PERM=$(get "$R/collaborators/$CLIENT/permission" --jq .role_name || echo "none")
PENDING=$(get "$R/invitations" --jq "[.[]|select(.invitee.login==\"$CLIENT\")]|length" || echo 0)
case "$PERM" in
  write)    ok "has Write on $REPO";;
  maintain|admin) warn "has $PERM on $REPO, more than a client needs. Re-run with --apply to set Write.";
            apply && gh api -X PUT "$R/collaborators/$CLIENT" -f permission=push >/dev/null && did "set to Write";;
  *) if [ "${PENDING:-0}" -gt 0 ]; then warn "repository invitation sent, not yet accepted (check their email or github.com/$ORG/$REPO/invitations)"
     elif apply; then gh api -X PUT "$R/collaborators/$CLIENT" -f permission=push >/dev/null && did "gave Write on $REPO (GitHub emails them if an invitation is needed)"
     else todo "give $CLIENT Write on $REPO"; fi;;
esac

# Every other client repository must stay invisible to them.
OTHER=""
for r in $(get "orgs/$ORG/repos?per_page=100" --jq '.[].name' || true); do
  [ "$r" = "$REPO" ] && continue
  p=$(get "repos/$ORG/$r/collaborators/$CLIENT/permission" --jq .role_name 2>/dev/null || echo none)
  case "$p" in none|"") ;; read) [ "$(get "repos/$ORG/$r" --jq .private)" = "false" ] || OTHER="$OTHER $r($p)";; *) OTHER="$OTHER $r($p)";; esac
done
[ -z "$OTHER" ] && ok "no access to any other repository in $ORG" || warn "also has access to:$OTHER"

# ---------------------------------------------------------------------------
head1 "5. What GitHub can and cannot enforce here"
if [ "$(status "$R/branches/main/protection")" = "403" ]; then
  warn "Branch protection is not available on this plan for a private repository."
  echo "         With Write, $CLIENT (or Claude acting for them) can publish without review."
  echo "         'Only Pivot publishes' is a rule in CLAUDE.md, not a lock. See RUNBOOK.md, step 5."
else
  ok "branch protection is available; check main requires a review from an owner"
fi
ok "$CLIENT cannot change settings, secrets or who has access (Write role)"

# ---------------------------------------------------------------------------
head1 "Summary"
if [ "$MODE" = "check" ] && [ "$TODO" -gt 0 ]; then
  echo "  $TODO change(s) to make. Run again with --apply."
else
  echo "  GitHub side is ready$( [ "$WARN" -gt 0 ] && echo ", with $WARN note(s) above")."
fi
cat <<MSG

Send $CLIENT:
  - The how-to: ${CLIENT_GUIDE:-(set CLIENT_GUIDE=<link> to fill this in)}
  - Their site's preview links look like https://pr-<number>-${WORKER}.${PREVIEW_HOST:-<PREVIEW_HOST>}
  - Reminder: Claude Pro or Max plan, sign in to claude.ai/code once in a browser first.
MSG
