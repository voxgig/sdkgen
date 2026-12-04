# The lines a suite prints for what it left out: one wording in every target

The reference (`ts`, `js`) prints these. A lane may come to read them, so
every target prints them letter for letter, in whatever way its test
framework prints a line the lanes can see. The reference's source for them:
`ts/project/.sdk/tm/ts/test/feature/binary/Binary.test.ts` (`lacking`,
`NO_SLOT`, `READ`, `ANY`), `tm/ts/test/codec.test.ts` (`ORIGINS_LACK`) and
`src/cmp/ts/TestClean_ts.ts`, as they are in `/home/user/wt/p2`.

## Binary suite

An SDK with no slot and no upload session (nothing runs):

```
binary: skipped, this SDK declares no binary slot
binary: ran 0 case(s), 0 failed
binary: store ran 0 case(s), 0 failed
binary: resume ran 0 case(s), 0 failed
binary: session ran 0 case(s), 0 failed
binary: hardening ran 0 case(s), 0 failed
binary: transport ran 0 case(s), 0 failed
```

A block left out, the others still running: its skip line, then its counted
line at zero.

```
binary: <block> skipped, <why>
binary: <block> ran 0 case(s), 0 failed
```

`<block>` is the word of the block's counted line: `store`, `resume`,
`session`, `hardening`, `transport`; the main block has no word, so its two
lines are `binary: skipped, <why>` and `binary: ran 0 case(s), 0 failed`.
`<why>` is one of exactly these:

- `this SDK declares no binary slot to read` (a block that needs a slot it
  can read: store, resume)
- `this SDK declares no upload session` (the session block)
- `this SDK declares no binary slot, only upload sessions` (the main block,
  hardening and transport, in an SDK whose only binary points are session
  appends)

A block that still has cases to run prints nothing extra for the cases it
could not build.

## Codec suite, origins block

- only one direction to test: `binary: origins has no read slot to follow`
  or `binary: origins has no write slot to refuse`
- no slot at all:

```
binary: origins skipped, this SDK declares no binary slot
binary: origins refused 0 redirect(s), followed 0, leaked 0 credential(s)
```

## Clean sweep, capability part, with no slot to transfer

```
clean: capability skipped, this SDK declares no binary slot
clean: capability swept 0 surface(s), 0 leak(s)
```

## What must not change

The counted lines of the lanes' own model (shape `L`) keep the numbers they
have, and the lines above appear nowhere in an `L` run.
