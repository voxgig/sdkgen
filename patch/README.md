# Patches awaiting a push with the `workflow` scope

A change under `.github/workflows/` can only be pushed by a credential
that holds GitHub's `workflow` scope. When a writing session does not
have that scope, the change travels here instead as a patch against
`main`, for a maintainer to apply and push.

Remove the patch in the same change that applies it, so this folder
holds only what is still pending.

## Pending patches

### `build-macos-off-pull-requests.patch`

Leaves macOS out of the `build` workflow's matrix for a pull request, in
`.github/workflows/build.yml`. A push to `main` still builds on ubuntu,
macOS and windows, and the nightly is unchanged.

Every voxgig repository shares one pool of macOS runners. sdkgen's macOS
build takes about 105 minutes, and every push to a pull request queued
one, so runs waited up to 37 minutes for a runner.

Apply it with:

```sh
git am patch/build-macos-off-pull-requests.patch
```

Then delete this folder, which holds nothing else, and fold the deletion
into the applied commit with `git commit --amend`.
