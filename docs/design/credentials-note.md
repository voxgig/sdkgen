# Design note: credentials as scheme kinds (D33)

Status: **proposed** (2026-12-04), for the maintainer before P7 writes any
target, as D33 of `docs/design/sdk-options-plan.md` requires. Nothing here
is implemented. It works under that plan's D23 to D32 and rulings R8, R9,
R11, R16 and R17, beside the HMAC note (`docs/design/payconex-hmac.md`)
and its rulings H1 to H4. Read against sdkgen at 5abc5c1c, the HMAC work
in review as #596 at 191db509, and apidef `main` at 3edaf0d (8.38.0).
Paths are relative to the sdkgen root unless a repository is named, and
`tm/` is `ts/project/.sdk/tm/`. C is a decision of this note and Q a
question of section 4; D, F, P, R and S are the plan's, H the HMAC note's,
and PayConex D13 is `docs/design/payconex-review-plan.md`'s.

## 1. Where P7 starts

- apidef publishes one **primary** scheme, `main.kit.info.security`
  (`{scheme, type, in, name, prefix}`), the other requirement sets as
  `security.alternatives`, a first set of several schemes among them, and
  one `security.exchange` from the primary's flow (`resolveSecurity`,
  `otherSchemeSets` and `declaredExchange` in apidef's
  `ts/src/transform/top.ts`, matched by `go/transform_top.go`).
- #596 lists the primary and each alternative of one scheme
  (`declaredSchemes`, `ts/src/helpers/facts.ts`), gives each a kind,
  `basic`, `key` or `hmac` (`schemes` in `ts/model/fact.aontu`), and
  picks one at construction (`authScheme` in
  `tm/ts/src/utility/MakeOptionsUtility.ts`). Every scheme reads `apikey`
  and `secret`.
- P1 makes those keys records (D7, D26). P6 gives each kind its role
  records and renames #596's `key` (R17, R27). P7 adds sets, binding,
  alternatives and the exchange kinds, as a 5.x minor (S5).

## 2. Decisions

### C1. A scheme and its binding in the model

- **C1.1 Facts.** Each scheme a set names is an entry of
  `main.kit.fact.schemes`, #596's list, which gains `kind`, `slot` (each
  slot of the kind, and the id of the record bound to it) and `exchange`,
  and loses `primary` and `credential`. A new fact, `main.kit.fact.sets`,
  is the requirement in declared order: each set's name (C5), its schemes
  and the ids it binds. The generated config carries both, as #596's
  `configScheme` (`ts/src/utility.ts`) carries `schemes`. For apidef's
  `two-scheme-first-entry` row of `test/security.tsv`, less its third set:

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
      option: ['apiemail', 'apikey'] },
    { name: 'api_token', scheme: ['api_token'], option: ['token'] },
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
  (C7.4). A rule cannot count across a list in aontu 0.76.3, so this is
  computed in `ts/src/helpers/facts.ts` beside `serverNames`, and this
  note records the workaround.
- **C1.4 A project's binding.** D30's place, `main.kit.config.auth`,
  gains `bind`: a scheme's declared name, a slot, and the id of the record
  the slot reads (Q2).

```aontu
main: kit: config: auth: bind: {
  basicAuth: { user: 'key.id', pass: 'key.secret' }
}
```

  Two schemes may bind one record (D24), and a record nothing reads after
  binding is off (D26). D6's one function refuses an undeclared scheme or
  slot, an id naming no active `` `$STRING` `` record, two schemes whose
  default binding derives one id (sharing is written, never inferred), and
  a scheme name holding `+` (C5.1). The map is not called `scheme`, which
  would read as the default of the option `auth.scheme`.
- **C1.5 Placement.** Each entry carries its own `in`, `name` and
  `prefix`, and `PrepareAuth` places each scheme of the chosen set as its
  entry says, from the generated table, so #596's `scheme_placement`
  refusal goes. The 4.x keys `basic`, `in`, `name` and `prefix` of
  `main.kit.config.auth` keep correcting the first set where it has one
  scheme. Another scheme is corrected in the guide (D30), which refuses to
  redeclare a definition's scheme (`guideDeclarationErrors`), as now.

### C2. What apidef publishes (D32)

- **C2.1 Shape.** Two keys replace `security`, its `alternatives` and its
  `exchange`, in `model/apidef.aontu` and its two mirrors (Q1):

```aontu
main: kit: info: {
  scheme?: &: {             # Each scheme a set names, by declared name.
    type: string            # The OpenAPI type, or hmac.
    http?: string           # An http type's scheme word, lower case.
    in?: string, name?: string, prefix?: string
    hmac?: top              # As %security-scheme declares it today.
    exchange?: {            # How a client buys a token for this scheme.
      grant?: string, method: string, response: string, request?: string
      scope?: string, path?: string, url?: string
    }
  }
  requirement?: [ &: [ &: string ] ]  # The sets, in declared order.
}
```

- **C2.2 Order.** As `otherSchemeSets` reads the sets: each operation's
  list, paths sorted, a set's first appearance deciding its place, else
  the definition's list. A guide scheme marked `primary` comes first, and
  the rest follow as `withGuideSecurity` places them. Names within a set
  stay sorted (`schemeSet`). An empty set, security optional for an
  operation, stays unpublished: R8 leaves out a requirement per operation.
- **C2.3 Exchange.** A scheme's declared client-credentials flow is its own
  `exchange`, read as `declaredExchange` reads the primary's. The
  heuristic exchange goes to the scheme `resolveSecurity` would name
  primary, so what reaches the feature does not move. That ends a defect:
  both ports attach the exchange after `withGuideSecurity`, so a guide's
  primary takes the exchange of the scheme it displaced
  (`ts/src/transform/top.ts:134` to `143`, `go/transform_top.go:83` to
  `97`). No refresh flow is read; a definition's `refreshUrl` waits.
- **C2.4 The HTTP word.** `describeScheme` gives every `http` scheme that
  is not Basic the prefix `Bearer`, so a `digest` scheme reads as bearer,
  and #596's kind rule recovers Basic from the prefix. `http` ends both.
- **C2.5 Servers.** A guide server's `scheme` takes a set's name (C5.1),
  which `guideDeclarationErrors` refuses today unless it is one scheme.
- **C2.6 Order of work.** TypeScript, then `go/transform_top.go`, the
  shared fixtures (`test/security.tsv`, `test/guide-security.tsv`,
  `test/client-credentials.tsv`, `test/auth-exchange.tsv`), the mirrors
  (`make sync-model`) and the goldens of `apidef-validate`. sdkgen floors
  on that release and, for any component still reading
  `main.kit.info.security`, a pack's or a project's, derives it from the
  new keys in one generation-time helper, as apidef's ADR-003 asks of a
  consumer, until the packs move (P8).
- **C2.7 Compatibility.** apidef's ADR-003 allows no second representation
  of a fact and gates a model change by the consumer's floor. sdkgen's
  peer range, `>=8.25.0` in `ts/package.json`, has no upper bound, so a
  published sdkgen takes the new apidef and finds no `security`; its
  `main.kit.derive.auth` then sends an `apikey` as `Authorization: Bearer`,
  with no #579 refusal and no report. Hence Q1's first answer: the change
  in apidef's next major, and from sdkgen's next release a range capped
  below it, so that only releases already published can meet it.

### C3. What `clean` registers

- **C3.1** Every credential record's value is registered at construction,
  by the record's `secret` flag (D1), read from the generated table by
  id, so a rename changes nothing (D5). It runs where `cleanAddSensitive`
  runs in `tm/ts/src/utility/MakeOptionsUtility.ts`, before validation,
  so a refused client's error is clean. Every value the chain resolves or
  the exchange buys is registered, as `_register` does in
  `tm/ts/src/feature/secrets/SecretsFeature.ts`.
- **C3.2** Every slot of every kind is secret but `client.scope` (Q3). The
  Basic pair `PrepareAuth` composes stays registered, as today, and a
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
  gains a canary per credential record (P7), printed through D35's helper.

### C4. What the `secrets` feature asks its chain for

- **C4.1** The record's id (Q4). The chain is asked for the record bound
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
  which the feature spends before buying one, as `_hold` spends `apikey`
  today, and which needs no feature. The chosen scheme's `exchange` sits
  beneath the caller's `feature.secrets.exchange` at construction, as
  #596 sets the chosen scheme's `auth` beneath the caller's, so the
  feature's source keeps its keys (D4, D31). A set with two exchange
  schemes is refused at generation: the feature holds one exchange.
- **C4.5** The `hmac` feature reads the records bound to the chosen
  scheme's `id` and `secret` through the accessor, and through
  `credential(id)` where `secrets` is on. A Basic password can then come
  from a store, which `_pair` cannot do today: it reads `options.secret`.
- **C4.6** The set is chosen at construction (C5.3), and the chain asked
  for its records alone. Asking set by set would let a store choose, but
  the choice would be asynchronous, in twenty targets, and could change.

### C5. How `auth.scheme` names a set

- **C5.1** A set is named by its schemes' declared names joined by `+`,
  as `api_email+api_key`, in any order, since names are sorted before they
  are compared (Q5). OpenAPI 3 holds a component key to
  `^[a-zA-Z0-9.\-_]+$`, so a definition's scheme name cannot hold `+`.
  Swagger 2.0 has no such rule, and such a name is refused at generation.
- **C5.2** A declared name names the set that holds that scheme alone. A
  kind of R17 stands for the one scheme of that kind, then names a set as
  its name would. A name is tried before a kind, as #596 does. An unknown
  name is `scheme_unknown` and a shared kind `scheme_ambiguous`, and both
  list the sets by name. A scheme in no set alone cannot be chosen alone:
  `api_email` in C1.1 is refused, naming `api_email+api_key`.
- **C5.3** The choice, amending D27 by #596's practice: the set
  `auth.scheme` names; else the default of the server in use, which is
  the one `server.name` names, or the first where neither `server.name`
  nor `base` is given (`authScheme` at 191db509); else the first set, in
  declared order, whose every bound record has a value; else the first
  set, which the refusal then names (C8).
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
generator proposes nothing (Q6). A rule such as "an API with Basic and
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
  at `apikey` and its second to the one at `secret`, as #596's
  `credential` lists do.
- **C7.2** At P6 each role record takes its canonical path and lists the
  old key under `was` (D7). An old key two records held, as `apikey`
  serves both of PayConex's schemes, is on both, and D8's refusal names
  both paths.
- **C7.3** `bind` lands at P6, with the role records (Q7). In the plan's
  order PayConex's 5.0.0 SDK asks for one pair twice, `username` and
  `password` on `cert`, `key.id` and `key.secret` on `prod`, and its
  callers set four options for two values until P7.
- **C7.4** P7 is a minor (S5), so nothing it adds may move a 5.0.0
  option. The default binding counts every declared scheme from P6
  (C1.3), so a set P7 starts sending switches records on and renames
  none; counted over #596's list alone, a scheme alone in its kind at
  5.0.0 would take its own name at P7 when a pair of that kind joins. The
  kinds of C1.2 apply from P6, where R27 renames `key`, all but `client`
  and `refresh`; a scheme that becomes `client` at P7 was `bearer` and
  keeps `token` (C4.4).

### C8. The refusal across sets (D28)

- **C8.1** With a set chosen by `auth.scheme` or by the server in use,
  the error names that set's options that have no value, by path.
- **C8.2** With none chosen, it names each set in declared order, sets
  joined by "or" and options by "and": "set `apiemail` and `apikey`, or
  `token`". D28 names the first set alone, which hides that one token
  would do (Q8).
- **C8.3** The exemptions stay: `auth.active` false (`auth: null` before
  P6), test mode in either spelling, and an active `secrets` feature. A
  minor keeps two 4.x exemptions beside them: a key placed in a cookie
  (`main.kit.fact.auth.credential` is empty for `in: cookie`), and an
  `oauth2` or `openIdConnect` scheme with no exchange, which 4.x calls not
  static (`main.kit.derive.auth.static`). Refusing it waits for a major.
- **C8.4** Without `token`, a `client` or `refresh` scheme needs
  `secrets`, and an `hmac` scheme needs `hmac`. A chosen set whose feature
  is off is refused as #596 refuses with `hmac_inactive`, after the
  credential check as there, and generation reports a first set that
  needs a feature the project's model leaves off (D31).
- **C8.5** `main.kit.fact.auth.credential` becomes the `option` list of
  each set (C1.1), so PayConex #565's rule stays one rule (D28).

## 3. Findings that amend the plan

1. **D25, section 8.1.** PayConex D13's rule (`servers` in
   `ts/model/fact.aontu`) joins with `_`, giving `api_email` against
   rules 1 and 2; C1.3 drops them, as D25's own `clientid` does.
2. **D26.** `password` at `secret` names HMAC's signing secret (C7.1).
3. **D23.** `client` and `refresh` are also met by `token`, or a minor
   refuses a 5.0.0 caller who gives a token (C4.4).
4. **D27.** #596 also takes the first server's default where no server
   and no `base` are given, and falls back to the primary (C5.3).
5. **D28.** Every set is named (C8.2); a minor keeps two exemptions (C8.3).
6. **D24, P6, P7.** Binding lands at P6 (C7.3), counts every declared
   scheme from then, and the kinds but `client` and `refresh` apply from
   P6 (C7.4).
7. **D31.** The model's exchange reaches the feature for the primary alone
   (`resolveAuthExchange`, `SPEC_FACTS`); P7 uses the chosen one (C4.4).
8. **D32.** apidef also gives a guide's primary a displaced scheme's
   exchange (C2.3), leaves `exchange` out of `%security-scheme`, reads
   `digest` as bearer (C2.4), refuses a set as a server default (C2.5),
   and in its `only-scheme-sets` row names as primary a scheme no set
   accepts alone. Its ADR-003 makes D32 a replacement (C2.7).
9. **Section 8.4.** `feature.secrets.name` changes its default, and the
   refresh token's chain name becomes `refresh`, at P6 (C4.3).
10. **ADR-003 and the redaction page** name `apikey` and `secret` (C3.4).
11. **S5.** With Q1's first answer P7 needs apidef's next major. It stays a
    minor for an SDK's callers, and a project moves both packages.

## 4. Questions for the maintainer

The first answer of each is the recommendation.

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

**Q4. By what name does the `secrets` feature ask its stores (env, vault,
file) for each credential, once credentials are named by role?**

- (a) The option's id (`token`, `client.id`; in env `TOKEN`,
  `CLIENT_ID`), from 5.0.0, with `feature.secrets.name` defaulting to the
  id and renaming a lone credential.
- (b) The option's path. Cost: a project that renames an option renames
  its store entries with it.
- (c) A store name declared on each credential record. Cost: a field on
  every record, for a need not yet seen.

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

**Q7. Does the binding of credential slots to options land in 5.0.0 or in
the credentials minor after it?** 5.0.0 gives each credential kind its
own option names, and the plan puts binding in the later minor.

- (a) In 5.0.0, with the role options.
- (b) In the minor, as planned. Cost: from 5.0.0 until then, PayConex's
  callers set four options for one key pair.

**Q8. When a client is refused at construction for lacking credentials,
and the caller chose no set, what does the error name?**

- (a) Every set, in declared order: "set `apiemail` and `apikey`, or
  `token`".
- (b) The first set's options alone, as the plan's D28 says. Cost: a
  caller of an API whose first set is a pair never learns that one token
  would do.
