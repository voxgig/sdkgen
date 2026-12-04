# ocaml hand-off from shapes-f

Nothing for ocaml is in the worktree `/home/user/wt/c10`. These are DRAFTS. None of them has been compiled or run, and no ocaml BEFORE matrix was measured.

All of them sit in `$SCRATCH/shapes-f/workml/`. Each file is a full copy of its file at a9454d4e6, with the edits applied:

- `codec_test.ml` (tm/ocaml/test/codec_test.ml)
  - `named`/`params`: path parameters from `args.params` plus `select.exist` (rule 3), replacing the parse of `parts`.
  - `slot_of ename op point`: the generator's `entitySlots` rule (rule 1). It is used for raw sends, the store round-trip cases and the origin slots.
  - Raw binary write that is no slot: sent through the operation with `~sources:[(Sdk_binary.raw_body_key, src)]` (rule 4). This is the SDK's own way of giving a plain op a byte body: `handle_codec.ml` bh_put uses it.
  - The store `offline` builds the record and the match from the point's params, not from a hard-coded `id`.
  - Origins print the WORDING.md lines. With no slot they print the skip line and the counted line at zero. With one direction missing they print `binary: origins has no read slot to follow` / `no write slot to refuse`.
  - A new store case `<e>.<op>: a plain raw binary body answers a record offline` (the case ADDENDUM-2 asks for), placed as the reference places it.
- `binary_test.ml` (tm/ocaml/test/feature/binary/binary_test.ml)
  - `slots()` applies `entitySlots`: the write op is the first of update, patch, create, and an unnamed write counts only beside an unnamed read.
  - `params` includes `select.exist`.
  - `let () =` main is rewritten to WORDING.md: the no-slot/no-session lines, plus `lacking` for store, resume, hardening, transport and session. When there is no write slot, the session put() cases are filtered out silently.
- `TestClean_ocaml.ts` (src/cmp/ocaml): the slot params include `select.exist`. The no-slot capability path prints the WORDING.md lines.
- `sdk_features.ml` (tm/ocaml): the test-feature mock fix from ADDENDUM-2. `slot_kind config entname point opname` answers "write" for a raw binary body only when it is named, or when the entity has an unnamed raw binary load. The caller passes `fctx.c_config op.op_entity`.

Earlier evidence for ocaml (not mine): `$S/shape/W.ocaml.log`, `S.ocaml.log`, `cleanB.ocaml.log`.

Tools that may help: `shapes-f/mx.sh` (matrix.sh that also tees the suite output to `<log>.out`), `cell.sh` / `cells.sh` (single cells, tee'd), `tee.js`.
