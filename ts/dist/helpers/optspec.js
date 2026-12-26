"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.heldOff = heldOff;
exports.optionSpec = optionSpec;
exports.optionTable = optionTable;
exports.assembledOptionSpec = assembledOptionSpec;
exports.featureOptionSpec = featureOptionSpec;
exports.entitySpecMap = entitySpecMap;
exports.placeExamples = placeExamples;
exports.requiredOptions = requiredOptions;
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
// Each required option, with what a client starts it from before its caller sets one.
function requiredStarts(model) {
    const records = Object.values((0, facts_1.fact)(model.main[apidef_1.KIT], 'option'));
    const required = records.filter((rec) => rec.active && rec.required);
    if (0 === required.length) {
        return [];
    }
    const held = (0, option_1.startingOptions)(records, (0, utility_1.configOptions)(model), (0, utility_1.configFeatures)(model), assembledOptionSpec(model));
    return required.map((rec) => [rec, null != rec.feature ? rec.default : (0, option_1.memberAt)(held, rec.path)]);
}
function warnIdleRequired(model, log) {
    for (const [rec, start] of requiredStarts(model)) {
        if ((0, option_1.unset)(start)) {
            continue;
        }
        log.warn({
            point: 'option-required', option: rec.name,
            note: 'option `' + rec.name + '` is marked required, which refuses no client that leaves it ' +
                'out: each starts from ' + (rec.secret ? 'a default' : JSON.stringify(start)) + '.',
        });
    }
}
// Leaves an example on the records of the required options alone, and lists those a live
// client is refused without.
function placeExamples(model) {
    const kit = model.main[apidef_1.KIT];
    const auth = (0, facts_1.fact)(kit, 'auth');
    const named = {
        'auth.name': auth.name,
        'auth.scheme': (0, facts_1.fact)(kit, 'sets')[0]?.name || auth.kind,
        'server.name': (0, facts_1.fact)(kit, 'servers')[0]?.name,
    };
    // Given again, one of these would replace the server, the mode or the scheme a test chooses.
    const chosen = ['base', 'test.active',
        ...(1 < (0, facts_1.fact)(kit, 'schemes').length ? ['auth.name', 'auth.prefix'] : [])];
    const starts = requiredStarts(model).filter(([rec, start]) => 'test' !== rec.feature &&
        ((0, option_1.unset)(start) || !chosen.includes(rec.name)));
    const examples = new Map(starts.map(([rec, start]) => [rec, (0, option_1.unset)(start) ? (0, option_1.exampleOf)(rec, named[rec.name]) : start]));
    for (const rec of Object.values((0, facts_1.fact)(kit, 'option'))) {
        delete rec.example;
        if (undefined !== examples.get(rec)) {
            rec.example = examples.get(rec);
        }
    }
    const bound = (0, option_1.schemeBound)(kit);
    kit.fact.required = starts.filter(([rec, start]) => (0, option_1.unset)(start) && !bound.has(rec.path))
        .map(([rec]) => rec.name);
}
// What an example of a live client has to set, by id; `on` names the features it turns on.
function requiredOptions(model, target, on = []) {
    const name = 'string' === typeof target ? target : target.name;
    const asked = (0, facts_1.fact)(model.main[apidef_1.KIT], 'required');
    if (0 === asked.length) {
        return [];
    }
    const active = (feature) => on.includes(feature) ||
        true === model.main[apidef_1.KIT].feature?.[feature]?.fact?.on;
    return optionTable(model, name)
        .filter((entry) => asked.includes(entry.id) && undefined !== entry.example &&
        (null == entry.feature || active(entry.feature)))
        .map((entry) => [entry.id, entry.example]);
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