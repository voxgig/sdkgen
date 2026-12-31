# Reference: typed models (entity data typing)

How sdkgen turns the API model's type information into per-language typed
models, which helpers own each policy, and how strongly each target enforces
the result.

## The pipeline

1. **apidef** normalizes every OpenAPI field/param type to a canonical
   **sentinel** stored on `fields.<name>.t` and op
   `points[].g.params[].t`. The vocabulary is exported by
   `@voxgig/apidef` as `VALID_CANON` (name → sentinel) plus `CANON_ONE`:

   | Sentinel | Meaning |
   | --- | --- |
   | `` `$STRING` `` `` `$NUMBER` `` `` `$INTEGER` `` `` `$BOOLEAN` `` | scalars |
   | `` `$NULL` `` | null type |
   | `` `$ARRAY` `` `` `$OBJECT` `` | untyped list / open map (no element or nested schema in the model) |
   | `` `$ANY` `` | unknown / unconstrained |
   | `['`$ONE`', [member, …]]` | union (OpenAPI multi-type); members are themselves sentinels |

2. **`canonToType(sentinel, language)`** (`ts/src/helpers/canonType.ts`)
   maps a sentinel to a concrete type name in a target's language. The names
   are the target's own. The `LANG` it exports from
   `src/cmp/<lang>/Language_<lang>.ts` has a `type` part: `canon` holds one
   name per sentinel, `any` the fallback, and `union` the text that joins
   the members where the language has union syntax. It is the *single*
   mapping for the language; components must not keep local copies (the
   README generators `ReadmeRef_<lang>` / `ReadmeEntity_<lang>` pass the
   same `LANG`). An unknown or missing sentinel reads as the language's
   `any` and never throws. A `$ONE` union renders as a joined member list
   where the language declares `union` (ts, js/JSDoc, py, lua/LuaLS, elixir)
   and as `any` elsewhere. One sentinel is the generator's own and in no
   model: `` `$BINARY` ``, which a request type gives to the content of a
   file. A `canon` without a `BINARY` name reads it as `STRING`.
   `ts/test/canontype.test.ts` pins every bundled
   target's names; `ts/test/canonsync.test.ts` asserts each covers apidef's
   exported vocabulary whenever an exporting apidef version is installed.

3. **`opShape.ts`** owns the language-neutral policy:
   - **Type names** — `opTypeName(Name, op)`: `<Name>LoadMatch`,
     `<Name>ListMatch`, `<Name>RemoveMatch`, `<Name>CreateData`,
     `<Name>UpdateData`, `<Name>PatchData` (`OP_SUFFIX`). The entity data type is plain
     `<Name>`. Elixir renders the same scheme snake_cased
     (`<ename>_load_match`, …) derived from the shared `OP_SUFFIX`.
   - **The match type** — ts, go and py also declare `<Name>Match`, the
     type the match takes and returns: `match()` in ts, `MatchTyped` in
     go, and `match_get` and `match_set` in py (`entityMatchItems`). It
     holds every field of the record, every path parameter of a point
     of the entity's operations, and every query, header and cookie
     argument of a point that a slot's handle or an upload session calls,
     each optional. A parameter that shares a
     field's name takes either type: GitLab's project record has a number
     `id`, and its routes take a string, so the member is
     `number | string` in ts, `any` in go and `Any` in py. go writes
     every other member as a pointer with `omitempty`, so a member left
     unset stays out of the match; py declares a `TypedDict` with
     `total=False`. A name another generated type or class, or in go a
     constructor, already holds takes the lowest free number from 2
     (`tsMatchTypeName`, `goMatchTypeName`, `pyMatchTypeName`).
   - **Partiality** — `opRequestShape(ent, op)` decides an op's request
     members and their optionality: op-declared params win (required =
     intersection across alternative points; `$action` points excluded);
     otherwise entity fields with per-op policy (create respects `req`,
     update/patch/list all-optional, load/remove require the `id` field
     where a route of the op takes an `id` parameter, and leave it optional
     like the other record fields where none does, as for `GET /workspace`).
     That is the shape a generated example passes. The type takes
     `opTypeShape(ent, op)` instead: every alternative route's parameters,
     each required only where every route requires it and otherwise
     optional with `requiredBy` naming the routes that require it, which
     the `c`, `cpp` and `elixir` type comments name, and of either type
     where routes type it differently. The type's members are the
     example shape's, in its order, then the parameters only other routes
     declare, so a member keeps its position when a route adds one. Where
     the example passes the entity's fields, the type keeps them.
   - **A body op takes its request, not the record** — create, update and patch
     take their route and query params plus the names the point's request
     body declares: `bf` for a JSON body, and the names of `rb.fields` for a
     form or a multipart one, as they are on the wire. A name has the type
     of the entity field it stands for, and never stands for a read-only
     (`ro`) one. A name that no entity field carries is an optional member
     of any type. Create takes a field's own requirement for create
     (`op.create.req`) over its record-wide `r`, and the type of an action's
     body requires nothing. Where the model names no member of the body, as
     for raw bytes, or for a GraphQL input object in a model from before
     apidef 11.6.0, the type takes every active field, each optional, and no
     example passes one. A definition can also declare a JSON body without
     naming its fields (`bf: false`). The type then takes any name beside the
     params, which `opTypeShape` says as `open`: an index signature in ts and
     js, `dict[str, Any]` in py, and a `[string]` field in lua. The REFERENCE
     says so for the operation. An operation that declares no
     body (`nb`) adds no member, so its type holds its params alone, or
     nothing where it has none. apidef records `nb` from 11.0.0, and an
     earlier model takes every active field there too. A point that no
     definition describes takes every active field as the model states it.
     Where the op has several endpoints, a member is required only where
     every endpoint sends the field and the field requires it. A field that
     only some of them send is optional, and its member records the
     endpoints that send and require it (`requiredBy`), which the `c`, `cpp`
     and `elixir` type comments name. Which of them require it is what each
     endpoint's own body says (`br`, or the `required` of a form's field),
     and where the model does not record that, what the field says. An
     example passes what the endpoint it reaches requires. The type goes by
     the field alone, so a call that compiled with an earlier model still
     does.
   - **A GraphQL call takes what its document sends** — the arguments of the
     operation, and the fields of the input object that is the whole request.
     A document without such an object sends its arguments alone, so the type
     of any operation holds no field of the record there. In `ts` and `js` the
     type of an operation without arguments refuses every name, where an empty
     type would take any value.
   - **A match op takes the body it sends** — a list, load or remove whose point
     has a method that takes a body (POST, PUT, PATCH or DELETE) and records
     `bf` takes those names after its route and query params, each optional.
     `requiredBy` names the endpoints whose body requires one, where the
     model says so, and an example passes what its own endpoint requires. A
     DELETE sends a body only where the call gives a name of it. In a load
     or a remove a name has the type of the entity field it stands for. In a
     list it is of any type unless the field records one for the list
     (`op.list.type`), because a list's record is typed by its answer. Where
     the type holds the record's fields, a name that is one of them takes
     either type.
   - **A file is typed by its content** — a part that the definition marks
     binary, in a multipart body, is a `` `$STRING` `` field of the record,
     since the JSON of an answer holds a text there. `opTypeShape` gives the
     part the type [File content](#file-content) lists, and the record keeps
     its string. A name that one endpoint takes a file under and another a
     text takes either type. The content of a raw body is the last member,
     `$body`, always optional. `opRequestShape` gives neither: an example
     shows the text, which every target sends as the part's content.
   - **Headers and cookies are arguments** — the header and cookie params of
     a point follow every other member, each under its name in the model and
     required as the definition says. From apidef 11 that is the name the
     definition declares, as `X-Request-Id`, and earlier versions write it in
     snake case. Each such item of `opTypeShape` names
     where it goes (`in`) and what it is called there (`wire`), which the
     REFERENCE lists. The fact pass marks the ones that a client sends by
     itself, as the `fact.sent` of the param. One marked `credential` carries
     the client's own credential, by any scheme the model declares, and is no
     member. One marked `default` is a header of `main.kit.config.headers`,
     and is optional. The runtime sends the argument in place of a header of
     that name from anywhere else.
   - **The client's own credential in the query is optional** — a definition
     can declare its key as a query param too, required on each operation. The
     fact pass marks it `credential` as well. It stays a member, since a call
     can give the key where the client holds none, and a program that leaves it
     out compiles. `requiredBy` names a route for it only where
     [it still chooses that route](model.md#api-model-attributes).
   - **An action beside a plain route takes its own** — `opTypeShape` also
     returns `actions`, the shape of each action of such an op: the params,
     headers and cookies of that action's points as they require them, and the
     names of their body, each optional and of any type, with `requiredBy` for
     one that an endpoint's body requires. `ts` and `js` write them as a
     union on `$action`, `<Name><Op>Action`, which the op's argument takes in
     place of the plain type. The plain type keeps its index signature and an
     optional `$action` of any string, so a call that types its action as a
     string still fits it. An op made of actions alone has one type, whose
     members are required only where every action requires them. No other
     target types an action's call.
   - **Collision handling** — two entity names whose PascalCase forms
     meet once case is ignored never reach an emitter: generation renames
     one of them on the model first (see
     [the model reference](./model.md#mainkitentityname)). `entityClassName`
     keeps entity *class* names unique. Data/op *type* names cannot be
     renamed (fragments reference them by token), so
     `entityTypeCollisions` / `warnEntityTypeCollisions` detect what
     remains: one entity's data type that equals the op type of another,
     such as an entity `planet_load_match` beside `planet`'s
     `PlanetLoadMatch`. Every emitter warns loudly
     (`point: entity-types-name-collision`). Fix those in the model
     (rename/alias an entity).
   - **Names a language reserves** — the bare entity data type takes a
     suffix where the language already owns its name: `Type` in ts
     (`Record`, `Context`), c, java, kotlin, php, py, rb, rust, scala and
     swift, and `_type` in elixir, where a built-in type such as `mfa`,
     `node` or `port` cannot be redefined (`@type mfa_type`). The suffixed name is assigned over the whole
     entity collection, active or not, so it never lands on a name another
     entity derives: when `map_type` already holds `MapType`, `map` takes
     the lowest free number (`MapType2`), as `mfa` takes `mfa_type2` beside
     an entity named `mfa_type`. PHP compares class names ignoring case, so
     it folds case in that comparison, and in the one that keeps an
     entity's class apart from another entity's data type: `FooEntity`
     beside `Fooentity` becomes `FooEntityClient`. The op types keep the
     plain stem, since their suffix already sets them apart.
   - **An accessor named like a part of the client** — the method or function
     that stands for an entity takes an underscore in a language whose client
     has a member of that name, or that keeps the word for itself:
     `client.Direct_()` in go for an entity `direct`, `client.None_()` in py
     for `none`. In elixir it takes `_entity` (`end_entity`), numbered the
     same way when another entity already has that name. In every other
     language the entity keeps its plain accessor.

4. **`EntityTypes_<lang>.ts`** (scaffold, `ts/project/.sdk/src/cmp/<lang>/`)
   renders the typed model file per target. Emitters fetch the entity
   collection with `only_active: false` and filter on `name` only, so the
   typed model covers **every** entity, active or not. The consumer
   scaffold's `Root.ts` generates entity code for active entities alone
   from create-sdkgen 0.31.1, but one scaffolded earlier generates it for
   every entity, and a project keeps its `Root.ts` until it re-scaffolds:
   without a type for each inactive entity, such a project does not
   compile. [Names in a type module](#names-in-a-type-module) says what an
   emitter does with a name that is no identifier in its language.
   `ts/test/entitytypes.test.ts` renders each emitter against a fixture
   model (inactive entity, fieldless entity, non-identifier field, `$NULL`
   field, `$ONE` union) and asserts on the output. It also runs one fixture
   through all of them and fails when an entity's data type lacks a field
   of its model, or when a load with no `id` route requires `id`.

## Names in a type module

A field or an argument has the name the API gives it, and many are no
identifier in any language: a form's part `expand[]`, a query parameter
`page[size]` or `$top`, a header `X-Request-Id`. A call passes such a name as
it is, as a key of the map it sends. What the type declares depends on the
language:

| Targets | A name that is no identifier | A reserved word |
| --- | --- | --- |
| ts, js, rb, lua, elixir | quoted, `"page[size]"` | kept |
| py | quoted | quoted |
| go | its words in camel case, `PageSize`, beside the name in the `json` tag | the same, `For` |
| c, rust | its words in snake case, `page_size`, and a comment with the name | `for_`, and a comment with the name |
| swift | its words in camel case, `pageSize`, and a comment with the name | `for_`, and a comment with the name |
| cpp, java | left out, and named in the type's comment | `for_`, and a comment with the name |
| csharp | left out, and named in the type's comment | `@for` |
| kotlin, scala | left out, and named in the type's comment | backquoted |
| php | left out, and named in the type's comment | kept |

The type's comment also says which of the names it leaves out are required.
Generation logs one line for each such target with their count
(`point: entity-types-skipped`), and each name at debug level
(`point: entity-types-skip-field`). `go` does the same for a name that a `json`
tag cannot hold, such as one with a comma.

Names that meet in one form are told apart by a number. In `c`, `pageSize`,
`page[size]` and `page_size` give `page_size2`, `page_size3` and `page_size`,
since a name that is its own form keeps it.
[`memberNames`](./api.md) decides this for `c`, `rust`, `swift`, `cpp` and
`java`, and `go` numbers its fields in the order of the type.

Kotlin gives each property a method that reads it, and `Data` and `data` would
share one, `getData`. So the later of the pair has no such method: it is a
field of the class, marked `@JvmField`. Kotlin code reads both by name, and
Java code reads the later one as a field.

## File content

What a request type gives a part that takes a file, and the `$body` of a body
of bytes:

| Targets | Type |
| --- | --- |
| ts, js | `Uint8Array`, `ArrayBuffer`, `Blob`, a source or a string |
| py | `bytes`, `bytearray`, `memoryview`, a source or a `str` |
| go | `[]byte` |
| java, csharp | `byte[]` |
| kotlin | `ByteArray` |
| scala | `Array[Byte]` |
| swift | `Data` |
| rust | `Vec<u8>` |
| c | `BinarySource` |
| lua | a string, or a source, which is a table |
| elixir | a binary, or a source, which is a struct |
| cpp, php, rb | the language's string, which holds bytes |

A source is what `client.binary.bytes(data, { name, type })` builds, for a
part that has a name or a media type of its own. A string is sent as its
UTF-8 content. In ts, js and py a `$body` takes a stream or a file object as
well. In `go`, the typed `CreateTyped`, `UpdateTyped` and `PatchTyped` send
bytes as they are. A single part that needs a source goes through the untyped
`Create(map[string]any{…})`, and a part that takes a list of files takes
bytes and sources in either call.

A part that takes a list of files is an untyped list in every target. A file
that travels as text inside a JSON or a form-encoded body stays a string.

## Per-target enforcement tiers

The same policy renders with different strength per target — a deliberate,
per-language decision:

| Tier | Targets | What you get |
| --- | --- | --- |
| Enforced | ts, py | Types on real op signatures (`load(reqmatch?: <Name>LoadMatch): Promise<<Name>>`; TypedDict annotations), and on the match (`match()` in ts, `match_get`/`match_set` in py). ts also binds the generic base `<Sdk>EntityBase<D>`, and admits a call without a required header where it passes the control argument, whose `headers` can hold one. |
| Additive wrappers | go | Untyped `Load(map[string]any)` kept (go-cli/go-mcp dispatch through it); typed `LoadTyped`/`DataTyped`/`MatchTyped` wrappers convert at the boundary. |
| Annotations | js (JSDoc + shipped `jsconfig.json`), php (PHPDoc), rb (YARD), lua (LuaLS; the types module is `require`d by the main module), elixir (`@spec` on ops referencing the Types aliases) | Tooling-visible types; permissive native signatures. An op of php or rb takes an object of a typed class too, and leaves out its unset members. |
| Documentary | csharp, java, kotlin, scala, swift, dart, rust, c, cpp | Compilable reference records/structs mirroring the shapes; ops stay on the loose runtime type. dart additionally generates `fromMap`/`toMap`. |
| Dynamic (no typed model) | clojure, haskell, ocaml, perl, zig, lean, plus the consumer targets go-cli, go-mcp, py-data and the packaged seneca-provider | Single dynamic value type throughout; README type columns are documentary. A consumer target has no typed model of its own — it reaches types, where they exist, through the SDK it wraps. |

The types of the `js` SDK are in `src/<Name>Types.js`, a module that exports no
value. A file refers to a type by its import, as each operation of an entity
does, such as `import('../DemoTypes').Planet`. So an entity can have the name of
a global, such as `Blob`, and a checked file reads either one. A list is
`Array<*>`, whose `*` is any type in JSDoc.

## Known gaps

- No array element types, nested object schemas, enums, or formats in the
  model — `$ARRAY`/`$OBJECT` cap at untyped list / open map everywhere.
  Extending this starts in apidef's model, not in the emitters.
- The entity data type takes each field's requiredness from the model's
  record-wide `r`, which apidef merges from the request and the response
  schemas, and its nullability from the field's type. The model carries no
  requiredness or nullability of the response alone, so a field the request
  requires reads as required in the record type.
- The model names the parts of a form or multipart body with neither a type
  nor a requirement of their own. A part takes both from the entity field it
  stands for, and one that no field stands for is optional and of any type.
- `list` ops return `T[]` via op-kind inference in the op fragments, not
  via a sentinel.
- A JVM method takes at most 255 parameter slots. So a Java or Scala type
  of more than 254 fields, and a Kotlin type of more than 245, is a class
  with a constructor of no arguments and a mutable member per field, rather
  than a record, case class or data class.
- Optionality fidelity varies by tier: type-level (`?`/`Option<T>`) in
  ts/py/csharp/swift/rust; inherent nullability on the JVM; comment-only in
  c/cpp; dart renders all fields nullable and notes requiredness in docs.
- In a plain call of an operation, an entity's match fills path parameters
  alone. A query parameter reaches that request only through the operation's
  own argument, typed by `<Name>*Match`. `<Name>Match` carries a query,
  header or cookie argument only where [a slot's
  handle](./features.md#the-handle) or an upload session sends it.
- The documentary-tier targets deliberately do NOT wire types into op
  signatures. Promoting one to go's additive `*Typed`-wrapper tier is a
  per-language feature (conversion helpers + wrappers), and needs
  that language's toolchain available to verify.

## Porting checklist (new language)

See [author-a-new-language](../how-to/author-a-new-language.md): give the
target's `LANG` a `type` part (`canon` and `any`, plus `union` if the
language has unions), copy an emitter of the matching tier, keep the shared
`opTypeName`/`opRequestShape` policy, wire it into `Main_<lang>.ts`, and
extend `canontype.test.ts`/`entitytypes.test.ts`. Nothing in the generator's
own source changes: a target in a package adds its language the same way.
