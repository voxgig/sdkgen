"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.pointCredential = pointCredential;
exports.quickCalls = quickCalls;
exports.quickCounts = quickCounts;
exports.quickEntities = quickEntities;
exports.onlyActions = onlyActions;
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
function namedEntities(model) {
    const entity = (0, apidef_1.getModelPath)(model, `main.${apidef_1.KIT}.entity`, { required: false }) || {};
    return Object.entries(entity)
        .filter(([, e]) => null != e && false !== e.active)
        .map(([key, e]) => ({ key, name: String(e.name ?? key), e }));
}
// An entity whose load names its parent as well as its own id.
function loadsNested(e) {
    return (0, ancestors_1.hasParamAncestors)(e) && (0, opShape_1.entityOps)(e).includes('load') &&
        (0, opShape_1.opRequestShape)(e, 'load').items.some((it) => !it.optional && it.name !== (0, opShape_1.entityIdField)(e));
}
// The entity the root README's examples call: the first with a list, else the
// first whose load needs no parent, else any load, a create, any operation.
function topEntity(named) {
    const has = (op) => ({ e }) => (0, opShape_1.entityOps)(e).includes(op);
    return named.find(has('list')) ??
        named.find(({ e }) => (0, opShape_1.entityOps)(e).includes('load') && !loadsNested(e)) ??
        named.find(has('load')) ??
        named.find(has('create')) ??
        named.find(({ e }) => null != (0, opShape_1.entityPrimaryOp)(e)) ??
        named[0];
}
// The entity a target README's tutorial calls: the first with an operation.
function readmeEntity(named) {
    return named.find(({ e }) => 0 < (0, opShape_1.entityOps)(e).length) ?? named[0];
}
// The entity whose table a data consumer loads first, by key: its list needs no argument, if one's does.
function tableEntity(named) {
    const listed = named.filter(({ e }) => (0, opShape_1.entityOps)(e).includes('list'))
        .sort((a, b) => a.key < b.key ? -1 : a.key > b.key ? 1 : 0);
    return listed.find(({ e }) => 0 === (0, opShape_1.exampleRequired)(e, 'list').length) ?? listed[0];
}
function quickEntities(model) {
    const named = namedEntities(model);
    return {
        top: topEntity(named)?.key ?? '',
        readme: readmeEntity(named)?.key ?? '',
        data: tableEntity(named)?.key ?? '',
    };
}
// Whether the API's calls are all actions, so that a quick start has none to show.
function onlyActions(model) {
    const named = namedEntities(model);
    return named.every(({ e }) => 0 === (0, opShape_1.entityOps)(e).length) &&
        named.some(({ e }) => 0 < (0, opShape_1.namedActions)(e).length);
}
// The calls each scope's quick starts make, across every target, which make a
// subset: `top` the root README's, `readme` a target README's tutorial,
// `surface` every call, since a consumer sets its credential once, and `data`
// the first table a data consumer loads, or, with none, every call as well.
function quickCalls(model) {
    const named = namedEntities(model);
    const top = topEntity(named);
    const readme = readmeEntity(named);
    const table = tableEntity(named);
    const nested = named.find(({ e }) => loadsNested(e));
    const call = (at, opname) => opCall(at.name, at.e.op[opname], opname);
    const calls = (at, shown) => null == at ? [] : (0, opShape_1.entityOps)(at.e).filter((op) => shown.includes(op)).map((op) => call(at, op));
    const withNested = (calls) => null == nested ||
        calls.some((c) => c.entity === nested.name && 'load' === c.op) ? calls : [...calls, call(nested, 'load')];
    const surface = named.flatMap((at) => (0, opShape_1.entityOps)(at.e).map((op) => call(at, op)));
    return {
        top: withNested(calls(top, ['list', 'load', String((0, opShape_1.entityPrimaryOp)(top?.e))])),
        readme: withNested(calls(readme, (0, opShape_1.entityOps)(readme?.e))),
        surface,
        data: null == table ? surface : [call(table, 'list')],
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