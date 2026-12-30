# Design note: credentials as scheme kinds (D33)

Status: **ruled** on Q1 to Q9 (2026-12-09), which are R29 to R37 of
`docs/design/sdk-options-plan.md`, and on when `hmac_inactive` moves
(C8.4), which is R38, and amended on 2026-12-10 by R39, which puts first
the set that holds the scheme apidef 8 names primary (C2.2). Proposed on
2026-12-04, for the maintainer before P7 writes any target, as that
plan's D33 requires, and put in two parts (section 4). Nothing here is
implemented. It works under the plan's D23 to D32 and rulings R8, R9,
R11, R16, R17 and R28, beside the HMAC note
(`docs/design/payconex-hmac.md`) and its rulings H1 to H5. First read
against sdkgen at 5abc5c1c, the HMAC work in review as #596 at 191db509,
and apidef `main` at 3edaf0d (8.38.0). Read again on 2026-12-09 against
sdkgen `main` at 1c034f7f (4.65.0), where #596 merged on 2026-12-04, and
apidef `main` at 519deadf (8.40.0), and every citation below is to those.
Paths are relative to the sdkgen root unless a repository is named, and
`tm/` is `ts/project/.sdk/tm/`. C is a decision of this note and Q a
question of section 4; D, F, P, R and S are the plan's, H the HMAC
note's, and PayConex D13 is `docs/design/payconex-review-plan.md`'s.

## 1. Where P7 starts

- apidef publishes one **primary** scheme, `main.kit.info.security`
  (`{scheme, type, in, name, prefix}`), the other requirement sets as
  `security.alternatives`, a first set of several schemes among them, and
  one `security.exchange` from the primary's flow (`resolveSecurity`,
  `otherSchemeSets` and `declaredExchange` in apidef's
  `ts/src/transform/top.ts`, matched by `go/transform_top.go`). Since
  8.39.0 it also records what the definition says of each operation's
  credential, `cr` on each point (`required`, `optional`, `none` or
  `unspecified`), counted in `main.kit.info.credential`. Which scheme an
  operation asked for is not kept.
- #596, merged on 2026-12-04, lists the primary and each alternative of
  one scheme (`declaredSchemes`, `ts/src/helpers/facts.ts`), gives each a
  kind, `basic`, `key` or `hmac` (`schemes` in `ts/model/fact.aontu`), and
  picks one at construction (`authScheme` in
  `tm/ts/src/utility/MakeOptionsUtility.ts`). Every scheme reads `apikey`,
  and `secret` where it has a second slot.
- Since 4.63.0 the refusal at construction is the project's to ask for
  (R28): it runs only where the project sets
  `main.kit.config.auth.required: true`, which
  `main.kit.fact.auth.required` records. A scheme's `fact.needs` lists the
  options it reads, and its `fact.credential`, the options construction is
  refused without, is `needs` with the requirement on and empty without
  it; `main.kit.fact.auth` holds both for the primary. A `401` or `403` to
  a call the auth step marks as sent without them ends by naming those of
  `needs` left unset (`ctx.out.credential`).
- P1 makes `apikey` and `secret` records (D7, D26). P6 gives each kind
  its role records and binds them (R35), and renames #596's `key` (R17,
  R27). P7 adds sets, alternatives and the exchange kinds, as a 5.x minor
  that needs apidef's next major (S5, R29).

## 2. Decisions

### C1. A scheme and its binding in the model

- **C1.1 Facts.** Each scheme a set names is an entry of
  `main.kit.fact.schemes`, #596's list. Its `kind` takes the values of
  C1.2; it gains `slot` (each slot of the kind, and the id of the record
  bound to it) and `exchange`; and it loses `primary`, `needs` and
  `credential`, which move to the sets. A new fact, `main.kit.fact.sets`,
  is the requirement in declared order: each set's name (C5), its
  schemes, the ids it binds (`option`, which takes over from `needs`) and
  `credential`, which is `option` where the project requires a credential
  and empty otherwise (C8.5). The generated config carries both, as
  `configScheme` (`ts/src/utility.ts`) carries `schemes` today. For
  apidef's `two-scheme-first-entry` row of `test/security.tsv`, less its
  third set and with no requirement set:

```aontu
main: kit: fact: {
  schemes: [
    { scheme: 'api_email', kind: 'apikey', in: 'header',
      name: 'X-Auth-Email', prefix: '', slot: { key: 'apiemail' } },
    { scheme: 'api_key', kind: 'apikey', in: 'header',
      name: 'X-Auth-Key', prefix: '', slot: { key: 'apikey' } },
    { scheme: 'api_token', kind: 'bearer', in: 'header',
      name: 'Authorization', prefix: 'Bearer', slot: { token: 'token' } },
  ]
  sets: [
    { name: 'api_email+api_key', scheme: ['api_email', 'api_key'],
      option: ['apiemail', 'apikey'], credential: [] },
    { name: 'api_token', scheme: ['api_token'], option: ['token'],
      credential: [] },
  ]
}
```

- **C1.2 Kind.** A rule in `ts/model/fact.aontu`, in place of #596's
  three-way `kind`:

| Declared | Kind |
| --- | --- |
| `apiKey` | `apikey` |
| `http` with `basic`, or with `bearer` | `basic`, or `bearer` |
| `oauth2` whose exchange has the client-credentials grant | `client` |
| `oauth2` whose exchange has the refresh grant | `refresh` |
| any other `oauth2`, and `openIdConnect` | `bearer` |
| `hmac`, from the guide (H2) | `hmac` |
| `mutualTLS`, or `http` with another word | none |

  The heuristic exchange of apidef's `findAuthExchange` has no grant and
  decides no kind: it stays a default of the `secrets` feature's exchange,
  which the project switches on, as `resolveAuthExchange` passes it today.
  apidef publishes no refresh grant (C2.3), so no scheme is `refresh` in
  P7, and a refresh token reaches the feature as today, through the
  `refresh` record (D26). A set holding a scheme with no kind is dropped,
  with a warning at generation; where none remains, the SDK declares no
  security, and the warning says so.
- **C1.3 Default binding.** The only scheme of its kind binds D23's role
  records. Where several share a kind, each binds a record derived from
  its declared name (D25): lower-cased, letters and digits only, and
  `.<slot>` after it where the kind has two slots or more. A derived record
  has `secret: true`, `group: credential` and a `desc` naming its scheme.
  The count covers every scheme declared, in every set, sent yet or not
  (C7.4). Where two schemes would bind one id, one bound to a role record
  keeps it, else the first in declared order, and each other takes `2`,
  `3` and up after the part its name gives (`apikey2`, `client2.id`),
  with a warning at generation naming them and `bind` (C1.4), as
  `guardModelNames` suffixes an entity name: sharing is written, never
  inferred. A rule cannot count across a list in aontu 0.76.3, so this is
  computed in `ts/src/helpers/facts.ts` beside `serverNames`, and this
  note records the workaround.
- **C1.4 A project's binding.** D30's place, `main.kit.config.auth`,
  gains `bind` (R30): a scheme's declared name, a slot, and the id of the
  record the slot reads. It lands at P6, with the role records (C7.3).

```aontu
main: kit: config: auth: bind: {
  basicAuth: { user: 'key.id', pass: 'key.secret' }
}
```

  Two schemes may bind one record (D24), and a record nothing reads after
  binding is off (D26). D6's one function refuses, in `bind`, an
  undeclared scheme or slot and an id naming no active `` `$STRING` ``
  record, each a line the project wrote. The map is not called `scheme`,
  which would read as the default of the option `auth.scheme`.
- **C1.5 Placement.** Each entry carries its own `in`, `name` and
  `prefix`, and `PrepareAuth` places each scheme of the chosen set as its
  entry says, from the generated table. So the `scheme_placement` refusal
  of `authScheme` goes: it refuses a chosen scheme that does not sign and
  places its credential elsewhere than the primary does, since
  `PrepareAuth` places one only there. The 4.x keys `basic`, `in`, `name`
  and `prefix` of `main.kit.config.auth` keep correcting the first set
  where it has one scheme. Another scheme is corrected in the guide (D30),
  which refuses to redeclare a definition's scheme
  (`guideDeclarationErrors`), as now.

### C2. What apidef publishes (D32)

- **C2.1 Shape.** In apidef's next major (R29), two keys replace
  `security`, its `alternatives` and its `exchange`, in
  `model/apidef.aontu` and its two mirrors:

```aontu
main: kit: info: {
  scheme?: &: {             # Each scheme a set names, by declared name.
    type: string            # The OpenAPI type, or hmac.
    http?: string           # An http type's scheme word, lower case.
    in?: string, name?: string, prefix?: string
    hmac?: top              # As %security-scheme declares it today.
    exchange?: {            # How a client refreshes a token for this scheme.
      grant?: string, method: string, response: string, request?: string
      scope?: string, path?: string, url?: string
    }
  }
  requirement?: [ &: [ &: string ] ]  # The sets, in declared order.
}
```

- **C2.2 Order.** *Amended 2026-12-10 by R39.* The set that holds the
  primary scheme, as `primaryScheme` names it, the one scheme apidef 8
  describes, comes first, and a set that holds it alone comes before one
  that pairs it with another, so that a consumer that falls back to the
  first set sends what it sent before. The rest keep their place as
  `otherSchemeSets` reads the sets: each operation's list, paths sorted, a
  set's first appearance deciding its place, else the definition's list.
  A guide scheme marked `primary` comes first, and the rest follow as
  `withGuideSecurity` places them. As proposed, the item began "As
  `otherSchemeSets` reads the sets", with no place kept for the primary.
  Building the major found that this order put another set first in some
  definitions, a Cloudflare-like one among them. Names within a set
  stay sorted (`schemeSet`). An empty set, which makes security optional
  for an operation, stays out of the requirement: since 8.39.0 apidef
  records it on the operation instead, as `cr: optional`, which sdkgen
  reads as the point's `credential` (`pointCredential`,
  `ts/src/helpers/quickstart.ts`).
- **C2.3 Exchange.** A scheme's declared client-credentials flow is its
  own `exchange`, read as `declaredExchange` reads the primary's. The
  heuristic exchange goes to the scheme `resolveSecurity` would name
  primary, so what reaches the feature does not move where no guide
  displaces that scheme. Where a guide does, the exchange stays with its
  scheme. Today both ports attach the one exchange after
  `withGuideSecurity`, so a guide's primary carries the exchange of the
  scheme it displaced (`ts/src/transform/top.ts:135` to `145`,
  `go/transform_top.go:83` to `97`). apidef pins that in the
  `exchange-stays-on-security` row of `test/guide-security.tsv`, added on
  2026-12-03 with the guide's schemes, where an `hmac` primary carries
  `bearerAuth`'s heuristic exchange; the change gives it to `bearerAuth`.
  No refresh flow is read; a definition's `refreshUrl` waits.
- **C2.4 The HTTP word.** `describeScheme` gives every `http` scheme that
  is not Basic the prefix `Bearer`, so a `digest` scheme reads as bearer,
  and #596's kind rule recovers Basic from the prefix. `http` ends both.
- **C2.5 Servers.** A guide server's `scheme` takes a set's name (C5.1),
  which apidef's `guideDeclarationErrors` refuses today unless it is one
  scheme, and which sdkgen's `serverNames` (`ts/src/helpers/facts.ts`)
  then checks against the sets where it checks the schemes today.
- **C2.6 Order of work.** TypeScript, then `go/transform_top.go`, the
  shared fixtures (`test/security.tsv`, `test/guide-security.tsv` with its
  `exchange-stays-on-security` row, `test/client-credentials.tsv`,
  `test/auth-exchange.tsv`), the mirrors (`make sync-model`) and the
  goldens of `apidef-validate`, released as apidef's next major, 9.0.0 on
  npm, with the Go module as apidef releases it. P7's sdkgen release
  floors on that major and, for any component still reading
  `main.kit.info.security`, a pack's or a project's, derives it from the
  new keys in one generation-time helper, as apidef's ADR-003 asks of a
  consumer, until the packs move (P8).
- **C2.7 Compatibility.** apidef's ADR-003 allows no second
  representation of a fact and gates a model change by the consumer's
  floor. sdkgen's peer range, `>=8.25.0` in `ts/package.json`, has no
  upper bound, so a published sdkgen takes the new apidef and finds no
  `security`. Its `main.kit.derive.auth` then sends an `apikey` as
  `Authorization: Bearer`, with no report, and with no refusal even where
  the project requires a credential: with no `security.type`,
  `main.kit.fact.auth.needs` is empty unless the project also sets
  `main.kit.config.auth.active`. Hence the ruling (R29): the change in
  apidef's next major, and from sdkgen's next release a range capped below
  it, `>=8.25.0 <9.0.0`, so that only releases already published can meet
  it.

### C3. What `clean` registers

- **C3.1** Every credential record's value is registered at
  construction, by the record's `secret` flag (D1), read from the
  generated table by id, so a rename changes nothing (D5). It runs where
  `cleanAddSensitive` runs in `tm/ts/src/utility/MakeOptionsUtility.ts`,
  before validation, so a refused client's error is clean. The role
  records carry their flags from P6: from then a Basic user name is
  `username`, which no word of `clean.keys` matches (C3.3), and only its
  flag keeps it registered. Every value the chain resolves or the
  exchange refreshes is registered, as `_register` does in
  `tm/ts/src/feature/secrets/SecretsFeature.ts`.
- **C3.2** Every slot of every kind is secret but `client.scope` (R31).
  The Basic pair `PrepareAuth` composes stays registered, as today, and a
  derived record is registered as its slot's role record would be.
- **C3.3** A flag, because `clean.keys` matches a key holding one of ten
  words and misses `username`, `client.id` and a derived `apiemail`.
  `username` holds what `apikey` holds under Basic today, and that is
  registered. An id is not always secret (RFC 6749 says so of a client
  id, and an HMAC key id is sent in clear), but masking one costs a
  plainer message, never a leak. Masking `client.scope` would mask a word
  such as `read` in every message, since `clean.min` is 4.
- **C3.4** `clean.keys` keeps its ten words. ADR-003's decision 1 and
  `docs/explanation/secret-redaction.md` name `apikey` and `secret` as the
  registered options, and come to name every credential record. The sweep
  gains a canary per active credential record, at P6 and for each record
  P7 switches on, printed through D35's helper.

### C4. What the `secrets` feature asks its chain for

- **C4.1** The record's id (R32). The chain is asked for the record bound
  to each slot of the chosen set: `apikey`, `token`, `username`,
  `password`, `client.id`, `client.secret`, `refresh`, `key.id`,
  `key.secret`, or a derived id. Each is a valid sekreto name (`NAMEPART`
  in `tm/ts/src/feature/secrets/sekreto/Sekreto.ts`), and an env store
  holds it as `envkey` spells it, after the provider's `prefix`:
  `client.id` as `CLIENT_ID`. Not the path: a store's names should not
  move when a project renames an option.
- **C4.2** The values a caller gives go into the memory store `options`
  ahead of the chain, under their ids, as `give` does today.
  `credential()` becomes `credential(id)`, which `PrepareAuth` asks for
  each bound record before it reads the option.
- **C4.3** `feature.secrets.name`, which section 8.4 keeps, defaults to
  the id rather than `'apikey'`. Set, it replaces the id where the chain is
  asked for one record, and is refused where the chosen set asks for
  several. Under the refresh grant the chain is asked today for `name`,
  `apikey` by default, for the refresh token; under C4.1 it is asked for
  `refresh`. Both change what a store holds, so both land at 5.0.0 (P6).
- **C4.4** A `client` scheme reads `client.id`, `client.secret` and
  `client.scope`, the chain's names today for the first two, and
  `client.scope` defaults to the scopes its exchange publishes. A `client`
  or `refresh` scheme is also met by `token`, a token the caller holds,
  which the feature spends before refreshing it, as `_hold` spends `apikey`
  today, and which needs no feature. The chosen scheme's `exchange` sits
  beneath the caller's `feature.secrets.exchange` at construction, as
  `makeOptions` sets the chosen scheme's `auth` beneath the caller's
  today, so the feature's source keeps its keys (D4, D31). The feature
  holds one exchange, so a set with two exchange schemes is dropped, with a
  warning at generation, as C1.2 drops a set holding a scheme with no
  kind.
- **C4.5** The `hmac` feature reads the records bound to the chosen
  scheme's `id` and `secret` through the accessor, and through
  `credential(id)` where `secrets` is on. A signing secret and a Basic
  password can then come from a store, which neither can today: `_sign`
  in `tm/ts/src/feature/hmac/HmacFeature.ts` and the `secrets` feature's
  `_pair` read `options.secret`.
- **C4.6** The set is chosen at construction (C5.3), and the chain asked
  for its records alone. Asking set by set would let a store choose, but
  the choice would be asynchronous, in twenty targets, and could change.

### C5. How `auth.scheme` names a set

- **C5.1** A set is named by its schemes' declared names joined by `+`,
  as `api_email+api_key`, in any order, since names are sorted before they
  are compared (R33). OpenAPI 3 holds a component key to
  `^[a-zA-Z0-9.\-_]+$`, so a definition's scheme name cannot hold `+`.
  Swagger 2.0 has no such rule, and a set holding such a name is dropped,
  with a warning at generation, as C1.2 drops a set holding a scheme with
  no kind.
- **C5.2** A declared name names the set that holds that scheme alone. A
  kind of R17 stands for the one scheme of that kind, then names a set as
  its name would. A name is tried before a kind, as `authScheme` does
  today. An unknown name is `scheme_unknown` and a shared kind
  `scheme_ambiguous`, and both list the sets by name. A scheme in no set
  alone cannot be chosen alone: `api_email` in C1.1 is refused, naming
  `api_email+api_key`.
- **C5.3** The choice, amending D27 by #596's practice: the set
  `auth.scheme` names; else the default of the server in use, which is
  the one `server.name` names, or the first where neither `server.name`
  nor `base` is given (`authScheme`, where `server.name` is `server`
  given a string until P6); else the first set, in declared order, whose
  every bound record has a value; else the first set, sent with those of
  its records that have one. Where the project requires a credential,
  that last case is refused instead, naming every set (C8.2).
- **C5.4** A guide server's default uses the same grammar (C2.5).
- **C5.5** `auth.name` and `auth.prefix` apply to a chosen set of one
  scheme. With a set of several, a caller who sets either is refused,
  naming the set: nothing inert is offered (section 8.1, rule 6).

### C6. PayConex's binding

PayConex declares `basicAuth` in its definition and `hmac` in its guide,
and its `prod` and `cert` servers default to one each (the `payconex` row
of apidef's `test/guide-security.tsv`). Both send one key pair. Its
project writes the `bind` of C1.4, so the pair is `key.id` and
`key.secret` on both servers, and `username` and `password` are off. The
generator proposes nothing (R34). A rule such as "an API with Basic and
HMAC shares one pair" is true of PayConex and of no other API known, and
where it is wrong the signing secret, which HMAC never sends, goes out as
a Basic password. A binding a project writes is that project's; one the
generator infers ships to every SDK the rule matches.

### C7. From two keys to role records

- **C7.1** Until P6 the two transition records take their ids from the
  primary's kind, for both keys: `apikey`, `token`, `username` or
  `key.id` at `apikey`, and `password` or `key.secret` at `secret`. D26
  puts `password` at `secret` in every SDK, which names HMAC's signing
  secret `password` (F28). Every scheme binds its first slot to the record
  at `apikey` and its second to the one at `secret`, as each scheme's
  `fact.needs` does today.
- **C7.2** At P6 each role record takes its canonical path and lists the
  old key under `was` (D7). An old key two records held, as `apikey`
  serves both of PayConex's schemes, is on both, and D8's refusal names
  both paths.
- **C7.3** `bind` lands at P6, with the role records (R35), so
  PayConex's 5.0.0 SDK asks for its one pair once. In the plan's order it
  would have asked for it twice, `username` and `password` on `cert` and
  `key.id` and `key.secret` on `prod`, and its callers would have set four
  options for two values until P7.
- **C7.4** P7 is a minor (S5), so nothing it adds may move a 5.0.0
  option. The default binding counts every declared scheme from P6
  (C1.3), so a set P7 starts sending switches records on and renames
  none; counted over #596's list alone, a scheme alone in its kind at
  5.0.0 would take its own name at P7 when a pair of that kind joins. The
  kinds of C1.2 apply from P6, where R27 renames `key`, all but `client`
  and `refresh`; a scheme that becomes `client` at P7 was `bearer` and
  keeps `token` (C4.4). What P7 changes that a caller's test can see
  still gets a section of `docs/how-to/upgrade-the-generator.md` headed
  with the version P7 ships in, as AGENTS.md asks since R28: the words of
  the refusal (C8.2), the end of `scheme_placement` (C1.5),
  `hmac_inactive` under the requirement (C8.4), and the set C5.3 chooses
  where the caller names none.

### C8. The refusal across sets (D28, R28)

Every check of this section runs only where the project sets
`main.kit.config.auth.required: true` (R28). Without it no client is
refused for a credential or a feature it lacks, and the client sends the
set C5.3 chooses with what it has. No other default of this note refuses
a client or stops a generation: what a definition declares and an SDK
cannot carry is dropped or renamed, with a warning (C1.2, C1.3, C4.4,
C5.1), and each refusal left answers a setting of the caller's or the
project's own (C1.4, C4.3, C5.2, C5.5, C8.6).

- **C8.1** With a set chosen by `auth.scheme` or by the server in use,
  the error names that set's options that have no value, by path.
- **C8.2** With none chosen, it names each set in declared order, sets
  joined by "or" and options by "and": "set `apiemail` and `apikey`, or
  `token`" (R36). D28 named the first set alone, which hides that one
  token would do.
- **C8.3** The exemptions stay: `auth.active` false (`auth: null` before
  P6), test mode in either spelling, and an active `secrets` feature. A
  minor keeps two 4.x exemptions beside them: a key placed in a cookie,
  whose scheme's `fact.needs` is empty, as `main.kit.fact.auth.needs` is
  for a cookie primary, and an `oauth2` or `openIdConnect` scheme with no
  exchange, which 4.x calls not static (`main.kit.derive.auth.static`)
  and asks nothing of either. Refusing either waits for a major.
- **C8.4** Without `token`, a `client` or `refresh` scheme needs
  `secrets`, and an `hmac` scheme needs `hmac`. Generation reports a
  first set that needs a feature the project's model leaves off (D31).
  With the requirement on, a set C5.3 chooses whose feature is off is
  refused after the credential check, as `hmac_inactive` refuses today.
  Without it nothing is refused. The auth step marks the call as sent
  without its credential, and the mark gains `feature`, the name of the
  feature that is off, so a `401` or `403` ends by naming it. Today the
  step leaves no mark for a signing scheme, since `hmac` signs after it
  (`signedBlock` in `src/cmp/ts/PrepareAuth_ts.ts`); with the feature off
  nothing signs, and that is what the mark records. `hmac_inactive`
  refuses today whether or not the project requires a credential
  (`tm/ts/src/utility/MakeOptionsUtility.ts:155` to `163`), and an `hmac`
  API can leave an operation open, as PayConex leaves 1 of its 44 (the
  plan's section 12). That is a default refusal of a client the API would
  answer, which AGENTS.md's rule since R28 does not allow, so P7 moves it
  under the requirement in every target, and not sooner (R38). Nothing
  changes for PayConex,
  whose model sets the requirement.
- **C8.5** `main.kit.fact.auth.needs` becomes the `option` list of each
  set, and `main.kit.fact.auth.credential` the set's `credential` (C1.1),
  so PayConex #565's rule stays one rule, switched on by one line of
  PayConex's model (D28).
- **C8.6 The requirement's spelling.** The requirement stays one switch
  on the API's auth, `main.kit.config.auth.required`, which no record
  takes over (Q9, R37). A record's `required` (D1) refuses a client
  without that one option, so on the records of every set it would demand
  every set at once, and read per set instead it would mean one thing on
  a credential and another on every other option. The exemptions of C8.3
  belong to the requirement, and D1's `required`, which P2 checks, has
  none. And the switch is the line PayConex writes from 4.63.0, which then
  stays as it is through P6, which renames the records it would otherwise
  name, and through P7. D6's one function refuses `required: true` on a
  record a scheme's slot binds, naming the switch, so the two cannot
  disagree. This withdraws "the records take it over" from D28.

## 3. Findings that amend the plan

1. **D25, section 8.1.** PayConex D13's rule (`servers` in
   `ts/model/fact.aontu`) joins with `_`, giving `api_email` against
   rules 1 and 2; C1.3 drops them, as D25's own `clientid` does.
2. **D26.** `password` at `secret` names HMAC's signing secret (C7.1).
3. **D23.** `client` and `refresh` are also met by `token`, or a minor
   refuses a 5.0.0 caller who gives a token (C4.4).
4. **D27.** `authScheme` also takes the first server's default where no
   server and no `base` are given, and falls back to the primary (C5.3).
5. **D28.** Every set is named (C8.2, R36). A minor keeps two exemptions
   where the requirement is on (C8.3). A chosen set's feature is checked
   only under the requirement, and `hmac_inactive` moves under it (C8.4).
   The requirement stays one switch that no record takes over (C8.6,
   R37), and `hmac_inactive` moves under it in P7 (C8.4, R38).
6. **D24, P6, P7.** Binding lands at P6 (C7.3, R35), counts every declared
   scheme from then, and the kinds but `client` and `refresh` apply from
   P6 (C7.4).
7. **D31.** The model's exchange reaches the feature for the primary alone
   (`resolveAuthExchange`, `SPEC_FACTS`); P7 uses the chosen one (C4.4).
8. **D32.** Each of these still holds at apidef 8.40.0: apidef pins, in a
   fixture row, that a guide's primary carries a displaced scheme's
   exchange (C2.3), leaves `exchange` out of `%security-scheme`, reads
   `digest` as bearer (C2.4), refuses a set as a server default (C2.5),
   and in its `only-scheme-sets` row names as primary a scheme no set
   accepts alone. Its ADR-003 makes D32 a replacement (C2.7), in its next
   major (R29).
9. **Section 8.4.** `feature.secrets.name` changes its default, and the
   refresh token's chain name becomes `refresh`, at P6 (C4.3, R32).
10. **ADR-003 and the redaction page** name `apikey` and `secret` (C3.4).
11. **S5.** By R29, P7 needs apidef's next major. It stays a minor for an
    SDK's callers, and a project moves both packages. sdkgen caps its
    peer range on apidef below that major from its next release, which
    comes before any of P7 (C2.7).
12. **F12, section 8.5.** Since apidef 8.39.0 the model records what the
    definition says of each operation's credential (`cr`), which sdkgen
    reads as each point's `credential`. Which scheme an operation asked
    for is still not kept (C2.2).
13. **P6.** R31's flags come with the role records, at 5.0.0: from then a
    Basic user name is `username`, which `clean.keys` misses, so only its
    flag keeps it registered (C3.1).

## 4. Rulings

The maintainer ruled on Q1 to Q8 on 2026-12-09, in two dialogs, and chose
the first option of each, which this note recommended. Each is recorded
with its question, its options as put, and the label of the answer
verbatim. They are R29 to R36 of the plan. Q9 was written after them, on
what D28 leaves to this note, and put in a third dialog beside a question
on when `hmac_inactive` moves (C8.4); those two answers are R37 and R38.
C2.2's order was put in a fourteenth dialog, once building apidef's next
major had found that it moves the first set, beside the question of that
major's release; the first answer is R39, and the second, R40, is the
plan's.

| Question | Dialog | Put | Answered | Answer | Ruling |
| --- | --- | --- | --- | --- | --- |
| Q1 | 11 | 2026-12-04T20:17:09Z | 2026-12-09T15:13:10Z | "Replace, next major (Recommended)" | R29 |
| Q2 | 11 | 2026-12-04T20:17:09Z | 2026-12-09T15:13:10Z | "config.auth.bind (Recommended)" | R30 |
| Q3 | 11 | 2026-12-04T20:17:09Z | 2026-12-09T15:13:10Z | "All but client.scope (Recommended)" | R31 |
| Q4 | 11 | 2026-12-04T20:17:09Z | 2026-12-09T15:13:10Z | "The option id (Recommended)" | R32 |
| Q5 | 12 | 2026-12-09T15:24:25Z | 2026-12-09T16:27:26Z | "Names joined by + (Recommended)" | R33 |
| Q6 | 12 | 2026-12-09T15:24:25Z | 2026-12-09T16:27:26Z | "The project (Recommended)" | R34 |
| Q7 | 12 | 2026-12-09T15:24:25Z | 2026-12-09T16:27:26Z | "In 5.0.0 (Recommended)" | R35 |
| Q8 | 12 | 2026-12-09T15:24:25Z | 2026-12-09T16:27:26Z | "Every set (Recommended)" | R36 |
| Q9 | 13 | 2026-12-09T17:14:19Z | 2026-12-09T17:40:13Z | "Keep the one switch (Recommended)" | R37 |
| C8.4 | 13 | 2026-12-09T17:14:19Z | 2026-12-09T17:40:13Z | "Move it in P7 (Recommended)" | R38 |
| C2.2 | 14 | 2026-12-09T20:06:14Z | 2026-12-10T14:40:44Z | "Today's primary first (Recommended)" | R39 |

**Q1. How does apidef publish every requirement set in declared order, and
an exchange for each scheme?** Today it publishes one primary scheme, the
other sets as `alternatives`, and one exchange. Its ADR-003 forbids two
representations of one fact, and sdkgen's peer range on apidef
(`>=8.25.0`) has no upper bound, so a published sdkgen takes any apidef.

- (a) Replace `security`, `alternatives` and `exchange` with
  `info.scheme`, by name with an exchange each, and `info.requirement`,
  the sets in order, in apidef's next major. sdkgen derives the old key
  for components that read it and caps its peer range from its next
  release. Cost: a published sdkgen given that major generates wrong auth
  without an error, unless the project's own pin stops it; P7 needs it.
- (b) Add the two keys in a minor, keep `security` computed from them, and
  remove it at the next major. Cost: two representations for a major's
  lifetime, which apidef's ADR-003 allows only by an ADR of its own.
- (c) Extend `security`: an exchange on each scheme of `alternatives`,
  and a number for the primary's place among the sets. Cost: no break,
  but order held by position, and a primary no set accepts alone remains.

Answer: "Replace, next major (Recommended)", option (a). R29; C2.1, C2.6
and C2.7.

**Q2. Where does a project bind a scheme's credential slot to an option of
its choice?** By default each kind has its own options (`username` and
`password` for Basic, `key.id` and `key.secret` for HMAC); a binding lets
two schemes share one pair.

- (a) In its sdkgen model:
  `main.kit.config.auth.bind.<scheme>.<slot>: '<option id>'`.
- (b) On the option record: `main.kit.option.<id>.bind:
  ['<scheme>.<slot>']`. Cost: a scheme's binding is found only by reading
  every record, and the plan's D30 puts it under `main.kit.config.auth`.
- (c) In the project's apidef guide. Cost: apidef would carry sdkgen's
  option names.

Answer: "config.auth.bind (Recommended)", option (a). R30; C1.4.

**Q3. Which credential options does an SDK register for masking in what
it emits?** The key-name rule (`clean.keys`) misses `username`,
`client.id` and options named after a scheme, while today's `apikey`,
which can hold a Basic user name, is registered.

- (a) Every credential option except `client.scope`, by the record's
  `secret` flag. Cost: an id that is not secret, an OAuth client id or an
  HMAC key id, is masked in messages.
- (b) The secret halves only: key, token, password, client secret,
  refresh token, signing secret. Cost: a Basic user name masked today is
  no longer masked.
- (c) Every credential option, scope included. Cost: a scope such as
  `read` is masked in every message.

Answer: "All but client.scope (Recommended)", option (a). R31; C3.

**Q4. By what name does the `secrets` feature ask its stores (env, vault,
file) for each credential, once credentials are named by role?**

- (a) The option's id (`token`, `client.id`; in env `TOKEN`,
  `CLIENT_ID`), from 5.0.0, with `feature.secrets.name` defaulting to the
  id and renaming a lone credential.
- (b) The option's path. Cost: a project that renames an option renames
  its store entries with it.
- (c) A store name declared on each credential record. Cost: a field on
  every record, for a need not yet seen.

Answer: "The option id (Recommended)", option (a). R32; C4.1 and C4.3.

**Q5. How does the client option `auth.scheme` name a set of several
schemes sent together, such as an email header and a key header?**

- (a) The declared names joined by `+`, in any order:
  `api_email+api_key`. A lone name or a kind names a one-scheme set, as
  now.
- (b) A name the project declares for each set in its model. Cost: such
  a set cannot be chosen until the project writes one.
- (c) Any member's name, choosing the first set that holds it. Cost: a
  name means different sets in different APIs, and a scheme no set
  accepts alone is never refused.

Answer: "Names joined by + (Recommended)", option (a). R33; C5.1 and C5.2.

**Q6. Should the generator bind PayConex's two schemes to one key pair
itself?** PayConex sends one pair as HTTP Basic to its certification
server and as an HMAC signature in production, and by default each scheme
has its own options.

- (a) No: the PayConex project writes the binding, three lines in its
  model.
- (b) Yes, wherever an API declares Basic and HMAC. Cost: where the rule
  is wrong, the signing secret is sent as a Basic password.
- (c) Through a key in apidef's guide naming a shared credential. Cost:
  apidef would carry a fact about SDK options.

Answer: "The project (Recommended)", option (a): PayConex's project writes
the binding under `main.kit.config.auth.bind`, and the generator infers
none. R34; C6.

**Q7. Does the binding of credential slots to options land in 5.0.0 or in
the credentials minor after it?** 5.0.0 gives each credential kind its
own option names, and the plan puts binding in the later minor.

- (a) In 5.0.0, with the role options.
- (b) In the minor, as planned. Cost: from 5.0.0 until then, PayConex's
  callers set four options for one key pair.

Answer: "In 5.0.0 (Recommended)", option (a): with the role options, in
P6, and not in the P7 minor. R35; C7.3.

**Q8. When a client is refused at construction for lacking credentials,
and the caller chose no set, what does the error name?**

- (a) Every set, in declared order: "set `apiemail` and `apikey`, or
  `token`".
- (b) The first set's options alone, as the plan's D28 says. Cost: a
  caller of an API whose first set is a pair never learns that one token
  would do.

Answer: "Every set (Recommended)", option (a): each set in declared
order. R36; C8.2. Since R28 the refusal runs only where the project
requires a credential (C8).

**Q9. How does a project's model state that its SDK requires a
credential, once credentials are option records, where its API accepts
any one of several sets?** Written on 2026-12-09, after the rulings,
and put in dialog 13. Since 4.63.0 a project asks for the refusal
with one line, `main: kit: config: auth: required: true` (R28), and D28
says the records take that over. A record's `required` (D1) refuses a
client without that one option, so written on the records of every set
it demands every set at once, where any one set satisfies the API. The
first answer is the recommendation.

- (a) The switch stays, and no record takes it over: with it on, any one
  set satisfies the requirement, with today's exemptions (C8), and
  `required: true` on a record a scheme binds is refused at generation,
  naming the switch (C8.6). Cost: D1's `required` is refused on a bound
  credential record, and D28's "the records take it over" is withdrawn.
- (b) The records take it over: `required: true` on each record a set
  binds, read per set, so a client is refused when no set has every
  marked record set. Cost: `required` reads alone on every other record
  and per set on these; PayConex's one line becomes one per record,
  written again at 5.0.0 when P6 renames the records; and a set with no
  marked record satisfies the requirement with no credential at all.
- (c) As (a), and the switch also takes a list of set names in C5.1's
  grammar, the sets that satisfy it:
  `main: kit: config: auth: required: ['api_token']`. Cost: a second form
  of one key, for a need not yet seen.

Answer: "Keep the one switch (Recommended)", option (a). R37; C8.6.

**On `hmac_inactive` (C8.4).** Put in dialog 13 beside Q9: on sdkgen
`main`, every bundled target refuses to construct a client with
`hmac_inactive` when the chosen scheme signs and the `hmac` feature is
off, which is its default, even for an operation the API leaves open.
That is a default refusal under R28's rule, met only by an SDK whose
project declares an HMAC scheme (PayConex today).

- (a) Move it under the requirement in P7, with the credential mark's
  `feature` field that tells a caller the signer is off, as C8.4 has it.
  Until then a project with an HMAC scheme switches the `hmac` feature
  on.
- (b) Move it now, in a minor across the twenty targets' make-options, as
  4.63.0 moved `auth_required`. Cost: a change out of the plan's order,
  without the mark that explains the `401`.
- (c) Keep it, as a check of a configuration rather than a refusal for a
  missing credential, recorded as an exception to R28's rule. Cost: the
  rule gains an exception.

Answer: "Move it in P7 (Recommended)", option (a). R38; C8.4.
