# Design: compatibility and migration — keeping a generated SDK compatible while everything under it changes

Status: **investigation report** (2026-12-03). Nothing here is implemented,
and nothing here is a plan: the brief was to investigate before planning.
The recommendations in §12 are directions with a first spike, and §13's
open questions gate them.

Method: a survey of how change reaches a generated SDK today, in sdkgen
4.58.0, apidef 8.36.0 and aontu (released 0.76.3 and `main`), with a file
reference on every claim about the code; a corpus of the 22 migrations
these repositories have already put their users through (§2.3); 49
checks in seven experiments with the aontu CLI, kept runnable in
[`compatibility/experiments.sh`](compatibility/experiments.sh) (§5); a
machine-checked statement of what compatibility can and cannot be, 37
theorems in core Lean 4, in
[`compatibility/Compat.lean`](compatibility/Compat.lean) (§4); and five
research passes over prior art, whose sources are listed in §14. Where a
finding is my own inference rather than a cited fact, the text says so.

This report is the companion of
[`api-versioning.md`](api-versioning.md). That draft covers the **wire
axis**: an SDK meeting a server that is newer or older than it. It names
"the migration story when an SDK majors" as a surface it does not cover
(§11.7 there). This report covers that **migration axis**: the SDK's own
public surface, as the generator, the heuristic, the templates, the
features and the project's customisations all move. The two share a
ledger, a gate and a `compat` feature, and §11 here says how they join.

Contents: [0 Summary](#0-summary) ·
[1 The question](#1-the-question) ·
[2 What exists today](#2-what-exists-today) ·
[3 Anatomy](#3-anatomy-five-surfaces-two-directions-six-sources) ·
[4 The abstract structure](#4-the-abstract-structure) ·
[5 What aontu can decide today](#5-what-aontu-can-decide-today) ·
[6 The feature mechanism](#6-the-feature-mechanism-as-a-compatibility-vehicle) ·
[7 Deprecation](#7-deprecation) ·
[8 Deliberate breaks](#8-deliberate-breaks) ·
[9 The old catalogue](#9-new-functionality-over-the-old-entity-catalogue) ·
[10 Prior art](#10-prior-art) ·
[11 Synthesis](#11-synthesis) ·
[12 Recommendations](#12-recommendations) ·
[13 Open questions](#13-open-questions-and-risks) ·
[14 Sources](#14-sources)

---

## 0. Summary

**The finding in one paragraph.** A generated SDK's public names and
behaviours are today a *function* of five moving inputs, recomputed on
every run, with no record of what the last run published. So any input
can move the surface, and nothing notices. Every one of the 19 breaking
migrations these repositories have documented came from the toolchain
itself, not from a user's API (§2.3). The theory says that whole class
is avoidable: a change that only renames or regroups the same wire
operations can always be absorbed, and one that stops observing
something cannot (§4). The tools to decide which is which already exist:
aontu's shipped `breaking` gate gives correct verdicts on an SDK surface
once that surface is projected the right way (§5).

**Ten conclusions.**

1. **"Compatible" is five contracts, not one**: application ↔ SDK, SDK ↔
   wire, project ↔ generator, feature ↔ runtime, and stored data. Each
   has a backward and a forward direction (§3). sdkgen manages one of
   the five in part and documents the rest as prose.
2. **Indefinite compatibility in both directions is impossible as an
   absolute and achievable as a contract.** Under plain set semantics a
   change compatible both ways is no change at all (`full_iff_same`).
   Every useful evolution gives up a direction or adds structure: a
   default, a must-ignore rule, a shim. What can be promised
   indefinitely is narrower and still valuable (§12, R1).
3. **The exact test for a drop-in replacement is the variance rule**:
   accept at least what was accepted, return at most what was returned.
   It is necessary as well as sufficient (`replaces_iff`). Requests are
   gated backward and responses forward. A single symmetric gate
   refuses harmless growth.
4. **Where a change comes from decides what can be done about it.** A
   generator, heuristic or template change leaves the wire alone, so the
   new SDK still reaches every operation the old one named, and an alias
   table always exists (`alias_table_iff_covers`). An API that removes
   an operation leaves nothing to alias to
   (`no_shim_of_lost_observation`). The first kind of break is always a
   choice; only the second is ever forced.
5. **aontu can already decide and explain these changes**, given a
   projection of the model in constraint form, split by direction and
   keyed by wire identity. Keyed that way, a rename reports as one
   finding carrying both names, which is alias metadata for free. The
   experiments found two defects in the released 0.76.3 that `main` has
   fixed, and one limitation in both (§5.8).
6. **The feature mechanism carries half of compatibility.** Hooks can
   adapt everything dynamic: parameter and data keys, result shapes,
   error codes, defaults, warnings. They cannot add a class name, a
   method or a type, because feature source is copied, not generated
   from the model. Static compatibility has to be emitted by components.
   One vocabulary of **compat records** in the model should feed both
   (§6).
7. **Deprecation is a feature, and three other things.** It is a fact in
   the model, a marker each target emits in its own idiom, a runtime
   policy that is naturally a feature, and a rule in the gate that makes
   removal legal. The window theorem ties them: a client that draws no
   warning on one release works on the next (`deprecation_window`).
8. **Compatibility is a gate, not a law.** A release passes when
   everything it breaks has been acknowledged, and the acknowledged set
   *is* the upgrade report (`gatePasses_iff`, `unaffected`). Deliberate
   majors fit the same mechanism as accidental breaks; the difference is
   a recorded decision.
9. **New functionality over the old entity catalogue is the easy case,
   once the catalogue is a recorded artefact.** The SDK is a runtime
   seen through a naming of wire operations, and the two are independent
   (`runtime_upgrade_under_pinned_catalogue`). A **catalogue lock** keyed
   by wire identity pins published names; the heuristic names only what
   is new. aontu's ranked defaults implement the layering today (§5.6,
   §9).
10. **The lock also frees the heuristic.** apidef's own decision record
    holds a known naming defect open because fixing it "renames public
    classes". Under a lock a heuristic fix cannot rename anything
    published (`pin_ignores_heuristic_on_locked`), so the heuristic can
    improve without a break.

**The recommendations**, in §12: state a compatibility contract (R1);
keep a surface ledger keyed by wire identity (R2); pin names by default
(R3); gate every regeneration with `aontu breaking` and an
acknowledgement file (R4); define one compat-record vocabulary (R5);
ship a general `compat` feature and compat-aware components (R6); put
behaviour changes behind compat levels (R7); treat deprecation as fact,
marker, policy and gate (R8); keep generated special-case features for
the rare change no record expresses (R9); verify with the previous
release's tests (R10); file three items against aontu (R11); and start
with a one-target spike (R12).

---

## 1. The question

The request, in short: sdkgen has no facility for breaking migrations.
They come from sdkgen and apidef updates, template changes, OpenAPI
changes, heuristic changes and user customisation. An SDK should stay
forwards and backwards compatible, indefinitely. The feature mechanism
could carry a general compat feature, generated special-case features,
and direct customisation of the `.sdk` templates. Before planning,
investigate: what aontu can determine and what metadata it can produce;
the abstract structure of forward and backward compatibility, perhaps in
Lean; room for deliberate major breaks; whether deprecation is a
feature; and how a user keeps the old entity catalogue while taking new
functionality.

Each of those has a section: aontu in §5, the abstract structure in §4,
deliberate breaks in §8, deprecation in §7, the catalogue in §9, the
feature mechanism in §6, prior art in §10.

Three terms are fixed for the rest of the report.

- **Wire operation**: one method and path of the remote API, the pair
  apidef already records as `point.co.id`
  (`apidef ts/src/transform/contract.ts:21`).
- **Catalogue**: the naming of wire operations as entities, operations,
  parameters and fields. It is what apidef's guide decides.
- **Compat level**: a named point in the generator's behaviour history
  that a project pins. sdkgen already uses "edition" for a documentation
  edition, so that word is avoided here.

---

## 2. What exists today

### 2.1 The pipeline, and where the surface is decided

```mermaid
flowchart LR
  spec["API definition<br/>OpenAPI or GraphQL"] --> heur["apidef strategy<br/>heuristic01"]
  heur --> base["base-guide.aontu<br/>rewritten every run"]
  base --> unify["aontu unify"]
  guide["guide.aontu<br/>project corrections"] --> unify
  unify --> model["model<br/>entities, operations, fields"]
  model --> gen["sdkgen<br/>components and templates"]
  kit[".sdk copies<br/>templates, components, features"] --> gen
  gen --> sdk["SDK source<br/>23 targets"]
  sdk --> app["application code"]
  sdk <--> api["remote API"]
```

Names are decided in two places. apidef's strategy
(`apidef ts/src/guide/guide.ts:299`) reads the definition and writes
`base-guide.aontu`, keyed by entity name, on every run; the project's
`guide.aontu` unifies over it. sdkgen's components then turn each model
name into a class, a file, a type and a method per target, with their
own collision rules (`ts/src/helpers/naming.ts:240`: a name "that
another entity already holds" takes "the lowest free number from 2").
Neither step reads
what the previous run produced. The published SDK is the only record of
the published surface, and the pipeline never looks at it.

### 2.2 Six sources of change

| | Source | Example | Who chose it |
|---|---|---|---|
| A | the API definition | a path removed, a field retyped, an `operationId` renamed | the API's owner |
| B | the apidef heuristic | a pluralisation fix that renames an entity | the toolchain |
| C | the project's guide and model | an entity renamed or switched off in `guide.aontu` | the project |
| D | sdkgen's components and templates | a constructor that now returns an error | the toolchain |
| E | features | a default flipped, an option made strict | the toolchain, or the project for its own |
| F | project customisation and platform | an edited `.sdk` template, a language floor | the project, or a dependency |

### 2.3 The migrations already shipped

The repositories document 22 changes that a user had to react to: the
dated sections of
[`upgrade-the-generator.md`](../how-to/upgrade-the-generator.md), the
ten "**Migration.**" paragraphs in the reference and explanation pages,
and the four naming fixes in apidef's `docs/design/derived-names.md`.
Read as data, they say what a compat facility has to handle. The
surface column uses the labels of §3.1, and the source column those of
§2.2.

| # | Change | Surface | Source | Kind | What would have absorbed it |
|---|---|---|---|---|---|
| 1 | Go, Rust, Zig and C constructors return an error (4.48.0) | S1 | D | signature | a new fallible constructor beside the old one, the old one deprecated |
| 2 | An API that declares no authentication receives no key (4.48.0) | S2 | D | default | a level switch |
| 3 | The secrets feature follows the same rule; Basic header now carries the secret (4.49.0) | S2 | E | default, and a fix | a level switch for the rule; the header was a bug |
| 4 | Python sends with the standard library, not `requests` (after 4.52.0) | S1, S2 | D | dependency, trust store | a level switch; the `requests` extra is already the fallback |
| 5 | Ruby classes move under the SDK's module (after 4.52.0) | S1 | D | rename | opt-in top-level aliases |
| 6 | `introOps` returns an empty list (4.48.0) | S3 | D | helper contract | copies that move with the package |
| 7 | Copies older than 4.23.0, models older than 1.3.18 | S3 | D | floor | nothing: a declared break, and `doctor` detects it |
| 8 | Releases up to 4.41.0 fail on a fresh install | S3 | F | dependency drift | exact toolchain pins |
| 9 | Feature options are strict | S1, S4 | D | tolerance removed | a level switch; `config.strict: false` exists for project features |
| 10 | Model `config.options` become runtime defaults; `log` flipped | S1 | D, E | default | a level switch |
| 11 | Cache key includes headers; writes invalidate; `no-store` honoured | S1, S5 | E | behaviour | a level switch, or accepted as a fix |
| 12 | `go.mod` drops `replace` | S1 | D | build procedure | a level switch |
| 13 | The MCP list tool returns `{items}` | S1 | D | result shape | a shape lens; the old shape was refused by clients |
| 14 | Python floor is 3.10 | platform | F | floor | nothing: metadata made true |
| 15 | `point_action_invalid` becomes `point_no_match` | S1 | D | error code | an error-code alias |
| 16 | `result.text` is new | S1 | D | additive | nothing needed |
| 17 | Go `Unwrap`, and a cause on JVM, C# and Rust errors | S1 | D | additive, visible | nothing needed |
| 18 | `direct()` carries `text` | S1 | D | additive | nothing needed |
| 19 | `static_i_p` becomes `static_ip` | S1 | B | rename, merge | the catalogue lock |
| 20 | Names that differ only in case merge (`opt_out`, `optout`) | S1 | B | merge | the lock, or two aliases to one entity |
| 21 | A derived parameter name must be an identifier | S1 | B | parameter rename | the lock |
| 22 | Two parameters of one path must not share a name | S1 | B | parameter rename | the lock; the old name built a wrong URL |

Four things stand out.

**None of the 19 breaking entries came from a user's API.** Three are
additive (16–18). The other 19 originate in the generator, a bundled
feature, the heuristic or a dependency. This corpus is the toolchain's
own documentation, so it cannot show source A; but it does show that the
toolchain is, by its own account, a steady source of breaks, and by §4
that source is the one that never has to break anybody.

**They fall into four kinds, and each kind has one remedy.** Names and
signatures (1, 5, 15, 19–22) want a pin or an alias. Defaults and
behaviours (2, 3, 4, 9–12) want a switch that keeps the old default
until the project asks for the new one. Shapes (13) want a lens. Floors
(7, 8, 14) are deliberate breaks and want a record. The one left over
(6) is a helper whose answer changed under copies that had not moved
with it, which is S3's own problem and already has its fix.

**Several already carry a fallback.** `config.strict: false` (9), the
`requests` extra passed as `system.fetch` (4), and `isAuthActive` (2)
are each a way back to the old behaviour. The pattern exists; what is
missing is that the *default* moved for every existing project at once.

**Some are fixes, and keeping the old behaviour would be wrong.** The
Basic header that dropped the secret (3), the list result MCP clients
refuse (13) and the repeated path parameter (22) were defects. Two of
the remedies are also unsafe as defaults: top-level Ruby aliases (5)
would restore the clash between two SDKs in one process that motivated
the move. Compatibility has to be something a project can decline.

apidef records one more, which has not bitten yet:
`depluralize('analysis')` returns `analysi`. Its decision record leaves
the defect open because "closing it renames public classes", under the
consequence it accepts: "Any change to `depluralize` is a breaking
change to every SDK whose entity it touches" (`apidef ADR.md`,
ADR-001). That is a correctness fix blocked by the absence of the
facility this report is about.

### 2.4 What is already compatibility-shaped

Nothing below is called a compat facility, and each is a piece of one.
Paths that begin `tm/` are under `ts/project/.sdk/`.

| Mechanism | Where | What it is, in this report's terms |
|---|---|---|
| `COPY_FLOOR = '4.23.0'`, `MODEL_FLOOR = '1.3.18'` | `ts/src/action/doctor.ts:206` | declared breaks on S3, with detection |
| `doctor`'s drift classes: `edited`, `stale`, `missing`, `additive`, `superseded`, `resyncPending`, `aliasedDiff` | `ts/src/action/doctor.ts:95` | a classified diff of the project against the toolkit |
| three-way merge of `.sdk` copies (`package update`, `--keep`, `--force`) | `docs/how-to/upgrade-the-generator.md` | migration of project customisation |
| `historicaltree.test.ts` | `ts/test` | old releases' copies still build against this generator |
| `exports.test.ts` with `exports.json` ("it may only shrink") | `ts/test` | a pinned public surface for the generator's own API |
| target aliases (`go~go2`) | `ts/test/alias.test.ts` | two generations of one target side by side |
| `point.alias`, and "every name, in either spelling" | `tm/ts/src/utility/TransformRequestUtility.ts:120` | a request lens: canonical and original spelling both accepted |
| "Type aliases preserve external API" and `// Deprecated: use …EntityBase.` | `ts/project/.sdk/src/cmp/go/Main_go.ts:156` | a hand-written static alias with a deprecation marker |
| `deprecated: f.de` copied into generated config | `ts/src/utility.ts:389` | the deprecation fact, carried and never used |
| `point.co = { version: 2, id: method + ' ' + path }` | `apidef ts/src/transform/contract.ts:21` | a stable wire identity under every name |
| inactive features and plugins are trimmed | `ADR.md`, ADR-002 | compat code can be pay-as-you-go |
| the `struct` library, with `transform`, vendored in 20 targets with a shared corpus | `tm/<target>/utility/struct` | a declarative transform engine already in every full SDK |

### 2.5 What is absent

1. **No record of what was generated.** No lock, no ledger, no baseline
   surface. `api-versioning.md` §6.2–6.3 proposes the stamp and ledger
   and they are not built.
2. **No comparison.** Nothing diffs one generation against the last.
3. **No way to hold a name still.** `base-guide.aontu` is overwritten;
   there is no rename-entity correction, so a project wanting the old
   name switches the heuristic's entity off and redeclares it.
4. **No way to hold a behaviour still.** A default changes for every
   project on upgrade.
5. **No alias generation**, beyond the one hand-written Go case.
6. **No deprecation output.** No component emits a native marker and no
   runtime warns, though the fact reaches the generated config.
7. **No machine-readable migration.** The 22 entries above are prose.
8. **No record of a deliberate break**, beyond the two floors.

---

## 3. Anatomy: five surfaces, two directions, six sources

### 3.1 Five surfaces

```mermaid
flowchart TB
  app["Application code"]
  sdk["Generated SDK<br/>runtime seen through a catalogue"]
  api["Remote API"]
  proj["Project<br/>model, guide, .sdk copies, own features"]
  gen["Generator toolkit<br/>sdkgen, apidef, aontu, jostraca"]
  feat["Features<br/>bundled and project-owned"]
  state[("Stored data<br/>saved entities, caches, cursors")]
  app <-->|"S1 public surface"| sdk
  sdk <-->|"S2 wire"| api
  proj <-->|"S3 project contract"| gen
  feat <-->|"S4 hook surface"| sdk
  sdk <-->|"S5 stored data"| state
  gen -->|"generates"| sdk
```

| | Surface | Between | Its contract is |
|---|---|---|---|
| S1 | public surface | application code and the SDK | names, signatures, types, options, error codes, defaults, in 23 languages |
| S2 | wire | the SDK and the remote API | requests sent, responses understood |
| S3 | project contract | the project's files and the generator | model shape, guide shape, `.sdk` copies, helper exports |
| S4 | hook surface | a feature and the SDK runtime | hook names, the context's shape, utility signatures |
| S5 | stored data | the SDK and what an application saved | entity data keys, cache keys, cursors, tokens |

S2 is `api-versioning.md`'s subject. S3 is the one sdkgen manages
today. S1, S4 and S5 have no facility.

### 3.2 Two directions on each

Backward means the new side works with the old counterpart. Forward
means the old side works with a new counterpart.

| | Backward | Forward |
|---|---|---|
| S1 | application code written for the old SDK builds and runs on the new one | code written for the new SDK runs where the old one is installed |
| S2 | a new SDK talks to an old server | an old, deployed SDK talks to a newer server |
| S3 | the new generator accepts an old project | an old generator, pinned in CI, accepts a project a newer one touched |
| S4 | an old feature loads into a new runtime | a new feature loads into an old runtime |
| S5 | a new SDK reads data an old one stored | an old SDK reads data a new one stored |

The request's "forwards and backwards compatible, indefinitely" covers
four cells that matter in practice. **S1 backward** is the main one: an
application upgrades its SDK and changes nothing. **S2 forward** is the
steady state of every deployed SDK. **S3 backward** is the upgrade
path, and **S5 backward** bites an application that stored
`planet.data()` and reads it after a field was renamed. The forward
cells of S1 and S5 matter for rollbacks, and for a library that accepts
a range of SDK versions.

One relation serves all ten cells: an upgrade is backward compatible
exactly when the matching rollback is forward compatible
(`backward_iff_forward_swap`). The work is in applying it to the right
pair, in the right direction.

### 3.3 Three depths

A change can keep one depth and break another. Google's AIP-180
distinguishes source, wire and semantic compatibility. For S1 the
matching three are source, link and behaviour.

- **Source**: old code still compiles. This is per language. Adding an
  optional field is harmless in TypeScript, and breaks a Rust struct
  literal or an unkeyed Go composite literal.
- **Link**: old compiled code still loads. It matters for the JVM, .NET,
  Swift and C targets, where a recompile may hide a break.
- **Behaviour**: old code still means the same. A default that flips
  compiles and links.

No schema-level check sees the third. That is the standing caveat of
every API differ, and it is why behaviour needs a different mechanism
from names (§6.6).

### 3.4 Sources against surfaces

| Source | S1 public | S2 wire | S3 project | S4 hooks | S5 stored |
|---|---|---|---|---|---|
| A the API definition | names, types, removals | everything | — | — | data keys |
| B the heuristic | names, grouping | — | `base-guide` content | — | data keys |
| C the guide and model | names, activity | — | — | — | data keys |
| D components and templates | signatures, idiom, errors | request construction | copies, helpers | the context and utilities | — |
| E features | options, defaults | headers, retries, auth | feature model shape | hook order and names | cache and cursor formats |
| F customisation and platform | anything | anything | merge burden | project features | — |

Row A is the only one whose changes are outside the toolchain's and
the project's control. Rows B, D and E are the toolchain's. That
asymmetry is the subject of §3.5.

### 3.5 Where a change comes from decides what can be done

This is the report's central inference, and §4 proves the two halves.

- **A toolchain change leaves the wire alone.** A heuristic fix, a
  template rewrite or a naming rule regroups and renames the *same*
  wire operations. The new SDK can still do everything the old one
  did, so the old surface can always be presented on top of the new
  one. For these, a break is a decision somebody made, never a
  necessity.
- **An API change can remove an observation.** If the API no longer
  returns a field, or no longer serves a path, no code in the SDK
  brings it back. The SDK can detect it, warn in advance, and soften
  it; it cannot absorb it.
- **A project change is the project's to make.** The tooling's job is
  to show what it broke and offer the alias.

### 3.6 Three remedies

```mermaid
flowchart TD
  c["A regeneration would change the public surface"] --> q1{"Did the wire<br/>operation change?"}
  q1 -->|"no: generator, heuristic or template moved"| q2{"A name,<br/>or a behaviour?"}
  q1 -->|"yes: the API itself changed"| q3{"Does the new surface still<br/>observe what the old one did?"}
  q2 -->|"name"| pin["PIN<br/>the lock keeps the published name"]
  q2 -->|"behaviour"| lvl["SWITCH<br/>the old default stays until<br/>the project raises its level"]
  q3 -->|"yes"| shim["ADAPT<br/>alias or lens,<br/>old form deprecated"]
  q3 -->|"no"| brk["DECLARE<br/>deprecate, acknowledge,<br/>remove at a major"]
```

**Constrain the function**: do not let the change reach the output. A
pin, a lock, a level. **Adapt the output**: let it change and keep the
old form working on top. An alias, a wrapper, a lens. **Declare the
break**: record it, warn ahead of it, and take it at a major. Every
mechanism in §10's prior art is one of these three.

---

## 4. The abstract structure

The request asked for the general structure of forward and backward
compatibility "at an abstract level, perhaps in Lean, to define exactly
what we can do". [`compatibility/Compat.lean`](compatibility/Compat.lean)
is that statement: 37 theorems over core Lean 4, no Mathlib, on the
toolchain aontu's own definition uses. `lean Compat.lean` checks it and
prints the axioms each headline result rests on; none is `sorryAx`.

A schema is the set of instances it admits. That is the definition
aontu's Lean specification uses for its own order (`spec/Aontu/Order.lean`
in aontu: `Le env a b := ∀ j, Instance env a j → Instance env b j`,
"the question `aontu subsume b a` answers"). So `Backward old new` in
this file is the relation the aontu CLI decides, and the theorems below
are about the gate that §5 runs.

### 4.1 What is proved, and what follows

| Result | It says | Consequence here |
|---|---|---|
| `Backward.trans`, `Forward.trans` | compatible steps chain | a history of passing releases is compatible end to end |
| `backward_iff_forward_swap` | an upgrade is backward compatible exactly when the rollback is forward compatible | one relation, applied in the right direction, serves every cell of §3.2 |
| `full_iff_same` | a change compatible both ways admits exactly the same instances | "both directions, indefinitely" needs added structure; `full` is the wrong gate for growth |
| `replaces_iff` | accept at least as much and return at most as much, if and only if every client that worked still works | requests gated backward, responses forward; nothing weaker is safe and nothing stronger is needed |
| `must_ignore` | a reader that ignores what it does not know tolerates strictly more than the variance rule admits | a tolerant SDK turns some API breaks into non-breaks, so the verdict depends on what the deployed SDK does |
| `Shim.run_comp`, `Preserves.comp` | adapters compose, and a preserving adapter per step gives one for the whole history | per-release shims can carry the oldest surface forward without a limit |
| `shim_of_factorisation` | if old behaviour factors through new, the factorisation is the shim | a rename or regrouping is always absorbable |
| `no_shim_of_lost_observation` | if the new surface cannot tell two worlds apart and the old one could, no adapter restores the old behaviour | a removal is a real break; this is the boundary of what a compat facility can promise |
| `addField_upDown`, `addField_not_downUp` | under an added field old data round-trips and new data does not | an old client that reads, edits and writes back resets what it never saw |
| `Complemented.edit_preserves_complement` | carry what the old shape cannot hold beside it, and an old client's edit leaves it intact | must-preserve, the repair for the line above |
| `Migration.Lossless.comp` | lossless migrations chain | renames never accumulate loss |
| `compatExcept_empty` | compatible except for nothing is plain backward compatibility | a minor is a major with an empty break set |
| `unaffected`, `affected` | a client using nothing in the declared set is untouched; one using a real removal breaks | the break set is the upgrade report, and it is exact |
| `CompatExcept.trans` | across several releases a client need only avoid the union of their break sets | an upgrade across many versions has a computable report |
| `gatePasses_iff` | "every removal was acknowledged" is the same statement as "compatible except for the acknowledged set" | an acknowledgement file is the definition of the gate, not an escape from it |
| `deprecation_window` | mark in one release, remove only the marked in the next: a client with no warning on the first works on the second | the warning predicts the break exactly; running warning-free is the pre-flight |
| `runtime_upgrade_under_pinned_catalogue` | upgrade the runtime under a fixed catalogue and every name still answers | new functionality and the old catalogue are independent |
| `alias_preserves` | through a faithful alias an old name behaves exactly as it did | a rename needs no runtime logic at all |
| `alias_table_iff_covers` | the old catalogue can be kept as aliases exactly when the new one reaches every wire operation the old one named | toolchain renames are always aliasable; API removals never are |
| `merge_extends_both` | if two catalogues agree on shared names, one SDK serves both | old and new names can ship together |
| `collision_needs_namespace` | if one name means two wire operations, no single catalogue serves both | a reused name forces a qualifier; so retired names are reserved |
| `pin_locked`, `pin_fresh`, `pin_ignores_heuristic_on_locked` | under a lock a published name does not move, new operations are named by the current heuristic, and heuristics differing only on locked operations generate the same catalogue | the lock makes heuristic change safe |
| `strict_gate_is_safe` | a checker allowed to answer "undecided", with a gate that fails on it, never admits a break | three-valued verdicts, failing closed |

A shim, in the file's terms, turns each old request into a new one and
each new answer back into an old one:

```mermaid
flowchart LR
  oq["old request"] -->|"shim.req"| nq["new request"]
  nq -->|"new implementation"| nr["new answer"]
  nr -->|"shim.res"| orr["old answer"]
  oq -.->|"what the old implementation did"| orr
```

`Preserves` says the solid path equals the dotted one. The results hold
for any lawful functor of effects, so they cover asynchronous and
failing calls.

### 4.2 What the proofs changed in the design

Three decisions in this report came from proving rather than from
intuition.

1. **The witness for necessity is the tightest client.** `replaces_iff`
   fails for a weaker rule because of a client that sends everything
   the old operation accepted and handles only what it returned. So a
   gate that reads the *published surface* is conservative, and a gate
   that reads *actual usage* (GraphQL Inspector's `considerUsage`,
   §10.4) is a legitimate weakening that needs usage data. They are the same
   theorem with a different `Client`.
2. **Aliasing is possible exactly when the new catalogue covers the
   old.** The proof needs to go from an old name to the wire operation
   and back out to a new name. That is only possible if the wire
   operation is the identity, which is why §5 and §9 key everything by
   it.
3. **The gate and the declared break are one definition.** I expected
   an acknowledgement file to be a pragmatic exception. `gatePasses_iff`
   says there is nothing else a gate could mean.

### 4.3 What the model leaves out

- **Behaviour over time.** An implementation is a function from a
  request to an effectful answer. State across calls, ordering, timing
  and retries are not modelled. A default that flips appears only as an
  element of the universe of "usable things" in the break-set results.
- **Per-language source rules.** Whether an added field breaks a Rust
  struct literal is a fact about what Rust code *uses*. The theorems
  take `uses` as given.
- **Decidability.** Schemas are arbitrary predicates. A real checker
  approximates, and the last section gives the contract it must meet.
- **Relations.** A catalogue is a function from a name to at most one
  wire operation. apidef allows several corrections for one method and
  path. The results generalise; that is not formalised.
- **The link to aontu's own Lean files** is by reading the two
  definitions side by side, not by import.

The research passes found lens laws formalised in proof assistants, and
no formalisation of API or schema compatibility in Lean, Coq, Agda or
Isabelle. That is a null result from a bounded search, not a claim of
priority.

---

## 5. What aontu can decide today

Every verdict in this section is reproduced by
[`compatibility/experiments.sh`](compatibility/experiments.sh): 49
checks, passing on the released aontu 0.76.3 that sdkgen installs and on
aontu `main`.

### 5.1 The gate as shipped

`api-versioning.md` §10.2 records aontu's subsumption work as not
started. That is out of date. aontu now ships:

| Piece | Form |
|---|---|
| the query | `aontu subsume <general> <specific>` |
| the gate | `aontu breaking --against <file or git#rev> [--at <path>] [--mode backward or forward or full] <file>`; `--against` is repeatable |
| verdicts | exit `0` compatible, `1` breaking, `3` undecided, `4` error, `2` usage; undecided fails unless `--allow-undecided` |
| findings | `--format json`: `code`, `path`, `expected`, `actual`, `message`, `severity`, and `sites` with file, row, column and role |
| deprecation | `deprecate(v, {msg, use, since})` marks a value; `--allow-deprecated-removal` downgrades the removal of a marked value to a warning |
| a declared promise | `aontu_policy: hide({compat: backward})` in the document |

Its reference states the two policies this report also reaches:
"undecided **fails** the gate by default (a gate that shrugs is not a
gate)", and "deprecate-then-remove is the supported rename path".

### 5.2 The model as data says nothing useful

The model apidef emits is data: `fields` is a list of records and
`req: true` is a flag. Adding one optional field to it:

| Check | Verdict |
|---|---|
| backward | **breaking** (`compat_required_added` at `$.main.kit.entity.planet.fields.3`) |
| forward | compatible |

A harmless change reads as a break and the directions mean nothing.
This confirms `api-versioning.md` §10.1: the gate needs a
**constraint projection**, in which a field is a type and optionality
is `?`. The rest of this section is about the right shape for it.

### 5.3 Split by direction, the verdicts are right

Requests in closed records, gated backward. Responses in open records,
gated forward.

```mermaid
flowchart LR
  subgraph res["responses: what a caller must handle"]
    direction LR
    no["new returns"] -->|"within"| oo["old returns"]
  end
  subgraph req["requests: what a caller may send"]
    direction LR
    oi["old accepts"] -->|"within"| ni["new accepts"]
  end
```

| | Change | Requests, backward | Responses, forward |
|---|---|---|---|
| A | optional argument and optional response field added | compatible | compatible |
| B | required argument added | **breaking** | compatible |
| C | required response field removed | compatible | **breaking** |
| D | response field made required | compatible | compatible |
| E | response field retyped | compatible | **breaking** |
| F | response field widened to admit null | compatible | **breaking** |
| G | optional argument removed | **breaking** | compatible |
| A | the same growth, gated `full` | **breaking** | |

Every row is what `replaces_iff` requires. The last row is the
no-free-lunch theorem as a command: a symmetric gate refuses growth.

Open against closed is the whole of it. Confluent's schema registry
documents the same flip for JSON Schema: adding an optional field is
forward compatible under open content and backward compatible under
closed content (§14).

### 5.4 Keyed by wire identity, a rename explains itself

The same rename, in two layouts:

| Keyed by | Findings |
|---|---|
| entity name | `compat_narrowed` at `$.planet` and `compat_required_added` at `$.world`: a removal and an unrelated addition |
| wire operation, the name a value | `compat_narrowed` at `.entity`, `expected "world"`, `actual "planet"`, once per operation |

Keyed by name, nothing connects the two findings, and that is the
rename-or-remove-and-add ambiguity every schema tool has (§10.3). Keyed
by wire operation there is no ambiguity, because the identity did not
change. The finding carries both names and is the input an alias
generator needs.

### 5.5 Deprecate, then remove

| Step | Verdict |
|---|---|
| mark an argument `deprecate(string, {msg, use, since})` | compatible |
| remove it, no waiver | **breaking** |
| remove it, with `--allow-deprecated-removal` | compatible, the finding kept as a warning |
| remove an argument that was never marked, with the waiver | **breaking** |
| the waiver together with `--at` | **breaking**: the waiver is lost (§5.8) |

That is `deprecation_window` enforced by a tool: the waiver applies only
to what the previous version marked.

### 5.6 A lock is a layer of ranked defaults

aontu ranks defaults: `*x` outranks `**x`, and a concrete value beats
both. Three files keyed by wire operation, with names as values:

| Layers unified | `GET /api/planet/{id}` | `GET /api/planet` | `GET /api/planet/{id}/ring` |
|---|---|---|---|
| heuristic alone (`**"world"`) | world | world | ring |
| lock over heuristic (`*"planet"`) | planet | planet | ring |
| a correction over both (`"globe"` on one) | planet | globe | ring |

That is `pin`: the published name where the lock has one, the
heuristic's where it does not, the project's correction above both. No
new language feature is needed. Two things in apidef are: its base guide
is keyed by entity name, which unification can only add to, and its
defaults are emitted at rank one (§9.4).

### 5.7 A ledger shape that works

Combining §5.3, §5.4 and §5.6 gives a shape for the recorded surface.
It is laid out by role, so each role takes one anchored call, and keyed
by wire operation, with wire field names as keys:

```
name: close({
  "GET /api/planet/{id}"?: close({ op: "load", entity: "planet",
    field: close({ id?: "id", display_name?: "name", kind?: "kind" }) })
})
in: close({
  "GET /api/planet/{id}"?: close({ id: string })
})
out: open({
  "GET /api/planet/{id}"?: open({ id: string, display_name: string, kind?: string })
})
```

| Change | `--at name`, backward | `--at in`, backward | `--at out`, forward |
|---|---|---|---|
| an operation added | compatible | compatible | compatible |
| the entity renamed | **breaking**, both names | compatible | compatible |
| a public field renamed | **breaking**, wire field and both names | compatible | compatible |
| optional argument and response field added | compatible | compatible | compatible |
| a response field retyped | compatible | compatible | **breaking** |
| an optional response field dropped | **breaking** | compatible | |
| an operation removed | **breaking** | **breaking** | |

The `name` section carries an entry for every field that `out` lists,
and each entry is optional, as each operation is. Optional does not say
the field may be absent. It says a later ledger may add an entry: under
`backward` a new required key is a break, so a ledger with required
entries refuses the very growth that `out` accepts. The script shows
that as a pitfall. A renamed or dropped entry is refused either way.

The two blank cells are those the two builds answer differently (§5.8,
limit 3); the `name` section catches both changes on either build. Each
kind of change lands in one section, with a finding that says what it
is. Names are separated from types, so a rename is never
mistaken for a type change. This is a sketch that the experiments
support, not a schema; the real projection also needs options, error
codes and per-target facts.

### 5.8 Limits found

| | Limit | Where | Effect | Way round |
|---|---|---|---|---|
| 1 | The deprecation waiver is lost under `--at` | 0.76.3 and `main`, both ports: the lookup uses the re-rooted path | a marked removal still fails when anchored | one document per role, or no anchor |
| 2 | A seal inherited from an outer `close()` is ignored | 0.76.3 only; `main` checks the bound, not the flag | a key removed from a nested record reads compatible | write `close()` on each record |
| 3 | An optional key removed from an open record is not reported under forward | 0.76.3 only | a dropped optional response field passes; a required one is caught | the name section catches the field; or wait for the release |
| 4 | One mode per invocation | by design | the caller orients each role | the role-first layout of §5.7 |
| 5 | Finding paths are dotted strings | by design | `$.op.GET /api/planet/{id}.name` is ambiguous when a key holds a dot | keys without dots, or read `sites` |
| 6 | No identity mark on a value | by decision: aontu retired `id()`, "the tree is the namespace" | identity must be the key | key by wire operation |
| 7 | Behaviour is invisible | inherent | a flipped default passes every gate | compat levels (§6.6) |

Limits 2 and 3 matter now: sdkgen's peer range is `aontu >=0.76.3`, and
0.76.3 is what a fresh install resolves. A gate built today has to seal
each record itself, and should raise its floor when the fix ships.
`experiments.sh` reports which behaviour the installed CLI has.

### 5.9 From a finding to a compat record

| Finding | In section | Means | Default remedy |
|---|---|---|---|
| `compat_narrowed`, a string for a string | `name.<op>.entity` or `.op` | an entity or operation was renamed | pin; or alias and deprecate |
| the same | `name.<op>.field.<wire field>` | a public field name moved | pin; or key alias |
| `compat_narrowed`, the key not declared | `name.<op>` | the wire operation is gone | deprecate, acknowledge |
| `compat_required_added` | `in.<op>` | a new required argument | default it, or acknowledge |
| `compat_narrowed` | `in.<op>.<arg>` | an argument's type narrowed | acknowledge, or value map |
| `compat_narrowed` | `out.<op>.<field>` | a response field retyped or widened | tolerant reading, or acknowledge |
| `compat_default_changed` | anywhere | a default moved | compat level |
| `deprecated` | anywhere | use of a marked value | warning |
| `sub_*` | anywhere | undecided | fail, with the reason |

A person still decides between "pin" and "alias and deprecate", and
whether a break is acknowledged. Everything before that decision can be
computed.

### 5.10 aontu's part, stated plainly

aontu can **decide** (the gate), **explain** (located findings with both
values), **carry facts** (`deprecate` marks, defaults, closedness),
**layer** (the lock as ranked defaults), and **validate** the compat
records themselves, since they are model data. It cannot see behaviour,
and it does not execute a shim. The executor already ships in every
full SDK as the vendored `struct` library.

---

## 6. The feature mechanism as a compatibility vehicle

### 6.1 What a feature is

A feature is `main.kit.feature.<name>` in the model: an `active` flag, a
version, the runtime it `needs`, a transport mode, declared options, and
optional plugins. Its source is **copied** from
`tm/<target>/src/feature/<name>` with name replacements
(`ts/src/cmp/Feature.ts`); it is not generated from the model. What the
model contributes at run time arrives through the generated config. An
inactive feature and its files are trimmed (ADR-002).

At run time every feature receives every hook, in one list order
(`ts/project/.sdk/tm/ts/src/utility/FeatureHookUtility.ts`). `featureAdd` can place a
feature before, after or in place of another.

### 6.2 What hooks can adapt

| Hook | A compat use |
|---|---|
| `init` | read the compat records from generated config; wrap the transport where a wire behaviour must hold on every HTTP attempt |
| `PostConstruct` | report only: a deprecated option the client was built with, a level near its floor. It cannot map an option key or move a default (§6.3, point 5) |
| `PostConstructEntity` | attach old accessors where the language allows it at run time |
| `SetData`, `GetData` | map entity data keys between an old spelling and the current one, both ways; this is also the S5 upcast for stored data |
| `SetMatch`, `GetMatch` | the same for match keys |
| `PrePoint` | map an old parameter name forward before the endpoint is resolved |
| `PreSpec` | apply the maps keyed by the resolved wire operation to the arguments. No request exists yet: no URL, method or header |
| `PreRequest` | restore an old wire behaviour on the built request: a header, an auth placement |
| `PreResponse` | read `Deprecation` and `Sunset` headers from the transport's answer |
| `PreResult` | map the parsed body, still in wire names, before the result is extracted from it |
| `PreDone` | map the extracted result back to an old shape; emit a warning once per call site or per name |
| `PreUnexpected` | map an error code back to its old value |

```mermaid
sequenceDiagram
  participant A as Application<br/>old names
  participant S as Generated aliases<br/>static
  participant C as compat feature<br/>hooks
  participant R as SDK runtime<br/>current catalogue
  participant W as Remote API
  A->>S: client.World().load({ world_id })
  S->>R: the current entity, through a deprecated alias
  R->>C: PrePoint, PreSpec
  C-->>R: old parameter names mapped forward
  R->>W: GET /api/planet/{id}
  W-->>R: response
  R->>C: PreResult, PreDone
  C-->>R: result mapped back, warning recorded
  R-->>A: the answer in the shape the caller was written for
```

The runtime already does a little of this without a feature: a request
accepts "every name, in either spelling" of a point's arguments
(`TransformRequestUtility.ts:120`). That is a request lens, written by
hand, for one kind of rename.

### 6.3 What a feature cannot do

1. **It cannot add a name.** `client.World()` has to exist for old code
   to compile, in 23 languages. Feature source is copied, so it cannot
   declare a class or method per model entity. Only a component can.
   Dynamic languages could patch accessors on at `PostConstructEntity`;
   typed ones cannot, and editors and type checkers would see nothing.
2. **It cannot be generated for one change.** The request imagines
   "generating special case custom features". The mechanism has no such
   path today: a feature is a directory per target that somebody wrote.
3. **Its ordering is flat.** Requests must be migrated oldest to newest
   and responses newest to oldest (Stripe, Cadwyn; §10). Every feature
   gets every hook in the same order, so several change modules stacked
   as separate features would run in the wrong order on the way back.
   Only the transport seam nests, the feature initialised last being
   outermost, and it sees HTTP attempts rather than operations
   (`docs/reference/hooks.md`).
4. **It cannot be aliased.** Targets can (`go~go2`); features cannot,
   so two generations of one feature cannot coexist.
5. **It cannot adapt the client's options.** The constructor builds the
   options first: `makeOptions` lays the generated defaults beneath the
   caller's options and validates the result against the generated
   `OPTSPEC`, which refuses a key it does not declare. Features are
   added and initialised after that, and `PostConstruct` fires last
   (`ts/project/.sdk/src/cmp/ts/fragment/Main.fragment.ts`; the 20
   targets that construct a client share the order). An old option key
   therefore fails construction before any feature exists. A default is
   already in place when the first feature is initialised, and every
   feature has read its own by the time `PostConstruct` fires. Option
   aliases and level defaults belong to generation and to `makeOptions`
   itself (§6.5).

### 6.4 The line: static by components, dynamic by a feature

So "a general purpose compat feature" is half of the answer. The
proposal this investigation supports:

- **Compat records** are facts in the model. They are the single
  source.
- **Components** read them and emit the static surface: an alias, a
  wrapper, a kept signature, a native deprecation marker, and the
  option schema and defaults that a client is built with.
- **A `compat` feature** reads the same records from generated config
  and does the dynamic work: key maps, shape maps, error codes,
  warnings.
- **Documentation components** read them a third time for the
  changelog and the migration notes. ADR-004 requires generated text to
  state only what the model declares, so the facts have to be there.

`alias_preserves` matters for cost: an alias for an entity or operation
needs **no** runtime logic. The dynamic half is needed only for keys,
shapes, error codes and warnings.

### 6.5 A vocabulary of compat records (a sketch)

| Record | Static, by components | Dynamic, by the feature | Lossless | Corpus rows |
|---|---|---|---|---|
| `alias.entity` | a second accessor and type name, deprecated | none | yes | 5, 19, 20 |
| `alias.op` | a second method calling the first | none | yes | |
| `alias.param` | an optional old field where arguments are typed | key mapped forward at `PrePoint` | yes | 21, 22 |
| `alias.field` | a deprecated accessor where data is typed | key mapped both ways at `SetData` and `GetData`, and at `PreDone` on an extracted result | yes, with a rule for both present | |
| `alias.option` | the old key kept, deprecated, where options are typed; a key map in generated config | none by a hook: `makeOptions` applies the map before it validates | yes | |
| `alias.code` | a constant | code mapped back at `PreUnexpected` | only if one to one | 15 |
| `signature` | the old signature kept as a wrapper | none | by case | 1 |
| `shape` | the old type kept where typed | a pair of `struct` transforms, up on request and down on result | by test | 13 |
| `default` | the level's value, resolved at generation into the generated config and `OPTSPEC` | none by a hook: the code that implements the behaviour reads the switch (§6.6) | n/a | 2, 3, 4, 9–12 |
| `tombstone` | the name reserved | none | n/a | after a removal |

Each record would also carry an id, the release it dates from, its
source (A–F), the gate finding that produced it, and a deprecation
block: message, replacement, since, until.

Three comments. `alias.option` and `default` are the two records the
feature cannot serve, for the reason in §6.3, point 5: both are settled
before a feature can act, the default at generation and the alias while
the client's options are built. The alias costs a step in each target's
`makeOptions`, which is runtime code, not feature code. Row 15 shows
where a record stops: `point_action_invalid` was folded into
`point_no_match`, so the old code can be restored only if the runtime
still distinguishes the case. That is `no_shim_of_lost_observation` in
miniature. And `shape` is the one
record that is a program rather than a fact. Cambria's operator set
(`rename`, `add`, `remove`, `hoist`, `plunge`, `wrap`, `head`, `in`,
`map`, `convert`; §10) derives both directions from one description. A
closed set of that kind, compiled to `struct` transforms, is safer than
two hand-written transforms that are only hoped to be inverse.

### 6.6 Behaviour needs a level, not a transform

Seven of the 19 breaking entries in §2.3 changed a default or a
behaviour. No shape transform expresses "an undeclared-auth API no
longer receives the key". Stripe's version-change modules mark such a
change as having side effects, and the code that implements it asks
whether the change is active. Go handles them with `GODEBUG` settings
whose defaults follow the `go` line of the module (§10).

The same structure fits here. Each behaviour change gets a **named
switch**. A **compat level** is a preset of switch defaults. A project
pins a level in its model, starting at the level it was created at, and
may override single switches. A new project gets the newest level. The
generator keeps the old branch of each switch until the level falls
below a declared floor, which is `COPY_FLOOR` generalised from the
copies to the behaviour.

The level is a model fact, so its switches are resolved when the SDK is
generated. An option default lands in the generated config and option
schema; a behaviour is a branch that reads the switch from that config.
No hook is involved, and for an option default none could be (§6.3,
point 5).

This is the "minor is a break with a fallback, major is a break
without" rule that OpenAPI Generator states for itself (§10), made into
a mechanism. Its cost is real: every switch is a branch in up to 23
targets, so levels need an expiry policy as much as a retention one.

### 6.7 Three vehicles compared

| | General `compat` feature | Generated special-case feature | Direct `.sdk` customisation |
|---|---|---|---|
| What it is | one bundled feature that interprets compat records | a project feature scaffolded for one change | an edited template or component copy |
| Expresses | the closed vocabulary | anything dynamic, in code | anything, static included |
| Cost of one change | a record | code in each target | code in each target, then a merge at every upgrade |
| Seen by the gate | yes, records are model facts | only what it declares it restores | no, unless a per-target surface snapshot sees it |
| Tested by | shared corpus rows per record kind, once | its own tests in each target | the project |
| Main risk | vocabulary creep | ordering between modules | drift, reported by `doctor` as `edited` |
| Use it for | renames, key maps, shape maps, error codes | a protocol or behaviour change no record expresses | the last resort, and prototypes |

"Generated" in the middle column can honestly mean two things today. A
change expressed as data is "generated" by the general feature reading
generated config. A change that needs code can be *scaffolded* from a
gate finding into a project-owned feature that a person completes. A
feature whose source is generated at build time from the model is a new
capability, and I would not build it before the first two are
exhausted.

### 6.8 Canonical inside, adapters at the edge

```mermaid
flowchart LR
  o1["names published<br/>long ago"] --> hub
  o2["names published<br/>last year"] --> hub
  o3["current names"] --> hub
  hub(("wire operation<br/>METHOD path")) --> rt["one runtime,<br/>current catalogue"]
```

The SDK's inside is always the current catalogue. Old surfaces are
views onto it. The prior art offers three topologies for the views: a
chain walked version by version (Stripe), a hub that every version
converts to and from (Kubernetes), and a direct conversion from any old
version to the current one (Terraform's plugin framework).

For names the choice is already made by the identity. An old name maps
to its wire operation, and the wire operation maps to its current name.
So **name aliases never chain**: the ledger needs the set of names ever
published for each wire operation, not a history of diffs. Only shape
and behaviour changes have an order, and they are few. If they are
owned by the one `compat` feature, it can walk them forward on the
request hooks and backward on the response hooks, and the flat hook
order of §6.3 stops mattering.

---

## 7. Deprecation

### 7.1 Is deprecation a feature?

Partly. It is four things, and only one of them is a feature.

| Part | What it is | Where it belongs | Today |
|---|---|---|---|
| a **fact** | this is deprecated, use that, since then, until then | the model | a field's `de` flag, copied into config and unused |
| a **marker** | the target language's own annotation | components | one hand-written Go comment |
| a **policy** | what happens at run time when a deprecated thing is used | a feature | nothing |
| a **gate rule** | a removal is legal only for what was marked | the gate | the tool exists, nothing calls it |

The fact comes first, because the other three read it. It has three
origins: the API definition (`deprecated: true`, which carries no date
and no replacement), the project (a mark in `guide.aontu`), and the
compat records of §6.5, since every alias implies that the old name is
deprecated in favour of the new one. aontu's
`deprecate(v, {msg, use, since})` is a ready carrier, and it is the form
the gate's waiver understands.

So the answer to "is this also a feature?" is: the *policy* is a
feature, or a plugin of the `compat` feature, and it is the only part
that reaches every target. The table in appendix B shows why. Ten of the
23 targets give a diagnostic at build time, nine give one only in an
editor, a linter or at run time, and the rest have no native marker. A
runtime policy is the one channel all of them share.

### 7.2 The lifecycle

```mermaid
stateDiagram-v2
  [*] --> Active
  Active --> Deprecated: marked, in a minor
  Deprecated --> Active: mark withdrawn
  Deprecated --> Hidden: the project raises its level
  Hidden --> Removed: a major, acknowledged
  Deprecated --> Removed: a major, acknowledged
  Removed --> Reserved: the name is never reused
  Reserved --> [*]
```

- **Marking is always compatible** (§5.5), so it ships in a minor.
- **Hidden** is Kotlin's `ERROR` and `HIDDEN` levels as a state: the
  thing still exists and its use is an error. A project reaches it by
  choice, as a rehearsal.
- **Removal** passes the gate only for what was marked, and only when
  acknowledged.
- **Reserved** is protobuf's `reserved`: `collision_needs_namespace`
  says a retired name given to a different wire operation cannot be
  served beside the old meaning.

### 7.3 The policy, as a feature

A sketch of what it would do, all of it dynamic and so within the
feature mechanism's reach:

- three modes, `silent`, `warn` and `error`, with `warn` reporting each
  deprecated name once;
- a sink the application can replace, defaulting to the language's own
  channel where there is one (Python's `warnings`, Ruby's
  `warn category: :deprecated`, PHP's `E_USER_DEPRECATED`);
- an inventory call that lists what the client has seen used, so a test
  suite can assert it is empty;
- the same handler for server-declared deprecation: the `Deprecation`
  header of RFC 9745 and the `Sunset` header of RFC 8594, which
  `api-versioning.md` §8.5 already assigns to a client-side consumer.

One handler for both origins is the point. An application should not
care whether a thing is going away because the API said so or because
the generator renamed it.

`error` mode is what makes `deprecation_window` usable: a project that
runs its tests in `error` mode and passes has proved it will survive the
removal. Ember's deprecation workflow and Django's
`RemovedInDjangoXXWarning` under `-W error` are the same practice
(§10.1, row 11).

### 7.4 Deprecated is not the same as leaving

Two policies exist in the ecosystems surveyed, and they differ on
whether a deprecated thing is ever removed.

| | Discouraged, kept | Scheduled for removal |
|---|---|---|
| Model | Go: deprecated identifiers stay, under the Go 1 promise | Java `forRemoval = true`; Kubernetes and Ember with stated windows |
| Cost of keeping | must be near zero | accepted for a window |
| Fits | a renamed entity or operation: the alias is static and needs no runtime logic | an API's own sunset; a compat level below the floor; a shape lens with a running cost |

My recommendation follows the cost. An alias produced by a toolchain
rename costs a few generated lines and nothing at run time
(`alias_preserves`), so it should be **kept by default, indefinitely**,
and dropped only when the project asks. That is the literal answer to
"indefinitely compatible" for the class of change where it is cheap.
Kiota does the reverse, removing its compatibility code at each major
and offering `--exclude-backward-compatible` to drop it sooner (§10);
its compatibility code is the generator's, where this would be the
project's own published names.

A deprecation that will end in removal needs an `until`. The evidence
is blunt: Sawant and others found that few clients react to a
deprecation, and that developers ask for a removal date and a severity;
Raemaekers and others found deprecation tags little used before
breaking changes in Maven Central (§10.5). A mark with no date and no
replacement is noise.

### 7.5 What can be deprecated

Entities, operations, fields, parameters, options and error codes on
S1. A feature, a feature option and a target. A compat level, when the
floor approaches. A helper or a template variable on S3. A hook on S4.
The list is the reason deprecation has to be a fact before it is
anything else: it cuts across every surface in §3.

---

## 8. Deliberate breaks

### 8.1 A gate, not a law

The request says compatibility is "not absolute law". The corpus
agrees. The Basic header that dropped the secret, the list result that
MCP clients refused and the path that repeated one parameter (rows 3,
13 and 22 of §2.3) were defects, and preserving them by default would
have been wrong. Row 5 shows a subtler case: the compatible alias would
bring back the fault the change removed.

`gatePasses_iff` gives the shape. A release passes when every removal
has been acknowledged, and that is the same statement as being
compatible except for the acknowledged set. So a deliberate break and
an accidental one go through the same gate. One arrives with a record
and passes; the other arrives without and fails the build.

### 8.2 The acknowledgement

A file in the project, read by the gate. Each entry would name the
finding it accepts (code, path, both values), the reason, the
replacement if there is one, and the release. Three rules keep it
honest:

- **An entry that matches no finding fails.** Otherwise the file rots
  into a blanket waiver.
- **An entry is not a deprecation.** Acknowledging a removal that was
  never marked is allowed, and the report says so.
- **The file is the changelog's source.** A break that is not written
  down cannot ship, so the notes cannot miss one.

The prior art is consistent: .NET's `CompatibilitySuppressions.xml`,
Swift's `--breakage-allowlist-path`, Smithy's suppressions, and the
"approved-breaking artifact" of `api-versioning.md` §7.6.

### 8.3 The break set is the upgrade report

By `unaffected`, a client that uses nothing in a release's break set is
untouched. By `CompatExcept.trans`, the break set of an upgrade across
several releases is the union of theirs. So an upgrade from any release
to any later one has a computable report: the union of the
acknowledgement entries between them, each with its replacement. That
is the machine-readable form of
[`upgrade-the-generator.md`](../how-to/upgrade-the-generator.md), whose
dated sections are that union maintained by hand.

For the generator's own releases the same report can be cut down to
what a project uses: which targets it has, which features are active,
which copies it has edited. For an SDK's releases the generator cannot
see the application, and the report is a manifest: old name, new name,
kind. A person or a codemod applies it.

### 8.4 What a major is

Three rules from the prior art, which fit together:

1. **A minor may break with a fallback; a major may break without.**
   OpenAPI Generator's rule for itself (§10). With compat levels this is
   mechanical: a minor adds a switch whose default depends on the
   project's level, and a major raises the floor.
2. **A major only removes.** Ember's rule: a major introduces nothing
   new; it deletes what was deprecated. Then the last minor before it,
   run in `error` mode, is a complete rehearsal.
3. **The computed bump is a floor the author may raise**
   (`api-versioning.md`, principle 5). The gate says "at least a
   major"; it never says "only a minor" with authority, because
   behaviour is invisible to it.

### 8.5 When a break cannot be reconciled

If one name must mean two different wire operations, no alias helps
(`collision_needs_namespace`). The old surface then needs a qualifier of
its own. Go's semantic import versioning does this with the import
path: `/v2` is a different package, so both majors can be linked into
one program and an application moves a call at a time. sdkgen already
has a lever of this kind in target aliases: `go~go2` puts a second,
separately configured copy of a target beside the first. A break of
that size is a new identity, not a new version.

The cost is the one `api-versioning.md` §11.6 names: several majors,
times 23 languages. Compat levels are the cheaper tool for most
changes, because they keep one codebase.

---

## 9. New functionality over the old entity catalogue

The request: "a user may wish to use new functionality, but retain the
old entity catalogue — how can the generator handle this?"

### 9.1 Why the catalogue moves

The catalogue is recomputed on every run from the definition, the
heuristic and the guide. Each of these has moved it:

- **A heuristic fix.** Rows 19–22 of §2.3, and the `analysi` defect
  that is held open for exactly this reason.
- **An edit to the definition that feeds a derived name.** apidef's own
  guide: a path with no collection segment is named "from its
  `operationId`, so renaming that `operationId` can rename the entity".
- **An addition that collides.** sdkgen gives a name another entity
  holds "the lowest free number from 2" (`ts/src/helpers/naming.ts:242`),
  so which of two entities keeps the plain name depends on the whole
  set, and a new entity can change the answer.
- **A naming rule in a component.** Row 5.
- **A guide edit**, which is the project's own choice.

### 9.2 The catalogue and the runtime are independent

`Compat.lean` models an SDK as a runtime seen through a catalogue:
`sdk r κ = fun n => (κ n).map r`. The runtime gives behaviour to wire
operations; the catalogue says which wire operation a name denotes.
`runtime_upgrade_under_pinned_catalogue` proves what the request hopes:
hold the catalogue fixed, upgrade the runtime, and every name that
answered still answers.

So "new functionality with the old catalogue" is not a hard case in
principle. It is hard today for one reason: the catalogue is not an
artefact. It is recomputed, so upgrading apidef to get a new capability
also re-runs the heuristic over every name.

### 9.3 Six ways to keep it

| | Approach | Keeps names when | Costs | Seen in |
|---|---|---|---|---|
| a | pin apidef | nothing is upgraded | no new capability, no fixes; a definition edit can still rename | today's only option |
| b | version the strategy: keep `heuristic01` frozen, add `heuristic02` | the project stays on the old strategy | every strategy kept forever; all or nothing | protobuf editions; Speakeasy's dated `fixes` |
| c | **lock the catalogue**: record published names by wire operation, ask the heuristic only about new ones | always, unless the project says otherwise | one file; apidef's base guide must change shape | Kiota's lock, Speakeasy's `gen.lock`, protobuf field numbers |
| d | declare the whole catalogue by hand | always | the project owns every name | Stainless's resource config |
| e | take the new names and keep the old as generated, deprecated aliases | the new catalogue covers the old | alias code per target | protobuf-go's old API as a wrapper of the new; the TypeSpec C# generator |
| f | ship several catalogue versions in one package | always | package size, per version | Azure's multi-API packages, since withdrawn |

**Recommendation: (c) by default, (e) on request, (b) for behaviour
rather than names.** The lock holds every published name still at no
cost to the application. When a project wants the heuristic's newer
names it adopts them, per entity or all at once, and the old names
become aliases. `alias_table_iff_covers` guarantees that is always
possible after a toolchain change. (d) is where (c) ends up if a
project edits its lock by hand, and nothing prevents that.

### 9.4 The lock as a layer

```mermaid
flowchart TB
  h["heuristic<br/>names every wire operation<br/>weakest default"] --> u["aontu unify"]
  l["catalogue lock<br/>names already published<br/>default"] --> u
  g["guide.aontu<br/>the project's corrections<br/>concrete"] --> u
  u --> n["one name for each wire operation"]
  n -->|"a name not yet recorded"| l
```

§5.6 shows this working in aontu as it ships. Three things would have to
change around it, all in apidef, and none in the language:

1. **The base guide is keyed by wire operation, with names as values.**
   Today it is keyed by entity name, and unification can only add
   entries to that, never move one.
2. **The heuristic's values are emitted as the weakest default**, so the
   lock outranks them and a correction outranks both. Today they are
   rank one.
3. **The lock is written after a build, and only ever grows.** A wire
   operation with no entry gets the name just generated. An existing
   entry is never rewritten by the tool. A removed operation's entry
   becomes a reserved name.

apidef's ADR-002 makes `guide.aontu` "the only correction surface". The
lock is a record of names already published, not a place to correct
them, and corrections stay in the guide. That reading should be written
into the ADR rather than assumed.

Pinning model names is necessary and not sufficient. sdkgen derives
per-target names from them, and the collision numbering of §9.1 depends
on the whole set. Either the ledger records the per-target public names
too, or the numbering is made stable by assigning it in lock order.

### 9.5 New functionality that is itself catalogue-shaped

Some new capability *is* naming: a heuristic that starts recognising
sub-resources or actions offers new entities and operations over paths
that are already named. The lock does not forbid that. A wire operation
may have several names, and adding one is growth. What the lock fixes
is that an existing name does not move.

The default should still be conservative: a wire operation that already
has a published name gets no second one automatically. A
`catalogue diff` report shows what the current heuristic would say, and
the project adopts what it wants. Unprompted new names are how a
surface bloats.

### 9.6 Where identity is hard

- **A path's parameter names are not identity.** `/planet/{id}` and
  `/planet/{planet_id}` are one operation. The key should be the method
  and the path with its parameters made positional.
- **A real wire rename needs a declaration.** `/v1/planets` becoming
  `/v2/planets` is a removal and an addition as far as any tool can
  know. The schema-evolution literature is unanimous that this cannot
  be inferred safely: protobuf, Avro, TypeSpec and Cambria all take a
  declared identity, and Django's migration tool *asks* a person, with
  "no" as the unattended answer (§10.3). The guide needs a `was`
  assertion, and the tool can propose one when a removed and an added
  operation have the same shape.
- **Several corrections may share one method and path.** The lock holds
  a relation, not a function.
- **Splits and merges.** Two old entities merged into one is two
  aliases to one target. One entity split in two needs aliases per
  operation, not per entity.
- **Fields and parameters** follow the same scheme, keyed by their wire
  name. The model already carries both spellings, which is why the
  request lens of §6.2 exists.
- **The first lock of an existing SDK** is derived from the model
  committed with its last release, which records each point's wire
  identity and its names.
- **A lock is a file under version control**, so two branches adding
  operations will conflict in it. Sorted keys and one entry per line
  keep that mechanical.

---

## 10. Prior art

`api-versioning.md` §4 surveys how providers version, the differ
landscape and where vendors take an SDK's version from. That is not
repeated. This section is about migration: what others do when the
*generator's* output would change.

### 10.1 Recurring patterns

| | Pattern | Seen in | sdkgen today |
|---|---|---|---|
| 1 | a committed state file, so generation is a function of its own history | Kiota's `kiota-lock.json`; Speakeasy's `gen.lock`, with a version per generator feature; Stainless's declared config | none |
| 2 | a snapshot of the public surface and a graded diff | API Extractor's `.api.md`; Kotlin's binary-compatibility-validator `.api` dumps; Go's `api/go1.N.txt`; .NET `PublicAPI.Shipped.txt`; Kiota's surface-diff tests; Elm's `elm diff`, enforced at publish; `buf breaking` in four strictness categories | `exports.json`, for the generator's own exports |
| 3 | a behaviour switch whose default stays old for an existing project | Go's `GODEBUG`, keyed by the module's `go` line and kept "for a minimum of two years (four Go releases)"; Rust and protobuf editions; Speakeasy's dated `fixes` flags, on for new SDKs and off for existing ones; Python's `__future__` | ad hoc fallbacks: `config.strict`, `system.fetch`, `isAuthActive` |
| 4 | a rename done as add the new, keep the old, deprecate, remove at a major | Hickey's accretion argument; Fowler's Parallel Change; TypeSpec's `@renamedFrom`; Avro aliases; AWS SDK for Java's deprecated old names | one hand-written Go alias |
| 5 | compatibility shims *generated* from a baseline | the TypeSpec C# generator; protobuf-go's old API rebuilt as a wrapper of the new; ReBA's generated adapters | none |
| 6 | change modules applied at the edge | Stripe's version-change modules; Cadwyn; Kubernetes conversion; Terraform state upgraders; event-sourcing upcasters | the hooks exist |
| 7 | recorded deliberate breaks | .NET `CompatibilitySuppressions.xml`; Swift's breakage allowlist; Smithy suppressions | two floors |
| 8 | verification by the previous release's consumers | Stainless's `detect-breaking-changes`, which runs the previous version's tests against the new SDK; Pact's `can-i-deploy`; Kubernetes round-trip fuzz tests | `historicaltree.test.ts`, for copies |
| 9 | names from declaration, not inference | Stainless resources; Smithy; TypeSpec ("The TypeSpec should represent the *current state* of the API") | inference, corrected in the guide |
| 10 | several API versions in one package | Azure's multi-API packages, withdrawn in `azure-mgmt-compute` 36.0.0 for size | not done, and not recommended |
| 11 | a deprecation with an id, a since and an until, and a handler that can silence, log or throw | Ember's deprecation workflow; Django's `RemovedInDjangoXXWarning`; Kotlin's `WARNING`, `ERROR`, `HIDDEN`; Java's `forRemoval` | a flag on fields |

### 10.2 The closest designs

**The TypeSpec C# generator** is the nearest thing to what the request
describes. It compares newly generated code with the last released
contract and generates compatibility shims where they differ, and its
documentation lists a generator naming-rule change among the cases. It
is one language and works from a compiled assembly. sdkgen would need
the same idea language-neutrally, from a model-level ledger.

**protobuf-go** rebuilt its first API as a wrapper over its second and
committed to supporting the old one indefinitely. That is option (e) of
§9.3 at the scale of a whole library, and the precedent for "kept by
default".

**Stripe and Cadwyn** keep one current implementation and present older
versions through ordered change modules: Stripe "walks back through
time and applies each version change module"; Cadwyn migrates requests
forward and responses backward. Both run on the server. Nothing in the
structure requires that; an SDK can host the same modules on its own
edge, which is §6.8.

**Go** separates the two kinds of change exactly as §6 does: names fall
under the Go 1 promise and never move, and behaviour changes get a
`GODEBUG` setting with a stated minimum life.

**Kiota** keeps backward-compatible code in its output by default,
marks it obsolete, removes it at its next major, and offers
`--exclude-backward-compatible` for projects that want it gone sooner.
That is the pay-as-you-go switch ADR-002 would want.

**Grafana Thema** built schema lineages with lenses on CUE, which is
the closest relative of "aontu plus lenses". The research pass found it
no longer maintained. I read that as a warning about scope: a general
lens system is a product of its own.

### 10.3 Identity: the rename problem

Every system that tells a rename from a removal and an addition does it
with a **declared** identity. protobuf: "Changing the field number is
equivalent to deleting the field and adding a new field with the same
type." Avro rewrites the writer's schema "using aliases from the
reader's schema". Cambria, PRISM and BiDEL have an explicit rename
operator. Tools that have no identity say they cannot know: Entity
Framework Core "is generally unable to know when the intention is to
drop a column and create a new one … and when a column should be
renamed", and Django's migration autodetector asks, "Was %s.%s renamed
to %s.%s (a %s)? [y/N]", answering no when nobody is there.

Cicchetti and others sort model changes into non-breaking, breaking and
resolvable, and breaking and unresolvable. Those are this report's three
outcomes: compatible, adapt, declare.

sdkgen has an advantage none of these have. Under every public name
there is a wire operation whose identity the toolchain does not choose.
For a toolchain rename the identity is free, which is why the lock and
the alias need no annotation. Only a rename in the API itself needs a
declaration (§9.6).

### 10.4 Theory

- **Variance.** Liskov and Wing's behavioural subtyping has arguments
  contravariant and results covariant, and adds a history constraint
  that warns extra methods are not automatically safe. De Alfaro and
  Henzinger's interface automata say a refinement has "weaker input
  assumptions, and stronger output guarantees". oasdiff encodes the
  same rule per check: "narrowing requests and widening responses break
  clients".
- **Subsumption as compatibility.** CUE: "an API is backwards
  compatible if it subsumes the older one". Its tooling is a Go
  function that "only reports a yea or nay", and there is no command.
  aontu's gate, with located findings and three verdicts, is further
  along than the system it descends from. Habib and others' JSON
  subschema checker uses the same order, left 5.69% of its pairs
  undecided, and notes that one change is fine for a request argument
  and breaking for a response.
- **Lenses.** Foster and others give the laws for a well-behaved lens;
  Hofmann, Pierce and Wagner's symmetric lenses add a complement that
  holds each side's private information. `Complemented` in the Lean
  file is that structure. PRISM classifies each schema operator's
  inverse: perfect for a rename, none for a dropped column, where the
  user supplies "a pseudo-inverse, e.g., populate the column with
  default values". InVerDa keeps the lost data in auxiliary tables.
  Cambria states its own limits: for a scalar that becomes an array
  "perfect compatibility is impossible", and it "does not provide a
  mechanism to look up missing data". Those limits are
  `no_shim_of_lost_observation` met in practice.
- **Accretion.** Hickey: a provider may require less and provide more;
  anything else is breakage; and a rename done by addition is
  accretion.
- **Usage.** GraphQL Inspector grades a change breaking, dangerous or
  safe, and its `considerUsage` option decides whether a breaking change
  "is in fact breaking, based on real usage of schema". That is the
  variance theorem with a narrower client.

### 10.5 Evidence

| Finding | Source | Bearing |
|---|---|---|
| more than 80% of the breaking API changes studied were refactorings | Dig and Johnson, 2006 | most breaks are renames and moves, the aliasable kind |
| about a third of Maven Central releases broke something, minors as often as majors; deprecation tags were little used first | Raemaekers, van Deursen and Visser | a version number is not a gate |
| 83.4% of the upgrades studied complied with semantic versioning; 7.9% of clients were affected by a break | Ochoa and others, 2022 | most breaks hit few clients, so usage data would cut noise |
| 14.78% of API changes broke compatibility; 2.54% of clients were impacted | Xavier and others, 2017 | the same |
| few clients react to a deprecation; developers ask for a removal date and a severity | Sawant and others, 2018 | §7.4 |
| with enough users, every observable behaviour is depended on | Hyrum's Law | the contract of R1 has to say what is *not* promised |
| oasdiff changed two verdicts between versions | its rule tables, v1.11.0 against `main` | a gate's rules are themselves versioned behaviour |

### 10.6 What nobody has, as far as this search found

No generator surveyed combines a lock keyed by wire identity, a
lattice-based diff with located witnesses, aliases generated from that
diff in many languages, and a runtime policy. The TypeSpec C# generator
has the second and third for one language. That is an inference from a
bounded survey.

---

## 11. Synthesis

```mermaid
flowchart LR
  gen["generate"] --> proj["project the surface<br/>constraint form,<br/>wire-keyed, by role"]
  proj --> diff["aontu breaking<br/>against the ledger"]
  diff --> cls{"classify<br/>by source"}
  cls -->|"compatible"| rec["ledger updated"]
  cls -->|"a name moved"| pin["pin, or<br/>alias and deprecate"]
  cls -->|"a behaviour moved"| lvl["compat level switch"]
  cls -->|"the API dropped something"| ack["acknowledge"]
  pin --> cr["compat records<br/>in the model"]
  lvl --> cr
  ack --> cr
  cr --> st["components:<br/>aliases, markers,<br/>option schema, defaults"]
  cr --> dy["compat feature:<br/>keys, shapes, codes, warnings"]
  cr --> doc["changelog and<br/>upgrade report"]
  st --> rec
  dy --> rec
  doc --> rec
```

| Change | Detected by | Default | Who decides otherwise |
|---|---|---|---|
| the heuristic or a component would rename something | the `name` section of the gate | the lock holds the published name | the project, by adopting the new name with an alias |
| the toolchain changes a default | a named switch, not the gate | the project's level keeps the old default | the project, by raising its level |
| the API adds something | the gate, as compatible | it appears | nobody |
| the API renames something | a removal and an addition, with a proposed `was` | fails until declared | the project, in the guide |
| the API removes or retypes something | the gate, as breaking | fails until acknowledged; a warning ships first if the API gave one | the project, in the acknowledgement file |
| the project renames in its guide | the gate | fails until acknowledged, alias offered | the project |
| the project edits a `.sdk` copy | `doctor`, and a per-target snapshot | reported | the project |

**How this joins `api-versioning.md`.**

| Topic | There | Here |
|---|---|---|
| the record of what was generated | the stamp and ledger, §6.2–6.3 | the same artefact, with the shape of §5.7 and the names of §9.4 |
| the gate | a bespoke differ, `apidef breaking`, §7, because aontu's was not started | aontu's gate now ships and gives right answers on a projection (§5); the bespoke differ becomes the oracle, or unnecessary |
| the constraint projection | named as the missing piece, §10.1 | confirmed by experiment, with a layout that works |
| the `compat` feature | robustness: open enums, unknown fields preserved, header consumers, §8 | the same feature, more plugins: key aliases, shape lenses, deprecation policy. Level defaults are resolved at generation (§6.5) |
| deprecation | the header consumer and native marks, §8.5 | the same, as one of four parts (§7) |
| notes for aontu | seven, §10.3 | several are answered by shipped code: repeatable `--against`, findings that carry both values, the deprecation waiver. The identity mark it asks for has since been retired by aontu; keying by wire operation gives the same benefit. Three new items in R11 |

---

## 12. Recommendations

These are directions. R12 is the only one I would start before the open
questions of §13 are answered.

```mermaid
flowchart LR
  R12["R12 spike"] --> R2["R2 ledger"]
  R1["R1 contract"] --> R2
  R11["R11 aontu items"] --> R4["R4 gate"]
  R2 --> R3["R3 lock"]
  R2 --> R4
  R4 --> R5["R5 records"]
  R5 --> R6["R6 feature and components"]
  R5 --> R8["R8 deprecation"]
  R6 --> R7["R7 levels"]
  R6 --> R9["R9 special-case features"]
  R4 --> R10["R10 verification"]
```

**R1. State the contract.** Write down what is promised, so "compatible"
stops meaning whatever the last release did. A proposal:

1. A name an SDK has published keeps working across regenerations until
   the project retires it. A toolchain upgrade never renames.
2. A default does not change for an existing project until the project
   raises its compat level.
3. No break is silent: every one is acknowledged, dated and in the
   upgrade report.
4. A removal the toolchain controls is preceded by a deprecation with a
   replacement and a date.
5. An SDK tolerates what its API adds (the wire axis).

And what is not promised: that an API's removal can be absorbed; that
behaviour outside the declared surface holds; that an additive change
is source compatible in every language; that levels below the floor
survive.

**R2. Keep a surface ledger.** Written at generation, committed with
the SDK: the constraint projection of §5.7, by role and keyed by wire
operation, plus the per-target public names. apidef builds the
projection, which is the builder `api-versioning.md` §10.1 calls for.
Without a record of what was published nothing else here can be
computed.

**R3. Pin names by default.** The catalogue lock of §9.4, as a layer of
ranked defaults between the heuristic and the guide. This holds every
published name still and lets apidef fix its heuristic, starting with
the defect its ADR-001 holds open.

**R4. Gate every regeneration.** `aontu breaking` over the ledger: three
anchored calls, failing on undecided, with an acknowledgement file whose
unused entries fail. Attribute each finding to a source by re-running
with one input changed at a time, as `api-versioning.md` §7.3
describes: a verdict nobody can act on is noise.

**R5. One vocabulary of compat records.** The closed set of §6.5, as
model facts with an aontu schema. Closed matters: each kind is
implemented once per target and tested by shared corpus rows.

**R6. A general `compat` feature, and compat-aware components.** The
feature interprets records at the hooks of §6.2; its parts are plugins,
so an SDK with no records carries none of it. The components emit
aliases, native markers, and the option schema and defaults, which are
settled before any feature exists (§6.3, point 5). Build both for `ts`
first, since ADR-007 makes it the archetype.

**R7. Put behaviour changes behind compat levels.** Named switches, a
level as a preset, a project pin, a floor. The three fallbacks that
exist today become the first switches. Adopt "a minor may break with a
fallback, a major without" as the generator's own rule, and give every
switch an expiry.

**R8. Treat deprecation as fact, marker, policy and gate rule** (§7).
Keep static aliases by default; give every scheduled removal a date and
a replacement; make `error` mode the documented rehearsal for a major.

**R9. Keep special-case features for what no record expresses.**
Scaffold one from a gate finding into the project, owned by the
project. Give ordering to the `compat` feature. Do not build
build-time feature generation until this proves too little.

**R10. Verify with what already exists.** Run the previous release's
generated tests against the new SDK: sdkgen generates tests for every
target, so the consumer suite is free. Add round-trip corpus rows for
each lossless record kind, and the unknown-field and unknown-value rows
of `api-versioning.md` §8.8. Add a per-target public-surface snapshot,
`ts` first. Keep `experiments.sh` as a canary to run when the aontu
floor moves.

**R11. Three items for aontu.**

1. The deprecation waiver is lost under `--at` (§5.8, limit 1). The
   lookup should use the path in the document, not the re-rooted one.
2. Release the two fixes already on `main` (limits 2 and 3), and raise
   sdkgen's `aontu` floor to that release.
3. Give findings a structured path, a list of segments, beside the
   dotted string (limit 5). A gate consumer keyed by `METHOD /path`
   cannot split the string safely.

A fourth is a question rather than a request: whether one invocation
should take a mode per anchor. The role-first layout makes three calls
cheap, so it can wait.

**R12. A spike that settles the open questions cheaply.** One real
definition, the `ts` target, by hand:

1. generate before and after a heuristic change that renames an entity;
2. write the two ledgers of §5.7 and run the gate;
3. apply the lock layering and confirm the name holds;
4. emit one alias with a JSDoc `@deprecated` from a hand-written
   record;
5. run the old generation's tests against the new SDK.

The result is a measured cost for the four primitives, a real finding
stream to design the classifier against, and a yes or no on R2–R6.

---

## 13. Open questions and risks

**Questions.**

1. **Who writes the ledger and the lock?** Model names are apidef's;
   per-target names are sdkgen's. One file with two writers, or two
   files?
2. **Does the first lock freeze today's defects?** A project generated
   before a naming fix has the old name published. Pinning it is
   correct and may surprise. Adoption has to be easy.
3. **Are static aliases kept indefinitely or for a window?** §7.4
   argues indefinitely by default. A project policy could override.
4. **How many levels does the generator keep, and for how long?** Go's
   answer is a stated minimum. Without one, switches accumulate in 23
   targets.
5. **Is the compat level one number across apidef and sdkgen**, or does
   each pin separately?
6. **What is breaking, per language?** An added field is source
   breaking in some targets. The logical gate cannot know; which targets
   get a snapshot gate, and in what order?
7. **Should the gate read usage?** Flows and tests are usage data
   (`api-versioning.md` §9.2). `replaces_iff` says a usage-based gate
   is sound for that usage and no further.
8. **Does S4 need its own level?** A project feature written for one
   hook surface meets a newer runtime after each upgrade.
9. **The MCP and CLI targets.** Their names are consumed by prompts and
   scripts, which no compiler checks. Do tool and flag aliases follow
   the same records?
10. **Which decision records change?** The lock touches apidef's
    ADR-002; compat records are model facts under sdkgen's ADR-001;
    trimming under ADR-002 decides when alias code is carried. Each
    should be amended in the open, not worked around.

**Risks.**

- **Vocabulary creep.** Each new record kind is an interpreter change
  in 20 languages. The set has to stay closed and small.
- **Surface bloat.** Kept aliases double names in documentation and
  completion lists. Markers and a documentation rule have to keep them
  out of the way.
- **False confidence.** "Compatible" from the gate is a statement about
  shape. The report must say what it did not check.
- **The released aontu is laxer than `main`** in two ways (§5.8). A gate
  built on 0.76.3 without per-record seals passes real breaks.
- **A lens pair that is not inverse** corrupts data on write-back.
  Derive both directions from one description, and test the round trip.
- **Lock and reality diverge.** If a release is cut from a tree whose
  lock was not committed, the lock lies. Check it at the release tag.
- **Cheap acknowledgement.** A gate that is easy to wave through is not
  a gate. Unused entries fail, and each entry carries a reason.
- **Cost.** Everything is times 23. Hence `ts` first, a closed
  vocabulary and a shared corpus.

---

## 14. Sources

Retrieved by the research passes on 2026-12-03. Quotations in the text
are from those retrievals. Papers are cited by author and venue.

**SDK generators.**
Kiota: <https://learn.microsoft.com/en-us/openapi/kiota/using>,
<https://learn.microsoft.com/en-us/openapi/kiota/support>,
<https://github.com/microsoft/kiota/blob/main/it/Readme.md> ·
Speakeasy: <https://www.speakeasy.com/docs/sdks/manage/versioning>,
<https://www.speakeasy.com/docs/speakeasy-reference/generation/gen-yaml> ·
Stainless: <https://www.stainless.com/changelog/editions-system-for-the-stainless-config>,
<https://github.com/anthropics/anthropic-sdk-python/blob/main/scripts/detect-breaking-changes> ·
Fern: <https://buildwithfern.com/learn/sdks/current/deep-dives/self-hosted-versioning> ·
OpenAPI Generator: <https://openapi-generator.tech/docs/release-summary/> ·
Smithy: <https://smithy.io/2.0/guides/evolving-models.html> ·
TypeSpec versioning: <https://typespec.io/docs/libraries/versioning/guide/> ·
TypeSpec C# generator, backward compatibility:
<https://github.com/microsoft/typespec/blob/main/packages/http-client-csharp/generator/docs/backward-compatibility.md> ·
Google AIP-180: <https://google.aip.dev/180>

**Schemas and their evolution.**
Confluent schema evolution:
<https://docs.confluent.io/platform/current/schema-registry/fundamentals/schema-evolution.html> ·
Avro specification: <https://avro.apache.org/docs/1.12.0/specification/> ·
Protocol Buffers: <https://protobuf.dev/programming-guides/proto3/>,
<https://protobuf.dev/best-practices/dos-donts/>,
<https://protobuf.dev/editions/overview/> ·
Buf: <https://buf.build/docs/breaking/> ·
CUE: <https://cuelang.org/docs/concept/schema-definition-use-case/>,
<https://pkg.go.dev/cuelang.org/go/cue#Value.Subsume>,
<https://cuelang.org/docs/reference/modules/> ·
Grafana Thema: <https://github.com/grafana/thema/blob/main/docs/overview.md> ·
oasdiff: <https://github.com/oasdiff/oasdiff/blob/main/docs/BREAKING-CHANGES.md>,
<https://github.com/oasdiff/oasdiff/blob/main/docs/CHECKS.md>,
<https://github.com/oasdiff/oasdiff/blob/main/docs/DEPRECATION.md> ·
GraphQL: <https://graphql.org/learn/schema-design/>,
<https://spec.graphql.org/September2025/#sec--deprecated>,
<https://the-guild.dev/graphql/inspector/docs/commands/diff> ·
Django migrations: <https://docs.djangoproject.com/en/5.2/ref/migration-operations/> ·
Entity Framework Core: <https://learn.microsoft.com/en-us/ef/core/managing-schemas/migrations/managing> ·
Habib, Shinnar, Hirzel and Pradel, "Finding data compatibility bugs
with JSON subschema checking", ISSTA 2021:
<https://arxiv.org/pdf/1911.12651> ·
Cicchetti, Di Ruscio, Eramo and Pierantonio, "Automating co-evolution
in model-driven engineering", EDOC 2008

**Versioning architectures.**
Stripe: <https://stripe.com/blog/api-versioning>,
<https://docs.stripe.com/sdks/versioning> ·
Cadwyn: <https://github.com/zmievsa/cadwyn> ·
Kubernetes deprecation policy:
<https://kubernetes.io/docs/reference/using-api/deprecation-policy/> ·
Parallel Change: <https://martinfowler.com/bliki/ParallelChange.html> ·
RFC 9745 (the Deprecation header), RFC 8594 (the Sunset header),
RFC 9413 (maintaining robust protocols), RFC 9170 and RFC 8701
(greasing): <https://www.rfc-editor.org/>

**Language ecosystems.**
Go: <https://go.dev/blog/compat>, <https://go.dev/doc/godebug>,
<https://go.dev/blog/protobuf-apiv2>,
<https://research.swtch.com/vgo-import> ·
Rust: RFC 1105 (API evolution), RFC 2052 and RFC 3085 (editions) ·
Python: PEP 387 (backwards compatibility policy), PEP 702 (marking
deprecations) · Ember's deprecation workflow · Django's
`RemovedInDjangoXXWarning` · Kotlin's `@Deprecated` levels and
binary-compatibility-validator · Swift SE-0260 and
`diagnose-api-breaking-changes` · .NET package validation · API
Extractor · Elm's `elm diff`

**Lenses and bidirectional evolution.**
Foster, Greenwald, Moore, Pierce and Schmitt, "Combinators for
bidirectional tree transformations", TOPLAS 2007:
<https://www.cis.upenn.edu/~bcpierce/papers/lenses-toplas-final.pdf> ·
Hofmann, Pierce and Wagner, "Symmetric lenses", POPL 2011:
<https://www.cis.upenn.edu/~bcpierce/papers/symmetric.pdf> ·
Bancilhon and Spyratos, "Update semantics of relational views", TODS
1981 ·
Cambria: <https://www.inkandswitch.com/cambria/> ·
Curino, Moon and Zaniolo, PRISM, VLDB 2008:
<http://www.vldb.org/pvldb/vol1/1453939.pdf> ·
Herrmann and others, InVerDa, SIGMOD 2017:
<https://arxiv.org/pdf/1608.05564>

**Theory and evidence.**
Liskov and Wing, "A behavioral notion of subtyping", TOPLAS 1994 ·
de Alfaro and Henzinger, "Interface automata", FSE 2001 ·
Lam, Dietrich and Pearce, "Putting the semantics into semantic
versioning", Onward! 2020 ·
Hickey, "Spec-ulation", Clojure/conj 2016 ·
Hyrum's Law: <https://www.hyrumslaw.com/> ·
Dig and Johnson, "How do APIs evolve? A story of refactoring", 2006 ·
Dig, Negara, Mohindra and Johnson, "ReBA: refactoring-aware binary
adaptation of evolving libraries", ICSE 2008 ·
Raemaekers, van Deursen and Visser, "Semantic versioning and impact of
breaking changes in the Maven repository", 2017 ·
Ochoa, Degueule, Falleri and Vinju, "Breaking bad? Semantic versioning
and impact of breaking changes in Maven Central", 2022 ·
Xavier, Brito, Hora and Valente, "Historical and impact analysis of API
breaking changes", SANER 2017 ·
Sawant, Robbes and Bacchelli, "On the reaction to deprecation in
clients of 4+1 popular Java APIs and the JDK", 2018 ·
Bogart, Kästner, Herbsleb and Thung, "How to break an API", FSE 2016

**This repository and its neighbours.** Every file reference in §2, §5,
§6 and §9 was read at sdkgen 4.58.0 (`7e9f6ac`), apidef 8.36.0 and
aontu `main` (`9c9000d`).

---

## Appendix A. Reproducing

```bash
cd docs/design/compatibility
```

```bash
lean Compat.lean
```

```bash
./experiments.sh
```

The Lean file needs the toolchain named in `lean-toolchain`
(`leanprover/lean4:v4.24.1`) and nothing else. It prints the axioms of
16 headline results. The script uses the aontu CLI under
`ts/node_modules`, or the one named by `AONTU`, and exits non-zero if
any of its 49 verdicts differs from this report. Its last section says
which of the two behaviours of §5.8 the CLI in use has.

## Appendix B. Deprecation markers by target

As reported by the research pass; check each against the target's
current toolchain before relying on it.

| Target | Native marker | Who sees it |
|---|---|---|
| `ts`, `js` | JSDoc `@deprecated` | editors and the type checker's language service; no build warning, nothing at run time |
| `go` | a `// Deprecated:` paragraph in the doc comment | `staticcheck`, `gopls` |
| `py` | `@warnings.deprecated` (PEP 702, Python 3.13), `warnings.warn` before | type checkers; a runtime warning, filtered by default |
| `rb` | `Gem::Deprecate`, or `warn …, category: :deprecated` | runtime, off unless enabled |
| `php` | `#[\Deprecated]` (PHP 8.4), `@deprecated` docblock, `E_USER_DEPRECATED` | the engine from 8.4; analysers before |
| `java` | `@Deprecated(since, forRemoval)` with a Javadoc tag | the compiler |
| `kotlin` | `@Deprecated(message, ReplaceWith, level)` | the compiler; the IDE offers the replacement |
| `scala` | `@deprecated("message", "since")` | the compiler |
| `swift` | `@available(*, deprecated, renamed:)` | the compiler, with a fix-it |
| `csharp` | `[Obsolete]`, with a diagnostic id | the compiler, as a warning or an error |
| `rust` | `#[deprecated(since, note)]` | the compiler |
| `c` | `[[deprecated("…")]]` (C23), or the compiler attribute | the compiler |
| `cpp` | `[[deprecated("…")]]` | the compiler |
| `elixir` | `@deprecated` | the compiler, at call sites |
| `ocaml` | `[@@deprecated "…"]` | the compiler, as an alert |
| `clojure` | `^{:deprecated "…"}` metadata | linters |
| `lua` | `---@deprecated`, an annotation for the language server | editors |
| `perl` | `warnings::warnif('deprecated', …)` | runtime |
| `zig` | none; a doc comment | readers |
| `go-cli`, `go-mcp`, `py-data` | the surface is commands, tools and data; a notice in help or description text | users and agents |

Ten targets give a diagnostic at build time, nine only in an editor, a
linter or at run time, one has no native marker, and three have a
surface of another kind. That spread is the argument of §7.1 for a
runtime policy as the common channel.
