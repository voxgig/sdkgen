"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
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