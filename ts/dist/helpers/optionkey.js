"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.jsObject = jsObject;
exports.optionPairs = optionPairs;
exports.optionPath = optionPath;
exports.serverVariableOption = serverVariableOption;
const apidef_1 = require("@voxgig/apidef");
const facts_1 = require("./facts");
const naming_1 = require("./naming");
const option_1 = require("./option");
function activeRecord(model, id) {
    const rec = (0, facts_1.fact)(model.main[apidef_1.KIT], 'option')[id];
    return null != rec && true === rec.active ? rec : undefined;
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
// With an indent, one key per line, each note a comment on the line before it.
function jsObject(pairs, indent, step = '  ') {
    if (null == indent) {
        return 0 === pairs.length ? '{}' : '{ ' + pairs.map(([k, v]) => (0, naming_1.jsKey)(k) + ': ' + (Array.isArray(v) ? jsObject(v) : v)).join(', ') + ' }';
    }
    const inner = indent + step;
    return '{' + pairs.map(([k, v, note]) => (null == note ? '' : '\n' + inner + '// ' + note) +
        '\n' + inner + (0, naming_1.jsKey)(k) + ': ' + (Array.isArray(v) ? jsObject(v, inner, step) : v) + ',')
        .join('') + '\n' + indent + '}';
}
//# sourceMappingURL=optionkey.js.map