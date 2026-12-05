# Design note: utility parity and typed signatures (#558, #559)

Status: **in progress** (2026-12-04). This is WP6 of
`docs/design/payconex-review-plan.md`, release R5, worked under the plan's
rulings D19 to D22. Section 1 records what the reference phase settled;
section 2 is written per target before that target changes; section 3
follows the file splits.

## 1. The reference phase: ts and js

- **D21.** `ParamDef` is a named record: `name`, `orig`, `type`, `kind`,
  `reqd` and an optional `example`. ts declares it as an interface in
  `tm/ts/src/types.ts`; js as a JSDoc typedef in `tm/js/src/types.js`.
  `Point.args.params` is `ParamDef[]`, and `Point` declares `body` and
  `response`, which it carried untyped. `Context.point` stays `any`, on
  purpose: the point is read through the struct utilities.
- **D22.** `param(ctx, paramdef)` takes the record and nothing else; the
  run-time test for a bare name is gone. The test feature reads a value by
  name through `paramValue(ctx, point, key)`, and the `param` stubs left
  the generated harnesses and `ts/test/featureharness.ts`.
  `ts/test/paramcall.test.ts` scans every target's templates and
  components for a call of `param` with a string literal: ts and js are
  clean, and each other target is PENDING with exactly the files that
  still call it that way, so the list shrinks as a target moves.
- **`spec.alias` stays.** `param` still writes the point's alias for the
  name into `spec.alias` before it looks the value up. Nothing in ts or js
  reads it, and the test mock passes without the write, but the shared
  primary corpus pins it (mark 80). The corpus still passes names, so the
  ts and js PrimaryUtility runners wrap a name into `{ name }`; moving the
  corpus data belongs to create-sdkgen.
- **#559.** The ts utilities declare `Context`, `Point`, `Spec`, `Result`,
  `Response` and `StructUtility` in place of `any` in their signatures.
  The clean functions take `Partial<Context>`, `makeFetchDef` returns a
  record or an `Error`, and `prepare()` in `Main.fragment.ts` keeps
  `Promise<any>` so its public type is unchanged. Every exported js
  utility carries JSDoc `@param` and `@returns`, and a lane in
  `ts/test/generatedcompile.test.ts` type-checks a generated js SDK with
  `tsc --allowJs --checkJs --noEmit --strict` over five models, requiring
  the `checkjs: N utility file(s), 0 error(s)` line and a planted error
  to be reported.
- The upgrade how-to carries "Upgrade to 4.63.0"; the version is
  provisional until the release before it is cut.

## 2. The ports

Before a target changes, its entry here records four decisions:

- (a) the form `ParamDef` takes in the language (D21): a struct, class,
  interface, typed dict or dataclass, or a documented table shape where
  the language has no record type;
- (b) for a target whose point config loads as a `Value` tree, the one
  place where `args.params` becomes that record;
- (c) the typed-signature form (#559), and whether a checker runs it or it
  is documentation (D20);
- (d) what `param` loses and where the test feature's lookup by name
  moved (D22).

A target that cannot follow ts in one of these says why (ADR-007).

### c

- (a) A `ParamDef` struct in `core/sdk.h`, beside `Point`, built by
  `param_def_from_value(voxgig_value*)` in `core/point.c`. Its strings and
  `example` are borrowed from the tree, as `get_str` borrows; `example` is
  NULL where the model gives none. `Point.args` stays a `voxgig_value*`.
- (b) `prepare_params_util` converts each entry of `args.params`; it is the
  one caller of the constructor in the pipeline.
- (c) `param_util(Context*, const ParamDef*)`; the compiler checks it.
- (d) The string branch goes. The test feature calls
  `param_value(ctx, ctx->point, key)`; both primary suites wrap a name.

### clojure

- (a) A documented map shape, `{:name :orig :type :kind :reqd :example}`
  with keyword keys, built by `param-def` in `sdk.core`. No `defrecord`:
  the namespace has none, and its records are maps and atoms.
- (b) The point stays a `java.util.Map`. `param-defs` is the one
  conversion from `args.params`; `u-prepare-params`, `param-value`'s
  default and `model-names` read it.
- (c) Docstrings naming each argument's shape on every pipeline utility,
  and a `:pre` check that `u-param` is given a Clojure map. There is no
  checker; the docstrings are documentation. No clojure toolchain was
  present for this change, so it was read against ts by eye.
- (d) `u-param` loses its `typify` test for a string; the test feature
  calls `(core/param-value ctx (core/oget ctx :point) key)`.

### cpp

- (a) A `ParamDef` struct in `core/types.hpp`, beside `Point`, with
  `std::optional<Value> example`. `Point::args` stays a `Value`, since the
  context carries the point as a tree and `Point` is not retyped here.
- (b) `ParamDef::fromValue` is the one conversion, called where
  `prepareParams` walks the point's `args.params`.
- (c) `util::param` and the `Utility::param` slot take `const ParamDef&`;
  the compiler checks it.
- (d) The `typify` branch goes. The test feature calls
  `util::paramValue(ctx, ctx->point, key)`; the corpus runner wraps a name.

### csharp

- (a) A positional record, `core/ParamDef.cs`: `ParamDef(string? Name,
  string? Orig, string? Type, string? Kind, bool Reqd, object? Example)`,
  with every member after `Name` defaulted.
- (b) The point stays a `Dictionary`. `ParamDef.List(point)` is the one
  conversion from `args.params`, through `ParamDef.Of(entry)`;
  `PrepareParams`, `ParamValue`'s default and `ModelNames` read it.
- (c) csc is the checker: `Utility.Param` is `Func<Context, ParamDef,
  object?>`. No dotnet toolchain was present for this change, so it was
  read against the java and kotlin ports, which were compiled.
- (d) `Param` loses its `Typify` test for a string; the test feature
  calls `SdkUtility.ParamValue(ctx, ctx.Point, key)`, internal to the
  assembly as it was.

### elixir

(a) `@type param_def` in `ProjectName.Utility`, the struct port's map node
with its keys in a `@typedoc`: the BEAM has no mutable record, and the
pipeline reads and writes the config through those nodes. (b) The config
loads as nodes and a `param_def` is one; nothing converts. (c) `@spec` on
every public utility function; the compiler checks the types they name, and
nothing checks the rest, as dialyzer is not installed. (d) `param` loses its
string branch; `param_value` becomes public and the test feature calls
`Utility.param_value(ctx, S.getprop(ctx, "point"), key)`.

(e) The split (D19): a module per file is the language's own layout, so
the split is full. Each utility is `ProjectName.<Name>` in
`lib/projectname/<name>.ex`, `op_key.ex` taking the op keys out of
`ProjectName.Helpers` and `make_context.ex` wrapping `Context.new/2`.
`ProjectName.Utility` stays the module every caller reaches: it registers
the utilities, keeps the dispatch wrappers and the shared types, which the
modules name as `Utility.vmap()`, and delegates every function it held
before, as Helpers does the op keys, so no caller changed. A helper two
utilities share is public in one home: `opts_map`, `strv`, `without` and
`allowed?` in Helpers, `point_names` and `arg_names` in PreparePath,
`err_msg` in ResultBasic, `body_header` in ResultBody, and `choose_accept`
and `raw_body_key/0`, the `$body` key, in Media. The `PENDING` entry is
deleted.

### go

- (a) A struct, `core.ParamDef`, in `core/types.go` beside the other
  records, with `Reqd bool` and `Example any`; `param` takes `*ParamDef`.
- (b) The point stays a `map[string]any`. `core.ParamDefs(point)` is the
  one conversion from `args.params` to `[]*ParamDef`; `prepareParams`,
  `ParamValue`'s default and `modelNames` all read the params through it.
- (c) The compiler is the checker: `Utility.Param` is typed
  `func(*Context, *ParamDef) any`, and the go lanes build and vet it.
- (d) `param` loses its `Typify` test for a string. `paramValue` is
  exported as `ParamValue` (Go's casing for a name another package uses),
  and the test feature calls `utility.ParamValue(ctx, ctx.Point, key)`.

### java

- (a) A record, `core/ParamDef.java`: `record ParamDef(String name,
  String orig, String type, String kind, boolean reqd, Object example)`.
- (b) The point stays a `Map`. `ParamDef.list(point)` is the one
  conversion from `args.params`, through `ParamDef.of(entry)`;
  `prepareParams`, `paramValue`'s default and `modelNames` read it.
- (c) javac is the checker: `Utility.ParamFn` takes a `ParamDef`, and
  the java lanes compile it.
- (d) `param` loses its `typify` test for a string. `Param` and
  `paramValue` become public, and the test feature calls
  `Param.paramValue(ctx, ctx.point, key)`.
- (e) The split (D19): full. Java names a public class after its file,
  so the two renames rename the class too: `utility/Sources.java` becomes
  `utility/Binary.java` (`class Binary`, beside `core.Binary`, which no
  utility file imports) and the package-private `FeatureHookUtil` becomes
  `FeatureHook`. The codecs, `MakePoint`, `PrepareBody` and `Register`
  follow; method names are unchanged. `opAction`, `opKeys` and `opFileKey`
  leave `core/Helpers.java` for `utility/OpKey.java`, a final class of
  static methods. Helpers was their home, not a facade, so `MakePoint` and
  the audit, cost, metrics and rbac features call `OpKey.opKeys(ctx)` and
  so on, and no copy stays in Helpers; `unsupportedOp` and `allowed` do.
  The `PENDING.java` entry is deleted.

### kotlin

- (a) A data class, `core/ParamDef.kt`: `name`, `orig`, `type` and
  `kind` as `String?`, `reqd: Boolean`, `example: Any?`.
- (b) The point stays a `Map`. `ParamDef.list(point)` in its companion
  is the one conversion from `args.params`, through `ParamDef.of(entry)`;
  `prepareParams`, `paramValue`'s default and `modelNames` read it.
- (c) kotlinc is the checker: `Utility.param` is typed
  `(Context, ParamDef) -> Any?`, and the kotlin lanes compile it.
- (d) `param` loses its `typify` test for a string; the test feature
  calls the top-level `paramValue(ctx, ctx.point, key)`, already public.
- (e) The split (D19): Kotlin's unit of visibility is the package, not the
  file, so the split is full. Each utility is `utility/<Name>.kt`, its
  top-level functions keeping their names, so `Register.kt` binds the same
  names and no codec, entity, main module, component or test changed.
  `Sources.kt` becomes `Binary.kt`; Kotlin does not tie an object to its
  file, so `object Sources` keeps its name and its callers. The op keys
  leave `core/Helpers.kt` for `utility/OpKey.kt` as top-level `opAction`,
  `opKeys` and `opFileKey`; Helpers was their home rather than a facade, so
  the cost, rbac, audit and metrics features and `MakePoint` import them
  from the package instead. One private helper is shared and becomes
  `internal` in one home, where ts keeps it: `cleanExplain` in `Done.kt`,
  for `done` and `makeError`. `CleanConfig`, `CallArg` and the other
  shared names keep one home each (`Clean.kt`, `Param.kt`), and the
  helpers already `internal` (`callArgs`, `cookieKeep`, `cleanWith`,
  `registerValue`, `registerSensitive`) are unchanged; every other private
  helper moved with the utility that uses it. The `PENDING` entry is
  deleted.

### lua

(a) A table, declared once with `---@class ParamDef` and its `---@field`s in
`utility/param.lua`: Lua has no record type, and the struct port reads the
config's own tables. (b) The config is table literals; nothing converts.
(c) `---@param` and `---@return` on every utility; documentation, as
lua-language-server is not installed. (d) `param` loses its string branch;
the test feature calls `helpers.param_value(ctx, ctx.point, key)`.

(e) The split (D19): a module per file is how Lua loads code, so the split is
full. Every utility already had its file under `utility/` but the op keys,
which leave `core/helpers.lua` for `utility/op_key.lua`, a table of
`op_action`, `op_keys` and `op_file_key` as the sibling modules return. Lua
has no facade over `helpers`, so the callers move with them: `make_point.lua`
and the cost, rbac, audit and metrics features require `utility.op_key`, as
the ts features import `OpKeyUtility`. No delegating copy stays in `helpers`,
which `op_key.lua` requires for `to_map`; `allowed` is not an op key and
stays. `register.lua` registers nothing new, as the ts registry registers no
op key. `PENDING.lua` is deleted.

### ocaml

- (a) A `param_def` record type in `sdk_types.ml`, its fields prefixed
  `pd_` as the module's other records are, with `pd_example : value option`.
  The point stays a `value`, as the context carries it.
- (b) `param_def_of_value` in `sdk_param.ml` is the one conversion, called
  where `prepare_params_util` walks the point's `args.params`.
- (c) `param_util` and the `u_param` slot are `ctx -> param_def -> value`;
  the compiler checks it.
- (d) The `typify` branch goes. The test feature calls
  `param_value ctx ctx.c_point key`, the harness's `u_param` stub goes as
  the ts one did, and the corpus runner wraps a name.
- (e) The split (D19): the file is OCaml's unit of compilation, so the split
  is full. Each utility is `sdk_<name>.ml` at the template root, and the
  generated Makefile's `UTILITY_SRC` lists them in dependency order, since
  ocamlc links a fixed order. `Sdk_runtime` stays the module every caller
  reaches: it includes every utility module, binds `prepare_auth_util`, and
  builds and registers the utility record, so no feature, codec, test or
  component changed. A helper two utilities share has one home, as ts places
  it: `header_ci`, `raw_body_key`, `is_text_media` and `is_binary_response`
  in Media, `allow_list_has` in PrepareMethod, `placeholders`, `model_names`
  and `direct_params` in Param, and the op keys with `op_file_key` in OpKey.
  The string helpers and the pipeline object constructors (`new_spec`,
  `spec_to_value` and the rest) join `Sdk_helpers`, which `Sdk_runtime`
  re-binds. No two utilities form a cycle. The `PENDING` entry is deleted.

### perl

(a) A hash ref, its keys documented once in `utility/param.pm`: Perl has no
record type, and the struct port reads the config's own hashes. (b) The config
is hash literals; nothing converts. (c) A one-line signature comment,
`# (Type $arg, ...) -> Type`, above every utility; documentation, as Perl has
no checker for it. (d) `param` loses its string branch; the test feature calls
`ProjectNameUtilities::param_value($ctx, $ctx->{point}, $key)`.

### php

(a) An array shape, `ParamDef`, declared once as a `@phpstan-type` on
`ProjectNameParam`: the config is array literals that the struct port reads,
and a class would need a conversion `getprop` cannot see through. (b) Nothing
converts; each `args.params` entry already is that array. (c) Docblocks with
`@param` and `@return` on every utility; documentation, as phpstan is not
installed. (d) `ProjectNameParam::call` takes `array $paramdef` and loses its
string branch; the test feature calls `ProjectNameParam::value`.

### py

(a) A `TypedDict` in `pkg/core/param_def.py`; a `types.py` would shadow the
standard library's. (b) The config is dict literals, so each `args.params`
entry already is one; nothing converts. (c) Type hints on every `pkg/utility`
function and the core records they read, checked by `mypy --strict` in a
`generatedcompile` lane. (d) `param` loses its string branch; the test feature
calls `param_value(ctx, ctx.point, key)`; the harness's `param` stub goes.

### rb

(a) The config's own `Hash`, string-keyed, documented once with YARD
`@option` tags on `Param`: a `Struct` or `Data` would need a conversion the
struct port's `getprop` and `select` cannot read through. (b) The config is
hash literals; nothing converts. (c) YARD `@param` and `@return` on every
utility; documentation, as no checker (steep) is installed. (d) `Param` loses
its string branch; the test feature calls `param_value(ctx, ctx.point, key)`.

### rust

- (a) A `ParamDef` struct in `core/types.rs`, beside the feature and entity
  traits as ts keeps it in `types.ts`, re-exported from the crate root;
  `type` is spelled `r#type`. `Point` keeps `args` as a `Value`, since the
  context carries the point as a tree and `Point` is not retyped here.
- (b) `ParamDef::from_value` is the one conversion, called where
  `prepare_params_util` walks the point's `args.params`.
- (c) `param_util` and `Utility::param` take `&ParamDef`; rustc checks it.
- (d) The `typify` branch goes. The test feature calls
  `param_value(ctx, &point, key)`, and the corpus runner wraps a name.
- (e) The split (D19): full. A Rust module is its file, and every utility
  already had one under `utility/` but the op keys, which leave
  `core/helpers.rs` for `utility/op_key.rs` as the free functions
  `op_action`, `op_keys` and `op_file_key`, declared `pub mod op_key;` in
  `utility/mod.rs`. `helpers` was their home, not a facade, so
  `make_point.rs` and the audit, cost, metrics and rbac features import
  them from `crate::utility::op_key`, as the ts features import
  `OpKeyUtility`. No re-export stays in `helpers`, since a second path to
  the same function is the drift ADR-007 forbids; `unsupported_op` and
  `allowed` are not op keys and stay. The crate root re-exported none of
  the three, so `Main_rust` is unchanged. `PENDING.rust` is deleted.

### scala

- (a) A case class, `core/ParamDef.scala`, with the field `` `type` ``
  quoted, since `type` is a keyword: Scala has the escape, so the ts name
  stays.
- (b) The point stays a `JMap`. `ParamDef.list(point)` in the companion
  is the one conversion from `args.params`, through `ParamDef.of(entry)`;
  `prepareParams`, `paramValue`'s default and `modelNames` read it.
- (c) scalac is the checker: `ParamFn` is `(Context, ParamDef) => Object`.
  No scala toolchain was present for this change, so it was read against
  the java and kotlin ports, which were compiled.
- (d) `param` loses its `typify` test for a string. `Param.value` takes
  the ts name, `Param.paramValue`, and the test feature calls it.

### swift

- (a) A public `ParamDef` struct in `core/Types.swift`, registered in
  `SWIFT_SDK_TYPES`, with `example: Value?` and a memberwise initialiser.
  `Point.args` stays a `VMap`, since the context carries the point as a map
  and `Point` is not retyped here.
- (b) `ParamDef.init(_ pd: VMap)`, the form `Point.init` takes, is the one
  conversion, called where `prepareParamsUtil` walks `args.params`.
- (c) `paramUtil` and the `Utility.param` slot take a `ParamDef`. No swift
  toolchain was found where this was written, so it is unchecked until a
  lane runs it.
- (d) The `typify` branch goes. The test feature calls
  `paramValue(ctx, ctx.point, key)`; the corpus runner wraps a name.

### zig

- (a) A `ParamDef` struct in `core/types.zig`, exported from the SDK root;
  `type` is spelled `@"type"` and `example` is `?Value`. The point stays a
  `Value`, as the context carries it.
- (b) `ParamDef.from_value` is the one conversion, called where
  `prepare_params_util` walks the point's `args.params`.
- (c) `param_util` and `Utility.param` take a `ParamDef`. No zig compiler
  was found where this was written, so it is unchecked until a lane runs it.
- (d) The `typify` branch goes. The test feature calls
  `param_value(ctx, ctx.point, key)`; the corpus runner wraps a name.

## 3. The file splits (#558)

In order of distance from the reference: clojure, elixir, ocaml, zig,
scala, swift, kotlin, then the three names java, lua and rust still group
(`ts/test/utilitytree.test.ts` holds the measure, with a reason per
target). Each split is its own pull request, run on its toolchain, and its
D19 decision is recorded here as it is made.

- elixir: the full split, one module per utility; see its (e) in section 2.
- ocaml: the full split, one module per utility; see its (e) in section 2.
- kotlin: the full split, one file per utility; see its (e) in section 2.
- java: the full split, one file per utility; see its (e) in section 2.
- lua: the full split, one module per utility; see its (e) in section 2.
- rust: the full split, one file per utility; see its (e) in section 2.
