# How to debug a failing generated target

When a generated SDK won't build or its tests fail, follow this process.
It keeps you fixing the *generator* rather than the disposable output.

## 1. Decide where the error actually lives

A compile/build error in the generated SDK (e.g. `go build ./...` fails)
points to one of two sources:

- a **template** — `ts/project/.sdk/tm/<lang>/…` — for literal,
  API-independent source (transport, base classes, utilities); or
- a **component** — `ts/project/.sdk/src/cmp/<lang>/…` — for generated,
  API-dependent source (entity classes, the constructor, README, tests).

Open the broken generated file. If it looks the same for every API, the
bug is in a template. If its shape tracks the entities/operations, the
bug is in a component.

## 2. Reproduce with more signal

Turn up logging and use a dry run to see the plan without writing:

```bash
voxgig-sdkgen -g debug -y target add <lang>
```

For generation itself, `npm run dry-generate` in the consumer `.sdk/`
plans a whole run and changes no file, prune included.

During generation (in the consumer `.sdk/`), a higher debug level surfaces
per-file merge results and warnings. An `optional-component-missing`
warning means a target has no component for one documentation section:
it names the section left empty and the file that would fill it, and the
SDK's code is complete without it. An optional component that replaces a
shared default reports its absence at debug level only, as
`optional-component-default`. A genuine
load error (syntax error, bad import) in such a component now propagates
rather than being swallowed, so a stack trace pointing into
`cmp/<lang>/Readme*_<lang>` is a real bug to fix, not a missing file.

## 3. Fix in the generator, never in the output

Generated files in `go/`, `ts/`, `js/`, … are overwritten by
`generate` / `reset`. Edit the template or component in
`ts/project/.sdk/`, then propagate. **Never** edit the generated file as the
fix.

## 4. Propagate the change

```bash
# consumer .sdk/
npm run add-target <lang>
npm run generate
```

`generate` rewrites every file it generates and substitutes the
placeholders (`ProjectName`, `GOMODULE`, and the rest) on every run, so a
regenerated file never keeps a stale copy. A literal placeholder in the
output means the copy that wrote the file had no value for it. (Full
explanation in
[Customize templates and propagate the change](./customize-and-propagate-templates.md).)

## 5. Check cross-language parity

Fixing one language often reveals the same latent bug in others. The
**JS/TS targets are the reference** — compare the broken language's
template/component against the `ts` equivalent. Test-runner matching logic
in particular should mirror the vendored omni resolver `js/test/omni.js` — the shared corpus runner is vendored @voxgig/omni, driven natively by a small per-language resolver.

## 6. Validate end to end

```bash
# sdkgen still healthy
cd sdkgen && make build test          # npm package lives in ts/; make wraps it

# regenerate the affected target
cd <project>/.sdk
npm run add-target <lang> && npm run generate

# the target builds and tests
cd ../<lang> && <lang-test-command>
```

Re-run the TS and JS target tests to confirm you didn't regress the
reference implementation.

sdkgen's own suite runs the same check for every target, in three groups
of lanes in `ts/test/generatedcompile.test.ts`:

| Lanes | What they run | Where |
| --- | --- | --- |
| feature suites | the generated feature suite of ts, js, py, rb, php and perl | every run of those lanes |
| `fullset` suites | the cross-feature suites a target declares in `feature.fullset`, in an SDK with every feature on | `SDKGEN_WHOLE_SUITES=1` |
| whole suites | each target's own `make test`, in a full project: the root files, the per-entity test data under `.sdk/test/entity/` and the compiled corpus | `SDKGEN_WHOLE_SUITES=1` and a corpus |

The whole-suite lanes read the compiled corpus from the file
`SDKGEN_CORPUS` names, or from a `create-sdkgen` checkout beside this
repository, and skip without one. The nightly workflow sets both
variables. To run one target's whole suite locally:

```bash
cd ts && npm run build
SDKGEN_WHOLE_SUITES=1 SDKGEN_CORPUS=<create-sdkgen>/project/standard/.sdk/test/test.json \
  node --test --test-name-pattern='^go: make test passes' dist-test/generatedcompile.test.js
```

To run every lane of one target, one target at a time:

```bash
cd ts && npm run build
npm run lanes -- go
```

A lane whose toolchain is missing skips and names what it needs.

## Common failure signatures

| Symptom | Likely cause | Where to look |
| --- | --- | --- |
| Literal `ProjectName`/`GOMODULE` in output | the copy that wrote the file had no value for it | the `replace` map of the target's `Main_<lang>` copy |
| A README section empty or missing | the target has no component for it | the `optional-component-missing` warning names the file to write |
| A README section throws during generate | bug in an optional component (no longer swallowed) | the stack trace names the file |
| Entity method missing | component didn't emit it for that op | `cmp/<lang>/Entity*_<lang>` |
| Feature hook not firing | hook not `active` in the model, or not implemented | feature `.aontu` + the target's feature source (`tm/<lang>/**/feature/`) |
| Feature source missing from a generated SDK | feature not declared, or `active: false`, in the model | `model/feature/feature-index.aontu` + the feature `.aontu` |

## See also

- [Customize templates and propagate the change](./customize-and-propagate-templates.md)
- [Components vs templates](../explanation/components-and-templates.md)
