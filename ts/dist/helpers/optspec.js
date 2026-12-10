"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.jsOptionText = jsOptionText;
exports.optionNodes = optionNodes;
exports.optionPath = optionPath;
exports.optionSpec = optionSpec;
exports.optionTable = optionTable;
exports.assembledOptionSpec = assembledOptionSpec;
exports.featureOptionSpec = featureOptionSpec;
exports.entitySpecMap = entitySpecMap;
const jostraca_1 = require("jostraca");
const apidef_1 = require("@voxgig/apidef");
const utility_1 = require("../utility");
const facts_1 = require("./facts");
const applicability_1 = require("./applicability");
const naming_1 = require("./naming");
const canonSpec_1 = require("./canonSpec");
const option_1 = require("./option");
function featureOptionSpec(feat) {
    return (0, option_1.featureSpec)(feat, (0, option_1.featureRecords)(feat));
}
// The assembled option spec for a target, from the option records.
//
// `targetname` gates the feature half exactly as `configDefinition` does: a
// target must not validate against — or document — a feature it has no
// implementation for. Without a name every active feature is included.
function optionSpec(model, targetname) {
    return (0, option_1.checkedSpec)(targetname, assembledOptionSpec(model, targetname));
}
function assembledOptionSpec(model, targetname) {
    const records = Object.values((0, facts_1.fact)(model.main[apidef_1.KIT], 'option'));
    return (0, option_1.assembleOptionSpec)(records, (0, applicability_1.targetFeatures)(model, null == targetname ? undefined : targetname), targetname, (0, option_1.legacyRoot)(model.main[apidef_1.KIT]));
}
// What a target's make-options builds its table from: one entry per option.
function optionTable(model, targetname) {
    const records = Object.values((0, facts_1.fact)(model.main[apidef_1.KIT], 'option'));
    return (0, option_1.tableEntries)(records, Object.keys((0, applicability_1.targetFeatures)(model, targetname)), targetname, (0, utility_1.configOff)(model, targetname), (0, option_1.schemeBound)(model.main[apidef_1.KIT]));
}
// Where a caller of the target writes what the generator sets at a path: the
// model's path in a target that reads options through the table, and
// undefined where the model retired the option there.
function optionPath(model, targetname, home) {
    const target = model.main?.[apidef_1.KIT]?.target?.[targetname];
    if (null == target || !(0, applicability_1.providedBy)(target).includes('option')) {
        return home;
    }
    const under = (path) => home === path || home.startsWith(path + '.');
    const table = optionTable(model, targetname);
    if (table.some((entry) => null != entry.retired && under(entry.path))) {
        return undefined;
    }
    const moved = table.filter((entry) => null != entry.home && under(entry.home))
        .sort((a, b) => b.home.length - a.home.length)[0];
    return null == moved ? home : moved.path + home.slice(moved.home.length);
}
// The fields as a caller of the target writes them, each where the model sets
// it, nested by path in the order given. A retired option is left out.
function optionNodes(model, targetname, fields) {
    const out = [];
    for (const [home, value, note] of fields) {
        const path = optionPath(model, targetname, home);
        if (null == path) {
            continue;
        }
        const keys = path.split('.');
        let level = out;
        for (const key of keys.slice(0, -1)) {
            let node = level.find((n) => key === n.key && null != n.fields);
            if (null == node) {
                node = { key, fields: [] };
                level.push(node);
            }
            level = node.fields;
        }
        level.push({ key: keys[keys.length - 1], note,
            ...('string' === typeof value ? { code: value } : { entries: value }) });
    }
    return out;
}
// The nodes as ts or js map fields: one a line at the indent given, else inline.
function jsOptionText(nodes, indent) {
    const field = (node, at) => {
        const key = (0, naming_1.jsKey)(node.key) + ': ';
        const inner = null != at ? at + '  ' : undefined;
        const body = null != node.code ? node.code :
            null != node.entries ? map(node.entries.map(([k, v]) => k + ': ' + v), inner) :
                map(node.fields.map((n) => field(n, inner)), inner, true);
        return null == at ? key + body :
            (null == node.note ? '' : '\n' + at + '// ' + node.note) + '\n' + at + key + body + ',';
    };
    const map = (items, at, led = false) => null == at ?
        '{ ' + items.join(', ') + ' }' :
        '{' + items.map((item) => led ? item : '\n' + at + item + ',').join('') + '\n' +
            at.slice(2) + '}';
    return nodes.map((node) => field(node, indent)).join(null == indent ? ', ' : '');
}
function entitySpecMap(model, targetname) {
    const feats = (0, applicability_1.targetFeatures)(model, null == targetname ? undefined : targetname);
    const validate = feats.validate;
    if (null == validate || false === validate.active) {
        return null;
    }
    const entity = (0, apidef_1.getModelPath)(model, `main.${apidef_1.KIT}.entity`, { required: false }) || {};
    const specs = {};
    (0, jostraca_1.each)(entity).forEach((ent) => {
        if (null == ent || null == ent.name) {
            return;
        }
        specs[ent.name] = (0, canonSpec_1.entitySpecs)(ent);
    });
    return (0, option_1.checkedSpec)(targetname, specs);
}
//# sourceMappingURL=optspec.js.map