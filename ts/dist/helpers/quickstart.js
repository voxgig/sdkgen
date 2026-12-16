"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.pointCredential = pointCredential;
exports.quickCalls = quickCalls;
exports.quickCounts = quickCounts;
const jostraca_1 = require("jostraca");
const apidef_1 = require("@voxgig/apidef");
const ancestors_1 = require("./ancestors");
const opShape_1 = require("./opShape");
const CREDENTIALS = ['required', 'optional', 'none', 'unspecified'];
// A point without apidef's `cr` predates it, and reads as `unspecified`.
function pointCredential(pt) {
    return CREDENTIALS.includes(pt?.cr) ? pt.cr : 'unspecified';
}
// Strongest first: a call needs what its most demanding point needs.
const STRENGTH = ['required', 'unspecified', 'unrecorded', 'optional', 'none'];
function opCall(entity, op, opname) {
    const said = (0, jostraca_1.each)(op?.points ?? {}).filter((pt) => null != pt && false !== pt.a)
        .map((pt) => CREDENTIALS.includes(pt.cr) ? pt.cr : 'unrecorded');
    const strongest = STRENGTH.find((c) => said.includes(c)) ?? 'unrecorded';
    return {
        entity, op: opname,
        credential: 'unrecorded' === strongest ? 'unspecified' : strongest,
        recorded: 'unrecorded' !== strongest,
    };
}
// The calls each scope's quick starts make, across every target, which make a
// subset: `top` the root README's, `readme` a target README's tutorial,
// `surface` every call, since a consumer sets its credential once, and `data`
// the first table a data consumer's notebook and README load, found as it finds
// it, or, with no table, every call, since its credentials step serves them all.
function quickCalls(model) {
    const entity = (0, apidef_1.getModelPath)(model, `main.${apidef_1.KIT}.entity`, { required: false }) || {};
    const active = Object.entries(entity).filter(([, e]) => null != e && false !== e.active);
    const named = active.map(([key, e]) => ({ name: String(e.name ?? key), e }));
    const first = named[0];
    const nested = named.find(({ e }) => (0, ancestors_1.hasParamAncestors)(e) && (0, opShape_1.entityOps)(e).includes('load') &&
        (0, opShape_1.opRequestShape)(e, 'load').items.some((it) => !it.optional && it.name !== (0, opShape_1.entityIdField)(e)));
    const table = (0, jostraca_1.each)(entity).find((e) => null != e && null != e.name && false !== e.active && (0, opShape_1.entityOps)(e).includes('list'));
    const ops = null == first ? [] : (0, opShape_1.entityOps)(first.e);
    const primary = null == first ? null : (0, opShape_1.entityPrimaryOp)(first.e);
    const call = (at, opname) => opCall(at.name, at.e.op[opname], opname);
    const withNested = (calls) => null == nested ||
        calls.some((c) => c.entity === nested.name && 'load' === c.op) ? calls : [...calls, call(nested, 'load')];
    const surface = named.flatMap((at) => (0, opShape_1.entityOps)(at.e).map((op) => call(at, op)));
    return {
        top: withNested(ops.filter((op) => 'list' === op || 'load' === op || primary === op)
            .map((op) => call(first, op))),
        readme: withNested(ops.map((op) => call(first, op))),
        surface,
        data: null == table ? surface : [call({ name: String(table.name), e: table }, 'list')],
    };
}
function quickCounts(calls) {
    const counts = { required: 0, optional: 0, none: 0, unspecified: 0, unrecorded: 0 };
    for (const c of calls) {
        counts[c.recorded ? c.credential : 'unrecorded']++;
    }
    return counts;
}
//# sourceMappingURL=quickstart.js.map