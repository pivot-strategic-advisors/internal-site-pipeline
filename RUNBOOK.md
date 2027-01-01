# New client site runbook

From nothing to a client website that previews every change and deploys to production on
Cloudflare. **[script]** steps are done by `scripts/new-client.sh`; **[you]** steps are manual.

A site is three things: a GitHub repo `pivot-strategic-advisors/client-<name>-site`, made from
[`template-client-site`](https://github.com/pivot-strategic-advisors/template-client-site); a
Cloudflare Worker `<name>-site`; and a Cloudflare token used only by that repo.

## Before you start

- On your machine: `gh` (logged in as an org owner: `gh auth status`), `git`, `python3`, Node 24 with
  `npm`, and `jq`.
- Choose `<name>`: lowercase letters, digits and dashes, short (`acme`, `river-pantry`). It becomes
  the repo name `client-<name>-site` and the Worker name `<name>-site`, which is in the dev URL.
- Clone this repo for the script: `gh repo clone pivot-strategic-advisors/internal-site-pipeline`.

## 1. Create the site's Cloudflare token [you]

Each site gets its own token, so revoking one affects only that site.

1. Cloudflare dashboard → **My Profile → API Tokens → Create Token → Create Custom Token**.
2. Name: `github-actions client-<name>-site`.
3. Permissions: **Account → Workers Scripts → Edit**. Nothing else.
4. Account Resources: **Include → the one Pivot account**.
5. Leave Zone Resources empty for now (step 6 adds them when the domain moves).
6. Create, and keep the page open: the token is shown once.
7. Also copy the **Account ID** (Workers & Pages → Overview, right-hand column).

Don't paste either value anywhere except the prompt in step 2.

## 2. Create the repo, set secrets, first deploy [script]

From the folder where the site's local clone should go:

```sh
path/to/internal-site-pipeline/scripts/new-client.sh <name>
```

It:

1. creates `client-<name>-site` from the template (private) and clones it here
2. asks for `CLOUDFLARE_API_TOKEN` and `CLOUDFLARE_ACCOUNT_ID`; paste each when prompted (input is
   hidden and never passed as an argument)
3. asks how Claude agent work on the site is billed: `plugin (API)` (the `engineering-roles`
   agents, per token on the Anthropic API key) or `subscription` (main session only), and
   records the answer in the site's `CLAUDE.md`
4. commits the setup to `main`: sets the Worker name in `wrangler.jsonc`, the agent billing in
   `CLAUDE.md`, and deletes the template's self-check
5. waits for that commit's checks and deploy, and prints the **live address**

The setup goes straight to `main`, not through a pull request, because Cloudflare can only make a
preview of a Worker that already exists. This first deploy creates it, with the placeholder site.

Re-running it skips whatever is already done. If it stops, it says which step and why.

The template's own first commit on `main` starts a Deploy run that fails (no secrets yet,
placeholder name). That is expected, and nothing is deployed.

## 3. Check the first deploy [you]

Open the live address the script printed (`https://<name>-site.<account-subdomain>.workers.dev`)
and check the placeholder site loads. From here on, every pull request gets a preview link.

## 4. Put the client's site in [you]

In pull requests, as for any change: pages in `src/pages/`, menu and footer in `src/partials/`,
colors and fonts in `assets/css/01-colors-and-fonts.css`, photos in `assets/images/`. Update the
README title and page table. Each PR gets its own preview link.

- If the site needs a new external source (web fonts, an embedded map), loosen the CSP in
  `src/_headers` for exactly that source; the tests fail on anything it blocks.
- Interactive features (forms, pop-ups, filters) get their own test file in `tests/`, as Red Tail's
  `tests/site.spec.js` does.

### What search engines read

Do this once the real copy is in, in one pull request. Until then the pages carry the template's
placeholder descriptions, which must not reach a live domain.

1. **Ask the client what no page says.** Five questions: the organization's legal name; what kind
   of organization it is (non-profit, local business, school, …); the area it serves; the year it
   started; and links to its profiles elsewhere (Google Business Profile, social accounts).
2. **Descriptions.** Have a session write the `description:` line of every page from that page's
   own copy: one or two plain sentences, 70 to 170 characters, different on every page. These are
   prose and a first draft from the copy is good enough; they get one revision from real search
   data later (30 days after launch, below).
3. **Organization details.** Add one `<script type="application/ld+json">` block at the top of
   `src/pages/home.html`: `@type` `Organization` (or `NGO`, or `LocalBusiness` for a business
   people visit or hire locally), with `name`, `telephone`, `email` and `sameAs` copied exactly
   from what the page shows, plus `legalName`, `areaServed` and `foundingDate` from the client's
   answers. These are facts: copy them, never compose them. A profile link goes under `sameAs`
   only if the page links to it too (the footer is the usual place). Leave out `url`, `@id` and
   `logo` until the site has its address (step 6).
4. **The client reads them in the preview.** The descriptions are their words in search results.

`tests/search.spec.js` fails a missing, short, long or repeated description, a block that does
not parse, and a phone, email or link in a block that the page does not show. It cannot tell a
placeholder from real wording; this step is the only guard against that.

## 5. Give the client access [you, script]

Once the site is set up, give the client Write on their own repo, so they can edit with Claude and
get preview links:

```sh
path/to/internal-site-pipeline/scripts/onboard-client.sh <name> <client-github-login>          # check only
CLIENT_GUIDE=<their how-to link> PREVIEW_HOST=<account>.workers.dev \
  path/to/internal-site-pipeline/scripts/onboard-client.sh <name> <client-github-login> --apply
```

It checks the repo is set up (secrets, Worker name, `CLAUDE.md` and `AGENTS.md`), tidies four repo
settings (delete branches after merge, no forks, no wiki or projects tabs), gives the client Write,
checks they can't see any other client's repo, and prints the message to send them. `--remove` takes
their access away. Run without a flag first: it changes nothing and lists what `--apply` would do.

**Pilot phase: there are no guardrails yet.** On the Free plan a private repo has no branch
protection, so a client with Write can publish without review. "Only Pivot publishes" is a rule in
`CLAUDE.md` and `AGENTS.md`, not a lock. This is accepted for now, with friendly clients only, while
pricing for the service is worked out. Guardrails (Team plan, a protected `main` that needs Pivot's
approval, and the deploy token kept where a client's branch can't reach it) come with that
decision, and before access goes to anyone who isn't a friendly pilot.

## 6. Custom domain [you]

When the client's domain is an active zone on the same Cloudflare account:

1. Edit the site's token: add **Zone → Workers Routes → Edit** and **Zone → DNS → Edit**, limited
   to that zone.
2. In a pull request, in `wrangler.jsonc`: add the `routes` from the comment there (bare domain
   and `www`) and set `"workers_dev": false`. In the same pull request, give the live site check
   its new address in `.github/workflows/deploy.yml`, under `uses:`:
   `with: { site-url: "https://<domain>" }`. With no workers.dev address, the check fails
   without it. Also in that pull request, add `src/site-url.txt` holding the one line
   `https://<domain>` (the address visitors should end up on, bare or `www`): the build then
   writes each page's canonical link, `sitemap.xml` and `robots.txt`. The layout needs
   `<link rel="canonical" href="{{url}}">` in its `<head>`; the tests say so if it is missing.
   The file can go in earlier than cutover, so the workers.dev copy already points search
   engines at the real domain.
3. In the zone's DNS, delete any A, AAAA or CNAME records for the bare domain and `www` left by the
   old host (Wix, Squarespace, …). Wrangler won't attach a custom domain over them. Leave MX and
   TXT records alone: they are the client's email.
4. Merge. Wrangler attaches both hostnames and creates their DNS records and certificates.
5. Check both `https://` addresses load, then add a Redirect Rule on the zone so one forwards to
   the other (Rules → Redirect Rules → "Redirect from WWW to root", 301, preserve query string).
   A new hostname can take ~5 minutes to stop serving the old host.
6. SSL/TLS → Edge Certificates → turn on **Always Use HTTPS**, so `http://` redirects. The site's
   `_headers` sends HSTS for browsers that have already visited over HTTPS.
7. Check the workers.dev copy is gone: `curl -I https://<name>-site.<account>.workers.dev/` must
   no longer return the site. If it does, `"workers_dev"` is still `true` in `wrangler.jsonc`, and
   search engines can list a second copy of every page.
8. In a pull request, give the home page's organization block its address: `url` and `@id`
   (`https://<domain>/` and `https://<domain>/#organization`) and `logo` (the full address of the
   logo file).
9. Google Search Console: add the domain as a property (it verifies with a TXT record in the
   zone's DNS), then submit `https://<domain>/sitemap.xml` under Sitemaps.
10. **With the client: their Google Business Profile.** The client owns it, so go through it
    together. Does one exist? Does its website link point at the new address? Do its name, phone,
    address and hours match the site? Fix what differs in the profile, or on the site if the
    profile is right. If there is no profile, ask whether they want one; for an organization
    people find locally it does more for search than anything on the site.
11. Put the 30-day check (below) in the calendar, dated 30 days from today.

## 30 days after launch [you]

One pass, with a month of real search data. In Search Console, for the site's property:

- **Pages → indexing.** Every page in the sitemap should be indexed. Look at the reason given for
  any that is not. The workers.dev address and `pr-…` previews should not appear at all.
- **Performance → queries and pages.** Which searches show the site, and which pages are shown
  often but clicked rarely. Those pages are the candidates: rewrite their `description:` toward
  the words people searched for, in one pull request, and have the client read it in the preview.
  Leave the rest alone. Without this data a rewrite is a guess.
- **The business profile.** Its website link still points at the site, and its details still
  match.

Then stop. Look again only after a change that matters to search: a new page, a new program, a
change of name or address.

## Day to day

- **"Live site check" failed after a deploy:** the deploy went out, but a page didn't load, or
  loaded without its security headers. The run's summary lists which. Undo the publish (below)
  unless the cause is obvious and quick to fix.
- **Undo a bad publish:** in the site's clone, `npx wrangler rollback` (pick the previous version),
  then revert the commit on `main`. `npx wrangler deployments list` shows the history.
- **After a change to the template merges:** bring every site up to date. From this repo, with
  the template and the site clones beside it:
  `scripts/sync-template.py ../client-*-site` lists, per site, which shared files differ from
  the template (it changes nothing). Add `--apply` to open a pull request on each drifted
  site; check its preview and merge as for any change. The shared files are the ones listed in
  the template's `.github/template-files.txt`. A site that needs its own version of one lists
  the path in its own `.github/template-skip.txt`. `CLAUDE.md` is merged: the template's text
  above `## This site`, the site's own below it. A site reported as `by hand` has no such
  heading yet; move its own rules under one, once.
- **Rotate a token:** create a new one as in step 1, run `gh secret set CLOUDFLARE_API_TOKEN -R
  pivot-strategic-advisors/client-<name>-site`, then delete the old token in Cloudflare.

## An existing repo instead of a new one

If the client already has a repo with a little code in it, merge the template in rather than
creating a new repo:

```sh
git remote add template git@github.com:pivot-strategic-advisors/template-client-site.git
git fetch template main
git merge --allow-unrelated-histories template/main   # fix any README / .gitignore conflicts
```

Then do by hand what step 2 does: set `"name"` in `wrangler.jsonc` to `<name>-site`, delete
`.github/workflows/template-check.yml`, run `gh secret set` for both secrets, and open a pull
request. If the repo has its own structure, adopt just the pipeline instead (see README, "What
the client repo must contain").
