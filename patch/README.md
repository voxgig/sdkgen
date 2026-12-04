# Patches awaiting a push with the `workflow` scope

A change under `.github/workflows/` can only be pushed by a credential
that holds GitHub's `workflow` scope. When a writing session does not
have that scope, the change travels here instead as a patch against
`main`, for a maintainer to apply and push.

Remove the patch in the same change that applies it, so this folder
holds only what is still pending.

## Pending patches

### `macos-only-nightly.patch`

Takes macOS out of push and pull-request runs. The `build` workflow,
`.github/workflows/build.yml`, builds on ubuntu and windows only: its macOS
leg goes, with the OpenSSL step that leg needed and the pull-request
exclusion. The `nightly` workflow, `.github/workflows/nightly.yml`, keeps
its macOS leg, which now runs on the nightly schedule, or on a dispatch that
sets the new `macos` input:

```sh
gh workflow run nightly.yml --ref main -f macos=true
```

The same commit corrects `AGENTS.md` and `docs/how-to/release-and-tag.md`
where they say which workflow runs macOS.

Every voxgig repository shares one small pool of GitHub-hosted macOS
runners, about four jobs at a time, so push and pull-request runs that
used macOS queued for hours behind each other.

Apply it with:

```sh
git switch main && git pull --ff-only
git am patch/macos-only-nightly.patch
git rm -rq patch
git commit --amend --no-edit
git push origin main
```

The `git rm` and the amend delete this folder, which holds nothing else,
and fold the deletion into the applied commit.
