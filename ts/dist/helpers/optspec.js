"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.heldOff = heldOff;
exports.optionSpec = optionSpec;
exports.optionTable = optionTable;
exports.assembledOptionSpec = assembledOptionSpec;
exports.featureOptionSpec = featureOptionSpec;
exports.entitySpecMap = entitySpecMap;
exports.warnFeatureDefaults = warnFeatureDefaults;
exports.warnIdleRequired = warnIdleRequired;
const jostraca_1 = require("jostraca");
const apidef_1 = require("@voxgig/apidef");
const utility_1 = require("../utility");
const facts_1 = require("./facts");
const applicability_1 = require("./applicability");
const canonSpec_1 = require("./canonSpec");
const credential_1 = require("./credential");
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
    const features = (0, applicability_1.targetFeatures)(model, null == targetname ? undefined : targetname);
    return (0, option_1.assembleOptionSpec)(targetRecords(model, Object.keys(features)), features, targetname, (0, option_1.legacyRoot)(model.main[apidef_1.KIT]));
}
// What a target's make-options builds its table from: one entry per option.
function optionTable(model, targetname) {
    const features = Object.keys((0, applicability_1.targetFeatures)(model, targetname));
    return (0, option_1.tableEntries)(targetRecords(model, features), features, targetname, (0, utility_1.configOff)(model, targetname), (0, option_1.schemeBound)(model.main[apidef_1.KIT]));
}
// The records as a target holds them: as in a model with every feature it does
// not take switched off.
function targetRecords(model, features) {
    const kit = model.main[apidef_1.KIT];
    const records = Object.values((0, facts_1.fact)(kit, 'option'));
    const apart = (rec) => null != rec.serves && !features.includes(rec.serves.feature);
    if (!records.some(apart)) {
        return records;
    }
    const bound = (0, option_1.schemeSlots)(kit);
    const exchange = features.includes(credential_1.EXCHANGE_FEATURE);
    return records.map((rec) => {
        if (!apart(rec)) {
            return rec;
        }
        const held = { ...rec };
        delete held.serves;
        return rec.active && !(0, credential_1.optionRead)(rec.name, exchange, bound) ?
            { ...held, active: false, unused: '' } : held;
    });
}
// The ids of the options on in the model that a target holds off.
function heldOff(model, target) {
    const name = 'string' === typeof target ? target : target?.name;
    if ('string' !== typeof name) {
        return new Set();
    }
    const on = (0, facts_1.fact)(model.main[apidef_1.KIT], 'option');
    return new Set(targetRecords(model, Object.keys((0, applicability_1.targetFeatures)(model, name)))
        .filter((rec) => !rec.active && true === on[rec.name]?.active)
        .map((rec) => rec.name));
}
// A default a project's record gives a feature's option, which the client
// starts from the feature's own config instead.
function warnFeatureDefaults(model, log) {
    const kit = model.main[apidef_1.KIT];
    const records = Object.values((0, facts_1.fact)(kit, 'option'));
    for (const rec of records.filter((r) => null != r.feature)) {
        const given = kit.option?.[rec.name]?.default;
        if (undefined === given || JSON.stringify(given) === JSON.stringify(rec.default)) {
            continue;
        }
        const write = (0, option_1.modelText)(['main', apidef_1.KIT, 'feature', rec.feature, 'config', 'options',
            ...configKeys(kit.feature[rec.feature], rec.key)]) +
            (rec.secret ? '...' : JSON.stringify(given));
        log.warn({
            point: 'option-default', option: rec.name, write,
            note: 'the default of option `' + rec.name + '` changes nothing: a client starts the option ' +
                "from its feature's own config. Set it there: " + write,
        });
    }
}
// A dotted key is a member of a map option, unless the feature declares the
// key itself.
function configKeys(feature, key) {
    const own = [feature?.config?.options, feature?.config?.optspec]
        .some((at) => null != at && Object.prototype.hasOwnProperty.call(at, key));
    return own ? [key] : key.split('.');
}
// A required option a client has a value of before its caller sets one, so no
// client is refused for leaving it out.
function warnIdleRequired(model, log) {
    const kit = model.main[apidef_1.KIT];
    const records = Object.values((0, facts_1.fact)(kit, 'option'));
    const required = records.filter((rec) => rec.active && rec.required);
    if (0 === required.length) {
        return;
    }
    const held = (0, option_1.startingOptions)(records, (0, utility_1.configOptions)(model), (0, utility_1.configFeatures)(model), assembledOptionSpec(model));
    for (const rec of required) {
        const start = null != rec.feature ? rec.default : (0, option_1.memberAt)(held, rec.path);
        if ([undefined, null, ''].includes(start)) {
            continue;
        }
        log.warn({
            point: 'option-required', option: rec.name,
            note: 'option `' + rec.name + '` is marked required, which refuses no client that leaves it ' +
                'out: each starts from ' + (rec.secret ? 'a default' : JSON.stringify(start)) + '.',
        });
    }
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