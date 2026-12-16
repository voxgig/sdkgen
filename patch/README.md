# Patches awaiting a push with the `workflow` scope

A change under `.github/workflows/` can only be pushed by a credential
that holds GitHub's `workflow` scope. When a writing session does not
have that scope, the change travels here instead as a patch against
`main`, for a maintainer to apply and push.

Remove the patch in the same change that applies it, so this folder
holds only what is still pending.

## Pending patches

### `nightly-windows-split.patch`

Runs the nightly's Windows suite as two jobs in place of one. The
`windows` job of `.github/workflows/nightly.yml` gets a matrix of two
entries, and each runs its parts through `ts/build/nightly-parts.js`:

| job | parts |
| --- | --- |
| `windows (cpp)` | `cpp` |
| `windows (c-ocaml-swift jvm-dotnet-beam go-rust-zig-scripting rest)` | every other part |

Between them they run what `npm run test-whole` ran in the one job: the
parts are the ones the ubuntu and macOS jobs run, and
`ts/test/nightlyparts.test.ts` checks that the Windows matrix names each
part once.

The same commit corrects the two sentences in `AGENTS.md` that say what
the Windows job runs.

As one job, the Windows suite took between 3 h 35 min and 4 h 41 min on
10, 12 and 14 December, and was cancelled at the six-hour job limit on 11
and 13 December, which gives no verdict. The run of 13 December was not
stuck: each phase took 1.6 to 2 times as long as on the 14th. The cpp
lanes are half of the run, 109 of 216 lane-minutes on 14 December, so
they get a job of their own.

Neither job has run on Windows yet. `nightly-parts.js` runs the same
commands there as in the ubuntu jobs, and the first nightly after the
push is its first run. To see it sooner:

```sh
gh workflow run nightly.yml --ref main
```

Apply the patch with:

```sh
git switch main && git pull --ff-only
git am patch/nightly-windows-split.patch
git rm -rq patch
git commit --amend --no-edit
git push origin main
```

The `git rm` and the amend delete this folder, which holds nothing else,
and fold the deletion into the applied commit.
