#!/usr/bin/env python3
"""Find where client sites have drifted from template-client-site, and bring them back.

    scripts/sync-template.py <site-clone>...            # check only, changes nothing
    scripts/sync-template.py --apply <site-clone>...    # open a pull request on each drifted site

    <site-clone> is a local clone of a client site, e.g. ../client-redtail-site.

The template lists the files every site takes from it unchanged in .github/template-files.txt.
For each site this compares those files on the site's origin/main with the template's
origin/main and prints one line per file:

    same      nothing to do
    differs   the site's copy is not the template's
    missing   the site has no copy
    skipped   the site owns this file: it is listed in the site's .github/template-skip.txt
    by hand   CLAUDE.md has no "## This site" heading, so it can't be merged (see below)

CLAUDE.md is merged, not copied: the template's text above "## This site", the site's own text
from that heading down, and the site's "Agent billing:" line. A site whose CLAUDE.md has no
"## This site" heading is left alone; move its site-specific rules under that heading once,
by hand, and it syncs from then on.

--apply, for each site with files that differ or are missing: makes a `template-sync` branch
from the site's origin/main, writes the files, runs the site's build, commits, pushes and opens
a pull request, ready for review (the pipeline skips UI tests on drafts), so the site's tests and
preview run. It never merges. The clone must have no uncommitted changes. A local template-sync
branch left by an earlier run is deleted if it is exactly what a merged pull request held;
one that holds anything else, or that still exists on GitHub, stops the sync for that site.

Exits 1 if any site has drifted (or, with --apply, could not be fully synced), 0 otherwise.
Needs git and python3; --apply also needs gh, logged in.

  --template DIR   the template's clone (default: template-client-site next to this repo)
  --ref REF        the template version to compare with (default: origin/main)
"""
import argparse
import os
import re
import subprocess
import sys

MANIFEST = '.github/template-files.txt'
SKIP = '.github/template-skip.txt'
SITE_HEADING = '\n## This site\n'
BILLING = re.compile(r'^Agent billing: `[^`\n]*`$', re.M)
BRANCH = 'template-sync'
HERE = os.path.dirname(os.path.abspath(__file__))


def die(msg):
    sys.exit(f'sync-template: {msg}')


def git(repo, *args, check=True):
    r = subprocess.run(['git', '-C', repo, *args], capture_output=True)
    if check and r.returncode:
        die(f'{repo}: git {" ".join(args)} failed:\n{r.stderr.decode().strip()}')
    return r


def show(repo, ref, path):
    """The file's bytes at that ref, or None if it isn't there."""
    r = git(repo, 'show', f'{ref}:{path}', check=False)
    return r.stdout if r.returncode == 0 else None


def listing(data):
    """Paths from a list file: one per line, blank lines and # comments ignored."""
    lines = (line.strip() for line in (data or b'').decode('utf-8').splitlines())
    return [line for line in lines if line and not line.startswith('#')]


def merge_claude(template, site):
    """Template text above '## This site', the site's below, the site's billing line kept."""
    template, site = template.decode('utf-8'), site.decode('utf-8')
    if SITE_HEADING not in template:
        die('the template CLAUDE.md has no "## This site" heading')
    if SITE_HEADING not in site:
        return None
    head = template.split(SITE_HEADING, 1)[0]
    site_head, site_tail = site.split(SITE_HEADING, 1)
    billing = BILLING.search(site_head)
    if billing:
        # A function, so backslashes in the site's line are never read as escapes.
        head = BILLING.sub(lambda _: billing.group(0), head, count=1)
    return (head + SITE_HEADING + site_tail).encode('utf-8')


def compare(template, ref, files, site):
    """[(path, status, wanted bytes or None)] for one site, against its origin/main."""
    skip = set(listing(show(site, 'origin/main', SKIP)))
    rows = []
    for path in files:
        want = show(template, ref, path)
        have = show(site, 'origin/main', path)
        if path in skip:
            rows.append((path, 'skipped', None))
            continue
        if path == 'CLAUDE.md' and have is not None:
            want = merge_claude(want, have)
            if want is None:
                rows.append((path, 'by hand', None))
                continue
        status = 'missing' if have is None else 'same' if have == want else 'differs'
        rows.append((path, status, want))
    return rows


def clear_leftover(site):
    """Make way for a new template-sync branch. Returns why it can't, or None when the way is clear.

    A squash merge leaves the local branch behind with no trace on main, so "is it merged" is
    asked of GitHub: the branch goes only if its tip is the head of a merged pull request.
    """
    def tip(ref):
        r = git(site, 'rev-parse', '--verify', '--quiet', ref, check=False)
        return r.stdout.decode().strip() if r.returncode == 0 else None

    if tip(f'refs/remotes/origin/{BRANCH}'):
        return f'not applied: a {BRANCH} branch is still on GitHub; merge or close its pull request first'
    local = tip(f'refs/heads/{BRANCH}')
    if not local:
        return None
    if git(site, 'rev-parse', '--abbrev-ref', 'HEAD').stdout.decode().strip() == BRANCH:
        return f'not applied: the clone is on its {BRANCH} branch; switch to main first'
    merged = subprocess.run(['gh', 'pr', 'list', '--head', BRANCH, '--state', 'merged', '--limit', '100',
                             '--json', 'headRefOid', '--jq', '.[].headRefOid'],
                            cwd=site, capture_output=True, text=True)
    if merged.returncode:
        return (f'not applied: a local {BRANCH} branch exists and GitHub could not say whether it was merged: '
                + merged.stderr.strip())
    if local not in merged.stdout.split():
        return (f'not applied: the local {BRANCH} branch ({local[:7]}) is not what any merged pull request held; '
                'look at it, then delete it by hand')
    git(site, 'branch', '--quiet', '-D', BRANCH)
    print(f'  removed the local {BRANCH} branch left by a merged pull request ({local[:7]})')
    return None


def apply(template, ref, site, rows, version):
    """Branch, write, build, commit, push, pull request. Returns the PR's address."""
    changed = [(p, want) for p, status, want in rows if status in ('differs', 'missing')]
    if git(site, 'status', '--porcelain').stdout.strip():
        return 'not applied: the clone has uncommitted changes'
    blocked = clear_leftover(site)
    if blocked:
        return blocked
    start = git(site, 'rev-parse', '--abbrev-ref', 'HEAD').stdout.decode().strip()
    git(site, 'checkout', '--quiet', '-b', BRANCH, 'origin/main')
    for path, want in changed:
        full = os.path.join(site, path)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, 'wb') as f:
            f.write(want)
        mode = git(template, 'ls-tree', ref, '--', path).stdout.split()[0]
        os.chmod(full, 0o755 if mode == b'100755' else 0o644)
    build = subprocess.run([sys.executable, 'scripts/build.py'], cwd=site, capture_output=True, text=True)
    if build.returncode:
        # Left on the branch, uncommitted, so the failure can be looked at.
        return (f'not applied: the build fails with the template\'s files (clone left on {BRANCH}):\n'
                + (build.stderr or build.stdout).strip())
    git(site, 'add', '--', *[p for p, _ in changed])
    names = '\n'.join(f'- `{p}`' for p, _ in changed)
    title = f'Sync with template-client-site {version}'
    git(site, 'commit', '--quiet', '-m', title, '-m', 'Files updated from the template:\n' + names)
    git(site, 'push', '--quiet', '-u', 'origin', BRANCH)
    body = (f'Brings this site\'s shared files back in line with `template-client-site` at {version}.\n\n'
            f'{names}\n\nNo content changes. Opened by `internal-site-pipeline/scripts/sync-template.py`.')
    pr = subprocess.run(['gh', 'pr', 'create', '--base', 'main', '--head', BRANCH,
                         '--title', title, '--body', body], cwd=site, capture_output=True, text=True)
    if start != 'HEAD':
        git(site, 'checkout', '--quiet', start)
    if pr.returncode:
        return f'pushed {BRANCH}, but opening the pull request failed: {pr.stderr.strip()}'
    return pr.stdout.strip().splitlines()[-1]


def main():
    ap = argparse.ArgumentParser(usage='%(prog)s [--apply] [--template DIR] [--ref REF] <site-clone>...',
                                 description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('sites', nargs='+', metavar='site-clone')
    ap.add_argument('--apply', action='store_true')
    ap.add_argument('--template', default=os.path.join(HERE, '..', '..', 'template-client-site'))
    ap.add_argument('--ref', default='origin/main')
    args = ap.parse_args()

    template = os.path.abspath(args.template)
    if not os.path.isdir(os.path.join(template, '.git')):
        die(f'no clone of the template at {template}; pass --template DIR')
    if args.ref.startswith('origin/'):
        git(template, 'fetch', '--quiet', 'origin')
    files = listing(show(template, args.ref, MANIFEST))
    if not files:
        die(f'the template has no {MANIFEST} at {args.ref}')
    absent = [p for p in files if show(template, args.ref, p) is None]
    if absent:
        die(f'{MANIFEST} lists files the template does not have: {", ".join(absent)}')
    version = git(template, 'rev-parse', '--short', args.ref).stdout.decode().strip()
    print(f'Template: {template} at {args.ref} ({version}), {len(files)} files')

    drifted = 0
    for site in args.sites:
        site = os.path.abspath(site)
        print(f'\n{os.path.basename(site)}')
        if not os.path.isdir(os.path.join(site, '.git')):
            print('  not a git clone; skipped')
            drifted += 1
            continue
        git(site, 'fetch', '--quiet', '--prune', 'origin')
        rows = compare(template, args.ref, files, site)
        for path, status, _ in rows:
            print(f'  {status:<8} {path}')
        fixable = sum(status in ('differs', 'missing') for _, status, _ in rows)
        by_hand = sum(status == 'by hand' for _, status, _ in rows)
        if by_hand:
            print('  CLAUDE.md: move this site\'s own rules under a "## This site" heading, by hand, once.')
        if not fixable:
            drifted += bool(by_hand)
            continue
        if not args.apply:
            drifted += 1
            continue
        result = apply(template, args.ref, site, rows, version)
        print(f'  -> {result}')
        drifted += bool(by_hand) or not result.startswith('https://')

    print(f'\n{len(args.sites) - drifted} of {len(args.sites)} sites in sync with the template.'
          + ('' if not drifted or args.apply else ' Run again with --apply to open pull requests.'))
    sys.exit(1 if drifted else 0)


if __name__ == '__main__':
    main()
