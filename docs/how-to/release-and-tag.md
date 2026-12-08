# How to release and tag

```sh
make publish V=3.8.0
```

Bumps `ts/package.json` (and its lockfile), stamps the version, commits,
pushes `main`, and dispatches the publish workflow — which builds and tests on
CI, publishes to npm and writes the `v<V>` tag.

Nothing runs the suite on your machine. The release gate is the publish
workflow's own jobs: the pull-request suite, and each target's toolchain
lanes, run only where `main` has not already passed them. So a release takes
minutes rather than hours, which is what the fix for a critical defect needs;
[How a release skips lanes](#how-a-release-skips-lanes) explains the
mechanism. The full run, with every target's toolchain installed, is the
nightly workflow: once a day, or on demand:

```sh
gh workflow run nightly.yml --ref main
```

The schedule also runs the suite on macOS, which a dispatch skips unless you
add `-f macos=true`.

Every guard runs **before** anything is written, because a release cannot be
taken back: npm never allows republishing a version. It refuses unless `V` is
a semver, `gh` is present, you are on `main` with a clean tree, not behind
`origin/main`, and `v<V>` is not already taken.

## Or drive the workflow directly

```sh
gh workflow run publish.yml --ref main
```

**There is no version input, deliberately.** The dispatch releases whatever
the ref already says, so bump the version first, in a normal reviewed PR. A
version input would let the dispatch and the file disagree — you would tag
`v3.8.0` on a package that says `3.7.2`.

## Rehearse with a dry run

```sh
gh workflow run publish.yml --ref <branch> -f dry_run=true
```

A dry run runs every guard that does not need `main`, the suite, and the
lanes, packs the package, and publishes and tags nothing. It is the one
dispatch accepted from a branch other than `main`, so it is how to try a
change to the workflow before a release depends on it.

## How a release skips lanes

Each target's lanes build and test a generated SDK with that language's own
toolchain, and together they take hours. A push to `main` runs them in the
`lanes` workflow, in shards, and keeps an artifact for each shard that
passes, named for the target's *fingerprint*: a digest of everything that
target's lanes read.

| a change to | moves the fingerprint of |
| --- | --- |
| a target's own templates, components or model file | that target, and a consumer target that wraps it |
| the generator's source or build, its dependencies, or the lane workflow | every target |
| the version alone | no target |
| a test | no target |

The release calls the same workflow, which looks each fingerprint up among
the artifacts of runs on `main` and runs only the targets with a shard
missing. A change to the `ts` templates reruns the `ts` lanes and nothing
else, and the commit `make publish` adds reruns none.

A change to shared code reruns every lane. Release once the `lanes` run that
the merge started has finished, and the release finds every lane passed; a
release that starts sooner runs the missing lanes itself, and takes longer.

A test change moves no fingerprint, so the nightly is the first run of a lane
that only its test changed. The artifacts expire after 30 days.

## Why publishing and tagging live in the same file

**npm allows exactly one workflow file per trusted publisher.** The entry
registered on npmjs.com names owner, repo, and a single workflow *filename*,
and every `@voxgig` package is registered against `publish.yml`.

The *name* is arbitrary — other orgs register `release.yml` — but only the
registered file can publish, so anything that must accompany a publish has to
live inside it. A second workflow cannot publish whatever permissions it
holds; npm rejects the exchange and reports it as:

```
npm error 404 Not Found - PUT https://registry.npmjs.org/@voxgig%2fsdkgen
```

Read literally that says the package does not exist, which is nonsense — npm
answers an unregistered publisher with **404 rather than 403** so as not to
leak whether a package exists. Expect to lose an hour to the wrong hypothesis
unless you know this.

Renaming `publish.yml` breaks publishing until the npm-side entry is updated
to match.

## The jobs, and their privileges

| job | permissions | runs |
| --- | --- | --- |
| `guard` | `contents: read` | the checks below, before anything else |
| `suite` | `contents: read` | the pull-request suite, `build.yml` |
| `rest` | `contents: read` | `make check-model`, and the `generatedcompile` tests no lane owns |
| `lanes` | `contents: read`, `actions: read` | the lanes `main` has not passed, `lanes.yml` |
| `publish` | `id-token: write`, `contents: read` | `npm ci`, build, publish, once the four preceding jobs pass |
| `tag` | `contents: write` | git, and nothing else |

OIDC **cannot create a tag** — its audience is the registry, not GitHub. The
per-run `GITHUB_TOKEN` writes tags, and it is the same trust model
(short-lived, one run, no stored secret) aimed at GitHub instead.

They are separate jobs on purpose. `checkout` persists its token into the git
config for the **whole job**, so combining them would hand a repository-write
credential to every dependency `postinstall` script that runs during
`npm ci`. Splitting keeps the write credential in a job that installs nothing.

A ref pushed with `GITHUB_TOKEN` does not start another workflow run — GitHub
suppresses that so workflows cannot trigger themselves — so the tag job cannot
be replaced by "tag and let the publisher fire on it".

## What the workflow refuses to do

1. **A tag that already exists *on a different commit*** — the version was not
   bumped, and moving it would rewrite a published release. A tag already
   pointing at **this** commit is the idempotent case: nothing to create, not
   an error, which is what makes re-dispatching after a partial release safe.
2. **A pushed tag that disagrees with the package version.** On the manual
   `v*` path: pushing `v3.8.0` while `ts/package.json` still says `3.7.2`
   would resolve 3.7.2, find it published, skip the publish and go green —
   leaving a tag with no release behind it.
3. **A commit that is not on `main`.** A tag names whatever commit its pusher
   chooses, so the preceding check proves the tag's *name* is right and says
   nothing about its *code* — a `v*` tag pushed from a feature branch would
   otherwise publish code that never reached `main`, and npm never allows
   republishing a version. Containment in `origin/main` is checked on both
   ways in: trivially true for a dispatch from `main`, and the check that does
   the work on a pushed tag.
4. **A failing `make check-model`, build, test or toolchain lane.**

A dry run skips the third check, and the check that a dispatch names
`main`, and reports the first as a warning, because it publishes and tags
nothing.

And one that fails *open*, on purpose:

5. **A version already on npm** is checked, not assumed. A run can publish and
   then fail before tagging, leaving a version on npm with nothing pointing at
   it. Without this check that state is unrecoverable — the publish step dies
   on `cannot publish over the previously published versions` before the tag
   job runs. Publishing only what is missing, and tagging either way, makes a
   dispatch idempotent.

## If something goes wrong

**Failed at the tag step.** The publish succeeded; only the ref write did not.
Re-dispatch — the registry check skips the completed publish and retries the
tag. If it fails again, a tag protection rule is refusing `GITHUB_TOKEN`, and
that is a repository settings fix.

**On npm but untagged.** Same remedy: re-dispatch. This is exactly the case
guard 4 exists for.

**npm refuses the publish.** That version already exists. npm does not allow
republishing a version, ever. Bump and re-release.
