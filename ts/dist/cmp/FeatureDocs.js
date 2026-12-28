"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.activationNote = activationNote;
exports.featureDocs = featureDocs;
exports.codeList = codeList;
exports.dottedNote = dottedNote;
exports.outsideNote = outsideNote;
exports.requiredNote = requiredNote;
exports.honoursActivationOrder = honoursActivationOrder;
const applicability_1 = require("../helpers/applicability");
const facts_1 = require("../helpers/facts");
const option_1 = require("../helpers/option");
const targetLanguage_1 = require("../helpers/targetLanguage");
const jostraca_1 = require("jostraca");
const types_1 = require("../types");
function isWrapping(feat) {
    return 'wrap' === feat.transport;
}
function featureDocs(model, target) {
    const feature = (0, types_1.getModelPath)(model, `main.${types_1.KIT}.feature`);
    const asked = (0, facts_1.fact)(model.main[types_1.KIT], 'required');
    return (0, jostraca_1.each)(feature)
        .filter((f) => false !== f.active && 'base' !== f.name)
        .filter((f) => null == target || (0, applicability_1.featureApplies)(f, target))
        .map((f) => {
        const own = (0, option_1.featureOptions)(f, Object.values((0, facts_1.fact)(model.main[types_1.KIT], 'option')), target?.name).sort(([a], [b]) => a < b ? -1 : a > b ? 1 : 0);
        const texts = 0 === own.length ? {} : (0, facts_1.fact)(f, 'option');
        const options = own.filter(([name]) => null != texts[name].value)
            .map(([name]) => ({ name, code: texts[name].value.codecell }));
        const extras = own.filter(([name]) => null == texts[name].value)
            .map(([name]) => ({ name, type: texts[name].type.cell }));
        const outside = own.filter(([name, rec]) => name === rec.path).map(([name]) => name);
        const required = own.filter(([, rec]) => asked.includes(rec.name)).map(([name]) => name);
        return {
            name: f.name,
            Name: f.Name || (0, jostraca_1.camelify)(f.name),
            version: String(f.version ?? ''),
            title: (0, facts_1.fact)(f, 'title').inline,
            titleCell: (0, facts_1.fact)(f, 'title').cell,
            transport: f.transport || 'none',
            wraps: isWrapping(f),
            signs: 'sign' === f.transport,
            on: true === (0, facts_1.fact)(f, 'on'),
            at: own.find(([, rec]) => 'active' === rec.key)?.[1].path ?? `feature.${f.name}.active`,
            hooks: Object.keys(f.hook || {}).filter((h) => true === f.hook[h]?.active).sort(),
            options,
            extras,
            outside,
            required,
        };
    })
        .sort((a, b) => a.name.localeCompare(b.name));
}
// `a`, `a` and `b`, `a`, `b` and `c`.
function codeList(names) {
    const code = names.map((n) => '`' + n + '`');
    return code.length < 2 ? code.join('') :
        code.slice(0, -1).join(', ') + ' and ' + code[code.length - 1];
}
// What a dotted name in the feature tables means, by one they hold; '' where
// they hold none.
function dottedNote(features) {
    const name = features.flatMap((f) => [...f.options, ...f.extras])
        .map((o) => o.name).find((n) => n.includes('.'));
    if (null == name) {
        return '';
    }
    const at = name.lastIndexOf('.');
    return `A dotted name is a key inside a block, so \`${name}\` is the
\`${name.slice(at + 1)}\` key of \`${name.slice(0, at)}\`.`;
}
// Where to set the options a project's model moves out of the feature's entry.
function outsideNote(f) {
    return 0 === f.outside.length ? '' :
        `Set ${codeList(f.outside)} at the top of the client options, not in the \`${f.name}\` entry.

`;
}
// Leads into a client with these features switched on.
function activationNote(features) {
    return 'Features are activated ' + (features.some((f) => f.outside.includes(f.at)) ?
        'in the client options:' : 'via the `feature` option:');
}
function requiredNote(f) {
    return 0 === f.required.length ? '' :
        `With \`${f.name}\` on, a client made without ${codeList(f.required)} is refused, except in test mode.

`;
}
// Whether a target's features run in the order they were added.
function honoursActivationOrder(model, name) {
    return false !== (0, targetLanguage_1.languageFor)(model, name).sdk?.ordered;
}
//# sourceMappingURL=FeatureDocs.js.map