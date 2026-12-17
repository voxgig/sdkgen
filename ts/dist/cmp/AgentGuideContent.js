"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.langCmd = langCmd;
exports.langCommandsBlock = langCommandsBlock;
exports.featuresEnabled = featuresEnabled;
exports.isDirLayout = isDirLayout;
exports.featureTemplates = featureTemplates;
exports.writesFeatureGuides = writesFeatureGuides;
exports.featureHooks = featureHooks;
exports.activeTargets = activeTargets;
exports.activeFeatures = activeFeatures;
exports.activeEntities = activeEntities;
exports.projectName = projectName;
exports.workflowSection = workflowSection;
exports.regenerationStatement = regenerationStatement;
exports.copiesStatement = copiesStatement;
exports.featureSection = featureSection;
exports.customiseSection = customiseSection;
exports.aontuSection = aontuSection;
exports.claudePointer = claudePointer;
const facts_1 = require("../helpers/facts");
const featureSource_1 = require("../helpers/featureSource");
const copymerge_1 = require("../helpers/copymerge");
const targetLanguage_1 = require("../helpers/targetLanguage");
const surface_1 = require("../helpers/surface");
const text_1 = require("../helpers/text");
const FeatureDocs_1 = require("./FeatureDocs");
const jostraca_1 = require("jostraca");
const types_1 = require("../types");
// A target's build and test commands, or those of the Makefile every SDK
// target ships where its language names none.
function langCmd(name, model) {
    return (null == model ? undefined : (0, targetLanguage_1.languageFor)(model, name).commands) ?? { viaMake: true };
}
// A fenced shell block of the per-target build/test commands, run **in the
// target directory** (the per-language guide already lives there). Prefers the
// target's Makefile recipes (`make build` / `make test`), and `make test` alone
// where the language says its tests need no build first.
function langCommandsBlock(name, model) {
    const c = langCmd(name, model);
    const lines = [];
    if (c.install)
        lines.push(c.install);
    if (c.viaMake) {
        if (false !== c.buildFirst)
            lines.push('make build');
        lines.push('make test');
    }
    else {
        if (c.build)
            lines.push(c.build);
        if (c.test)
            lines.push(c.test);
    }
    if (0 === lines.length) {
        return `Build and test with \`${name}\`'s standard toolchain.\n`;
    }
    const node = model?.main?.[types_1.KIT]?.target?.[name];
    const place = null == node ? 'folder' : (0, facts_1.fact)(node, 'place');
    const dir = 'folder' === place ? name + '/' : 'root' === place ? 'the project root' : "this package's root";
    return '```bash\n# in this target directory (' + dir + '):\n' + lines.join('\n') + '\n```\n';
}
function featuresEnabled(target) {
    return (0, facts_1.fact)(target, 'phase').feature;
}
// A target lays each feature out as a directory `src/feature/<name>/`, which
// also holds its guide, unless its model says `srcfeature: false`.
function isDirLayout(target) {
    return target?.srcfeature !== false;
}
// Each feature's runtime template as discovery finds it in the target's tree,
// skipping the empty `src/feature/<name>/` a flat-layout target also keeps.
// Where a feature is a file with a folder beside it, the file is its entry.
function featureTemplates(fs, target, features) {
    const dirLayout = isDirLayout(target);
    const out = {};
    const found = (0, featureSource_1.findFeatureSources)(fs, 'tm/' + target.name, features.map((f) => String(f.name).toLowerCase()));
    for (const s of found) {
        if (!dirLayout && s.path.startsWith('src/feature/'))
            continue;
        if (null == out[s.name] || (!s.folder && out[s.name].endsWith('/'))) {
            out[s.name] = s.path + (s.folder ? '/' : '');
        }
    }
    return out;
}
function writesFeatureGuides(model, target) {
    return featuresEnabled(target) && isDirLayout(target) &&
        0 < activeFeatures(model, target).length;
}
function featureHooks(feature) {
    return (0, jostraca_1.each)(feature.hook || {})
        .filter((h) => h && h.active)
        .map((h) => h.name || h.key$)
        .filter(Boolean);
}
function activeTargets(model) {
    const kit = model.main[types_1.KIT];
    return (0, facts_1.fact)(kit, 'active').map((name) => kit.target[name]);
}
// The feature models of the features featureDocs documents.
function activeFeatures(model, target) {
    const feature = (0, types_1.getModelPath)(model, `main.${types_1.KIT}.feature`, { required: false });
    return null == feature ? [] : (0, FeatureDocs_1.featureDocs)(model, target).map((f) => feature[f.name]);
}
function activeEntities(model) {
    const entity = (0, types_1.getModelPath)(model, `main.${types_1.KIT}.entity`) || {};
    return (0, jostraca_1.each)(entity).filter((e) => e && e.active !== false);
}
function projectName(model) {
    return model.Name || model.const?.Name || model.name || 'SDK';
}
// What a run does to the files it generates, stated once for every guide.
function regenerationStatement() {
    return `Each \`npm run generate\` rewrites every file it generates, so an edit
made to generated output is lost, and deletes the files it generated before
and no longer emits. A target or a phase switched off is left as it was.`;
}
function copiesStatement(model) {
    return copymerge_1.MERGE === (0, copymerge_1.copyMode)(model?.main?.[types_1.KIT]?.copies) ?
        `\`target add\` and \`feature add\` copy templates and components into
\`.sdk/\`, and merge toolchain updates into the copies this project has
edited.` :
        `\`target add\` and \`feature add\` overwrite the templates and components
in \`.sdk/\` (\`main: kit: copies: 'overwrite'\`): set \`copies\` to
\`'merge'\` before customising them, so that an add merges toolchain updates
into the edited copies.`;
}
function workflowSection(model) {
    const dirs = activeTargets(model).filter((t) => 'folder' === (0, facts_1.fact)(t, 'place'))
        .map((t) => '\`' + t.name + '/\`');
    const output = 0 === dirs.length ? 'The generated output is **build output** — never edit it by' :
        1 === dirs.length ? 'The generated\ndirectory (' + dirs[0] + ') is **build output** — never edit it by' :
            'The generated language\ndirectories (' + dirs.slice(0, 2).join(', ') + (2 < dirs.length ? ', …' : '') +
                ') are **build output** — never edit them by';
    const named = (0, surface_1.documentOrder)(model, activeTargets(model)).slice(0, 3).map((t) => t.name);
    const such = 0 === named.length ? '' : ` (e.g. ${named.join(', ')})`;
    return `## Generating and updating the SDK

All generation is driven from the \`.sdk/\` directory. ${output}
hand; fix the model, a template, or a component and regenerate.

\`\`\`bash
cd .sdk
npm run add-target <lang>     # scaffold a language target${such}
npm run add-feature <name>    # scaffold a feature (e.g. log, test)
npm run build                 # compile .sdk/src/cmp -> .sdk/dist
npm run generate              # emit/refresh the SDK into ../<lang>
\`\`\`

${regenerationStatement()}
${copiesStatement(model)}

Note: the \`voxgig-sdkgen\` CLI only *scaffolds* (\`target add\` /
\`feature add\`). Generation itself runs via \`npm run generate\` (backed by
\`@voxgig/model\`) — there is no \`generate\` CLI subcommand.

### Two silent failure modes

Generation has two ways of going wrong that **nothing reports**. Neither
breaks a build or a test, so the only symptom is a tree that disagrees with
the model — which is easy to commit past.

**\`voxgig-model --no-config\` writes a REDUCED model.** The
\`.model-config\` build is what registers the generator actions, and an SDK
project loads \`apidef\` and \`sdkgen\` through exactly that mechanism:

\`\`\`
sys: model: action: { apidef: load: 'build/apidef.js', sdkgen: load: 'build/sdkgen.js' }
sys: model: order: action: 'apidef,sdkgen'
\`\`\`

\`--no-config\` skips it, so those actions never run — and the model build
still *writes* the model file, now missing whatever they contribute (the
name case variants, and whole subtrees). A reduced model is a valid model,
so nothing downstream complains. To inspect the model layer **without side
effects**, use \`npm run dry-generate\` (\`-y\`, writes nothing). Never
\`--no-config\` in anything whose output might be committed.

**Dropping a target deletes nothing.** A run deletes only what it no longer
emits from the targets and phases that ran, so a target dropped from the
model, or a phase switched off, leaves its files in the tree, and \`git
status\` is silent because they are committed and unchanged. Delete them by
hand.
`;
}
function featureSection() {
    return `## Adding a feature

A **feature** is a pipeline extension: an object of hooks that fire at named
stages of every entity operation (each target's guide documents its
features).

\`\`\`bash
cd .sdk
npm run add-feature <name>    # e.g. log  (comma-separated for several)
npm run build && npm run generate
\`\`\`

To author a **new** feature, when editing a template cannot make the change:

1. Define its model at \`.sdk/model/feature/<name>.aontu\` — \`name: key()\`,
   \`title\`, \`version\`, \`active\`, \`config.options.active\`, a \`hook\`
   map (\`<Stage>: active: true\`), and per-language \`deps\`.
2. Provide the per-language runtime under that target's feature template dir
   (\`.sdk/tm/<lang>/src/feature/<name>/\` for ts/js, \`.sdk/tm/<lang>/feature/\`
   otherwise) — the \`FEATURE_Name\` / \`FEATURE_VERSION\` placeholders are
   substituted when \`generate\` copies it.
3. \`npm run add-feature <name> && npm run build && npm run generate\`. No
   package provides the name, so the add registers the feature in
   \`feature-index.aontu\` and copies nothing: the files in \`.sdk\` are its
   source.

A target of the project's own is written the same way:
\`.sdk/model/target/<name>.aontu\`, \`.sdk/src/cmp/<name>/\` and
\`.sdk/tm/<name>/\`, then \`npm run add-target <name>\`. Never put a package
folder such as \`ext/\` inside the project: sdkgen refuses it.
`;
}
// The placeholders the templates of the project's targets take, each with
// what it stands for.
function targetPlaceholders(model) {
    const found = {};
    for (const target of activeTargets(model)) {
        Object.assign(found, (0, targetLanguage_1.languageFor)(model, target.name).placeholders);
    }
    return Object.keys(found).sort().map((token) => `\`${token}\` (${found[token]}), `).join('');
}
function customiseSection(model) {
    return `## Customising: model, templates, components

Each language target is generated from **two layers**:

| Layer | Path | Nature |
| --- | --- | --- |
| **Templates** | \`.sdk/tm/<lang>/\` | Plain target-language source, copied verbatim with placeholder substitution. Edit when the file is the **same for every API** (transport, base classes, runtime, utilities). |
| **Components** | \`.sdk/src/cmp/<lang>/\` | TypeScript that **generates** source by walking the model. Edit when the file's shape **depends on the API** (entity classes, the constructor, README, tests). |

> Decision rule: *same for every API → template; depends on the API →
> component.*

Placeholders substituted on copy: \`ProjectName\` (Pascal-case SDK name),
${targetPlaceholders(model)}\`FEATURE_Name\` / \`FEATURE_VERSION\`, and the
\`$$path$$\` interpolation of a model value (such as the name) in \`.aontu\`.

Propagate a change: edit the template/component → \`npm run build\` (only
needed if you touched a component) → \`npm run generate\`. Target shape and
deps live in \`.sdk/model/target/<lang>.aontu\`; features in
\`.sdk/model/feature/<name>.aontu\`.
`;
}
function aontuSection(model) {
    return `## The model language (aontu, \`.aontu\` files)

The model is one structured object assembled by **aontu** (a unification
engine) from three sources: the API model (entities/operations, from the
${(0, text_1.definitionName)((0, facts_1.fact)(model.main[types_1.KIT], 'definitionKind'))} via \`@voxgig/apidef\`), the base schema, and the target/feature
definitions in \`.sdk/model/\`. An \`.aontu\` file is a relaxed JSON (jsonic
syntax) with unification semantics:

| Syntax | Meaning |
| --- | --- |
| \`a: b: c: 1\` | Nested-object shorthand for \`a:{b:{c:1}}\`. |
| \`&: { ... }\` | Schema applied to **every** child of a map (one rule, many entries). |
| \`*default \\| type\` | A default value unified against a type (e.g. \`*true \\| boolean\`). |
| \`name: key()\` | Bind a field to its map key (so \`feature: log: {}\` gets \`name: 'log'\`). |
| \`$$path$$\` | Interpolate a model value into a string — e.g. the SDK \`name\`. |
| \`@"./file.aontu"\` | Include another fragment (how the index files work). The \`./\` is required on a local path. |
| \`x: .y\` | Reference another path's value (e.g. \`b: .a\` gives \`b\` the value of its sibling \`a\`). |

For example, the schema for every feature entry:

\`\`\`aontu
main: kit: feature: &: {
  name: key()
  active: *false | boolean
  title: string
  version: *'0.0.1' | string
  hook: &: { active: *false | boolean, await: *false | boolean }
}
\`\`\`

Caveat: literal disjunctions (\`'prod' | 'peer' | 'dev'\`) are fragile in
aontu, so the model uses \`*'prod' | string\` and enforces the enum in code —
do not "fix" these into literal disjunctions.
`;
}
function claudePointer(title) {
    return `# ${title}

This project uses **AGENTS.md** as the operating guide for coding agents.

See [AGENTS.md](./AGENTS.md).
`;
}
//# sourceMappingURL=AgentGuideContent.js.map