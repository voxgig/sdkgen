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

(pending)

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

(pending)

### elixir

(pending)

### go

(pending)

### java

(pending)

### kotlin

(pending)

### lua

(pending)

### ocaml

- (a) A `param_def` record type in `sdk_types.ml`, its fields prefixed
  `pd_` as the module's other records are, with `pd_example : value option`.
  The point stays a `value`, as the context carries it.
- (b) `param_def_of_value` in `sdk_runtime.ml` is the one conversion, called
  where `prepare_params_util` walks the point's `args.params`.
- (c) `param_util` and the `u_param` slot are `ctx -> param_def -> value`;
  the compiler checks it.
- (d) The `typify` branch goes. The test feature calls
  `param_value ctx ctx.c_point key`, the harness's `u_param` stub goes as
  the ts one did, and the corpus runner wraps a name.

### perl

(pending)

### php

(pending)

### py

(pending)

### rb

(pending)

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

### scala

(pending)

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
