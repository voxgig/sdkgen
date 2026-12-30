# Plan: a standard set of SDK options

Status: **plan, approved by the maintainer** (drafted 2026-12-02, ruled
and revised 2026-12-03 and 2026-12-04, approved 2026-12-04, amended
2026-12-08 by R28, which makes #579's credential refusal opt-in,
2026-12-09 by R29 to R38, the rulings on the design note of D33, and by
the points P1 settled as it was built, and 2026-12-10 by R39 and R40, on
apidef's next major as it was built, and by the point P2 settled as it was
built, and 2026-12-17 by R41 and R42, on the canonical release, and
2026-12-22 by R43 and R44, on two points left open as it was built, and
2026-12-23 by R45 to R47, on station, and by R48 and R49, on the
release). The
packages are built in the
order of section 11, starting with P1. Checked
against sdkgen `main` at 3b14ad14 (4.60.0) and apidef `main` at 3edaf0d
(8.38.0), and read beside sdkgen pull request #579 at 0ddd61b3, which is
the PayConex review's second release and changes the options, and beside the
HMAC work that follows it, in review as #596 and read at 191db509
(section 3.7). #579 merged as built on 2026-12-04, and sdkgen `main` was
read again at ef62c08d: F29 and F30 record what reached it beside #579.
The binary feature, in review as #557 and #606 and read at 2dd371f0, is
F31, which this plan missed until after it merged. The credentials parts
(F12, D23 to D33, P6, P7 and section 11) were read again on 2026-12-09,
with the design note of D33, against sdkgen `main` at 1c034f7f (4.65.0),
where #596 merged on 2026-12-04, and apidef `main` at 519deadf (8.40.0).
Paths are relative to the sdkgen repository root unless another repository
is named, and `tm/` and `src/cmp/` stand for `ts/project/.sdk/tm/` and
`ts/project/.sdk/src/cmp/`.

The maintainer asked for a plan to put the options of a generated SDK on a
designed footing. Section 2 restates the request as requirements. Section 9
records the forty-seven rulings given on it: one replaces another, R24
approves the plan, R25 to R27 settle the binary feature's names, R28
makes the refusal of a client without its credential opt-in per project,
R29 to R38 answer the questions of the design note of D33, and R39 and
R40 settle the order of apidef's requirement sets and the release of its
next major, R41 and R42 clear the canonical release and resolve the
differences between targets it removes toward ts, and R43 and R44 settle
a credential option an SDK does not read and the name of each target's
options accessor, and R45 to R47 settle station's rework for the SDKs
that read their options once. Sections
6 to 11 are written to them, and where a ruling from R28 on changed one
of them after approval the amendment is dated in place, as are the
points a package settled as it was built. The draft the
first thirteen were given on is commit 06453bf7 of this file; decisions
and packages are renumbered here.

**Identifiers.** RQ names a requirement of the request, F a finding about
what exists, R a ruling of the maintainer, D a decision this plan makes
under the rulings, which a later ruling can still reverse, P a work
package and S a release stage. An identifier of another plan is written
with that plan's name: PayConex WP2 is a work package of
`docs/design/payconex-review-plan.md`, and the D33 note's C2.7 a decision
of `docs/design/credentials-note.md`, the design note of D33.

## 1. Summary

An SDK's options are declared in five places today and read by a literal
key at every use, in each of the twenty bundled SDK targets. Nothing lets a
project rename one, the keys follow three styles, and the credentials are
two strings whose meaning depends on the API's scheme.

By the rulings of section 9 the plan has six parts.

1. **A canonical set.** Section 8 defines the options of an SDK in general:
   ten rules, nine concerns, and a name and a type for every client option
   and every feature option. A key is one lowercase word and structure
   carries the rest. The set replaces today's names in one breaking
   release.
2. **One record per option, in the model.** `main.kit.option.<id>` holds an
   option's place in the options map, its type in struct's validation
   notation, its default, its description and its flags. The id is the
   canonical name. The seed of this exists and is read by nothing (F1).
3. **An id and a path.** Generated code names an option by its id. A caller
   sets it at its path, which is the id unless a project's model moves it.
   Documents and error messages print the path.
4. **A validation spec in the SDK's own key names.** Generation assembles
   the spec each target already validates against from the records, placed
   by path, and emits a table of ids beside it.
5. **One accessor.** Generated code reads `option(ctx, id)`. The value
   comes from a table resolved once, when the client is built, by struct's
   path reader over the validated options, so a read is one indexed load.
   Options do not change afterwards.
6. **Credentials by role.** A scheme has a kind, a kind has slots, and each
   slot is an option named for its role: `apikey`, `token`, `username` and
   `password`, `client.id` and `client.secret`. Keys an API sends together
   are named after its schemes.

Measured on the ts target (section 3.6): a read through the proposed table
costs 0.9 ns against 2.6 ns for today's direct property read, and building
the table costs about 12 µs, once. Each request today makes three or more
deep copies of the options in every target, measured at about 49 µs each
in ts, and the plan removes them. The change is a gain in speed, not a
cost.

The first package (P1) is the generator's core alone and changes no
generated source. The PayConex review's second release, #579, built on
today's declarations, merged first, on 2026-12-04, and P1 takes its
options over as records (R14, section 11). The canonical names arrive in
one breaking release, 5.0.0 (R15).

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

Ruling R3 narrowed RQ6. No current SDK supports a change to an option
after construction (F14), so none is added, and its second sentence is met
by saying what is not supported (D19, D20).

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
| `test.active`, `test.entity` | boolean, open map | `test.active` at construction only (F20); `test.entity` never (F4) |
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

Twenty features declare 109 options between them, `exchange.url` of the
`secrets` feature having arrived in 4.59.0. All features are off until
switched on, so a default SDK has no timeout and no retry.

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
| secrets | `providers`, `name`, `cache`, `exchange.{active,grant,path,url,method,request,response,refresh,clientid,clientsecret,scope,statuses,retries,redirect}` |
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

Since 4.60.0 the validation prunes the spec first. It drops the optional
entries the caller's options leave out, at the top level and in the
feature map, and keeps one pruned copy per set of left-out names
(`givenOptspec` in ts, which every target follows). That change measured
a client built with no options at 0.65 ms in ts, down from 9.7 ms.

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
together; and under `exchange`, how a client refreshes an access token
(`resolveSecurity` and `declaredExchange` in apidef's
`ts/src/transform/top.ts`). Since apidef 8.37.0 a project's guide can
declare a scheme the definition omits, an `hmac` scheme among them, and can
name each server and the scheme it uses by default. A project overrides the
primary in `main.kit.config.auth`, and `ts/model/fact.aontu:95` computes
the auth facts.

- **F9.** The client has two credential options whatever the scheme.
  `apikey` is the API key, the bearer token or the Basic user name, and
  `secret` is the Basic password and otherwise unused.
- **F10.** A requirement of two schemes sent together is described in the
  model and sent by no target. An SDK of an API that takes a client id and
  a client token in two headers can only be given them through `headers`.
- **F11.** An OAuth2 scheme is treated as a bearer token the caller
  already holds. Since apidef 8.37.0 a client-credentials flow that the
  primary scheme declares reaches the model as the `exchange`: its grant,
  its token endpoint and its scopes. The other flows do not. The `secrets`
  feature's exchange has two grants since 4.57.0: a refresh token posted
  as one named JSON field, and the client-credentials grant, with the
  client id and secret sent as HTTP Basic over a form body. The feature
  takes the model's exchange as its defaults, and the project switches it
  on. The client id and secret are options of the feature
  (`exchange.clientid`, `exchange.clientsecret`) or names in its provider
  chain (`client.id`, `client.secret`), under names no scheme decides.
- **F12.** An operation's own security requirement feeds the choice of
  the primary scheme and the list of alternatives. Which operation asked
  for which is not kept: the client sends one credential to every
  operation. Nor is it kept whether an operation needs a credential at
  all. An empty requirement (`{}`) among its alternatives, or none, leaves
  it open, and `main.kit.info.auth` and `main.kit.info.security` say only
  that a scheme is declared (R28).
  *Amended 2026-12-09.* apidef keeps the second since 8.39.0: `cr` on
  each point says what the definition says of the operation's credential
  (`required`, `optional`, `none` or `unspecified`),
  `main.kit.info.credential` counts them, and sdkgen reads `cr` as the
  point's `credential` (`pointCredential`, `ts/src/helpers/quickstart.ts`).
  Which operation asked for which scheme is still not kept.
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
| Building a sixty-option table with struct `getpath` | 12 µs |

Struct's `getpath` is built for injection and costs about seventy times
a property read, so it cannot sit on the request path. It is cheap enough
to run once per option when the client is built: the whole table costs a
twelfth of what one request's copies cost today, and under two percent of
a construction since 4.60.0.

### 3.7 Built beside this plan

The PayConex review's second release was built while this plan's questions
were open. It is sdkgen pull request #579, which works on today's
declarations and merged as built at 0ddd61b3 on 2026-12-04, carried to
`main` by #595, the PayConex review's fix round. These facts amend
sections 3.1 to 3.6, which describe `main` at 3b14ad14.

- **F24.** `main.kit.optdoc` is a new block of the base model: a
  description and a `credential` flag for each client option, keyed by
  dotted path. Each target's REFERENCE gains a client options table
  derived from the assembled spec, the config's defaults and that block
  (`ts/src/helpers/optiondoc.ts`). That answers F3 for the client options.
  `DOCUMENTED` stays beside it and gains a row.
- **F25.** Two options change in `main.kit.optspec`. `params` is new: a
  map of strings or numbers. `server` takes a string as well as its map of
  variables, and the string names a declared server
  (`main.kit.fact.servers`).
- **F26.** The constructor refuses a client that lacks the static
  credential its API's scheme needs. One fact says which,
  `main.kit.fact.auth.credential`: `apikey`, or `apikey` and `secret`.
  `auth: null`, test mode in either spelling and an active `secrets`
  feature are exempt.
  *Amended 2026-12-08 (R28).* From 4.63.0 this holds only where the
  project sets `main.kit.config.auth.required: true` in its model, and a
  fact, `main.kit.fact.auth.required`, says that it did. Without it,
  `main.kit.fact.auth.credential` and each scheme's `fact.credential` are
  empty and the constructor refuses no client for a missing credential.
  The error, `auth_required`, and the three exemptions are unchanged for a
  project that sets it. In 4.61.0 and 4.62.0 the refusal was the default
  for every SDK whose API declares a static scheme, and section 12 records
  what that stopped.
- **F27.** The `debug` feature gains a `trace` option, which makes 110
  feature options.
- **F28.** The pull request also carries the design note for HMAC signing,
  `docs/design/payconex-hmac.md`, with four rulings of 2026-12-03 for that
  plan's fourth release. Signing is a feature, `hmac`. The scheme is
  declared in the project's apidef guide. A client option `auth.scheme`
  chooses between the schemes an API declares, with a default for each
  named server. Two plain-data options, `system.now` and `system.nonce`,
  fix the time and the nonce in test mode. Its credentials are today's
  pair: `apikey` is the key's id and `secret` the signing secret.
  That work has gone on since and is in review as #596, opened on
  2026-12-04 and read at 191db509, which holds d2b05f12. It carries the
  feature to every bundled target, and the feature's one option is
  `active`. A fifth ruling refuses a `sha512` scheme at construction, with
  `hmac_digest`, in the six targets whose vendored crypto has only
  SHA-256: rust, c, cpp, swift, ocaml and lua. And `auth.scheme` takes the
  name a scheme is declared under, or a kind that only one scheme has. A
  scheme's kind is a fact computed there, and it is `basic`, `key` or
  `hmac`, in every target.
  *Amended 2026-12-09.* #596 merged on 2026-12-04, and `main` at
  1c034f7f carries all of this. It also refuses a chosen scheme that does
  not sign and is placed elsewhere than the primary (`scheme_placement`),
  and, outside test mode, a scheme that signs while the `hmac` feature is
  off (`hmac_inactive`), whether or not the project requires a credential
  (section 12).
- **F29.** #595, the fix round that carried #579 to `main`, also carried
  the answer to issue #587. In every bundled target the constructor
  refuses a feature switched on with `feature.<name>.active` that the SDK
  does not generate and no `extend` instance carries, with
  `feature_unknown` and the features it does generate
  (`tm/ts/src/utility/MakeOptionsUtility.ts`). It reads `feature` and
  `extend`, whose keys the canonical set keeps (section 8.3), so P6 moves
  nothing in it, and like every other read of an option it goes through
  the accessor in P3 and P4.
- **F30.** #595 also gives the `auth` block a row of its own in F24's
  table. A block is a row only where `main.kit.optdoc` names it, and it
  now names `auth`, listed where the API takes an API key
  (`main.kit.fact.optdoc.auth.listed`). P1, whose proof is the same table
  before and after, therefore carries a description for a block as well
  as for each option in it.

The binary feature is a third track. It was in review before this plan
was drafted, and the plan did not cover it until after it merged.

- **F31.** The `binary` feature, files in the entity model, has been in
  review since 2026-12-01 as #557, and again on the new `main` as #606,
  read at 2dd371f0. It carries the feature to every bundled target, on
  today's declarations, with thirteen options: `active`; `read` and
  `write`, which refuse every download or upload of bytes when false;
  `maxBytes`, the cap on a download whose length the server does not
  declare; `requireDigest`, which refuses a download that offers no
  SHA-256 or SHA-512 digest; `identity`, which asks for the bytes as
  stored and refuses a compressed answer; `hosts`, the hosts a transfer
  may reach by a redirect to another origin; `connect` and `idle`, two
  limits in milliseconds that replace a deadline on the whole exchange;
  `attempts`, the attempts of one resumed `save()`, the first included;
  `restart`, which restarts a file that changed between attempts from
  zero; and, for an upload session, `session.chunk`, the bytes of one
  append, and `session.attempts`, the appends that may fail in a row.
  Two of the names break rule 1 of section 8.1, and R25 and R26 rename
  them. A transfer's own settings, its range, condition, progress and
  cancellation, are arguments of the call and not options.

## 4. What is accidental

Beyond F3, F4, F9 to F13:

- **F17.** Lists are comma-separated strings (`allow.method`, `allow.op`,
  `clean.keys`, `clean.values`) and two numbers are strings (`clean.hint`,
  `clean.min`).
- **F18.** Three naming styles: joined lower case (`apikey`), camel case
  (`maxBuffer`, and 28 of the 109 feature options), and dotted groups
  (`allow.op`).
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
  string form naming a server, built in #579 (F25).
- **F23.** Missing, against section 5: a timeout and a retry count that
  need no feature name, default parameters, a named server, a second
  credential, an environment fallback, an option one call can override,
  and a sanctioned way to change an option. Section 8.5 says which of
  these the rulings left out.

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

Each decision names the ruling it follows, where one decided it.

### 6.1 An option is a record

- **D1.** Each option is a record under `main.kit.option`, keyed by its
  **id** (R1). The base model declares the record's shape once and the
  canonical set of section 8 as records.

| Field | Default | Meaning |
| --- | --- | --- |
| `name` | `key()` | The id: the option's canonical name (D5). Generated code names the option by it. |
| `active` | `true` | `false` takes the option off the SDK's surface: the constructor refuses it and generated code reads its default. |
| `path` | the id | Where a caller sets it: a dotted path in the options map. This is the field a project's rename changes. |
| `was` | none | Earlier paths. A caller who sets one is refused, with an error naming `path` (D8). |
| `type` | by example from `default` | The valid values, in struct's validation notation. |
| `default` | none | The value when the caller gives none. |
| `required` | `false` | The constructor refuses a client without it. |
| `secret` | `false` | A credential: registered for redaction, and shown in no document's example. |
| `group` | none | The concern it belongs to (section 8.2), which orders the generated options table. |
| `desc` | none | One line for the generated tables. Replaces `DOCUMENTED`. |
| `target` | none | The targets that carry the option, where not all do (D12). |

A project renames an option, retires one and adds its own in its model:

```aontu
main: kit: option: {
  apikey: path: 'credentials.key'
  'path.suffix': active: false
  region: {
    type: '`$STRING`'
    default: 'eu'
    desc: 'The region the account is in.'
  }
}
```

- **D2.** `main.kit.optspec` stops being a declaration and becomes a
  result. The fact pass assembles the validation spec from the records. A
  project that still writes keys under `main.kit.optspec` has each adopted
  as a record whose id is its path, with a warning at generation that
  names the record to write. The adoption lasts until the canonical
  release, which refuses with the fix. *Amended 2026-12-09 from P1:* it
  said one minor release, but by R15 no minor refuses a model the release
  before it generated. `main.kit.optdoc`, where #579 has merged it (F24),
  is folded into the records the same way: its `desc` is the record's, and
  its `credential` flag is `secret`.
- **D3.** A feature's options stay in its own model, in `config.options`
  and `config.optspec`, beside its source, so a packaged feature travels
  whole. The fact pass derives a record from each, whose id is
  `feature.<name>.` followed by the option's canonical name. A project
  moves or retires one by writing that id under `main.kit.option`. One
  mechanism then renames, validates and documents both kinds.
- **D4.** A feature's option has two names: the canonical name a caller
  types, and the key the feature's source reads (R6). Where they differ
  the feature's model says so, in an `option` block beside its `config`
  (`main.kit.feature.<name>.option`) that also holds
  the option's description, for which `FeatureDocs` has no source today.
  The feature's source keeps its keys: its initialiser receives its
  options in the shape its own model declares (D17). The canonical names
  are then a change to twenty models and no feature's code. An option of a
  feature can instead name a client option, and then it has no record of
  its own: the `secrets` feature's four credentials do (D31). The exact
  keys of the block are settled in P1.

```aontu
main: kit: feature: retry: config: {
  options: { retries: 2, minDelay: 50, maxDelay: 2000, factor: 2 }
  option: {
    retries: { name: 'count' desc: 'Attempts after the first.' }
    minDelay: { name: 'delay.min' desc: 'The first wait, in milliseconds.' }
    maxDelay: { name: 'delay.max' desc: 'The longest wait, in milliseconds.' }
  }
}
```

### 6.2 Id and path

- **D5.** The id is the option's canonical name, and it is fixed:
  generated code, the shared corpus and a reusable feature name an option
  by id. The path is the SDK's vocabulary: what a caller types, and what
  the options table, an example, a validation error and `options()` show.
  The path is the id unless a project's model says otherwise (RQ4).
- **D6.** The fact pass refuses a model in which two active records share
  a path, a path runs through another record that is not a map, a path
  lies under an open map (`headers`, `server.variable`, a feature that
  declares `strict: false`), or a segment is not a word. The rule lives in
  one function.
- **D7.** The canonical names arrive in every target at once. Until every
  bundled target reads through the table (P4), the base model gives each
  record whose canonical name is new the path of today's key, and each
  feature's options keep their keys as paths, so no generated SDK changes.
  An option whose type the set changes keeps today's type until then, and
  an option the set retires stays. The canonical release (P6) deletes
  those paths in one change to the models and lists each old key under
  `was`. An option that is new, and whose path collides with nothing, is
  canonical from the day it is added, as `params` is.
- **D8.** A caller who sets an earlier path is refused at construction,
  before validation, with an error that names the option's path (R7).
  Nothing is moved, and no old key is accepted for a transition. A retired
  option is refused the same way, with the reason from its record. The
  check reads a generated list, and it is also how a project that renames
  an option tells its own callers.

### 6.3 Types

- **D9.** A record's `type` is a struct validation spec, as RQ7 asks and as
  `main.kit.optspec` already is. The notation is what every port's
  `validate` accepts: the type names `` `$STRING` ``, `` `$NUMBER` ``,
  `` `$INTEGER` ``, `` `$DECIMAL` ``, `` `$BOOLEAN` ``, `` `$MAP` ``,
  `` `$LIST` ``, `` `$FUNCTION` ``, `` `$INSTANCE` ``, `` `$NULL` ``,
  `` `$NIL` `` and `` `$ANY` ``, and the forms `` `$CHILD` ``, `` `$NOF` ``,
  `` `$ALL` ``, `` `$EXACT` ``, `` `$LEN` ``, `` `$RANGE` ``, `` `$LIKE` ``,
  `` `$REST` `` and the `` `$OPEN` `` marker.
- **D10.** A record with a `default` and no `type` is typed by example, as
  today. A record with neither is refused. *Amended 2026-12-09 from P1's
  review:* 4.65.0 documented `main.kit.option.<name>` with a name and
  `active` alone and read nothing there, so until P6 such a record names
  no option and warns (`option-deferred`).
- **D11.** Generation checks each record: `` `$ONE` `` is refused, as
  `checkedSpec` refuses it now, and the `default` must validate against
  the `type`, run with the struct package the generator already depends
  on. A model mistake then fails at generation and not in every client.
  *Amended 2026-12-09 from P1's review:* until every target's config
  carries a client option's default (section 6.4), a client option's
  record has a `type` or a `default`, and generation refuses both. The
  check of the default against the type holds for an option of a
  feature, whose source starts from its own `config.options`.
- **D12.** The boundary of rust, c, cpp, zig and ocaml stands: their
  options are a closed value union whose function has one fixed shape, so
  `utility` is not expressible there. A record can name the targets that
  carry it, and the fact pass leaves it out of the others' tables and
  documents.

### 6.4 What generation emits

For each target, in its `Schema` module:

- `OPTSPEC`: the validation spec, each record's type placed at its path.
  Until the canonical release it is the spec emitted today.
- `OPTION`: one entry per active record, in id order: the id's constant,
  its slot in the table, its path, its earlier paths and its flags.

The generated config keeps the per-SDK defaults, keyed by path. Validation
runs on the caller's own map, so its errors name the keys the caller typed.

### 6.5 Reading an option

- **D13.** Generated code reads an option through one utility,
  `option(ctx, id)`, named in ts and carried to every target in its own
  casing (R2). No template or component reads an option any other way.

```ts
// today, in the generated PrepareAuth
const options = client.options()                 // a deep copy, per request
const apikey = getprop(options, OPTION_apikey, NOTFOUND)

// proposed
const apikey = option(ctx, OPTION.apikey)        // one indexed load
```

- **D14.** The accessor reads a **table**: one slot per record, holding
  the option's value. Make-options builds it as its last step, by calling
  struct's `getpath` with each record's path over the validated options
  map. That is RQ5's read by path string, done once per option, and it is
  RQ6's cache.
- **D15.** The context carries the table, as it carries `options` now.
  `ctx.options` stays the validated map in the SDK's own key names, which
  is what a project's hook expects to see.
- **D16.** The pipeline stops calling the options accessor. `options()`
  remains the public method and still returns a copy.
- **D17.** A feature's initialiser receives its options as a map in the
  shape its own model declares, built from the table. A feature's source
  is then unchanged wherever its options sit and whatever they are called
  (D4), except where it reads a client option (F8), and those reads move
  to the accessor.
- **D18.** What make-options derives, and what the pipeline derives again
  on each call, moves into the table under ids of its own: the feature
  order and the parsed allow sets. `__derived__` leaves the options map.

Two other mechanisms were weighed, and the maintainer chose the table.

| Mechanism | Read cost in ts | What changes per target |
| --- | --- | --- |
| **Table behind an accessor (D14)** | 0.9 ns | make-options, the accessor, every read site |
| A walk over a compiled path on each read | 12.6 ns | the same sites |
| Translate to one fixed layout at construction and leave every read as it is | 2.6 ns | make-options and `options()` only |

The third is the smallest change, since the 400 to 760 read sites across
the targets stay as they are. It leaves two shapes in memory: a project's
hook would see `ctx.options` in names its SDK never documented, and each
target keeps literal keys.

### 6.6 Options are fixed at construction

- **D19.** Options do not change after a client is built. No current SDK
  supports a change (F14), so by ruling R3 none is added: there is no
  method to change an option, no option is marked as changeable, and the
  table is built once. The `secrets` feature keeps what it resolves in its
  own state and is not affected.
- **D20.** A write into the live options map has no effect on a request
  once the pipeline reads the table. Assignment to the options slot (F16)
  is closed where the language can intercept it, and documented as
  unsupported where it cannot. A caller who needs other options builds
  another client.

### 6.7 Headers for one call

- **D21.** A call's control argument gains `headers`, beside the `accept`
  and `signal` it carries today (R12). They are merged over the client's
  `headers` for that call alone. A value given for a credential header is
  registered for redaction, as `prepareAuth` registers one today. It is
  the only option a call can override.
- **D22.** The shipped corpus runners pass a step's `headers` this way,
  which ends F15. It lands in each target with the accessor (P3, P4),
  since the write into the live map stops working at the same moment.

### 6.8 Credentials

- **D23.** A scheme has a **kind** from a closed list, a kind has fixed
  **slots**, and each slot is an option named for its role (R9). By
  ruling R17 the list below is also the one a caller names as
  `auth.scheme`.

| Kind | Slots | Options | Sent as |
| --- | --- | --- | --- |
| `apikey` | `key` | `apikey` | a header, query parameter or cookie, with an optional prefix |
| `bearer` | `token` | `token` | `Authorization: Bearer` |
| `basic` | `user`, `pass` | `username`, `password` | `Authorization: Basic` over the pair |
| `client` | `id`, `secret`, optional `scope` | `client.id`, `client.secret`, `client.scope` | exchanged at the token endpoint for a bearer token |
| `refresh` | `token` | `refresh` | exchanged at the token endpoint for a bearer token |
| `hmac` | `id`, `secret` | `key.id`, `key.secret` | a signature over each attempt, made by the `hmac` feature (F28) |
| `mtls` | `cert`, `key` | `tls.cert`, `tls.key` | a client certificate on the transport; not in the first release (R8) |

- **D24.** A slot is bound to an option record by id. A credential is then
  an ordinary option: typed, renamed, documented and redacted like any
  other, and RQ2 is met by the same mechanism as RQ4. Two schemes can
  share a record. PayConex sends one key pair as Basic to its
  certification server and signs with the same pair in production, so its
  project binds both schemes to one pair.
  *Amended 2026-12-09 by R34 and R35.* The binding is the project's to
  write, and the generator infers none, PayConex's included (R34). It
  lands in 5.0.0 with the role records (R35), not in P7.
- **D25.** A scheme takes the role options of its kind. Where an API
  declares more than one scheme of a kind, each takes its own name
  instead, reduced to a word as PayConex D13 names servers, and
  `<scheme>.<slot>` where its kind has two slots. An SDK of an API
  declaring `ClientId` and `ClientToken` together has `clientid` and
  `clienttoken`, and its project renames them as it likes. No option has
  two meanings: `apikey` is an API key and nothing else.
- **D26.** An SDK carries the credential options its API's schemes call
  for, and the four of the `secrets` feature where it carries that
  feature. The fact pass switches a credential record on where a scheme or
  a feature of the SDK uses it. An SDK of an API that declares no security
  has none, and its project declares a scheme if the definition is wrong
  (D30). Until the canonical release every SDK keeps today's two keys
  (D7): one record at `apikey`, whose id is the role of its primary
  scheme, and `password` at `secret`.
- **D27.** The requirement is a list of sets, as OpenAPI writes it: any
  one set satisfies it, and the schemes of a set are sent together. The
  client uses the set that `auth.scheme` names when the caller gives one,
  else the default scheme of a server chosen by name, else the first set
  whose every slot has a value. The first two are ruling H3 of the HMAC
  note (F28), and the third is what several keys sent together and
  alternatives need, the first two shapes of R8.
  *Amended 2026-12-09 by R33.* `auth.scheme` names a set of several
  schemes by their declared names joined by `+`, in any order
  (`api_email+api_key`), and a lone name or a kind names a set of one
  scheme, as before (the D33 note's C5).
- **D28.** *Amended 2026-12-08 by R28, and 2026-12-09 by R36.* The
  refusal that #579 builds (F26) is a requirement the project states, and
  it no longer generalises to every API that declares security: a declared
  scheme is not a required credential. In the records' terms a credential
  record's `required` is `false` unless the project sets it, as the record
  table of section 6.1 has it. `main.kit.config.auth.required: true` is
  today's spelling of that, and the records take it over. With the
  requirement on, the constructor refuses a client when no set can be
  satisfied, with the same exemptions: `auth: null`, test mode and an
  active `secrets` feature. The error names, by path, the options of the
  set the caller chose, by `auth.scheme` or by the server in use, and
  where the caller chose none, every set in declared order, sets joined
  by "or" and options by "and" (R36).
  `main.kit.fact.auth.credential` is then computed from the records, and
  is empty where the project requires nothing, so PayConex #565 keeps one
  rule, switched on in PayConex's own model. Where an API accepts
  alternatives, `required` on each record would demand every set at once,
  so how the records spell a requirement that any one set satisfies is
  settled in the design note of D33. *Amended 2026-12-09 by R37.* The
  switch stays, and no record takes it over: with it on, any one set
  satisfies the requirement, with the exemptions above, and `required:
  true` on a record a scheme's slot binds is refused at generation,
  naming the switch (the D33 note's C8.6). "The records take it over",
  above, is withdrawn. *Amended 2026-12-10 from P2.* The mark is not
  checked at construction, in ts and js, on an option a declared scheme
  authenticates with, and the fact pass warns of it
  (`option-required-credential`) and generates. The refusal lands in the
  canonical release, not in P7: by R15 no minor refuses a model the release
  before it generated, 4.66.0 generated the mark, and S5 is a minor.
  As approved on 2026-12-04, D28 began: "The refusal that #579 builds
  (F26) generalises: the constructor refuses a client when the API
  declares security and no set can be satisfied". R28 replaced that
  generalisation, for the reason section 12 records. As R28 left it, D28
  said: "The error names the options of the first set by path." R36
  replaced that, since a first set of two keys hides that one token would
  do.
- **D29.** `auth.active`, default `true`, replaces `auth: null`.
  `auth.basic` (R21) and `auth.in` are retired: the kind and the placement
  of a scheme are facts of the model, and no caller's option.
- **D30.** A scheme the definition cannot express is declared in the
  project's apidef guide, which apidef records in the model since 8.37.0.
  That is ruling H2 of the HMAC note. A project rebinds a slot in its
  sdkgen model, under `main.kit.config.auth`, where its other auth
  overrides already are.
  *Amended 2026-12-09 by R30.* The key is `main.kit.config.auth.bind`:
  under a scheme's declared name, each slot and the id of the record it
  reads, as `basicAuth: { user: 'key.id', pass: 'key.secret' }` (the D33
  note's C1.4).
- **D31.** The `client` and `refresh` kinds are served by the `secrets`
  feature's exchange, which has both grants since 4.57.0, so no grant is
  written. Their options are the feature's four credential options under
  their canonical names (section 8.4), and the feature reads them under
  its own keys (D4). The grant, the token endpoint and the scopes already
  reach the feature as defaults of the model where the primary scheme
  declares the flow (F11). What P7 adds is the binding: the role options,
  the requirement, and a report at generation when a bound scheme needs
  the feature and the feature is off. That is the third shape of R8. The
  `hmac` kind is served by its feature in the same way (F28).
  *Amended 2026-12-09 by R35.* The slots of every other kind are bound at
  P6. P7 binds those of `client` and `refresh`, the kinds it adds, and a
  set whose feature is off is refused only where the project requires a
  credential (the D33 note's C7.4 and C8.4).
- **D32.** *Amended 2026-12-09 by R29 and 2026-12-10 by R39.* apidef
  publishes most of what the
  kinds need since 8.37.0. Two things are missing. The requirement sets
  are not kept in declared order where the first needs several schemes,
  since the primary is always one scheme and such a set goes to
  `alternatives`. And an exchange is published for the primary scheme
  alone. Both arrive in apidef's next major, which replaces `security`,
  its `alternatives` and its `exchange` with two keys: `info.scheme`, each
  scheme a set names, by its declared name and with its own exchange, and
  `info.requirement`, every set, the one that holds the scheme apidef 8
  names primary first and the rest in declared order (the D33 note's C2.1
  and C2.2, R39).
  apidef's ADR-003 allows no second representation of one fact, so the
  old keys go in the same release, and sdkgen derives
  `main.kit.info.security` from the new ones, in one helper at
  generation, for a component that still reads it. The change is made in
  TypeScript first, then the Go port, the shared fixtures and the
  downstream goldens, as that repository requires. `mutualTLS` waits with
  its kind.
  As approved, D32 said: "Both are added in TypeScript first, then the Go
  port, the shared fixtures and the downstream goldens". R29 made the
  addition a replacement, in a major, because a published sdkgen accepts
  any apidef from 8.25.0 up (the D33 note's C2.7). Until R39,
  `info.requirement` held "every set in declared order".
- **D33.** A design note precedes P7 and is put to the maintainer before
  any target is written. It settles the model keys of a scheme and its
  binding, the apidef keys of D32, how `clean` treats each slot, what
  the `secrets` feature asks its provider chain for once credentials have
  role names, and how the records spell a project's requirement where any
  one of several sets satisfies it (D28, R28). It is written beside the
  HMAC note, since the two share `auth.scheme`, the binding and the kinds.
  A caller may give a kind as `auth.scheme` (F28), so a kind's name is
  something a caller types, and by ruling R17 the kinds are D23's: the
  HMAC work's `key` becomes `apikey` or `bearer`. The note settles how
  `auth.scheme` names a set of several schemes.
  *Amended 2026-12-09.* The note is `docs/design/credentials-note.md`.
  Its eight questions were put on 2026-12-04 and 2026-12-09 and ruled on
  2026-12-09, as R29 to R36. Its Q9, written after them on how the
  records spell the requirement (D28), was ruled the same day as R37,
  beside R38 on when `hmac_inactive` moves.

By ruling Q9 of the PayConex review, credentials are not placed under
`auth`. R9 keeps them at the top level, and a project that wants another
layout writes `path`.

### 6.9 Documents, tests and the corpus follow the model

- **D34.** The client options table of each target's REFERENCE derives
  from the records: path, type, default and description, by group. That is
  PayConex #568, and the `DOCUMENTED` table goes.
  *Amended 2026-12-10 from P5.* The bundled targets' tables read
  `optionDocs` from 4.67.0, and the exported `clientOptions` keeps the rows
  4.66.0 gave, `{ name, kind, desc }` from `DOCUMENTED`, until the
  canonical release. The language pack's three targets print `kind`, and
  so does every project's copy of a bundled component until its next
  `target add`, so rows without it would print `undefined` in a minor,
  which R15 does not allow. The packs move to `optionDocs` before the
  canonical release (P8), and `DOCUMENTED` goes with it.
- **D35.** A component that prints an option's key reads its path through
  one helper. That covers the quick-start examples, the redaction sweep's
  canaries and every error message naming an option.
- **D36.** The shared corpus names options by id. Each runner translates a
  case's options to its SDK's paths with the generated table before it
  constructs a client, so a project that renames still runs the shared
  cases. A corpus key that is an earlier path translates too, so a project
  whose materialised corpus predates the canonical release still runs.
  That is the runner's reading of test data, and no exception to D8.
- **D37.** The proof that no read was missed is behavioural. A lane in
  `ts/test/generatedcompile.test.ts` generates each SDK from a model that
  moves every movable option, builds it, and runs its whole suite and the
  corpus. A read that still uses a literal key then fails as a missing
  credential or header. A scan of the templates for the old read forms is
  kept beside it as the cheap first check.
- **D38.** The text guard gains two variations, an option renamed and an
  option retired, so a document that still prints the old key is a
  finding.
- **D39.** A target states that it reads options through the table, as
  `provides: { option: true }`. Until the canonical release the fact pass
  refuses a project's rename for a target that does not say so, by name.
  From the canonical release it refuses to generate such a target at all,
  naming it and the release in which targets adopted the table. The two
  packs adopt before that release (P8).
  *Amended 2026-12-10 from P2.* Until the canonical release the fact pass
  warns (`option-unread`), naming each such target, and generates it as
  4.66.0 did, where it said it refuses: by R15 no minor refuses a model the
  release before it generated, and 4.66.0 generated a move for every
  target. Such a target reads the option at the generator's path, which
  construction no longer accepts, so its callers cannot set the option,
  and where the config holds a default there, none of its clients can be
  built; the warning says so. The canonical release refuses, as above.
  *Amended 2026-12-22 from P6.* The release declares the table by the
  number of the release that generates it, `provides: { option: 5 }`, in
  place of `option: true`, so a target and a release each name the table
  they mean. 5.0.0 generates the table of sdkgen 5 alone, and refuses an
  active target that declares another (`optionContractProblem` in
  `helpers/optioncontract.ts`, through `refuseBrokenTargets`). It refuses
  4.x's `option: true` by name, as reading the option table of sdkgen 4,
  and a target that declares none as not reading its options through the
  table. `package check` reports either as the error
  `target-option-contract`, which names the fix: port the target, declare
  `provides: { option: 5 }` and raise `engines.sdkgen` to `>=5.0.0`. All
  twenty-three bundled targets declare `option: 5`.

### 6.10 Test mode

- **D40.** `test.active` switches the `test` feature on, as
  `feature.test.active` does, so either switch puts a client in test
  mode: the mock transport, a templated `base` built without its
  variables, and with #579 no credential check, which since R28 runs only
  where the project requires a credential at all. Today the top-level
  option relaxes construction alone (F20), so a client built with it and
  without the feature's switch still sends live requests, to a
  placeholder host where `base` is templated. Ruling R21 kept the option
  on a question that described it as switching test mode on, and this
  decision makes that true. The maintainer's approval of the plan (R24)
  accepts it.

## 7. What stays as it is

- The options map is untyped in every target. A typed options type per
  language is a separate question, with PayConex WP6's typed signatures.
- A feature's options are declared in the feature's model, and its source
  keeps its keys (D4).
- The boundary of the five closed-union targets (D12).
- `options()` returns a copy of what the caller set, with defaults.
- The redaction registry stays beside the options, never in them.
- Every feature is off in a default SDK, and a timeout and a retry count
  stay options of their features (R10).
- The constructor reads no environment variable. The `secrets` feature is
  the route to one (R11).
- `feature` given as a list still states the features' order.

## 8. The canonical set

By ruling R4 the set is designed, and it may break today's keys. By R5 a
key is lowercase words, nested, with one spelling in every target. By R6
it covers the feature options as well as the client's. This section is the
set: the rules a name follows, the concerns an option belongs to, and each
option with the key it replaces. The names are this plan's judgement under
those rulings, and section 14 lists the ones most worth a second look.

### 8.1 Rules

1. **A key is one lowercase word.** Structure carries the rest:
   `delay.min`, never `minDelay` or `min_delay`.
2. **Joined words are a closed list.** `apikey`, `username`, `password`,
   `idgen` and `keygen` each read as one term, and a feature's own name
   (`ratelimit`, `clienttrack`) is a word wherever it appears. A
   credential option named after a scheme (D25) is the scheme's name
   reduced to one word. Nothing else is joined.
3. **The top level is for what a caller commonly sets.** Everything else
   sits in a group named for its concern.
4. **One type per option.** No option takes a list or a comma-separated
   string, a number or a range, a map or a name. `feature` given as a list
   is the one exception, because the list states an order a map cannot.
5. **One meaning per option**, whatever the API. `apikey` is an API key
   in every SDK that has it.
6. **Nothing inert.** An option that validates and is read by nothing is
   not in the set.
7. **No stutter.** A feature's option does not repeat the feature's name:
   `feature.retry.count`, not `feature.retry.retries`.
8. **A role that recurs has one name.** `active` is the switch, `now` a
   clock, `sleep` a wait, `sink` a function that receives what a feature
   records, `ops` and `methods` the lists that select operations and HTTP
   methods, `max` a bound on what a feature keeps, `limit` the group of
   the client's own bounds (R19), and `headers` a map of header names to
   values.
9. **Durations are milliseconds and sizes are bytes**, unless an option's
   description says otherwise.
10. **A key that meets the rules keeps its name.** A rename needs one of
    the rules behind it.

### 8.2 Concerns

Every option belongs to one of nine concerns, which is its record's
`group` and the order of the generated options table.

| Concern | What it answers | Options |
| --- | --- | --- |
| credential | Who is calling. | `apikey`, `token`, `username`, `password`, `client.id`, `client.secret`, `client.scope`, `refresh`, `key.id`, `key.secret`, and an option per named scheme |
| auth | How a credential is sent. | `auth.active`, `auth.scheme`, `auth.name`, `auth.prefix` |
| endpoint | Where a request goes. | `base`, `server.name`, `server.variable`, `path.prefix`, `path.suffix` |
| request | What every request carries. | `headers`, `params` |
| transport | How a request is carried. | `system.fetch`, `system.now`, `system.nonce`, `tls.ca`, `tls.fingerprint`, `limit.buffer`, `test.active` |
| policy | What the client will do at all. | `allow.method`, `allow.op` |
| redaction | What is masked in everything emitted. | `clean.active`, `clean.keys`, `clean.values`, `clean.mask`, `clean.hint`, `clean.min` |
| extension | What the caller supplies as code. | `feature` in its list form, `extend`, `utility` |
| feature | The options of each feature. | `feature.<name>.*` |

### 8.3 The client options

"Today" is the key the option has now. Where it differs, the old key is
listed under the record's `was` at the canonical release, so a caller who
still sets it is told the new one (D8).

| Option | Type | Default | Today |
| --- | --- | --- | --- |
| `apikey` | `` `$STRING` `` | `''` | `apikey`, where the scheme is an API key |
| `token` | `` `$STRING` `` | `''` | `apikey`, where the scheme is a bearer token |
| `username` | `` `$STRING` `` | `''` | `apikey`, where the scheme is Basic |
| `password` | `` `$STRING` `` | `''` | `secret` |
| `client.id`, `client.secret`, `client.scope` | `` `$STRING` `` | `''` | `feature.secrets.exchange.clientid`, `.clientsecret`, `.scope` |
| `refresh` | `` `$STRING` `` | `''` | `feature.secrets.exchange.refresh` |
| `key.id`, `key.secret` | `` `$STRING` `` | `''` | `apikey` and `secret`, where the scheme is HMAC (F28) |
| `<scheme>`, or `<scheme>.<slot>` | `` `$STRING` `` | `''` | none: a caller passes such a credential through `headers` (F10) |
| `auth.active` | `` `$BOOLEAN` `` | `true` | `auth: null` |
| `auth.scheme` | `` `$STRING` `` | the model's choice | the same, when the HMAC release adds it (F28) |
| `auth.name`, `auth.prefix` | `` `$STRING` `` | from the definition | the same |
| `base` | `` `$STRING` `` | the first server's URL | the same |
| `server.name` | `` `$STRING` `` | none | `server` given a string, in #579 (F25) |
| `server.variable` | a map of `` `$STRING` `` | `{}` | `server` given a map |
| `path.prefix`, `path.suffix` | `` `$STRING` `` | `''` | `prefix`, `suffix` |
| `headers` | a map of `` `$STRING` `` | `{}` | the same; also on a call's control (D21) |
| `params` | a map of `` `$STRING` `` or `` `$NUMBER` `` | `{}` | the same, in #579 (F25) |
| `system.fetch` | `` `$ANY` `` | the platform's | the same |
| `system.now`, `system.nonce` | `` `$NUMBER` ``, `` `$STRING` `` | none | the same, when the HMAC release adds them, for test mode only (F28) |
| `tls.ca`, `tls.fingerprint` | `` `$STRING` `` | `''` | the same |
| `limit.buffer` | `` `$NUMBER` ``, in bytes | 16777216 | `maxBuffer` |
| `test.active` | `` `$BOOLEAN` `` | `false` | the same key, which today relaxes construction alone (F20, D40) |
| `allow.method`, `allow.op` | a list of `` `$STRING` `` | today's values, as lists | the same keys, as comma-separated strings |
| `clean.active` | `` `$BOOLEAN` `` | `true` | the same |
| `clean.keys`, `clean.values` | a list of `` `$STRING` `` | today's ten key names, and none | the same keys, as comma-separated strings |
| `clean.mask` | `` `$STRING` `` | `'[redacted]'` | the same |
| `clean.hint`, `clean.min` | `` `$INTEGER` `` | `0`, `4` | the same keys, as strings |
| `feature` | a map by feature name, or a list that states order | none | the same |
| `extend` | a `` `$LIST` `` | none | the same key, typed `` `$ANY` `` |
| `utility` | a `` `$MAP` `` | `{}` | the same; not in rust, c, cpp, zig or ocaml (D12) |

An SDK has the credential rows its API's schemes call for, and the four
of the `secrets` feature where it carries that feature (D26). One whose
API declares a single API key has `apikey` alone, and one whose API
declares Basic has `username` and `password`.

Rulings R16, R18, R19 and R20 settled `key.id` and `key.secret`,
`path.prefix` and `path.suffix`, `limit.buffer`, and the split of `server`.

Four options are retired, `auth.basic` by ruling R21.

| Today | Why |
| --- | --- |
| `auth.basic` | Whether a scheme is Basic is a fact of the model (D29). |
| `auth.in` | Read by nothing; the placement is fixed at generation (F4). |
| `entity` | Read by nothing (F4). |
| `test.entity` | Read by nothing; the `test` feature reads its own `entity` (F4). |

Each retirement waits on P6's check that no packaged target reads the
option. `__derived__` leaves the map as well (D18): it was never declared.

Ruling R21 keeps `test.active`. Today it relaxes construction and nothing
more: a templated `base` is built without its variables, and with #579
the credential check is skipped, in an SDK whose project requires a
credential (R28). Only `feature.test.active` puts a client in test mode,
with the mock transport (F20). D40 makes `test.active` switch the `test`
feature on as well.

### 8.4 The feature options

Of the 109 options the twenty features declare, 34 change and 75 keep
their names, and rulings R22 and R23 accept the table below as it stands.
Twenty-eight of the 34 are the camel-case names, which rule 1 ends. The
others are `retries` (rule 7), `latency` (rule 4) and the four
credentials of the `secrets` feature. `feature.secrets.exchange.url`, new
in 4.59.0, keeps its name. So do `feature.debug.trace`, which #579 adds
(F27), and the one option of the `hmac` feature, `active` (F28). Of the
binary feature's thirteen (F31), two are camel case and change by R25
and R26, so 36 options change in all, and the other eleven keep their
names.

| Feature | Today | Canonical |
| --- | --- | --- |
| binary | `maxBytes`, `requireDigest` | `size.max`, `digest.required` |
| clienttrack | `clientName`, `clientVersion`, `sessionId` | `name`, `version`, `session` |
| cost | `perUnit`, `onBudget` | `price`, `overrun` |
| debug | `onEntry` | `sink` |
| netsim | `failTimes`, `failStatus`, `failEvery`, `failRate` | `fail.times`, `fail.status`, `fail.every`, `fail.rate` |
| netsim | `errorTimes` | `error.times` |
| netsim | `rateLimitTimes`, `retryAfter` | `ratelimit.times`, `ratelimit.after` |
| netsim | `latency`, a number or a map | `latency.min`, `latency.max` |
| paging | `pageParam`, `limitParam`, `cursorParam` | `param.page`, `param.limit`, `param.cursor` |
| paging | `afterVar`, `firstVar` | `variable.after`, `variable.first` |
| paging | `startPage` | `start` |
| proxy | `fromEnv`, `noProxy` | `env`, `bypass` |
| retry | `retries`, `minDelay`, `maxDelay` | `count`, `delay.min`, `delay.max` |
| secrets | `exchange.clientid`, `exchange.clientsecret`, `exchange.scope`, `exchange.refresh` | the client options `client.id`, `client.secret`, `client.scope` and `refresh` |
| streaming | `chunkSize`, `chunkDelay` | `chunk.size`, `chunk.delay` |
| timeout | `setTimer`, `clearTimer` | `timer.set`, `timer.clear` |
| validate | `onInvalid` | `sink` |

Two of these change a type as well, by rule 4. `feature.netsim.latency`
was a number or a `{ min, max }` map and is two numbers: a fixed latency
sets both. `feature.proxy.bypass` is a list, where `noProxy` also took a
comma-separated string. The four `secrets` options leave the feature's
map for the top level, since a credential is a client option (D31).

The other 75 keep their names, among them `feature.timeout.ms`,
`feature.cache.ttl` and every `active`, `now`, `sleep`, `sink`, `ops`,
`methods` and `max`. The map a caller gives `feature.test.net` is not a
declared option, and its keys take netsim's names with it. The binary
feature's other eleven meet the rules as they are. Its `session.chunk`
counts bytes where streaming's `chunk.size` counts items, so rule 8 does
not join them, and its `attempts` counts the first attempt where retry's
`count` does not.

A feature's source keeps the keys it reads today (D4), so these 36 names
change in the feature models, the documents, the tests and the corpus,
and in no feature's code.

*Amended 2026-12-09 by R32.* `feature.secrets.name` keeps its name and
changes its default at P6. The provider chain is asked for each
credential by its option's id (`token`, `client.id`; in an env store
`TOKEN`, `CLIENT_ID`), and the option, where set, renames a lone
credential. Under the refresh grant the chain is asked for `refresh`,
where today it is asked for `name`, `apikey` by default (the D33 note's
C4).

### 8.5 Considered and not proposed

- **A timeout and a retry count at the top level.** Six and seven of the
  eight clients surveyed have them (F23). By ruling R10 the feature
  options are the only way: `feature.timeout.ms` and `feature.retry.count`.
- **A credential read from the environment.** Four of the eight do it. By
  ruling R11 the constructor reads no environment variable, and the
  `secrets` feature's provider chain is the route.
- **A credential given as a function.** Seven of the eight take one. The
  `secrets` feature is the route here too, and the five closed-union
  targets could not carry a function in an option.
- **A method that changes an option.** Ruling R3.
- **A user agent option.** The default is a model key,
  `main.kit.http.useragent`, and a caller's `headers` replaces it.
- **An API version option.** `docs/design/api-versioning.md` owns it. Its
  option is added as a record when that plan reaches it.
- **A logger and a log level at the top level.** The `log` feature has
  both, and R10's reasoning applies.
- **The language's own casing in each target.** By ruling R5 a key has one
  spelling everywhere, which keeps the corpus and the documents the same
  across targets. A per-target `path` can express it later if wanted.
- **A client certificate, and a requirement per operation.** `tls.cert`,
  `tls.key` and the `mtls` kind wait for a need, as does keeping which
  operation asked for which scheme (F12). Ruling R8 left both out of the
  first credentials release. Without a requirement per operation, no rule
  read from the model can tell an API that needs its key on every
  operation from one that leaves some open, which is why a refusal at
  construction is the project's to ask for (R28).
  *Amended 2026-12-09.* Since apidef 8.39.0 the model records what the
  definition says of each operation (F12). A definition can still leave
  unmarked an operation its server refuses without a key, so the refusal
  stays the project's to ask for.
- **A refusal at construction by default.** #579 built it for every API
  whose model declares a static scheme (F26), and D28 as approved
  generalised it. R28 withdrew it on 2026-12-08. A project that wants it
  sets `main.kit.config.auth.required: true`.

## 9. Rulings

The draft of 2026-12-02 put its questions to the maintainer, who ruled on
thirteen points on 2026-12-03. Ten more were put when the revised plan
was reported, and ruled on 2026-12-04; R14 replaces R13. The maintainer
approved the plan the same day (R24) and ruled on the binary feature it
had missed (R25 to R27). Three rulings were given in the maintainer's own
words and are quoted. The others chose one of the answers offered,
except R28, which answers no question this plan put. On 2026-12-08 the
maintainer called the refusal that #579 built a flaw and ruled on it,
after the measurement section 12 records, and its row states the
question it settles. R29 to R36 answer the first eight questions of the design
note of D33 (`docs/design/credentials-note.md`, section 4), put on
2026-12-04 (Q1 to Q4) and 2026-12-09 (Q5 to Q8) and ruled on 2026-12-09.
Each chose the answer the note recommended, and the note records each
answer's words. R39 and R40 were put on 2026-12-09, when building apidef's
next major found that the order of C2.2 moves the first set away from the
scheme apidef 8 names primary, and ruled on 2026-12-10; each chose the
answer recommended.

| | Question | Ruling |
| --- | --- | --- |
| R1 | Where is an option declared? | One record per option under `main.kit.option`, with the validation spec derived. |
| R2 | How does generated code read an option? | Through an accessor over a table resolved at construction. |
| R3 | What must "changed dynamically" cover? | "since this feature is not supported in current SDKs, it is not needed here either" |
| R4 | Do the existing keys keep their names? | "this can be a breaking change, we need to define a canonical set of options that are the core ontology representing sdk options in general" |
| R5 | What is the naming rule? | Lowercase words, nested, with one spelling in every target. |
| R6 | How far does the canonical set reach? | Client and feature options, in one release. A feature's source keeps its internal keys and receives its options in that shape. |
| R7 | What happens to a key a caller still uses? | It is refused at once, with an error naming the new key. Generator, corpus, packs and every SDK move together. |
| R8 | Which credential shapes does the first credentials release carry? | Several keys sent together, alternatives, and OAuth2 client credentials. Mutual TLS and a requirement per operation are not in it. |
| R9 | How are credential options named? | By role: `apikey`, `token`, `username` and `password`, `client.id` and `client.secret`. Keys sent together are named after the API's own schemes. |
| R10 | Does a timeout or a retry count get a top-level option? | No. Both stay feature options. |
| R11 | Does an SDK read its credentials from the environment? | No. The `secrets` feature is the only route. |
| R12 | How far do per-call options go? | `headers` on the call's control, and nothing else. |
| R13 | Where does this meet the PayConex review's second release? | Records first: P1 lands before it. Replaced by R14. |
| R14 | In which order do #579 and P1 land, now that #579 is built? | #579 merges as built, and P1 then takes its options over as records. |
| R15 | What is the generator's release at S4 called? | A major: 5.0.0. |
| R16 | What are the options of an HMAC scheme's key pair called? | `key.id` and `key.secret`, by role. |
| R17 | What are the kinds a caller may give as `auth.scheme`? | The list of D23: `apikey`, `bearer`, `basic`, `client`, `refresh` and `hmac`. The HMAC work's `key` becomes `apikey` or `bearer`. |
| R18 | Where do `prefix` and `suffix` live? | `path.prefix` and `path.suffix`. |
| R19 | What is `maxBuffer` called? | `limit.buffer`, as this plan had it. The question recommended `buffer.max`. |
| R20 | How is `server` split? | `server.name` and `server.variable`. |
| R21 | Which of `auth.basic` and `test.active` are retired? | `auth.basic`. `test.active` stays. |
| R22 | What is `feature.retry.retries` called? | `count`. |
| R23 | Do the feature renames of section 8.4 stand? | Yes, `price` and `overrun`, `env` and `bypass`, and `latency.min` and `latency.max` among them. |
| R24 | Does the plan stand as revised? | "the plan is approved" |
| R25 | What is the binary feature's `maxBytes` called? | `size.max`. |
| R26 | What is the binary feature's `requireDigest` called? | `digest.required`. |
| R27 | When do #596's scheme kind and #606's two options take their new names? | In P6, the 5.0.0 release. Both pull requests merge as they are. |
| R28 | Does an SDK refuse a client made without its credential? | Only where the project asks, in its model (`main: kit: config: auth: required: true`); off by default, because a declared scheme is not a required credential. It replaces the default that #579 built from PayConex Q8, and ships in 4.63.0. |
| R29 | How does apidef publish every requirement set in declared order, and an exchange for each scheme? | In its next major, two keys replace `security`, `alternatives` and `exchange`: `info.scheme`, each scheme by name with its own exchange, and `info.requirement`, the sets in order. sdkgen derives the old key for a component that reads it, and caps its peer range on apidef below that major from its next release. |
| R30 | Where does a project bind a scheme's credential slot to an option of its choice? | In its sdkgen model: `main.kit.config.auth.bind.<scheme>.<slot>: '<option id>'`. |
| R31 | Which credential options does an SDK register for masking in what it emits? | Every credential option but `client.scope`, by the record's `secret` flag. |
| R32 | By what name does the `secrets` feature ask its stores for each credential? | The option's id (`token`, `client.id`; in an env store `TOKEN`, `CLIENT_ID`), from 5.0.0, with `feature.secrets.name` defaulting to the id and renaming a lone credential. |
| R33 | How does `auth.scheme` name a set of several schemes sent together? | The declared names joined by `+`, in any order: `api_email+api_key`. A lone name or a kind names a set of one scheme, as before. |
| R34 | Does the generator bind PayConex's two schemes to one key pair itself? | No. PayConex's project writes the binding under `main.kit.config.auth.bind`, and the generator infers none. |
| R35 | Does the binding of credential slots to options land in 5.0.0 or in the credentials minor after it? | In 5.0.0, with the role options (P6). |
| R36 | Where the project requires a credential and the caller chose no set, what does the refusal name? | Every set, in declared order: "set `apiemail` and `apikey`, or `token`". |
| R37 | How does a project's model state that its SDK requires a credential, once credentials are option records, where its API accepts any one of several sets? | The one switch, `main.kit.config.auth.required`, stays, and no record takes it over: with it on, any one set satisfies it. `required: true` on a record a scheme binds is refused at generation, naming the switch. |
| R38 | When does `hmac_inactive`, a default refusal since #596, move under the project's requirement? | In P7, with the credential mark's `feature` field, as the D33 note has it. Until then a project with an HMAC scheme switches the `hmac` feature on. |
| R39 | Which set comes first in apidef's `info.requirement`? | The set that holds the scheme apidef 8 names primary, a set holding it alone before one that pairs it, then the rest in the order they first appear. A guide's primary still leads. |
| R40 | When is apidef's next major released? | Once it is merged and sdkgen 4.66.0, which caps its range below it, is on npm: npm 9.0.0 and Go 0.37.0. apidef-validate's goldens and pins follow in a pull request of their own, merged as the others. |
| R41 | Is 5.0.0, the canonical release, built and released? | Yes: built, merged once its checks pass and released, then the repositories outside sdkgen move to it, and the credentials work follows. |
| R42 | How does 5.0.0 resolve the differences between targets that P4 left for it? | Toward ts, in behaviour and in public API shape: read-only options, the same error codes and words, a thrown SDK error rather than an abort. Each change goes in the upgrade notes. |
| R43 | How does 5.0.0 treat a credential option passed to an SDK whose API declares no credential scheme, which 4.x accepted and ignored? | Refuse it with a code and words of its own that say why, as the other earlier keys are refused by name. |
| R44 | What does 5.0.0 do with each target's own name for the accessor that reads a copy of a client's options? | Rename it to `options`, in the language's own form, as ts names it: the earlier names go in 5.0.0, and callers and generated tests rename. |
| R45 | When is station reworked for the SDKs that read their options once, which lost its credential delivery from 4.67.0? | Now, beside 5.0.0, which does not wait for it. |
| R46 | Which design does station's rework follow? | The assessment's recommended answer to each of its thirteen questions. |
| R47 | Where do the two changes station needs from the generator go: the wording of the README's station section, and an active `station` feature's exemption from the opt-in credential refusal and the credential mark's ending? | A minor after 5.0.0, beside station's typescript port. |
| R48 | Does main's unreleased work since 4.80.1 go out as 4.81.0 before 5.0.0, or in 5.0.0? | As 4.81.0, first, so docgen can take it on sdkgen 4; 5.0.0 merges it. 4.81.0 was published while the question was open. |
| R49 | Once the last fixes are in, does 5.0.0 wait for another word? | No: it is released once the pull request's checks pass and the nightly shows nothing new. |

What the rulings changed, against the draft:

- **R3** removed the method that changed an option, the flag that marked
  an option as changeable, and the package that carried both. RQ6's
  second half is met by saying plainly what is not supported (D19, D20).
- **R4 and R5** replaced "today's keys are the standard" with the
  canonical set of section 8, and added the canonical release (P6), which
  the draft did not have.
- **R6** added the two names of a feature's option (D4) and the 34
  renamed feature options.
- **R7** replaced the draft's acceptance of an earlier path with the
  refusal of D8. That makes P6 one change across the generator, the
  corpus, the scaffold, the packs and every regenerated SDK.
- **R9** replaced one `apikey` and one `secret` for every scheme with the
  role options of D23 and the scheme names of D25.
- **R10 and R11** took the top-level `timeout` and `retries` and the
  environment fallback out of the set.
- **R12** confirmed D21. With R3 it makes a call's `headers` the only
  thing that varies after a client is built.
- **R13** put P1 ahead of the PayConex review's second release.
- **R14** replaced R13: #579 merges as built, and P1 converts its options.
- **R15** named the canonical release 5.0.0.
- **R16 and R17** gave the HMAC work's names the shape of the rest: role
  options for its key pair, and D23's kinds in place of its `key`.
- **R18 to R20, R22 and R23** kept the names of section 8 as this plan
  chose them, `limit.buffer` among them where `buffer.max` was offered.
- **R21** kept `test.active`, which D40 makes a full switch of test mode.
- **R24** approved the plan, with the names no question asked about and
  D40.
- **R25 and R26** named the binary feature's two camel-case options, so
  36 feature options change (section 8.4).
- **R27** put the renames in two pull requests under review into P6: the
  HMAC work's kind `key`, and the binary feature's two options.
- **R28** made the refusal of F26 opt-in per project, after approval. It
  amends F26, D28, D40, P1 and P7: a credential record's `required` stays
  `false` unless the project sets it, the `refused` corpus cases run only
  on a model that sets it, and a new case pins that a client made without
  its credential constructs where it is not set.

R29 to R38 were given after approval, on the design note of D33:

- **R29** made D32 a replacement in apidef's next major, which S5 now
  needs, and has sdkgen cap its peer range on apidef from its next
  release (section 11).
- **R30** put a project's binding under `main.kit.config.auth.bind`
  (D30).
- **R31** made every credential record but `client.scope` secret, from
  the role records of P6.
- **R32** named a credential in the provider chain by its option's id,
  from P6 (section 8.4).
- **R33** gave `auth.scheme` a name for a set of several schemes (D27).
- **R34** left PayConex's binding to its project (D24), which section 14
  had open.
- **R35** moved the binding from P7 to P6, so that a 5.0.0 SDK asks for a
  shared pair once.
- **R36** made the refusal, where the project requires a credential, name
  every set where the caller chose none (D28).
- **R37** kept `main.kit.config.auth.required` as the one statement of the
  requirement, and withdrew D28's "the records take it over".
- **R38** left `hmac_inactive` in place until P7 (section 12).

R39 and R40 were given on 2026-12-10, on apidef's next major as it was
built:

- **R39** put first the requirement set that holds the scheme apidef 8
  names primary, so that a consumer that falls back to the first set
  sends what it sent before. It amends D32 and the D33 note's C2.2, which
  had every set in declared order.
- **R40** cleared that major for release as npm 9.0.0 and Go 0.37.0, once
  merged and once sdkgen 4.66.0 was on npm, with apidef-validate's goldens
  and pins to follow (P8).

R41 and R42 were given on 2026-12-17, when every SDK target and both packs
read their options through the table:

- **R41** cleared 5.0.0 to be built and released (P6), with the rest of
  P8 after it and P7 after that.
- **R42** resolved toward ts each difference between targets that section
  12 filed for the canonical release. The question said that ts throws its
  SDK error on bad options. For an invalid option it raises struct's
  validation error, and for a server variable it cannot fill a plain
  error. Read with the answer's "the same error codes and words, a thrown
  SDK error", R42 has every target, ts included, raise the SDK error coded
  `options_invalid` and `server_var_required`, as section 12 filed for
  this release, with the words of ts.

R43 and R44 were given on 2026-12-22, while every target was being ported
to the 5.0.0 option table:

- **R43** has a constructor refuse, before validation, a credential option
  that no scheme of the SDK reads, coded `option_unused`, with the words
  `<Name>: the <key> option is not used: this API declares no credential`
  where the API declares none. As built it was refused as
  `options_invalid`, with struct's message. The same refusal covers a
  credential option that the API's declared scheme does not read, such as
  `token` where the scheme is an API key, whose words name the options the
  scheme reads. That case was refused as built too, so only its code and
  words change. The option table carries the reason on each such record
  (`unused`), so no target works it out for itself, and a former key that
  an active record lists is still refused as moved.
- **R44** renames `options_map`, `optionsMap`, `OptionsMap`,
  `sdk_options_map` and `client_options_map` to `options` in each
  language's form, with no alias. A target whose accessor already has that
  name keeps it.

R45 to R47 were given on 2026-12-23, on an assessment of station against
5.0.0 that found it broken from 4.67.0 (section 12):

- **R45** has station reworked now, beside 5.0.0, which does not wait for
  it: the fix has to reach the SDKs generated from 4.67.0 to 4.80.1 as
  well, and 5.0.0 needs nothing from station.
- **R46** takes the assessment's recommended answer to each of its
  thirteen questions. Station's feature writes no option once the client
  is built: the credential goes in at station's own transport, with
  placeholders at construction where the descriptor is known first, and a
  resident credential is stripped before construction and hoisted.
  Station enforces the profile's allowlist itself. Basic is supported
  through a composite value, and HMAC is declared unmanaged. The first
  credential's secret keeps its name, `<env>.apikey`, and a second is
  `<env>.secret`. The descriptor gains the scheme's kind and credential at
  version 1, fixtures cover three generations of the generator, and
  `@voxgig/sdkgen-station` takes the range `>=3.6 <6`.
- **R47** puts the two changes station needs from the generator in a
  minor after 5.0.0: the README's station section stops promising that
  the key stays out of `prepare()` and names a second credential, and the
  opt-in credential refusal and the credential mark's ending treat an
  active `station` feature as they treat `secrets`.

R48 and R49 were given on 2026-12-23, on the release:

- **R48** sends main's work since 4.80.1, a target's `feature.carries` and
  its language's `example.bind`, out as 4.81.0 before 5.0.0, so docgen can
  take it on sdkgen 4. It was published from main while the question was
  open, and 5.0.0 merges it.
- **R49** releases 5.0.0 once its last fixes pass the pull request's checks
  and the nightly shows nothing new, without a further word.

Three things said with the questions need correcting. The question on
reach said that some 35 of the feature options are camel case: the count
is 28, and 34 feature options change in all, 36 with the binary feature's
two (section 8.4). The example shown with R5 carried a top-level
`timeout`, which R10 then ruled out, so the set has none. And the question
behind R21 said that `test.active` switches test mode on, as
`feature.test.active` does. It relaxes construction and does not switch
the mock transport on (F20), and D40, accepted with the plan (R24), makes
it do so.

The question on the feature renames was first answered with both "All
stand" and every change it offered, so its three judgement calls were
asked again, one by one. R23 records the second answer.

R13 was asked on a premise that no longer held. The question described the
PayConex review's second release as planned and not yet written. It had
been opened for review minutes earlier as #579, built on today's
declarations (section 3.7). The question was put again with that stated,
and R14 is the answer.

## 10. Work packages

Each follows the repository's standing rules: ts and js first, then every
target that has the thing changed; a case in the shared corpus where the
behaviour is data; each target built and run on its own toolchain, and a
target whose toolchain is absent named as unverified in the pull request.

### P1. Records and facts (generator core)

- The record's shape in `ts/model/sdkgen.aontu`, and the canonical set of
  section 8 as records: `path`, `type`, `default`, `desc` and `group`,
  written so a project can override them. A record whose canonical name
  is new carries today's key as its path until P6 (D7).
- Each bundled feature's model gains its option block,
  `main.kit.feature.<name>.option`: the
  canonical names and a description per option (D4).
- The fact pass: the resolved records, the checks of D6 and D11, the
  derived feature records, the assembled spec. `optionSpec` reads the
  facts. The adoption of D2.
- `clientOptions` reads the records. `DOCUMENTED` goes in P5, as the
  *As built* note below says.
- #579's options parts become records (section 3.7, R14):
  `main.kit.optdoc` is folded in (D2), `params` and the string form of
  `server` are records at today's keys, `main.kit.fact.auth.credential`
  is computed from the records and from the project's requirement (D28,
  R28), empty without it, and its options table reads them.
- Proof: the `OPTSPEC` of every bundled target, characterised before and
  after, is the same text, and so is each REFERENCE's options table;
  `test/generate.test.ts` and the text guard pass with no new pin.
- `docs/reference/model.md`, `docs/reference/api.md` and the agent
  guide's row on adding an option.

No template or component of any target changes. By ruling R14 this
package follows #579, which merged on 2026-12-04, and it started on the
maintainer's approval (R24). The options of the binary feature and of
the HMAC work become records in whichever of P1 and their pull requests
lands second.

*As built, 2026-12-09.* The package settled six points the plan left
open, and it carries the cap R29 asks of sdkgen's next release:

- A feature's option block sits at `main.kit.feature.<name>.option`,
  not in `config`, since `configDefinition` copies `config` into the
  generated config, which the proof above leaves unchanged. Each key is
  the key the feature's source reads, with `name` where the canonical
  name differs and `desc` for its description.
- The `required` text R28 added to `main.kit.optdoc` is the record's
  `when.required.desc`: the line a project that requires its credential
  prints in place of `desc`.
- An option whose value is a map today, the binary feature's `session`
  and the `secrets` feature's `exchange`, is one record at today's key.
  P6 gives each leaf that section 8.4 names a record of its own.
- The binary feature as merged has a fourteenth option, `now`, the clock
  of rule 8, which F31 and the counts of section 8.4 leave out because
  they read the feature before it merged. It keeps its name and is a
  record.
- The `hmac` feature's one option is `active`, which takes the
  description every feature shares, so its model gains no block.
- `DOCUMENTED` in `clientOptions.ts` stays until P5. Removing it changes
  every generated README, which the proof above does not allow, and P5's
  table by group (D34) replaces it.
- sdkgen's peer range on apidef is capped below 9.0.0 (R29, and C2.7 of
  the D33 note).

*Compatibility, 2026-12-09.* A minor may not refuse a model the release
before it generated (R15), and the first cut of this package did: the
rules of D6 and D11, applied to every record, refused 21 of 35 models
that declare options the ways 4.65.0 allows. As built:

- The three rules records add (a default its type refuses, a path under
  a map whose keys a caller chooses, a path segment that is not a word)
  refuse a record the model writes under `main.kit.option`. A record read
  from `main.kit.optspec` or `main.kit.optdoc`, or derived from a
  feature's `config` and not written there, that breaks one is generated
  as 4.65.0 generates it, with an `option-deferred` warning. P6 refuses
  it.
- The rules 4.65.0 also enforces refuse every record: a `$ONE` in a spec,
  which 4.65.0 failed on partway through generation and P1 refuses before
  it, and a path through a value that is not a map, which aontu refused.
- A key under `main.kit.optspec` that is the id of a record at another
  path (`token`, `username`, `password`, `client.id`, `path.prefix`,
  `limit.buffer`) is an option at that key, as before. Its record's id is
  where it is declared, and the warning asks for an id of the project's
  own. A description under `main.kit.optdoc` of nothing the spec holds, a
  `feature` key under `main.kit.optspec`, and a declaration that repeats
  what the generator defines change nothing, and the warning lists them
  to remove.
- Proof: the 35 models, each generated for every bundled target by 4.65.0
  and by P1. Every model 4.65.0 generates, P1 generates byte for byte but
  one: a `feature` key under `main.kit.optspec` put the feature options in
  sorted place in each `Schema`, and they now come last, as for every
  other model, with the same options accepted. Of the five 4.65.0 refuses
  or fails on, P1 refuses three and generates two: a project's
  `main.kit.optdoc` description of an option the base model describes,
  and a project's `main.kit.optspec` type for one, each of which aontu
  refused as a second value.

*Review, 2026-12-09.* Four gaps the first review found, each fixed in P1:

- A client option's record with both a `type` and a `default` dropped the
  default: the spec carries the type, and only the config could carry
  the default, which every target writes field by field. Generation
  refuses both (D11, amended); lifting it is P2's and P4's, as each
  target's config learns to carry a record's default.
- A directive on `main.kit.optspec` as a whole, such as `` `$OPEN` ``,
  was dropped, closing a spec 4.65.0 left open. It is generated as
  before, with an `option-deferred` warning, since no record declares it.
- A key that holds a dot, under `main.kit.optspec` or a feature's
  `config`, was read as a nested path. It stays one key, as before, and
  warns as a segment that is not a word.
- A path through a part of a record's own `type` was not checked: only a
  prefix with a record of its own was. The check now walks the type, so
  a value that is not a map, or a map a caller keys, is refused there
  too.
- Found beside them: 4.65.0 documented `main.kit.option.<name>` with a
  name and `active`, and read nothing there. A record with neither a type
  nor a default, which P1 refused, names no option and warns (D10,
  amended), and a declaration under `main.kit.optspec` at its path adds
  the option, as before.

### P2. The boundary, in ts and js

Make-options refuses an earlier path (D8), validates against the
path-shaped spec with the pruning 4.60.0 added (section 3.4), checks
`required`, and builds the table. `options()`
returns the map. The generated `Schema` gains `OPTION`. Corpus sections
`option.rename`, `option.was` and `option.required`, with the runner's
translation of D36; a case that needs a moved option skips, by name, in
an SDK that has none.

*Amended 2026-12-10 as P2 was built.* `required` is checked on every
option but one a declared scheme authenticates with, as D28 now says. A
value that a call's `headers` gives under a sensitive name is registered
for cleaning, as the client's own `headers` option is (D21), and a header
given as `null` is removed from the call. Outside ts and js, the generated
output of 65 models, 20 of them the characterisation set, is byte-identical
to that of the main branch P2 was built on, 4.66.0 and the 31 commits after
it.

*Amended 2026-12-10 from review.* A credential is registered for cleaning
by its record's `secret` flag, at its record's path, before validation and
again over the merged options, so one a project moves to a path no word of
`clean.keys` names is masked as before; the role records of P6 widen the
same registration (R31). A feature's options map, rebuilt in the shape its
own model declares, drops every moved key before it restores any, so two
options that swap paths each keep their value. The moved-options lane moves
the credentials to such a path.

### P3. The accessor, in ts and js

Every option read in the ts and js templates and components goes through
`option`, and a feature's initialiser receives the map of D17. The
pipeline's three copies per request go. A call's control gains `headers`
(D21), and the two corpus runners stop writing the live map (D22). The
moved-options lane of D37 for both targets, the scan beside it, and a
benchmark lane that fails if a read through the accessor costs more than
a direct property read.

### P4. The other eighteen SDK targets

P2 and P3 in go, py, php, rb, lua, csharp, java, kotlin, scala, swift,
rust, c, cpp, zig, perl, clojure, elixir and ocaml, one pull request per
target, each with its moved-options lane and `provides: { option: true }`.
The consumer targets, go-cli, go-mcp and py-data, pass options to the
target they wrap and are checked with it. The defects of section 12 are
fixed in the target's own pull request, and P2's amendments hold in each
port.

*Amended 2026-12-10 before P4 began.* The option lanes follow the target
models: a target whose model declares `provides: { option: true }` runs its
whole suite where the options moved, and its corpus runner, where it has
one, reads the three option sections, so the target's own change turns its
lanes on. Each whole-suite lane names the line that shows its tests ran.
The work is carried on one branch, so the targets land in waves, one pull
request per wave with a commit per target: go with go-cli and go-mcp, py
with py-data, and java; then rb, php and perl; then rust, c and cpp; then
the rest.

*Amended 2026-12-10 as py was ported.* py reads its options through the
table, and py-data sets and reads each option of the client it builds at
the path the SDK's `OPTION` gives, so it works where a project moves one;
its model says so with `provides: { option: true }`, and `option-unread`
no longer names it.
F16 stays open in py: the client's `options` remains assignable, since
closing it would make an assignment that succeeds in 4.66.0 raise (R15),
and a write there changes no request (D20). Closing it goes to P6.

### P5. Documents read the model

The language-neutral components and the text guard: the options table by
group (D34), for which the table #579 adds is the starting point (F24),
the path helper (D35), and the two variations with their pins (D38). A
target's own components move to the helper in that target's change, P3 or
P4. `DOCUMENTED` goes with the table by group, since P1 left it in place.
*Amended 2026-12-10.* The bundled targets' tables stop reading it, and the
exported `clientOptions` keeps it until P6 (D34).

### P6. The canonical release

The one breaking package, released as 5.0.0 (R15). Nothing in it works
alone, so it is one window.

- **The models.** The transition paths are deleted and each old key is
  listed under `was` (D7). Each feature's canonical names become its
  paths. `auth.active` replaces `auth: null` (D29). The four retirements
  of section 8.3, after the check that no packaged target reads them. The
  retyping of `allow`, `clean`, `extend`, `feature.netsim.latency` and
  `feature.proxy.bypass`. The map given to `feature.test.net` gains a
  declared shape, so an old key inside it is refused like any other.
- **Every target.** The make-options and redaction code that reads the
  retyped options. The role records of the three static kinds in
  `PrepareAuth` (D23, D26). A value of an earlier type, such as a
  comma-separated string where a list now stands, is refused with an
  error that shows the new form. `test.active` switches the `test`
  feature on (D40).
- **Everything that writes a key.** Templates, components, each target's
  tests, the generated README and REFERENCE, and this repository's
  reference pages. The exported `clientOptions` gives the rows of
  `optionDocs`, and `DOCUMENTED` goes (D34).
- **A migration page.** Every old key and its new one, generated from the
  `was` lists, so it cannot disagree with what the constructors refuse.
- **Outside.** The corpus in canonical ids, the scaffold, the reference
  SDKs, station and the packs (P8).
- **The server option.** The string form of `server` that #579 adds
  becomes `server.name`, and the map becomes `server.variable`. Both old
  forms sit at one path, so the refusal tells them apart by type.
- **The two pull requests of R27.** The HMAC work's kind `key` becomes
  `apikey` or `bearer` by the scheme's type (R17), in the fact that
  computes a scheme's kind and in each target's check of it. The binary
  feature's `maxBytes` and `requireDigest` become `size.max` and
  `digest.required` (R25, R26), in its model, documents, tests and
  corpus, and in no feature's code (D4).
- **The binding, and the credentials' names.** *Added 2026-12-09 by R30
  to R32, R34 and R35.* The binding of each scheme's slots to records
  lands here, with the role records (R35): the default of the D33 note's
  C1.3, which counts every declared scheme from this release, and a
  project's own under `main.kit.config.auth.bind` (R30), which
  PayConex's project writes for its one pair (R34). Every credential
  record but `client.scope` is `secret` (R31), so a Basic user name,
  `username` from this release and matched by no word of `clean.keys`,
  stays registered, and the redaction sweep has a canary per active
  credential record. The `secrets` feature asks its provider chain for
  each credential by its option's id, and `feature.secrets.name`
  defaults to the id (R32, section 8.4).
- **Map options.** *Added 2026-12-09 from P1.* An option whose value is
  a map, the binary feature's `session` and the `secrets` feature's
  `exchange`, gains a record for each leaf section 8.4 names, in place
  of the one record P1 gave it at today's key.
- **Deferred rules and the old declarations.** *Added 2026-12-09 from
  P1.* What P1 generates with an `option-deferred` warning is refused,
  wherever the record comes from: a default its type refuses, a path
  under a map whose keys a caller chooses, and a path segment that is not
  a word. `main.kit.optspec` and `main.kit.optdoc` are refused with the
  record to write (D2). The migration page lists each.
- **Proof.** The moved-options lanes stay green with no transition path.
  A lane constructs a client with each old key and requires the refusal
  naming the new one. The whole-suite lanes run in the nightly.

### P7. Credentials

*Amended 2026-12-09 by R29 and R35 to R38, and 2026-12-10 by R39 and
R40.* The design note is ruled, the apidef change is a major, cleared for
release as npm 9.0.0 and Go 0.37.0, and the binding is P6's.

- The design note of D33, `docs/design/credentials-note.md`, ruled on
  2026-12-09 (R29 to R38). The requirement stays one switch (R37).
- apidef's next major (D32, R29), its first requirement set the one that
  holds the scheme apidef 8 names primary (R39), released first (R40),
  and sdkgen's peer range
  on apidef floored on it, with the helper that derives
  `main.kit.info.security` for a component that still reads it.
- Requirement sets, alternatives and the refusal where the project
  requires a credential, in every target's `PrepareAuth` and make-options
  (D23 to D30, R28), the refusal naming every set where the caller chose
  none (R36). No target refuses by default. A chosen set whose feature is
  off is refused only under the requirement, and otherwise the call's
  credential mark names the feature; `hmac_inactive`, which refuses by
  default since #596, moves under it here and not sooner (R38, the D33
  note's C8.4).
- The `client` and `refresh` kinds bound to the `secrets` exchange (D31).
  The exchange keeps its source. The `hmac` kind is bound to its feature
  the same way, as #596, merged on 2026-12-04, binds it today.
- A corpus case per kind, with a scripted token endpoint for `client`; a
  `refused` case for a requirement no set can satisfy, and one for each
  exemption, which run only on a model that sets the requirement and skip
  by name on one that does not (R28); and a case in which a client of a
  declared scheme, made without its credential and with no requirement
  set, constructs and sends no credential, and one in which a client
  whose chosen set needs a feature that is off constructs where no
  requirement is set.
- The redaction sweep's canaries cover each new credential option.
- A section of `docs/how-to/upgrade-the-generator.md`, headed with the
  version P7 ships in, for what a caller's test can see: the refusal's
  words, the end of `scheme_placement`, `hmac_inactive` under the
  requirement, and the set chosen where the caller names none (the rule
  of R28 in AGENTS.md; the D33 note's C7.4).

As approved, P7's first two items read "The design note of D33, put to
the maintainer before any target is written." and "The apidef change of
D32, released first.", and its third began "Kinds, slots, binding,
requirement sets". The kinds but `client` and `refresh`, the slots and
the binding are P6's since R35 (the D33 note's C7.4).

### P8. Outside this repository

- **create-sdkgen.** The corpus sections of P2, the corpus in canonical
  ids at P6, and the scaffold's model.
- **The language pack and the infrastructure pack.** Their targets'
  make-options and reads, with `provides: { option: true }`, before P6
  (D39), and their `engines.sdkgen` ranges move to 5 at P6 (R15). The
  language pack's options tables move from `clientOptions` to
  `optionDocs` before P6 (D34).
- **station.** It constructs clients and names a secret per credential,
  so it reads the generated table. *Amended 2026-12-23 by R45 to R47.* It
  is reworked beside 5.0.0 (section 12), and the generator's part follows
  in a minor.
- **The two reference SDKs.** Regenerated at P6, and the customisation
  reference given a renamed option as its worked example.
- **apidef.** D32, as its next major (R29): TypeScript, then the Go port,
  the shared fixtures, among them the `exchange-stays-on-security` row of
  `test/guide-security.tsv` that the change rewrites (the D33 note's
  C2.3), and the downstream goldens, which follow the release (R40).

## 11. Order and releases

| Stage | Packages | Kind |
| --- | --- | --- |
| S1 | P1 | minor; no generated source changes |
| S2 | P2, P3, P5 | minor; a project's rename works in ts and js |
| S3 | P4, and the packs' part of P8 | minor, one or more; a rename works in every target |
| S4 | P6, with the rest of P8 | 5.0.0, breaking (R15); every key moves at once |
| S5 | P7 | minor, on apidef's next major (R29) |

P1 follows #579 (R14) and depends on nothing else. P2 and P3 are one
change in practice. P6 needs every target of P4 and both packs, since
from that release a target that does not read through the table is
refused (D39).
*Amended 2026-12-09 by R29 and R35.* P7's design note is ruled. Its
apidef change is apidef's next major (R29), which can start beside P4;
its work in the targets follows P6, because it is written on the role
names, and P6 now carries the binding (R35). sdkgen's next release,
whatever else it carries, caps its peer range on apidef below that major,
`>=8.25.0 <9.0.0` where it is `>=8.25.0` today, so that no later release
of sdkgen accepts the major before it can read it. P7's release then
floors on the major and derives the old key for a component that still
reads it (the D33 note's C2.6 and C2.7). Releases published before the
cap take any apidef (section 13). As approved, this paragraph said: "P7's
design note and its apidef change can start beside P4".

Each SDK regenerated at S4 changes the keys its callers type, so each
takes a major version of its own. The generator's release is 5.0.0 (R15).

Where it meets other plans:

- **The PayConex review's second release.** This plan is the
  options-customisation design that plan's open point waits on. By ruling
  R14, which replaces R13, #579 merged as built (section 3.7), and P1
  takes its four options parts over as records with no generated
  change: #564's `params` and #566's string form of `server` at today's
  keys, #565's refusal as D28 for the three static kinds, and #568's
  table as the start of D34. P6 then moves them with every other key.
  Since R28 (2026-12-08) that refusal is opt-in: P1 takes over the
  project's requirement with it, and PayConex's project is the one that
  sets it.
- **The named server, #566.** The canonical set has it as `server.name`.
  It cannot stand beside a map of variables at `server`, where a variable
  may itself be called `name`, so the string form that #579 ships moves
  at P6 with the rest.
- **HMAC, the PayConex review's fourth release.** Ruled in its own note
  and merged as #596 on 2026-12-04, in every target (F28). It meets this
  plan in four places. Its scheme is D23's `hmac` kind, served by its
  feature as `client` is served by `secrets`. `auth.scheme` is the first
  rule of D27. Its kinds take D23's names (R17): its `key` becomes
  `apikey` or `bearer`, by the scheme's type, since a kind is a value a
  caller types. #596 spells it `key` in every target and merged so, and
  P6 renames it (R27). And it is written on today's keys, so its
  credentials are `apikey` and `secret` until P6 gives them the role
  names `key.id` and `key.secret` (R16).
- **Compatibility and migration.** An investigation merged on main on
  2026-12-03 (`docs/design/compatibility-and-migration.md`) proposes an
  `alias.option` record: a map from an old key to its new one, applied by
  make-options before it validates. That is D8's `was` list in D8's
  place, and the two differ only in what a match does. R7 refuses it,
  with the new key in the error, and mapping it forward instead would be
  a change to that one step. The investigation's rule that a major only
  removes would have a minor add the canonical keys and the major remove
  the old ones; R7, ruled before the investigation reached main, has the
  canonical release do both. The migration page of P6 is the manifest of
  old and new names that it asks an SDK's major to carry.
- **File handling, the binary feature (F31).** In review as #557 and
  #606, on today's declarations. Its thirteen options are feature options
  like any other: they become records in whichever of P1 and #606 lands
  second, and P6 renames two of them (R25 to R27). A transfer's own
  settings are arguments of the call and are untouched.
- **API versioning.** Its version option arrives as a record.
- **Typed signatures, PayConex WP6.** The accessor's return type is the
  option's type where the language can say so, which is decided there.

## 12. Found on the way

To be confirmed and filed, and fixed in P4 unless noted.

- **The refusal of F26 stopped SDKs whose definition leaves a call open.**
  Not a P4 item: R28 settled it, and 4.63.0 carries it.
  `make auth-shapes` (`tools/auth-shapes.cjs`) reads each of the 794
  public APIs the SDK fleet is built from in its own OpenAPI definition,
  each operation by its effective `security`, where an absent or empty
  requirement, or an empty `{}` alternative, needs no credential. Its
  snapshot of 2026-12-08: 600 declare no scheme, 10 a non-static one
  (OAuth, a cookie) and 184 a static one. Of those 184, every operation
  needs the credential in 62, some in 55 and none in 67 (a free tier or an
  optional key), and no definition is unread. So the default of 4.61.0
  refused a keyless client in 122 SDKs whose API's own definition says a
  call needs no credential. The ruling of 2026-12-08 was given on a first
  scan of the 671 APIs that then had a generated model (508 none, 9
  non-static, 154 static: 53 all, 33 some, 63 none, 5 unread, so "at least
  96"). The committed tool then read all 794 definitions and gives the
  numbers above, which are the ones to quote from now on, and
  `make auth-shapes` prints the current ones. PayConex itself leaves 1 of
  its 44 operations open, so no rule derived from the definition tells it
  apart from those 122, and its project has to say. Three lessons, which
  sdkgen's `AGENTS.md` now states as rules under "A declared scheme is
  not a required credential":
  - A default that refuses, throws or exits is counted before it is
    built (`make auth-shapes`), and the count is in the plan and the pull
    request. This plan generalised the refusal in D28 without one, and
    the generated README tests did not see what it stopped, since they
    run in test mode, which the refusal exempts.
  - A ruling given on one SDK's report is scoped to that SDK. PayConex Q8
    was given on one integrator's report and became a rule for every SDK
    without the maintainer ruling on that wider version.
  - An upgrade note goes under the version the change ships in. The
    refusal was filed under 4.58.0 in the upgrade guide and shipped in
    4.61.0.

  *Kept in 5.0.0, 2026-12-22:* the refusal stays opt-in, as R28 settled. Its
  message, `auth_required`, ends `set auth.active to false` in every target,
  where 4.x ended with each language's spelling of `auth: null`.
- **`hmac_inactive` refuses by default.** Not a P4 item. Since #596 every
  bundled target refuses a client whose chosen scheme signs while the
  `hmac` feature is off, outside test mode, whether or not the project
  requires a credential (`tm/ts/src/utility/MakeOptionsUtility.ts`). An
  `hmac` API can leave an operation open, as PayConex leaves 1 of its 44,
  so this is a default of the kind R28 withdrew, made before R28. The D33
  note moves it under the requirement in P7 (C8.4), and R38 keeps it
  there until then. Only a project's guide
  declares an `hmac` scheme (H2), and PayConex's, the one known, sets the
  requirement, so the move changes no SDK known.
  *Deferred 2026-12-22:* to P7, as R38 has it. 5.0.0 refuses as before,
  outside test mode, whether or not the project requires a credential.
- java rethrows an invalid option as `IllegalArgumentException`
  (`tm/java/utility/MakeOptions.java`), where the other targets raise the
  SDK's own error. Its comment gives the reason, so this may be a ruling.
  *Amended 2026-12-10 from P4.* Left as it is in java's port: a caller may
  catch that type, so changing it is a break no minor may make (R15), and
  it waits for the canonical release. The refusals the design adds are the
  SDK's own error there, as `auth_required` is.
  *Done in 5.0.0, 2026-12-22:* java raises `options_invalid`, the SDK's own
  error, carrying the struct port's message cleaned, as every target does.
- swift ends the process with `fatalError` on an invalid option or a
  missing server variable, since its initialiser cannot throw
  (`makeOptionsUtil` in `tm/swift/Sources/ProjectNameSDK/utility/MakeOptions.swift`).
  *Amended 2026-12-16 from P4.* Left as it is: making the initialiser
  throw changes its signature, a break no minor may make (R15). The port
  gathers every refusal into that one trap, which ends with the message
  of the error `makeOptionsThrowing` raises, checking in ts's order, and
  the refusals the design adds take the same path. The generated
  construction test checks each of them by its code through
  `makeOptionsThrowing`, as the keyless test checks `auth_required`
  through `requireCredential`.
  *Done in 5.0.0, 2026-12-22:* the initializer and `testSDK` throw, so each
  refusal is the SDK's error, `<Name>Error`, and the trap is gone. A
  replaced `utility.makeOptions` has the type `((Context) throws -> VMap)!`.
- swift's schema falls back to an empty spec when its JSON fails to parse
  (`src/cmp/swift/Schema_swift.ts`), so validation would pass anything.
  *Fixed 2026-12-16 from P4:* the schema traps on first use, naming the
  parse error, which changes nothing for an SDK whose generated schema
  parses. Its config fell back to an empty map the same way
  (`src/cmp/swift/Config_swift.ts`), which builds every client without the
  model's defaults, and traps the same way now.
  *Kept in 5.0.0, 2026-12-22:* the schema and the config trap on first use,
  as fixed.
- lua has no `auth: null`: a nil in a table is an absent key. #579 spells
  it `auth = false` there, and D29's `auth.active` gives every target one
  spelling.
  *Done in 5.0.0, 2026-12-22:* `auth.active` is the one switch in every
  target, and lua refuses `auth = false`, its spelling of 4.x's `null`, as
  `option_retyped`, as ts refuses `null`.
- py and rb: F16's divergence. D20 closes it.
  *Done in 5.0.0, 2026-12-22:* in both, `client.options` returns a copy made
  at each read and takes no assignment.
- clojure copies the options on every operation in `op-allowed?`.
  *Amended 2026-12-16 from P4.* Fixed: `op-allowed?` reads the `allowop`
  set the table derives, as ts does, and copies nothing.
  *Kept in 5.0.0, 2026-12-22:* as amended.
- ocaml parses a dotted path on every `getpath_s` call.
  *Amended 2026-12-16 from P4.* No option read does now: `Sdk_option`
  reads each option through its entry, which the generated table holds
  with its path already split (`oe_keys`). The calls left read the config,
  a point, a body or a scheme, which this design does not cover, so they
  stay as they are.
  *Kept in 5.0.0, 2026-12-22:* as amended.
- F4's three options, in every target, retired in P6.
  *Done in 5.0.0, 2026-12-22:* all three are retired: a client refuses each
  as `option_retired`, with its reason. P6's check of the packaged targets
  finds the language pack's `dart`, `haskell` and `lean` reading `auth.in`
  to place the credential, in the release of the pack that declares
  `option: true`, which 5.0.0 refuses (D39). Their port to the table of
  sdkgen 5 has to place it as the bundled targets do (P8).
- go's make-options differs from ts's in four places, each of which
  changes what an SDK that moves nothing does, so each waits for the
  canonical release (R15). *Filed 2026-12-11 from P4.* A caller's
  `clean.keys` list replaces the config's, where ts merges the two by
  index. `readWithin` (`tm/go/utility/media.go`) truncates a fractional
  `limit.buffer`, where ts falls back to the default. An invalid option is
  refused as `options_invalid`, where ts raises struct's error. And
  `auth_required` ends `pass "<auth path>": nil` where ts ends
  `pass auth: null`, while `server_var_required` prints the server map in
  Go's syntax and does not clean it.
  *Done in 5.0.0, 2026-12-22:* go and ts agree on all four. ts replaces a
  caller's list whole, as go did; go reads a fractional `limit.buffer` as
  unset, as ts did; ts raises `options_invalid`, as go did; and go ends
  `auth_required` with `set auth.active to false` and writes
  `server_var_required` in ts's words, cleaned.
- py-data named the `py` SDK it wraps with no version floor, and now
  imports `schema.OPTION` and `utility.option`, which an older SDK lacks.
  *Filed 2026-12-11 from P4, and fixed in P4:* its `pyproject.toml`
  requires the SDK at the version the model declares for `py`, or later.
  *Kept in 5.0.0, 2026-12-22:* the floor stands, at the version the model
  declares for `py`.
- ts, js and java refuse an invalid option with the struct port's own
  error (`IllegalArgumentException` in java), and a server variable they
  cannot fill with a plain error, where go, c, cpp, csharp, kotlin, perl
  and rust code the second as `server_var_required`. Coding both in every
  target changes a type a caller may catch, so it waits for the canonical
  release (R15). *Filed 2026-12-11 from P4.*
  *Done in 5.0.0, 2026-12-22:* every target raises both as the SDK's own
  error, `options_invalid` and `server_var_required`, cleaned, the second in
  ts's words, naming `server.variable`, with the map in their own syntax in
  zig, ocaml and elixir.
- py's `client.options` still takes an assignment, which reaches no
  request since D20 closed F16 in py. The canonical release makes it
  read-only, so the assignment fails where it now does nothing. *Filed
  2026-12-11 from P4.*
  *Done in 5.0.0, 2026-12-22:* the property has no setter, so an assignment
  raises `AttributeError`.
- rb's `client.options` still takes an assignment (`attr_accessor`),
  which reaches no request since D20 closed F16 in rb, as the comment on
  the accessor says. The canonical release makes it read-only, so the
  assignment fails where it now does nothing. *Filed 2026-12-11 from P4.*
  *Done in 5.0.0, 2026-12-22:* `options` is a method with no writer, so an
  assignment raises `NoMethodError`.
- py's `client.options` was the map its table reads from, so a write inside
  one of the maps it holds, such as a header added to its `headers`, still
  reached a request, against D20 and the property's docstring; a new map
  assigned there, or a new value at one of its keys, did not. A generated
  py SDK showed all three. Fixed with P4's second wave, as rb's accessor
  is: the client keeps the map it reads on its root context,
  `client.options` holds a copy made at construction, `options_map` copies
  the map the client reads, and a construction test pins a nested write, a
  replaced entry and an assigned map. The 4.70.0 upgrade notes say so,
  since 4.69.0's said such a change reached no request. *Filed 2026-12-11
  from P4; fixed 2026-12-11.*
  *Done in 5.0.0, 2026-12-22:* the property copies the map the client reads
  at each read, `options_map` is gone (R44), and the root context refuses a
  new map.
- rb's make-options follows ts's order and codes, and refuses an invalid
  option with the struct port's own error, cleaned, as ts does. Two
  messages are spelled in Ruby: `auth_required` ends
  `pass "<auth path>" => nil` where ts ends `pass auth: null`, and a server
  variable it cannot fill raises `ArgumentError`, uncleaned and uncoded as
  ts's plain error is, showing the map to pass as a Ruby hash. Each tells a
  Ruby caller what to write, so neither is a defect; coding the second, as
  go does, changes a type a caller may rescue, so it waits with ts's for
  the canonical release (R15). rb puts no default transport in the options
  where ts puts the runtime's `fetch`, since its fetcher falls back to
  `Net::HTTP` itself. *Filed 2026-12-11 from P4.*
  *Done in 5.0.0, 2026-12-22:* both messages are ts's: `auth_required` ends
  `set auth.active to false`, and a server variable it cannot fill is
  `server_var_required`, cleaned, in ts's words. rb still places no default
  transport, as filed.
- php's make-options differs from ts's in six places, none of them made
  by its port. *Filed 2026-12-11 from P4.* Two change what an SDK that
  moves nothing does, so they wait for the canonical release (R15). A
  server variable it cannot fill is refused with
  `\InvalidArgumentException`, cleaned since its trace holds the options,
  where ts throws a plain `Error`: php is with ts, js and java in the item
  on `server_var_required` above. And a caller's `clean.keys` list
  replaces the config's, as in go, where ts merges the two by index. Four
  stay, each for a reason of the language. `auth_required` ends
  `pass 'auth' => null`, and the server-variable refusal names
  `['server' => ['<name>' => '...']]`, each at the option's path, in the
  syntax a php caller writes, where ts writes `auth: null` and
  `{ server: { <name>: '...' } }`. A `utility` key replaces the member its
  camelCase name spells in snake case, and any other is kept in `custom`,
  since php's utility is a class with declared members. `extend` and the
  `station` feature's live handles are held out of struct's `clone` and of
  validation, which make a map of an object: `extend` goes to the table as
  given, and the handles back into the options. And php has no global
  `fetch`, so no `system.fetch` default is placed: the transport chooses
  its own where the option is unset.
  *Done in 5.0.0, 2026-12-22:* the two that waited, and the two messages,
  are ts's: a server variable it cannot fill is `server_var_required`, in
  ts's words, ts replaces a caller's list whole too, and `auth_required`
  ends `set auth.active to false`. The other three stay, as filed.
- php's `test()` copies the SDK options with struct's `clone`, which makes
  a map of an object that is not callable, so a feature instance given to
  `test()` in `extend` is never added, and a client with one is built with
  the constructor. *Filed 2026-12-11 from P4.* A fix changes what such a
  client does, so the port leaves it (R15).
  *Done in 5.0.0, 2026-12-22:* `test()` copies the options without struct's
  `clone`, so a feature given in `extend` is added.
- php's binary transfer, deciding whether a write is keyed, reads an empty
  `feature.idempotency.header` as a header named `''`, where ts, and php's
  own idempotency feature, read it as the default `Idempotency-Key`; java
  reads it as php does. *Filed 2026-12-11 from P4.* Reading it as the
  default changes what an SDK that moves nothing does, so it waits for the
  canonical release (R15).
  *Done in 5.0.0, 2026-12-22:* php's transfer, and java's, read an empty
  header as `Idempotency-Key`.
- php's `$client->options` is a public property and still takes an
  assignment, which reaches no request since the port reads the table
  (D20). Before it, the reads that copied `options_map()` on every call
  (the headers, the credential, the transport and the `secrets` exchange)
  saw an assignment and the others did not (F16). *Filed 2026-12-11 from
  P4.* The canonical release makes it read-only, so the assignment fails
  where it now does nothing.
  *Done in 5.0.0, 2026-12-22:* the property is `readonly`, so an assignment
  raises `Error`, and `options_map()` is gone (R44).
- php's scaffold classes are prefixed with the SDK's name
  (`<Name>Context`, `<Name>Spec`, and since P4 `<Name>Option`), and an
  entity's data class is its bare name, so an entity named after the SDK
  and one of those suffixes declares a class twice, which php refuses.
  `PHP_SDK_CLASSES` guards the unprefixed test classes only. P4 widens the
  set by one name; no API in the local corpus has an entity named
  `<sdk>_option`. A guard re-derives the prefixed names from `tm/php` and
  suffixes a colliding type with `Type`, a shared-code change. *Filed
  2026-12-11 from P4.*
  *Deferred 2026-12-22:* stays filed, by ruling: the guard is a change to
  shared code.
- perl's make-options differs from ts's in two words beyond the
  `server_var_required` code filed above, and each is what an SDK that
  moves nothing prints, so each waits for the canonical release (R15).
  *Filed 2026-12-11 from P4.* `auth_required` ends
  `pass <auth path> => undef` where ts ends `pass auth: null`, which the
  generated construction test pins; it is how a perl caller writes the
  pair, so the close may be a ruling that each target spells it its own
  way, as py's `None` and go's `nil` do. `server_var_required` writes
  `- pass` where ts writes `— pass`, as java does. Of go's four, perl
  shares none of the other three: it merges `clean.keys` by index, falls
  back to the default on a fractional `limit.buffer`, and raises struct's
  own error on an invalid option, as ts does.
  *Done in 5.0.0, 2026-12-22:* both are ts's words: `auth_required` ends
  `set auth.active to false`, and `server_var_required` writes `— pass` and
  the map in ts's form, cleaned. A caller's list replaces the config's
  whole, as ts does now.
- perl's `$client->{options}` still takes an assignment (F16). Since D20
  closed F16 in perl it holds a copy made at construction, so neither an
  assignment there nor a write inside it reaches a request, as both did in
  4.68.0, and `options_map()` copies the map the client reads. A
  construction test pins all three writes. The canonical release can make
  the slot read-only, as filed for py above, so the assignment fails where
  it now does nothing. *Filed 2026-12-11 from P4.*
  *Done in 5.0.0, 2026-12-22:* the slot is read-only, so an assignment there
  dies, and `options` returns a copy where `options_map` did; the root
  context refuses a new map as well.
- perl reads an empty `feature.idempotency.header` as a header named `''`
  in its idempotency feature and in its binary transfer alike, as php's
  transfer and java do, where ts reads it as the default `Idempotency-Key`.
  The port first made the transfer alone read it as the default, which left
  the transfer looking for a header the feature does not send; integration
  put the transfer back. Reading it as the default in both changes what an
  SDK that moves nothing does, so it waits for the canonical release with
  php's item above (R15). *Filed 2026-12-11 from P4.*
  *Done in 5.0.0, 2026-12-22:* the feature and the transfer both read an
  empty header as `Idempotency-Key`.
- rust's make-options differs from ts's in three places beyond the
  `server_var_required` code filed above, none made by its port, and each
  is what an SDK that moves nothing does, so each waits for the canonical
  release (R15). *Filed 2026-12-11 from P4.* An invalid option is refused
  as `options_invalid`, as in go, where ts raises struct's error.
  `auth_required` ends `pass "<auth path>": Value::Null` where ts ends
  `pass auth: null`, which is how a rust caller writes the pair, as go's
  `nil` and perl's `undef` are. And `server_var_required` writes
  `- pass <server path>: { "<name>": "..." }` where ts writes
  `— pass { server: { <name>: '...' } }`. The port places the chosen
  scheme's name at `auth.scheme` as ts does, where 4.75.0 placed it only
  where the auth option held a map, as rb, php and perl did; a generated
  config holds that map wherever it declares a scheme, so no generated SDK
  sees the difference. Four stay, each for a reason of the language.
  The options are a closed `Value` union that holds no function the
  pipeline calls, so a `utility` key is kept in `Utility.custom` and
  replaces no member, no `system.fetch` default is placed, since the
  transport chooses its own where the option is unset, and there is no
  `extend`. And a scheme that signs with a digest other than SHA-256 is
  refused as `hmac_digest`, as in c and cpp, since the vendored crypto
  carries SHA-256 alone.
  *Done in 5.0.0, 2026-12-22:* ts raises `options_invalid` too,
  `auth_required` ends `set auth.active to false`, and `server_var_required`
  is in ts's words. The four that stay, stay.
- rust's transfer, deciding whether a write is keyed, reads an empty
  `feature.idempotency.header` as a header named `''`, where ts, and rust's
  own idempotency feature, read it as the default `Idempotency-Key`, as
  php's transfer does. *Filed 2026-12-11 from P4.* Reading it as the
  default changes what an SDK that moves nothing does, so it waits for the
  canonical release with php's item above (R15).
  *Done in 5.0.0, 2026-12-22:* the transfer reads an empty header as
  `Idempotency-Key`.
- rust's `option()` returns a copy of the value the table holds, where
  ts's makes no copy (D14): generated code writes into maps it reads, as
  `prepare_headers` writes a call's headers into the map of the client's.
  *Filed 2026-12-11 from P4.* A map is copied on each read, so `headers`
  is copied once per call. Returning the table's own value, with a copy at
  each reader that writes, is cheaper, and a reader that forgets the copy
  changes every later request, so the port keeps the copy in the
  accessor.
  *Kept in 5.0.0, 2026-12-22:* by decision, the accessor keeps its copy.
- rust's root context still takes a write into its `options`, a public
  `RefCell` that a context built by hand needs. Since D20 closed F16 in
  rust it holds a copy made at construction, so no write into it reaches
  a request. In 4.75.0 the root context shared the client's map: a header
  written inside `headers` was sent and a replaced `base` was called,
  while a map assigned in place of the whole reached no request then
  either. `options_map()` copies the map the client reads, and the
  client's own map was private before. A construction test pins all three
  writes and fails on the first two against 4.75.0's templates; the
  field's doc comment says a write reaches no request. *Filed 2026-12-11
  from P4.*
  *Done in 5.0.0, 2026-12-22:* the field is the crate's own, so a caller can
  no longer write it; a context built by hand takes its options in
  `CtxSpec`, and `options()` returns a copy on a context as on the client.
- c's make-options differs from ts's in four places beyond the
  `server_var_required` code filed above, none of them made by its port.
  *Filed 2026-12-11 from P4.* Two change what an SDK that moves nothing
  does, so they wait for the canonical release (R15). An invalid option is
  refused as `options_invalid`, with struct's errors joined in its message,
  where ts raises struct's own error, as go does. And `server_var_required`
  writes `- pass` where ts writes `— pass`, as java and perl do. Two stay,
  each for a reason of the language or its library. `auth_required` ends
  `pass cmap(1, "<auth path>", v_null())`, and the server-variable refusal
  names `cmap(1, "<server path>", cmap(1, "<name>", v_str("...")))`, each
  nested at the option's path in the syntax a c caller writes, where ts
  writes `auth: null` and `{ server: { <name>: '...' } }`. And a scheme
  that signs with a digest other than SHA-256 is refused as `hmac_digest`,
  which ts has no need of, since c's vendored crypto carries SHA-256
  alone. c's options are a closed value union, so three slots of ts's have
  no counterpart, as before: a `utility` entry is kept in `custom`, since
  c's utility is a struct of functions with no member a value replaces;
  there is no `extend`, since a feature instance is not a value; and no
  `system.fetch` default is placed, since c has no runtime fetch, and the
  transport is its own where the option is unset.
  *Done in 5.0.0, 2026-12-22:* the two that waited are ts's: ts raises
  `options_invalid` too, and c's message is struct's errors alone, without
  the `invalid options: ` it began with; `server_var_required` is in ts's
  words. So is `auth_required`, which was among the two that stayed;
  `hmac_digest` and the three slots stay.
- c's `client->options` is a field of the client's struct and still takes
  an assignment (F16). Since D20 closed F16 in c it holds a copy made at
  construction, so neither an assignment there nor a write inside it
  reaches a request, as all three did in 4.75.0, and
  `sdk_options_map(client)` copies the map the client reads,
  `client->_options`. A construction test pins all three writes. c has no
  private member, so `_options` is the client's own by its name and the
  header's comment alone. The canonical release can drop the public
  field, so the assignment fails to compile where it now does nothing.
  *Filed 2026-12-11 from P4.*
  *Done in 5.0.0, 2026-12-22:* the field is gone, so an assignment fails to
  compile, and `sdk_options(client)` copies `_options` where
  `sdk_options_map` did.
- cpp's make-options differs from ts's in three places, none of them made
  by its port, and each is what an SDK that moves nothing does, so each
  waits for the canonical release (R15). *Filed 2026-12-11 from P4.* An
  invalid option is refused as `options_invalid`, as in go, where ts raises
  struct's error. `auth_required` ends `pass {"auth", Value(nullptr)}`
  where ts ends `pass auth: null`, which the generated construction test
  pins; it is how a cpp caller writes the pair, as perl's `=> undef` is. And
  `server_var_required`, coded as the item above says, writes `- pass` where
  ts writes `— pass`, as java and perl do, and names the map to pass in
  cpp's syntax. It merges `clean.keys` by index and falls back to the
  default on a fractional `limit.buffer`, as ts does. Four stay, each for a
  reason of the language. The options are a closed value union, so a
  `utility` entry is kept by name in `custom` rather than replacing a
  member, no `system.fetch` default is placed, since a `Value` holds no
  native function, and there is no `extend`, so `feature_unknown` names
  only the features the SDK generates. And a scheme that signs with a
  digest the vendored crypto lacks is refused as `hmac_digest`, as the
  target's `sign: digest` declares.
  *Done in 5.0.0, 2026-12-22:* ts raises `options_invalid` too, without the
  `<Name>SDK: invalid options: ` cpp's message began with, and
  `auth_required` and `server_var_required` are in ts's words. `clean.keys`
  replaces the configured list whole, and a fractional `limit.buffer` still
  reads as the default, as in ts. The four that stay, stay.
- cpp's `client->options` is a public member and still takes an assignment
  (F16). Since D20 closed F16 in cpp it holds a copy made at construction,
  so neither an assignment there nor a write inside it reaches a request.
  Before the port each of the three writes did: the member was the map the
  pipeline read, so a header added to its `headers` map and a replaced
  `base` went out on the next request, and the `secrets` feature read its
  credential's header, prefix and secret from it on each call; and the
  headers, credential and transport steps, and the base URL of the token
  exchange, read the member through `optionsMap()`, and `direct()` checked
  `allow.op` against it, so an assigned map without `allow` refused every
  direct call. `optionsMap()` copies the map the client reads, and the
  construction test pins all three writes. The canonical release can make
  the member a method, as ts's `options()` is, so the assignment fails to
  compile where it now does nothing. *Filed 2026-12-11 from P4.*
  *Done in 5.0.0, 2026-12-22:* the member is the method `options()`, which
  returns a copy, and `optionsMap()` is gone, so an assignment fails to
  compile. A context's member is private as well, read through its own
  `options()`, a copy.
- clojure's make-options differs from ts's in five places, none of them
  made by its port, and each is what an SDK that moves nothing does, so
  each waits for the canonical release (R15). *Filed 2026-12-16 from P4.*
  A caller's `clean.keys` list replaces the config's, as in go and php,
  where ts merges the two by index. `auth_required` ends
  `pass {"auth" nil}` where ts ends `pass auth: null`, which the generated
  construction test pins; it is how a clojure caller writes the pair,
  nested at the option's path, as perl's `=> undef` is. A server variable
  it cannot fill raises `IllegalArgumentException`, uncleaned and uncoded
  as ts's plain error is, so clojure is with ts, js and java in the item on
  `server_var_required` above; it writes `- pass` where ts writes
  `— pass`, as java and perl do, and names `{"server" {"<name>" "..."}}`
  in clojure's syntax. A `station` feature, which only a caller's `extend`
  atom can carry since clojure has no station port, keeps its sorted place
  in the order, where ts and the other targets put it just after `test`.
  And the constructor adds every `extend` atom after the features of the
  order, inactive ones included, where ts gives an active instance the
  place its name has in the order and adds the others only where active.
  Two stay, each for a reason of the language. A `utility` key replaces
  the member its camelCase name spells in kebab case, and any other is
  kept in `:custom`, since clojure's utility is a map of keyword members.
  And the JVM has no global `fetch`, so no `system.fetch` default is
  placed: the transport chooses its own where the option is unset.
  *Done in 5.0.0, 2026-12-22:* all five are ts's: ts replaces a caller's
  list whole too, `auth_required` ends `set auth.active to false`,
  `server_var_required` is coded, cleaned and in ts's words, `station` goes
  just after `test`, and an `extend` atom is added only where active, in its
  name's place. The two that stay, stay.
- clojure's idempotency feature reads an empty `feature.idempotency.header`
  as a header named `''`, as perl's does, where ts, and clojure's own
  binary transfer, read it as the default `Idempotency-Key`. *Filed
  2026-12-16 from P4.* Reading it as the default changes what an SDK that
  moves nothing does, so it waits for the canonical release with php's
  item above (R15).
  *Done in 5.0.0, 2026-12-22:* the feature reads an empty header as
  `Idempotency-Key`.
- clojure's `(:options client)` is an atom, and still takes a `reset!` or
  a write into the map it holds (F16). Since D20 closed F16 in clojure it
  holds a copy made at construction, so neither reaches a request, and
  `options-map` copies the map the client reads, `(:_options client)`.
  Before the port each of the three writes did: the pipeline read the
  atom's map, copying it on each call, so a header added to its `headers`
  map went out on the next request, a replaced `base` was called, and an
  assigned map without `allow` refused every `direct` call. A construction
  test pins all three writes, and fails on all three against 4.77.0's
  templates. The canonical release can drop the atom, so the assignment
  fails where it now does nothing. *Filed 2026-12-16 from P4.*
  *Done in 5.0.0, 2026-12-22:* the atom stays and refuses a change: `reset!`
  and `swap!` raise `IllegalStateException`, on it and on the root context's
  options. `options` replaces `options-map` (R44).
- swift's make-options differs from ts's in three places beyond the trap
  and the `server_var_required` code filed above, none of them made by its
  port, and each is what an SDK that moves nothing does, so each waits for
  the canonical release (R15). *Filed 2026-12-16 from P4.* An invalid
  option is refused as `options_invalid`, as in go, where ts raises
  struct's error. `server_var_required` writes `- pass` where ts writes
  `— pass`, as java and perl do. And a `utility` key replaces a member
  only for `fetcher` and `multipartBoundary`, keeping any other in
  `custom`, where ts replaces the member the key names: each member has a
  closure type of its own, so each needs a cast of its own, which waits
  for a change built where a swift toolchain compiles it. Three stay, each
  for a reason of the language. `auth_required` ends
  `pass options.entries["auth"] = .null`, and the server-variable refusal
  names `options.entries["server"] = .map(server)` with the variable set
  in it, each nested at the option's path in the syntax a swift caller
  writes, where ts writes `auth: null` and `{ server: { <name>: '...' } }`.
  No `system.fetch` default is placed, since swift has no runtime `fetch`
  to place, and the transport is its own where the option is unset. And a
  scheme that signs with a digest other than SHA-256 is refused as
  `hmac_digest`, as in c, cpp and rust, since the vendored crypto carries
  SHA-256 alone.
  *Done in 5.0.0, 2026-12-22:* the two that waited are ts's: ts raises
  `options_invalid` too, and `server_var_required` is in ts's words. So are
  the two messages that stayed: `auth_required` ends
  `set auth.active to false`, and the server-variable refusal names
  `server.variable` in ts's form. No `system.fetch` default, and
  `hmac_digest`, stay. *Deferred 2026-12-22:* a `utility` key still replaces
  a member only for `fetcher` and `multipartBoundary`.
- swift's root context still takes a write into its `options`, a public
  property that a context built by hand needs, and `getRootCtx()` hands it
  to any caller, where ts keeps its root context to the client. Since D20
  closed F16 in swift it holds a copy made at construction, as rust's
  does, so no write into it reaches a request. Before the port it held the
  client's own map: each call copied its headers from that map and read
  `base` through its parent context, so by the templates' code a header
  written inside `headers` and a replaced `base` were sent, and a map
  assigned in place of the whole sent its `base`. `optionsMap()` copied
  the client's map then too, and the client's own map was private. A
  construction test pins all three writes. The port was written without a
  swift toolchain, so neither that test nor the reading of the earlier
  templates has been run. *Filed 2026-12-16 from P4.*
  *Done in 5.0.0, 2026-12-22:* only the SDK assigns a context's `options`
  (`public internal(set)`). `getRootCtx()` still hands the root context out,
  holding a copy.
- lua's make-options differs from ts's in six places, none of them made
  by its port, and each stays for a reason of the language. *Filed
  2026-12-16 from P4.* A `utility` key replaces the member its camelCase
  name spells in snake case, and any other is kept in `custom`, as in php,
  since lua's utility members are snake case. The transport in
  `system.fetch` and the `extend` instances are held out of struct's
  clone, merge and validation, which make data of a table that carries
  functions, and are put back after. `extend` is consumed once its
  features are added: the options and the table drop it, since each
  instance holds its client and struct's clone has no cycle guard, so
  `options_map()` never shows it, where ts's `options()` does. No
  `system.fetch` default is placed, since lua has no runtime fetch: the
  fetcher falls back to its own transport where the option is unset, as
  rb's does. A scheme that signs with a digest the vendored crypto lacks
  is refused as `hmac_digest`, as in rust, c and cpp. And two messages
  are spelled in lua, each what a lua caller writes: `auth_required` ends
  `pass <auth path> = false`, as the item on `auth = false` above says,
  and a server variable it cannot fill is refused naming
  `{ server = { <name> = "..." } }`, at the option's path, where ts writes
  `{ server: { <name>: '...' } }`. That refusal is a plain error, uncoded
  and uncleaned, as ts's is, so lua is with ts, js and java in the item on
  `server_var_required` above. It merges `clean.keys` by index, falls back
  to the default on a fractional `limit.buffer`, and raises struct's own
  error, cleaned, on an invalid option, as ts does.
  *Done in 5.0.0, 2026-12-22:* the two messages are ts's words:
  `auth_required` ends `set auth.active to false`, and a server variable it
  cannot fill is `server_var_required`, coded and cleaned, naming
  `{ server: { variable: { <name>: '...' } } }` as ts does. A caller's list
  replaces the config's whole, as ts does now, and an invalid option is
  `options_invalid` in both. The other five stay, and `options()`, where
  `options_map()` was, still leaves `extend` out.
- lua reads an empty `feature.idempotency.header` as a header named `''`
  in its idempotency feature and in its binary transfer alike, as perl
  does, where ts reads it as the default `Idempotency-Key`. Reading it as
  the default changes what an SDK that moves nothing does, so it waits for
  the canonical release with php's item above (R15). *Filed 2026-12-16
  from P4.*
  *Done in 5.0.0, 2026-12-22:* the feature and the transfer both read an
  empty header as `Idempotency-Key`.
- lua's `client.options` is a field of the client's table and still takes
  an assignment (F16). Since D20 closed F16 in lua it holds a copy made at
  construction, so neither an assignment there nor a write inside it
  reaches a request, and `options_map()` copies the map the client reads.
  In 4.77.0 the field was the map the root context read: a header written
  inside its `headers`, a replaced `base` and a replaced `apikey` reached
  the next request, and clearing its `auth` sent no credential, which
  4.77.0's own secrets suite pinned as the one suppression lua could
  express. A map assigned in its place was what `direct()` read, so one
  without `allow` refused the call, and what every call took its headers
  from. A construction test pins a nested write, a replaced `base` and an
  assignment, and fails on 4.77.0's templates. `auth = false` at
  construction, which 4.77.0 read too, is the suppression now, and the
  secrets suite's two tests of it say so in their names. The canonical
  release can make the field read-only, as filed for py above, so the
  assignment fails where it now does nothing. *Filed 2026-12-16 from P4.*
  *Done in 5.0.0, 2026-12-22:* `client.options` is the method
  `client:options()`, which returns a copy, and an assignment raises an
  error, as a new map on the root context does, saying that the client's
  options are fixed at construction.
- lua removes a header from one call with `false`, since a table holds no
  nil, where ts removes one given as `null` (D21): `{ headers = {
  ["x-request-id"] = false } }`. It is how a lua caller writes the pair, as
  `auth = false` is, so it stays. *Filed 2026-12-16 from P4.*
  *Kept in 5.0.0, 2026-12-22:* as filed.
- csharp's make-options differs from ts's in three places beyond the
  `server_var_required` code filed above, none of them made by its port,
  and each is what an SDK that moves nothing does, so each waits for the
  canonical release (R15). *Filed 2026-12-16 from P4.* An invalid option
  whose message holds a value clean masks is refused as `options_invalid`,
  the SDK's own error carrying the masked message, where ts raises struct's
  error masked; one whose message holds nothing to mask is struct's own
  `InvalidOperationException`, as in ts. `auth_required` ends
  `pass ["auth"] = null` where ts ends `pass auth: null`, which the
  generated construction test pins; it is how a csharp caller writes the
  pair, as cpp's `{"auth", Value(nullptr)}` is. And `server_var_required`
  writes `- pass` where ts writes `— pass`, as java, perl, c and cpp do,
  and names the map to pass in csharp's syntax. The port places the chosen
  scheme's name at `auth.scheme` as ts does, where 4.77.0 placed it only
  where the auth option held a map, as rb, php and perl did; a generated
  config holds that map wherever it declares a scheme, so no generated SDK
  sees the difference. Two stay, each for a reason of the language. A
  `utility` key that names no member of the `Utility` class, or whose value
  is not that member's delegate type, is kept in `Utility.Custom`, since
  the class has no open set of members to add one to, as ts's object has.
  And no `system.fetch` default is placed, since .NET has no runtime fetch
  function: the fetcher sends with an `HttpClient` of its own where the
  option is unset.
  *Done in 5.0.0, 2026-12-22:* every invalid option is `options_invalid`,
  its message cleaned, `auth_required` ends `set auth.active to false`, and
  `server_var_required` is in ts's words. The two that stay, stay.
- csharp's root context still takes a write into its `Options`, a public
  field that a context built by hand needs, and `GetRootCtx()` hands that
  context to any caller (F16). Since D20 closed F16 in csharp it holds a
  copy made at construction, so no write into it reaches a request. In
  4.77.0 it was the map the client read: a header written inside `headers`
  was sent and a replaced `base` was called, by `Direct()` and by an
  operation's steps alike, and a map assigned in place of the whole reached
  every context made after it, so an operation's steps refused each method,
  that map holding no `allow`. `OptionsMap()` copies the map the client
  reads, as it did. The construction test pins all three writes, each sent
  both ways, and the same writes, spelled for 4.77.0's templates, reach a
  request there. The canonical release can close the field to callers, so
  the assignment fails to compile where it now does nothing. *Filed
  2026-12-16 from P4.*
  *Done in 5.0.0, 2026-12-22:* the setter of `Options` is `internal`, so
  only the SDK assigns it, and the generated project lets its tests,
  `<Name>SDKTest`, reach internal members (`InternalsVisibleTo`), which is
  accepted. `GetRootCtx()` still hands the context out, holding a copy.
- ocaml's make-options differs from ts's in five places, none of them made
  by its port. *Filed 2026-12-16 from P4.* Two change what an SDK that
  moves nothing does, so they wait for the canonical release (R15). A
  caller's `clean.keys` list replaces the config's, as in go and php,
  where ts merges the two by index. And a server variable it cannot fill
  is coded `server_var_required`, as in go (the item above on ts, js and
  java), with a message that writes `- pass ~server:[("<name>", "...")]`
  where ts writes `— pass { server: { <name>: '...' } }`. That is a
  labelled argument no constructor of the SDK takes, since
  `Sdk_client.make` takes one options value, so a caller who copies it
  gets a type error; the port puts the option's path in it and changes
  nothing else. Three stay, each for a reason of the language.
  `auth_required` ends `pass ("<auth path>", Null)`, nested at the
  option's path, which is how an ocaml caller writes the pair, as perl's
  `=> undef` is. The options are a closed value union whose one function
  shape is struct's injector, so a `utility` entry is kept in `u_custom`
  and replaces no member, no `system.fetch` default is placed, since
  there is no platform fetch and the transport is its own where the
  option is unset, and there is no `extend`, so `feature_unknown` names
  only the features the SDK generates. And a scheme that signs with a
  digest other than SHA-256 is refused as `hmac_digest`, as in rust, c
  and cpp, since the vendored crypto carries SHA-256 alone. As ts does, it
  refuses an invalid option with struct's own error, cleaned, falls back
  to the default on a fractional `limit.buffer`, and places the chosen
  scheme's name at `auth.scheme`, where 4.77.0 placed it only where the
  auth option held a map; a generated config holds that map wherever it
  declares a scheme, so no generated SDK sees the difference.
  *Done in 5.0.0, 2026-12-22:* the two that waited are closed: ts replaces
  a caller's list whole too, and `server_var_required` writes `— pass` and
  names a value `Sdk_client.make` takes,
  `jo [("server", jo [("variable", jo [("<name>", Str "...")])])]`.
  `auth_required`, among the three that stayed, ends
  `set auth.active to false`; the other two stay.
- ocaml's `client.cl_options` and the root context's `c_options` are
  mutable fields of their records, and both still take an assignment
  (F16). Since D20 closed F16 in ocaml each holds a copy made at
  construction, so neither an assignment there nor a write inside either
  reaches a request. In 4.77.0 a header added inside `headers` and a
  replaced `base` went out on the next request through either; a map
  without `allow` assigned to `cl_options` in place of the whole refused
  every `direct()` call, whose `allow.op` check read it, as cpp's did,
  while one assigned to the root context's reached no request.
  `Sdk_helpers.client_options_map` copies the map the client reads,
  `cl_held`, which the record's comment names as the client's own: a
  record field cannot be private short of making the type abstract. A
  construction test pins the three writes on each and fails on the first
  against 4.77.0's templates. The canonical release can make the fields
  immutable, or the record abstract, so the assignment fails to compile
  where it now does nothing. *Filed 2026-12-16 from P4.*
  *Done in 5.0.0, 2026-12-22:* `cl_options` is gone and `c_options` is
  immutable, so an assignment fails to compile, and
  `Sdk_helpers.client_options` copies `cl_held` where `client_options_map`
  did.
- ocaml reads an empty `feature.idempotency.header` as a header named
  `''` in its idempotency feature and in the retry feature's test of
  whether a streamed write may be sent again alike, as perl does, where
  ts reads it as the default `Idempotency-Key` in both; ts's test sits in
  its transfer utility. Reading it as the default changes what an SDK
  that moves nothing does, so it waits for the canonical release with
  php's item above (R15). *Filed 2026-12-16 from P4.*
  *Done in 5.0.0, 2026-12-22:* the feature and the retry feature's test both
  read an empty header as `Idempotency-Key`.
- kotlin's make-options and readers differ from ts's in six places beyond
  the `server_var_required` code filed above, none of them made by its
  port. *Filed 2026-12-16 from P4.* Three change what an SDK that moves
  nothing does, so they wait for the canonical release (R15). An invalid
  option is refused as `options_invalid`, with struct's message cleaned,
  where ts raises struct's own error, as go, rust, c and cpp do.
  `server_var_required` writes `- pass` where ts writes `— pass`, as java,
  perl, c and cpp do. And the raw codec truncates a fractional
  `limit.buffer`, as go's `readWithin` does, where ts, and kotlin's own
  bound on a stream body, fall back to the default. Three stay, each for a
  reason of the language. `auth_required` ends `pass "auth" to null`, and
  the server-variable refusal names `"server" to mapOf("<name>" to "...")`,
  each nested at the option's path in the syntax a kotlin caller writes,
  where ts writes `auth: null` and `{ server: { <name>: '...' } }`. A
  `utility` key replaces the member of the utility class its name spells,
  found by reflection, and any other is kept in `custom`, since the
  utility is a class with declared members. And no `system.fetch` default
  is placed, since kotlin has no runtime `fetch`: the transport chooses
  its own where the option is unset. It merges the `clean` settings as ts
  does.
  *Done in 5.0.0, 2026-12-22:* the three that waited are ts's: ts raises
  `options_invalid` too, `server_var_required` is in ts's words, and the raw
  codec reads a fractional `limit.buffer` as unset. Of the three that
  stayed, the first is ts's now: `auth_required` ends
  `set auth.active to false`, and the server-variable refusal names
  `server.variable` as ts does. The `utility` reflection and no
  `system.fetch` default stay.
- kotlin's transfer, deciding whether a write is keyed, reads an empty
  `feature.idempotency.header` as a header named `''`, where ts, and
  kotlin's own idempotency feature, read it as the default
  `Idempotency-Key`, as php's and rust's transfers do. *Filed 2026-12-16
  from P4.* Reading it as the default changes what an SDK that moves
  nothing does, so it waits for the canonical release with php's item
  above (R15).
  *Done in 5.0.0, 2026-12-22:* the transfer reads an empty header as
  `Idempotency-Key`.
- kotlin's root context still takes a write into its `options`, a public
  `var` that a context built by hand needs, and `getRootCtx()` hands that
  context to any caller, where ts's `_rootctx` is private by convention.
  So the root context holds a copy made at construction, where ts's holds
  the map its table is read from, and since D20 closed F16 in kotlin no
  write into it reaches a request. Before the port the root context shared
  the client's map: a header written inside `headers` was sent and a
  replaced `base` was called, by `direct()` and an entity operation alike.
  A map assigned in place of the whole reached no request through
  `direct()`, but each later entity operation read its base, path and
  permissions from it: one without `allow` refused every operation with
  `point_op_allow`, and one with another `base` sent every operation
  there, with the client's own headers. `optionsMap()` copies the map the
  client reads, which only the generated client class can reach. A
  construction test pins all three writes through `direct()`, as its
  siblings do, and fails on the first two against the templates before
  the port. *Filed 2026-12-16 from P4.* The canonical release can make the
  field read-only outside the SDK, so an assignment fails to compile where
  it now does nothing.
  *Done in 5.0.0, 2026-12-22:* the setter is `internal`, so only the SDK
  assigns a context's `options`, and the client's own map is private where
  it was `protected`.
- elixir's make-options differs from ts's in three places, none of them
  made by its port, and each is what an SDK that moves nothing does, so
  each waits for the canonical release (R15). *Filed 2026-12-16 from P4.*
  A caller's `clean.keys` list replaces the config's, as in go and php,
  where ts merges the two by index. `auth_required` ends
  `pass %{"<auth path>" => nil}`, nested at the option's path, where ts
  ends `pass auth: null`, which the generated construction test pins; it
  is how an elixir caller writes the pair, as perl's `=> undef` is. And a
  server variable it cannot fill is refused as `server_var_required`, as
  the item above has go, c, cpp, csharp, kotlin, perl and rust do, writing
  `- pass` where ts writes `— pass`, as java and perl do, and naming the
  map to pass in elixir's syntax. It falls back to the default on a
  fractional `limit.buffer`, reads an empty `feature.idempotency.header`
  as the default `Idempotency-Key` in its idempotency feature and its
  binary transfer alike, and raises struct's own error, cleaned, on an
  invalid option, as ts does. Two stay, each for a reason of the language.
  A `utility` key replaces the member its camelCase name spells in snake
  case, and any other is kept in `custom`, as in php, since elixir's
  utility members are snake case. And no `system.fetch` default is
  placed, since elixir has no runtime `fetch`: the transport, on
  `:httpc`, is its own where the option is unset.
  *Done in 5.0.0, 2026-12-22:* ts replaces a caller's list whole too,
  `auth_required` ends `set auth.active to false`, and `server_var_required`
  writes `— pass` and names ts's map in elixir's syntax,
  `%{"server" => %{"variable" => %{"<name>" => "..."}}}`. An invalid option
  is `options_invalid` in both. The two that stay, stay.
- elixir's client is one of struct's map nodes, which take a write in
  place, so its `"options"` key still takes one (F16): a new map set
  there, or a write inside the map it holds. Since D20 closed F16 in
  elixir the key holds a copy made at construction, so no such write
  reaches a request. Before the port each of the three did: a header
  written inside its `headers` was sent, a replaced `base` was called, and
  a map set in place of the whole reached `direct()`, which checked
  `allow.op` against it and refused every call when the map held no
  `allow`. `options_map/1`, and `Helpers.opts_map/1` beside it, copy the
  map the client reads, `"_options"`, which is the client's own by its
  name alone, as c's `_options` is. A construction test pins all three
  writes and fails against 4.77.0's templates. The canonical release can
  drop the key, so a read of it fails where a write now does nothing.
  *Filed 2026-12-16 from P4.*
  *Done in 5.0.0, 2026-12-22:* the client holds no `"options"` key, and
  `options/1` copies `"_options"` where `options_map/1` did;
  `Helpers.opts_map/1` is gone. *Kept in 5.0.0, 2026-12-22:* by decision, a
  write into `"_options"`, or into the root context's copy, is a documented
  limit: a struct map node takes any write, as the generated client says
  where it stores them.
- scala's make-options differs from ts's in four places, none of them made
  by its port, and each is what an SDK that moves nothing does, so each
  waits for the canonical release (R15). *Filed 2026-12-16 from P4.* An
  invalid option is refused as `options_invalid`, with struct's error
  cleaned in its message, as in go, where ts raises struct's own error.
  `auth_required` ends `pass options.put("<auth path>", null)` where ts ends
  `pass auth: null`, which is how a scala caller sets the pair in the java
  map the constructor takes, as perl's `=> undef` is. A server variable it
  cannot fill is coded `server_var_required`, as in the targets the item on
  that code above names, and the message writes `- pass` where ts writes
  `— pass`, as java and perl do, naming the map in the same syntax:
  `options.put("<server path>", java.util.Map.of("<name>", "..."))`. And a
  caller's bare stream is read into memory within `limit.buffer` truncated
  to a whole number (`utility/Media.scala`), where ts, and scala's own raw
  codec, read a fractional value as unset and allow the default. The port
  places the chosen scheme's name at `auth.scheme` as ts does, where 4.77.0
  placed it only where the auth option held a map; a generated config holds
  that map wherever it declares a scheme, so no generated SDK sees the
  difference. It merges `clean.keys` by index, as ts does, and validates
  against the spec less the optional entries the options leave out, as ts
  does, which an earlier fix to the file had dropped without a word. Two
  stay, each for a reason of the language. A `utility` key replaces the
  member of that name, found by reflection, where the value has the
  member's type, and any other is kept in `custom`, since scala's utility
  is a class with declared members, as php's is. And no `system.fetch`
  default is placed, since the JVM has no global `fetch`: the transport is
  its own where the option is unset.
  *Done in 5.0.0, 2026-12-22:* all four are ts's: ts raises
  `options_invalid` too, `auth_required` ends `set auth.active to false`,
  `server_var_required` is in ts's words, and `utility/Media.scala` reads a
  fractional `limit.buffer` as unset. The two that stay, stay.
- scala's root context still takes a write into its `options`, a public
  `var` of the `Context` that `getRootCtx()` hands any caller. Since D20
  closed F16 in scala it holds a copy made at construction, so no write
  into it reaches a request. In 4.77.0 the root context shared the
  client's map: a header written inside `headers` was sent and a replaced
  `base` was called, and `optionsMap()` showed both, while a map assigned
  in place of the whole reached no request then either. `optionsMap()`
  copies the map the client reads, and a construction test pins all three
  writes; the same three, run against an SDK 4.77.0 generated, sent the
  header and called the new base. The client's own map is a `protected
  var`, as java's is: the table holds the maps inside it, so a subclass
  that writes inside one, such as a header added to its `headers`, still
  reaches a request, as a write inside ts's `_options` does, and one that
  assigns it a new map changes what `optionsMap()` copies and no request.
  The canonical release can make the member private, so the assignment
  fails to compile where it now does nothing. *Filed 2026-12-16 from P4.*
  *Kept in 5.0.0, 2026-12-22:* by decision, `Context.options` stays public,
  as java's does, and the root context holds a copy. *Done in 5.0.0,
  2026-12-22:* the client's own map is private, `_options`, where it was the
  `protected var` `options`, and `options()` replaces `optionsMap()` (R44).
- zig's make-options differs from ts's in two places, none of them made by
  its port, and each is what an SDK that moves nothing does, so each waits
  for the canonical release (R15). *Filed 2026-12-16 from P4.* An invalid
  option is refused as `options_invalid`, as in go, where ts raises
  struct's error. And `server_var_required`, coded as the item above says,
  writes `- pass` where ts writes `— pass`, as java, perl, c and cpp do. It
  merges `clean.keys` by index and falls back to the default on a
  fractional `limit.buffer`, as ts does, and its crypto carries both
  digests the generator accepts, so it needs no `hmac_digest`. Five stay,
  each for a reason of the language. `auth_required` ends
  `pass .auth = null` where ts ends `pass auth: null`, and the
  server-variable refusal names `.server = .{ .<name> = "..." }`, each
  nested at the option's path in the syntax a zig caller writes. The
  options are a closed value union, so a `utility` entry is kept by name in
  `custom` rather than replacing a member, and no `system.fetch` default is
  placed, since a `Value` holds no native function. There is no `extend`
  option: the features a caller adds are the second argument of
  `new_with`, and `feature_unknown` accepts their names as ts accepts those
  in `extend`. And `feature_options` leaves out a key whose value is null,
  where ts keeps it, since an absent key reads as null in the same union,
  so no feature tells the two apart.
  *Done in 5.0.0, 2026-12-22:* both are closed: ts raises
  `options_invalid` too, and `server_var_required` writes `— pass`, naming
  `.server = .{ .variable = .{ .<name> = "..." } }`. `auth_required`, among
  the five that stayed, ends `set auth.active to false`; the other four
  stay.
- zig's `option()` returns a copy of the value the table holds, as rust's
  does, where ts's makes no copy (D14): generated code writes into maps it
  reads, as the headers step writes a call's headers into the map of the
  client's. *Filed 2026-12-16 from P4.* `held()` returns the table's own
  value, and the readers that only inspect one take it: the auth step, the
  `allow` checks, the feature order and the `hmac` and `secrets` features.
  A reader that writes into what `held()` gives changes every later
  request, so a new reader takes `option()` unless it only inspects.
  *Kept in 5.0.0, 2026-12-22:* by decision, the accessor keeps its copy, as
  rust's does.
- zig's `client.options` is a field of the client's struct and still takes
  an assignment (F16). Since D20 closed F16 in zig it holds a copy made at
  construction, as the root context's `options` does, so neither an
  assignment there nor a write inside either reaches a request, and
  `options_map()` copies the map the client reads, `sdkOptions`. Before
  the port each of the three writes did: the field was the map the
  pipeline read, shared with the root context, so a header added to its
  `headers` map and a replaced `base` went out on the next request; and
  the headers step read the field through `options_map()`, and `direct()`
  read it for its base URL and `allow` lists, so an assigned map reached
  the next request too. A construction test pins all three writes, in the
  client's options and the root context's. zig has no private field, so
  `sdkOptions` is the client's own by its comment, and by the capital
  letter no entity accessor is spelled with. The canonical release can
  drop the public field, so the assignment fails to compile where it now
  does nothing. *Filed 2026-12-16 from P4.*
  *Done in 5.0.0, 2026-12-22:* the field is gone, so an assignment fails to
  compile, and `options()` copies `sdkOptions` where `options_map()` did;
  `new` and `new_with` take `options_in`.
- **Station lost its credential delivery from 4.67.0.** Its feature wrote
  the credential placeholder, the profile's base and its allowlist into a
  client's options from `init`, and from 4.67.0 every SDK reads its
  options once, before its features start, so none of the three took
  effect: no credential reached the wire while station reported it
  bound, and a resident key went out raw while station reported it
  hoisted. Station's fixtures pin a generator from before 4.67.0, so its
  suites passed. 5.0.0 adds refusals at construction, and breaks php's
  write into its read-only options and cpp's payload, which reads
  `options` as a field. Not a P4 item: R45 to R47 settled it, and
  station's rework carries it. *Found 2026-12-23 at P8.*

## 13. Risks

- **Twenty targets.** P4 is mechanical and wide. The moved-options lane is
  what makes a missed read fail here and not in a consumer's SDK.
- **One release moves every key.** By ruling R7 there is no period in
  which an old key and its new one both work, so the generator, the
  corpus, the scaffold, the packs, station and each regenerated SDK move
  in one window. Three things bound it. A project whose materialised
  corpus predates the release still runs it (D36). A packaged target that
  has not adopted the table is refused by name, and never generated wrong
  (D39). A caller's old key fails at construction with the new key in the
  message, and never passes unread.
- **An old key inside an open map.** The refusal reads declared paths, so
  it cannot see a key inside a map the spec leaves open. `feature.test.net`
  is the one such map whose keys change, and P6 gives it a declared shape.
  A feature that declares `strict: false` has the same exposure; none of
  the twenty bundled features does.
- **The struct ports differ on null.** The table is built with each port's
  own `getpath`, and `ts/test/structnull.test.ts` characterises how the
  ports differ on a null. The corpus sections pin the table's behaviour
  for an absent, a null and an empty option in each target with a runner.
- **Two names for one thing, twice.** An option's id differs from its path
  only where a project renames it, and documents print paths only. A
  feature's source keys differ from its canonical names wherever section
  8.4 renames one, and the two meet in one place, the feature's model.
- **A project's own templates.** A project that keeps edited copies of a
  target's templates has its copies merged with each change. A line the
  project wrote itself that reads an old key by a literal reads nothing
  after P6, and the migration page says so.
- **The fleet.** A generated runner skips a corpus section its project
  does not have yet, as the standing rule requires.
- **Other tracks add options while this plan is built.** #579, now
  merged, the HMAC release, merged as #596 on 2026-12-04, and the binary
  feature, in review as #557 and #606, add options on today's
  declarations, and #595 added a refusal (section 3.7). #579's become
  records in P1 (R14). An option added after P1 is a record from the
  start, and one added before it is one more key for P1 to convert and P6
  to move. The binary feature shows the cost of a track the plan does not
  see: it was open before the plan was drafted and was found only after
  the plan merged.
- **Test mode changes meaning for one option.** Under D40 a client built
  with `test.active` alone answers from the mock and not the network. P6
  is a major, and the migration page says so.
- **sdkgen releases published before the cap.** *Added 2026-12-09 by
  R29.* Their peer range on apidef has no upper bound, so a project that
  installs apidef's next major beneath one of them generates an SDK from
  a model with no `security`. That SDK sends its key as
  `Authorization: Bearer`, without an error, and without the refusal even
  where the project requires a credential (the D33 note's C2.7). The cap
  of section 11 reaches only the releases after it. P7's release and
  apidef's major each carry an upgrade note saying that the two packages
  move together.

## 14. Open points

*Amended 2026-12-22.* Both points below are settled for the bundled
targets; the second waits on the language pack's port for the packs.

- **Lists and integers in every port.** *Settled in P6.* Every bundled
  target reads `allow.method`, `allow.op`, `clean.keys` and
  `clean.values` as lists and `clean.hint` and `clean.min` as integers,
  and refuses the earlier string forms with `option_retyped`, naming the
  form to pass. No port needed the strings: zig and ocaml, which split a
  comma string, now trim each listed name as ts does.
  `docs/explanation/secret-redaction.md` says so.
- **Three retirements wait on a check.** *Settled in P6 for the bundled
  targets and the infrastructure pack.* No bundled target and neither
  target of the infrastructure pack reads `entity`, `test.entity` or
  `auth.in` from a client's options, and a client that sets one is
  refused with `option_retired`. The language pack's port to 5.0.0 (P8)
  is checked for the same before it releases, since its 0.12.0 still
  read `auth.in`.

*Amended 2026-12-09.* Four points left this list. P1 settled the keys of
a feature's option block (D4), as its *As built* note says. The binding of
PayConex's two schemes is its project's to write (R34), in 5.0.0 (R35).
The design note of D33 was put to the maintainer and ruled (R29 to R38).
How the records spell a requirement that any one of several sets
satisfies is the one switch no record takes over (R37).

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
