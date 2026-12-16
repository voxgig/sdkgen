/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */

import { explainDirect, explainFeatureClass, explainState } from '../cmp/ReadmeExplanation'
import { entityName } from '../helpers/exampleCall'
import { optionPath } from '../helpers/optionkey'
import type { ExplanationWording } from '../helpers/wording'
import { exampleParts } from './keyed'
import { phpEntityAccessor } from './names'


function cap(s: string): string {
  return s.charAt(0).toUpperCase() + s.slice(1)
}


const TS_EXPLAIN = (fence: string): ExplanationWording => ({
  featureKind: (model: any) => {
    const extend = optionPath(model, 'extend')
    const fmap = optionPath(model, 'feature')
    return `Features are the extension mechanism. A feature is an object with a
\`name\`, an \`init\` method, and a method named after each pipeline stage
it hooks; each method receives the context. A feature${null == extend ? '' :
  ` passed in \`${extend}\``}
is installed, and its hooks fire, only while it is active:
${null == fmap ? 'its options decide' : `\`${fmap}.<name>.active\` decides`}, and where the options do not set it, the
feature's own \`active\` flag does.

`
  },
  entityState: ({ eName, eLower, op, arg, matchIdF, idLit }) => `Entity instances are stateful. After a successful \`${op}\`, the entity
stores the returned data and match criteria internally. Subsequent
calls on the same instance can rely on this state.

\`\`\`${fence}
const ${eLower} = client.${eName}()
await ${eLower}.${op}(${arg})

// ${eLower}.data() now returns the ${eLower} data from the last \`${op}\`
${matchIdF ? `// ${eLower}.match() returns { ${matchIdF}: ${idLit} }` : `// ${eLower}.match() returns the last match criteria`}
\`\`\`

Call \`make()\` to create a fresh instance with the same configuration
but no stored state.

`,
})


const LANGS: Record<string, ExplanationWording> = {
  py: {
    featureKind: `Features are the extension mechanism. A feature is a Python class
with hook methods named after pipeline stages (e.g. \`PrePoint\`,
\`PreSpec\`). Each method receives the context.

`,
    entityState: ({ eName, eLower, op, arg }) => `Entity instances are stateful. After a successful \`${op}\`, the entity
stores the returned data and match criteria internally.

\`\`\`python
${eLower} = client.${eName}()
${eLower}.${op}(${arg})

# ${eLower}.data_get() now returns the ${eLower} data from the last ${op}
# ${eLower}.match_get() returns the last match criteria
\`\`\`

Call \`make()\` to create a fresh instance with the same configuration
but no stored state.

`,
    direct: `\`direct()\` gives full control over the HTTP request. Use it for
non-standard endpoints, bulk operations, or any path not modelled as
an entity. \`prepare()\` builds the request without sending it — useful
for debugging or custom transport.

`,
  },

  php: {
    featureKind: `Features are the extension mechanism. A feature is a PHP class
with hook methods named after pipeline stages (e.g. \`PrePoint\`,
\`PreSpec\`). Each method receives the context.

`,
    entityState: ({ eName, eLower, op, arg }) => `Entity instances are stateful. After a successful \`${op}\`, the entity
stores the returned data and match criteria internally.

\`\`\`php
$${eLower} = $client->${phpEntityAccessor(eName)}();
$${eLower}->${op}(${arg});

// $${eLower}->data_get() now returns the ${eLower} data from the last ${op}
// $${eLower}->match_get() returns the last match criteria
\`\`\`

Call \`make()\` to create a fresh instance with the same configuration
but no stored state.

`,
    direct: `\`direct()\` gives full control over the HTTP request. Use it for
non-standard endpoints, bulk operations, or any path not modelled as
an entity. \`prepare()\` builds the request without sending it — useful
for debugging or custom transport.

`,
  },

  rb: {
    featureKind: `Features are the extension mechanism. A feature is a Ruby class
with hook methods named after pipeline stages (e.g. \`PrePoint\`,
\`PreSpec\`). Each method receives the context.

`,
    entityState: ({ eName, eLower, op, arg }) => `Entity instances are stateful. After a successful \`${op}\`, the entity
stores the returned data and match criteria internally.

\`\`\`ruby
${eLower} = client.${eName}
${eLower}.${op}(${arg})

# ${eLower}.data_get now returns the ${eLower} data from the last ${op}
# ${eLower}.match_get returns the last match criteria
\`\`\`

Call \`make\` to create a fresh instance with the same configuration
but no stored state.

`,
    direct: `\`direct\` gives full control over the HTTP request. Use it for
non-standard endpoints, bulk operations, or any path not modelled as
an entity. \`prepare\` builds the request without sending it — useful
for debugging or custom transport.

`,
  },

  lua: {
    featureKind: `Features are the extension mechanism. A feature is a Lua table
with hook methods named after pipeline stages (e.g. \`PrePoint\`,
\`PreSpec\`). Each method receives the context.

`,
    entityState: ({ eName, eLower, op, arg }) => `Entity instances are stateful. After a successful \`${op}\`, the entity
stores the returned data and match criteria internally.

\`\`\`lua
local ${eLower} = client:${eName}()
${eLower}:${op}(${arg})

-- ${eLower}:data_get() now returns the ${eLower} data from the last ${op}
-- ${eLower}:match_get() returns the last match criteria
\`\`\`

Call \`make()\` to create a fresh instance with the same configuration
but no stored state.

`,
    direct: `\`direct()\` gives full control over the HTTP request. Use it for
non-standard endpoints, bulk operations, or any path not modelled as
an entity. \`prepare()\` builds the request without sending it — useful
for debugging or custom transport.

`,
  },

  go: {
    featureKind: `Features are the extension mechanism. A feature implements the
\`Feature\` interface and provides hooks — functions keyed by pipeline
stage names.

`,
    entityState: ({ eName, eLower, op, arg }) => `Entity instances are stateful. After a successful \`${cap(op)}\`, the entity
stores the returned data and match criteria internally.

\`\`\`go
${eLower} := client.${eName}(nil)
${eLower}.${cap(op)}(${arg}, nil)

// ${eLower}.Data() now returns the ${eLower} data from the last ${op}
// ${eLower}.Match() returns the last match criteria
\`\`\`

Call \`Make()\` to create a fresh instance with the same configuration
but no stored state.

`,
    direct: `\`Direct()\` gives full control over the HTTP request. Use it for
non-standard endpoints, bulk operations, or any path not modelled as
an entity. \`Prepare()\` builds the request without sending it — useful
for debugging or custom transport.

`,
  },

  ts: TS_EXPLAIN('ts'),

  js: TS_EXPLAIN('js'),

  c: {
    featureKind: `Features are the extension mechanism. A feature is a struct whose first
member is a \`Feature\` holding its vtable. The vtable's \`hook\` function
receives each pipeline stage's name and the context.

`,
    entityState: (x) => {
      const { v, factory, arg } = exampleParts('c', x)
      return explainState(x.op, 'c', `Entity* ${v} = ${factory};
PNError* err = NULL;
${v}->vt->${x.op}(${v}, ${arg}, NULL, &err);

// ${v}->vt->data(${v}, NULL) now returns the ${v} data from the last ${x.op}
// ${v}->vt->matchv(${v}, NULL) returns the last match criteria`, 'vt->make')
    },
    direct: explainDirect('sdk_direct()', 'sdk_prepare()'),
  },

  cpp: {
    featureKind: `Features are the extension mechanism. A feature is a class derived from
\`Feature\` that overrides a method per pipeline stage (e.g. \`prePoint\`,
\`preSpec\`). Each method receives the context.

`,
    entityState: (x) => {
      const { v, factory, arg } = exampleParts('cpp', x)
      return explainState(x.op, 'cpp', `auto ${v} = ${factory};
${v}->${x.op}(${arg}, Value::undef());

// ${v}->data() now returns the ${v} data from the last ${x.op}
// ${v}->match() returns the last match criteria`, 'make()')
    },
    direct: explainDirect('direct()', 'prepare()'),
  },

  rust: {
    featureKind: `Features are the extension mechanism. A feature implements the \`Feature\`
trait, which has a method per pipeline stage (e.g. \`pre_point\`,
\`pre_spec\`). Each method receives the context.

`,
    entityState: (x) => {
      const { v, factory, arg } = exampleParts('rust', x)
      return explainState(x.op, 'rust', `let ${v} = ${factory};
let _ = ${v}.${x.op}(${arg}, Value::Noval);

// ${v}.data(None) now returns the ${v} data from the last ${x.op}
// ${v}.matchv(None) returns the last match criteria`, 'make()')
    },
    direct: explainDirect('direct()', 'prepare()'),
  },

  zig: {
    featureKind: `Features are the extension mechanism. A feature is a \`Feature\` whose
\`dispatch\` function receives each pipeline stage's name and the context.

`,
    entityState: (x) => {
      const { v, factory, arg } = exampleParts('zig', x)
      return explainState(x.op, 'zig', `const ${v} = ${factory};
switch (${v}.${x.op}(${arg}, h.vnull())) {
    .ok => {},
    .err => |e| std.debug.print("${x.op} failed: {s}\\n", .{e.msg}),
}

// ${v}.asEntity().data(null) now returns the ${v} data from the last ${x.op}
// ${v}.asEntity().matchv(null) returns the last match criteria`, 'asEntity().makeEnt()')
    },
    direct: explainDirect('direct()', 'prepare()'),
  },

  ocaml: {
    featureKind: `Features are the extension mechanism. A feature is a \`feature\` record
whose \`f_hook\` function receives each pipeline stage's name and the context.

`,
    entityState: (x) => {
      const { v, factory, arg } = exampleParts('ocaml', x)
      return explainState(x.op, 'ocaml', `let ${v} = ${factory} in
ignore (${v}.e_${x.op} ${arg} Noval)
(* ${v}.e_data_get () now returns the ${v} data from the last e_${x.op} *)
(* ${v}.e_match_get () returns the last match criteria *)`, 'e_make')
    },
    direct: explainDirect('Sdk_client.direct', 'Sdk_client.prepare'),
  },

  perl: {
    featureKind: explainFeatureClass('Perl', 'PrePoint', 'PreSpec'),
    entityState: (x) => {
      const { v, factory, arg } = exampleParts('perl', x)
      return explainState(x.op, 'perl', `my $${v} = ${factory};
$${v}->${x.op}(${arg});

# $${v}->data_get now returns the ${v} data from the last ${x.op}
# $${v}->match_get returns the last match criteria`, 'make')
    },
    direct: explainDirect('direct', 'prepare'),
  },

  java: {
    featureKind: explainFeatureClass('Java', 'prePoint', 'preSpec', ' extending `BaseFeature`'),
    entityState: (x) => {
      const { v, factory, arg } = exampleParts('java', x)
      return explainState(x.op, 'java', `SdkEntity ${v} = ${factory};
${v}.${x.op}(${arg}, null);

// ${v}.data() now returns the ${v} data from the last ${x.op}
// ${v}.match() returns the last match criteria`, 'make()')
    },
    direct: explainDirect('direct()', 'prepare()'),
  },

  kotlin: {
    featureKind: explainFeatureClass('Kotlin', 'prePoint', 'preSpec', ' extending `BaseFeature`'),
    entityState: (x) => {
      const { v, factory, arg } = exampleParts('kotlin', x)
      return explainState(x.op, 'kotlin', `val ${v} = ${factory}
${v}.${x.op}(${arg}, null)

// ${v}.data() now returns the ${v} data from the last ${x.op}
// ${v}.match() returns the last match criteria`, 'make()')
    },
    direct: explainDirect('direct()', 'prepare()'),
  },

  scala: {
    featureKind: explainFeatureClass('Scala', 'prePoint', 'preSpec', ' extending `BaseFeature`'),
    entityState: (x) => {
      const { v, factory, arg } = exampleParts('scala', x)
      return explainState(x.op, 'scala', `val ${v} = ${factory}
${v}.${x.op}(${arg}, null)

// ${v}.data() now returns the ${v} data from the last ${x.op}
// ${v}.matchArgs() returns the last match criteria`, 'make()')
    },
    direct: explainDirect('direct()', 'prepare()'),
  },

  csharp: {
    featureKind: explainFeatureClass('C#', 'PrePoint', 'PreSpec', ' extending `BaseFeature`'),
    entityState: (x) => {
      const { v, factory, arg } = exampleParts('csharp', x)
      return explainState(x.op, 'csharp', `var ${v} = ${factory};
${v}.${cap(x.op)}(${arg});

// ${v}.Data() now returns the ${v} data from the last ${cap(x.op)}
// ${v}.Match() returns the last match criteria`, 'Make()')
    },
    direct: explainDirect('Direct()', 'Prepare()'),
  },

  swift: {
    featureKind: explainFeatureClass('Swift', 'prePoint', 'preSpec', ' extending `BaseFeature`'),
    entityState: (x) => {
      const { v, factory, arg } = exampleParts('swift', x)
      return explainState(x.op, 'swift', `let ${v} = ${factory}
_ = try ${v}.${x.op}(${arg}, nil)

// ${v}.data() now returns the ${v} data from the last ${x.op}
// ${v}.matchv() returns the last match criteria`, 'make()')
    },
    direct: explainDirect('direct()', 'prepare()'),
  },

  elixir: {
    featureKind: `Features are the extension mechanism. A feature is a struct value node
carrying a closure for each hook it implements, keyed by pipeline stage
name (e.g. \`PrePoint\`). Each closure receives the context.

`,
    entityState: (x) => {
      const { v, factory, arg } = exampleParts('elixir', x)
      const mod = `${x.model.const.Name}.Entity.${entityName(x.ent)}`
      return explainState(x.op, 'elixir', `${v} = ${factory}
${mod}.${x.op}(${'' === arg ? v : v + ', ' + arg})

# ${mod}.data_get(${v}) now returns the ${v} data from the last ${x.op}
# ${mod}.match_get(${v}) returns the last match criteria`, 'make/1')
    },
    direct: explainDirect('direct/2', 'prepare/2'),
  },

  clojure: {
    featureKind: `Features are the extension mechanism. A feature is an atom wrapping a
map, with a function under the name of each pipeline stage it implements
(e.g. \`"PrePoint"\`). Each function receives the context.

`,
    entityState: (x) => {
      const { v, factory, arg } = exampleParts('clojure', x)
      const ns = 'e-' + x.ent.name
      return explainState(x.op, 'clojure', `(require '[sdk.api :as api]
         '[sdk.entity.${x.ent.name} :as ${ns}]
         '[voxgig.struct :as vs])

(def ${v} ${factory})
(${ns}/${x.op} ${v} ${arg} nil)

;; ((:data-get ${v})) now returns the ${v} data from the last ${x.op}
;; ((:match-get ${v})) returns the last match criteria`, `((:make ${v}))`)
    },
    direct: explainDirect('api/direct', 'api/prepare'),
  },
}


export {
  TS_EXPLAIN,
  LANGS,
}
