# Plan: the PayConex SDK review

Status: **plan** (2026-12-02). Nothing here is implemented. Checked against
sdkgen `main` at ee1a442f (4.56.0) and apidef 8.36.0. Paths are relative to
the sdkgen repository root unless another repository is named. Amended
2026-12-08 at Q8 and D7 to D9: the refusal at construction is opt-in per
project.

An integrator filed thirteen issues against a generated SDK,
voxgig-sdk/bluefin-payconex-sdk#1 to #13, from its C++ and JavaScript
targets. The maintainer ruled on each on 2026-12-02. This plan carries the
accepted rulings into the generator.

**Identifiers.** An issue is named by its tracker number; `SDK#n` is an
issue of the SDK's repository. WP names a work package, R a release, Q a
ruling the maintainer gave and D a decision this plan makes, which can be
reversed before its package starts.

## 1. Summary

Eleven generator issues are open for this work, #558 to #568 and #570, with
#365 beside them. One filed for it, #569, is closed: the `validate` feature
it asked for has shipped in every bundled target since before 4.56.

The SDK the reports came from was generated with sdkgen 4.34 and apidef
8.25. It was regenerated in a scratch copy on 4.56.0 and 8.36.0 and the
reported cases run against it offline. Section 3 holds what that found.
Four of the reported defects still occur on the current release, one is
fixed, and the regeneration itself changes the SDK's entity names, which is
a question for the SDK's project and not for this plan's packages.

The order is by what blocks the integrator. Three defects stop a first
integration and go first (R1). The client's construction and options follow
(R2), then the C++ target's build and layout (R3), HMAC signing (R4), and
last the two parity items that touch every target's utility layer (R5).

## 2. Rulings

| | SDK issue | Ruling | Issue |
| --- | --- | --- | --- |
| Q1 | SDK#1, SDK#2 | The same utility names in every target and one utility per file where the language allows it. Each language keeps its own casing. | #558 |
| Q2 | SDK#3 | No `Value` wrapper in the dynamic targets. Typed signatures on the utilities instead. | #559 |
| Q3 | SDK#4 | A static library target, linked by the SDK's own tests. No shared library. | #560 |
| Q4 | SDK#12 | Logging needs no external dependency. | #561 |
| Q5 | SDK#6 | A body field is read under its canonical or its original name, and an unknown field passes through. | #562 |
| Q6 | SDK#11 | `create(reqdata, ctrl)` stays. The path parameter comes from the entity's match or from the data. | #563 |
| Q7 | SDK#10 | A client option for default parameters, honoured by `direct()`. | #564 |
| Q8 | SDK#8 | The constructor refuses a client with no credential. Amended 2026-12-08: for PayConex, by one line of its project model, and no longer the default for other SDKs (WP2). | #565 |
| Q9 | SDK#9 | A named server, an HMAC scheme, documented defaults. Credentials under `auth` are not taken. | #566, #567, #568 |
| Q10 | SDK#5 | An opt-in `validate` feature. | #569, closed |
| Q11 | SDK#13 | The `debug` feature traces context, spec and fetch definition. No compile-time flag. | #570 |
| Q12 | SDK#7 | Folded in with #365. | #365 |

The maintainer added, on Q9, that more work is needed to let a project
customise its options, and that a design for it will follow. Nothing in
this plan anticipates that design; section 6 names where the two meet.

## 3. What checking found

Run on the scratch regeneration, `js` target, with a `system.fetch` stub
recording each request. The results on the original 4.34 SDK were the same
in every case but the last.

- **Nested create (#563).** `client.IFrame({ account_id }).create(data)`
  fails with `URL path has no value for {account_id}`, and nothing is sent.
  `create({ account_id, ...data })` works, and `account_id` is kept out of
  the body. So of the two routes Q6 names, the entity-match route is the
  broken one.
- **Body fields (#562).** With the API's names (`cardSettings`,
  `allowedPaymentMethods`) the body sent holds only the fields whose two
  spellings coincide; the rest are dropped without an error. With canonical
  names (`card_setting`) they are sent. `googlePaySettings` and
  `savePaymentOption` are not in the API definition's request schema, which
  also declares `additionalProperties: false`, so no spelling sends them.
- **pino (#561).** Installed alone, the package fails at `require`, before
  any client exists: `src/Config.js` loads `LogFeature.js`, which requires
  `pino` and `pino-pretty` at the top of the file, whether or not the log
  feature is active. Without pino all 43 test files fail. A default npm
  install hides it by installing peers.
- **Credentials (#565).** `new SDK()` constructs. The first call is sent
  with no `Authorization` header and no error. With `apikey` alone the
  header is `Basic` over `key:` with an empty secret.
- **README language (#365).** Fixed for cpp: the regenerated Error
  handling section is C++. `ts/src/cmp/ReadmeErrors.ts` now has an entry
  for each of the twenty bundled targets. #365 is still open, so WP5
  starts by measuring what remains of it.

Three more facts from reading `main`:

- **`validate` exists.** `ts/project/.sdk/model/feature/validate.aontu`,
  in all twenty bundled targets. It does not check nested objects, array
  elements, enums, formats or bounds, and says so in its reference.
- **The C target already builds a static library.** `tm/c/Makefile` builds
  `libsdk.a` and its tests link it. #560 is the cpp half.
- **The utility split is uneven well beyond cpp.** Files under a
  `utility` directory, the struct port excluded: ts 43, c 43, js 42, lua
  42, java 41, py 41, csharp 40, go 40, rust 40, perl 39, php 39, rb 39,
  kotlin 21, swift 19, scala 18, cpp 9, zig 7, ocaml 3, elixir 2, clojure 0.
  cpp holds its pipeline in one 2,526-line `utility/pipeline.hpp`.

And two from the regeneration that belong to the SDK's project:

- **apidef 8.36 names the entities differently.** `Iframe` becomes
  `IFrame`; `PaymentIframe`, `Init`, `IFrameCreateInstance` and
  `AccountUpdater` are gone, and `Account`, `Instance`, `N3D`, `Record` and
  `Subscription` are new. A regeneration is a breaking change to that SDK
  unless its guide pins the old names.
- **Ten struct corpus cases fail after the upgrade** (`Unknown validator
  $ONE`), because the project's own test corpus was not refreshed with the
  tools.

## 4. Rules every package follows

The repository's standing rules, restated because each package meets them.

- **ts and js first, then every target that has the thing changed.** A
  package is not done in one language.
- **Prove it in the shared corpus where it is expressible as data**, so
  each target with a runner executes the same case.
- **Build and run on the real toolchain.** A target whose compiler is
  absent where the work happens is named as unverified in the pull request.
- **An option is declared once**, in `main.kit.optspec` or a feature's
  `config`, and the generated documentation derives from it.
- **Everything that leaves the pipeline passes through `clean`.**

## 5. Work packages

### WP1. The three defects that stop a first integration (R1)

**#563, nested create.** Reproduce in `ts/test` with a model whose create
route has a parent parameter. The parameter lookup reads `ctx.match`, so
the defect is in how a create receives the entity's match; find it in ts,
then check each target's create against it. Pin both routes in
`TestEntity_<lang>`. Show the nested create, with its parent parameter, in
the README's create example, as `list` already does.

**#562, body fields.**

- D1. The original name is accepted through the point's existing
  `transform.req`, which already maps original to canonical: a field is
  read as `reqdata.<canonical>`, else `reqdata.<original>`. No second table.
- D2. When both spellings are given, the canonical one wins.
- D3. An unknown field is copied through under the name the caller gave.
  With the `validate` feature on and `strict: true`, it is refused instead;
  that is the existing meaning of `strict`.
- D4. A point whose transform is a function is left alone.

A corpus case each for original names, both spellings and an unknown field.

**#561, logging.**

- D5. `LogFeature` requires nothing at load. It resolves a logger when the
  feature initialises: the caller's `logger` option, else pino if it can be
  loaded, else a built-in logger writing JSON lines to the console at the
  configured level.
- D6. `pino` and `pino-pretty` become optional peers
  (`peerDependenciesMeta`), so an install neither fetches nor demands them.
- A lane packs the generated js and ts SDKs, installs each alone with no
  peers, requires it, constructs a client with logging on, and runs the
  suite.
- Check the other targets' log features for a hard dependency of the same
  kind, and list what is found in the pull request.

### WP2. Construction and options (R2)

**#565, refusal at construction.**

- D7. The constructor fails when the API declares security and the
  credential its scheme needs is absent or empty. For Basic that is both
  `apikey` and `secret`: a key with an empty secret is refused too.
  By ruling this covers static credentials only: Basic, an API key and a
  bearer token given at construction. A client of an API whose scheme is
  OAuth or a cookie constructs as it does today, since its credential is
  obtained afterwards.
- D8. It does not fail when `auth` is `null`, when the `test` feature is
  active, or when the `secrets` feature is active, since that feature
  supplies the credential later.
- D9. This changes behaviour for a caller who constructs first and sets
  credentials never, which today works against public endpoints. The
  release notes say so, and it is the reason R2 is a minor release with a
  breaking note rather than a patch.
- A `refused` corpus case, and its counterpart for each exemption.

*Amended 2026-12-08.* The refusal PayConex asked for is kept for PayConex
by one line in its project model, `main: kit: config: auth: required:
true`, and from sdkgen 4.63.0 it is no longer the default for other SDKs.
Built as D7 to D9 say, it refused a keyless client of every API that
declares a static scheme, and over the 794 public APIs the SDK fleet is
built from, 122 of the 184 that declare one leave some or all operations
open in their own definitions, so their SDKs refused a call that the
definition says needs no credential. PayConex itself leaves 1 of its 44 operations open, so nothing
in a definition tells it apart from them, and only its project can ask.
With the line set, D7 and D8 stand as written: the same error,
`auth_required`, and the same three exemptions. D9's breaking note now
concerns a project that sets the line; for every other SDK, 4.63.0
removes the refusal that 4.61.0 shipped, though the upgrade guide filed
it under 4.58.0. The `refused` corpus cases run only on a model that sets
it. The ruling is R28 of `docs/design/sdk-options-plan.md`, which amends
that plan's F26 and D28 to match.

**#564, default parameters.**

- D10. The option is `params`, a map of name to value, in
  `main.kit.optspec`. It is read last in `paramValue`, after the call, the
  entity's match and the data, so anything more specific wins.
- D11. It supplies path and query parameters an operation declares. It
  never adds a parameter an operation does not declare.
- `direct()` reads it the same way. The five targets whose options are a
  closed value union carry it as plain data, so no seam is needed.

**#566, named server.**

- D12. The option is `server` given a string, naming a declared server.
  Today `server` is a map of server variables; a string is a new form of
  the same option, so no existing use changes.
- D13. A server's name is its OpenAPI `description` reduced to a token,
  else its index. A project can rename them in its model. The names are a
  fact computed once in `ts/model/fact.aontu`.
- A literal `base` wins over a named server. An unknown name fails at
  construction, listing the names.

**#568, documented defaults.** A table of client options with type and
default in each target's REFERENCE, derived from `main.kit.optspec` and
the generated config the way `FeatureDocs` derives a feature's table. The
text guard's pins are updated in the same change.

**#570, debug trace.**

- D14. A new option of the `debug` feature, `trace`, off by default even
  when the feature is on. With it, each ring-buffer entry gains the context
  summary, the spec and the fetch definition, by step.
- D15. Entries pass through `clean`, as they do now. The `onEntry` callback
  is how a developer prints them; the feature prints nothing itself.

### WP3. The C++ target (R3)

**#560, static library.** `make lib` builds `libsdk.a` from a source file
per translation unit that the headers are split to allow. The test
binaries link it. The README of both c and cpp shows a consumer's link
line. This depends on the split below, so the two are one package.

**#558 for cpp.** Split `utility/pipeline.hpp` into one header per utility,
named as ts names them in snake case, and rename the helpers that differ
(`cleanAddCfg` to `cleanAdd`, `cleanAddSensitiveCfg` to
`cleanAddSensitive`, and whatever else a full comparison finds).

- D16. `utility/pipeline.hpp` stays as an umbrella header that includes
  the split ones, so a project's own code that includes it still compiles.
- D17. The reference list of utilities is stated once, in a test, as data;
  each target's tree is checked against it with the target's casing rule.
  A target not yet split is on a pending list in that test, which shrinks
  as WP6 proceeds and fails when an entry no longer applies.

Built and run with the cpp lanes, including the README compile lane.

### WP4. HMAC signing (R4)

A design note first, then the targets. The note settles:

- the model keys that describe a scheme: the parts of the signed string
  and their order, the digest, the encoding, the header layout, the nonce
  and timestamp sources;
- whether it is an auth scheme in `prepareAuth` or a feature at
  `PreRequest`. It must sign the final request, after every other feature
  has shaped it, which argues for the pipeline's last step;
- how `clean` treats the signing secret and the signature;
- a clock and nonce seam, so the corpus can pin a signature exactly.

D18. PayConex's scheme is the first instance and the corpus's test vector,
taken from the vendor's published documentation. The note is put to the
maintainer before any target is written, since it adds model surface.

The note is `docs/design/payconex-hmac.md`. Its four questions were ruled
on 2026-12-03: an `hmac` feature placed innermost; the scheme declared in
the project's apidef guide and recorded by apidef in both ports; the
scheme chosen by `auth.scheme` with a per-server default; and a plain-data
time and nonce seam honoured in test mode only.

### WP5. README language (#365)

Measure first: generate every bundled target and scan the Error handling
and Entity state sections for a fence in another language, which the text
guard's `fence` relation already does. Fix what remains, extend the guard
if it missed it, and close #365. The packaged targets are the language
pack's own issue.

### WP6. Utility parity in the remaining targets (R5)

**#558 beyond cpp.** In order of distance from the reference: clojure,
elixir, ocaml, zig, scala, swift, kotlin, then a name-by-name comparison of
the twelve targets already near the full count. Each target is its own
pull request, with its suite run on its toolchain.

D19. "Where the language allows it" is decided per target and recorded in
the test's data with a reason. A target where one file per function fights
the language's module system keeps one module, with the reference names.

**#559, typed signatures.**

- ts: the utilities hold 355 uses of `any`. Replace those in signatures
  with the declared types (`Context`, `Spec`, `Point`, `Result`, ...), and
  leave `any` where the value is the caller's data.
- js: JSDoc `@param` and `@returns` on every utility; there are none now.
  The js lane type-checks them with `tsc --checkJs`.
- py type hints, rb YARD, php docblocks, and the same for lua, perl,
  elixir and clojure in their own forms.

D20. The annotations are checked where the language has a checker (tsc,
mypy or pyright, and so on) and are documentation elsewhere.

D21. A value whose shape the model fixes gets a named type, and only the
caller's own data stays untyped. The parameter record is the first case:
`ParamDef`, one entry of a point's `args.params`, with `name`, `orig`,
`type`, `kind`, `reqd` and `example`. `Point`, `Spec` and the operation
record follow the same rule.

By the maintainer's ruling, every target represents `ParamDef` in the form
its language has for a record: an interface in ts, a JSDoc typedef in js,
a struct or class in the static targets, a typed dict or dataclass in py,
and a documented, checked table shape where the language has no record
type. In the static targets these records travel as the generic `Value`
today, which types them no more than `any` does. Their point config is
loaded as a `Value` tree, so each gains one conversion from that tree to
the record, at the point where `args.params` is read; where that happens
is decided per target before its change starts.

D22. The `param` utility takes a `ParamDef` and nothing else, in every
target. Today it also accepts a
bare name, which it tells apart at run time, and the only callers of that
form are each target's `test` feature (`param(ctx, 'id')` and the record
match). Those calls move to `paramValue(ctx, point, key)`, the name
lookup that already exists. One thing is settled first, by switching the
calls and running each test feature's suite: `param` writes the point's
alias for the name into `spec.alias` before it looks the value up, and
`paramValue` does not, so the mock may rely on that write. `param` is a
member of the utility registry, so the narrower contract is named in the
release notes.

The tests move with it: each target's `test` feature, which ships in the
SDK, and every generated or template test that calls `param` with a
name. A guard in `ts/test` scans each target's templates for a call of
`param` with a string literal, so the form cannot return.

## 6. Order and releases

| Release | Packages | Kind |
| --- | --- | --- |
| R1 | WP1 | patch |
| R2 | WP2, WP5 | minor, with the breaking note of D9 |
| R3 | WP3 | minor |
| R4 | WP4 | minor |
| R5 | WP6 | minor, one or more |

WP1's three items are independent and can run in parallel. WP2's four
option items all edit `main.kit.optspec` and each target's `makeOptions`,
so they run in sequence or as one change.

The options-customisation design the maintainer will supply meets this
plan at WP2: `params`, the string form of `server` and the options table
are all additions to the option spec. If the design arrives before R2,
WP2 is re-read against it before it starts.

## 7. The SDK itself

Out of the generator's packages, and listed so that it is not lost. The
integrator sees none of this until the SDK is regenerated.

- Regenerate bluefin-payconex-sdk on the release that carries R1, with its
  copies updated by `package update` and its test corpus refreshed.
- Add `googlePaySettings` and `savePaymentOption` to the API definition,
  if the vendor's schema is to be corrected locally.

**Entity names.** apidef 8.36 assigns 20 of the definition's 44 operations
to a different entity or operation than 8.25 did. The maintainer ruled on
them route by route on 2026-12-02. Two groups are pinned in the SDK's
guide; the rest take apidef's output.

| Routes | 4.34 SDK | Regenerated SDK | How |
| --- | --- | --- | --- |
| `payment-iframe`, `payment-iframe/{iframeId}` | `Iframe` (list, create, load, patch), `PaymentIframe` (remove) | `Iframe`, all five operations | guide: name `i_frame` as `iframe` |
| `.../instance/init`, `.../instance/{iframeInstanceId}` | `IFrameCreateInstance.create`, `IFrameInstance.load` | `IframeInstance`, create and load | guide: both routes to one entity |
| `account-updater/{kind}/subscribe` | create on `AccountUpdaterSchedule` and `...ScheduleWithResult` | `Account.create` with `$action` per kind | apidef |
| `account-updater/subscriptions/{subscriptionId}` | `AccountUpdater.remove`, `...SubscriptionWithResult` load and patch | `Subscription` load, patch, remove | apidef |
| `.../subscriptions/{subscriptionId}/records/{recordId}` | `AccountUpdater.remove` | `Record.remove` | apidef |
| `3DS/{resourceId}/status` | `ThreeDSecureStatus.load` | `N3D.load` with `$action: 'status'` | apidef |
| `3DS/{resourceId}/browser-authenticate` | `ThreeDSecureAuth.create` | `ThreeDSecureBrowserAuthenticate.create` | apidef |
| `payments/init` | `Init.create` | `TransactionMeta.create` | apidef |
| `api-key-scopes` | `ListApiKeyScopesEntry.list` | `ApiKeyScope.list` | apidef |
| `applePay/enrollment` GET | `ApplePayMerchantDetail.list` | `ApplePayMerchantDetail.load` | apidef |
| `account-updater/updates/{updateId}` | `AccountUpdaterUpdate.load` | `AccountUpdaterUpdate.list` | apidef |

The regenerated SDK is a breaking release for the integrator, and its
changelog carries this table.

## 8. Open points

- The options-customisation design, which the maintainer will supply.

Settled since the first draft:

- Deeper validation, of nested objects, array elements and enums, is a
  capability for a later delivery: #572, blocked on voxgig/apidef#265.
- The refusal at construction covers static credentials only (D7), and
  since 2026-12-08 only in an SDK whose project asks for it (WP2).
- The entity names of the regenerated SDK, section 7.
- No implementation starts until this plan's pull request is reviewed.
