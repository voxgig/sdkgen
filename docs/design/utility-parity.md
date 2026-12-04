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
- The upgrade how-to carries "Upgrade to 4.62.0"; the version is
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

(pending)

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

(pending)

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

### lua

(a) A table, declared once with `---@class ParamDef` and its `---@field`s in
`utility/param.lua`: Lua has no record type, and the struct port reads the
config's own tables. (b) The config is table literals; nothing converts.
(c) `---@param` and `---@return` on every utility; documentation, as
lua-language-server is not installed. (d) `param` loses its string branch;
the test feature calls `helpers.param_value(ctx, ctx.point, key)`.

### ocaml

(pending)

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

(pending)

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

(pending)

### zig

(pending)

## 3. The file splits (#558)

In order of distance from the reference: clojure, elixir, ocaml, zig,
scala, swift, kotlin, then the three names java, lua and rust still group
(`ts/test/utilitytree.test.ts` holds the measure, with a reason per
target). Each split is its own pull request, run on its toolchain, and its
D19 decision is recorded here as it is made.
