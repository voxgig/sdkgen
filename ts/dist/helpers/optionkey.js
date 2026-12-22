"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.credentialIds = credentialIds;
exports.optionPairs = optionPairs;
exports.optionMap = optionMap;
exports.optionPath = optionPath;
exports.serverVariableOption = serverVariableOption;
const apidef_1 = require("@voxgig/apidef");
const facts_1 = require("./facts");
const option_1 = require("./option");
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
// A map literal of option pairs, nested as the pairs are and spelled as the
// language says; '' for none.
function optionMap(pairs, spell) {
    if (0 === pairs.length) {
        return '';
    }
    const map = (items) => spell.open + items.map(([k, v]) => spell.key(k) + spell.sep +
        ('string' === typeof v ? spell.str(v) : map(v))).join(', ') + spell.close;
    return map(pairs);
}
//# sourceMappingURL=optionkey.js.map