# Patches awaiting a push with the `workflow` scope

A change under `.github/workflows/` can only be pushed by a credential
that holds GitHub's `workflow` scope. When a writing session does not
have that scope, the change travels here instead as a patch against
`main`, for a maintainer to apply and push.

Remove the patch in the same change that applies it, so this folder
holds only what is still pending.

## Pending patches

### `nightly-split.patch`

Divides two jobs of `.github/workflows/nightly.yml` that run into the
runner's six-hour limit. A job stopped there gives no verdict, and hides
the failures it met on the way.

| job now | jobs with the patch |
| --- | --- |
| `toolchains jvm-dotnet-beam`, on ubuntu and on macOS | `toolchains kotlin` and `toolchains jvm-dotnet-beam`, each on both |
| `windows` | `windows (cpp)`, `windows (c-ocaml-swift kotlin jvm-dotnet-beam go-rust-zig-scripting)` and `windows (rest)` |

Every job runs its parts through `ts/build/nightly-parts.js`, which the
patch gives a part for kotlin. `ts/test/nightlyparts.test.ts` checks that
each matrix names each part once. The same commit corrects the two
sentences in `AGENTS.md` that say what the nightly runs.

What the runs took:

- **Windows** was stopped at the limit in 9 of its 14 runs on `main` from 13
  to 26 December 2026, and last passed on 14 December, in 3 h 40 min. The cpp
  lanes were half of that run, 109 of 216 lane minutes.
- **The JVM, .NET and BEAM lanes** took 5 h 54 min on ubuntu on 26
  December, and were stopped at the limit on macOS. Kotlin's lanes are 149
  of their 351 lane minutes on ubuntu.

A Windows job has not run its parts this way yet: the script runs the same
commands there as in the ubuntu jobs, and the first nightly after the push
is its first run. To see it sooner:

```sh
gh workflow run nightly.yml --ref main
```

Apply the patch with:

```sh
git switch main && git pull --ff-only
git am patch/nightly-split.patch
git rm -rq patch
git commit --amend --no-edit
git push origin main
```

The `git rm` and the amend delete this folder, which holds nothing else,
and fold the deletion into the applied commit.
