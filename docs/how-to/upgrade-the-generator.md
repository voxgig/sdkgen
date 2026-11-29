# How to upgrade the generator in a project

A project pins `@voxgig/sdkgen` in `.sdk/package.json`, and `.sdk/` holds
copies of the templates and components that release installed. Upgrading
moves both: the package, then the copies. This page is the safe path, and
what to do where a project cannot take it.

## Prerequisites

- A scaffolded SDK project, run from its `.sdk/` directory.
- Everything committed, so `git diff` shows what the upgrade changed.

## The safe path

```bash
npx voxgig-sdkgen package update @voxgig/sdkgen
npx voxgig-sdkgen doctor
npm run generate
```

`package update` checks the copies before it fetches anything, then
installs the latest release with a tilde range and brings the copies up to
it. A copy the project changed takes the update by a three-way merge; one
it cannot merge stops the update with nothing changed, as
[The copies in `.sdk` merge](../explanation/copies-merge.md) explains.
`doctor` then reports anything left over, and exits non-zero while it does.

Run each target's own tests after `generate`, as after any regeneration.

## Leftover output and model files

A release can retire a generated file, and an earlier project can leave a
model file that nothing includes, such as a `.aon` file from before the
rename. `doctor` reports the first as **superseded** and the second as an
**orphan model**. Delete superseded output with:

```bash
npx voxgig-sdkgen doctor prune
```

For orphan model files, list them first:

```bash
npx voxgig-sdkgen doctor prune --orphans
```

Check each one. A file that holds configuration the project still means
has lost its include: add the include back rather than deleting the file.
Delete the rest by name, with paths relative to `.sdk/model`:

```bash
npx voxgig-sdkgen doctor prune --orphans --select sdk.aon,target/old-index.aon
```

Where the orphan is the definition of a target, a feature, or an edition,
and the item itself should go, run `<kind> remove <name>` instead. Add
`--dryrun` to see what either command would delete.

## When `package update` stops

The error lists each file and the reason. For a file the copy record holds,
fold the incoming change into it and re-run with `--keep`, or re-run with
`--force` to take the incoming copy. For a file the record does not hold,
nothing shows whether it holds a local change or an older copy, so commit
and re-run with `--force`, then restore any local change from `git diff`.

## Copies older than the floor

Components copied from a release before 4.23.0 do not compile against the
current generator, and model files copied before 1.3.18 use `//` comments,
which the model compiler does not read. A merge cannot repair either.
`doctor` names such a target where the copy record or the model file shows
it, and `npm run generate` failing in `tsc` on files under `src/cmp/<t>/` is
the same problem. Replace the copies:

```bash
git commit -am "Before replacing the <t> copies"
npx voxgig-sdkgen target add <t> --force
```

Then compare with `git diff` and restore any local change by hand.

## Releases up to 4.41.0 do not run on a fresh install

A project whose pin resolves to 4.41.0 or earlier, such as `~4.40.1`,
installs with no lockfile a release whose command line fails on every verb
with `One is not a function`, because it resolves a newer `shape` than it
was written for. `package update` is one of those verbs, so it cannot move
the pin. Move it by hand, with the tilde range `package update` writes:

```bash
npm install --save-dev --save-prefix=~ @voxgig/sdkgen@latest
```

Then take the safe path.

## Constructors in Go, Rust, Zig and C return an error

From 4.48.0, a Go, Rust, Zig or C client reports a missing value for a
required server variable as an error from its constructor, where it used to
stop the process. The error's code is `server_var_required`, and its message
names the variable and quotes the base URL. The constructors change shape:

| Target | Constructor | Refusal |
|---|---|---|
| Go | `New<Name>SDK(options)` and `New()` return `(*<Name>SDK, error)` | a non-nil `error` |
| Rust | `<Name>SDK::new(options)` and `new()` return `Result<Rc<<Name>SDK>, <Name>Error>` | `Err` |
| Zig | `<Name>SDK.new(options)`, `new_with` and `new()` return `NewResult` | `.err`, where `.ok` holds the client |
| C | `<name>_sdk_new(options, &err)` takes a `PNError**` as well | `NULL`, with `*err` set |

A call written for the old shape no longer compiles against the regenerated
SDK, so the compiler finds each one: in the application, and in any
component or template the project keeps in `.sdk` that builds a client.
Handle the error where the client is made, as the regenerated README's quick
start does. The test-mode constructors, `TestSDK` in Go and `test_sdk`
elsewhere, keep their single result, because test mode fills every server
variable and so cannot refuse.

## An API that declares no authentication receives no key

From 4.48.0, the SDK of an API whose spec declares no authentication places
no credential, unless the project switches auth on. Earlier releases
documented no authentication for such an API and still sent an API key the
caller passed. A caller that relies on that key reaching the API now sends
none. Where the API takes a key its spec does not declare, switch auth on
in the project's model, as
[`isAuthActive`](../reference/api.md#isauthactivemodel--boolean) describes,
and regenerate.

## The secrets feature follows the same rule

From 4.49.0, the secrets feature places a credential only where the rest of
the SDK does. Over an API whose spec declares no authentication it resolves
no key, buys no access token, and retries no refusal, where 4.48.0 and 4.48.1
still sent the key it resolved, and bought a token when an exchange was
configured. A project that relies on that key reaching such an API switches
auth on, as the preceding section describes, and regenerates.

Under HTTP Basic, the feature now writes the header `prepareAuth` writes:
`Basic` and the base64 of the resolved key or bought token joined to the
`secret` option. Earlier releases wrote `Basic` and the bare value, which
dropped the secret.

## The Python SDK sends with the standard library

From the release after 4.52.0, a generated Python SDK sends its requests
with the standard library's `http.client`, and its `pyproject.toml` declares
no runtime dependency, where earlier releases required `requests`. Proxies
named in `HTTP_PROXY`, `HTTPS_PROXY` and `NO_PROXY` still apply, cookies are
still not kept between calls, and redirects follow the same rules. The
certificate authorities are the platform's own rather than the `certifi`
bundle `requests` reads.

An application that wants `requests` back installs the package's `requests`
extra and passes the shipped transport as `system.fetch`, as
[the features reference](../reference/features.md#connections-are-reused)
shows.

## Ruby SDK classes live under the SDK's module

From the release after 4.52.0, a generated Ruby SDK declares its entity
classes and typed models under a module named for the SDK, and names its
copy of the struct library for the SDK too: an SDK named `Acme` declares
`Acme::PlanetEntity`, `Acme::Planet` and `AcmeStruct`, where earlier
releases declared `PlanetEntity`, `Planet` and `VoxgigStruct` at the top
level. Two SDKs, or an SDK and the `voxgig_struct` gem, now load into one
process without one redefining the other. A client's accessors are
unchanged; code that names one of these constants directly takes the new
name.

## An empty operation list in a README introduction

From 4.48.0, `introOps` returns no operation for an API none of whose active
entities has one, where it returned `list` and `load` before. A README
introduction copied from an earlier release prints what it returns in
parentheses, so for such an API it prints an empty list, `()`, until the
copy moves on. The safe path moves the copies with the package. Where the
package moved alone, after a bare `npm install` for example, re-add each
target:

```bash
npx voxgig-sdkgen target add <t>
```

## Copies newer than the package

`doctor` reports copies as **ahead** when the copy record dates them from a
newer release than the one installed: the package was moved back, by a
re-scaffold that lowered the pin, say. Move it up again with
`npx voxgig-sdkgen package update @voxgig/sdkgen`. `package update
--no-fetch` and `target add` would put the installed release's older copies
back.

## Related

- [The copies in `.sdk` merge](../explanation/copies-merge.md)
- [Command-line reference](../reference/cli.md)
- [Use an sdkgen package](./use-an-sdkgen-package.md)
