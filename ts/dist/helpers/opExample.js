"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.primaryOpCall = primaryOpCall;
exports.introCall = introCall;
exports.idLiteral = idLiteral;
exports.requiredItems = requiredItems;
exports.requestExampleItems = requestExampleItems;
exports.sendsId = sendsId;
exports.matchExampleItems = matchExampleItems;
exports.fileCallItems = fileCallItems;
exports.slotMatchItems = slotMatchItems;
exports.slotArgsItems = slotArgsItems;
exports.sessionMatchItems = sessionMatchItems;
exports.fileExampleText = fileExampleText;
exports.isIfMatch = isIfMatch;
exports.matchArg = matchArg;
exports.heldMatch = heldMatch;
exports.listMatchArg = listMatchArg;
exports.seededList = seededList;
exports.dataArg = dataArg;
exports.dataItems = dataItems;
exports.exampleArgItems = exampleArgItems;
exports.mockExample = mockExample;
exports.litFor = litFor;
exports.litPair = litPair;
exports.litString = litString;
const jostraca_1 = require("jostraca");
const canonType_1 = require("./canonType");
const opShape_1 = require("./opShape");
const sentArg_1 = require("./sentArg");
const pointPath_1 = require("./pointPath");
const naming_1 = require("./naming");
const sourcestring_1 = require("./sourcestring");
// A type-correct literal for a canonical type sentinel, in the language.
function litFor(language, type, text = 'example') {
    const ex = language.example ?? {};
    const k = (0, canonType_1.canonScalarKey)(type);
    if ('NULL' === k)
        return ex.nul ?? 'null';
    if ('INTEGER' === k || 'NUMBER' === k)
        return '1';
    if ('BOOLEAN' === k)
        return ex.truth ?? 'true';
    if ('ARRAY' === k)
        return ex.array ?? '[]';
    if ('OBJECT' === k)
        return ex.object ?? '{}';
    return `"${text}"`;
}
function idLiteral(ent, op, idF) {
    if (null == idF)
        return '"example_id"';
    const item = (0, opShape_1.opRequestShape)(ent, op).items.find((it) => it.name === idF);
    const k = (0, canonType_1.canonScalarKey)(item && item.type);
    return ('INTEGER' === k || 'NUMBER' === k) ? '1' : '"example_id"';
}
function litString(language, s) {
    return (0, sourcestring_1.stringLiteral)(language, s);
}
function litPair(language, name, value) {
    const pair = language.example?.pair;
    return null == pair ? `${litString(language, name)}: ${value}` : pair(name, value);
}
// The members an example call must give, as the endpoint it shows requires.
function requiredItems(ent, op) {
    return (0, opShape_1.exampleRequired)(ent, op);
}
// Shape-ordered request members, required as requiredItems decides, so an example reaches a route,
// with the optional query arguments last: an example that shows only some shows fields.
// A member the model only assumes, and the client's own credential, are never shown.
function requestExampleItems(ent, op) {
    const needed = requiredItems(ent, op);
    const required = new Set(needed.map((it) => it.name));
    const items = (0, opShape_1.withMore)((0, opShape_1.opRequestShape)(ent, op).items
        .filter((it) => !it.assumed && !it.credential)
        .map((it) => ({ ...it, optional: !required.has(it.name) })), needed.filter(outside));
    const points = (0, opShape_1.selectablePoints)(ent?.op?.[op]);
    const asked = new Set(points.flatMap((pt) => (0, opShape_1.activeArgs)(pt?.g).query || []).map((q) => q.n));
    const fields = ent?.fields ? (0, jostraca_1.each)(ent.fields) : [];
    const sent = new Set(points.flatMap((pt) => (0, opShape_1.bodyFieldNames)(pt, fields)));
    const last = (it) => it.optional && asked.has(it.name) && !sent.has(it.name);
    return [...items.filter((it) => !last(it)), ...items.filter(last)];
}
// Sent as a header, a cookie or a match's body, so no part of a record.
function outside(it) {
    return null != it.in;
}
function sendsId(ent, op, idF) {
    return null != idF && (0, opShape_1.opRequestShape)(ent, op).items.some((it) => it.name === idF);
}
// A load or remove example's members: requiredItems and the id, in shape order.
function matchExampleItems(ent, op, idF) {
    const needed = requiredItems(ent, op);
    const required = Object.create(null);
    needed.forEach((it) => { required[it.name] = it; });
    return (0, opShape_1.withMore)((0, opShape_1.opRequestShape)(ent, op).items
        .filter((it) => null != required[it.name] || it.name === idF)
        .map((it) => required[it.name] || it), needed.filter(outside));
}
// What a file example passes to an operation: the id first, then what else the call requires.
function fileCallItems(ent, op, idF = (0, opShape_1.entityIdField)(ent)) {
    return requestExampleItems(ent, op)
        .filter((it) => !it.optional || idF === it.name)
        .sort((a, b) => Number(idF === b.name) - Number(idF === a.name));
}
// What a slot's example gives its entity's match, which holds every argument that the slot's
// own endpoint requires, wherever it is sent. A read that sends a body gives some of it.
function slotMatchItems(ent, slot, way) {
    const args = slotArgsItems(ent, slot, way).map((it) => it.name);
    const items = slotCallItems(ent, slot, way).filter((it) => !args.includes(it.name));
    const sent = 'read' === way ? (0, opShape_1.slotSends)(ent, slot) : [];
    const files = sent.filter((it) => null != it.file);
    const some = sent.some((it) => items.some((have) => it.name === have.name)) ? [] :
        [...files, ...sent].slice(0, 1);
    return (0, opShape_1.withMore)(items, some.map((it) => ({ ...it, optional: false }))).map((it) => {
        const file = files.find((sends) => it.name === sends.name);
        return null == file ? it : { ...it, type: file.type, file: file.file };
    });
}
// What it gives as `args`: what the operation that hands out the link requires in its body.
function slotArgsItems(ent, slot, way) {
    if (null != slot[way]) {
        return [];
    }
    const placed = (0, opShape_1.slotCall)(ent, slot, way).points.map((pt) => (0, opShape_1.activeArgs)(pt?.g))
        .flatMap((g) => [...(g.params || []), ...(g.query || [])]).map((arg) => arg.n);
    return slotCallItems(ent, slot, way).filter((it) => !outside(it) && !placed.includes(it.name));
}
function slotCallItems(ent, slot, way) {
    const { op = '', points } = (0, opShape_1.slotCall)(ent, slot, way);
    return fileCallItems({ ...ent, op: { ...ent.op, [op]: { ...ent.op?.[op], points } } }, op, (0, opShape_1.entityIdField)(ent));
}
// What an upload session's example gives its entity's match: each argument its send requires,
// but for the path, which the record its create answered fills.
function sessionMatchItems(ent) {
    const session = (0, opShape_1.entitySession)(ent);
    return null == session ? [] : [session.offset, session.append].map((op) => {
        const { params = [] } = (0, opShape_1.activeArgs)((0, opShape_1.exampleReach)(ent, op).pt?.g);
        return requiredItems(ent, op).filter((it) => !params.some((p) => p.n === it.name));
    }).reduce(opShape_1.withMore);
}
// Takes `*` from a caller that knows no entity tag: any stored file meets it.
function isIfMatch(it) {
    return 'header' === it.in && 'if-match' === String(it.wire).toLowerCase();
}
// The text a file example gives an argument: the entity's id, `*` for If-Match, or its own name.
function fileExampleText(ent, it) {
    return it.name === (0, opShape_1.entityIdField)(ent) ? ent.name + '_id' : isIfMatch(it) ? '*' : it.name.replace(/^\$/, '');
}
function matchArg(language, ent, op, idF, idLit) {
    const items = requiredItems(ent, op);
    return 0 === items.length ? language.example?.noMatch ?? '' :
        matchLiteral(language, items.map((it) => [it.name, it.name === idF ? idLit : litFor(language, it.type)]));
}
function matchLiteral(language, pairs) {
    const [open, close] = language.example?.match ?? ['{ ', ' }'];
    return open + pairs.map(([name, value]) => litPair(language, name, value)).join(', ') + close;
}
// What an entity's match holds after the call matchArg writes, null where that is nothing: a
// query parameter by the name it is sent under, and no null, header or cookie.
function heldMatch(language, ent, op, idF, idLit) {
    const { params = [], query = [] } = (0, opShape_1.activeArgs)((0, opShape_1.exampleReach)(ent, op).pt?.g);
    const inPath = params.map((p) => p.n);
    const wire = new Map(query.filter((q) => !inPath.includes(q.n))
        .map((q) => [q.n, q.or || q.n]));
    const pairs = requiredItems(ent, op)
        .filter((it) => null == it.in && 'NULL' !== (0, canonType_1.canonScalarKey)(it.type))
        .map((it) => [wire.get(it.name) ?? it.name, it.name === idF ? idLit : litFor(language, it.type)]);
    return 0 === pairs.length ? null : matchLiteral(language, pairs);
}
// A list's required route and query parameters.
function listMatchArg(language, ent) {
    return matchArg(language, ent, 'list', null, '');
}
// A test-mode list call's pairs and the record seeded for it: the mock gives a
// seeded record its key as `id`, so `id` and the load key are sent as that key.
function seededList(language, ent, idF, key) {
    const items = [...requiredItems(ent, 'list')]
        .sort((a, b) => (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1));
    const lit = (it) => litFor(language, it.type, it.name === idF || 'id' === it.name ? key : 'example');
    const record = new Map(null == idF ? [] : [[idF, `"${key}"`]]);
    items.filter((it) => !outside(it))
        .forEach((it) => record.set(it.name, 'id' === it.name ? `"${key}"` : lit(it)));
    return {
        call: items.map((it) => litPair(language, it.name, lit(it))),
        record: [...record].map(([name, value]) => litPair(language, name, value)),
    };
}
// An update or patch addressed only by id and route also changes a field.
function dataItems(ent, op, idF) {
    const routed = new Set((0, opShape_1.opParams)(ent?.op?.[op]).map((p) => p.n));
    const addresses = (it) => it.name === idF || it.name === 'id' || routed.has(it.name);
    const all = requestExampleItems(ent, op);
    const items = all
        .filter((it) => !outside(it) &&
        ((it.name !== idF && it.name !== 'id') || !it.optional));
    const required = items.filter((it) => !it.optional);
    const changed = ('update' === op || 'patch' === op) && required.every(addresses) ?
        items.filter((it) => it.optional && !addresses(it)).slice(0, 1) : [];
    return [...(required.length ? [...required, ...changed] : items.slice(0, 3)), ...all.filter(outside)];
}
function dataArg(language, ent, op, idF) {
    const chosen = dataItems(ent, op, idF);
    const pairs = chosen.map((it) => litPair(language, it.name, litFor(language, it.type)));
    const [open, close] = language.example?.data ?? ['{ ', ' }'];
    return 0 === pairs.length ? open.trimEnd() + close.trimStart() :
        open + pairs.join(', ') + close;
}
// The members a primary-op example sends: those matchArg, listMatchArg and
// dataArg write, each marked when it carries the entity's id.
function exampleArgItems(ent, op, idF) {
    const item = (it, id) => ({ name: it.name, type: it.type, id });
    if ('list' === op) {
        return requiredItems(ent, 'list').map((it) => item(it, false));
    }
    if ('load' === op || 'remove' === op) {
        return requiredItems(ent, op).map((it) => item(it, it.name === idF));
    }
    if ('create' === op || 'update' === op || 'patch' === op) {
        return dataItems(ent, op, idF).map((it) => item(it, false));
    }
    return [];
}
function isNumeric(type) {
    return ['INTEGER', 'NUMBER'].includes((0, canonType_1.canonScalarKey)(type));
}
// The parameter that names one record on the entity's own route, which the mock sets to a
// seeded record's key: the last in a path that ends in one, the only query parameter
// required, or else the last in a path that ends in a literal.
function ownRouteParam(ent) {
    const lastInPath = (pt) => (0, pointPath_1.pointSegments)(pt).map((seg) => seg.var).filter((name) => null != name).pop();
    const own = ['load', 'remove', 'update', 'patch'].map((op) => (0, opShape_1.ownPoint)((0, opShape_1.selectablePoints)(ent?.op?.[op]).filter((pt) => false !== pt?.a)));
    for (const pt of own) {
        if ((0, pointPath_1.pointTerminalParam)(pt)) {
            return lastInPath(pt);
        }
        const query = ((0, opShape_1.activeArgs)(pt?.g).query || []).filter((q) => true === q.r && !(0, sentArg_1.isCredentialArg)(q));
        if (1 === query.length) {
            return query[0].n;
        }
    }
    return own.map(lastInPath).find((name) => null != name);
}
// The members of a record that holds these: its id first, with the type its field declares,
// and where it would hold nothing, the first field with a plain value.
function recordItems(ent, held) {
    const fields = (ent?.fields ? (0, jostraca_1.each)(ent.fields) : []).filter((f) => false !== f?.a);
    const idF = (0, opShape_1.entityIdField)(ent) ?? (0, opShape_1.entityDataIdField)(ent);
    if (null != idF) {
        const id = [...fields.map((f) => ({ name: f.n, type: f.t })),
            ...['load', 'remove'].flatMap((op) => (0, opShape_1.opRequestShape)(ent, op).items)]
            .find((it) => idF === it.name);
        return (0, opShape_1.withMore)([{ name: idF, type: id?.type, optional: false }], held);
    }
    const plain = fields.find((f) => isNumeric(f.t) ||
        ['STRING', 'BOOLEAN'].includes((0, canonType_1.canonScalarKey)(f.t)));
    return 0 < held.length ? held : [{ name: plain?.n ?? 'id', type: plain?.t, optional: false }];
}
// A test-mode example in the literals `lit` writes; one it answers null for is left out. The
// mock finds a record by its key and by each parameter the route requires, so the record
// holds those as the call sends them, and up to `more` of the fields a create requires.
function mockExample(ent, op, lit, more = 0) {
    if (null == ent || null == op) {
        return { key: '', record: null, call: null };
    }
    const idF = (0, opShape_1.entityIdField)(ent);
    const own = new Set([idF, 'id', ent?.id?.field, ownRouteParam(ent)]);
    const isKey = (it) => own.has(it.name) && !outside(it);
    const isMatch = 'list' === op || 'load' === op || 'remove' === op;
    const sent = [...('list' === op ? requiredItems(ent, op) :
            isMatch ? matchExampleItems(ent, op, idF) : dataItems(ent, op, idF))]
        .sort((a, b) => Number(isKey(b)) - Number(isKey(a)));
    const routed = new Set((0, opShape_1.selectablePoints)(ent?.op?.[op]).map((pt) => (0, opShape_1.activeArgs)(pt?.g))
        .flatMap((g) => [...(g.params || []), ...(g.query || [])]).map((p) => p.n));
    const record = 'create' === op ? [] : (0, opShape_1.withMore)(recordItems(ent, sent.filter((it) => !outside(it) &&
        (isMatch || isKey(it) || routed.has(it.name)))), requestExampleItems(ent, 'create').filter((it) => !it.optional && !outside(it)).slice(0, more));
    const numeric = [...record, ...sent].some((it) => isKey(it) && isNumeric(it.type));
    const key = numeric ? '1' : 'test01';
    const pairs = (items) => items.flatMap((it) => {
        const id = isKey(it);
        const value = lit({
            name: it.name,
            type: id && isNumeric(it.type) ? '`$INTEGER`' : it.type,
            id,
            text: id ? key : 'example',
        });
        return null == value ? [] : [[it.name, value]];
    });
    return {
        key,
        record: 'create' === op ? null : pairs(record),
        call: isMatch && 0 === sent.length ? null : pairs(sent),
    };
}
// The entity's primary-op call, spelled as the language's `example` part says:
// `eName` is the capitalised entity name and `eLower` its variable.
function primaryOpCall(language, eName, eLower, op, idF, ent) {
    const ex = language.example ?? {};
    const isMatch = 'load' === op || 'remove' === op;
    const isList = 'list' === op;
    const isData = 'create' === op || 'update' === op || 'patch' === op;
    const idLit = idLiteral(ent, op, idF);
    const method = null == ex.method ? op : ex.method(op);
    const factory = null == ex.factory ? `client.${eName}()` : ex.factory(eName);
    let arg;
    if (isList) {
        arg = listMatchArg(language, ent);
    }
    else if (isMatch) {
        arg = matchArg(language, ent, op, idF, idLit);
    }
    else if (isData) {
        arg = dataArg(language, ent, op, idF);
    }
    else {
        arg = ex.noArg ?? '';
    }
    if (null != ex.args) {
        arg = ex.args(arg);
    }
    const expr = `${factory}${ex.sep ?? '.'}${method}(${arg})`;
    const resultVar = isList ? (0, naming_1.entityListVar)(eLower, language) : eLower;
    return { expr, resultVar, isVoid: 'remove' === op };
}
// The entity's primary-op call for the intro example, or null where the op
// is not one an example calls.
function introCall(language, x) {
    const ex = x.entity.Name;
    return ['list', 'load', 'create', 'update', 'patch'].includes(String(x.op))
        ? primaryOpCall(language, ex, (0, naming_1.exampleVarName)(ex.toLowerCase(), language), x.op, x.idF, x.entity)
        : null;
}
//# sourceMappingURL=opExample.js.map