"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.exampleParts = exampleParts;
exports.entityName = entityName;
const canonType_1 = require("./canonType");
const opExample_1 = require("./opExample");
// The names the wording tables' own examples declare or are given, which an
// entity variable would shadow; zig refuses any shadowing outright.
const EXAMPLE_TAKEN = new Set(['client', 'err', 'result', 'sdk', 'std', 'h', 'e', 'i', 'item']);
function entityName(ent) {
    return ent.Name || (ent.name[0].toUpperCase() + ent.name.slice(1));
}
// An id is numeric when its type is, and otherwise the string the ts row sends.
function valueFor(g, it) {
    const k = (0, canonType_1.canonScalarKey)(it.type);
    if (it.id) {
        return 'INTEGER' === k ? g.int : ('NUMBER' === k ? g.float : g.str('example_id'));
    }
    switch (k) {
        case 'NULL': return g.nul;
        case 'INTEGER': return g.int;
        case 'NUMBER': return g.float;
        case 'BOOLEAN': return g.bool;
        case 'ARRAY': return g.arr;
        case 'OBJECT': return g.obj;
        default: return g.str('example');
    }
}
// The parts of a primary-op example in a language whose `call` part says how
// it names an entity, makes one and writes a value.
function exampleParts(language, x) {
    const call = language.call;
    if (null == call) {
        throw new Error(`sdkgen: no call grammar for the language '${language.name}'`);
    }
    const g = call.grammar;
    const items = (0, opExample_1.exampleArgItems)(x.ent, x.op, x.idF)
        .filter((it) => !g.dropNull || 'NULL' !== (0, canonType_1.canonScalarKey)(it.type));
    const v = call.varName(x.ent.name);
    return {
        v: EXAMPLE_TAKEN.has(v) ? v + '_' : v,
        factory: call.factory(x),
        arg: 0 === items.length ? g.none(x.op, x) :
            g.map(items.map((it) => [it.name, valueFor(g, it)]), x),
    };
}
//# sourceMappingURL=exampleCall.js.map