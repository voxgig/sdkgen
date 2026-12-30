# Architecture Decision Record

This is the register of **fundamental** decisions for sdkgen: the small
set of choices that everything else in the repository is built on, and
that a contributor (human or agent) must not quietly reverse.

An entry belongs here when reversing it would change what the project
*produces* rather than how one part of it works. Ordinary design choices
— which data structure a component uses, how a message is worded — live
in the code and in [`docs/`](docs/README.md), not here. Design documents
that work a subsystem out in depth live in
[`docs/design/`](docs/design/); an ADR states the decision those
documents are built on.

Each entry states the decision, the context that forced it, the
consequences we accept in exchange, and how the decision is enforced in
practice. Entries are append-only and numbered in order. A decision that
no longer holds is not deleted: its status changes to **Superseded by
ADR-NNN**, so the reasoning that led there stays readable. An entry marked
**Proposed** states a decision that is made and not yet enforced: it
becomes Accepted when the enforcement it names exists.

| ADR | Decision | Status |
|-----|----------|--------|
| [ADR-001](#adr-001--the-model-is-the-only-input-no-spec-annotations) | The model is the only input; no spec annotations | Accepted |
| [ADR-002](#adr-002--a-generated-sdk-carries-only-what-it-uses) | A generated SDK carries only what it uses | Accepted |
| [ADR-003](#adr-003--diagnostics-are-redacted-by-default) | Diagnostics are redacted by default | Accepted |
| [ADR-004](#adr-004--generated-text-states-only-what-the-model-declares) | Generated text states only what the model declares | Accepted |
| [ADR-005](#adr-005--every-sdk-target-carries-test-mode-and-its-entities) | Every SDK target carries test mode and its entities | Accepted |
| [ADR-006](#adr-006--file-bytes-are-neither-data-nor-diagnostics-and-a-string-is-never-a-path) | File bytes are neither data nor diagnostics, and a string is never a path | Proposed |
| [ADR-007](#adr-007--the-ts-target-is-the-archetype-of-every-targets-code-structure) | The ts target is the archetype of every target's code structure | Proposed |
| [ADR-008](#adr-008--a-targets-language-is-known-only-to-that-target) | A target's language is known only to that target | Proposed |

---

## ADR-001 — The model is the only input; no spec annotations

**Status:** Accepted

**Companion:** [apidef ADR-002](https://github.com/voxgig/apidef/blob/main/ADR.md#adr-002--guideaon-is-the-only-correction-surface)
— the same decision, stated where the inference happens.

### Context

sdkgen generates from a **model**, not from a spec. The pipeline is
`OpenAPI → apidef → model (.aontu) → aontu → jostraca → SDK source`, and
sdkgen enters at the model. That boundary has been quietly under
pressure from both ends.

From the apidef end: a spec describes things that are not resources. The
case that forced this was the **access-token exchange** — a
`POST /auth/token` that refreshes a short-lived credential with a long-lived
one. It is a path with a method and a response schema, so every
inference apidef makes says "entity", and sdkgen dutifully generated a
`Token` entity with a `create` operation in all 22 target languages: a
credential exchange dressed as a CRUD resource, in every SDK the fleet
publishes.

Three fixes were available, and the two obvious ones are the wrong ones.

1. **Read the spec in sdkgen.** sdkgen would look for
   `x-voxgig-auth: exchange`, or for the token endpoint's shape, and
   skip it. This puts spec knowledge on both sides of the apidef
   boundary, where it will drift — and sdkgen would then be parsing
   OpenAPI, which is the one job it does not have.
2. **Exclude the operation.** Give sdkgen a list of operations not to
   generate. This is real (`doctor` would need to learn it, per the
   `add`-is-overwrite contract) but it treats the symptom: the exchange
   is not merely *unwanted output*, it is a FACT ABOUT THE API that the
   `secrets` feature needs and currently has to be told by hand, per
   project, in a file that repeats what the spec already said.
3. **Move the fact into the model.** apidef recognises the exchange,
   deactivates the entity, and records what it found on
   `main.kit.info.security.exchange`. sdkgen reads the model, as it
   always has.

### Decision

**sdkgen's only input is the model. It does not read OpenAPI specs,
vendor extensions, or overlay documents, and it has no per-project list
of operations to suppress.**

When sdkgen needs to know something about the API, the answer is a
**model fact** that apidef records, and the request goes to apidef.
Correction of that fact happens in `guide.aontu`, on apidef's side of the
boundary, where the inference was made.

A feature receives spec-derived facts by **declaring** which it wants:

```
spec: { authexchange: 'exchange' }
```

— the same declare-never-infer rule `needs` and `transport` already
follow, and for the same reason: the alternative is `configDefinition`
knowing feature names, which is exactly the coupling the generic feature
loop exists to avoid. The vocabulary of facts is CLOSED (`SPEC_FACTS` in
`ts/src/utility.ts`), so a feature cannot reach arbitrarily into the
model.

**A fact says what something IS, never that it should run.** The
exchange facts carry the endpoint's path, method, and field names; they
do not carry `active`. Resolving a static credential through the
`secrets` feature on an API that also happens to have a token endpoint
is a legitimate configuration, so turning the exchange on stays the
project's deliberate act. This is what keeps the mechanism additive: an
SDK that already used the feature sees its declared defaults replaced by
better ones and no change in behaviour.

### Consequences we accept

- **A new fact costs a round trip through apidef**, including its own
  TS-and-Go parity work. That is slower than reading the spec here, and
  it is the price of one pipeline rather than two.
- **sdkgen cannot fix a misclassification.** If apidef calls something
  an entity and it is not, the SDK carries it until `guide.aontu` says
  otherwise. There is deliberately no override on this side — a second
  correction surface is how the two drift out of agreement.
- **Facts overlay a feature's declared defaults, so a default is a
  GUESS, not a contract.** `secrets` declares `path: 'auth/token'`; a
  spec saying `oauth/token` wins. A project needing something else still
  overrides at runtime through `options.feature`, which beats the
  embedded config either way. A feature author must not treat a
  `config.options` default as a value only they can set.
- **An unknown fact name is ignored, not an error.** A project on an
  older sdkgen whose model carries a fact this version does not know
  keeps generating. The cost is that a typo in `spec:` fails silently —
  the same trade the applicability tags make, and it is guarded the same
  way.

### Enforcement

- `SPEC_FACTS` in `ts/src/utility.ts` is the closed vocabulary, and
  `configDefinition` is the single site that performs the overlay. A
  component reaching into `main.kit.info.security` directly is a
  reversal of this ADR.
- `ts/test/utility.test.ts` pins the overlay in both directions: a
  declaring feature receives the fact over its defaults, a
  non-declaring one is untouched, and `active` is never overlaid.
- `ts/model/sdkgen.aontu` declares `spec: &: string` on a feature. It is
  the authoritative file, shipped directly; `make check-model` validates it.
- **Grep for `x-` and for `def.paths` before adding a branch that reads
  API shape.** Neither belongs in this repository. If sdkgen needs to
  know it, apidef records it.


---

## ADR-002 — A generated SDK carries only what it uses

**Status:** Accepted

**Companion:** [sekreto's provider-plugin design](https://github.com/voxgig/sekreto/blob/main/docs/design/plugin-providers.md)
— the library half of the same decision.

### Context

The `secrets` feature is a thin layer over a vendored
[sekreto](https://github.com/voxgig/sekreto). sekreto shipped thirteen
provider kinds in one file, reachable from a `makeprovider` switch, so
every SDK with the feature on carried all thirteen: AWS SigV4 request
signing, seven HTTP vault clients, and the `node:crypto` and `node:fs`
edges behind them. The elementdemo SDK's chain is `[dotenv, env]`. It
carried a 5,153-byte `Sigv4.ts` it will never execute.

sekreto had already made the *platform module* lazy — `nodemod()` defers
`require('node:fs')` to first use — and that was worth doing: importing
the library is now safe on a runtime that has no `fs`. But laziness is
not absence. A bundler still resolves a `require` it can see, so the
code remained in every build, and sekreto's own comment said so.

The generator is where absence can actually be decided, because the
generator chooses what is written at all.

### Decision

**A generated SDK contains the code paths its configuration reaches, and
no others. Where a feature has optional parts, they are declared as
PLUGINS and trimmed like features.**

A plugin is `main.kit.feature.<f>.plugin.<p>`: a name, an `active` flag,
the runtime it `needs`, and the template `path`s it owns. The generate
step drops an inactive plugin's paths exactly as it drops an inactive
feature's tree — the same rule, one level deeper
(`pluginExcludes`, beside `srcFeatureExcludes`).

**`path` is declared, not conventional.** The obvious design — a plugin
owns `src/feature/<f>/plugin/<p>/` — cannot express this case, and the
reason generalises: **a plugin's files are frequently not free to move.**
sekreto's provider modules are vendored, so the vendoring guard holds
each one against its upstream path, and their relative imports
(`./support`, `../Sigv4`) only resolve at upstream's directory depth.
Relocating them under a convention would break the guard and the imports
at once. A plugin therefore states which paths it owns; the convention
remains the default for a plugin whose files sdkgen owns outright.

### Consequences we accept

- **Leanness is a CONFIGURATION property, so a misconfiguration is a
  missing provider rather than a slower SDK.** A project that names
  `awssecrets` in its chain without activating the `aws` plugin gets a
  registry error at construction. That error is written to say so
  precisely — it distinguishes an unknown kind (a typo) from a known
  kind whose module was not imported (the trim working), because
  collapsing the two is what made the split confusing to use.
- **Plugin granularity is a judgement, and ours is by platform cost.**
  The five secrets plugins group by what they need — `dotenv` (fs),
  `vault` (fs+fetch), `cloud` and `saas` (fetch), `aws` (fetch+crypto) —
  not one per provider kind. Finer granularity buys little once the
  expensive edge is gone, and thirteen entries would obscure the one
  that matters: `aws` is the only plugin that costs `node:crypto`.
- **The vendored tree gained a second level**, so the vendoring guard
  had to learn that a directory is not an unlisted file. It now requires
  a nested vendored directory to be declared in `VENDOR_DIRS` rather
  than walking recursively — a recursive walk that discovers its own
  directories would quietly accept a subtree nobody listed, which is the
  failure that guard exists to prevent.
- **This is TypeScript-only today.** sekreto has ten ports and the split
  has landed in one. The other nine still carry every provider, and the
  five with no voxgig/plugin port (csharp, java, perl, php, rust) cannot
  take the full plugin model at all until it lands there. The file split
  is worth doing in all ten regardless — it delivers the leanness — and
  the plugin model replaces the registry underneath it port by port.

### Enforcement

- `pluginExcludes` in `ts/src/helpers/featureSource.ts` is the single
  implementation, applied beside `srcFeatureExcludes` in each target's
  Main component. `ts/test/helpers.test.ts` pins both polarities and the
  inactive-feature case.
- `ts/model/sdkgen.aontu` declares `plugin: &:`; it is the authoritative
  file, shipped directly.
- sekreto's own `typescript/test/lazyload.test.ts` pins the library-side
  invariant that the core surface reaches no platform-dependent
  provider. If that regresses, this ADR's mechanism still runs and
  trims nothing worth trimming.

---

## ADR-003 — Diagnostics are redacted by default

**Status:** Accepted

### Context

A generated SDK is the code that puts the credential on the wire, and it
was also the code that printed it. The thrown error carried the request
spec, with the `Authorization` header, twice over: as `err.spec` and inside
`err.ctx`, whose serialisation included the spec again. The `log` feature
handed the whole context to the logger at every stage. The fetcher's own
failure message quoted the full URL, query credential included. Every
target routed its error and its explain record through a `clean` utility,
and in every target that utility returned its input unchanged; the
`clean.keys` option it was meant to read was parsed and then ignored.
Meanwhile the vendored sekreto shipped a value-based `redact()` in every
port, and nothing in the pipeline called it.

The generated README told the consumer to `console.error('load failed:',
err)`. That is the right advice, and it printed the key.

### Decision

1. **The SDK registers every secret it handles.** Heuristics cannot know
   what a credential looks like; the SDK does not have to guess, because it
   is the code that received it. `makeOptions` registers every option
   whose record marks it a secret, at whatever path the project's model
   gives it: the credential options of every scheme, whichever set the
   client sends, and the exchange's `refresh`, `client.id` and
   `client.secret`. It registers every `clean.values` entry and the value
   of any option key whose name is sensitive too, all from the raw input
   and before validation; `prepareAuth` registers the Basic wire form it
   composes; the `secrets`
   feature registers every value it resolves and every token it refreshes; the
   `proxy` feature registers the userinfo of its URL. Each value is stored
   with its base64, percent-encoded and JSON-escaped forms, so a plain
   substring replacement catches it however it travels.
2. **A sensitive key name masks whatever it holds**, registered or not:
   `clean.keys` is a list of names, matched by normalised containment, so
   `key` covers `apikey`, `x-api-key` and `idempotency-key`, and `token`
   covers `private-token`, `access_token` and `refresh_token`.
3. **Everything that leaves the pipeline passes through `clean`.** The
   error's message, stack, result and spec; the explain record; the default
   serialisation of the context, the error and the client; and every
   record a feature emits. Inside the pipeline data stays raw: a hook must
   see the real header to add its own beside it. The context stays
   reachable on the error for a debugger and is excluded from every
   serialiser.
4. **Configuration lives in the `clean.*` option records**, once, and
   reaches every target through the generated `Schema` module. `active: false` is
   the one opt-out, for local debugging.

### Consequences

- The plain-data copy is what leaves. `err.result` and `err.spec` are
  masked copies, not the live `Result` and `Spec`, so masking them cannot
  mask the pipeline's own objects.
- A value shorter than `clean.min` is not registered: masking three-letter
  strings would blank ordinary prose. A user payload value quoted in a
  message is masked only when it is under a sensitive key or registered
  through `clean.values`.
- `client.options()` still returns the raw credential. It is the documented
  way to read it, and it is neither a log nor an error.
- `entity.match()` does not. An entity records the query it sent as its
  match, less the parameter `prepareAuth` placed: a caller copying the match
  into another query, a cache key or a fixture must not carry the key with it.
- A feature author has one rule: what you emit, you `clean`.

### Enforcement

- Every generated SDK ships `test/clean.test.<ext>`: canary values in every
  credential slot, every diagnostic feature on with a capturing sink, a
  real operation through every outcome, and every string that leaves
  searched for the canaries and their encoded forms. It proves its own
  sensitivity by switching `clean` off and finding the canary.
- `ts/test/generatedcompile.test.ts` generates header, query and Basic auth
  SDKs per target, runs that suite, and requires its
  `clean: swept N surface(s), 0 leak(s)` line.
- `ts/test/clean.test.ts` runs the shipped `CleanUtility` against a case
  table and pins the harness defaults to the model.
- `ts/test/cleancoverage.test.ts` classifies every target and scans the
  fixed ones for the `clean` call at each egress.


---

## ADR-004 — Generated text states only what the model declares

**Status:** Accepted

### Context

The generated documents are written once per project and read as true. A
sentence that guesses (a target named `go-cli` must be the CLI, every
feature must start off, a link must lead somewhere) is wrong for the project
whose model says otherwise, and nothing in its own output shows it. Most of
the defects the generated-text plan catalogued were guesses of this kind:
a fixed list standing in for the model, or a name matched where a slot
should have been read.

### Decision

Generated text states only what the model declares. Each fact a sentence
depends on is computed once from the model, by a rule in
`ts/model/fact.aontu`, and written into it beside what it describes. Where
the model gives no answer, the fact is unknown, and an unknown answer writes
no sentence: the text says less rather than say something false. A target
whose surface is unknown is named by its title, never as an SDK, a CLI or an
MCP server.

### Consequences

A document can grow shorter when a project declares less, and a new slot is
the remedy for a missing sentence, not a default in a component. A rule that
aontu cannot yet express is computed by the fact pass in code and still
written into the model, so every reader sees one answer.

### Enforcement

The text guard regenerates the documents under every single-switch variation
of the model and reports a sentence that names what a run removed, a link
that resolves nowhere and a sentence its siblings do not reach. `fact` throws
on a model that did not pass through the rules, so a component cannot read an
answer the rules did not give.

---

## ADR-005 — Every SDK target carries test mode and its entities

**Status:** Accepted

### Context

Every generated SDK has a test mode: `test()` and `tester()` build a client
whose transport is the `test` feature's in-memory mock, and the generated
suite runs through it. `target add` installs the feature for every target and
`feature remove test` is refused, so only a hand edit removes it. A project
that did so got an SDK that compiled and then failed at run time, and a red
suite of its own. A target whose entity phase is off fails earlier: its main
module still imports the entity classes the phase writes. Gating each
document on the two states would put a condition in about forty copies of the
documents, for projects that cannot build.

### Decision

An active SDK target always carries the active `test` feature and runs its
entity phase. `generate` refuses a model that breaks either rule, naming the
target and the repair (`voxgig-sdkgen target add <t>` for the feature), and no
document is gated on them: a sentence about test mode or the entity classes is
true by construction.

This is an exception to ADR-002. Every SDK ships test mode, whether or not its
configuration reaches it.

### Consequences

A hand-edited project without the feature fails `generate` instead of
producing an SDK that fails at run time. An SDK target cannot switch its entity
phase off to publish documents alone; a target that generates no entities is
a different product, a consumer, with its own surface.

### Enforcement

`refuseBrokenTargets` in `ts/src/helpers/targetguard.ts` runs in `generate`
after the fact pass. `doctor` reports a target without the feature as an
error, and `package check` a package's SDK target with its entity phase off.
The text guard keeps the feature in every variation it generates.

---

## ADR-006 — File bytes are neither data nor diagnostics, and a string is never a path

**Status:** Proposed

**Companion:** [the file plan](docs/design/file-transfer.md), which works
the subsystem out; its section 5 holds the security rules this entry
rests on.

### Context

A generated SDK moves JSON records, and APIs also move bytes: an episode's
audio, a document's content, an avatar. Before any of that is built, three
facts decide where bytes may go.

1. **A record is plain data.** `data()` clones on the way in and out,
   `toJSON` serialises it, and in `rust`, `c`, `cpp`, `zig` and `ocaml` it
   is a closed value union with no variant for bytes, a handle or a
   stream. A design that put a file, or a live handle to one, inside the
   record would work in fifteen targets and could not exist in five.
2. **What the SDK sent, it also copied into what it threw.** `makeError`
   sets `err.spec` to a cleaned copy of the request, and `clean` copied a
   byte array key by key. A failed upload carried the file into its error,
   and the same copy reached the explain record, the context a hook
   serialises and the log feature's output: the sweep of a generated SDK
   found the bytes on all four. ADR-003 masks secrets in a diagnostic;
   nothing kept a payload out of one.
3. **A string that means a path is a vulnerability class.** PHP's cURL
   binding once read `@/path` in a field value as "upload this file", so
   any untrusted string that reached a form field could send a local file
   away. An SDK that opened a path found in request data would rebuild
   that defect in twenty languages.

### Decision

1. **A file's bytes never enter an entity's record.** They belong to a
   named slot beside the record, reached as `entity.binary(name)`. The
   record may hold a slot's metadata, such as its size, type and tag.
2. **A file's bytes never reach a diagnostic.** In an error, an explain
   record, a log, an audit record or a span, a body of bytes is a
   placeholder that states its kind, and its size and media type where
   they are known. `clean` writes it, by three rules: a value of a byte or
   stream type is described wherever it sits; the request body of a point
   the model marks binary is described whatever carries it; and so is the
   body of a response that is bytes, by the model or by the media type the
   response declares.
3. **A local file is opened only through a source the caller's own code
   constructed.** A string in request data, an option, a model value, an
   environment variable or a response is never opened as a path, and a
   server never chooses a local path.

"Bytes" here means a body the model marks binary. A text body is data: by
the maintainer's ruling it comes back in the record as a string, within
the memory bound.

### Consequences we accept

- **An entity has two accessors where one might have done**, `data()` for
  the record and `binary(name)` for a slot, and a caller holds both.
- **The five closed-union targets take a source as a typed argument**
  beside the data. Elsewhere it travels in the data, in a field the model
  declares binary, and is lifted out before any transform, validation or
  cleaning sees it.
- **There is no shorthand for a path.** A caller writes
  `binary.path(...)`; a bare string is always content.
- **Debugging an upload shows a placeholder**, never the payload. The one
  way to see the payload in a diagnostic is ADR-003's own opt-out,
  `clean.active: false`, which switches all cleaning off. There is no
  switch for this alone.
- **Text is the exception, and it is bounded.** A text body larger than
  the memory bound fails; it is not streamed.

### Enforcement

In part, which is why this entry is still Proposed. It becomes Accepted
when all of these exist.

What exists, for an uploaded body:

- **The content canary**, in the clean sweep every SDK ships: an operation
  that sends a binary body carries a marker in every value type the SDK
  accepts, through success, two HTTP failures and a transport failure,
  and every surface that leaves is searched for the marker as text, as
  byte values, as hex and as base64. The sweep checks that the transport
  received the body whole, that the placeholder stands where the body
  was, and that with `clean` off the marker shows.
- `ts/test/generatedcompile.test.ts` generates each target with such an
  operation, runs that sweep, and requires its
  `clean: content swept N surface(s), 0 leak(s)` line.
- `ts/test/cleanbinary.test.ts` runs the shipped `ts` and `js` `clean`,
  `makeError` and `done` against each of those value types.

What exists, for a response:

- **The response canary**, in the same sweep: an operation is answered
  with bytes under a media type that is not text, at 200, 404 and 500,
  and every surface that leaves is searched for a marker in the response.
  The response body stays on the context in the form the transport read
  it, so before the rule existed the serialised context and the log
  record carried it. With `clean` off the marker must show.
- The lanes above require that sweep's
  `clean: response swept N surface(s), 0 leak(s)` line.

What does not exist yet:

- **A canary for a body an operation hands its caller as a binary slot.**
  No target reads one into a result today. Work item `p2-corpus-feature`
  of the plan.
- **The path guard**: a source scan that finds no file open outside the
  `fs` plugin, and a corpus case that sends a path-shaped string in a
  binary field and receives it back as bytes. Work item
  `p2-plugins-stream-fs`.

---

## ADR-007 — The ts target is the archetype of every target's code structure

**Status:** Proposed

### Context

Every target implements the same SDK: the same operation pipeline, the same
utilities, the same features. The parity rule has always covered what the
targets DO. It never covered how their source is laid out, and so the layouts
drifted. The ts target keeps one utility per file, 43 of them. Twelve targets
hold about forty, kotlin, swift and scala about twenty, and cpp nine: its
pipeline is one header of some 2,500 lines. Names drifted with the files. Inside
`makeOptions`, cpp calls `cleanAddCfg` where ts calls `cleanAdd`, for the
same function.

An integrator who read the cpp and js SDKs side by side reported it as a
defect, and it is one. A person who knows one target cannot find their way in
another. A fix made in ts has to be located again in each port before it can
be made there, which is where "fixed in one language" comes from. And a
project that customises a utility in one target has no guide to the same
utility in the next.

The same report proposed closing the gap from the other side: give the
dynamic targets the generic `Value` container the static ones need. That
would have made every target resemble the one furthest from the reference,
and it showed that "be alike" needs a stated direction.

### Decision

**The ts target is the archetype. The template source of every other target
stays as close to it as the target language allows, in three respects:**

- **Files and folders.** The same directories, and one file where ts has one
  file, named for the same thing.
- **Logic flow.** The same functions with the same names, doing the same
  steps in the same order.
- **Data structures.** The same records with the same fields: the context,
  the spec, the point, the result, a parameter definition.

**The limit is the target language, and only that.** Where a ts construct is
impossible in a language, or would be unnatural in it, the target follows its
language. Casing is the language's own: `make_options.py`, not
`MakeOptionsUtility.py`. A language whose module system makes one file per
function a fight keeps one module, with the reference names inside it. A
language with no dynamic value carries data in the container it has. A
language with records gets a real record where ts has an interface.

A departure from the archetype is therefore a statement about the language,
and it is written down as one, beside the code or in the test that lists it.
A difference nobody can give a language reason for is drift, and is corrected
toward ts.

The direction does not reverse. When a port has the better structure, ts is
changed first and the ports follow it.

### Consequences we accept

- Bringing the targets into line is a large change with no change in
  behaviour: the utility layer of eight targets is split and renamed.
- A project that includes or replaces a utility by its old file or name in an
  affected target must update. An umbrella file keeps the old include working
  where the language has one.
- A target is sometimes less idiomatic than a port written for that language
  alone would be. The decision takes a reader's ability to move between
  targets over each target's local elegance, up to the point where the
  language objects.
- ts becomes harder to restructure, since every port follows it.

### Enforcement

What exists:

- `ts/test/parity.test.ts` states each target's coverage tier, and the shared
  corpus holds the targets to the same behaviour. Neither looks at structure.

What does not exist yet, and is why this entry is Proposed:

- **The utility list as data.** One list of the reference utilities, taken
  from the ts tree, and a test that checks every target's tree against it
  under that target's casing rule. A target not yet aligned is on a pending
  list in the same test, with the language reason for any permanent
  departure, and an entry that stops applying fails.
- **The named records.** A named type for the parameter definition, the
  point, the spec and the operation record in every target, in the form its
  language has for a record.

Both are work packages of `docs/design/payconex-review-plan.md` (WP3 and
WP6). The entry becomes Accepted when the list covers every bundled target
with no pending entry that lacks a reason.

---

## ADR-008 — A target's language is known only to that target

**Status:** Proposed

### Context

A target is a language the generator writes an SDK in. Its source lives in
two trees of its own, the templates in `tm/<target>/` and the components in
`src/cmp/<target>/`, and one definition file. A target from a package ships
the same three things, which is what lets a language be added without a
change here.

The generator's own source did not keep to that. It held a table of type
names with a column for each language, the reserved words of seven of them,
a string escape for twenty, the phrasing of a call in each, per-language
README text, and the form of each package's name. When this entry was
written, 36 files of the generator named a target, 1,231 times, by the count
of the guard below.

Three things followed from it:

- **A language could not be added from a package alone.** A typed model
  reads the type table, so a new language needed a column added here and a
  release of the generator, or it rendered every field as `any`. The dart
  target had moved to a package and its column had stayed behind.
- **One fact had two owners.** The rust target declares Rust's reserved words
  for its own code, and the generator declared them again for the examples.
  Nothing held the two lists together.
- **A target could not differ.** Where a shared component chose its text by
  the target's name, a project's own target, or an alias, got another
  language's text or none.

### Decision

**The generator names no target. Its source holds no table, switch or branch
keyed by a target's name or a language's.** That covers `ts/src`, `ts/model`
and `ts/bin`.

What differs between languages reaches the generator in four ways, and each
belongs to the target:

- **A component the target supplies**, where the target writes text of its
  own.
- **The target's language module**, `src/cmp/<target>/Language_<target>.ts`,
  which exports `LANG`: the type names, the string literal, the reserved
  words, the phrasing of an example, how a package is named and installed,
  the build and test commands, the placeholders its templates take, and its
  rank among the targets a document lists. The target's components pass it
  to the generator's helpers, and a shared component loads it with
  `targetLanguage`.
- **The target's wording module**, `src/cmp/<target>/Wording_<target>.ts`,
  which exports `WORDING`: the text of a README section whose structure is
  the same for every target and whose words are the language's. A shared
  component loads it with `targetWording` and leaves the part out where a
  target supplies none.
- **The target's definition**, `model/target/<target>.aontu`, for what the
  target is: its title, its registry, what it provides. The fact pass reads
  it, since facts are computed from the model alone.

The generator defines the questions, as the `Language` and `Wording` types,
and never an answer. A helper that took a target's name takes its language.
`generate()` loads each target's modules once, before the fact pass, so a
helper that holds only the model reads them too. An order among targets is
each target's own rank, and a list in the project's model where it sets
one; the base model holds no list of targets.

A consumer target writes the language of the target it wraps and carries
that language itself. Two targets that write one language each carry it:
what they shared was the coupling this entry removes.

**`ts/src/legacy/` is the one exception, and it is fenced.** It holds the
tables as they were, and the package's exports that still take a name
resolve it there. It serves a component written before this entry and a
target that supplies no language module. Nothing else in the generator
imports it, no bundled target reaches it, and it does not change: a fix to
a language goes to that language's target. It is deleted in a major
release.

### Consequences we accept

- Targets that write the same language, or nearly, repeat each other: ts
  and js, c and cpp, go and its two consumers.
- A shared component cannot special-case a language. A target that needs
  other text supplies a component.
- Until `legacy` is deleted the package still carries every table, and the
  dart column with them, since a published pack reads it by name.
- Deleting `legacy` breaks a project whose components predate this entry
  and a pack that passes a name. It waits for a major release.

### Enforcement

What exists:

- `ts/test/targetneutral.test.ts` scans the generator's source for a
  target's name, as an identifier, a quoted word, a title or a tool's
  command. Each mention left is pinned in `ts/test/targetneutral-pins.json`
  with its file, its count and a reason: `pending` for one not yet moved,
  `legacy` for the fenced folder, `not a target` for a word that is also a
  target's name. A new mention fails, and so does a pin that matches
  nothing, so the count only falls.
- The same suite fails when a file outside the package entry and the
  language loader imports `legacy`, and when generating the bundled targets
  resolves a name there.

The scan reads names, so knowledge with no name in it passes: a rule for a
constructor's name, a manifest's file name in a recipe, an example fixed to
one target. Each of those found by reading moved with the rest: the
constructor rule and the module slots of the Go targets, the manifest a
release tag requires, the placeholder list, and the examples in the root
Makefile and the guide for agents. A reviewer of a shared component asks
what the scan cannot: whether the line would stand for a language nobody
has written yet.

When the tables moved, the count stood at 11 files and 30 mentions outside
`legacy`, 26 of them a word that is also a target's name, and 15 files and
1,125 mentions inside it.

What does not exist yet, and is why this entry is Proposed:

- **Two pending pins.** `helpers/option.ts` validates an option's default
  with the struct port vendored into one target's templates, since the
  published struct package gives other verdicts; the generator needs a copy
  of its own at the vendored tag. `helpers/surface.ts` holds a closed
  vocabulary of surfaces that includes the word of one packaged target; a
  target should supply the word and noun of a surface the generator does
  not branch on. The entry becomes Accepted when the pins file holds no
  `pending` reason.
- **The packs.** The language pack's targets supply their modules in the
  change that raises its floor to this generator. The infrastructure
  pack's targets pass the name of the language they wrap, and the
  validation pack's supply no module, so they read `legacy` or the neutral
  form of each part. docgen keeps a table of example bindings by language,
  which is the same coupling in another repository.
- **The release automation is npm's.** The publish workflow, the trust
  commands and the npm scripts are keyed by registry, not by target, and a
  target of another registry gets none of them.
