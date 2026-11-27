"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.ReadmeFeatureFiles = exports.ReadmeEntityFiles = exports.ReadmeRefFiles = void 0;
exports.fileMethods = fileMethods;
const jostraca_1 = require("jostraca");
const component_1 = require("../helpers/component");
const types_1 = require("../types");
const codec_1 = require("../helpers/codec");
const opShape_1 = require("../helpers/opShape");
const FeatureDocs_1 = require("./FeatureDocs");
const CORE_METHODS = ['bytes', 'put'];
const PLUGIN_METHODS = {
    stream: ['stream', 'open', 'pipe'],
    fs: ['save', 'saveInto'],
};
// The handle methods a target's SDK carries: the two of core, then what the
// binary feature and the plugins the project turned on add.
function fileMethods(model, target) {
    const feature = (0, FeatureDocs_1.featureDocs)(model, target).some((f) => 'binary' === f.name);
    const plugins = !feature ? [] : Object.keys((0, types_1.getModelPath)(model, `main.${types_1.KIT}.feature.binary.plugin`, { required: false }) || {}).sort();
    const methods = [...CORE_METHODS];
    if (feature) {
        methods.push('info');
        for (const plugin of plugins) {
            methods.push(...(PLUGIN_METHODS[plugin] || []));
        }
    }
    return { feature, plugins, methods };
}
// Names already in code spans, listed as prose.
function codeListOf(names) {
    return names.length < 2 ? names.join('') :
        names.slice(0, -1).join(', ') + ' and ' + names[names.length - 1];
}
function slotName(name) {
    return '' === name ? '(unnamed)' : '`' + name + '`';
}
function slotMediaCell(media) {
    if (null != media.read && null != media.write && media.read !== media.write) {
        return '`' + media.read + '` (read), `' + media.write + '` (write)';
    }
    const one = media.read ?? media.write;
    return null == one ? '' : '`' + one + '`';
}
// What the handle does while the binary feature is inactive, or, in an SDK
// without it, all it does.
function coreSentence(lang, feature) {
    const m = lang.methods;
    return feature ?
        'While the `binary` feature is inactive, ' + m.bytes.name + ' reads the whole content ' +
            'and refuses a range, ' + m.put.name + ' sends its source without conditions, ' +
            m.info.name + ' answers nothing, and every other method fails with ' +
            '`binary_feature_inactive`.' :
        m.bytes.name + ' reads the whole content into memory, within the client\'s `maxBuffer` ' +
            'option, and ' + m.put.name + ' sends content held in memory.';
}
// A section of an entity's REFERENCE entry: its slots, the handle's methods,
// and a read and a write. Called from inside a target's own reference.
const ReadmeRefFiles = (0, component_1.cmp)(function ReadmeRefFiles(props) {
    const { target, entity, ctx$ } = props;
    const lang = props.lang;
    const slots = (0, opShape_1.entitySlots)(entity);
    if (0 === slots.length || !(0, codec_1.atTier)(target, 'encoded')) {
        return;
    }
    const { feature, plugins, methods } = fileMethods(ctx$.model, target);
    const rows = slots.map((slot) => ({ slot, media: (0, opShape_1.slotMedia)(entity, slot) }));
    const bounded = rows.some((r) => null != r.media.max);
    (0, jostraca_1.Content)(`### Files

This entity keeps file content in ${1 === slots.length ? 'a binary slot' : 'binary slots'} beside its record. A slot's
bytes never enter ${lang.data}: they move through the slot's handle,
\`${lang.handle(slots[0].name)}\`, and each call of the handle is one run
of the entity's own operation on the slot's endpoint, so every pipeline
hook and every active feature applies to it.

| Slot | Read by | Written by | Media type |${bounded ? ' Size bound (bytes) |' : ''}
| --- | --- | --- | --- |${bounded ? ' --- |' : ''}
`);
    for (const r of rows) {
        (0, jostraca_1.Content)(`| ${slotName(r.slot.name)} | ${null == r.slot.read ? '' : '`' + r.slot.read + '`'} | ${null == r.slot.write ? '' : '`' + r.slot.write + '`'} | ${slotMediaCell(r.media)} |${bounded ? ' ' + (r.media.max ?? '') + ' |' : ''}
`);
    }
    (0, jostraca_1.Content)(`
#### Handle methods

| Method | Resolves to | Description |
| --- | --- | --- |
`);
    for (const key of methods) {
        const m = lang.methods[key];
        (0, jostraca_1.Content)(`| \`${m.sig}\` | \`${m.returns.replace(/\|/g, '\\|')}\` | ${m.desc} |
`);
    }
    (0, jostraca_1.Content)(`
${coreSentence(lang, feature)}${feature && 0 < plugins.length ? ' This SDK carries the ' +
        (0, FeatureDocs_1.codeList)(plugins) + ' plugin' + (1 === plugins.length ? '' : 's') + ' of the feature.' : ''}${null == lang.control ? '' : '\n' + lang.control}
A slot the entity does not have fails with \`binary_slot_unknown\`, and a
read or a write the slot does not offer with \`binary_slot_direction\`.

`);
    if (null != lang.read && slots.some((s) => null != s.read)) {
        (0, jostraca_1.Content)(`Read a slot:

\`\`\`${lang.fence}
${lang.read}
\`\`\`

`);
    }
    if (null != lang.write && slots.some((s) => null != s.write)) {
        (0, jostraca_1.Content)(`Write a slot:

\`\`\`${lang.fence}
${lang.write}
\`\`\`

`);
    }
});
exports.ReadmeRefFiles = ReadmeRefFiles;
// The README's look at one entity's files: what its slots are, and one call.
const ReadmeEntityFiles = (0, component_1.cmp)(function ReadmeEntityFiles(props) {
    const { target, entity } = props;
    const lang = props.lang;
    const slots = (0, opShape_1.entitySlots)(entity);
    if (0 === slots.length || !(0, codec_1.atTier)(target, 'encoded')) {
        return;
    }
    const named = slots.filter((s) => '' !== s.name).map((s) => slotName(s.name));
    const unnamed = slots.some((s) => '' === s.name);
    const where = 0 === named.length ? 'its unnamed binary slot' :
        'its binary slot' + (1 === named.length && !unnamed ? ' ' + named[0] :
            's ' + (unnamed ? named.join(', ') + ' and its unnamed one' : codeListOf(named)));
    const reads = null != lang.read && slots.some((s) => null != s.read);
    const example = reads ? lang.read : lang.write;
    (0, jostraca_1.Content)(`#### Files

\`${entity.Name}\` keeps file content beside its record, in ${where}.
The bytes never enter ${lang.data}; the slot's handle,
\`${lang.handle(slots[0].name)}\`, reads and writes them.
`);
    if (null != example) {
        (0, jostraca_1.Content)(`
${reads ? 'Read' : 'Write'} the slot:

\`\`\`${lang.fence}
${example}
\`\`\`
`);
    }
    (0, jostraca_1.Content)(`
[REFERENCE.md](REFERENCE.md) lists every method of the handle.

`);
});
exports.ReadmeEntityFiles = ReadmeEntityFiles;
// One line in the features section: which entities the binary feature serves.
const ReadmeFeatureFiles = (0, component_1.cmp)(function ReadmeFeatureFiles(props) {
    const { ctx$ } = props;
    const entities = (0, types_1.getModelPath)(ctx$.model, `main.${types_1.KIT}.entity`, { required: false }) || {};
    const holders = Object.keys(entities).sort()
        .map((key) => entities[key])
        .filter((e) => null != e && false !== e.active && 0 < (0, opShape_1.entitySlots)(e).length)
        .map((e) => e.Name || (0, jostraca_1.camelify)(e.name));
    if (0 === holders.length) {
        return;
    }
    (0, jostraca_1.Content)(`In this SDK, ${(0, FeatureDocs_1.codeList)(holders)} ${1 === holders.length ? 'keeps' : 'keep'} file content in
binary slots, which this feature moves with ranges, conditional requests,
progress, cancellation and verified downloads.

`);
});
exports.ReadmeFeatureFiles = ReadmeFeatureFiles;
//# sourceMappingURL=ReadmeFiles.js.map