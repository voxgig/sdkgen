# How to use voxgig/station with a generated SDK

[voxgig/station](https://github.com/voxgig/station) is the runtime
companion: every generated SDK an application uses registers with a
local `Station` as a plugin, and station becomes the one place outbound
integrations are configured, credentialed, and observed. The full
design lives in the [station repository](https://github.com/voxgig/station);
this page is the install flow and the two ways to bind.

## Add the station feature to an SDK project

The feature ships as an sdkgen package, `@voxgig/sdkgen-station`:

```bash
cd my-sdk/.sdk
npm install --save-dev @voxgig/sdkgen-station
voxgig-sdkgen package add @voxgig/sdkgen-station
npm run generate
```

The npm install comes first because `package add` resolves from
`.sdk/node_modules` and deliberately does not fetch (only
`package update` shells out to npm). The add installs the declared
station feature — no separate `add-feature` step — and the next
generate emits the per-target adapter and names the station library in
each generated manifest. Where the feature model marks that dependency
optional, installing the SDK does not install station: the application
installs it when it binds the SDK. The station section of each generated
README says which, and how.

The feature is present but **off by default**
(`feature.station.active: false` in the generated config); a project
that does nothing gets exactly the SDK it had before.

## Declare instances in `station.json` (the leading form)

The application — the consumer of the generated SDK — declares its
integrations in a `station.json` at its repo root. Committable: it
holds names and stores, never values.

```json
{ "station": 1,
  "profiles": { "default": {
    "sdk": { "voxgig-solardemo": {
      "package": "@voxgig/voxgig-solardemo-sdk" } } } } }
```

```ts
import { Station } from '@voxgig/station'

const station = Station.open()                 // reads + validates station.json
const solar = station.sdk('voxgig-solardemo')  // built on first ask, cached
```

**`package` is what makes this zero-import form work.** Self-registration
happens when the SDK's own main module executes, and nothing here has
executed it: Node does not load a package just because something else
declares it. `package` names the module for station's loader to import,
which runs the main module, which registers the factory — so the
application imports station and nothing else. (It is honoured only from
repo-scoped config, since it names code to import.) An application that
imports the SDK for its types anyway can drop the key: that import is
itself the bootstrap. Without either, `sdk()` raises
`station_no_factory`, naming the remedy.

`open()` validates the whole file at once — a mistyped key fails there,
with every error reported — and constructs nothing. The instance is
built lazily on the first `sdk()` call, through a process-global
factory table filled three ways: a generated SDK **self-registers** its
`{construct, config}` pair at module init (in ts, js, go, py, rb, php,
and perl), `Station.provide(api, factory)` is the one-line explicit form
for the other station libraries that have this front door, and in
dynamic languages the loader imports a declared `package` on demand.
Note what the application code no longer contains: no SDK import, no
constructor, no credential.

Go is the exception to the zero-import form. A Go program links only
what it imports, so the Go station library has no loader, and it
ignores a `package` key with a warning event. A blank import of the SDK,
`import _ "<module>"`, runs its `init()`, which registers the factory,
and that one line is the bootstrap. A PHP SDK needs no `package` key
either: Composer loads its entry file, which registers the factory. When
that file runs before the station library's own, the factory waits in a
list the library registers from when it loads.

The C#, Swift, Lua, Elixir, and Dart station libraries have no
declarative front door: no `sdk()`, `provide()`, or `check()`. A C# or
Swift SDK binds through its constructor, and `station.options()` names
the instance, a tagged one included. The Lua, Elixir, and Dart libraries
have no tagged instances either: an SDK there binds through `connect()`
or its own constructor, one client per API. The station libraries for C,
C++, Swift, Lua, Elixir, and Dart do not use sekreto: they read secrets
from the environment alone. The copy a C SDK carries also looks up no
`station.json`: the application passes the file's text to `open()`.
There is no station library for Clojure, Scala, Zig, OCaml, Haskell, or
Lean, so an SDK in one of those has nothing to bind to, and its README
has no station section.

The `sdk` map is keyed by **ref** — `api$tag`, where an untagged ref
*is* the api slug (the SDK model's hyphenated `name`). A second
instance of one API is one more key:

```json
"sdk": {
  "voxgig-solardemo":      {},
  "voxgig-solardemo$test": { "base": "https://api.solar.test" }
}
```

The secret name derives from the **instance** name — instance token
lowercased plus `.apikey`, so `voxgig-solardemo` reads
`VOXGIG_SOLARDEMO_APIKEY` (the env var the generated README already
documents, unchanged) and `voxgig-solardemo$test` reads
`VOXGIG_SOLARDEMO_TEST_APIKEY`. Pin a name instead with `secret` on
the instance, or at the api level for a shared key. An instance whose
credential is two values, as HTTP Basic's username and password are,
reads the second under `.secret` in place of `.apikey`, so
`voxgig-solardemo` reads `VOXGIG_SOLARDEMO_SECRET` beside it. A pinned
`secret` names the first, and the second keeps its derived name.

SDK features are configured in the same file — fleet-wide
(profile-level `feature`), per api, or per instance — rather than per
call site; the option keys are validated against the schema each
feature model declares (this is what `configDefinition`'s embedded
feature options and `transport` roles exist for). And `station.check()`
resolves and constructs every active instance without sending a
request, so a mistyped package name or feature option is a CI failure
rather than a 3 AM one.

## Bind imperatively: `connect()` and `adopt()`

The declarative form is the leading one; the two-line imperative form
is the retrofit path for an existing application, needs no
`station.json` at all, and stays fully supported:

```ts
import { Station } from '@voxgig/station'
import { SolardemoSDK } from '@voxgig/solardemo-sdk'

const station = Station.open()               // profile/env/proxy all defaulted
const solar = station.connect(SolardemoSDK)  // was: new SolardemoSDK({ apikey: … })
```

With no `station.json` and no proxy, this runs solo: the secret is
resolved by [sekreto](https://github.com/voxgig/sekreto)'s default
env-provider chain under the SDK's documented env var
(`<SLUG>_APIKEY`), the credential leaves `options()`/`prepare()`
output, and `station.tap(console.log)` shows live traffic.
`connect(SDK, { as: 'test' })` binds a second, tagged instance —
`as` is a tag, so the ref is `<slug>$test`, same as the declarative
key.

Languages where passing a class is not idiomatic use inverted binding —
the SDK's own constructor with station-built options:

```go
st := station.Open()
solar, err := solardemo.NewSolardemoSDK(st.Options())
```

Retrofitting an SDK generated before the feature existed:
`station.adopt(SDK, opts)` constructs the client with the library's
carried adapter; regenerate with the feature to graduate to the
generated path.

## Profiles

Profiles live in the same `station.json`: per-profile secret chains
(`secrets.providers`, sekreto's own spec form, passed through
untouched), and overlays that adjust instances rather than redeclare
them — `"sdk": { "voxgig-solardemo$test": { "active": false } }` in a
`prod` profile switches the test instance off with one key.
`VOXGIG_STATION_PROFILE=prod` or `Station.open({ profile: 'prod' })`
selects a profile.

## Errors

Station error codes follow the SDK house grammar and live in one
catalog: [station error codes](../reference/station-errors.md).
