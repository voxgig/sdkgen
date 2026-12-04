# Follow-up task: a file example names its entity apart from its own variables

A small second task for the same targets and the same worktree, AFTER your
shapes work is finished and reported. Leave your shapes changes where they
are; this adds to them.

`S=$SCRATCH`

## The defect

Each target's file examples (`ts/project/.sdk/src/cmp/<t>/fileexample_<t>.ts`,
shown in the generated README and REFERENCE) declare names of their own, and
name the entity's variable from the entity with `exampleVarName`. In the
reference:

```ts
const artwork = client.Artwork()
artwork.match({ id: 'a01' })

const content = await artwork.binary().bytes()
```

An API whose file-carrying entity is called `content` (or `handle`, `head`,
`info`, `token`, whatever the example itself declares) gets
`const content = client.Content()` and then `const content = await ...`:
declared twice, which does not compile in ts, js, go, java, kotlin, scala,
csharp, swift, c, cpp or zig, and in a target that allows rebinding quietly
replaces the entity with its bytes, so the lines after it call methods on
the wrong value. The generated README test of that SDK then fails.

## The fix

A shared helper exists for it; apply it to your worktree first:

```
cd <your worktree> && git apply $S/filevar-helper.patch
cd ts && PATH=/opt/node24/bin:$PATH npm run build
```

(Do not edit what the patch touches, `ts/src/**`, `ts/dist/**`,
`ts/test/exports.json`: the orchestrator already has it and takes only
`ts/project/.sdk/**` from you.)

```ts
import { fileExampleVarName } from '@voxgig/sdkgen'
// the entity's usual example name, with `_` added while it is one of `locals`
fileExampleVarName(ent.name, target.name, LOCALS)
```

For each of your targets:

1. Read every block `fileexample_<t>.ts` writes (the read, write, resume,
   session and any other example, in each variant: with and without the
   feature, with and without each plugin) and list every name those blocks
   DECLARE for something other than the entity: a variable, a constant, a
   loop or closure parameter, a `catch` or error name, a destructured name.
   In a target where a function or type name shares a scope with variables
   (c, elixir, clojure, ocaml), include every bare name the blocks call or
   define that an entity variable could shadow or be shadowed by.
2. Put that list in ONE constant at the top of the component, with a
   one-line comment saying what it is, and take the entity's variable from
   `fileExampleVarName(<entity name>, <target name>, LOCALS)` everywhere the
   component names it (a session example's entity too). Nothing else about
   the examples changes: for the lanes' models the output is byte for byte
   what it was (check with a diff of a generated README and REFERENCE before
   and after).
3. Prove it. Generate an SDK whose file entities are NAMED like your locals
   and run or compile its documented examples the way your target's lane
   does. The lanes' model with names replaced is enough, for instance with
   `node $S/gen-model-sdk.js` (its header says how) and an expression like
   `CODEC_MODEL.replace(/\bartwork\b/g, 'content').replace(/\bArtwork/g, 'Content').replace(/\bepisode\b/g, 'handle').replace(/\bEpisode/g, 'Handle')`
   with the features and plugins your documentation lane uses. Pick the
   replacement names from YOUR list, one that the read example declares and
   one that the write or resume example declares; if your target has session
   examples, do a third run with a session entity renamed the same way
   (`SESSION_MODEL` is in scope too; rename only the entity's own name, not
   the dialect's header names). Show the failing compile or run BEFORE the
   change, and the pass after.

## Rules

Same as the shapes task: your targets' trees only, no commit, comments by
`COMMENT-POLICY.md` (`make comments` passes), one compile at a time. Keep
your STATE and PROGRESS files going.

## Report

RESULT; per target: the list, where the entity's variable is taken, the
BEFORE failure (what was renamed to what, and the compiler's or runner's
message), the AFTER pass, and the diff check that the lanes' own documents
are unchanged; QUESTIONS.
