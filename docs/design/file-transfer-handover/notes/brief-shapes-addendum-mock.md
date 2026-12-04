# Addendum 2 to W-SHAPES-TASK.md: file flows, and the test feature's mock

The matrix has a sixth lane, `flow`, and two shapes for it:

```
bash $S/shape/matrix.sh <your worktree> <target> $S/<your scratch>/m "FF1 FF2 L" flow
```

It runs your target's file-flow lane, which is the generated per-entity
tests of the entities NAMED `artwork` and `episode` (every target's lane
picks them by name), with those two names given to entities apidef itself
built from its own definitions:

- **FF1**: apidef's `part` under the name artwork: JSON create and load, an
  UPDATE that takes a plain raw binary body, and the file flow apidef
  writes for it (`create > update`, the update's file step `via: "body"`);
  and apidef's `track` under the name episode (a named slot read and
  written beside JSON routes).
- **FF2**: apidef's `upload` under the name artwork: a CREATE that takes a
  plain raw binary body, with its file flow (one step, `create`,
  `via: "body"`); and apidef's `render` under the name episode (raw text
  create and update).

Targets with a file-flow lane: ts js go py rb php perl lua java kotlin scala
csharp rust c cpp ocaml elixir clojure (not zig).

## What the reference shows before any change

- FF1 flow: PASS.
- FF2 flow: SUITE-FAIL. The generated entity test's `file` case dies with
  `create: request: 404: Not found`.

The cause is in the SDK's own `test` feature, not in the test: its mock
decides what a point moves by `slotKind` (ts:
`tm/ts/src/feature/test/TestFeature.ts`, about line 129), which answers
`write` for EVERY create, update or patch whose body is raw and binary, and
`_slotAnswer` then looks for the record the point names by its path
parameters. A create with a plain raw body names no record, so the mock
answers 404. Anyone who uses test mode on such an API (every consumer's
offline entity tests do) gets a 404 from `create`. A plain raw UPDATE
passes only because the mock files the bytes under the record's unnamed
slot, which the entity does not have.

## The rule (it is rule 1, in the mock)

In your target's `test` feature, a point is a slot write only by rule 1 of
the brief: named by `$action`, or unnamed on an entity that has an unnamed
read slot. A raw binary body that is not a slot is handled as the operation
it is: a create makes a record and answers it, as the mock answers any
create; an update or patch changes the record its parameters name and
answers it. The bytes are not record data and are not kept. Whether the
entity has an unnamed read is read from the entity's own `load` points in
the config the mock already holds.

This is a change to SDK source, which the brief allows for a defect of the
SDK itself: say so first in your report, with the failing FF2 cell as the
evidence. It is not test-only code, so it needs a case of its own in your
target's suite for the `test` feature's byte store (where the store block
of the binary suite, or the feature's own test, lives): a create with a
plain raw body answers a record in test mode. That case cannot run on the
lanes' own model (it has no such point), so it runs wherever the SDK has
one and is otherwise left out by rule 2; the matrix shapes P, X, F1 and F2
have one.

## Done, restated

No SUITE-FAIL in `W R P S X F1 F2` for codec, binary, clean (and readme,
readmeF where your target has them); `flow` is PASS for `FF1`, `FF2` and
`L` where your target has a file-flow lane; `L` is PASS everywhere with its
counted lines unchanged; the trim lane still passes.
