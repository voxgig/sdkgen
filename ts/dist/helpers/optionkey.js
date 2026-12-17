"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.credentialIds = credentialIds;
exports.optionPairs = optionPairs;
exports.optionMap = optionMap;
exports.optionPath = optionPath;
exports.serverVariableOption = serverVariableOption;
exports.watchEarlierIds = watchEarlierIds;
const apidef_1 = require("@voxgig/apidef");
const facts_1 = require("./facts");
const option_1 = require("./option");
function activeRecord(model, id) {
    const rec = (0, facts_1.fact)(model.main[apidef_1.KIT], 'option')[id];
    return null != rec && true === rec.active ? rec : undefined;
}
// Scaffolding for components not yet ported to the option table of sdkgen 5,
// which name the primary scheme's credentials `apikey` and `password`: where
// that id names no active record, it reads as the record the scheme binds to
// the slot it stood for, until test/earlierids.test.ts has no pin left.
const EARLIER_SLOT = { apikey: 0, password: 1 };
let earlierWatch;
function credentialId(model, id) {
    const at = EARLIER_SLOT[id];
    if (null == at || null != activeRecord(model, id)) {
        return id;
    }
    const bound = Object.values((0, facts_1.fact)(model.main[apidef_1.KIT], 'auth').slot ?? {})[at];
    if ('string' !== typeof bound) {
        return id;
    }
    earlierWatch?.(id);
    return bound;
}
function watchEarlierIds(watch) {
    earlierWatch = watch;
}
// The options the primary scheme binds, by slot: its credential first.
function credentialIds(model) {
    return Object.values((0, facts_1.fact)(model.main[apidef_1.KIT], 'auth').slot ?? {})
        .filter((id) => 'string' === typeof id && null != activeRecord(model, id));
}
// Null where the record is retired or the model has none.
function optionPath(model, id) {
    return activeRecord(model, credentialId(model, id))?.path ?? null;
}
function serverVariableOption(model) {
    return null == activeRecord(model, 'server.variable') ? 'server.name' : 'server.variable';
}
// Options that share a block share its pairs; one the model lacks is left out.
function optionPairs(model, values) {
    const out = [];
    for (const [id, value, note] of values) {
        const rec = activeRecord(model, credentialId(model, id));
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