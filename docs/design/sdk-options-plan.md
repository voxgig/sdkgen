# Plan: a standard set of SDK options

Status: **plan, draft for rulings** (2026-12-02, checked again on
2026-12-03). Nothing here is implemented. Checked against sdkgen `main` at
f9b9a422 (4.57.0) and apidef `main` at c9ff187 (8.36.0). Paths are relative
to the sdkgen repository
root unless another repository is named, and `tm/` and `src/cmp/` stand for
`ts/project/.sdk/tm/` and `ts/project/.sdk/src/cmp/`.

The maintainer asked for a plan to put the options of a generated SDK on a
designed footing. Section 2 restates the request as requirements. Section 9
holds the questions this plan needs ruled on before any package starts.

**Identifiers.** RQ names a requirement of the request, F a finding about
what exists, D a decision this plan makes, which can be reversed before its
package starts, Q a question put to the maintainer, which becomes a ruling
when answered, P a work package and S a release stage. An identifier of
another plan is written with that plan's name: PayConex WP2 is a work
package of `docs/design/payconex-review-plan.md`.

## 1. Summary

An SDK's options are declared in five places today and read by a literal
key at every use, in each of the twenty bundled SDK targets. Nothing lets a
project rename one, and the credentials are two strings whose meaning
depends on the API's scheme.

The plan has seven parts.

1. **One record per option, in the model.** `main.kit.option.<id>` holds
   an option's place in the options map, its type in struct's validation
   notation, its default, its description and its flags. The seed of this
   exists and is read by nothing (F1).
2. **An id and a path.** Generated code names an option by its id, which
   never changes. A caller sets it at its path, which a project can change
   in its model. Documents and error messages print the path.
3. **A validation spec in the SDK's own key names.** Generation assembles
   the spec each target already validates against from the records, placed
   by path, and emits a table of ids beside it.
4. **One accessor.** Generated code reads `option(ctx, id)`. The value
   comes from a table resolved when the client is built, by struct's path
   reader over the validated options, so a read is one indexed load.
5. **One way to change options afterwards.** A client method validates a
   change, registers a new credential for redaction, rebuilds the table
   and swaps it in.
6. **Credentials as schemes with slots.** A scheme has a kind from a
   closed list, each kind has fixed credential slots, and each slot is
   bound to an option record. Two keys sent together, alternatives and
   OAuth2 client credentials become cases of one mechanism.
7. **A standard set**, section 8: what exists, kept; what is missing,
   added; what validates and does nothing, retired.

Measured on the ts target (section 3.6): a read through the proposed table
costs 0.9 ns against 2.6 ns for today's direct property read, and
rebuilding the table costs about 12 µs. Each request today makes three or
more deep copies of the options in every target, measured at about 49 µs
each in ts, and the plan removes them. The change is a gain in speed, not
a cost.

The first package (P1) is the generator's core alone. It changes no
generated source for a project that renames nothing, and it is what
PayConex WP2 needs, so that plan's option work can be written on records
from its first line.

## 2. The request, as requirements

- **RQ1.** A standard set of client options, decided on purpose: review
  what exists, name what is missing, and anticipate what will be needed.
- **RQ2.** Credentials are part of it. Some APIs take one API key, some a
  client id and a client token, others something else again.
- **RQ3.** Every option of an SDK is declared in the model.
- **RQ4.** A project can rename an option, or move it elsewhere in the
  options map, in its own model.
- **RQ5.** Generated code still finds it. A reference to an option is a
  read by path through struct's utilities, not a fixed property access.
- **RQ6.** No cost in speed: lookups are cached. An option changed while a
  client lives takes effect.
- **RQ7.** An option's type is written in struct's validation notation,
  such as `` `$STRING` ``, because the model language is not present when
  an SDK runs.

## 3. What exists today

From a read of the base model, every feature model, the generator's option
helpers, apidef's security resolution, and each bundled SDK target's
make-options step, schema module and option reads.

### 3.1 Where an option is declared

| | Place | Holds |
| --- | --- | --- |
| 1 | `main.kit.optspec`, `ts/model/sdkgen.aontu:280` | The client options, as a struct validation spec written by example: a value is both type and default. |
| 2 | A feature's `config.options` and `config.optspec`, `ts/project/.sdk/model/feature/<name>.aontu` | That feature's defaults, and types where a default understates one. |
| 3 | `DOCUMENTED`, `ts/src/helpers/clientOptions.ts:17` | A description for ten client options, in the generator's source. |
| 4 | The generated config's `options`, from `configDefinition` in `ts/src/utility.ts` | Per-SDK defaults: `base`, `server`, `auth`, `headers`, `entity`. |
| 5 | Each target's templates and components | The key of every option, as a string literal at each read. |

- **F1.** `main.kit.option` is declared at `ts/model/sdkgen.aontu:274` as
  `&: { name: key() active: *true | boolean }`, is documented in
  `docs/reference/model.md`, and is read by nothing.
- **F2.** `optionSpec` (`ts/src/helpers/optspec.ts`) assembles the spec a
  target validates against: a copy of `main.kit.optspec`, plus a `feature`
  key built from each of the target's features. Each target emits it as a
  `Schema` module, as a literal in ts, js and csharp and as JSON text
  parsed once elsewhere.
- **F3.** No description, flag or grouping of a client option is in the
  model. A project cannot change the text of place 3, and seven declared
  client options have no row in a generated SDK's options table: `auth`,
  `allow`, `entity`, `utility`, `test`, `maxBuffer` and `clean`.

### 3.2 The client options

| Key | Type and default, as declared | Read after construction |
| --- | --- | --- |
| `apikey`, `secret` | string, `''` | each request, in `prepareAuth` |
| `base`, `prefix`, `suffix` | string | each request |
| `auth.prefix`, `auth.basic`, `auth.name` | string, boolean, string | each request; `auth: null` switches auth off |
| `auth.in` | string, `''` | never (F4) |
| `headers` | map of string | each request |
| `allow.method`, `allow.op` | comma-separated strings | each operation |
| `entity.<name>.active`, `.alias` | open map | never (F4) |
| `extend` | any | at construction |
| `utility` | map | at construction |
| `system.fetch` | any | each request |
| `test.active`, `test.entity` | boolean, open map | `test.active` at construction only (F4) |
| `maxBuffer` | number or absent | each raw or binary read |
| `clean.active`, `.keys`, `.values`, `.mask`, `.hint`, `.min` | boolean and strings | at construction, into the redaction registry |
| `server.<variable>` | map of string | at construction, into `base` |
| `tls.fingerprint`, `tls.ca` | string | each live request |
| `feature.<name>.*` | per feature | once, when the feature initialises |

`__derived__.featureorder` is written into the options by make-options and
is in no declaration.

- **F4.** Three options validate and then do nothing. `auth.in` is fixed at
  generation: `PrepareAuth_<lang>` emits the code of one placement, from
  the auth fact, and no target reads the option. The top-level `entity`
  and `test.entity` are read by no target either: the `test` feature reads
  its own `feature.test.entity`. Before any is retired, P6 confirms that
  no packaged target reads it.

### 3.3 The feature options

Twenty features declare 108 options between them. All features are off
until switched on, so a default SDK has no timeout and no retry.

| Feature | Options |
| --- | --- |
| audit | `actor`, `max`, `now`, `sink` |
| cache | `ttl`, `max`, `methods`, `now` |
| clienttrack | `clientName`, `clientVersion`, `headers`, `idgen`, `sessionId` |
| cost | `currency`, `unit`, `rates`, `header`, `path`, `perUnit`, `budget`, `onBudget`, `actor`, `sink` |
| debug | `max`, `redact`, `now`, `onEntry` |
| idempotency | `header`, `methods`, `ops`, `keygen` |
| log | `level`, `logger` |
| metrics | `now`, `sink` |
| netsim | `latency`, `failTimes`, `failStatus`, `failEvery`, `errorTimes`, `rateLimitTimes`, `retryAfter`, `failRate`, `seed`, `offline`, `sleep` |
| paging | `pageParam`, `limitParam`, `cursorParam`, `startPage`, `next`, `afterVar`, `firstVar`, `limit`, `ops` |
| proxy | `url`, `fromEnv`, `noProxy`, `agent` |
| ratelimit | `rate`, `burst`, `now`, `sleep` |
| rbac | `permissions`, `rules`, `deny` |
| retry | `retries`, `minDelay`, `maxDelay`, `factor`, `statuses`, `jitter`, `sleep` |
| secrets | `providers`, `name`, `cache`, `exchange.{active,grant,path,method,request,response,refresh,clientid,clientsecret,scope,statuses,retries,redirect}` |
| streaming | `chunkDelay`, `chunkSize`, `ops`, `sleep` |
| telemetry | `exporter`, `headers`, `idgen`, `now` |
| test | `entity`, `net` |
| timeout | `ms`, `clearTimer`, `now`, `setTimer` |
| validate | `request`, `response`, `strict`, `mode`, `onInvalid` |

### 3.4 How a target handles options

Every target holds its options as an untyped map: a dictionary in the
dynamic targets, the struct port's `Value` in rust, c, cpp, zig and ocaml.
None has a typed options type.

Make-options does the same steps in every target, as
`tm/ts/src/utility/MakeOptionsUtility.ts` does: copy the caller's map, note
`auth: null`, build the redaction registry, turn a feature list into a map
and remember its order, lay each feature's model defaults under the
caller's, apply `utility`, merge the config's defaults, validate against
`OPTSPEC`, restore `auth: null` and the fetch function, substitute server
variables into `base`, and resolve the feature order.

- **F5.** Eighteen targets already read options through struct's `getprop`
  or `getpath`, with the key as a literal. ts and js mostly read
  properties directly. The ts `PrepareAuth` already names its two keys as
  constants (`OPTION_apikey`, `OPTION_secret`).
- **F6.** The pipeline reads a small closed set: about nineteen paths, at
  20 to 38 read sites per target.
- **F7.** The options accessor of every target makes a deep copy on each
  call, and the pipeline calls it on every request: three times in ts
  (`PrepareHeadersUtility.ts:16`, `FetcherUtility.ts:285`,
  `PrepareAuth_ts.ts:105`), three to five in the others, where reading the
  TLS trust adds one.
- **F8.** A feature receives its options once, when it initialises, as
  the map under `feature.<name>`. Two features also read client options
  as the pipeline does: `secrets` reads the credentials, `auth`, `base`
  and the fetch function, and `paging` reads `base`.

### 3.5 Credentials

apidef publishes one primary scheme in `main.kit.info.security`, as
`{scheme, type, in, name, prefix}`; the other requirement sets the
operations accept under `alternatives`, each a list of schemes sent
together; and a token-exchange endpoint under `exchange` where it finds one
(`ts/src/transform/top.ts:372` in apidef). A project overrides the primary
in `main.kit.config.auth`, and `ts/model/fact.aontu:95` computes the auth
facts.

- **F9.** The client has two credential options whatever the scheme.
  `apikey` is the API key, the bearer token or the Basic user name, and
  `secret` is the Basic password and otherwise unused.
- **F10.** A requirement of two schemes sent together is described in the
  model and sent by no target. An SDK of an API that takes a client id and
  a client token in two headers can only be given them through `headers`.
- **F11.** An OAuth2 scheme is treated as a bearer token the caller
  already holds. Its flows, token URL and scopes do not reach the model.
  The `secrets` feature's exchange has two grants since 4.57.0: a refresh
  token posted as one named JSON field, and the client-credentials grant,
  with the client id and secret sent as HTTP Basic over a form body. The
  grant is chosen by hand, and the endpoint comes from apidef's search for
  a token operation or from the project. The client id and secret are
  options of the feature (`exchange.clientid`, `exchange.clientsecret`) or
  names in its provider chain (`client.id`, `client.secret`), and no
  scheme of the model is tied to them.
- **F12.** An operation's own security requirement feeds the choice of
  the primary scheme and the list of alternatives. Which operation asked
  for which is not kept: the client sends one credential to every
  operation.
- **F13.** `auth` holds a scheme's settings and no credential, and
  `auth: null` is a second meaning of the same key.

### 3.6 Change after construction, and the cost of a read

- **F14.** No SDK code changes an option after construction. The
  `secrets` feature keeps what it resolves in its own state.
- **F15.** The shipped corpus runners do. For a step that carries
  `headers` they write the client's live options map and restore it
  afterwards (`tm/ts/test/feature/Corpus.test.ts:274` and its py, rb, perl
  and js counterparts). It works because the pipeline copies the options
  again on every call.
- **F16.** Seven targets leave the options in a slot a caller can assign:
  py, rb, php, perl, lua, elixir and clojure. In py and rb the assignment
  replaces the client's field and not the root context's, so the two part.

Measured with Node 22.23.5 on the ts target's vendored struct, over an
options map of twenty entities and eight features. The figures are
indicative and are for ts alone.

| Read | Cost per option read |
| --- | --- |
| Direct property, `options.auth.prefix`, as ts reads today | 2.6 ns |
| Struct `getprop` chain, the form eighteen targets use | 66 ns |
| Struct `getpath` with a dotted string | 171 ns |
| Struct `getpath` with a list | 185 ns |
| A plain walk over a pre-split path | 12.6 ns |
| **A table resolved once, read by index through an accessor** | **0.9 ns** |

| Other | Cost |
| --- | --- |
| The deep copy `options()` makes, three times a request | 49 µs each |
| Rebuilding a sixty-option table with struct `getpath` | 12 µs |

Struct's `getpath` is built for injection and costs about seventy times
a property read, so it cannot sit on the request path. It is cheap enough
to run once per option when the options change: a rebuild costs a twelfth
of what one request's copies cost today.

## 4. What is accidental

Beyond F3, F4, F9 to F13:

- **F17.** Lists are comma-separated strings (`allow.method`, `allow.op`,
  `clean.keys`, `clean.values`) and two numbers are strings (`clean.hint`,
  `clean.min`).
- **F18.** Three naming styles: joined lower case (`apikey`), camel case
  (`maxBuffer`, and most feature options), and dotted groups (`allow.op`).
- **F19.** Units are implicit: `timeout.ms` names its unit, `retry.minDelay`
  and `cache.ttl` do not.
- **F20.** Test mode is two options. `feature.test.active` switches the
  mock transport on. The top-level `test.active` only lets a templated
  `base` be built without its variables, which the first does too.
- **F21.** Three seams take code from the caller: `system.fetch`,
  `utility` and `extend`. `utility` cannot be expressed in rust, c, cpp,
  zig or ocaml, whose options are a closed value union with one fixed
  shape of function.
- **F22.** `server` is a map of URL variables, and PayConex D12 adds a
  string form naming a server.
- **F23.** Missing, against section 5: a timeout and a retry count that
  need no feature name, default parameters, a named server, a second
  credential, an environment fallback, an option one call can override,
  and a sanctioned way to change an option.

## 5. Practice elsewhere

Read on 2026-12-02 from each vendor's published SDK source or generator
documentation: Stainless (the OpenAI and Anthropic TypeScript clients),
Speakeasy, Fern, Kiota, OpenAPI Generator, and the hand-written Stripe,
Twilio and AWS v3 clients. Two points could not be confirmed: where Kiota
sets a request timeout, and the option names of Twilio's OAuth support.

| Concern | Who exposes it as a client option | Names seen |
| --- | --- | --- |
| A credential at construction | all eight | `apiKey`, `authToken`, `token`, `accessToken`, `username` and `password`, `credentials` |
| A credential as a function or provider | seven | `apiKey: () => …`, `security: async () => …`, `credentials` provider |
| Credentials with several fields | five | Speakeasy `security: { clientID, clientSecret }`, Fern `clientId` and `clientSecret`, Twilio account SID and auth token, AWS `accessKeyId`, `secretAccessKey`, `sessionToken` |
| Environment fallback for a credential | four | `OPENAI_API_KEY`; Speakeasy `envVarPrefix`; Fern `env` on a scheme |
| Base URL | seven | `baseURL`, `serverURL`, `baseUrl`, `basePath`, `endpoint` |
| Named server, environment or region | five | `server`, `serverIdx`, `environment`, `region`, `edge` |
| Timeout | six | `timeout`, `timeoutMs`, `timeoutInSeconds` |
| Retry count or policy | seven | `maxRetries`, `maxNetworkRetries`, `maxAttempts`, `retryConfig` |
| Custom fetch or HTTP client | all eight | `fetch`, `fetcher`, `httpClient`, `requestHandler` |
| Default headers | three | `defaultHeaders`, `headers` |
| Logger or log level | five | `logLevel`, `logger`, `debugLogger`, `logging` |
| A parameter set once for every call | five | OpenAI `organization` and `project`, Speakeasy globals, Stripe `stripeAccount`, Twilio `accountSid` |
| An option one call can override | four | per request `headers`, `timeout`, `maxRetries`, `signal`, `idempotencyKey`, `apiKey` |
| User agent or application identity | four | `userAgent`, `appInfo`, `userAgentExtensions`, `customUserAgent` |

Three readings matter to this plan.

- A credential is named for its scheme or its role. None of the eight
  reuses one option for different roles, as `apikey` is reused here (F9).
  Speakeasy and Fern name a credential option after the scheme
  the definition declares, and Fern lets the definition's author rename
  it: `x-fern-bearer: { name, env }` is the closest thing found to RQ4,
  and it covers credentials only.
- APIs that need more than one static value are ordinary: Akamai EdgeGrid
  takes `client_token`, `client_secret` and `access_token`; Datadog takes
  an API key and an application key together; Auth0's management client
  takes `clientId` and `clientSecret`; Binance signs with a secret beside
  its key.
- OpenAPI's scheme types are `apiKey`, `http`, `mutualTLS`, `oauth2` and
  `openIdConnect`, with the OAuth flows `implicit`, `password`,
  `clientCredentials` and `authorizationCode`; 3.2 adds
  `deviceAuthorization`. HMAC signing has no type, so a project must be
  able to declare a scheme the definition cannot.

Nothing read lets a project move an arbitrary option. On this evidence
RQ4 goes further than the practice found. Section 15 lists what was read.

## 6. Design

### 6.1 An option is a record

- **D1.** Each option is a record under `main.kit.option`, keyed by its
  **id**: the dotted path the option has in the standard layout, such as
  `apikey`, `auth.prefix` or `feature.retry.retries`. The base model
  declares the record's shape once and the standard set as records.

| Field | Default | Meaning |
| --- | --- | --- |
| `name` | `key()` | The id. Generated code names the option by it. |
| `active` | `true` | `false` takes the option off the SDK's surface: the constructor refuses it and generated code reads its default. |
| `path` | the id | Where a caller sets it: a dotted path in the options map. This is the field a rename changes. |
| `was` | none | Earlier paths still accepted. A value found at one is moved to `path`. |
| `type` | by example from `default` | The valid values, in struct's validation notation. |
| `default` | none | The value when the caller gives none. |
| `required` | `false` | The constructor refuses a client without it. |
| `secret` | `false` | A credential: registered for redaction, and shown in no document's example. |
| `dynamic` | `false` | May be changed after construction (section 6.6). |
| `call` | `false` | May be overridden for one call (section 6.7). |
| `group` | none | Its section of the generated options table. |
| `desc` | none | One line for the generated tables. Replaces `DOCUMENTED`. |
| `target` | none | What differs by target: the targets that carry the option (D11), and a path of a target's own if Q9 rules for one. |

A project renames an option, retires one and adds its own in its model:

```aontu
main: kit: option: {
  apikey: path: 'credentials.key'
  suffix: active: false
  region: { type: '`$STRING`' default: 'eu' desc: 'The region the account is in.' }
}
```

- **D2.** `main.kit.optspec` stops being a declaration and becomes a
  result. The fact pass assembles the validation spec from the records. A
  project that still writes keys under `main.kit.optspec` has each adopted
  as a record whose id is its path, with a warning at generation that
  names the record to write. The adoption lasts one minor release and then
  refuses with the fix.
- **D3.** A feature's options stay in its own model, in `config.options`
  and `config.optspec`, beside its source, so a packaged feature travels
  whole. The fact pass derives a record `feature.<name>.<key>` from each.
  A project moves or retires one by writing that id under
  `main.kit.option`. One mechanism then renames, validates and documents
  both kinds.
- **D4.** A feature may add `config.optdesc`, a description per option,
  where `FeatureDocs` has none to print today. The exact key is settled in
  P1.

### 6.2 Id and path

- **D5.** The id is fixed and is the generator's vocabulary: generated
  code, the shared corpus and a reusable feature name an option by id. The
  path is the SDK's vocabulary: what a caller types, and what the options
  table, an example, a validation error and `options()` show.
- **D6.** The fact pass refuses a model in which two active records share
  a path, a path runs through another record that is not a map, a path
  lies under an open map (`headers`, `server`, a feature that declares
  `strict: false`), or a segment is not a word. The rule lives in one
  function.
- **D7.** A value at a `was` path is moved to `path` before validation.
  Given at both, the one at `path` wins. The first use in a process is
  reported through the SDK's log seam where the `log` feature is on, and
  silently otherwise.

### 6.3 Types

- **D8.** A record's `type` is a struct validation spec, as RQ7 asks and as
  `main.kit.optspec` already is. The notation is what every port's
  `validate` accepts: the type names `` `$STRING` ``, `` `$NUMBER` ``,
  `` `$INTEGER` ``, `` `$DECIMAL` ``, `` `$BOOLEAN` ``, `` `$MAP` ``,
  `` `$LIST` ``, `` `$FUNCTION` ``, `` `$INSTANCE` ``, `` `$NULL` ``,
  `` `$NIL` `` and `` `$ANY` ``, and the forms `` `$CHILD` ``, `` `$NOF` ``,
  `` `$ALL` ``, `` `$EXACT` ``, `` `$LEN` ``, `` `$RANGE` ``, `` `$LIKE` ``,
  `` `$REST` `` and the `` `$OPEN` `` marker.
- **D9.** A record with a `default` and no `type` is typed by example, as
  today. A record with neither is refused.
- **D10.** Generation checks each record: `` `$ONE` `` is refused, as
  `checkedSpec` refuses it now, and the `default` must validate against
  the `type`, run with the struct package the generator already depends
  on. A model mistake then fails at generation and not in every client.
- **D11.** The boundary of rust, c, cpp, zig and ocaml stands: their
  options are a closed value union whose function has one fixed shape, so
  `utility` is not expressible there. A record can name the targets that
  carry it, and the fact pass leaves it out of the others' tables and
  documents.

### 6.4 What generation emits

For each target, in its `Schema` module:

- `OPTSPEC`: the validation spec, each record's type placed at its path.
  For a project that renames nothing it is the spec emitted today.
- `OPTION`: one entry per active record, in id order: the id's constant,
  its slot in the table, its path as the model wrote it, and its flags.

The generated config keeps the per-SDK defaults, keyed by path. Validation
runs on the caller's own map, so its errors name the keys the caller typed.

### 6.5 Reading an option

- **D12.** Generated code reads an option through one utility,
  `option(ctx, id)`, named in ts and carried to every target in its own
  casing. No template or component reads an option any other way.

```ts
// today, in the generated PrepareAuth
const options = client.options()                 // a deep copy, per request
const apikey = getprop(options, OPTION_apikey, NOTFOUND)

// proposed
const apikey = option(ctx, OPTION.apikey)        // one indexed load
```

- **D13.** The accessor reads a **table**: one slot per record, holding
  the option's value. Make-options builds it as its last step, by calling
  struct's `getpath` with each record's path over the validated options
  map. That is RQ5's read by path string, done once per option when the
  options change, and it is RQ6's cache.
- **D14.** The context carries the table, as it carries `options` now.
  `ctx.options` stays the validated map in the SDK's own key names, which
  is what a project's hook expects to see.
- **D15.** The pipeline stops calling the options accessor. `options()`
  remains the public method and still returns a copy.
- **D16.** A feature's initialiser receives its options as a map in the
  shape its own model declares, built from the table. A feature's source
  is then unchanged wherever a project has moved its options, except
  where it reads a client option (F8), and those reads move to the
  accessor.
- **D17.** What make-options derives, and what the pipeline derives again
  on each call, moves into the table under ids of its own: the feature
  order and the parsed allow sets. `__derived__` leaves the options map.

Two alternatives were weighed, and Q2 puts the choice to the maintainer.

| Mechanism | Read cost in ts | What changes per target | After a change |
| --- | --- | --- | --- |
| **Table behind an accessor (D13)** | 0.9 ns | make-options, the accessor, every read site | rebuilt by the update method |
| A walk over a compiled path on each read | 12.6 ns | the same sites | nothing to rebuild; values are never cached |
| Translate to the standard layout at construction and leave every read as it is | 2.6 ns | make-options and `options()` only | re-translated by the update method |

The third is the smallest change by far, since the 400 to 760 read sites
across the targets stay as they are. It is not recommended, because it
leaves two shapes in memory: a project's hook would see `ctx.options` in
names its SDK never documented, and each target keeps literal keys with no
single place to add a per-call override or a guard. The accessor is that
place, and a one-time mechanical edit buys it.

### 6.6 Changing options after construction

- **D18.** A client gains one method for it, with the working name
  `configure`. It takes a partial options map in the SDK's key names,
  merges it over the current one, validates the result, registers each
  new secret for redaction, recomputes what make-options derives, rebuilds
  the table, and swaps map and table together. A change that fails
  validation changes nothing.
- **D19.** Redaction makes the method necessary and not merely tidy. A
  credential written straight into a live map would be sent on the next
  request and masked by nothing, because the registry is filled when
  options are made (ADR-003).
- **D20.** Only a record marked `dynamic` can be changed: the credentials,
  `base`, `prefix`, `suffix`, `server`, `headers`, `params`, `allow.*`,
  `tls.*` and `maxBuffer`. A feature's options, `extend`, `utility`,
  `system`, `clean.*` and `test` are fixed at construction, and
  `configure` refuses them by name. A feature that can re-read its options
  can declare so later.
- **D21.** A call in flight keeps the table it started with. The swap is
  one reference assignment, atomic where a target has threads, and nothing
  is locked on the read path.
- **D22.** Assignment to the options slot (F16) is closed where the
  language can intercept it, with an error that names `configure`, and
  documented as unsupported where it cannot.
- **D23.** A credential given as a function, which seven of the eight
  surveyed SDKs accept, is not proposed for the first releases. The
  `secrets` feature already resolves a credential through a provider
  chain, `configure` covers rotation in every target, and a function in
  the closed-union targets has the struct library's own shape. Q3 asks
  whether to add it.

### 6.7 An option for one call

- **D24.** A record marked `call` may be given in the call's control
  argument, where it applies to that call alone. The accessor looks there
  first for those records and nowhere else changes.
- **D25.** `headers` is the first, because the corpus needs a sanctioned
  replacement for F15. The others that practice suggests (`params`, a
  timeout, a retry count, a credential) are marked when their own package
  lands. Q8 asks how far the first release goes.

### 6.8 Credentials

- **D26.** A scheme has a **kind** from a closed list, and a kind has
  fixed **slots**.

| Kind | Slots | Sent as |
| --- | --- | --- |
| `apikey` | `key` | a header, query parameter or cookie, with an optional prefix |
| `bearer` | `token` | `Authorization: Bearer` |
| `basic` | `user`, `pass` | `Authorization: Basic` over the pair |
| `client` | `id`, `secret`, optional `scope` | exchanged at the token endpoint for a bearer token |
| `refresh` | `token` | exchanged at the token endpoint for a bearer token |
| `hmac` | settled by PayConex WP4's design note | a signature over the final request |
| `mtls` | `cert`, `key` | a client certificate on the transport |
| `custom` | declared by the project | the project's own feature |

- **D27.** A slot is bound to an option record by id. A credential is then
  an ordinary option: typed, renamed, documented, redacted and changed
  like any other, and RQ2 is met by the same mechanism as RQ4.
- **D28.** The default binding keeps today's names where today has them.
  A scheme of kind `apikey`, `bearer` or `basic` that stands alone in its
  requirement binds `apikey`, and `secret` for the Basic password, as now.
  The new kinds have paths of their own: `client.id`, `client.secret`
  and `client.scope`; `refresh`; `tls.cert` and `tls.key`. The first four
  are records the `secrets` feature already declares (D33), and
  `client.id` and `client.secret` are the names its provider chain already
  asks for. A scheme sent
  together with another binds an option named after the scheme, reduced
  to a word as PayConex D13 names servers, and `<scheme>.<slot>` where
  its kind has two slots. An SDK of an API with one key is unchanged. An
  SDK of an API declaring `ClientId` and `ClientToken` together gains
  `clientid` and `clienttoken`, and its project renames them as it likes.
  An OAuth2 scheme with a client-credentials flow offers two sets: a
  token the caller already holds, in `apikey`, or a client id and secret
  to exchange.
- **D29.** The requirement is a list of sets, as OpenAPI writes it: any
  one set satisfies it, and the schemes of a set are sent together. The
  client uses the first set whose every slot has a value.
- **D30.** PayConex D7 and D8 generalise: the constructor refuses a client
  when the API declares security and no set can be satisfied, with the
  exemptions D8 lists. The error names the options of the first set by
  path. PayConex #565 is implemented once, on this rule.
- **D31.** `auth.active`, default `true`, replaces `auth: null`, which
  stays accepted as the same thing. `auth.in` is retired (F4), with a line
  in the release notes.
- **D32.** A project declares a scheme the definition cannot express, or
  rebinds a slot, under `main.kit.config.auth`, where its other auth
  overrides already are.
- **D33.** The `client` and `refresh` kinds are served by the `secrets`
  feature's exchange, which has both grants since 4.57.0 (F11), so no
  grant is written. Their slots bind the feature's own records:
  `feature.secrets.exchange.clientid`, `.clientsecret`, `.scope` and
  `.refresh`. The binding gives those records the paths of D28 and keeps
  each feature path as `was`, and the feature's source needs no change for
  the move (D16). A bound scheme also sets `exchange.grant` and, with D34, the
  token endpoint and scopes, as defaults of the model. An SDK that uses
  the exchange with no scheme bound keeps the feature paths it has. These
  credentials are fixed at construction until the feature can read them
  again (D20). A model whose bound scheme needs the feature while the
  feature is off is reported at generation.
- **D34.** apidef publishes what the kinds need and does not yet: every
  requirement set in declared order, the flow, token URL and scopes of an
  OAuth2 scheme, and `mutualTLS`. TypeScript first, then the Go port, the
  shared fixtures and the downstream goldens, as that repository requires.
- **D35.** A design note precedes P5, as PayConex WP4 has one, and is put
  to the maintainer before any target is written. It settles the model
  keys of a scheme and its binding, the apidef keys of D34, and how
  `clean` treats each slot.

By ruling Q9 of the PayConex review, credentials are not placed under
`auth`. D28 keeps them at the top level, and a project that wants another
layout writes `path`.

### 6.9 Documents, tests and the corpus follow the model

- **D36.** The client options table of each target's REFERENCE derives
  from the records: path, type, default and description, by group. That is
  PayConex #568, and the `DOCUMENTED` table goes.
- **D37.** A component that prints an option's key reads its path through
  one helper. That covers the quick-start examples, the redaction sweep's
  canaries and every error message naming an option.
- **D38.** The shared corpus keeps naming options by id. Each runner
  translates a case's options to its SDK's paths with the generated table
  before it constructs a client, so a project that renames still runs the
  shared cases.
- **D39.** The proof that no read was missed is behavioural. A lane in
  `ts/test/generatedcompile.test.ts` generates each SDK from a model that
  moves every movable option, builds it, and runs its whole suite and the
  corpus. A read that still uses a literal key then fails as a missing
  credential or header. A scan of the templates for the old read forms is
  kept beside it as the cheap first check.
- **D40.** The text guard gains two variations, an option renamed and an
  option retired, so a document that still prints the old key is a
  finding.
- **D41.** A target states that it reads options through the table, as
  `provides: { option: true }`. The fact pass refuses a model that renames
  an option for a target that does not say so, by name. A target from a
  package written before this plan then keeps working until a project
  renames, and fails clearly when one does.

## 7. What stays as it is

- The options map is untyped in every target. A typed options type per
  language is a separate question, with PayConex WP6's typed signatures.
- A feature's options are declared in the feature's model.
- The boundary of the five closed-union targets (D11).
- `options()` returns a copy of what the caller set, with defaults.
- The redaction registry stays beside the options, never in them.
- A default SDK still has every feature off, subject to Q6.

## 8. The standard set

Ids are also the default paths, except where a row gives an existing
record a new path. "Kept" means the id and default path are today's key.

### 8.1 Credentials and scheme settings

| Id | Type | Default | Status |
| --- | --- | --- | --- |
| `apikey` | `` `$STRING` `` | `''` | Kept. The credential of a scheme that has one. |
| `secret` | `` `$STRING` `` | `''` | Kept. The second static part of a scheme that has two. |
| `<scheme>` | `` `$STRING` `` | `''` | New (D28). One per scheme of a set that sends several together. |
| `client.id`, `client.secret`, `client.scope` | `` `$STRING` `` | `''` | New paths, with the `client` kind (D33). The records are the `secrets` feature's `exchange.clientid`, `exchange.clientsecret` and `exchange.scope`, whose own paths stay as `was`. |
| `refresh` | `` `$STRING` `` | `''` | New path, with the `refresh` kind (D33). The record is the feature's `exchange.refresh`, whose own path stays as `was`. |
| `tls.cert`, `tls.key` | `` `$STRING` `` | `''` | New, with the `mtls` kind. |
| `auth.active` | `` `$BOOLEAN` `` | `true` | New (D31). `auth: null` stays accepted. |
| `auth.prefix`, `auth.name` | `` `$STRING` `` | from the definition | Kept. |
| `auth.basic` | `` `$BOOLEAN` `` | from the definition | Kept. |
| `auth.in` | | | Retired (F4). |

### 8.2 Endpoint and request defaults

| Id | Type | Default | Status |
| --- | --- | --- | --- |
| `base` | `` `$STRING` `` | the first server's URL | Kept. |
| `prefix`, `suffix` | `` `$STRING` `` | `''` | Kept. |
| `server` | a map of `` `$STRING` ``, or a `` `$STRING` `` | `{}` | Kept; the string form is PayConex D12. |
| `headers` | a map of `` `$STRING` `` | `{}` | Kept. Also `call`. |
| `params` | a map of `` `$ANY` `` | `{}` | New: PayConex D10. |

### 8.3 Transport

| Id | Type | Default | Status |
| --- | --- | --- | --- |
| `system.fetch` | `` `$ANY` `` | the platform's | Kept. |
| `tls.fingerprint`, `tls.ca` | `` `$STRING` `` | `''` | Kept. |
| `maxBuffer` | `` `$NUMBER` `` or absent | 16 MiB | Kept. |
| `timeout` | `` `$NUMBER` ``, milliseconds | none | New, if Q6 says so: sets `feature.timeout.ms` and switches the feature on. |
| `retries` | `` `$INTEGER` `` | none | New, if Q6 says so: sets `feature.retry.retries` and switches the feature on. |

### 8.4 Policy, redaction, extension and test

| Id | Type | Default | Status |
| --- | --- | --- | --- |
| `allow.method`, `allow.op` | `` `$STRING` ``, or a `` `$LIST` `` of them | as today | Kept; the list form is new (F17). |
| `clean.active` | `` `$BOOLEAN` `` | `true` | Kept. |
| `clean.keys`, `clean.values` | `` `$STRING` ``, or a `` `$LIST` `` | as today | Kept; the list form is new. |
| `clean.mask` | `` `$STRING` `` | `'[redacted]'` | Kept. |
| `clean.hint`, `clean.min` | `` `$STRING` ``, or an `` `$INTEGER` `` | `'0'`, `'4'` | Kept; the number form is new. |
| `feature.<name>.*` | per feature | per feature | Kept, as derived records (D3). |
| `extend` | `` `$ANY` `` | none | Kept. |
| `utility` | `` `$MAP` `` | `{}` | Kept. |
| `test.active` | `` `$BOOLEAN` `` | `false` | Kept. Whether it folds into `feature.test.active` (F20) is settled in P6. |
| `entity`, `test.entity` | | | Retired (F4). |

### 8.5 Considered and not proposed

- **A user agent option.** The default is a model key,
  `main.kit.http.useragent`, and a caller's `headers` replaces it.
- **An API version option.** `docs/design/api-versioning.md` owns it. Its
  option is added as a record when that plan reaches it.
- **A logger and a log level at the top level.** The `log` feature has
  both. Q6 can promote them with the timeout.
- **Renaming the existing keys** to one style (F18). Records make the
  spelling a project's choice, and Q4 asks whether the standard should
  move.
- **Units in names** (F19). A feature option's unit goes in its
  description, which D4 gives it a place for.

## 9. Questions for ruling

Each has a recommendation, given first.

- **Q1. Where is an option declared?** (a) One record per option under
  `main.kit.option`, with the validation spec derived (D1 to D3).
  (b) Keep `main.kit.optspec` as the declaration and add a separate map of
  renames. (b) is a smaller change to the model and leaves descriptions,
  flags and renames in three places.
- **Q2. How does generated code read an option?** (a) An accessor over a
  table resolved at construction (D12, D13). (b) An accessor that walks a
  compiled path on each read, with no table. (c) Translate to the standard
  layout at construction and leave every read as it is. Section 6.5
  compares them.
- **Q3. What does "changed dynamically" have to cover?** (a) A `configure`
  method: validated, redaction-safe, atomic, for the options marked
  `dynamic` (D18 to D22). (b) As (a), and a credential may also be a
  function called for each request, in the targets that can carry one.
  (c) A write into the live options map must take effect by itself.
  (c) rules out the table, and cannot be made safe for a credential (D19).
- **Q4. Do the existing keys keep their names?** (a) Yes: today's keys are
  the standard, the missing ones are added, and a project renames what it
  wants. (b) The standard moves to designed names, with each old key kept
  as `was`, so nothing breaks and every document changes. (c) Designed
  names for new projects only, chosen by a model key.
- **Q5. Which credential kinds does the first credentials release
  carry?** Recommended: several schemes sent together, alternatives, and
  the `client` kind, whose grant 4.57.0 already ships, so that what is
  left is its binding (D33). HMAC is already PayConex R4. Mutual TLS and
  a requirement per operation (F12) can wait for a need.
- **Q6. Does a timeout or a retry count get a top-level option?**
  (a) Yes, `timeout` and `retries`, each setting its feature's option and
  switching the feature on. (b) No: the feature options are the only way.
  (c) As (a), with `proxy` and a logger as well.
- **Q7. Does an SDK read its credentials from the environment?** (a) No:
  the `secrets` feature is the route, and its provider chain already has
  the environment. (b) Yes: where a credential option is absent the
  constructor reads `<PREFIX>_<ID>`, in every target. Four of the eight
  surveyed do. It is a behaviour change for an SDK constructed without
  credentials, and it meets PayConex D7.
- **Q8. How far do per-call options go in the first release?**
  (a) `headers` only, which the corpus needs (D25). (b) `headers`,
  `params`, `timeout` and `retries`. (c) None, and the corpus runners use
  `configure`.
- **Q9. One spelling of a key in every target, or the language's own
  casing?** (a) One spelling everywhere, as today, which keeps the corpus
  and the documents the same across targets. (b) A per-target casing rule,
  so py reads `api_key` and ts `apiKey`. (b) is expressible as a
  per-target `path`, and it multiplies every table and example by the
  number of styles.
- **Q10. Where does this meet PayConex R2?** (a) P1 lands first, and
  PayConex WP2 adds `params`, the named `server`, the refusal and the
  options table as records. (b) PayConex R2 goes ahead on
  `main.kit.optspec` as planned and is converted afterwards.

## 10. Work packages

Each follows the repository's standing rules: ts and js first, then every
target that has the thing changed; a case in the shared corpus where the
behaviour is data; each target built and run on its own toolchain, and a
target whose toolchain is absent named as unverified in the pull request.

### P1. Records and facts (generator core)

- The record's shape in `ts/model/sdkgen.aontu`, and the standard set of
  section 8 as records, with `path`, `default`, `desc` and `active`
  written so a project can override them.
- The fact pass: the resolved records, the checks of D6 and D10, the
  derived feature records, the assembled spec. `optionSpec` reads the
  facts. The adoption of D2.
- `clientOptions` reads the records, and `DOCUMENTED` goes.
- Proof: the `OPTSPEC` of every bundled target, characterised before and
  after, is the same text; `test/generate.test.ts` and the text guard pass
  with no new pin.
- `docs/reference/model.md`, `docs/reference/api.md` and the agent
  guide's row on adding an option.

No template or component of any target changes.

### P2. The boundary, in ts and js

Make-options adopts `was` paths, validates against the path-shaped spec,
checks `required`, and builds the table. `options()` returns the map.
The generated `Schema` gains `OPTION`. Corpus sections `option.rename`,
`option.was` and `option.required`, with the runner's translation of D38.

### P3. The accessor, in ts and js

Every option read in the ts and js templates and components goes through
`option`. The pipeline's three copies per request go. The moved-options
lane of D39 for both targets, the scan beside it, and a benchmark lane
that fails if a read through the accessor costs more than a direct
property read.

### P4. The other eighteen SDK targets

P2 and P3 in go, py, php, rb, lua, csharp, java, kotlin, scala, swift,
rust, c, cpp, zig, perl, clojure, elixir and ocaml, one pull request per
target, each with its moved-options lane and `provides: { option: true }`.
The consumer targets, go-cli, go-mcp and py-data, pass options to the
target they wrap and are checked with it. The defects of section 12 are
fixed in the target's own pull request.

### P5. Credentials

The design note of D35; the apidef change of D34, released first; then
kinds, slots, binding, requirement sets and the refusal, in every target's
`PrepareAuth` and make-options. The `secrets` exchange keeps its source:
its two grants are bound to the `refresh` and `client` kinds through its
option records (D33). Each kind has a corpus case, with a scripted token
endpoint for `client`.

### P6. The additions to the set

`params`, the string form of `server`, the list forms of F17, `timeout`
and `retries` if ruled, `auth.active`, and the retirements of F4. `params`
and `server` are PayConex D10 to D13 and are built once, there or here, by
Q10.

### P7. Documents read the model

The language-neutral components and the text guard: the options table by
group (D36), the path helper (D37), and the two variations with their
pins (D40). A target's own components move to the helper in that target's
change, P3 or P4.

### P8. Change after construction, and per call

`configure` in every target, with the swap of D21 and the closed slots of
D22. Per-call `headers` through the accessor, and the corpus runners
moved off F15. Corpus sections `option.configure` and `option.call`.

### P9. Outside this repository

- create-sdkgen: the corpus sections, and the scaffold's model.
- The language pack and the infrastructure pack: their targets'
  make-options and reads, behind D41.
- station: it constructs clients and names a secret per credential, so it
  reads the generated table.
- The two reference SDKs: regenerated, and the customisation reference
  given a renamed option as its worked example.

## 11. Order and releases

| Stage | Packages | Kind |
| --- | --- | --- |
| S1 | P1 | minor; no generated source changes |
| S2 | P2, P3, P7 | minor; renaming works in ts and js |
| S3 | P4 | minor, one or more; renaming works in every bundled target |
| S4 | P5 | minor, after an apidef release |
| S5 | P6 | minor, with a note for each retirement |
| S6 | P8 | minor |
| S7 | P9 | each repository's own release |

P1 is independent of everything else. P2 and P3 are one change in
practice. P5 needs P1 only and can run beside P4. P6's `params` and
`server` need P1 only.

Where it meets other plans:

- **The PayConex review.** This is the options-customisation design that
  plan's open point waits on. Under Q10(a), S1 lands before PayConex R2,
  and PayConex WP2 is written on records: #564 and #566 add records, #565
  is D30, #568 is D36. PayConex WP4's HMAC is a kind of D26 and binds its
  credentials as D27 says.
- **File handling.** A transfer's options are per call already and are
  untouched.
- **API versioning.** Its version option arrives as a record.
- **Typed signatures, PayConex WP6.** The accessor's return type is the
  option's type where the language can say so, which is decided there.

## 12. Found on the way

To be confirmed and filed, and fixed in P4 unless noted.

- java rethrows an invalid option as `IllegalArgumentException`
  (`tm/java/utility/MakeOptions.java`), where the other targets raise the
  SDK's own error. Its comment gives the reason, so this may be a ruling.
- swift ends the process with `fatalError` on an invalid option or a
  missing server variable, since its initialiser cannot throw
  (`tm/swift/Sources/ProjectNameSDK/utility/MakeOptions.swift:136`).
- swift's schema falls back to an empty spec when its JSON fails to parse
  (`src/cmp/swift/Schema_swift.ts`), so validation would pass anything.
- lua has no `auth: null`: a nil in a table is an absent key. D31's
  `auth.active` gives it one.
- py and rb: F16's divergence. D22 closes it.
- clojure copies the options on every operation in `op-allowed?`.
- ocaml parses a dotted path on every `getpath_s` call.
- F4's three options, in every target.

## 13. Risks

- **Twenty targets.** P4 is mechanical and wide. The moved-options lane is
  what makes a missed read fail here and not in a consumer's SDK.
- **The struct ports differ on null.** The table is built with each port's
  own `getpath`, and `ts/test/structnull.test.ts` characterises how the
  ports differ on a null. The corpus sections pin the table's behaviour
  for an absent, a null and an empty option in each target with a runner.
- **Two names for one thing.** An id that differs from its path is a
  source of confusion. Documents print paths only; ids appear in generated
  code and the corpus.
- **A project's own templates.** A project that keeps edited copies of a
  target's templates keeps its literal reads. They work until that project
  renames an option, and the migration notes say so.
- **The fleet.** A generated runner skips a corpus section its project
  does not have yet, as the standing rule requires.

## 14. Open points

- The ten questions of section 9.
- The design note of D35, after Q5.
- No implementation starts until this plan is reviewed.

## 15. Sources for section 5

Each was read on 2026-12-02 at the raw address of the file in its
publisher's repository, or on the vendor's documentation site.

- **Stainless.** `src/client.ts` and `README.md` of `openai/openai-node`
  and of `anthropics/anthropic-sdk-typescript`;
  `src/internal/request-options.ts` of the first; the TypeScript SDK page
  of platform.claude.com.
- **Speakeasy.** `speakeasy-api/developer-docs`:
  `docs/sdks/customize/authentication/{configuration,simple-schemes,security-callbacks,oauth}.mdx`,
  `globals.mdx`, `servers.mdx`, `runtime/{retries,timeouts}.mdx` and
  `code/sdk-hooks.mdx` under the same folder; the README of
  `formancehq/formance-sdk-typescript`; the README and
  `src/lib/config.ts` of `mistralai/client-ts`.
- **Fern.** `fern-api/docs`: `fern/products/api-def/openapi/auth.mdx` and
  its `extensions/{server-names,global-headers,api-version}.mdx`;
  `fern/products/sdks/deep-dives/{server-url-templating,generated-sdk,retries-with-backoff}.mdx`;
  `fern/products/sdks/generators/typescript/dynamic-authentication.mdx`;
  `src/BaseClient.ts` and the README of `intercom/intercom-node`;
  `src/auth/OAuthAuthProvider.ts` of `PipedreamHQ/pipedream-sdk-typescript`.
- **Kiota.** `MicrosoftDocs/openapi-docs`: `OpenAPI/kiota/authentication.md`
  and `middleware.md`; `microsoft/kiota-typescript`:
  `packages/abstractions/src/requestAdapter.ts`,
  `packages/abstractions/src/authentication/apiKeyAuthenticationProvider.ts`
  and the retry and redirect handler options under
  `packages/http/fetch/src/middlewares/options/`.
- **OpenAPI Generator.** `OpenAPITools/openapi-generator`:
  `modules/openapi-generator/src/main/resources/typescript-axios/configuration.mustache`
  and `typescript-fetch/runtime.mustache`.
- **Stripe.** The README and `src/lib.ts` of `stripe/stripe-node`.
- **Twilio.** The README and `src/base/BaseTwilio.ts` of
  `twilio/twilio-node`.
- **AWS.** `aws/aws-sdk-js-v3`: `supplemental-docs/CLIENTS.md` and the
  user-agent middleware's `configurations.ts`.
- **APIs with more than one credential.** The READMEs of
  `akamai/AkamaiOPEN-edgegrid-node`, `DataDog/datadog-api-client-typescript`
  and `auth0/node-auth0`; `rest-api.md` of `binance/binance-spot-api-docs`.
- **OpenAPI.** `versions/3.1.2.md` and `versions/3.2.0.md` of
  `OAI/OpenAPI-Specification`.
