"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.ReadmeExplanation = void 0;
exports.explainFeatureClass = explainFeatureClass;
exports.explainState = explainState;
exports.explainDirect = explainDirect;
const jostraca_1 = require("jostraca");
const component_1 = require("../helpers/component");
const types_1 = require("../types");
const optional_1 = require("../helpers/optional");
const FeatureDocs_1 = require("./FeatureDocs");
const FeatureHook_1 = require("./FeatureHook");
const opShape_1 = require("../helpers/opShape");
const opExample_1 = require("../helpers/opExample");
const naming_1 = require("../helpers/naming");
const exampleCall_1 = require("../helpers/exampleCall");
const ReadmeAgentSetup_1 = require("./ReadmeAgentSetup");
const ReadmeGraphql_1 = require("./ReadmeGraphql");
const targetLanguage_1 = require("../helpers/targetLanguage");
// A target that supplies none writes neutral prose and no code.
const NEUTRAL = {
    featureKind: `Features are the extension mechanism. A feature implements hooks named
after the pipeline stages, and each hook receives the context.

`,
    direct: `The \`direct\` method gives full control over the HTTP request. Use it
for non-standard endpoints, bulk operations, or any path not modelled
as an entity. The \`prepare\` method is useful for debugging — it
shows exactly what \`direct\` would send.

`,
};
function explainFeatureClass(lang, point, spec, extra = '') {
    return `Features are the extension mechanism. A feature is a ${lang} class${extra}
with hook methods named after pipeline stages (e.g. \`${point}\`,
\`${spec}\`). Each method receives the context.

`;
}
function explainState(op, fence, code, make) {
    return `Entity instances are stateful. After a successful \`${op}\`, the entity
stores the returned data and match criteria internally.

\`\`\`${fence}
${code}
\`\`\`

Call \`${make}\` to create a fresh instance with the same configuration
but no stored state.

`;
}
function explainDirect(direct, prepare) {
    return `\`${direct}\` gives full control over the HTTP request. Use it for
non-standard endpoints, bulk operations, or any path not modelled as
an entity. \`${prepare}\` builds the request without sending it — useful
for debugging or custom transport.

`;
}
const ReadmeExplanation = (0, component_1.cmp)(function ReadmeExplanation(props) {
    const { target, ctx$ } = props;
    const { model } = ctx$;
    const language = (0, targetLanguage_1.targetLanguage)(ctx$, target);
    const lang = (0, targetLanguage_1.targetWording)(ctx$, target).explanation ?? NEUTRAL;
    // An entity with a real op, a read op where it has one. Where no entity
    // has an op, the entity-state section is left out.
    const entity = (0, types_1.getModelPath)(model, `main.${types_1.KIT}.entity`, { only_active: false, required: false });
    const { entity: ex, primaryOp } = (0, opShape_1.pickExampleEntity)(entity || {});
    const hasEntityExample = !!(ex && primaryOp && lang.entityState);
    let eName = 'Entity', eLower = 'entity', stateArg = '', matchIdF = null, idLit = '';
    let idF = null, matchHeld = null;
    if (hasEntityExample) {
        eName = (0, exampleCall_1.entityName)(ex);
        eLower = (0, naming_1.exampleVarName)(eName.toLowerCase(), language);
        idF = (0, opShape_1.entityIdField)(ex);
        const isMatchOp = 'load' === primaryOp || 'remove' === primaryOp;
        // Type-correct example id literal (numeric when the id param is integer-
        // typed), derived from the OP's param type so an id carried only in the
        // match compiles.
        idLit = (0, opExample_1.idLiteral)(ex, primaryOp, idF);
        // Language-correct call argument for the primary op: a match for
        // load/remove/list, a required-field body for create/update.
        if ('list' === primaryOp) {
            stateArg = (0, opExample_1.listMatchArg)(language, ex);
        }
        else if (isMatchOp) {
            stateArg = (0, opExample_1.matchArg)(language, ex, primaryOp, idF, idLit);
        }
        else {
            stateArg = (0, opExample_1.dataArg)(language, ex, primaryOp, idF);
        }
        // Only a match op that names a record by its id says what `.match()` returns.
        matchIdF = isMatchOp ? idF : null;
        matchHeld = null == matchIdF ? null : (0, opExample_1.heldMatch)(language, ex, primaryOp, idF, idLit);
    }
    (0, jostraca_1.Content)(`
## Advanced

> The sections above cover everyday use. The material below explains the
> SDK's internals — useful when extending it with custom features, but not
> needed for normal use.

### The operation pipeline

Every entity operation follows a ${(0, FeatureHook_1.pipelineLength)()}-stage pipeline. Each stage fires a
feature hook before executing:

\`\`\`
${FeatureHook_1.PIPELINE_STAGES.map((s) => s.hook).join(' → ')}
\`\`\`

${FeatureHook_1.PIPELINE_STAGES.map((s) => '- **' + s.hook + '**: ' + s.purpose).join('\n')}

If any stage errors, the pipeline short-circuits and the error surfaces
to the caller — see [Error handling](#error-handling) for how that looks
in this language.

`);
    (0, jostraca_1.Content)(`### Features and hooks

`);
    (0, jostraca_1.Content)('string' === typeof lang.featureKind ? lang.featureKind : lang.featureKind(model));
    // This section describes a TARGET's features.
    const features = (0, FeatureDocs_1.featureDocs)(model, target);
    if (0 < features.length) {
        (0, jostraca_1.Content)(`The SDK ships with built-in features:

`);
        for (const f of features) {
            (0, jostraca_1.Content)(`- **${f.Name}Feature**: ${f.title || f.Name}
`);
        }
        (0, jostraca_1.Content)((0, FeatureDocs_1.honoursActivationOrder)(model, target.name) ? `
Features are initialized in order. Hooks fire in the order features
were added, so later features can override earlier ones.

` : `
Features are initialized in a fixed catalog order, whatever order they
were added in.

`);
    }
    const ReadmeExplanation_sdk = (0, optional_1.optionalComponent)(ctx$, target, 'ReadmeExplanation');
    if (ReadmeExplanation_sdk) {
        ReadmeExplanation_sdk['ReadmeExplanation']({ target });
    }
    // Entity state — only when the SDK actually has an entity op to show.
    if (hasEntityExample && lang.entityState) {
        (0, jostraca_1.Content)(`### Entity state

`);
        (0, jostraca_1.Content)(lang.entityState({
            model, ent: ex, op: primaryOp, idF,
            eName, eLower, arg: stateArg, matchIdF, idLit, matchHeld,
        }));
    }
    const direct = (0, ReadmeAgentSetup_1.hasDirect)(model, target.name);
    if (direct && (0, ReadmeGraphql_1.graphqlApi)(model)) {
        (0, jostraca_1.Content)(`### Documents of your own vs entity access

The entity interface writes the document of each operation, sends its
variables, and reads the records from the answer. Use it for the operations
each entity declares.

\`${(0, targetLanguage_1.targetWording)(ctx$, target).graphql?.method ?? 'graphql'}\` sends any document. Use it for another selection of fields,
for several fields in one request, or for a field that no entity covers.

`);
        return;
    }
    (0, jostraca_1.Content)(`### ${direct ? 'Direct vs entity access' : 'Entity access'}

The entity interface handles URL construction, parameter placement,
and response parsing automatically. Use it for the operations each
entity declares.

`);
    (0, jostraca_1.Content)(direct ? (lang.direct ?? NEUTRAL.direct) : `This SDK has no \`direct\` or \`prepare\` method: every call is an
entity operation, so a route that no entity declares is out of its
reach.

`);
});
exports.ReadmeExplanation = ReadmeExplanation;
//# sourceMappingURL=ReadmeExplanation.js.map