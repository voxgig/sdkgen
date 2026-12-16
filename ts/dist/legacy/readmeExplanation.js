"use strict";
/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */
Object.defineProperty(exports, "__esModule", { value: true });
exports.LANGS = exports.TS_EXPLAIN = void 0;
const ReadmeExplanation_1 = require("../cmp/ReadmeExplanation");
const exampleCall_1 = require("../helpers/exampleCall");
const optionkey_1 = require("../helpers/optionkey");
const keyed_1 = require("./keyed");
const names_1 = require("./names");
function cap(s) {
    return s.charAt(0).toUpperCase() + s.slice(1);
}
const TS_EXPLAIN = (fence) => ({
    featureKind: (model) => {
        const extend = (0, optionkey_1.optionPath)(model, 'extend');
        const fmap = (0, optionkey_1.optionPath)(model, 'feature');
        return `Features are the extension mechanism. A feature is an object with a
\`name\`, an \`init\` method, and a method named after each pipeline stage
it hooks; each method receives the context. A feature${null == extend ? '' :
            ` passed in \`${extend}\``}
is installed, and its hooks fire, only while it is active:
${null == fmap ? 'its options decide' : `\`${fmap}.<name>.active\` decides`}, and where the options do not set it, the
feature's own \`active\` flag does.

`;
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
});
exports.TS_EXPLAIN = TS_EXPLAIN;
const LANGS = {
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
$${eLower} = $client->${(0, names_1.phpEntityAccessor)(eName)}();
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
            const { v, factory, arg } = (0, keyed_1.exampleParts)('c', x);
            return (0, ReadmeExplanation_1.explainState)(x.op, 'c', `Entity* ${v} = ${factory};
PNError* err = NULL;
${v}->vt->${x.op}(${v}, ${arg}, NULL, &err);

// ${v}->vt->data(${v}, NULL) now returns the ${v} data from the last ${x.op}
// ${v}->vt->matchv(${v}, NULL) returns the last match criteria`, 'vt->make');
        },
        direct: (0, ReadmeExplanation_1.explainDirect)('sdk_direct()', 'sdk_prepare()'),
    },
    cpp: {
        featureKind: `Features are the extension mechanism. A feature is a class derived from
\`Feature\` that overrides a method per pipeline stage (e.g. \`prePoint\`,
\`preSpec\`). Each method receives the context.

`,
        entityState: (x) => {
            const { v, factory, arg } = (0, keyed_1.exampleParts)('cpp', x);
            return (0, ReadmeExplanation_1.explainState)(x.op, 'cpp', `auto ${v} = ${factory};
${v}->${x.op}(${arg}, Value::undef());

// ${v}->data() now returns the ${v} data from the last ${x.op}
// ${v}->match() returns the last match criteria`, 'make()');
        },
        direct: (0, ReadmeExplanation_1.explainDirect)('direct()', 'prepare()'),
    },
    rust: {
        featureKind: `Features are the extension mechanism. A feature implements the \`Feature\`
trait, which has a method per pipeline stage (e.g. \`pre_point\`,
\`pre_spec\`). Each method receives the context.

`,
        entityState: (x) => {
            const { v, factory, arg } = (0, keyed_1.exampleParts)('rust', x);
            return (0, ReadmeExplanation_1.explainState)(x.op, 'rust', `let ${v} = ${factory};
let _ = ${v}.${x.op}(${arg}, Value::Noval);

// ${v}.data(None) now returns the ${v} data from the last ${x.op}
// ${v}.matchv(None) returns the last match criteria`, 'make()');
        },
        direct: (0, ReadmeExplanation_1.explainDirect)('direct()', 'prepare()'),
    },
    zig: {
        featureKind: `Features are the extension mechanism. A feature is a \`Feature\` whose
\`dispatch\` function receives each pipeline stage's name and the context.

`,
        entityState: (x) => {
            const { v, factory, arg } = (0, keyed_1.exampleParts)('zig', x);
            return (0, ReadmeExplanation_1.explainState)(x.op, 'zig', `const ${v} = ${factory};
switch (${v}.${x.op}(${arg}, h.vnull())) {
    .ok => {},
    .err => |e| std.debug.print("${x.op} failed: {s}\\n", .{e.msg}),
}

// ${v}.asEntity().data(null) now returns the ${v} data from the last ${x.op}
// ${v}.asEntity().matchv(null) returns the last match criteria`, 'asEntity().makeEnt()');
        },
        direct: (0, ReadmeExplanation_1.explainDirect)('direct()', 'prepare()'),
    },
    ocaml: {
        featureKind: `Features are the extension mechanism. A feature is a \`feature\` record
whose \`f_hook\` function receives each pipeline stage's name and the context.

`,
        entityState: (x) => {
            const { v, factory, arg } = (0, keyed_1.exampleParts)('ocaml', x);
            return (0, ReadmeExplanation_1.explainState)(x.op, 'ocaml', `let ${v} = ${factory} in
ignore (${v}.e_${x.op} ${arg} Noval)
(* ${v}.e_data_get () now returns the ${v} data from the last e_${x.op} *)
(* ${v}.e_match_get () returns the last match criteria *)`, 'e_make');
        },
        direct: (0, ReadmeExplanation_1.explainDirect)('Sdk_client.direct', 'Sdk_client.prepare'),
    },
    perl: {
        featureKind: (0, ReadmeExplanation_1.explainFeatureClass)('Perl', 'PrePoint', 'PreSpec'),
        entityState: (x) => {
            const { v, factory, arg } = (0, keyed_1.exampleParts)('perl', x);
            return (0, ReadmeExplanation_1.explainState)(x.op, 'perl', `my $${v} = ${factory};
$${v}->${x.op}(${arg});

# $${v}->data_get now returns the ${v} data from the last ${x.op}
# $${v}->match_get returns the last match criteria`, 'make');
        },
        direct: (0, ReadmeExplanation_1.explainDirect)('direct', 'prepare'),
    },
    java: {
        featureKind: (0, ReadmeExplanation_1.explainFeatureClass)('Java', 'prePoint', 'preSpec', ' extending `BaseFeature`'),
        entityState: (x) => {
            const { v, factory, arg } = (0, keyed_1.exampleParts)('java', x);
            return (0, ReadmeExplanation_1.explainState)(x.op, 'java', `SdkEntity ${v} = ${factory};
${v}.${x.op}(${arg}, null);

// ${v}.data() now returns the ${v} data from the last ${x.op}
// ${v}.match() returns the last match criteria`, 'make()');
        },
        direct: (0, ReadmeExplanation_1.explainDirect)('direct()', 'prepare()'),
    },
    kotlin: {
        featureKind: (0, ReadmeExplanation_1.explainFeatureClass)('Kotlin', 'prePoint', 'preSpec', ' extending `BaseFeature`'),
        entityState: (x) => {
            const { v, factory, arg } = (0, keyed_1.exampleParts)('kotlin', x);
            return (0, ReadmeExplanation_1.explainState)(x.op, 'kotlin', `val ${v} = ${factory}
${v}.${x.op}(${arg}, null)

// ${v}.data() now returns the ${v} data from the last ${x.op}
// ${v}.match() returns the last match criteria`, 'make()');
        },
        direct: (0, ReadmeExplanation_1.explainDirect)('direct()', 'prepare()'),
    },
    scala: {
        featureKind: (0, ReadmeExplanation_1.explainFeatureClass)('Scala', 'prePoint', 'preSpec', ' extending `BaseFeature`'),
        entityState: (x) => {
            const { v, factory, arg } = (0, keyed_1.exampleParts)('scala', x);
            return (0, ReadmeExplanation_1.explainState)(x.op, 'scala', `val ${v} = ${factory}
${v}.${x.op}(${arg}, null)

// ${v}.data() now returns the ${v} data from the last ${x.op}
// ${v}.matchArgs() returns the last match criteria`, 'make()');
        },
        direct: (0, ReadmeExplanation_1.explainDirect)('direct()', 'prepare()'),
    },
    csharp: {
        featureKind: (0, ReadmeExplanation_1.explainFeatureClass)('C#', 'PrePoint', 'PreSpec', ' extending `BaseFeature`'),
        entityState: (x) => {
            const { v, factory, arg } = (0, keyed_1.exampleParts)('csharp', x);
            return (0, ReadmeExplanation_1.explainState)(x.op, 'csharp', `var ${v} = ${factory};
${v}.${cap(x.op)}(${arg});

// ${v}.Data() now returns the ${v} data from the last ${cap(x.op)}
// ${v}.Match() returns the last match criteria`, 'Make()');
        },
        direct: (0, ReadmeExplanation_1.explainDirect)('Direct()', 'Prepare()'),
    },
    swift: {
        featureKind: (0, ReadmeExplanation_1.explainFeatureClass)('Swift', 'prePoint', 'preSpec', ' extending `BaseFeature`'),
        entityState: (x) => {
            const { v, factory, arg } = (0, keyed_1.exampleParts)('swift', x);
            return (0, ReadmeExplanation_1.explainState)(x.op, 'swift', `let ${v} = ${factory}
_ = try ${v}.${x.op}(${arg}, nil)

// ${v}.data() now returns the ${v} data from the last ${x.op}
// ${v}.matchv() returns the last match criteria`, 'make()');
        },
        direct: (0, ReadmeExplanation_1.explainDirect)('direct()', 'prepare()'),
    },
    elixir: {
        featureKind: `Features are the extension mechanism. A feature is a struct value node
carrying a closure for each hook it implements, keyed by pipeline stage
name (e.g. \`PrePoint\`). Each closure receives the context.

`,
        entityState: (x) => {
            const { v, factory, arg } = (0, keyed_1.exampleParts)('elixir', x);
            const mod = `${x.model.const.Name}.Entity.${(0, exampleCall_1.entityName)(x.ent)}`;
            return (0, ReadmeExplanation_1.explainState)(x.op, 'elixir', `${v} = ${factory}
${mod}.${x.op}(${'' === arg ? v : v + ', ' + arg})

# ${mod}.data_get(${v}) now returns the ${v} data from the last ${x.op}
# ${mod}.match_get(${v}) returns the last match criteria`, 'make/1');
        },
        direct: (0, ReadmeExplanation_1.explainDirect)('direct/2', 'prepare/2'),
    },
    clojure: {
        featureKind: `Features are the extension mechanism. A feature is an atom wrapping a
map, with a function under the name of each pipeline stage it implements
(e.g. \`"PrePoint"\`). Each function receives the context.

`,
        entityState: (x) => {
            const { v, factory, arg } = (0, keyed_1.exampleParts)('clojure', x);
            const ns = 'e-' + x.ent.name;
            return (0, ReadmeExplanation_1.explainState)(x.op, 'clojure', `(require '[sdk.api :as api]
         '[sdk.entity.${x.ent.name} :as ${ns}]
         '[voxgig.struct :as vs])

(def ${v} ${factory})
(${ns}/${x.op} ${v} ${arg} nil)

;; ((:data-get ${v})) now returns the ${v} data from the last ${x.op}
;; ((:match-get ${v})) returns the last match criteria`, `((:make ${v}))`);
        },
        direct: (0, ReadmeExplanation_1.explainDirect)('api/direct', 'api/prepare'),
    },
};
exports.LANGS = LANGS;
//# sourceMappingURL=readmeExplanation.js.map