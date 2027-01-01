# Reference: the model schema (`.aontu`)

The **model** is the single structured object that drives generation. It
is assembled by `aontu` from several `.aontu` fragments and constrained
by the base schema in [`ts/model/sdkgen.aontu`](../../ts/model/sdkgen.aontu).

A model is the unification of:

1. **API model** — entities, operations, points, fields, flows, and API
   `info`, produced by `@voxgig/apidef` from the OpenAPI spec.
2. **Base schema** — `ts/model/sdkgen.aontu` (this repo): defaults and
   constraints for targets, entities, features, options.
3. **Target / feature / option definitions** — added into the project's
   `.sdk/model/` by `target add` / `feature add`.

## API model attributes

Entity `fields` is a map keyed by each field's `n` (name). A field has `h`
(human title), `t` (validation shape), `r` (required), and `a` (active).
Optional metadata uses `sh`, `ro`, `wo`, `de`, and `fo` for short description,
read-only, write-only, deprecated, and format.

Operation points use `a` (active), `k` (transport), `m` (method), `o` (source
path), `s` (segments), `r` (renames), `t` (transforms), `g` (arguments), and
`q` (selectors). Optional `co` identifies the source operation, `li` supplies
live-test hints, and `gq` describes GraphQL. Optional `bf` lists the
properties the point's JSON request body declares, or is `false` for a JSON
body that declares none. Optional `br` lists those of them that this body
requires, or is `false` where it requires none, and a field of a form's `rb`
that the form requires has `required: true`. apidef records both from 11.4.0.
The [types and the examples](typed-models.md#the-pipeline) read them,
and the generated config leaves the `required` of a form's field out. Optional
`nb` is `true` where the operation declares
[no request body](#an-operation-that-declares-no-body) and its method may
carry one. Optional `cr` records what apidef reads of the point's credential:
`required`, `optional`, `none` or `unspecified`, from the operation's
`security`, or a guide's `contract.security` for it. It is `none` where no
scheme is declared, and `unspecified` where one is and neither says. A scheme
counts as declared where the definition declares one or the guide's
`security` does, and the model does not record which, so over a definition
that declares no security, a scheme the guide declares makes every operation
the guide does not correct `unspecified`. Arguments use `a`, `k`, `n`, `r`,
and `t`; `or` preserves the original name and `ex` supplies an example.

apidef writes `cr` from 8.39.0. `configDefinition` gives each point
`credential` from it, and a point without `cr` reads as `unspecified`, which
is not `none`: the definition did not say. Every target's generated config
carries it, and no generated runtime reads it. The README quick starts read
it through [`main.kit.fact.quick`](#what-a-quick-start-shows-of-the-credential).

Optional `sv` lists the servers the operation declares for itself, or those
its path item declares where it declares none, in declared order. Each has
`url`, with each variable that has a default at it, and may have `description`
and `variables`. apidef writes `sv` from 11.0.0. Where a default changed the
URL, a later apidef also writes `template`, the URL before the defaults went
in. `configDefinition` gives such a point `servers`, each with its `url`, its
`template` where it has one and, where it declares any, `variables` mapping
each name to its default. Every target's generated config carries it, and the
client of every bundled target sends the operation to the first server unless
the caller sets `base`. Each variable of its `template`, else of its `url`,
takes the value of the `server.variable` option under the variable's name,
else its default; a call that leaves one without a value fails with
`server_var_required`. A variable that opens the URL stands for its origin, so
a value that names no scheme and is not a path gets `https://`, as apidef
gives it. The language pack's targets send the operation to the client's base
until the pack is updated. In the bundled targets each server is also one of
the API's origins for that operation's requests, so a redirect between it and
the base's origin keeps the credential.

An operation itself takes `active: false` to leave it out of the SDK, as in
`main: kit: entity: planet: op: remove: active: false`. Generation removes such
an operation before anything reads the model, so no target's code, document or
test names it, and a flow step on it is made inactive as below.

Flow steps use `a`, `o`, `i`, `m`, `d`, `s`, and `v` for activation,
operation, inputs, match, data, mutations, and assertions. Inactive steps
are omitted from generated tests. Generation also makes a step inactive when
its call reaches no route of its operation, because the SDK refuses that
call: every route is an action the step does not name, or needs a path
parameter the step does not give. Such a step is also marked `unreachable`,
and the TS and JS live suites still run it, resolving each route's inputs and
naming an action themselves. A step on an operation the entity does not have
is made inactive and marked `unreachable` too, and every live suite reports it
`excluded`. Ancestor chains contain checked entity addresses
such as `path($.main.kit.entity.planet)`. Each address stands alone or
inside a record that gives the link's kind, as
[`relations`](#what-an-entity-belongs-to-relations) describes.

Components read this compact model directly. `configDefinition` projects
it into the descriptive attribute names used by runtime hooks. Live-test
schema facts come from the resolved specification supplied by Apidef;
points contain no embedded JSON contracts. Regenerate older API models
before using these templates.

A header, cookie or query argument goes out where its kind puts it, and a
create, update or patch leaves its name out of the body, unless the body
keeps that name too. `configDefinition` marks such an argument
`field: true`, and the SDK then sends the call's one value in both places.
The body keeps a name that `bf` lists, or that the `fields` of a form or
multipart body declare. On a point with neither it keeps every active field's
name, and it keeps none on a point that has `nb` or whose `bf` is `false`. It
never keeps the name of a field marked `ro`. A path parameter is left out by
the same rule, under its own name and under the entity's id alias.
`configDefinition` lists the names to leave out as the point's `args.path`,
less any that the point's request transform reads. Pinned by
`ts/test/actionstrip.test.ts`, and through every target's own SDK by the media
probe in `ts/test/generatedcompile.test.ts`.

An argument that is a list or a map goes out as its parameter declares. A query
argument follows the `style` and `explode` that `configDefinition` takes from it.
One in a path or a header is in OpenAPI's `simple` form: the items, or each name and
its value, with commas between them. A list or a map inside another goes out as its
JSON text, such as `{"a":1}`, under every style but `deepObject`, which sends it
[in brackets](#values-in-brackets). The media probe pins both.

**An argument that the client sends by itself does not choose the route.** One
kind carries the client's own credential, by any scheme the model declares, and
the other has the name of a header in `main.kit.config.headers`. The definition
can require either on an endpoint, and a call reaches that endpoint without it.
An endpoint asks for such an argument only where it would otherwise take the
calls of another, both without an action or both with the same one: an endpoint
that asks for the same names, or a later one that asks for those and more. A
call then reaches the first by passing the argument. The fact pass writes what
is left of the names in `q.exist` on the point as `fact.exist`, and leaves `q`
as apidef wrote it. [`pointSelect`](api.md#typing-helpers) reads the two
together, and `configDefinition` gives the result to the runtime as the point's
`select`. Pinned by `ts/test/sentarg.test.ts` and `ts/test/routing.test.ts`.

**An endpoint gives way to one that asks for more of what a call gives.** The
runtime takes the endpoint whose path a call names most closely, and among equals
the first. For a `load`, a `list`, or a `remove`, that can pass over an endpoint
that asks for all the chosen one does and for more, where the rest isn't in its
path. The fact pass writes the names it asks for beyond the other's on the other
point, as `fact.unless`: a list with one list of names for each such endpoint. A
call whose own argument gives every name of one of those lists does not take the
point. The fact leaves out an endpoint whose further names the point itself
declares, and every write, since a body can hold a field of that name.
[`pointSelect`](api.md#typing-helpers) gives it as `unless`. Pinned by
`ts/test/sentarg.test.ts` and `ts/test/makepoint.test.ts`, and through every
target's own SDK by the media probe.

**An endpoint that ends an upload in parts is no one's example.** The
completion of such an upload can be a plain `create` of the file's own entity,
which takes the key of an upload. The fact pass marks each endpoint that a
session of the dialect [`parts`](#files-what-a-project-declares-and-reads)
completes by as `fact.completes`. An example shows another endpoint of the
operation where there is one. Pinned by `ts/test/opshape.test.ts`.

A point's request transform `t.req` can map each body field to one field of
the request data, as `` { cardSettings: '`reqdata.card_setting`' } `` does.
The key is the API's original name and the reference holds the SDK's
canonical name. On such a point the SDK reads each field under its canonical
name, else under its original name, and sends it under the original. Given
both, the canonical value is sent, once. A key of the data that the transform
does not name goes into a JSON body under the name the caller gave, unless
it is a name, in either spelling, of a path parameter or of a header, cookie
or query argument, the entity's id alias, or a key starting with `$`. So a
field the model does not declare reaches the API, and so does an entity
field the body leaves out, such as `id` on a create. A field nested inside a
body field is sent as given and never renamed. A function transform, a
transform of any other shape, and a form or multipart body send only what
the transform names. Pinned by `ts/test/bodyfields.test.ts`, and through
every target's own SDK by the media probe.

With the `validate` feature on, the check reads a body the same way: a field
given under its original name is checked as its canonical field, and with
`strict: true` a key that is neither spelling of a declared field is refused
before the request is built.

### Request and response bodies

A point's `rb` is its request body and `rs` its success response, when either
is not JSON alone. Each has a `kind` of `json`, `raw`, `multipart` or `form`,
the `media` type, `binary` for a raw body of bytes, and for a multipart or
form body the `fields`, each with `name`, `binary`, `list`, `join`, `media`
and `style`. `configDefinition` passes them to the runtime as the point's
`body` and `response`.

A target at the `encoded` codec tier (`codec.tier`, below) sends each kind
as declared:

| `rb.kind` | Sent as |
| --- | --- |
| `json` | The request data, as JSON. |
| `raw` | The `$body` of the data, as given, under the declared media type. A number or a boolean goes as its text. |
| `form` | `application/x-www-form-urlencoded` pairs. |
| `multipart` | `multipart/form-data` parts, under a random boundary. |

A form or multipart body carries the fields the point declares, in the
declared order, then any other key of the data in code point order. A `list`
field repeats once per item, a field with `join` sends its items joined by
that delimiter, and an absent field sends nothing. A map, or a list inside a
list, goes out as its JSON text, such as `{"a":1}`. A field whose `style` is
`deepObject` sends every list and map [in brackets](#values-in-brackets)
instead. apidef writes that style from 11.8.0, where the definition's
`encoding` declares it for the field. A field marked `binary`
carries a file. Its value is a source built by `client.binary.bytes(data,
{ name, type })`, a platform `Blob` or `File`, bytes, or a string. A string is
sent as its content and never read as a path. Another value goes out as its JSON
text, and one that JSON has no form for, such as a path object or a function,
fails the call with `request_body_encode`. A file part names the base name
of the source's name, or no filename when the source has none, and a media
type holding a line break is refused. The SDK takes the values of binary
fields out of the request data before a hook, a transform, or validation
reads it, and refuses a source anywhere else with `binary_source_refused`.

A `raw` success response is read into memory up to the client option
`limit.buffer`. A text body comes back in the entity's data as the string under
`$body`. A body of bytes never enters the data: the entity's binary handle
reads it.

An action whose points answer or take a binary raw body is a binary slot of
its entity, named for the action. An entity whose own `load` answers bytes
has an unnamed slot as well. A target at the `encoded` tier gives such an
entity a `binary(slot)` method, whose handle has two calls: `bytes()` runs
the slot's `load` and resolves to the body, and `put(source)` runs its
`update`, else its `patch`, else its `create`, and resolves to the
entity. Neither takes a record: the arguments the point declares, in the
path, the query, a header or a cookie, come from
[the entity's match](./features.md#the-handle). A slot's other methods fail with `binary_feature_inactive`. A plain
operation on a route that answers bytes is refused with
`binary_sink_required`, whose message names the handle.

Every bundled SDK target is at the `encoded` tier. In `rust`, `c`, `cpp`,
`zig` and `ocaml` the request data cannot hold a source, so `create`,
`update` and `patch` take the sources as an argument beside the data, and a
name there that the point does not declare binary is refused. A target with
no type for a file's content, such as a `Blob`, builds a source from bytes or
a string alone.

Every bundled SDK target is also at the `streamed` tier, and carries the
[`binary` feature](./features.md#binary). With it on, the same handle reads
a range, streams, saves to a file and uploads from a stream or a file at
constant memory, and verifies what it downloads. A target below `streamed`
sends a binary body from memory, and its reference says it does not stream
a body yet.

Every bundled SDK target is at the `resumable` tier as well:
with the feature's `resume` plugin, `save()` continues a download
that broke, and with a session dialect plugin, an upload session's `send()`
continues an upload from the offset the server holds, or after the last part
that the API took. Another target reaches the tier when it carries both.

| `err.code` | Meaning |
| --- | --- |
| `binary_source_refused` | A source outside a binary field, or a part media type with a line break. |
| `binary_sink_required` | A plain operation on a route that answers bytes. |
| `binary_too_large` | A binary handle read past `limit.buffer`. |
| `response_too_large` | A raw text body or an event stream past `limit.buffer`. |
| `binary_feature_inactive` | A binary handle method, or a stream in place of a file, that needs the binary feature. |
| `request_body_encode` | A value that JSON has no form for, in a body or in place of a file. |
| `binary_slot_unknown`, `binary_slot_direction` | A slot the entity lacks, or a read or write the slot does not offer. |

### Values in brackets

A query argument, or a field of a form or a multipart body, whose `style` is
`deepObject` sends a list or a map as pairs. Each pair has the place of its value
in brackets behind the name. For a value of `q`:

| Value | Pairs |
| --- | --- |
| `{ a: 1, b: { c: 2 } }` | `q[a]=1`, `q[b][c]=2` |
| `['x', 'y']` | `q[]=x`, `q[]=y` |
| `[{ a: 1 }, { a: 2 }]` | `q[0][a]=1`, `q[1][a]=2` |
| `['x', { a: 1 }]` | `q[0]=x`, `q[1][a]=1` |
| `{ a: ['x', 'y'] }`, in a body | `q[a][]=x`, `q[a][]=y` |
| `{ a: ['x', 'y'] }`, in a query | `q[a]=x,y` |
| `{ a: [{ b: ['x'] }] }` | `q[a][0][b][]=x` |

A list takes positions where one of its items is a list or a map. Only a list of
plain values directly under a name of a query argument's map goes out with commas. An
empty list or map sends nothing. Nor does a null, except directly under a name of a
query argument's map, where it goes out as an empty text does: `q[a]=`. A plain value
goes out without brackets, as `q=x`. The `explode` of the argument changes none of
this.

In a query and a form the brackets are percent-encoded, as names and values are:
`q%5B%5D=x`. In a multipart body each pair is a part of its own, with the brackets in
its name as they are. The names of a map go out in the order that the target gives them
in a JSON body, and those of a query argument's own map sorted.

OpenAPI defines `deepObject` for a map of plain values alone. The rest is the form that
Stripe documents for [lists](https://docs.stripe.com/api/expanding_objects) and for
[lists of maps](https://docs.stripe.com/api/subscriptions/create). The media probe in
`ts/test/generatedcompile.test.ts` pins it in every target, and the pipeline suite of
each generated SDK pins the table.

### Event streams

A `json` success response can arrive as an event stream instead, a body of the
type `text/event-stream`. The SDK reads it as it reads a text body and applies
no response transform to it, so the entity's data holds the text under `$body`.
`direct()` and `graphql()` give the text as their `data`. A `list` fails with
`response_content_type`, because a stream is no list of records. A body that is
one JSON value is read as JSON, whatever its type says.

The call returns when the server has ended the stream. What ends a call to a
server that goes on sending depends on the target:

| Target | What ends the call |
| --- | --- |
| `ts`, `js`, `go`, `java`, `kotlin`, `scala`, `csharp`, `swift` | `limit.buffer`, the `timeout` feature, or a `signal`. |
| `py`, `rb`, `php`, `perl`, `rust`, `c`, `elixir`, `clojure` | `limit.buffer`, or the `timeout` feature. |
| `lua` | `limit.buffer`. |
| `cpp`, `zig`, `ocaml` | The function given as `system.fetch`, the only transport of these SDKs. In `cpp`, the `timeout` feature as well. |

`limit.buffer` ends an operation as soon as its text passes the bound. It ends
no `direct()` and no `graphql()`, which read a body of any length. In `cpp`,
`zig` and `ocaml`, an operation refuses a text longer than the bound once
`system.fetch` has returned it.

A program that needs the events one by one reads them in a transport of its
own, given as `system.fetch`.

### An operation that declares no body

A point whose `nb` is `true` has no `rb`, and `configDefinition` gives it a
`body` of the kind `none`. A create, update, or patch sends such a point a body
only where the call passes a name that is none of the operation's arguments,
whatever its value, and sends it as JSON. A list, load, or remove sends it none.
With no body, the request keeps no `Content-Type` but one that the call passes
itself, in its `headers` or as a header argument. On a point without `nb`, a
create, update or patch that passes the arguments alone sends those whose names
the body keeps, or `{}`.

A definition can leave out a body that its API takes, and
[the upgrade guide](../how-to/upgrade-the-generator.md#expect-no-body-where-the-definition-declares-none)
shows how a project corrects one. The rule is pinned by
`ts/test/actionstrip.test.ts` and by each target's own suite, and through every
target's own SDK by the media probe.

### Files: what a project declares and reads

Everything a generated SDK knows about files comes from these model keys.
The task-first guide is [Move files with a generated SDK](../how-to/move-files.md).

| Key | Where | Meaning |
| --- | --- | --- |
| `rb`, `rs` with `kind: raw` and `binary: true` | a point | A body of bytes. An action whose points carry one is a slot of its entity. In an SDK with the `indirect` plugin, the `slot` of a `bn.link` is one too; where that link has a `session`, the SDK needs the plugin of its dialect as well. `entitySlots(entity)` derives them. |
| `bn.max` | a binary point | The size bound the definition declares for the bytes. Where the target [moves files by a link](./features.md#files-behind-a-link), the SDK's REFERENCE gives it as the slot's size bound, and a `put()` of more bytes goes by the slot's link, where it has one. |
| `bn.field`, `bn.head` | a binary point | The record field holding the slot's metadata, and a `HEAD` declared on the route. Carried in the model; read by nothing in this release. |
| `bn.link` | a point | The links to a file that the point's answer hands out. Each has `url`, where the link stands in the record: a field, a field of one object as `<object>.<field>`, or `header:` and the name of a response header. It has `dir`, `read` or `write`, and `slot`, the slot whose file it moves. apidef records them from 11.9.0. The generated config of every target lists them on the point and their places on the entity. The SDKs [mask each link](../explanation/secret-redaction.md#two-layers) and [store no answer that holds one](./features.md#cache), and with the `indirect` plugin [move files by it](./features.md#files-behind-a-link). What else a link states, such as its end, its method, and its headers, is in apidef's [guide reference](https://github.com/voxgig/apidef/blob/main/docs/reference/guide.md#links-to-a-file). A link whose `session` is `graph`, `google`, `tus`, or `ietf` opens an [upload session at its URL](./features.md#an-upload-session-at-a-link), to which `put()` sends the file. A link with another `session` makes no slot. |
| `session` | an entity | The upload session that the entity is. Its `dialect` is `tus` or `ietf`, with the operations that send bytes (`append`) and read the offset (`offset`), or [`parts`](./features.md#uploads-in-parts), with those that take a part (`part`), complete the upload (`complete`), give it up (`abort`), and list its parts (`held`), and the `size` of a part. apidef records it, and its [guide reference](https://github.com/voxgig/apidef/blob/main/docs/reference/guide.md#uploads-in-parts) lists what each one states. The entity gets its [three methods](./features.md#upload-sessions) from it, unless the model has switched off the operation that sends bytes, that takes a part, or that completes the upload. Generation warns of such an upload in parts as `entity-session-off`. |
| `codec.tier` | `main.kit.target.<t>` | How far the target moves bodies that are not JSON; see the target table below. |
| `provides.binary` | `main.kit.target.<t>` | The applicability tag the `binary` feature `needs`. A target that does not declare it gets none of the feature's source, and its documents never name the feature. Every bundled SDK target declares it. |
| `plugin.<p>.active` | `main.kit.feature.binary` | Turns on one [plugin of the feature](./features.md#binary), such as `stream`, `fs`, or `indirect`; each is `false` until the project sets it. An inactive plugin's files are not generated. |
| `plugin.<p>.path` | `main.kit.feature.binary` | The plugin's folders in each target's template tree, which the trim drops when the plugin is inactive. |
| `plugin.<p>.def.<lang>` | `main.kit.feature.binary` | The exported plugin object and its module, which the generated config lists for the feature. The feature reads its plugins from that list and imports no plugin file. |
| `plugin.<p>.needs` | `main.kit.feature.binary` | What the plugin's files require of the platform: `fs` for `fs`, `crypto` for `digest`. Recorded; generation gates nothing on it in this release. |
| `main.kit.flow.File<Name>Flow` | the model | A flow of `kind: file`, which apidef writes beside the basic flow for an entity with file routes. Its steps carry `f`, the content each step moves (`via`, `action`, `field`, `dir`, `content`, `size`, `seed`). |
| `config.optspec.binary` | `main.kit.feature.test` | The `test` feature's `binary` option: bytes to seed per entity, record and slot. See [the `test` feature](./features.md#test). |

A project turns the feature's plugins on in its own model:

```aontu
main: kit: feature: binary: plugin: { stream: active: true, fs: active: true, digest: active: true }
```

Every bundled SDK target but `swift` and `zig` turns an active file flow into
a generated entity test named `file`. Each step's content is checked against a
SHA-256 the generator computes from the same rule, and the test prints
`file: <FlowName> moved <N> transfer(s), <M> left to a live run`; a step that
moves text runs live only and is counted in `M`. Pinned by the file flow lane
of `ts/test/generatedcompile.test.ts`.

Each step of the flow, the closing `remove` included, gives every argument that
its endpoint requires, a header or a query parameter as well as a path parameter,
with the value an earlier step gave it. A step's endpoint is the one that moves
its file, even where another of the same action is reached with fewer arguments.
Where an argument of a write is also a field of the entity, the record the flow
created gives it.

A step gives an endpoint that requires `If-Match` the value `*`, which names
whatever file is there. Where the flow has stored no file before a write, a
server refuses that value, so every target's test leaves the write out, and the
read after it checks only that content arrives. A write is left out as well where
its endpoint finds the record by a query parameter that the record does not hold.
The test prints each write it leaves out, with the reason. A flow that is left
with nothing to move is switched off, and no test is generated for it. Generation
warns of each write it leaves out, as `flow-step-untagged` or `flow-step-unheld`.

## `.aontu` / aontu syntax primer

`.aontu` is a relaxed JSON; `aontu` adds unification semantics:

| Syntax | Meaning |
| --- | --- |
| `a: b: c: 1` | Nested object shorthand for `a:{b:{c:1}}`. |
| `&: { ... }` | Schema applied to **every** child of a map (one rule, many entries). |
| `*default \| type` | A default value, unified against a type (e.g. `*true \| boolean`). |
| `name: key()` | Bind the field to the map key (so `feature: log: {}` gets `name: 'log'`). |
| `'$$name$$'` | Interpolate the model `name` into a string. |
| `@"file.aontu"` | Include another fragment (how index files work). |
| `x: .y` | Reference another path's value (e.g. `deps: ts: .js`). |

`.aontu` is the only extension aontu reads: an include naming a file with
the older `.aon` extension is refused. A project still holding
`model/sdk.aon` is refused by the CLI with the fix (run the current
create-sdkgen over it), and an item from a package that still ships
`.aon` is installed as `.aontu`; see the
[CLI reference](./cli.md#target-references).

## Top level

| Path | Type | Description |
| --- | --- | --- |
| `name` | string | The SDK name. Drives `Name`/`NAME`/`ProjectName`/`$$name$$`. |
| `main.def.desc` | string | One-line description of the API. |
| `main.kit.info` | object | API metadata (see below). |
| `main.kit.config` | object | Build/runtime config (see below). |
| `main.kit.repo` | object | Where the SDK's source repository lives (see below). |
| `main.kit.author` | object | Manifest `author` (see below). |
| `main.kit.contributor.<key>` | object | Manifest `contributors` entries (see below). |
| `main.kit.text` | object | The project's own wording for the generated README files (see below). |
| `main.kit.publisher` | object | Who publishes the SDK (see below). |
| `main.kit.test` | object | How the generated test suites behave (see below). |
| `main.kit.http` | object | What the generated transports send (see below). |
| `main.kit.target.<name>` | object | A language target. |
| `main.kit.entity.<name>` | object | An API entity. |
| `main.kit.feature.<name>` | object | A feature. |
| `main.kit.option.<id>` | object | A client option, as a record (see below). |

> `kit` is the value of the `KIT` constant (`'kit'`), exported by
> `@voxgig/apidef`. Code should index with `KIT`, e.g.
> `getModelPath(model, \`main.${KIT}.entity\`)`.

## What a project declares about ITSELF

`generate` overwrites the SDK source. `target add` merges updates into
`.sdk/src/cmp/**`, `.sdk/tm/**` and `.sdk/model/target/<t>.aontu`, or
overwrites them in a project set to `main: kit: copies: 'overwrite'` (see
[The copies in `.sdk` merge](../explanation/copies-merge.md)). A decision
about the project itself still belongs in the project's OWN model
(`.sdk/model/project.aontu`): a model key carries over every update with no
merge to resolve. These are the keys that exist for that purpose:

| Path | Why it exists |
| --- | --- |
| `main.kit.copies` | `'merge'` (the default) or `'overwrite'`: how an add, and a re-scaffold, treat a copy in `.sdk` the project changed. `'overwrite'` is for a project regenerated in full. |
| `main.kit.repo.path` / `.host` | Repo identity. The repo is NOT always `<origin>/<name>-sdk`; deriving it from the slug produced a go module path that returns 404 and homepage/bugs URLs for a repo that does not exist. |
| `main.kit.doc.ci.branch` | The branch releases come from, `main` when unset. The publish workflows refuse any other, PUBLISHING.md names it, and the changelog links point at it. docgen's site deployment reads the same slot. |
| `main.kit.author` / `main.kit.contributor.<key>` | Manifest attribution. Hand-edited credit in a `package.json` is DELETED by the next regeneration — which is what happened to a hand-written provider repo the first time it was regenerated. |
| `main.kit.target.<t>.author` | Attribution for ONE target, overriding the model-wide value. A generated SDK is an artefact of the publisher; a Seneca provider is independently released by named people. One model produces both. |
| `main.kit.text` | The README wording: tagline, summary, the About section, entity descriptions. Text edited into `README.md` is lost on the next `generate`, and text in `config.aontu` on the next re-scaffold. |
| `main.kit.diagram.active` | Whether the root README draws the API's entities. The drawing comes from the API definition, so a project that wants none says so here. |
| `main.kit.publisher` | The copyright holder in every LICENSE, the default package author, and the security contact. An SDK published by anyone but Voxgig otherwise carried Voxgig's name in its licence and Voxgig's address in its security policy. |
| `main.kit.test.live.strict` | Whether a live test that does not succeed fails or skips. |
| `main.kit.http.useragent` | The User-Agent a request carries when the caller sets none. The default is browser-shaped, which several content delivery networks require; some APIs refuse it and others ask for an agent that names the client and a contact. |
| `main.kit.target.<t>.module.path` / `.package` / `.goversion` | Go-family module identity and the `go` directive. The Go targets' own model files declare these slots. |
| `main.kit.config.headers` | The headers that every client sends, such as the version of the API it was generated for (see [below](#mainkitconfig-from-apidef)). |
| `main.kit.config.docs_order` | The order the root documents list the languages in, as a list of target names. Unset, each target's own rank decides (see [below](#mainkitconfig-from-apidef)). |
| `main.kit.config.repr` | Whether an SDK's source holds its config as code in its language or as JSON text (see [below](#mainkitconfig-from-apidef)). |
| `main.kit.target.<t>.output.path` / `.repo` / `.create` | Generate this target into ANOTHER repo and optionally require that repo to exist already (see [below](#generating-outside-the-sdk-repo-output)). |
| `main.kit.target.<t>.active` | Whether the target is generated. `false` keeps it in the model, where a target wrapping it can still read it. |
| `main.kit.target.<t>.output.root` / `main.kit.phase` | A repository that is one package rather than an SDK: generate that target at the project root, and none of the SDK repository's own files (see [below](#generating-at-the-project-root-outputroot)). |
| `main.kit.target.<t>.publish.version` | The port's own release version. Every manifest emitter used to hardcode `0.0.1`, so a project that had published `0.0.2` got its manifest reset on the next run. |
| `main.kit.target.<t>.publish.registry.package` | The published package name, when it is not the derived one. |
| `main.kit.feature.<name>.active` | Which features ship. |
| `main.kit.config.auth.required` | Whether a client made without its credential is refused at construction, with `auth_required`. Unset, it is created and sends no credential, which suits an API that leaves some operations open (see [below](#mainkitconfig-from-apidef)). |
| `main.kit.info.servers[<i>].name` | The name a client passes as the `server.name` option to choose that server, in place of the one its description gives. Written as a list, `[{ name: 'live' }, { name: 'cert' }]`, which unifies with the servers apidef records in order. |
| `main.kit.target.go-mcp.tool.write` | Whether the MCP server also registers create, update, patch and remove tools. It is off by default, as an agent calling one changes the API's data. |

A project extends a target's CODE the same way — by registering a
component (`registerComponent('X')` → `.sdk/src/cmp/<t>/X_<t>.ts`), which
`doctor` reports as additive rather than drift. Forking a shipped
component or a target model file is never the answer; `doctor` reports
both, because `target add` will revert both.

## `main.kit.repo`

| Field | Type | Default | Description |
| --- | --- | --- | --- |
| `path` | string | `''` | `'<org>/<repo>'` under `host`. `''` derives `<origin>/<name>-sdk`. |
| `host` | string | `'github.com'` | Repo host. |

## `main.kit.author` / `main.kit.contributor`

| Path | Type | Default | Description |
| --- | --- | --- | --- |
| `author.name` | string | `''` | `''` means the publisher (`main.kit.publisher`), which is what a generated SDK carries. |
| `author.url` | string | `''` | |
| `contributor.<key>.name` | string | — | |
| `contributor.<key>.url` | string | `''` | |

`contributor` is a MAP, not a list, because aontu unifies maps by key: a
project can add one contributor without restating the others, and a
duplicate key is a conflict rather than a silent second entry. Emitters
render it in sorted-key order, so the manifest stays byte-stable.

```jsonic
main: kit: author: { name: 'Ada Lovelace', url: 'https://example.com' }
main: kit: contributor: 'ada': { name: 'Ada Lovelace', url: 'https://example.com' }
```

## `main.kit.text`

The project's own wording for the generated README files, kept in
`.sdk/model/text.aontu`, which the scaffold writes once and a re-scaffold
keeps. A project scaffolded before `text.aontu` existed gets the file on its
next re-scaffold, and can set `main.kit.text` in `.sdk/model/project.aontu`
until then. A slot left empty falls back to the same slot of `main.kit.info`,
where the spec supplies `title`, `summary` and `website`. So the spec's
wording is the default, and a project's wording
replaces it without a unification conflict. The branch is closed: a slot not
listed here, such as a misspelled `taglin`, fails the model build.

| Path | Type | Default | Description |
| --- | --- | --- | --- |
| `text.title` | string | `''` | The API's name in the README files, the agent guides, `SECURITY.md` and the package descriptions. With neither this nor the spec's title, the name is the SDK's name followed by "API". |
| `text.summary` | string | `''` | The paragraph under the README's tagline. |
| `text.website` | string | `''` | The API's own site, linked from the README. |
| `text.tagline` | string | `''` | The line under each README's title. |
| `text.about_md` | string | `''` | Markdown for the README's "About" section, which otherwise shows `main.def.desc`. |
| `text.homepage` | string | `''` | The upstream API's home page, linked when the spec names no contact or server. |
| `text.docs_url` | string | `''` | The upstream API's documentation, linked under "Upstream API". |
| `text.meta_source` | string | `''` | The catalogue the API's metadata came from, credited in the README. |
| `text.entity_desc.<entity>` | string | — | An entity's description in the README's entity table. |

```jsonic
main: kit: text: {
  tagline: 'Payments, invoices and refunds from TypeScript, Go and Python.'
  summary: 'Acme Pay is a payments API for marketplaces.'
  entity_desc: { invoice: 'A bill sent to a customer.' }
}
```

## `main.kit.publisher`

| Path | Type | Default | Description |
| --- | --- | --- | --- |
| `publisher.name` | string | `''` | The copyright holder in the root LICENSE and in every target's LICENSE, the name in NOTICE and SECURITY.md, and the default package author. `''` means Voxgig. |
| `publisher.url` | string | `''` | The default author URL. `''` is `https://voxgig.com` when the publisher is Voxgig, and no URL otherwise. |
| `publisher.security` | string | `''` | Where SECURITY.md and the README send a vulnerability report: an email address or a URL. `''` is `security@voxgig.com` when the publisher is Voxgig. Another publisher with no contact asks for a private report to the publisher by name. |
| `publisher.official` | boolean | `false` | The publisher owns the API. The repository's README, NOTICE and SECURITY.md and the package descriptions then call the SDK generated by the publisher rather than unofficial, and disclaim no affiliation. |

Voxgig's own lines follow the publisher too. The README's link to Voxgig
SDKs, the `voxgig` package keyword and SECURITY.md's response commitment
appear only when Voxgig publishes the SDK.

```jsonic
main: kit: publisher: {
  name: 'Acme Ltd'
  url: 'https://acme.example'
  security: 'security@acme.example'
}
```

A target's LICENSE carries the name through the `PROJECTPUBLISHER`
placeholder, which `generate` fills in. A project re-adds its targets once
(`voxgig-sdkgen target add <t>`) to pick up the placeholder; until then,
its copied `.sdk/tm/<t>/LICENSE` keeps the name it was copied with.

## `main.kit.test`

| Path | Type | Default | Description |
| --- | --- | --- | --- |
| `test.live.strict` | boolean | `true` | What a live run does with a live test that does not succeed: a failed request, a test missing an input it needs, or an entity flow step that failed or was blocked. `true` fails the test; `false` skips it and names the reason. Read by every target with a live suite (`ts`, `js`, `go`, `py`, `php`, `rb`, `lua`, `perl`, `java`, `kotlin`, `rust` and `csharp`) in its direct tests and entity flows, and in `ts` and `js` by the live coverage check as well. Each generated live test states the value it was generated with in a comment. An account holding no record for a test to read skips that test under either value. Overridable per target (`main.kit.target.<t>.test.live.strict`). Pinned by `ts/test/generate.test.ts` and `ts/test/livegenerated.test.ts`. |

## `main.kit.http`

| Path | Type | Default | Description |
| --- | --- | --- | --- |
| `http.useragent` | string | `''` | The User-Agent every target's transport sends when the caller sets none, and so the agent the generated live tests send. `''` sends `Mozilla/5.0 (compatible; <Name>SDK/1.0)`, which several content delivery networks require. `'plain'` sends `<Name>SDK/<version>`, where the version is the target's `publish.version`, for an API that refuses a spoofed browser agent (MangaDex, `nekos.best`). Any other value is sent as written, for an API that asks for an identifying agent with contact details (MusicBrainz). Such a value is printable ASCII without quotes, a backslash, `$`, braces or `??`, as it is written into a string literal in every target; `generate` refuses any other. A header the caller passes still wins. Read by every target with a default agent: all but `cpp`, `zig` and `ocaml`, whose transports send their own. Pinned by `ts/test/useragent.test.ts` and `ts/test/livegenerated.test.ts`. |

Set it in the project's own model:

```aontu
# .sdk/model/project.aontu
main: kit: http: useragent: 'plain'
```

## `main.kit.phase`

What the project's `Root` writes besides its targets. The standard `Root`
that create-sdkgen scaffolds reads these; a project turns them off in
`.sdk/model/project.aontu`. A phase switched off keeps the files it
generated: `generate` removes only what a component that ran stopped
producing.

| Path | Type | Default | Description |
| --- | --- | --- | --- |
| `phase.top.active` | boolean | `true` | The SDK repository's own files at the project root: the README, the agent guides, LICENSE, SECURITY.md, CHANGELOG.md, the release Makefile and the publish workflows. |
| `phase.build.active` | boolean | `true` | The per-entity test data under `.sdk/test/entity/`, which only the SDK targets' own generated tests read. |

## `main.kit.diagram`

The root README draws the API's entities, and the links between them, as a
Mermaid flowchart between the introduction and the line that lists the SDKs.
The line before it is the same in every README:

> The semantic entities of the API are shown in this diagram:

A project switches the diagram off in `.sdk/model/project.aontu`.

| Path | Type | Default | Description |
| --- | --- | --- | --- |
| `diagram.active` | boolean | `true` | Whether the root README carries the entity diagram, the line before it and the anchors of its Entities table. |

The diagram reads each active entity's `relations.ancestors`, which
`@voxgig/apidef` writes, and its `relations.area` where the model has one.
A link to an inactive entity, to an entity the model does not hold, or from
an entity to itself is not drawn. A model with fewer than two active
entities has no diagram.

Each arrow runs from a parent to its child and is labelled with the link's
`kind`: `param`, `segment`, `query`, `body` or `field`. An ancestor entry
that is a bare reference, as a model from apidef 9 or earlier holds, is a
`param` link. One arrow joins a parent and a child whatever the number of
links between them, labelled with the first of those kinds that any of
them has.

Every active entity has a box of its own or is counted in one. What is
drawn depends on how many entities have a link:

- **Up to 16 linked entities.** Every linked entity is a box and every
  link an arrow.
- **More than 16.** One parent is chosen for each entity, and at most 14
  boxes are drawn: the parents with the most entities beneath them, each
  with its path to the root, no more than four levels deep and no more
  than six children under one box. A box says how many entities beneath it
  are not drawn, as `+12 more`.
- **Entities with no link.** Up to 12 are boxes of their own, set in rows
  as wide as the longest chain of arrows, from two to four boxes, or three
  where no entity has a link. Past 12, and beside a drawing of more than 16
  linked entities, those that share an area are drawn as one box for the
  area, with their count. An area is drawn when it holds two or more of
  them, up to eight areas, and only when at least two areas qualify. A
  model with no link and no such area draws 11 of them.
- **The rest.** An entity neither drawn nor counted beneath a box or in an
  area is counted in one box, as `15 more entities`.

On GitHub, each box leads to its entity's row in the README's Entities
table, whose rows each start with an anchor, `<a id="entity-<name>"></a>`.
An area box and the box of the rest lead to the table itself. Each link
is absolute, to the repository's front page, since GitHub draws the diagram
in a frame of its own and follows only an absolute link out of it. A
repository on another host has a diagram without links, and a table
without anchors.

The fact `main.kit.fact.diagram` holds what is drawn: `form` (`none`,
`all`, `parents` or `flat`), `boxes`, `links`, `areas`, `rest`, `rows`,
`kinds`, `href`, `drawn` and `total`. `entityDiagram`
(`ts/src/helpers/diagram.ts`) computes it and `ReadmeTop` writes it.
`ts/test/diagram.test.ts` pins each rule here, and
`ts/test/readmediagram.test.ts` the README's text.

## Provenance: where a copied item came from

Every copied `model/<kind>/<name>.aontu` records its own origin. There is
no lockfile and no second record — the model **is** the record, which is
why nothing can disagree with it.

```
main: kit: target: iot-go: {
  …
  base: 'node_modules/@acme/sdkgen-iot/.sdk'
  origname: 'iotgo'            # only when installed under a different name
  package: '@acme/sdkgen-iot'  # only when the source declares a manifest
}
```

The shipped files carry `base: 'BASE'` as an **anchor**: a replace map can
only rewrite text that is already there, so a definition without the
anchor records nothing, silently. A guard test fails if any shipped model
loses it.

These are written by `add` and read by `doctor`, `package list` and
`package update`. Do not hand-edit them: `add` rewrites the block, and
`doctor` reports a changed value as a fork (accurately — the next add
reverts it).

The one exception is an **aliased** item (`target add go~go2`), whose
model file `add` CREATES and then never overwrites — differentiating it
is the point of an alias. Editing that file is expected; editing its
provenance block is still not, because `package update` and `doctor`
locate the source through it.

The same three keys exist on `main.kit.feature.<name>`.

### The oldest copies this generator reads

Copies have a floor. Components copied from a release before 4.23.0 do not
compile against the current generator, and model files copied before
1.3.18 use `//` comments, which the model compiler does not read. When the
copy record dates an item's copies from below the floor, `doctor` reports
it and `generate` warns, with one remedy: commit, then run
`voxgig-sdkgen target add <name> --force`, which replaces every copy of
that target. A copied model file that does not compile is reported the same
way, because the model compile can leave an included file it cannot read
out of the model without an error.

## `main.kit.target.<name>`

From [`ts/model/sdkgen.aontu`](../../ts/model/sdkgen.aontu) and the per-target
files in `ts/project/.sdk/model/target/`:

| Field | Type | Default | Description |
| --- | --- | --- | --- |
| `name` | string | `key()` | Target name (e.g. `ts`). |
| `active` | boolean | `true` | Whether the target is generated. An inactive target stays in the model. |
| `title` | string | — | Display name (e.g. `TypeScript`). Without one, the documents use the label of the target's origin, else its name, and `package check` warns. |
| `ext` | string | — | Source file extension. |
| `comment.line` | string | — | Line-comment token (e.g. `//`). |
| `module.name` | string | `'$$name$$'` | Package/module name. |
| `module.path` | string | `''` | Go family, declared by those targets' own model files. Full module path, overriding `'<repo.host>/<repo.path>/<target>'`. |
| `module.package` | string | `''` | The `go` target, declared by its own model file. The root package IDENTIFIER (`package acmesdk`), not an import path. |
| `module.goversion` | string | `''` | Go family, declared by those targets' own model files. The `go` directive in `go.mod`. `''` defaults to 1.21 — the release that introduced `log/slog`, which the `log` feature imports. |
| `base` | string | — | **Provenance.** The `.sdk` folder this copy came from, always `/`-normalised. Project-relative when the source is inside the project (`node_modules/@acme/sdkgen-iot/.sdk`); a source outside it records what the ref resolved to — `../acme-sdkgen-iot/.sdk` for a relative ref, an absolute path for an absolute one, which is then specific to the machine that ran the add. Ships as the literal `'BASE'`; `add` replaces that one line with the preceding block. |
| `origname` | string | `''` | **Provenance.** The name in the SOURCE, when it differs — i.e. this was installed as `<origname>~<name>`. What makes an alias checkable. |
| `package` | string | `''` | **Provenance.** The sdkgen package that supplied it, when the source declares a manifest. What `package update` and `package list` act on. |
| `surface` | string | `''` | What the target is. The generator words `sdk`, `cli` and `mcp` itself; a target words any other surface, such as the `data` of `py-data`, with `term`. The bundled `go-cli`, `go-mcp` and `py-data` declare theirs, so a project overlay that declares another word fails to compile. `''` leaves the answer to the origin for a copy or an alias of one of those three made before they declared it, makes a target that generates entities an SDK, and otherwise leaves it unknown, so the documents name the target by its title. Any other word with no `term` reads as unknown and fails nothing; `package check` warns about it, and notes the release that first reads a word, or a `term`, when `engines.sdkgen` admits older ones, which ignore the slot. |
| `term.word` | string | `''` | The word for the target's surface in a list of surfaces, such as `data`. Read beside `term.noun`, and only for a surface the generator does not word itself. |
| `term.noun` | string | `''` | The noun after the target's title in the documents, such as `data package`, with any words the title already ends with said once. A copy of the bundled `py-data` made before it declared `term` keeps the words it had. |
| `codec.tier` | string | `'none'` | How far the target has come in moving bodies that are not JSON: `none`, `encoded`, `streamed` or `resumable`. Below `encoded`, a form or multipart body is sent as JSON and the target's reference says so. `ts/test/tier.test.ts` checks that a target at `encoded` ships a codec per body kind and a suite that runs them, and that a target at `streamed` carries the `binary` feature, every one of its plugins, its suite and its lane, and declares `provides.binary`; a target at `resumable` also carries the `resume` and session dialect plugins, and its suite prints the resume line its lane requires. |
| `consumes` | string | `''` | The origin of the target this one builds on, such as `go` for `go-cli`. Generation stops when the model has no active target from that origin. When two installed targets come from it, name one by its installed name in this target's own model file. |
| `srcfeature` | boolean | `true` | Whether per-feature source is copied into `src/feature/`. |
| `phase.<name>.active` | boolean | `true` | Switch a standard generation phase off (see below). |
| `feature.trim` | boolean | `true` | Whether `target add` trims feature source to the model's selection. `false` keeps the complete set (see below). |
| `feature.fullset` | string[] | `[]` | Templates that only compile with the COMPLETE feature set (the cross-feature test suite), as paths under the target template root. Dropped whenever the set is trimmed. |
| `feature.carries` | map | `{}` | The features the target carries, for a target that lacks some. Empty, it carries every feature. A feature set to `true` makes the map the whole list, and one set to `false` is never carried. Generation leaves an active feature the target does not carry out of the target's source, configuration and documents, and warns `feature-not-applicable`. An SDK target must carry `test` (see [a target that carries some features](../how-to/add-a-feature.md#a-target-that-carries-some-features)). |
| `make.unix` | string[] | `[]` | The target Makefile's phony recipes that need a Unix shell. The README names them under "On Windows". A guard test derives the same list from each bundled Makefile and fails when the two differ. |
| `output.path` | string | `''` | Generate this target into ANOTHER repo (see below). `''` is the ordinary `<sdk-repo>/<target>/`. |
| `output.root` | boolean | `false` | Generate this target at the project root instead of `<project>/<target>/` (see [below](#generating-at-the-project-root-outputroot)). |
| `output.repo` | string | `''` | `'<org>/<repo>'` for that other repo, so the target's manifest homepage, repository and bugs links and its install text point there and not at the SDK's own repo. The SDK repo's root README and agent guide link the target there, and name it without a link when this is `''`. |
| `output.create` | boolean | `true` | Whether sdkgen may create a missing out-of-tree destination. `false` keeps the target active but skips it until the destination folder exists. |
| `output.adopt` | boolean | `false` | Allow a destination that already holds content this generator did not write. Generation refuses one otherwise — it overwrites, and the path is taken verbatim from the model. |
| `output.sdkrel` | string | `''` | The path from the destination BACK to the SDK project, which the target's docs, scripts and live tests name. `''` derives it by inverting `path`; declare it when the destination is more than one level away. |
| `publish.version` | string | `'0.0.1'` | The port's own release version — what the generated manifest declares, what every generate writes into the port's `VERSION` file, and what its Makefile tags. Per TARGET: ports publish to different registries on different clocks. |
| `publish.recipe` | boolean | `true` | The port's own Makefile has a `publish` rule that releases it on its registry. A deploy with the registry active runs that rule; with `false` it pushes the git tag only and says why. A target model whose Makefile has no such rule declares `false`; a project does not. |
| `publish.tag.active` | boolean | `true` | Cut a git release tag `<prefix>/vX.Y.Z`. With `false`, the publish workflow has no tag job, neither the root Makefile's tag recipe nor the port's own Makefile has a tag to push, and the port's install section offers no tag. |
| `publish.tag.prefix` | string | `''` | `''` uses the target name, except for the npm package the repository publishes alone or the npm package of the ts SDK, which is tagged `vX.Y.Z`. The publish workflow, the root Makefile's tag recipe, the port's own Makefile and its install section all name the tag it gives. |
| `publish.registry.state` | string | `'pending'` | `pending` (declared + git-tag-published, not yet uploaded) / `active` / `inactive`. Omit `registry` entirely for tag-only ports (the go family). |
| `publish.registry.name` / `.url` | string | `''` | Registry identity (`npm`, `pypi`, …). |
| `publish.registry.package` | string | `''` | Published package name. `''` derives one that ends in `-sdk`, whatever the origin: `@<origin>/<name>-sdk` on npm (`-js` after it for the `js` target), `<origin>-<name>-sdk` on PyPI, RubyGems and LuaRocks, and `<origin>/<name>-sdk` on Packagist. A name that already ends in `-sdk` gets no second one. Of the consumer targets, only `go-cli`, `go-mcp` and `py-data` derive one: any other names its package here, or gets no row in the root README's Packages table and no publish workflow. |
| `deps.<dep>.active` | boolean | `false` | Include this dependency. |
| `deps.<dep>.version` | string | `'*'` | Version constraint. |
| `deps.<dep>.kind` | string | `'prod'` | Manifest sections. Target-defined, and a COMMA-SEPARATED LIST where a package belongs in two (`'peer,dev'`) — the map is keyed by package name, so it cannot be declared twice. |

Example (`ts/project/.sdk/model/target/ts.aontu`):

```jsonic
main: kit: target: ts: {
  title: TypeScript
  ext: ts
  comment: line: "//"
  module: name: '$$name$$'
  deps: {
    'typescript': { active: true, version: '^5.9.3', kind: dev }
    '@types/node': { active: true, version: '^25.6.0', kind: dev }
  }
}
```

### `phase` — switching generation phases off

A target declares `phase.<name>.active: false` to skip a standard
generation phase; the phases are `entity`, `feature`, `readme`,
`agentguide` and `test`, and all default to on. A phase switched off keeps
the files it generated. The CONSUMER targets
(`go-cli`, `go-mcp`, `py-data`, and `seneca-provider` from its package)
switch every one of them off and emit their whole package from `Main`: they wrap another
target's SDK rather than being one, so the standard components — which
assume an SDK-shaped package — would emit the wrong content.

### Releasing the Go CLI and MCP server

`go-cli` and `go-mcp` require the Go SDK they wrap at that target's
`publish.version`, the version its `go/vX.Y.Z` tag carries, and their
`go.mod` has no `replace`. So `go install <module>@latest` installs either
binary from the Go module proxy, and the root README's Packages table gives
that command. A local `make build` writes a `go.work`, which git ignores,
that replaces the SDK with the checkout beside it. The root Makefile's
`tag-push-go-cli` and `tag-push-go-mcp` refuse to cut a tag until origin
has the SDK tag the `go.mod` requires, so the order is `make deploy-go`
first, then the CLI and the server.

**Migration.** Before this release each `go.mod` required the SDK at
`v0.0.0` and reached it through `replace => ../go`, so neither binary could
be installed with `go install`, and the Install cells said to build from
source. After regenerating, a build outside `make build` runs `make go.work`
first, or it fetches the SDK release from the proxy. A repository that
tagged `go-cli` or `go-mcp` ahead of `go` deploys `go` at the same version
first.

### What the MCP server's list tool returns

The `go-mcp` list tool returns an object, `{ "items": [...] }`, in the
result's `structuredContent` and as its text, because MCP requires
`structuredContent` to be a JSON object. Every other tool returns the record.

**Migration.** Before this release the list tool returned the array itself,
which the official MCP clients refuse. A client that read the array from the
text content reads `items` instead.

### The Python floor

The `py` and `py-data` packages declare `requires-python = ">=3.10"`, as
the vendored struct library and `requests` 2.33 both need Python 3.10. They
build with `setuptools>=77.0.3`, which accepts the SPDX string
`license = "MIT"` that older releases refuse.

**Migration.** Before this release the floor read `>=3.8`, and `>=3.9` for
`py-data`, though neither package installed or imported below 3.10. Nothing
changes on 3.10 and later; pip on an older Python now refuses the package
by its metadata rather than failing midway.

### Generating outside the SDK repo (`output`)

By default a target's files are written to `<sdk-repo>/<target>/`, a
folder inside the SDK repo, which is what every language target wants.

A target that produces a **separate, independently released package**
needs somewhere else. `seneca-provider` is the case: it is its own npm
package in its own repo (`@seneca/<name>-provider`), depends on the `ts`
SDK as an ordinary published dependency, and carries a repo's worth of
furniture — LICENSE, CI workflow, `doc/` — that must not land inside the
SDK repo. Point it at that repo from the project's own model:

```jsonic
main: kit: target: 'seneca-provider': output: {
  path: '../../seneca/seneca-acme-provider'
  repo: 'senecajs/seneca-acme-provider'
  create: false
}
```

- `path` resolves against the **SDK repo root**, so a sibling checkout is
  `'../<repo>'`. An absolute path is taken as given.
- Files are written at the **root** of that path, not under a
  `<target>/` subfolder: the destination IS the package.
- Generation into it is a **separate pass**, so the destination receives
  only what this target emits — none of the SDK repo's own root files
  (README, the contributor guides, the build scaffold) follow it out.
- `repo` is what the generated manifest's homepage / repository / bugs
  URLs point at. Left unset, a target may supply its own convention, and
  otherwise falls back to the SDK's own repo — which would be wrong for a
  package released from somewhere else.
- The SDK repo's root README and root agent guide still name the target,
  by its title, as generated into its own repository: linked to `repo`
  when it is set, and unlinked when it is not. SECURITY.md, the changelog,
  the release Makefile and the publish workflows leave it out, because they
  describe only the packages the SDK repo publishes.
- `create: false` keeps the target active but skips its external pass when
  the destination folder is absent. This is useful when the separate target
  fleet is an optional set of checkouts: creating or cloning the folder later
  makes the unchanged model generate it normally. The default is `true`.
- The destination is checked **before any file is written**, in-tree
  output included: it may not be inside (or contain) the SDK project, two
  targets may not claim the same folder, and a folder already holding
  content this generator did not write is refused until the project says
  `output: adopt: true`.

#### Overriding the destination at generate time

`output: path` is committed and describes one checkout layout. To generate
the same model into a different one, override it on the run rather than
committing a second value the two layouts disagree over:

```js
// the build config, in .sdk/build/sdkgen.js
external: {
  'seneca-provider': {
    path: '../..',
    sdkrel: '.sdksrc/acme-sdk',
    enclosing: true,
  },
}
```

The same shape is read from the `SDKGEN_EXTERNAL` environment variable as
JSON, and the environment wins. Use it to drive a checkout you do not own,
where editing the build config would mean changing files inside someone
else's repo.

- `path` and `sdkrel` replace the model's values for that run only. The
  model object is never written back to, so `target add` cannot commit the
  override by accident.
- A name in `SDKGEN_EXTERNAL` that is not a target of the model stops the
  run with an error that lists the targets, so a misspelled name cannot pass
  as an override that changes nothing.
- An override may also send an item out of tree that the model generates in
  tree. Every destination check listed earlier still runs on it.
- `enclosing: true` permits a destination that **contains** the SDK project
  — the layout where a repo carries a checkout of its SDK in a subfolder and
  regenerates itself from it. Only an override can set it, never the model,
  because the mistake it guards against (one `..` too many, writing a
  package over an unrelated repo) is silent. It also stands in for `adopt`:
  a folder containing the project always holds content, so the emptiness
  check has nothing to say.

See [Out-of-tree targets](../explanation/out-of-tree-targets.md#one-model-two-layouts)
for why this is a run-time decision rather than a model one.
- `active: false` on an out-of-tree target generates it **nowhere**. It
  does not relocate the target back into `<sdk-repo>/<target>/`.

Why a separate pass rather than a folder name: jostraca deliberately
refuses a `..` segment in a `Folder` name, and the output root is the
`folder` option on the `generate()` CALL, not a node in the component
tree. See
[out-of-tree targets](../explanation/out-of-tree-targets.md) for the
mechanism and what it means for a consumer project.

### Generating at the project root (`output.root`)

A target normally goes into `<project>/<target>/`. With `output: root: true`
it is written at the project root instead, so the repository holding `.sdk/`
is that target's package. This is the layout of a repository that carries
its own builder: a Seneca provider generated in its own repository, depending
on an SDK released from another one.

```jsonic
# .sdk/model/project.aontu
main: kit: phase: top: active: false
main: kit: phase: build: active: false
main: kit: doc: active: false
main: kit: target: 'seneca-provider': output: root: true
```

- `phase: top: active: false` is required. Otherwise the SDK repository's
  own files (README, LICENSE, the release Makefile) would overwrite the
  target's, so the standard `Root` refuses to generate.
- One target at most may declare it.
- It applies in-tree only. A target that also declares `output: path` is
  refused, because `path` sends it into another repository and `root` keeps
  it in this one. A path given at generate time, through `external` or
  `SDKGEN_EXTERNAL`, relocates it for that run like any other target.
- `phase: build` and `doc` are off because nothing in such a repository
  reads them. The entity test data serves the SDK targets' own tests, and the
  documentation site describes an SDK.

## `main.kit.entity.<name>`

| Field | Type | Default | Description |
| --- | --- | --- | --- |
| `name` | string | `key()` | Entity name. |
| `active` | boolean | `true` | Whether the entity is generated. |
| `alias` | object | `{}` | Field/path aliases. |

Entities are largely populated by `@voxgig/apidef`: each carries its
operations (`op`), endpoint points, `relations` (ancestors), fields, and
the `Name` case variants. The SDK generates one entity class per active
entity, with `load` / `list` / `create` / `update` / `patch` / `remove`
where the API supports them. apidef keeps a PATCH beside a PUT as the
sixth, `patch`, which sends only the fields the call gives, with the
method its route declares.

No bundled target generates an operation under any other name. Each
generation names every such operation of an active entity, with its
method and path, in one warning (`entity-op-ungenerated`). Reclassify the
operation in the guide to reach it, or switch it off there (`active:
false` on the operation, on its path) to accept the gap. An inactive
entity, or an operation already switched off, is not reported.

The warning covers the bundled targets only, identified by the provenance
each target's model file records. A target installed from another package,
or one the project defines in its own `.sdk`, may generate more operations,
so the warning lists it as not judged and drops the advice to switch the
operation off. When no active target is bundled, there is no warning.

An entity name is also an identifier stem: the class name, the SDK method
that returns it, the generated type names and the per-language module names
all come from it. Where one language already uses such a name, the method or
the type takes a suffix there, as
[the typed models reference](./typed-models.md#the-pipeline) says.

No target language accepts an identifier that starts with a digit, so a name
that does is prefixed with an `n` before anything reads it — the entity
`3ds_session` from `/3ds-sessions` becomes `n3ds_session`, and its class
`N3dsSessionEntity`. The key, the flow that names the entity and any ancestor
reference move with it. The request path does not: it comes from the point,
so the SDK still calls `/3ds-sessions`. apidef applies the same rule when it
derives the name, so this changes nothing for a model apidef produced.

Two names also collide when a target derives the same identifier or file
name from both once case is ignored, as a case-insensitive filesystem
(macOS, Windows) and PHP class and method names do. `contacts_field` and
`contactsfield` give `ContactsFieldEntity` and `ContactsfieldEntity`: one
file on macOS, and on any system a TypeScript build that stops with TS1149
(filenames that differ only in casing) and a PHP class declared twice.
Names that differ only in their separators (`foo-bar`, `foo_bar`) collide
the same way, as do two names the rust, c, cpp, zig and ocaml targets
reduce to one snake form. apidef keeps both entities of such a pair when
both carry operations, so a model apidef produced can hold one.

Generation keeps one name in each colliding group and adds a numeric
suffix to the others, before anything reads a name: `contactsfield`
becomes `contactsfield2`, and its class `Contactsfield2Entity`. The key,
the flow and any ancestor reference move with it, and the routes stay as
they were. The entity that keeps its name is chosen the same way on every
run:

- a name the model holds outranks one the leading-digit rule produced,
- then an active entity outranks an inactive one, whose name still
  reaches every typed model,
- then the name that sorts first in code-unit order.

The suffix is the lowest number from 2 that leaves the new name clear of
every other name in the model, case ignored, and of every basic flow key.
A warning (`entity-name-case-guard`) names the group, the rename, and the
renamed entity's paths. To choose the name yourself, move that entity's
operations onto an entity named as you want in the guide
(`.sdk/model/guide/guide.aontu`), and switch the old one off there with
`guide: entity: contactsfield: active: false`. An entity switched off in
the guide never reaches the model, so the pair no longer collides.

### What an entity belongs to (`relations`)

`relations.ancestors` lists the entities an entity belongs to, as chains
that each run from the outermost entity inwards. A model holds each link of
a chain in one of two forms:

- a string, the address of the other entity, as in
  `path($.main.kit.entity.planet)`,
- a record of `kind`, `entity` (the same address) and, for three of the
  kinds, `via`.

| `kind` | What makes the entity belong to the other | `via` |
| --- | --- | --- |
| `param` | A path parameter of its routes, as in `/planet/{planet_id}/moon`. | None. |
| `segment` | A fixed path segment that is the other entity's collection. | None. |
| `query` | A required query parameter. | The parameter's name. |
| `body` | A required field of the request body. | The field's name. |
| `field` | A field of its own record named for the other entity, `<entity>_id`. | The field's name. |

A string is a link of kind `param`, the one kind that form records.
Generation reads a string and a `param` record that name the same entity
alike.

The root README's entity diagram reads a link of every kind, and labels
each arrow with it (see [`main.kit.diagram`](#mainkitdiagram)). Everything
else in generation reads the `param` links and no others. They give the
ancestor ids a generated test declares, and they decide which entity a
README quick start shows as nested. There a link of any other kind is
carried and not read: a chain of mixed kinds counts for its `param` links,
in their order, and a chain with none counts as no chain. A component reads
the chains through
[`paramAncestors` and `hasParamAncestors`](./api.md#paramancestorsentity--string),
never from `relations.ancestors` itself, and `ts/test/helpers.test.ts` pins
the reading for both forms.

Two kinds of generated file carry `relations` as data, each link in the
form the model holds: every SDK target's configuration, and the per-entity
tests of the ts and js targets, which hand the entity's model to the live
test runner. The documents do not. `ts/test/quickstart.test.ts` pins that
each is the same for a string as for the `param` record that names the same
entity, with or without links of the other kinds beside it, but for the
arrows of the diagram.

The name guards rename the entity a link names whatever the link's kind,
and leave a record's `kind` and `via` as they were
(`ts/test/modelnames.test.ts`).

An entity may also hold `relations.area`, the address of an entry of
`main.kit.area` (`$.main.kit.area.<name>`), where each entry holds a `name`
and a `segment`. The entity diagram reads an entity's area to draw the
entities that link to none, and nothing else in generation reads either.

## `main.kit.feature.<name>`

| Field | Type | Default | Description |
| --- | --- | --- | --- |
| `name` | string | `key()` | Feature name. |
| `active` | boolean | `false` | Whether the feature ships enabled. |
| `title` | string | — | Human description. |
| `version` | string | `'0.0.1'` | Feature version. |
| `config.options` | object | — | Option DEFAULTS, one key per option: the generated constructor starts each feature's options from these and lays the caller's on top, key by key at every depth, where a list replaces the default whole, so `active: true` here switches the feature on. Also the README's option table, and — read by example — each option's type in the generated option spec. |
| `config.optspec` | object | `{}` | Types for options a default cannot describe: callbacks and injected values with no default, or an option whose default understates its type (the `secrets` feature's `exchange.url`, whose default `''` is a string, while its spec admits only `''` or an absolute `http` or `https` URL). Values are `struct.validate` sentinels. A union is written `` ['`$NOF`', {min: 1}, a, b] ``: struct has no `` `$ONE` ``, and generation refuses a spec that names it. A name in both takes its type from here and its default from `config.options`. |
| `config.strict` | boolean | `true` | Reject an option neither map declares at construction, naming it. `false` passes any key through, for a feature that takes keys of its own choosing. |
| `option.<key>` | object | — | What the option at `config.options.<key>` or `config.optspec.<key>` is called and means: `name`, its canonical name where that differs from the key, and `desc`, one line on what it does. `active` has the description `'Whether the feature is on.'` unless the block gives one. The fact pass reads both into the option's record (see [feature options](#feature-options-are-records-too)). |
| `hook.<Hook>.active` | boolean | `false` | Enable a pipeline/lifecycle hook. |
| `hook.<Hook>.await` | boolean | `false` | Whether the hook is awaited. |
| `deps.<lang>.<dep>` | object | — | Per-language runtime deps (`active`, `version`, `kind`, `optional`). |
| `target.<lang>.deps.<dep>` | object | — | Target-scoped dep overrides. |
| `plugin.<name>.active` | boolean | `false` | Enable one of a feature's separately-trimmed parts. |
| `plugin.<name>.deps.<lang>.<dep>` | object | — | Deps only that plugin's files need. Taken when the PLUGIN is active, not merely the feature. |

The available hook names are listed in the [hooks reference](./hooks.md).

#### Where dependencies come from, and what gates each one

A generated manifest — `package.json`, `go.mod`, `Cargo.toml` — is
assembled from three sources, each with its own gate:

| source | declared at | taken when |
| --- | --- | --- |
| target | `target.<lang>.deps.<dep>` | `active` is not `false` (default ON) |
| feature | `feature.<f>.deps.<lang>.<dep>` | the feature is active, applies to this target, AND the dep says `active: true` |
| plugin | `feature.<f>.plugin.<p>.deps.<lang>.<dep>` | everything the feature row requires, AND the plugin itself is active |

Feature and plugin deps are opt-in (`active: true`) while target deps are
opt-out, because a target's own deps describe the language and a feature's
describe a choice. An inactive feature contributes nothing at all, and
neither does a feature whose `needs` the target does not `provide`.

**The plugin level is gated one step deeper on purpose.** A plugin is a
removable part inside an ACTIVE feature: its templates are dropped unless
the project selects it, so a dependency only its files use must not reach
the manifest until then. rust's mini vault is the case — it takes `ring`
for AES-256-GCM, and declaring that at feature level would put ring in the
Cargo.toml of every secrets-enabled rust SDK, including the ones whose
chain is `[env, dotenv]` and which never compile a vault. The manifest has
to agree with the tree the trim leaves behind, or the build asks for a
package whose files are gone.

Most plugins need nothing here: `node:crypto`, go's `crypto/aes` and
python's `ctypes`-loaded OpenSSL are all standard library.

Packages are collapsed by name across every source, first occurrence
winning, and a second declaration with a different version is reported
rather than silently dropped — a duplicate key is a hard parse error in
`go.mod` and `Cargo.toml`, and silently last-wins in `package.json`.

A feature or plugin dep that also says `optional: true` is one the SDK
uses when the application has installed it, and does without otherwise.
Installing the SDK does not install it. `package.json` names it under
`peerDependencies` and marks it optional in `peerDependenciesMeta`, and
`composer.json` names it under `suggest`; every other manifest leaves it
out. A name is optional only when every declaration of it says so, and a
target dep is never optional.

Example (`ts/project/.sdk/model/feature/log.aontu`):

```jsonic
main: kit: feature: log: {
  title: "Logging"
  description: "Structured request and response logging"
  active: true
  config: options: active: *false | boolean
  hook: {
    PreRequest:  active: true
    PreResponse: active: true
    # ...
  }
}
```

The two `active` keys differ. The first puts the feature in the generated SDK,
and `config: options: active` says whether a client starts with it on.

### The `station` feature's options

Installed by the external package `@voxgig/sdkgen-station` (see
[Use voxgig/station with a generated SDK](../how-to/use-station.md)).
Its `config.options`, all overridable per project:

| Option | Type | Default | Description |
| --- | --- | --- | --- |
| `active` | boolean | `false` | Off by default: a project that does nothing gets current behavior. |
| `url` | string | `''` | Explicit proxy URL (`''` = discover per station's config). |
| `fromEnv` | boolean | `true` | Let `VOXGIG_STATION_*` env vars participate in resolution. |
| `profile` | string | `''` | Pin a `station.json` profile (`''` = the station's own selection). |
| `secret` | string | `''` | Override the plugin's sekreto secret name (`''` = the descriptor default, `<envtoken(instance) lowercased>.apikey`). |
| `instance` | string | `''` | The instance name this client registers under — station passes it when it constructs the client (`station.sdk()`); `''` falls back to the descriptor slug, which is what a bare `connect(SDK)` does. |
| `register` | boolean | `true` | Register the descriptor with the bound station. |
| `capture` | string | `'meta'` | Capture depth: `meta` \| `headers` \| `full`. |

## `main.kit.option.<id>`

A client option, as a record keyed by its id. The base model declares one
record for each option a caller can set, and the fact pass reads the records
into the spec every target validates against, the client options table in
every `REFERENCE.md`, and the credential a client cannot be built without.
The id is the option's canonical name; `path` is where a caller sets it.

| Field | Type | Default | Description |
| --- | --- | --- | --- |
| `name` | string | `key()` | The id. |
| `active` | boolean | `true` | Whether a caller can set the option. An inactive record stays in the model and out of the spec. |
| `path` | string | `''` | Where a caller sets the option, as a dotted path. Empty means the id. Moving it refuses nothing at the former path unless `was` lists that path. |
| `type` | any | — | A `struct.validate` spec for the value. The options tables of the README and the REFERENCE print it. |
| `default` | any | — | The value the client starts from. With no `type` it is the type as well, by example: `'http://localhost:8000'` is a string that defaults to that. A client option has a `type` or a `default`. An option of a feature starts from [the feature's own config](#feature-options-are-records-too), so there a `default` types the option and changes no client. |
| `example` | any | — | What the documents and the generated tests give the option where the project requires it, as [below](#what-an-example-gives-a-required-option). `null` says that no value can be written, as for a function. |
| `was` | list | `[]` | Paths the option was set at before. A constructor refuses a caller who sets one with `option_moved`, naming the path the option is set at now. A path that another of the client's options is set at stays that option's. A project's list replaces the base model's, so a project that moves an option lists each earlier path, the base model's included. |
| `retyped` | map | — | A type the option had before: `from`, the kind of such a value (`string`, `number` or `null`), `was`, an example of it, and `form`, the same value in the option's type. A constructor refuses a value of that kind with `option_retyped`, quoting both examples. |
| `required` | boolean | `false` | Whether a caller must set the option. A constructor refuses a client with no value for it, with `option_required`, unless the client is in test mode. An option of a feature is required only of a client that has the feature on. The flag refuses no client where [each starts with a value](#a-required-option-every-client-starts-with). Generation refuses the flag on a credential a security scheme reads, since [`main.kit.config.auth.required`](#mainkitconfig-from-apidef) requires a credential. |
| `secret` | boolean | `false` | The option holds a credential, so the client options table never prints its default. |
| `group` | string | `''` | The part of the client the option configures, in the order the client options table lists them: `credential`, `auth`, `endpoint`, `request`, `transport`, `policy`, `redaction` or `extension`, and `feature` for an option of a feature. |
| `desc` | string | `''` | One line of meaning, printed in the client options table. |
| `when.required.desc` | string | `''` | The line the table prints in place of `desc` where the project sets [`main.kit.config.auth.required`](#mainkitconfig-from-apidef). Empty keeps `desc`. |
| `target` | list | `[]` | The targets whose spec carries the option. Empty means every target. |
| `reason` | string | `''` | Why the record is off. A constructor refuses a caller who sets an option the generator retires, or one the generator has on and the project switched off, with `option_retired`, and the error ends with the reason. |

Each record is set at its id and lists the keys it replaced in `was`:
`path.prefix` and `path.suffix` were `prefix` and `suffix`, `limit.buffer`
was `maxBuffer`, and `server.name` and `server.variable` were `server`, as a
string and as a map. A record that holds others under its path, such as
`auth`, has the type `{}`. The base model retires `auth.basic`, `auth.in`,
`entity` and `test.entity`: each starts inactive, with a `reason`.

Every field of a base record is a default, so a project's own value wins. A
project writes only the fields it changes, in its own model:

```aontu
main: kit: option: {
  base: default: 'https://api.example.com'
  'path.suffix': active: false
  region: { type: '`$STRING`', required: true, desc: 'The region the account is in.' }
}
```

A project's move of an option's `path` takes effect in every target, since
each reads its options through the table, described below. A record that holds
others, such as `auth` or `feature`, moves alone: an option under it keeps its
own path until its own record moves it.
`ts/test/option.test.ts` pins an option moved, retired, given a new default,
and added.

### Credentials a scheme reads

The base model declares a credential record for each slot of each kind of
scheme: `apikey` for an API key, `token` for a bearer token, `username` and
`password` for HTTP Basic, and `key.id` and `key.secret` for a signing
scheme, beside `client.id`, `client.secret`, `client.scope` and `refresh`
for the `secrets` feature's token exchange. Each scheme the API declares
reads the records of its kind, and the fact pass switches off each
credential record that no scheme, binding or feature of the SDK reads, so
an SDK carries only those it uses.

A constructor refuses a caller who sets a scheme's credential record that
no scheme reads, or a key that only such a record lists in its `was`, with
`option_unused`. The error ends with the reason the fact pass gives every
such record of the SDK: `this API declares no credential` where the API
declares no scheme and the project configures none, `this SDK sends no
credential` where the project switches auth off, and otherwise `this API's
credential is set with the apikey option`, naming each option the schemes
read. A key that an option the SDK carries lists in its `was` is refused as
moved instead. Where the project gives such a record a `path` of its own,
generation warns (`credential-unused`), naming the record, the path and
the reason.

A scheme's kind comes from its type. `apiKey` is a key, and `hmac` signs.
An `http` scheme is HTTP Basic where it declares Basic and is sent in a
header; Basic sent anywhere else carries one credential, as a key. Any
other `http` scheme, `oauth2` and `openIdConnect` send a bearer token. With
no scheme declared and auth switched on in the project's model, the
configuration is sent as the kind whose shape it has: HTTP Basic where
`main.kit.config.auth.basic` is set in a header, a bearer token where the
prefix is `Bearer` in the `Authorization` header, and a key otherwise.

Where several of the schemes the API declares share a kind, each reads
options named for it: its declared name in lower case with only its letters
and digits kept, as `<name>` for a key or a token, `<name>.user` and
`<name>.pass` for HTTP Basic, and `<name>.id` and `<name>.secret` for a
signing scheme. A name that another option holds takes the next number, and
generation warns (`credential-name`). Each such record lists the key it
replaces, `apikey` or `secret`, in its `was`.

A project chooses the options a scheme reads with
`main.kit.config.auth.bind`, keyed by the scheme's declared name and then by
slot: `key` for an API key, `token` for a bearer token, `user` and `pass`
for HTTP Basic, and `id` and `secret` for a signing scheme. Each value names
an active string option:

```aontu
# .sdk/model/project.aontu
main: kit: config: auth: bind: ApiKeyHeader: { key: 'apikey' }
```

Generation refuses a binding that names a scheme the API does not declare,
a slot its kind lacks, or an option that is not an active string option.
The generated config's `schemes` lists each scheme with its `kind` and,
under `slot`, the option each slot reads, and
[`credentialIds(model)`](./api.md#credentialidsmodel--string) names the
primary's.

### Targets that read options through the table

A target says that it reads its options through the option table of
sdkgen 5 with `provides: { option: 5 }` in its model. Every bundled target
does. A target that wraps another declares it where each option it sets
for its client goes at the option's path, as `go-cli`, `go-mcp` and
`py-data` do. Generation refuses an active target that declares another
table, as `provides: { option: true }` was for sdkgen 4, or none, naming the
target and how to resync or port it, and `package check` reports such a
target as `target-option-contract`. An alias that declares no `provides`
reads as its origin.

The generated `Schema` module of such a target carries `OPTION`, one entry
for each record the target carries, active or not, keyed by id. An entry
holds the option's slot in the table, its `path`, the earlier paths a caller
is refused at, and whether it is `active`, `required` and `secret`. An entry
whose option is off also holds the value generated code reads in its place,
as `default`, and `retired`, the record's `reason`, where the generator
retires the option or has it on, or `unused`, the reason a credential no
scheme reads is refused, with its earlier paths. An entry whose record had
another type, or whose option sits under a path a value of another kind was
set at, holds `earlier`: that path, the kind of value refused there, and the
code and words of the refusal.

Construction reads the options in this order:

1. A caller who sets an option where an earlier release took it is refused
   before anything else: with a value of its former type, or of the kind
   its `earlier` names (`option_retyped`, or the code it gives); at an
   earlier path, naming the path it is set at now (`option_moved`); a
   retired option (`option_retired`); and a credential no scheme reads
   (`option_unused`).
2. The options are validated against the spec, as in every target.
3. Outside test mode, a client with no value for a required option is
   refused, naming its path (`option_required`). An option of a feature
   counts only where the feature is on, whether the caller or the model
   switched it on.
4. The table is built last: each option is read once, at its path, and an
   option that is off holds its default.

Generated code then reads each option from the table, by its entry, so the
code is the same wherever a project sets the option. The generated config
holds each default at its option's path, and leaves out a default whose
option is off. Where the records move or switch off a default the config
holds, the config is written as data, whatever
`main.kit.config.repr` says, since the literal form writes each default at
its id. `options()` still returns the validated map, a copy, keyed by path,
as it does in `java`, `kotlin`, `scala`, `swift`, `perl`, `lua`, `zig`,
`rust` and `cpp`, and as `options` does in `py`, `rb` and `php`,
`Options()` in `go` and `csharp`, `(options client)` in `clojure`,
`sdk_options(client)` in `c`, `Sdk_helpers.client_options client` in
`ocaml`, and `<Name>.options(client)` in `elixir`.

### Feature options are records too

The fact pass derives a record from each option of each active feature: one
for `active`, and one for each key of the feature's `config.options` and
`config.optspec`. The id and the path are `feature.<feature>.` followed by
the option's canonical name, which is the `name` in the feature's `option`
block where it has one and the key where not. Where the two differ, the key
the feature's source reads is in `was`: the `retry` feature's `retries` is
the record `feature.retry.count`, set there, and `feature.retry.retries` is
refused, and the `binary` feature's `maxBytes` is
`feature.binary.size.max`. A canonical name with a dot is set as a nested
map: `feature: { retry: { delay: { min: 100 } } }`. The record takes its
`desc` from the block, its `type` from `config.optspec` and its `default`
from `config.options`, and two keys of one feature may not share a
canonical name. A map option whose members the block names, such as the
`binary` feature's `session` or the `secrets` feature's `exchange`, is a
record for each member. A member that the block reads from a client
option, as `option`, has no record of its own: the `secrets` feature's
`exchange.clientid` is the client option `client.id`.

A project changes such a record by its id, as it would a client option's:

```aontu
main: kit: option: 'feature.retry.jitter': active: false
```

Its `default` is the exception, because the client starts from the feature's
`config.options`. Set the default there, under the key the feature's source
reads:

```aontu
main: kit: feature: retry: config: options: retries: 5
```

A `default` on the record itself changes no client, and the documents go on
printing the one the client starts from. Generation warns of each
(`option-default`), and the warning ends with the line to write in its place.

A feature receives its options keyed as its source reads them, wherever a
caller or the project sets them. The features section of each document
reads the feature's model.

### A required option every client starts with

`required: true` refuses a client that ends up with no value for the option.
Where every client starts with one, the flag refuses none, and generation
warns (`option-required`), printing the value. That is so for:

- an option with a `default` other than an empty string, and an option of a
  feature that the feature's `config.options` gives such a value,
- a map or a list whose type names its members, such as
  `` { '`$CHILD`': '`$STRING`' } ``, which starts empty,
- `base`, where the API definition names a server, since the client starts
  from its URL. Where the definition names none, the flag makes each caller
  pass a `base`,
- `headers`, which starts as the map in `main.kit.config.headers`, an empty
  one where the project sets none.

A caller who sets a required string to an empty one is refused as one who left
it out, whatever its default.

To make every caller choose a value, declare the option with no such default: a
string with `default: ''`, or an option of any type with a `type` alone, such as
`` { type: '`$INTEGER`', required: true } ``. Without the flag, a type that names
no alternative for an option left out, as that one, makes validation refuse the
client instead, with `options_invalid` and in test mode too.

### What an example gives a required option

A client that a document builds sets each option it is refused without, so the
first call of a README runs as it is written. The generated tests give each live
client the same value where they set none of their own. That value is the first
of:

- the record's `example`, unless it is an empty string,
- for `server.name`, `auth.scheme` and `auth.name`, the first name the API
  declares,
- a `default` that is not empty,
- the plainest value the `type` takes: the option's path in angle brackets for
  text, `1` for a number, `false`, an empty list or an empty map, and the first
  alternative of a union.

Where every client already starts with a value for the option, no client is
refused without it: the documents leave it out, and the tests give that value.

Give a record an `example` where the plainest value is one your API refuses:

```aontu
main: kit: option: region: {
  type: '`$STRING`', required: true, example: 'eu-west-1'
  desc: 'The region the account is in.'
}
```

An option with no value a model can hold, such as `system.fetch` or a `logger`,
is left out of both, so a project that requires one passes it in documents and
tests of its own. The client options table marks each option that a client is
refused without as required, and a feature's section names what the feature asks
for.

`go-cli` and `go-mcp` take each option that a client is refused without from an
environment variable, named after the option's id as the credential's is:
`ACME_REGION` for `region` and `ACME_LIMIT_BUFFER` for `limit.buffer`. The
variable's text is the value where the option's type is a string. A value of any
other type is read as JSON, such as `16777216` or `["eu", "us"]`, and text that
is not JSON stops the program with a message that names the variable.

### What the fact pass refuses

Generation stops with an error that starts `sdkgen options:` and names the
record, when:

- a record's spec names `` `$ONE` ``, which `validate` refuses: write
  `` ['`$NOF`', {min: 1}, a, b] `` for a union;
- two active records share a path;
- a path runs through a record, or a part of a record's `type`, that is
  not a map, or lies under a feature that declares `strict: false`;
- a record has neither a `type` nor a `default`;
- a record's `default` or `example` does not validate against its `type`,
  checked with the struct port the generator vendors;
- a path lies under a record, or a part of a record's `type`, whose keys a
  caller chooses: a map that declares `` `$CHILD` `` or `` `$OPEN` ``, such
  as `headers`;
- a segment of a path is not a word: letters and digits, starting with a
  letter;
- a feature reads a key from a client option the model does not declare, or
  two features read one client option;
- a credential that a security scheme reads is marked `required`:
  [`main.kit.config.auth.required`](#mainkitconfig-from-apidef) is the one
  switch that requires a credential;
- the project declares options under `main.kit.optspec` or
  `main.kit.optdoc`, which the error lists, each with the record to write
  in its place;
- `main.kit.config.auth.bind` is not a map, or names a scheme the API does
  not declare, a slot its kind lacks, or an option that is not an active
  string option.

They hold for every record, whether the model writes it under
`main.kit.option` or the fact pass derives it from a feature's `config`.

### The client options table

Each SDK target's `REFERENCE.md` has a `## Client options` section, before its
features section, written by `ReadmeRefOptions`, and the constructor's entry
points to it. The model section of each README lists the same rows without
their defaults. Nothing in either is written by hand, and both name an option
by the path its record gives, so a project's rename shows in both.

The rows are the options of the spec the SDK validates against, named by
path, with the `feature` map each target's spec adds. They run in the order
of their records' `group`: `credential`, `auth`, `endpoint`, `request`,
`transport`, `policy`, `redaction`, `extension` and `feature`, then any other
group by its name, then the rows of no group, and by name within each. A key
that is a struct directive, or one wrapped in double underscores such as
`__derived__`, is never a row. Each row's description is the `desc` of the
record set at that path, or its `when.required.desc` where the project
requires its credential and the record has one: the `auth` row says there
that a client calling only endpoints that need no credential is created
without one.

A map that declares each of its keys, such as `auth` or `clean`, is a block,
and each of its members is a row of its own, named by its dotted path:
`auth.prefix`. A block that is a record of its own, such as `auth`, is also a
row ahead of its members, with their defaults as its own; its `desc` is where
to say what the block as a whole takes. A map whose
keys the caller chooses is one row of type `map`. Such a map declares
`` `$CHILD` `` or `` `$OPEN` ``, or no key at all, as `headers`,
`server.variable` and `feature` do.

Where the server URL is a template, the row of the option that takes its
variables ends by naming them, each with its default where it has one, and
starts with **Required.** where one has none.

A type is printed as `struct.validate` names it, as the feature reference
prints one: a concrete default names its kind (`string`, `number`,
`boolean`), a sentinel names itself (`any`), and a union lists its members
(`number | nil`). The words are the same in every target, as the option
names are.

A default is what the client starts from: the value the generated config's
`options` holds, else the spec's own. A map's default is its entries from
both, leaving out any entry that is itself empty, and `none` when no entry is
left. The cell of a record marked `secret` reads `none` whatever the model
holds, and a block's default leaves out its secret members.

The `auth` block is listed only where the client takes a credential, and a
credential option only where, beside that, a scheme sends it, the primary
scheme's first option always, by rules in `ts/model/fact.aontu` and the fact
pass keyed by record id. `auth.scheme` is
listed only where the API declares more than one named scheme, and
`system.now` and `system.nonce` only where one of its schemes signs. The targets whose
options are a closed value union (`c`, `cpp`, `ocaml`, `rust`, `zig`) leave
out the records `extend` and `utility`, by id, since that union holds no
feature instance or function. `ts/test/generate.test.ts` checks the table in
every SDK target's `REFERENCE.md` and README.

## `main.kit.optspec`

The SDK client's option schema: one `struct.validate` spec that every target
validates against. The fact pass assembles it from the active records, each
record's type placed at its path, in path order, and then the `feature` map:
one entry for each active feature, holding that feature's records at their
keys, each of which a caller may leave out. A client option's record with no
`type` is typed by its default, as struct reads an example, so `base:
'http://localhost:8000'` means "a string, defaulting to that"; a sentinel
constrains without defaulting. A feature's record with no `type` is typed by
the kind of its default, since the feature fills in its own defaults. The
result is the `optspec` fact, and `optionSpec(model, target)` returns one
target's, without the records whose `target` names others.

The generator writes it into each SDK as a `Schema` module — `src/Schema.ts`
in TypeScript, `core/schema.go` in Go, `sdk_schema.ml` in OCaml — and the
SDK's own `makeOptions` validates the caller's options against it at
construction. Add a record and every target accepts it; nothing else needs
editing.

A project declares no options here. Generation refuses a key under
`main.kit.optspec`, naming the [record](#mainkitoptionid) to write in its
place, or the declaration to remove where it changes nothing, as one that
repeats what the generator defines does. A concrete value is the record's
`default`, and a sentinel, a map or a union its `type`.

After the fact pass, `main.kit.optspec` holds the assembled spec without its
`feature` map, for components that read the spec there, such as the
language pack's dart and haskell `Schema` components. A new component reads
the `optspec` fact or calls `optionSpec(model, target)` instead. The fact
pass keeps a project's own declaration apart from the spec it placed there,
so a second fact pass over the same model refuses only what the project
wrote.

Each option below is named by the path a caller sets, which is the record's
id except where the [records](#mainkitoptionid) say otherwise.

| Path | Meaning |
| --- | --- |
| `apikey`, `token`, `username`, `password`, `key.id`, `key.secret` | Credentials: the options the API's schemes read, as [Credentials a scheme reads](#credentials-a-scheme-reads) describes, named for each scheme where several share a kind. `auth.active: false` switches auth off. A client is created with or without them, and one without sends no credential. Where the project sets [`main.kit.config.auth.required`](#mainkitconfig-from-apidef) and the API's scheme takes a credential at construction (HTTP Basic, a bearer token, an API key or an HMAC signature), a client without it is refused with `auth_required`, naming the missing option; HTTP Basic and HMAC need both. A client in test mode, one with the `secrets` or `station` feature on, and one with `auth.active` false construct without it there too. |
| `base`, `path.prefix`, `path.suffix` | The API base URL and path affixes. |
| `auth.active`, `auth.prefix` | Whether the client sends its credential, and the scheme word sent before it. |
| `auth.scheme` | The set of schemes the client sends, as [Sets of schemes](#sets-of-schemes) describes: the name the API declares for a scheme it sends alone, the names of schemes sent together joined by `+` in any order, or a kind only one set has: `apikey`, `bearer`, `basic`, `hmac`, `client` or `refresh`. A name is matched before a kind. Without it, the chosen server's set decides, else the first set whose every credential option holds a value, else the API's first set. An unknown name is refused at construction with `scheme_unknown`, and a kind several sets share with `scheme_ambiguous`, each listing the sets. See [the `hmac` feature](features.md#hmac). |
| `auth.name` | The header, query parameter or cookie that carries the credential, in the placement the API declares. Read on every request; empty means the declared name, and a credential sent under a different name is the only one, so nothing goes out under the declared one. An operation that declares that header or cookie as an argument of its own sends the value a call passes for it instead, under either name; a query parameter that it declares gives way to the credential. |
| `headers` | Extra headers sent with every request. A header, or a cookie in its `cookie` header, that has the name of a scheme's goes out only where the client holds no credential for it, as [Sets of schemes](#sets-of-schemes) describes. |
| `params` | Default values for the path and query parameters an operation declares, each a string or a number, keyed by the model's name for the parameter or the API's, and the model's name wins. The option is read last: a value the operation would otherwise take wins, from the call's match or data or, for a path parameter, the entity's match or data. A name the operation does not declare is never sent, and a default never enters a request body. A default for the parameter that carries a scheme's credential goes out only where the client holds none for it, as [Sets of schemes](#sets-of-schemes) describes. A default for a path parameter lets the call reach an endpoint that requires it, but among the endpoints a call can reach it does not decide which one. `direct()` fills each placeholder of its path that its own `params` leave out, under the model's name for that parameter first and then the placeholder's own; where the model names it more than one way, the first name in sorted order that the option holds wins. |
| `allow.method`, `allow.op` | Allow-lists, each a list of names. A name matches whole and in any case, so `PU` never allows `PUT`. `allow.method` also governs `direct()` and `prepare()`, which send the method in upper case. An `allow.op` entry may be any [operation key](features.md#operation-keys): `<op>`, `<entity>.<op>`, `<entity>.<op>:<action>` or `*`. |
| `extend` | Feature instances supplied at construction. |
| `utility`, `system.fetch` | Platform seams. |
| `system.now`, `system.nonce` | The clock, in seconds since the epoch, and the nonce a signing scheme uses, as plain data. Read in test mode only, to pin a signature. |
| `test.active` | Test mode: the `test` feature's mock transport answers every request, unless the caller sets `feature.test.active` itself. |
| `clean` | Redaction of everything the SDK emits: `active`, the lists `keys` and `values`, `mask`, and the integers `hint` and `min`. See [secret redaction](../explanation/secret-redaction.md). |
| `server.name` | The name of a server the API declares, whose URL becomes the base. A named server's own variables keep their defaults. A `base` option wins over a name, and an unknown name is refused with `server_unknown`, listing the names. |
| `server.variable` | Values for the variables of a templated base URL, keyed by variable name. In every bundled target it also fills, by name, the variables of the server an operation declares. |
| `limit.buffer` | The most bytes a response body read into memory may hold: a raw text body, an event stream, or the bytes of a binary handle's `bytes()`. Checked against the declared length first and against the count while reading. 16 MiB. Some targets check an event stream only once it has ended: see [Event streams](#event-streams). |
| `tls.fingerprint`, `tls.ca` | What the default transport trusts over TLS, for a service with a self-signed certificate. `fingerprint` pins the SHA-256 of the server's certificate, as hex, bare or colon-paired, with an optional `sha256:`: that certificate stands in for the trust store, and its name and dates are still checked. `ca` is PEM text, the only authority trusted. With both set, both must hold. They judge the API's own origins alone: the platform's trust store verifies any other. Verification is never switched off, and no byte of a request is sent before the certificate passes. A supplied `system.fetch` makes its own decision. See [Where the TLS trust holds](#where-the-tls-trust-holds) and [TLS trust by target](#tls-trust-by-target). |

`feature` holds each active feature's own options, assembled per target
from the feature's records.

### Where the TLS trust holds

`tls.fingerprint` and `tls.ca` judge a server that the client's credentials
go to:

- at an origin of the API's: the client's base URL, and the servers that an
  operation declares
- at the origin that a request first goes to, where a feature of the project
  rewrites its URL

The platform's trust store verifies any other server, such as the file store
that a redirect or a signed link leads to. A client that pins its API's own
certificate can still download a file from a store with a public one.

A store whose certificate comes from the authority in `tls.ca` needs that
authority in the platform's trust store too, or a `system.fetch` that trusts
it.

### TLS trust by target

Each SDK target's own transport honours `tls`, with these exceptions:

- The cpp, zig and ocaml SDKs bundle no live transport. Their options carry
  `tls`, and the `system.fetch` a caller supplies applies it.
- The swift SDK honours `tls` on Apple platforms only. Elsewhere `URLSession`
  asks no delegate about a server's certificate, so an `https://` request
  under `tls` is refused rather than sent on the default trust.
- In the rust SDK a pinned certificate's dates are not checked, as `webpki`
  anchors no chain at a leaf certificate. Its platform store is the set of
  roots that `ureq` carries, not the system's.

Where a client offers no pin of its own (py, php, elixir), the transport
reads the certificate with a handshake that sends nothing, compares it with
the pin, and then trusts exactly that certificate for the request. The c and
lua SDKs also read `<PROJ>_CA_BUNDLE` from the environment, a PEM file of
roots that join the platform's, and the c SDK reads `<PROJ>_TLS_PIN`, a
fingerprint. Both apply where the option sets neither, and the bundle also
applies at any other origin than the API's.

Through a proxy the go and py SDKs check the server's certificate against
the host or IP address the request names, inside the proxy's tunnel. An
`https://` proxy is met with the system's trust, never with `tls`, which
belongs to the server.

A target's `provides: { schema: true }` tag is a narrower claim, and not the
one this section describes: it says the target can also run the `validate`
feature, which needs a per-target implementation on top of the module.

## `main.kit.optdoc`

A project declares no option documentation here. Generation refuses an
entry, naming the [record](#mainkitoptionid) to write in its place, as it
does for `main.kit.optspec`: an entry's `desc` is the record's `desc`, its
`required` text the record's `when.required.desc`, and `credential: true`
its `secret`.

## `main.kit.quickdoc`

What a README's quick start says of the credential: where the calls it makes
do not need one, where the definition does not say whether they do, and,
before its steps, where the project requires one. Each entry is one sentence,
and `{credential}` in it names the client's options, or the environment
variables they are read from.

| Field | Type | Default | Said where |
| --- | --- | --- | --- |
| `optional` | string | `The calls shown here need no credential, though the API also accepts one, as {credential}.` | The quick start makes the client without the key, and at least one of its calls takes the credential as optional. |
| `unspecified` | string | `The API takes a credential, but its definition does not record which calls need it, so the example sets {credential}; without it, the client sends none.` | The quick start sets the key, and none of its calls needs it, but nothing records whether at least one does: neither the definition nor the guide. The scheme may be the definition's or the guide's. |
| `required` | string | ``Set {credential} first: making a client without its credential fails with the code `auth_required`.`` | Before the steps, where the project sets [`main.kit.config.auth.required`](#mainkitconfig-from-apidef) and the client takes the credential as options. It names the variables the example reads. |

A project writes its own sentence for any of them in its own model.
`ts/test/quickstart.test.ts` pins that.

### What a quick start shows of the credential

The fact `main.kit.fact.quick` decides, once, whether a quick start sets the
key and which sentence follows it, for each of four sets of calls:

| Scope | The calls | Read by |
| --- | --- | --- |
| `top` | The root README's quick starts: the `list`, `load` and primary operation of the entity the fact's `entity` names, and the `load` of an entity nested in another. | `ReadmeTop` and every `ReadmeTopQuick_<t>` |
| `readme` | A target README's tutorial: every operation of the entity the fact's `entity` names, and the nested `load`. | `ReadmeQuick` and every `ReadmeQuick_<t>` |
| `surface` | Every operation of every active entity, since a consumer sets its credential once for all of them. | The `go-cli` and `go-mcp` `Main` |
| `data` | The `list` of the entity the fact's `entity` names, which the `py-data` notebook and README load their first table with. Where no active entity has a `list`, every operation of every active entity, as `surface`: the notebook then shows no call, and its credentials step serves whatever the reader calls next. | The `py-data` `Main`: the notebook's credentials step and the README's Credentials section |

A target demonstrates a subset of its scope's calls, so the key shows where
any call in the scope needs it. `ts/test/quickstart.test.ts` checks, in
every SDK target and in `py-data`, that no quick start makes a call outside
its scope. Where `key` is false, the `py-data` notebook writes no placeholder
key into the environment, and its README shows no assignment of one. Where
the package has no table, it leaves out the `optional` sentence, which
speaks of the calls shown.

| Field | Type | Description |
| --- | --- | --- |
| `calls` | list | Each call's `entity`, `op` and `credential`: the strongest of its active points', in the order `required`, `unspecified`, `optional`, `none`. |
| `credential` | string | The strongest over `calls` in the same order, `''` with no call. |
| `key` | boolean | Whether the quick start sets the key, and the secret where the scheme sends one. |
| `note` | string | `optional`, `unspecified` or `''`: the `main.kit.quickdoc` sentence that follows the example. |
| `text` | map | That sentence, naming the options in `text.option` and the consumer's variables in `text.env`, each in the escaped forms every document text has; empty forms where `note` is `''`. |
| `before` | map | The `main.kit.quickdoc.required` sentence, which goes before the steps, in the escaped forms every document text has; empty where construction refuses no client for want of a credential, as where the `secrets` or `station` feature is on by default. The consumers word their own. |
| `entity` | string | In `top`, `readme` and `data` alone: the key, in `main.kit.entity`, of the entity the scope's examples lead with, or `''` where there is none. |
| `actions` | boolean | In `top` and `readme` alone: whether every call of the API asks for an action by name, so that the scope has none to show. The README then says so, and links to the calls that REFERENCE.md shows. |

`top.entity` is the first active entity with a `list`. Where none has one, it
is the first with a `load` that needs no parent's id, and then the first with
any `load`. Where no entity reads, it is the first with a `create`, and then
the first with any operation, so a quick start always shows a call where the
API has one. `readme.entity` is the first active entity with any operation.
An entity whose endpoints are all actions has none, and comes first only
where no other does. `ts/test/quickentity.test.ts` pins both orders, and that
every SDK target's quick start and tutorial make the call.

`data.entity` is the first active entity, in the order of the keys, whose
`list` needs no argument. Where each `list` needs one, it is the first with a
`list`, and the examples show the call with an example value for each argument
the API requires.

`key` is false where the SDK carries no credential code (`fact.auth.apikey`
is false). It is true, with no sentence, where the client does not take the
credential as options at construction: a cookie, or a scheme such as
`oauth2` that is not an API key, a bearer token, HTTP Basic, or HMAC. It is true where
the project sets [`main.kit.config.auth.required`](#mainkitconfig-from-apidef).
Otherwise it is false where the scope's `credential` is `optional` or
`none`, and true where it is `required` or `unspecified`.

`note` is `optional` where the key is hidden and some call takes the
credential as optional, and `unspecified` where the key shows, no call needs
it, and a point records `unspecified`. A point with no `cr` reads as
`unspecified` for `key` and gives no sentence, since its definition may well
say: a model built before apidef 8.39.0 has quick starts with the key and
without a sentence, as before. `ts/test/authshape.test.ts` pins each case
over four public API definitions, in a default project, one that sets
`required`, and one whose model records no `cr`, and
`ts/test/quickstart.test.ts` pins a scheme with a secret and calls that
differ between the scopes. Both check where the `before` sentence goes: after
the root README's two quick start headings, and at the end of the paragraph
that opens each tutorial.

## `main.kit.info` (from apidef)

The spec's metadata. The README components read their wording through
[`main.kit.text`](#mainkittext), which falls back to the same slots here:
`title`, `summary`, `website`, `tagline`, `about_md`, `homepage`,
`docs_url`, `meta_source` and `entity_desc` (a map of
`entity → description`). `info.auth` set to `false` marks the API as
needing no authentication, and its SDK carries no credential code unless
`config.auth.active` is `true`.

Each server in `info.servers` has a name that a client passes as the
`server.name` option. It is the `name` the project gives the server, else the server's
`description` in lower case with each run of characters other than letters
and digits as one `_`, trimmed of `_` at either end, else its position from
`0`. A name an earlier server already holds takes the lowest suffix `_2`,
`_3` and so on that no server holds. Each target's `REFERENCE.md` lists the
names where the API declares more than one server.

`info.security` is the API's primary security scheme, and its
`alternatives` the schemes a client may use instead, each with the `scheme`
name the API declares it under. A server's `scheme` names the one a client
of that server uses unless its `auth.scheme` option names another, and a
name the API does not declare fails generation. A scheme of type `hmac`
carries an `hmac` block that the generator compiles into the config once;
see [the `hmac` feature](features.md#hmac).

apidef 8 writes `info.security` itself. apidef 9 writes `info.scheme`
instead, each scheme keyed by the name the API declares it under, and
`info.requirement`, the sets of scheme names a call can send, the set that
holds the API's primary scheme first. The generator reads `info.security`
from a model built by either: before the fact pass, it derives the key from
the other two, in the shape apidef 8 writes, and leaves a model that has no
`info.requirement` as it is. The derived scheme is the first name of the
first set, carrying the `exchange` that scheme declares, and each other set
is an alternative, without an exchange. A key a project writes under
`info.security` itself takes the place of the derived one. Three cases read
differently from apidef 8:

- where the first set holds two schemes, the derived scheme is the first of
  them by name, and the set stays among the alternatives;
- where apidef 8 named a primary scheme that no operation accepts, apidef 9
  leaves that scheme out, so the derived scheme is the first set's;
- where a guide scheme marked `primary` displaces a scheme that refreshes its
  token, the exchange stays with that scheme, among the alternatives, so
  the derived `info.security` carries none.

A server's `scheme` may name a set, its names joined by `+` in any order,
or one scheme's name for the set that holds it alone. A client of that
server sends the set unless its `auth.scheme` option names another. A name
holding a scheme the API does not declare fails generation, naming the
schemes it declares, and so does the name of a scheme that no set holds
alone, unless it is the primary scheme. A server that names the primary
scheme where it opens a set of several, a join of declared schemes that
matches no set, or a scheme only a dropped set holds, chooses no set: its
clients choose as they would with no default there, and a generation warning
names the server.

### Sets of schemes

`info.requirement` lists the sets of schemes a call can send, the API's
first set first. In a model built by apidef 8, the primary scheme alone is
the first set, and each of its `alternatives` follows. The fact pass writes
`main.kit.fact.sets` from them, in that order: each set's `name`, its schemes' names joined by `+`, its `scheme`
names, the `option` records it is sent with and the `credential` records a
client must hold where the project requires them. `main.kit.fact.schemes`
lists every scheme that some set names, and the generated config carries
`sets` beside `schemes`.

A scheme's kind is the shape of what it sends: `apikey`, `bearer`, `basic`
and `hmac`, as before, `client` for an `oauth2` scheme whose token the
client refreshes with its own id and secret, and `refresh` for one whose token
it refreshes with a refresh token. A mutual TLS scheme keeps the kind and the
options that earlier releases gave it, and so does an HTTP scheme other
than Basic and Bearer, such as Digest, although a client certificate or a
challenge is not something the SDK sends. The fact pass drops a set it cannot send, and a
generation warning names the set and the reason:

- a set holding two schemes that each refresh a token;
- a set holding two schemes that each sign a request, since the `hmac`
  feature signs with one;
- a set holding a scheme whose own name holds `+`, which joins the names of
  a set, where another set has the same name once each name is split at
  `+`.

Where no set is left, the SDK sends no credential, and the warning says so.
Each scheme of a set is placed where the API declares it, with its own
header, query parameter or cookie name, and its own prefix. A client whose
set holds several schemes refuses `auth.name` and `auth.prefix` with
`set_placement`, naming the set, since one name cannot place them all.

A request carries the client's own credential where the client holds one,
and otherwise what the caller wrote, in the header, the cookie, or the query
parameter that a scheme names. Header names are compared without case, and
the names of cookies and parameters with it. Where the client sends a
credential for any scheme of its set, be it an option's, one the
[`secrets`](./features.md#secrets) feature holds, or a signature, it drops
what its `headers` and `params` options set under the name of a scheme, of
that set or of the API's first set. What they set for a scheme that it holds
no credential for stays, and goes out beside the credentials of the others. A
client that sends no credential sends both options as written.

What a call passes itself goes out whatever the client holds: a header or
cookie argument its operation declares, a header or a cookie in the `headers`
of its control argument or of `direct()` and `prepare()`, and a parameter in
the `query` or the path of either. A query argument that the operation
declares does as the `params` option does, so the client's own credential
takes its place where the client holds one. A request has one `cookie` header,
which holds the caller's cookies and the SDK's together.

Generation warns where the API's first set needs a feature the model leaves
off: `hmac` for a scheme that signs, and `secrets` for one that refreshes its
token. A client of that set is built, and a `401` or `403` to a request it
sends without the credential ends by naming the feature, unless the client's
`secrets` or `station` feature is active. Where the project requires its
credential, construction refuses instead: a client of a signing set without
the `hmac` feature, and one of a set that refreshes its token with neither the
token nor an active `secrets` or `station` feature, outside test mode.

## `main.kit.config` (from apidef)

Build/runtime configuration. The generator reads `config.auth.active`
(set `false` to disable auth code, `true` to keep it when the spec
declares no security scheme), among others. See
[`isAuthActive`](./api.md#isauthactivemodel--boolean).

`config.auth.required` is the project's to set. Unset, a client is created
with or without the credential its API's scheme takes, and one made without
it sends none: no header, query parameter, or cookie carries an empty
credential. Set `true`, a client made outside test mode without the options
its scheme reads, as [Credentials a scheme reads](#credentials-a-scheme-reads)
describes, is refused with `auth_required`, naming each missing option. A
client with `auth.active` false, one in test mode and one with the
`secrets` or `station` feature active are still made. The generated config lists the options a
client is refused without in `credential`, and each scheme's in its own
`credential`; both are empty unless the project sets the key. It lists the
options that set the credential in `needs`, and each scheme's in its own
`needs`, whether or not the project sets the key: a `401` or `403` to a
request that carried no credential names them in its message, except where
the client's `secrets` or `station` feature is active. Set it in the project's own
model:

```aontu
# .sdk/model/project.aontu
main: kit: config: auth: required: true
```

`config.headers` is the project's to set too: a map of header names to the
values that every generated client sends with each request. The scaffold's
`config.aontu` sets `content-type`, which a request without a body leaves out,
unless it is a `GET` or a `HEAD`, and a project adds its own:

```aontu
# .sdk/model/project.aontu
main: kit: config: headers: 'x-api-version': '2025-01-01'
```

The map is the default of the client's `headers` option, and the REFERENCE
prints it there. A client made with a `headers` option adds to the map, and
replaces a header of the same name, whatever the case of either. A header
parameter that the map names, in any case, is an optional argument of its
operation, and the value a call gives it replaces the map's.

`config.docs_order` is the project's to set too: a list of target names, in
the order the root README, the changelog, and the security policy list the
languages. A name is the one a target was installed from, so an alias is
placed with its origin. Unset, the list is empty and each target's own rank
decides: a target states its rank in its
[language module](./project-layout.md#the-language-module), the lowest rank
comes first, and a target with no rank follows the ranked ones. The CLI and
the MCP server come last under either rule.

```aontu
# .sdk/model/project.aontu
main: kit: config: docs_order: ['go', 'ts', 'py']
```

`config.repr` is the project's to set too: how an SDK's source holds its
config, the part of the model that a client reads when it runs. `'data'`
embeds it as JSON text, which the SDK parses when it is first used.
`'literal'` writes it as code in the SDK's language, which is easier to read
while you debug and costs the compiler more. Unset, it is `'auto'`: a
literal up to 256 KB of JSON, or up to 64 KB in `csharp`, and data past that.
`cpp`, `java`, `kotlin`, `perl`, `rust`, `scala`, and `swift` embed data at
every size, whatever the key says, and some others do where
[an option record moves a default](#targets-that-read-options-through-the-table).
The values are the same either way.

```aontu
# .sdk/model/project.aontu
main: kit: config: repr: 'data'
```

## Index files

`feature-index.aontu` and `target-index.aontu` are plain include lists.
`feature add` / `target add` append `@"<name>.aontu"` lines (idempotently
— a name already present is not added again):

```jsonic
# Features
@"test.aontu"
@"log.aontu"
```

## See also

- [Operation pipeline and feature hooks](./hooks.md)
- [Project layout](./project-layout.md)
- [Add a feature](../how-to/add-a-feature.md)

## Documentation editions

Docgen extends the same model under `main.kit.doc`. Its schema is supplied
by `@voxgig/docgen/model/docgen.aontu`, included by each installed edition.
Use `style` for shared branding and `edition.<name>` for each output's
activation, path, filters, and style overrides. Documentation settings do
not change SDK README generation.

Install an edition with `voxgig-sdkgen edition add presentation`. New
projects include `summary` and `github-pages`. The
[docgen guide](https://github.com/voxgig/docgen#configure-the-model)
describes all settings and the generated text QA and deployment workflow.
