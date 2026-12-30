"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.clientPairs = clientPairs;
exports.credentialIds = credentialIds;
exports.optionLines = optionLines;
exports.optionPairs = optionPairs;
exports.optionMap = optionMap;
exports.optionPath = optionPath;
exports.optionVariables = optionVariables;
exports.serverVariableOption = serverVariableOption;
const apidef_1 = require("@voxgig/apidef");
const facts_1 = require("./facts");
const option_1 = require("./option");
const optspec_1 = require("./optspec");
const packageMeta_1 = require("./packageMeta");
const sourcestring_1 = require("./sourcestring");
function activeRecord(model, id) {
    const rec = (0, facts_1.fact)(model.main[apidef_1.KIT], 'option')[id];
    return null != rec && true === rec.active ? rec : undefined;
}
// The options the primary scheme binds, by slot: its credential first.
function credentialIds(model) {
    return Object.values((0, facts_1.fact)(model.main[apidef_1.KIT], 'auth').slot ?? {})
        .filter((id) => 'string' === typeof id && null != activeRecord(model, id));
}
// Null where the record is retired or the model has none.
function optionPath(model, id) {
    return activeRecord(model, id)?.path ?? null;
}
function serverVariableOption(model) {
    return null == activeRecord(model, 'server.variable') ? 'server.name' : 'server.variable';
}
// Options that share a block share its pairs; one the model lacks is left out.
function optionPairs(model, values) {
    const out = [];
    for (const [id, value, note] of values) {
        const rec = activeRecord(model, id);
        if (null == rec) {
            continue;
        }
        const keys = (0, option_1.pathKeys)(rec);
        let at = out;
        for (const key of keys.slice(0, -1)) {
            let pair = at.find(([k]) => k === key);
            if (null == pair || !Array.isArray(pair[1])) {
                pair = [key, []];
                at.push(pair);
            }
            at = pair[1];
        }
        const last = keys[keys.length - 1];
        const here = at.find(([k]) => k === last);
        if (null == here) {
            at.push(null == note ? [last, value] : [last, value, note]);
        }
        else if (Array.isArray(here[1]) && Array.isArray(value)) {
            here[1].push(...value);
        }
        else {
            here[1] = value;
        }
    }
    return out;
}
// What a live client of a document passes: `values`, then each option the model
// refuses one without that they leave out, its example as `write` gives it. A
// feature's is asked for where `on` names it or the model starts it.
function clientPairs(model, target, language, values, on = [], write = (code) => code) {
    const given = values.map(([id]) => id);
    const nested = (val) => null != val && 'object' === typeof val && !Array.isArray(val) && 0 < Object.keys(val).length ?
        Object.entries(val).map(([k, v]) => [k, nested(v)]) : write((0, sourcestring_1.valueLiteral)(language, val));
    return optionPairs(model, [...values, ...(0, optspec_1.requiredOptions)(model, target, on)
            .filter(([id]) => !given.includes(id))
            .map(([id, val]) => [id, nested(val)])]);
}
// Each map of the second level becomes the code that `line` writes of it.
function optionLines(pairs, line) {
    return pairs.map(([key, value, note]) => [key, !Array.isArray(value) ? value :
            value.map(([name, entry]) => [name, Array.isArray(entry) ? line(entry) : entry]), note]);
}
// The environment variable a program takes each option of `requiredOptions` from.
function optionVariables(model, target, on = []) {
    const kit = model.main[apidef_1.KIT];
    const records = (0, facts_1.fact)(kit, 'option');
    return (0, optspec_1.requiredOptions)(model, target, on).map(([id, example]) => ({
        id, path: records[id].path, name: (0, facts_1.fact)(kit, 'env').prefix + '_' + (0, packageMeta_1.envToken)(id),
        text: 'string' === (0, option_1.specKind)((0, option_1.recordSpec)(records[id])), example,
    }));
}
// A map literal of option pairs, nested as the pairs are and spelled as the
// language says, but for a value given as `{ code }`; '' for none.
function optionMap(pairs, spell) {
    if (0 === pairs.length) {
        return '';
    }
    const map = (items) => spell.open + items.map(([k, v]) => spell.key(k) + spell.sep +
        ('string' === typeof v ? spell.str(v) : Array.isArray(v) ? map(v) : v.code)).join(', ') + spell.close;
    return map(pairs);
}
//# sourceMappingURL=optionkey.js.map