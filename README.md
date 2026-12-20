# internal-site-pipeline

The shared GitHub Actions pipeline for Pivot client websites. Each site is plain HTML, CSS and
JavaScript, built by a small script and served by Cloudflare Workers Static Assets.

| Event in the client repo | What runs |
| --- | --- |
| Draft pull request from a branch in the repo | build check → preview link posted on the PR |
| The same, once marked ready for review | build check → UI tests → preview link posted on the PR |
| Pull request from a fork | build check → UI tests once ready (no secrets, no preview) |
| Pull request from Dependabot | build check → UI tests once ready (no secrets, no preview) |
| Push to the default branch | build check → UI tests → production deploy |
| Run by hand, or started by another workflow, on the default branch | the same as a push |

Production only deploys after the build check and UI tests both pass. UI tests don't run on a
draft pull request, so pushes while someone is still iterating cost only a build and a preview.

The last row needs `workflow_dispatch:` under `on:` in the caller, which is optional. It
publishes the default branch as it stands, with a "Run workflow" button on the Deploy workflow.
A site needs it when one of its own workflows commits to the default branch (a commit made
with a workflow's own token doesn't count as a push, so nothing would deploy it) and then
starts Deploy itself. On any other branch a manual run builds and tests but publishes nothing.

## Using it

`.github/workflows/deploy.yml` in the client repo:

```yaml
name: Deploy
on:
  push:
    branches: [main]
  pull_request:
    # UI tests skip draft pull requests; ready_for_review runs them when one is marked ready.
    types: [opened, synchronize, reopened, ready_for_review]
permissions:
  contents: read
  pull-requests: write # the preview job comments its link
jobs:
  site:
    uses: pivot-strategic-advisors/internal-site-pipeline/.github/workflows/site.yml@v1
    secrets:
      CLOUDFLARE_API_TOKEN: ${{ secrets.CLOUDFLARE_API_TOKEN }}
      CLOUDFLARE_ACCOUNT_ID: ${{ secrets.CLOUDFLARE_ACCOUNT_ID }}
```

### Inputs

| Input | Default | |
| --- | --- | --- |
| `build-command` | `python3 scripts/build.py` | Writes the site into the directory `wrangler.jsonc` names |
| `ui-tests` | `true` | Runs `npx playwright test` from the client repo |
| `node-version` | `24` | |
| `site-url` | empty | Address the live site check loads after a deploy. Empty uses the workers.dev address; set it when the site moves to its own domain |

### Secrets

Passed explicitly by the caller: `CLOUDFLARE_API_TOKEN` (a token dedicated to that one site,
**Workers Scripts: Edit** on one account) and `CLOUDFLARE_ACCOUNT_ID`.

### What the client repo must contain

- `wrangler.jsonc` with the Worker `name`, `assets.directory`, `workers_dev` and
  `"preview_urls": true`. The pipeline reads everything about the site from here; it takes no
  site name.
- `package.json` and `package-lock.json` with `wrangler` as a dev dependency (plus
  `@playwright/test` when `ui-tests` is on). Pin exact versions.
- A Playwright config and tests, when `ui-tests` is on. The tests belong to the site: the
  pipeline runs them and owns none of them.

`template-client-site` has all of this.

## Versioning

Callers pin `@v1`. Fixes that change no behaviour for callers move the `v1` tag, so every site
picks them up on its next run. Anything a caller would have to change for gets `v2`. Every release
is also tagged exactly (`v1.0.0`, `v1.0.1`, …) so a site can pin one if it needs to.

## Security notes

- The preview job only runs for branches in the client's own repo. Fork PRs never get the token.
- Inputs reach the shell through environment variables, never by expanding `${{ }}` inside a
  script.
- Third-party actions are pinned to commit SHAs. Wrangler's version comes from each site's
  lockfile.
- This repo is public and holds no secrets. A client repo moved out of the organization keeps
  deploying.

## New client sites

[RUNBOOK.md](RUNBOOK.md) goes from nothing to a site that deploys to production, and `scripts/new-client.sh` automates most of it.

`scripts/sync-template.py` keeps existing sites in line with the template: it reports which
shared files a site has let drift and, with `--apply`, opens a pull request to fix them
(RUNBOOK.md, "Day to day").
