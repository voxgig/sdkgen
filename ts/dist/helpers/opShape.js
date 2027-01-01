"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.SESSION_OPS = exports.SESSION_DIALECT = exports.PARTS_PLUGIN = exports.MODEL_META = exports.OP_SUFFIX = exports.CANON_OP_ORDER = void 0;
exports.answersBytes = answersBytes;
exports.bodyFieldNames = bodyFieldNames;
exports.bodyIfGiven = bodyIfGiven;
exports.matchBodyFields = matchBodyFields;
exports.withMore = withMore;
exports.carriedItems = carriedItems;
exports.carriedUses = carriedUses;
exports.actionUses = actionUses;
exports.deriveEntityNames = deriveEntityNames;
exports.entityCollection = entityCollection;
exports.opTypeName = opTypeName;
exports.opParams = opParams;
exports.opTypeParams = opTypeParams;
exports.selectablePoints = selectablePoints;
exports.pointRequires = pointRequires;
exports.activeArgs = activeArgs;
exports.entitySession = entitySession;
exports.opReachable = opReachable;
exports.filePointAt = filePointAt;
exports.opReachableAt = opReachableAt;
exports.opReadsRecord = opReadsRecord;
exports.routeParams = routeParams;
exports.routeCall = routeCall;
exports.routeDirectPath = routeDirectPath;
exports.opNeedsHandle = opNeedsHandle;
exports.opNeedsAction = opNeedsAction;
exports.namedActions = namedActions;
exports.ownPoint = ownPoint;
exports.ownRoute = ownRoute;
exports.opActions = opActions;
exports.entityActions = entityActions;
exports.entitySlots = entitySlots;
exports.linkFact = linkFact;
exports.linkedSlotOptions = linkedSlotOptions;
exports.partsPlugins = partsPlugins;
exports.partsRequired = partsRequired;
exports.isParts = isParts;
exports.warnSessionsOff = warnSessionsOff;
exports.shipsPlugin = shipsPlugin;
exports.slotCall = slotCall;
exports.slotLinks = slotLinks;
exports.slotPoints = slotPoints;
exports.handlePoints = handlePoints;
exports.slotMedia = slotMedia;
exports.modelCodecs = modelCodecs;
exports.modelRawBody = modelRawBody;
exports.cleanSkips = cleanSkips;
exports.entityPath = entityPath;
exports.directRoute = directRoute;
exports.opRequestShape = opRequestShape;
exports.opTakes = opTakes;
exports.opTypeShape = opTypeShape;
exports.pointRequestShape = pointRequestShape;
exports.completionFacts = completionFacts;
exports.exampleView = exampleView;
exports.exampleReach = exampleReach;
exports.opensUpload = opensUpload;
exports.exampleRequired = exampleRequired;
exports.entityIdField = entityIdField;
exports.entityDataIdField = entityDataIdField;
exports.entityRecordIdField = entityRecordIdField;
exports.entityOps = entityOps;
exports.introOps = introOps;
exports.generatedOps = generatedOps;
exports.invalidRequest = invalidRequest;
exports.entityPrimaryOp = entityPrimaryOp;
exports.pickExampleEntity = pickExampleEntity;
exports.entityClassName = entityClassName;
exports.entityClassNames = entityClassNames;
exports.entityMatchItems = entityMatchItems;
exports.entityTypeCollisions = entityTypeCollisions;
exports.warnEntityTypeCollisions = warnEntityTypeCollisions;
exports.ungeneratedOps = ungeneratedOps;
exports.warnUngeneratedOps = warnUngeneratedOps;
const jostraca_1 = require("jostraca");
const apidef_1 = require("@voxgig/apidef");
const pointPath_1 = require("./pointPath");
const canonType_1 = require("./canonType");
const media_1 = require("./media");
const sentArg_1 = require("./sentArg");
const graphqlPoint_1 = require("./graphqlPoint");
const _entityCollCache = new WeakMap();
function entityCollection(model) {
    if (null == model || 'object' !== typeof model) {
        return {};
    }
    const cached = _entityCollCache.get(model);
    if (null != cached) {
        return cached;
    }
    const coll = (0, apidef_1.getModelPath)(model, `main.${apidef_1.KIT}.entity`, { only_active: false, required: false }) || {};
    deriveEntityNames(coll);
    _entityCollCache.set(model, coll);
    return coll;
}
function deriveEntityNames(entityColl) {
    const ents = (0, jostraca_1.each)(entityColl).filter((e) => e && null != e.name);
    ents.forEach((e) => { if (null == e.Name)
        (0, jostraca_1.names)(e, e.name); });
    return ents;
}
// The generated ops, and whether their request payload is a `Match`
// (query/id) or `Data` (body) — this fixes the generated type-name suffix per op.
const OP_SUFFIX = {
    load: 'Match',
    list: 'Match',
    remove: 'Match',
    create: 'Data',
    update: 'Data',
    patch: 'Data',
};
exports.OP_SUFFIX = OP_SUFFIX;
function cap(s) {
    return s.charAt(0).toUpperCase() + s.slice(1);
}
function opTypeName(Name, opname) {
    return Name + cap(opname) + (OP_SUFFIX[opname] || 'Match');
}
function opActions(op) {
    const points = op && op.points ? (0, jostraca_1.each)(op.points) : [];
    return points
        .filter((pt) => null != (pt && pt.q && pt.q['$action']))
        .map((pt) => ({
        action: String(pt.q['$action']),
        path: String(pt.o || ''),
    }))
        .sort((a, b) => a.action < b.action ? -1 : a.action > b.action ? 1 : 0);
}
function entityActions(entity) {
    const out = [];
    (0, jostraca_1.each)(entity && entity.op).forEach((op) => {
        opActions(op).forEach((a) => out.push({ op: op.name, ...a }));
    });
    return out;
}
const SLOT_WAYS = ['read', 'write'];
const SLOT_WRITERS = ['update', 'patch', 'create'];
// An operation's endpoints that answer (`rs`) or take (`rb`) a body of bytes.
function binaryPoints(entity, opname, side) {
    return (0, jostraca_1.each)(entity?.op?.[opname]?.points || [])
        .filter((pt) => false !== pt?.a && true === pt?.[side]?.binary && 'raw' === pt?.[side]?.kind);
}
function pointAction(pt) {
    return null == pt.q?.['$action'] ? '' : String(pt.q['$action']);
}
// An endpoint's links to files, then those that open an upload session in a dialect given.
function slotLinks(pt, sessions = []) {
    const links = (Array.isArray(pt?.bn?.link) ? pt.bn.link : []).filter((link) => 'string' === typeof link?.url && '' !== link.url && 'string' === typeof link.slot &&
        SLOT_WAYS.includes(link.dir) &&
        (null == link.session || ('write' === link.dir && sessions.includes(link.session))));
    return sessionsLast(links, (link) => link);
}
function sessionsLast(all, link) {
    return [...all.filter((one) => null == link(one).session), ...all.filter((one) => null != link(one).session)];
}
// In the order a slot takes them: an action can always be asked for another link.
function linkingPoints(entity, sessions) {
    const rank = (at) => '' !== at.action ? 0 : 'load' === at.op ? 1 : 'create' === at.op ? 2 : 3;
    return CANON_OP_ORDER.filter((op) => false !== entity?.op?.[op]?.active)
        .flatMap((op) => (0, jostraca_1.each)(entity?.op?.[op]?.points || [])
        .filter((pt) => false !== pt?.a && 0 < slotLinks(pt, sessions).length)
        .map((pt) => ({ op, action: pointAction(pt), pt })))
        .sort((a, b) => rank(a) - rank(b));
}
// A slot is an action whose active points answer or take bytes; the entity's
// own bytes, by its plain load, are the unnamed slot ''. In the ways `links`
// names, it is also what an answer links to: the file, else an upload session.
function entitySlots(entity, opts = {}) {
    const slots = {};
    for (const pt of binaryPoints(entity, 'load', 'rs')) {
        const action = pointAction(pt);
        slots[action] = slots[action] || { name: action, action };
        slots[action].read = 'load';
    }
    for (const opname of SLOT_WRITERS) {
        for (const pt of binaryPoints(entity, opname, 'rb')) {
            const action = pointAction(pt);
            if ('' === action && null == slots['']) {
                continue;
            }
            slots[action] = slots[action] || { name: action, action };
            slots[action].write = slots[action].write || opname;
        }
    }
    const ways = opts.links ?? [];
    const linking = 0 === ways.length ? [] : linkingPoints(entity, opts.sessions).flatMap(({ op, action, pt }) => slotLinks(pt, opts.sessions).filter((link) => ways.includes(link.dir)).map((link) => ({ op, action, link })));
    for (const { op, action, link } of sessionsLast(linking, (one) => one.link)) {
        const { slot, dir, session } = link;
        const held = slots[slot] = slots[slot] || { name: slot, action: slot };
        const max = 'write' === dir ? slotBound(entity, held, ['write']) : undefined;
        Object.assign(held, null == max ? {} : { max }, { link: { [dir]: { op, action }, ...held.link } });
        const taken = held.link[dir];
        if (null != session && op === taken.op && action === taken.action) {
            taken.session = [...new Set([...(taken.session ?? []), session])];
        }
    }
    return Object.keys(slots).sort().map((key) => slots[key]);
}
function slotPoints(entity, slot, way) {
    const opname = slot[way];
    return null == opname ? [] : binaryPoints(entity, opname, 'read' === way ? 'rs' : 'rb')
        .filter((pt) => slot.action === pointAction(pt));
}
function slotLinkPoints(entity, slot, way) {
    const link = slot.link?.[way];
    return null == link ? [] : linkingPoints(entity, link.session)
        .filter((at) => link.op === at.op && link.action === at.action && 0 < linksTo(at.pt, slot, way).length)
        .map((at) => at.pt);
}
function linksTo(pt, slot, way) {
    return slotLinks(pt, slot.link?.[way]?.session).filter((one) => slot.name === one.slot && way === one.dir);
}
// What the model says of the link that a slot's bytes move by, one way.
function linkFact(entity, slot, way) {
    return sessionsLast(slotLinkPoints(entity, slot, way).flatMap((pt) => linksTo(pt, slot, way)), (link) => link)[0];
}
// The operation that moves a slot's bytes one way, else the one that hands out its link.
function slotCall(entity, slot, way) {
    return null != slot[way] ? { op: slot[way], points: slotPoints(entity, slot, way) } :
        { op: slot.link?.[way]?.op, points: slotLinkPoints(entity, slot, way) };
}
function slotBound(entity, slot, ways) {
    return leastBound(ways.flatMap((way) => slotPoints(entity, slot, way)));
}
function leastBound(points) {
    const bounds = points.map((pt) => pt?.bn?.max).filter((max) => Number.isSafeInteger(max) && 0 <= max);
    return 0 === bounds.length ? undefined : Math.min(...bounds);
}
// The media types a slot's points declare, or its links, and the smallest size
// bound the definition gave the points (`bn.max`).
function slotMedia(entity, slot) {
    const out = {};
    for (const [way, side] of [['read', 'rs'], ['write', 'rb']]) {
        const { points } = slotCall(entity, slot, way);
        const media = null != slot[way] ? points.map((pt) => pt[side].media) :
            points.flatMap((pt) => linksTo(pt, slot, way)).map((one) => one.media);
        const stated = media.find((one) => 'string' === typeof one);
        if (null != stated) {
            out[way] = stated;
        }
    }
    const max = slotBound(entity, slot, SLOT_WAYS);
    if (null != max) {
        out.max = max;
    }
    return out;
}
function activeEntities(model) {
    return (0, jostraca_1.each)((0, apidef_1.getModelPath)(model, `main.${apidef_1.KIT}.entity`, { required: false }) || {});
}
function activePoints(entity) {
    return (0, jostraca_1.each)(entity?.op || {}).flatMap((op) => (0, jostraca_1.each)(op?.points || []).filter((pt) => false !== pt?.a));
}
// The body codecs a model's active points need: a request of each kind
// besides JSON, the form that a link takes its file in, and a raw response.
function modelCodecs(model, opts = {}) {
    const out = { form: false, multipart: false, raw: false, slots: false };
    activeEntities(model).forEach((entity) => {
        if (0 < entitySlots(entity, opts).length) {
            out.slots = true;
        }
        activePoints(entity).forEach((pt) => {
            if ('form' === pt?.rb?.kind)
                out.form = true;
            if ('multipart' === pt?.rb?.kind)
                out.multipart = true;
            if ('raw' === pt?.rs?.kind)
                out.raw = true;
        });
        if ((opts.links ?? []).includes('write') && linkingPoints(entity).flatMap(({ pt }) => slotLinks(pt))
            .some((link) => 'write' === link.dir && (null != link.fields || null != link.send?.file))) {
            out.multipart = true;
        }
    });
    return out;
}
// A raw request body needs no codec source: the transport sends it as given.
// A session's raw bodies are its driver's, so they keep no codec suite.
function modelRawBody(model, opts = {}) {
    return activeEntities(model).some((entity) => {
        const session = null != entitySession(entity, opts);
        return activePoints(entity)
            .some((pt) => ('raw' === pt?.rb?.kind && !session) || 'raw' === pt?.rs?.kind);
    });
}
// Why a clean suite sweeps no body of bytes, '' where a write sends one, and why it sweeps no
// answer; `raw` names the operations whose answer to a plain call is text or bytes.
function cleanSkips(model) {
    const named = (takes) => activeEntities(model).flatMap((entity) => Object.keys(entity.op || {}).sort()
        .filter((opname) => (0, jostraca_1.each)(entity.op[opname]?.points || [])
        .some((pt) => false !== pt?.a && takes(opname, pt)))
        .map((opname) => entity.name + '.' + opname));
    const listed = (names) => 1 < names.length ?
        names.slice(0, -1).join(', ') + ' and ' + names[names.length - 1] : names.join('');
    const sends = (pt) => 'raw' === pt.rb?.kind && true === pt.rb.binary;
    const writes = named((opname, pt) => SLOT_WRITERS.includes(opname) && sends(pt));
    const declares = named((opname, pt) => !SLOT_WRITERS.includes(opname) && sends(pt));
    const raw = named((_, pt) => '' === pointAction(pt) && 'raw' === pt.rs?.kind);
    return {
        body: 0 < writes.length ? '' : 0 === declares.length ?
            'no operation of this SDK sends a binary body; nothing to sweep' :
            'no write of this SDK sends a binary body, which ' + listed(declares) + ' declare' +
                (1 < declares.length ? '' : 's') + '; nothing to sweep',
        raw,
        answer: 'no operation of this SDK that answers JSON completes against a plain 200' +
            (0 === raw.length ? '' :
                ', and ' + listed(raw) + ' answer' + (1 < raw.length ? '' : 's') + ' text or bytes') +
            '; nothing to sweep',
    };
}
// An operation's plain endpoint that is the entity's own, else its first action's.
function ownRoute(op, opname) {
    const points = (0, jostraca_1.each)(op?.points || [])
        .filter((pt) => false !== pt?.a && null != pt?.o && '' !== pt.o);
    const plain = points.filter((pt) => '' === pointAction(pt));
    return 0 < plain.length ? ownPoint(plain, 'create' === opname) : points[0];
}
// The path of the entity's first plain operation, else of its first action.
function entityPath(entity) {
    const routes = CANON_OP_ORDER.map((op) => ownRoute(entity?.op?.[op], op)).filter((pt) => null != pt);
    return String((routes.find((pt) => '' === pointAction(pt)) ?? routes[0])?.o ?? '');
}
const PLACEHOLDER_ROUTE = { path: '/api/resource/{id}', method: 'GET', param: 'id' };
// A direct() example's route, with one placeholder named as its path names it
// (`{boxId}`, not the segment's `id`): unmodelled, else an entity's, else a stand-in.
function directRoute(model) {
    const entity = model?.main?.[apidef_1.KIT]?.entity || {};
    const active = Object.keys(entity).sort().map((key) => entity[key])
        .filter((ent) => null != ent && 'object' === typeof ent && false !== ent.active);
    const named = (path) => [...path.matchAll(/\{([^{}/]+)\}/g)].map((m) => m[1]);
    const route = (pt) => null != pt && 'string' === typeof pt.o && 1 === named(pt.o).length ?
        { path: pt.o, method: String(pt.m || 'GET').toUpperCase(), param: named(pt.o)[0] } : null;
    const first = (points) => points.map(route).find((r) => null != r) ?? null;
    for (const ent of active) {
        for (const opname of Object.keys(ent.op || {}).sort()) {
            if (!CANON_OP_ORDER.includes(opname)) {
                const found = first((0, jostraca_1.each)(ent.op[opname]?.points || []));
                if (null != found)
                    return found;
            }
        }
    }
    for (const ent of active) {
        for (const opname of CANON_OP_ORDER) {
            const found = null == ent.op?.[opname] ? null : first(selectablePoints(ent.op[opname]));
            if (null != found)
                return found;
        }
    }
    return PLACEHOLDER_ROUTE;
}
// The endpoint of one record goes first, or, for a create, the one of the list.
function ownPoint(points, creates = false) {
    let best = points[0];
    for (const pt of points) {
        if (null == pt || null == pt.s || null == best || null == best.s) {
            continue;
        }
        const ptterm = (0, pointPath_1.pointTerminalParam)(pt);
        const bestterm = (0, pointPath_1.pointTerminalParam)(best);
        if (ptterm !== bestterm ?
            creates !== ptterm : (0, pointPath_1.pointSegments)(pt).length < (0, pointPath_1.pointSegments)(best).length) {
            best = pt;
        }
    }
    return best;
}
// Whether these points are one route, chosen by different query arguments,
// rather than routes to different resources.
function samePath(points) {
    const first = (0, pointPath_1.pointPathKey)(points[0]);
    return points.every((pt) => first === (0, pointPath_1.pointPathKey)(pt));
}
// The rule makePoint applies to a call without an action: only a point
// without one, one the call fills, and one that does not answer bytes.
function opReachable(op, given) {
    const points = op && op.points ? (0, jostraca_1.each)(op.points) : [];
    const have = new Set(given);
    const fills = (pt) => (0, pointPath_1.pointPlaceholders)(pt).every((name) => have.has(name));
    return points.some((pt) => null == (pt && pt.q && pt.q['$action']) && fills(pt) &&
        !answersBytes(pt));
}
// A file flow's step calls the point its content names: a slot's through the
// handle, a field's or a body's by its action. '' is the plain point.
function opPointAt(op, given, action) {
    const points = op && op.points ? (0, jostraca_1.each)(op.points) : [];
    const have = new Set(given);
    return points.find((pt) => false !== pt?.a && action === pointAction(pt) &&
        (0, pointPath_1.pointPlaceholders)(pt).every((name) => have.has(name)));
}
// The point of a step's action that moves its file, even where the step gives less than its path.
function filePointAt(op, given, file) {
    const action = String(file.action ?? '');
    const moves = (pt) => 'field' === file.via ?
        (pt?.rb?.fields ?? []).some((field) => file.field === field?.name && true === field.binary) :
        'raw' === ('get' === file.dir ? pt?.rs : pt?.rb)?.kind;
    const points = null == file.dir ? [] : (op?.points ? (0, jostraca_1.each)(op.points) : [])
        .filter((pt) => false !== pt?.a && action === pointAction(pt) && moves(pt));
    return opPointAt({ points }, given, action) ?? points[0] ?? opPointAt(op, given, action);
}
function opReachableAt(op, given, action) {
    return null != opPointAt(op, given, action);
}
// Whether that plain call answers a record, and not a page of text or a file.
function opReadsRecord(op, given) {
    return opReachable(op, given) && 'raw' !== opPointAt(op, given, '')?.rs?.kind;
}
// An operation's first plain route, when its path is all a call needs to reach it.
function routePoint(op) {
    const pt = selectablePoints(op).find((p) => null == p?.q?.['$action'] && !answersBytes(p));
    const params = pt?.g?.params ? (0, jostraca_1.each)(pt.g.params) : [];
    const query = pt?.g?.query ? (0, jostraca_1.each)(pt.g.query) : [];
    return null == pt || (0, graphqlPoint_1.pointIsGraphql)(pt) || query.some((q) => mustGive(pt, q)) ||
        (0, pointPath_1.pointPlaceholders)(pt).some((n) => !params.some((p) => n === p?.n)) ? null : pt;
}
// The path parameters of an operation's first plain route, each with a test
// value that a URL shows, when its path is all a call needs to reach it.
function routeParams(op) {
    const pt = routePoint(op);
    const params = pt?.g?.params ? (0, jostraca_1.each)(pt.g.params) : [];
    if (null == pt) {
        return [];
    }
    return params.filter((p) => null != p?.n).map((p, i) => {
        const key = (0, canonType_1.canonScalarKey)(p.t);
        return {
            name: p.n, type: p.t,
            value: 'INTEGER' === key || 'NUMBER' === key ? 101 + i : 'route' + (101 + i),
        };
    });
}
// What a call gives beside those path parameters to reach that route, and which of it names
// another route's parameter: the SDK takes that one, unless the data names this one's too.
function routeCall(op) {
    const pt = routePoint(op);
    const others = selectablePoints(op).filter((other) => pt !== other);
    const path = null == pt ? [] : (0, pointPath_1.pointPlaceholders)(pt);
    const names = 0 === others.length ? [] :
        ((0, sentArg_1.pointSelect)(pt)?.exist ?? []).filter((name) => !path.includes(name));
    return {
        rest: names.map((name) => ({ name, value: sampleValue(pt, name) })),
        rivals: names.filter((name) => others.some((other) => (0, pointPath_1.pointPlaceholders)(other).includes(name))),
    };
}
// A value a test gives an argument, by the type its endpoint declares, or a body's field.
function sampleValue(pt, name) {
    const arg = Object.values(activeArgs(pt?.g)).flat().find((a) => name === a.n);
    const key = (0, canonType_1.canonScalarKey)(arg?.t);
    return 'INTEGER' === key || 'NUMBER' === key ? 1 : 'BOOLEAN' === key ? 'true' : 'x01';
}
// The path of the route routeParams describes, as the API names its
// placeholders, when a direct() call of it fills each from those parameters
// under the model's names: no other of them stands for the same placeholder
// on any point of the model. Else ''.
function routeDirectPath(model, op) {
    const pt = routePoint(op);
    const params = (pt?.g?.params ? (0, jostraca_1.each)(pt.g.params) : []).filter((p) => null != p?.n);
    if (null == pt || 'string' !== typeof pt.o || 0 === params.length) {
        return '';
    }
    const given = new Set(params.map((p) => String(p.n)));
    const stands = new Map();
    for (const ent of (0, jostraca_1.each)(entityCollection(model))) {
        for (const o of (0, jostraca_1.each)(ent?.op || {})) {
            for (const point of (0, jostraca_1.each)(o?.points || [])) {
                for (const p of (0, jostraca_1.each)(point?.g?.params || [])) {
                    if (null != p?.n && null != p?.or) {
                        stands.set(String(p.or), (stands.get(String(p.or)) || new Set()).add(String(p.n)));
                    }
                }
            }
        }
    }
    const wire = (p) => String(p.or ?? p.n);
    const placeholders = [...pt.o.matchAll(/\{([^{}/]+)\}/g)].map((m) => m[1]);
    return placeholders.every((name) => params.some((p) => name === wire(p))) &&
        params.every((p) => [...(stands.get(wire(p)) || [])]
            .every((n) => n === String(p.n) || !given.has(n))) ? pt.o : '';
}
// A point whose response is bytes is read through its slot's handle: a plain
// call of it is refused.
function answersBytes(pt) {
    return 'raw' === pt?.rs?.kind && true === pt?.rs?.binary;
}
function opNeedsHandle(op) {
    const points = selectablePoints(op);
    return 0 < points.length && points.every(answersBytes);
}
function opNeedsAction(op) {
    const points = op && op.points ? (0, jostraca_1.each)(op.points) : [];
    return 0 < points.length &&
        points.every((pt) => null != (pt && pt.q && pt.q['$action']));
}
// The points a call can select: an action's only where every point is one.
function selectablePoints(op) {
    const points = op && op.points ? (0, jostraca_1.each)(op.points) : [];
    const canonical = points.filter((pt) => null == (pt && pt.q && pt.q['$action']));
    return 0 < canonical.length ? canonical : points;
}
// The plugin that speaks each session dialect, its name in prose, and whether an entity can be one.
const SESSION_DIALECT = new Map([
    ['tus', { plugin: 'session-tus', name: '`tus` 1.0.0', entity: true }],
    ['ietf', { plugin: 'session-rufh', name: 'the IETF draft "Resumable Uploads for HTTP"', entity: true }],
    ['graph', { plugin: 'session-graph', name: 'Microsoft Graph' }],
    ['google', { plugin: 'session-google', name: 'Google' }],
]);
exports.SESSION_DIALECT = SESSION_DIALECT;
// The dialect of an entity whose session names an operation that takes a part, and no append.
const PARTS = 'parts';
const PARTS_PLUGIN = 'session-parts';
exports.PARTS_PLUGIN = PARTS_PLUGIN;
// Whether a target's SDK ships a plugin, which names its source there by target.
function shipsPlugin(plugin, target) {
    const def = plugin?.def ?? {};
    return 0 === Object.keys(def).length || null != def[target?.origname || target?.name];
}
// What a target's entities and handles do with a file: a session counts where its plugin has a source.
function linkedSlotOptions(model, target) {
    const plugins = (0, apidef_1.getModelPath)(model, `main.${apidef_1.KIT}.feature.binary.plugin`, { required: false, only_active: false }) || {};
    const ships = (plugin) => null != plugins[plugin] && shipsPlugin(plugins[plugin], target);
    return {
        links: SLOT_WAYS,
        sessions: [...SESSION_DIALECT].filter(([, { plugin }]) => ships(plugin)).map(([dialect]) => dialect),
        ...(ships(PARTS_PLUGIN) ? { parts: entityCollection(model) } : {}),
    };
}
function entitySession(entity, opts = {}) {
    const session = entity?.session;
    const ops = entity?.op || {};
    if (null == session || false === session.active) {
        return undefined;
    }
    if (PARTS === session.dialect) {
        return null == opts.parts ? undefined : resolveParts(entity, opts.parts).session;
    }
    if (true !== SESSION_DIALECT.get(session.dialect)?.entity || null == ops[session.append]) {
        return undefined;
    }
    const offset = 'string' === typeof session.offset && null != ops[session.offset] ?
        session.offset : 'load';
    return { dialect: session.dialect, append: session.append, offset };
}
// The operations that a session in parts names, and those without which nothing is sent.
const SESSION_OPS = ['part', 'complete', 'abort', 'held'];
exports.SESSION_OPS = SESSION_OPS;
const SENDS = ['part', 'complete'];
function isParts(session) {
    return PARTS === session.dialect;
}
// The session with each operation resolved, else what keeps the entity from being one: a part or
// a completion that the model lacks or has switched off, or a part that takes no bytes.
function resolveParts(entity, entities) {
    const { session } = entity;
    const off = [];
    const ops = {};
    let limit;
    for (const name of SESSION_OPS.filter((one) => 'part' === one || null != session[one])) {
        const named = session[name] ?? {};
        const owner = sessionOwner(entity, entities, named);
        const points = sessionPoints(owner, named);
        const bytes = partBytes(points, named.op);
        if (0 === points.length || ('part' === name && null == bytes)) {
            if (SENDS.includes(name)) {
                off.push((named.entity ?? entity.name) + '.' + (named.op ?? name) +
                    (null == named.action ? '' : ':' + named.action));
            }
            continue;
        }
        ops[name] = sessionOp(entity, owner, named, points);
        if ('part' === name) {
            Object.assign(ops.part, null == named.first ? {} : { first: named.first }, { bytes });
            limit = leastBound(points);
        }
        if ('complete' === name && null != named.list) {
            ops.complete.list = named.list;
            Object.assign(ops.complete, null == named.item ? {} :
                { item: 'string' === typeof named.item ? named.item : ownEntries(named.item) });
        }
    }
    if (0 < off.length) {
        return { off };
    }
    const size = ownEntries(session.size);
    if (null != limit) {
        size.max = Math.min(limit, size.max ?? limit);
    }
    return {
        off,
        session: {
            dialect: PARTS, ...ops,
            ...(0 === Object.keys(size).length ? {} : { size }),
            ...(null == session.slot ? {} : { slot: ownEntries(session.slot) }),
            ...(0 === sessionPoints(entity, { op: 'load' }).length ? {} : { loads: true }),
        },
    };
}
function sessionOwner(entity, entities, { entity: name }) {
    return null == name || entity.name === name ? entity :
        Object.values(entities ?? {}).find((one) => name === one?.name);
}
// Its own key never goes to another entity, where the name means that one's.
function sessionOp(entity, owner, { op, action, fields: values, list }, points) {
    const fields = ownEntries(values);
    const own = owner === entity ? [] : [entity.id?.name ?? 'id'];
    const args = [...new Set([...points.flatMap(pointArgs).map((arg) => arg.n), ...points.flatMap(bodyOwes)])]
        .filter((name) => null != name && list !== name && null == fields[name] && !own.includes(name));
    const text = Object.keys(fields).filter((name) => COUNTED.test(fields[name]) &&
        'STRING' === (0, canonType_1.canonScalarKey)(inputType(owner, op, points, name)));
    return {
        ...(owner === entity ? {} : { entity: owner.name, accessor: owner.Name }),
        op,
        ...(null == action ? {} : { action }),
        ...(0 === args.length ? {} : { args }),
        ...(0 === Object.keys(fields).length ? {} : { fields }),
        ...(0 === text.length ? {} : { text }),
    };
}
function bodyOwes(pt) {
    const files = (pt.rb?.fields || []).filter((part) => true === part.binary).map((part) => part.name);
    return (bodyRequires(pt) ?? []).filter((name) => !files.includes(name));
}
// The values in braces that are sent as a number where nothing stands around them.
const COUNTED = /^\{(?:number|offset|size)\}$/;
// What a model's node carries beside its own entries.
const MODEL_META = ['index$', 'key$', 'val$'];
exports.MODEL_META = MODEL_META;
function ownEntries(map) {
    return Object.fromEntries(Object.entries(map ?? {}).filter(([key]) => !MODEL_META.includes(key)));
}
// An endpoint's arguments but for the client's own credential.
function pointArgs(pt) {
    return Object.values(activeArgs(pt?.g)).flat().filter((arg) => !(0, sentArg_1.isCredentialArg)(arg));
}
// The active endpoints of an operation that a session names, of its action alone: those that
// take the most of what the session gives, since an operation can have another beside them.
function sessionPoints(owner, { op, action, fields, list }) {
    const has = owner?.op?.[op];
    if (null == has || false === owner.active || false === has.active) {
        return [];
    }
    const points = (0, jostraca_1.each)(has.points || []).filter((pt) => false !== pt?.a && (action ?? '') === pointAction(pt));
    const given = [...Object.keys(ownEntries(fields)), ...(null == list ? [] : [list])];
    const own = owner.fields ? (0, jostraca_1.each)(owner.fields) : [];
    const lacks = points.map((pt) => {
        const takes = [...pointArgs(pt).map((arg) => arg.n), ...bodyFieldNames(pt, own)];
        return given.filter((name) => !takes.includes(name)).length;
    });
    return points.filter((_pt, i) => lacks[i] === Math.min(...lacks));
}
// Marks each endpoint that ends an upload in parts, for the examples: no target decides it.
function completionFacts(entities) {
    const all = Object.values(entities ?? {}).filter((entity) => null != entity);
    const ends = new Set(all.flatMap((entity) => {
        const { dialect, active, complete } = entity.session ?? {};
        return PARTS !== dialect || false === active || null == complete ? [] :
            sessionPoints(sessionOwner(entity, all, complete), complete);
    }));
    all.flatMap((entity) => Object.values(entity.op ?? {})).flatMap((op) => Object.values(op?.points ?? []))
        .forEach((pt) => {
        const { completes, ...fact } = pt?.fact ?? {};
        if (ends.has(pt) !== (true === completes)) {
            pt.fact = ends.has(pt) ? { ...fact, completes: true } : fact;
        }
    });
}
const HASHED = /\{(?:md5|sha\d+)(?::hex)?\}/;
// The plugins of the binary feature that an upload in parts needs.
function partsPlugins({ part, complete }) {
    const texts = [part.fields, complete?.fields, complete?.item]
        .flatMap((one) => 'string' === typeof one ? [one] : Object.values(one ?? {}));
    return [PARTS_PLUGIN, ...('link' === part.bytes.kind ? ['indirect'] : []),
        ...(texts.some((text) => HASHED.test(text)) ? ['digest'] : [])];
}
// What the operations of an upload in parts require of the caller.
function partsRequired(ent, session, entities) {
    return [session.part, session.complete, session.held].flatMap((one) => null == one ? [] : [one])
        .map((one) => {
        const owner = sessionOwner(ent, entities, one);
        return exampleRequired(onlyPoints(owner, one.op, sessionPoints(owner, one)), one.op)
            .filter((it) => one.args?.includes(it.name));
    }).reduce(withMore, []);
}
// A read takes a part by the link it hands out, and never by a body.
function partBytes(points, opname) {
    const takes = points.map((pt) => {
        const body = 'load' === opname ? undefined : pt.rb;
        const files = (body?.fields || []).filter((field) => true === field.binary);
        const link = slotLinks(pt).find(({ dir }) => 'write' === dir);
        return 'raw' === body?.kind && true === body.binary ? { kind: 'raw' } :
            'multipart' === body?.kind && 1 === files.length ? { kind: 'form', field: files[0].name } :
                null == link ? undefined : { kind: 'link', slot: link.slot };
    });
    return takes.find((one) => null != one);
}
// The type the model gives an operation's argument, or else the field of its body.
function inputType(ent, opname, points, name) {
    const arg = points.flatMap(pointArgs).find((one) => name === one.n);
    const field = (0, jostraca_1.each)(ent.fields || {}).find((one) => name === one?.n);
    return arg?.t ?? field?.op?.[opname]?.type ?? field?.t;
}
// The sessions in parts that an active target could send, but for what the model has switched off.
function sessionsOff(model) {
    const targets = Object.values((0, apidef_1.getModelPath)(model, `main.${apidef_1.KIT}.target`, { required: false }) || {});
    const parts = targets.map((target) => linkedSlotOptions(model, target).parts).find((one) => null != one);
    return null == parts ? [] : activeEntities(model)
        .filter(({ session }) => PARTS === session?.dialect && false !== session.active)
        .map((entity) => ({ entity: entity.name, off: resolveParts(entity, parts).off }))
        .filter(({ off }) => 0 < off.length);
}
function warnSessionsOff(model, log) {
    const found = sessionsOff(model);
    if (0 < found.length && log?.warn) {
        log.warn({
            point: 'entity-session-off', sessions: found,
            note: 'upload session(s) in parts that the SDK does not send, because the model has switched off the ' +
                'operation that takes a part or completes the upload, or its entity, or has none that takes the bytes: ' +
                found.map(({ entity, off }) => `${entity} (${off.join(', ')})`).join('; ') +
                '. The entity has its own operations alone. Switch the operation on again, or name another in ' +
                'the guide (.sdk/model/guide/guide.aontu) under entity: <name>: session',
        });
    }
    return found;
}
// A point's arguments by kind, less those the model switches off (`a: false`).
function activeArgs(g) {
    const out = {};
    for (const kind of Object.keys(g || {})) {
        const args = Array.isArray(g[kind]) ? g[kind] : Object.values(g[kind] || {});
        out[kind] = args.filter((arg) => null != arg && false !== arg.a);
    }
    return out;
}
function mustGive(pt, p) {
    return false !== p?.r && (0, sentArg_1.isCallerArg)(pt, p);
}
function pointRequires(pt) {
    const g = activeArgs(pt?.g);
    const params = [...(g.params || []), ...(g.query || [])];
    return params.filter((p) => p && null != p.n && mustGive(pt, p)).map((p) => p.n);
}
const ANY = '`$ANY`';
const STRING = '`$STRING`';
const BINARY = '`$BINARY`';
function unionType(have, type) {
    if (null == type || null == have) {
        return null == have ? type : have;
    }
    const members = Array.isArray(have) && 'ONE' === (0, canonType_1.canonKey)(have[0]) ? have[1] : [have];
    const key = JSON.stringify(type);
    if (members.some((m) => JSON.stringify(m) === key)) {
        return have;
    }
    return ['`$ONE`', [...members, type]];
}
// Each required only where every point requires it, and never the client's own
// credential. Typed adds `requiredBy` and a union of differing types.
function mergeParams(points, typed) {
    // Keyed by parameter name, which may be `__proto__`.
    const seen = Object.create(null);
    const requiredOnAll = Object.create(null);
    const requiredAt = Object.create(null);
    const out = [];
    points.forEach((pt, pointIndex) => {
        // Path AND query: a path-param-only read misses e.g. GET /result?trace_id=,
        // which has no path param at all but still addresses one record.
        const g = activeArgs(pt?.g);
        const pathParams = g.params || [];
        const queryParams = g.query || [];
        const params = [...pathParams, ...queryParams];
        const requiredHere = Object.create(null);
        params.forEach((p) => {
            if (p && null != p.n) {
                // A route parameter stays required beside an optional query
                // parameter of the same name: the URL cannot be built without it.
                requiredHere[p.n] = true === requiredHere[p.n] || mustGive(pt, p);
                if (!seen[p.n]) {
                    seen[p.n] = { ...p };
                    requiredOnAll[p.n] = 0 === pointIndex;
                    requiredAt[p.n] = [];
                    out.push(seen[p.n]);
                }
                else {
                    seen[p.n].t = typed ? unionType(seen[p.n].t, p.t) : seen[p.n].t;
                    seen[p.n].fact = (0, sentArg_1.isCredentialArg)(p) ? seen[p.n].fact : undefined;
                }
            }
        });
        Object.keys(requiredOnAll).forEach((name) => {
            if (true !== requiredHere[name]) {
                requiredOnAll[name] = false;
            }
            else {
                requiredAt[name].push(pt);
            }
        });
    });
    return out.map((p) => {
        const r = true === requiredOnAll[p.n] && !(0, sentArg_1.isCredentialArg)(p);
        const by = r || !typed ? [] : requiredAt[p.n];
        return 0 < by.length ? { ...p, r, requiredBy: by.map(pointRoute) } : { ...p, r };
    });
}
const CARRIED = ['header', 'cookie'];
// The header and cookie arguments of some points, but for one that carries the client's
// own credential. One the client sends by default is optional.
function carriedItems(points) {
    const carriers = points.map((pt) => {
        const g = activeArgs(pt?.g);
        return { ...pt, g: { params: CARRIED.flatMap((kind) => (g[kind] || [])
                    .filter((arg) => !(0, sentArg_1.isCredentialArg)(arg))
                    .map((arg) => ({ ...arg, k: kind, r: true === arg.r && 'default' !== arg.fact?.sent }))) } };
    });
    return mergeParams(carriers, true)
        .map((arg) => ({ ...paramItem(arg), in: arg.k, wire: String(arg.or ?? arg.n) }));
}
// One for each need, with the operations and actions that have it.
function carriedUses(ent) {
    const found = new Map();
    for (const op of CANON_OP_ORDER) {
        const points = false === ent?.op?.[op]?.active ? [] :
            (0, jostraca_1.each)(ent?.op?.[op]?.points || []).filter((pt) => false !== pt?.a);
        for (const action of new Set(points.map((pt) => pt?.q?.['$action']))) {
            for (const it of carriedItems(points.filter((pt) => action === pt?.q?.['$action']))) {
                const key = JSON.stringify([it.name, it.in, it.wire, it.optional, it.requiredBy]);
                const use = found.get(key) ?? { ...it, uses: [] };
                use.uses.push(null == action ? { op } : { op, action });
                found.set(key, use);
            }
        }
    }
    return [...found.values()].sort((a, b) => a.name < b.name ? -1 : a.name > b.name ? 1 : 0);
}
function actionUses(ent) {
    return CANON_OP_ORDER.flatMap((op) => (false === ent?.op?.[op]?.active ? [] :
        (0, jostraca_1.each)(ent?.op?.[op]?.points || []))
        .filter((pt) => false !== pt?.a && '' !== pointAction(pt))
        .map((pt) => {
        const needs = actionNeeds(ent, op, pt);
        return {
            op,
            action: pointAction(pt),
            route: (0, graphqlPoint_1.pointIsGraphql)(pt) ? String(pt.o ?? '') : pointRoute(pt),
            needs,
            body: null != bodyRequires(pt) ? undefined :
                (0, graphqlPoint_1.graphqlNeeds)(pt).find((v) => '' === v.from)?.type ?? (leavesBody(pt, needs) ? '' : undefined),
            file: answersBytes(pt) || true === pt.rb?.binary ? 'whole' :
                (pt.rb?.fields || []).some((part) => true === part.binary) ? 'part' : undefined,
        };
    })
        .sort((a, b) => a.action < b.action ? -1 : a.action > b.action ? 1 : 0));
}
// The actions that a call asks for by name: one that moves a whole file is called through its slot.
function namedActions(ent) {
    return actionUses(ent).filter((use) => 'whole' !== use.file);
}
// The names that the endpoint's body requires (`br`, or a form's flags), where stated.
function bodyRequires(pt) {
    const parts = (pt.rb?.fields || []).filter((part) => true === part.required)
        .map((part) => part.name);
    return Array.isArray(pt.br) ? pt.br : false === pt.br ? [] : 0 < parts.length ? parts : undefined;
}
function leavesBody(pt, needs) {
    const names = Array.isArray(pt.bf) ? pt.bf : (pt.rb?.fields || []).map((part) => part.name);
    return null == bodyRequires(pt) &&
        (false === pt.bf || names.some((name) => !needs.some((it) => name === it.name)));
}
// What the endpoint requires, each name that chooses it, and the content of a raw body.
function actionNeeds(ent, opname, pt) {
    const own = onlyPoints(ent, opname, [pt]);
    const named = [...new Set([...(0, sentArg_1.pointSelect)(pt)?.exist ?? [], ...bodyRequires(pt) ?? [],
            ...(0, graphqlPoint_1.graphqlNeeds)(pt).map((v) => v.from).filter((from) => '' !== from)])];
    // A body that is one name of the data is an array.
    const list = /^`reqdata\.(\w+)`$/.exec(String(pt.t?.req))?.[1];
    return [
        carriedItems([pt]),
        rawItems(own, opname).map((it) => ({ ...it, optional: false })),
        named.map((name) => ({ name, type: ANY, optional: false })),
    ].reduce(withMore, opRequestShape(own, opname).items)
        .filter((it) => named.includes(it.name) || (!it.optional && !it.credential))
        .map((it) => list === it.name && ANY === it.type ? { ...it, type: '`$ARRAY`' } : it);
}
// Where no parameter is required on every point and the paths differ, the
// entity's own route alone, so that an example reaches a route.
function opParams(op) {
    const points = selectablePoints(op);
    const out = mergeParams(points, false);
    if (1 < points.length && !out.some((p) => p.r) && !samePath(points)) {
        return mergeParams([ownPoint(points, 'create' === op.name)], false);
    }
    return out;
}
function opTypeParams(op) {
    return mergeParams(selectablePoints(op), true);
}
function fieldInOp(field, opname) {
    const fop = field && field.op && field.op[opname];
    return null == fop || fop.active !== false;
}
// Any route of the op takes the param, as an op with no route is taken to.
function opHasParam(op, name) {
    const points = op && op.points ? (0, jostraca_1.each)(op.points) : [];
    return 0 === points.length || points.some((pt) => [...(pt?.g?.params ? (0, jostraca_1.each)(pt.g.params) : []), ...(pt?.g?.query ? (0, jostraca_1.each)(pt.g.query) : [])]
        .some((p) => p && name === p.n));
}
function fieldOptional(field, opname, op) {
    switch (opname) {
        case 'create': {
            const req = field.op?.[opname]?.req;
            return false === ('boolean' === typeof req ? req : field.r);
        }
        case 'update':
        case 'patch':
            return true;
        case 'load':
        case 'remove':
            return 'id' !== field.n || !opHasParam(op, 'id');
        case 'list':
        default:
            return true;
    }
}
// The names a point's request body sends: what it declares (`bf`, or a form's fields),
// every active field where neither is recorded, and never a read-only field.
function bodyFieldNames(pt, fields) {
    if (false === pt.bf || (0, media_1.declaresNoBody)(pt)) {
        return [];
    }
    const readOnly = fields.filter((f) => true === f.ro).map((f) => f.n);
    const declared = Array.isArray(pt.bf) || 0 < (pt.rb?.fields || []).length ? declaredFields(pt, fields) : null;
    const names = null != declared ?
        [...new Set([...declared].flatMap(([name, field]) => [name, field?.n ?? name]))] :
        fields.filter((f) => false !== f.a).map((f) => f.n);
    return names.filter((name) => !readOnly.includes(name));
}
// The record's field for each name a body declares: `bf`, or a form's wire names.
function declaredFields(pt, fields) {
    if ((0, media_1.declaresNoBody)(pt)) {
        return new Map();
    }
    const own = new Map(fields.map((f) => [f.n, f]));
    if (null != pt?.bf) {
        return new Map((pt.bf || []).map((name) => [name, own.get(name)]));
    }
    const reqform = pt?.t?.req;
    const wrapsData = null != reqform && 'object' === typeof reqform &&
        Object.values(reqform).includes('`reqdata`');
    if (wrapsData || !Array.isArray(pt?.rb?.fields)) {
        return null;
    }
    // apidef names a field from the wire name less its punctuation.
    const plain = (name) => name.replace(/[^A-Za-z0-9]/g, '');
    const names = pt.rb.fields.map((f) => f.name);
    const near = (name) => {
        const same = fields.filter((f) => plain(name) === plain(f.n) && !names.includes(f.n));
        return 1 === same.length && 1 === names.filter((n) => plain(name) === plain(n)).length ?
            same[0] : undefined;
    };
    return new Map(names.map((name) => [name, own.get(name) ?? near(name)]));
}
// The names a list, load or remove sends as its body.
const BODY_METHODS = ['POST', 'PUT', 'PATCH', 'DELETE'];
function matchBodyFields(opname, pt) {
    return 'Match' === OP_SUFFIX[opname] && BODY_METHODS.includes(String(pt?.m).toUpperCase()) &&
        Array.isArray(pt.bf) && 0 < pt.bf.length ? [...pt.bf] : undefined;
}
// Most APIs take no body with a DELETE, so one goes out only where the call gives a field
// of it, as on a point that declares none.
function bodyIfGiven(opname, pt) {
    return null == pt?.rb && 'DELETE' === String(pt?.m).toUpperCase() && null != matchBodyFields(opname, pt);
}
// A type requires none of them, as when the model did not say which a body does. A record
// field types a list's answer, not its body, unless it records a type for the list.
function matchBodyItems(ent, opname, points = selectablePoints(ent?.op?.[opname])) {
    const fields = new Map((ent?.fields ? (0, jostraca_1.each)(ent.fields) : []).map((f) => [f.n, f]));
    const sent = new Set(points.flatMap((pt) => matchBodyFields(opname, pt) ?? []));
    return [...sent].map((name) => ({ name, field: fields.get(name) }))
        .filter(({ field }) => null == field || (false !== field.a && fieldInOp(field, opname)))
        .map(({ name, field }) => neededBy(points, {
        name,
        type: field?.op?.[opname]?.type ?? ('list' === opname ? null : field?.t) ?? ANY,
        optional: true,
        in: 'body',
    }));
}
// The item with the endpoints whose own body requires it.
function neededBy(points, item) {
    const by = points.filter((pt) => bodyRequires(pt)?.includes(item.name));
    return 0 === by.length ? item : { ...item, requiredBy: by.map(pointRoute) };
}
// The shape of each action of an op with a plain route beside them. The model names what
// an action's body holds and requires, not its types: a record field of the same name types
// the record alone.
function actionShapes(ent, opname) {
    const op = ent?.op?.[opname];
    if (opNeedsAction(op)) {
        return [];
    }
    const fields = ent?.fields ? (0, jostraca_1.each)(ent.fields) : [];
    const own = new Map(fields.map((f) => [f.n, f]));
    return [...new Set(opActions(op).map((a) => a.action))].map((action) => {
        const points = (0, jostraca_1.each)(op.points).filter((pt) => action === String(pt?.q?.['$action']));
        const body = new Map(points.flatMap((pt) => 'Data' === OP_SUFFIX[opname] ?
            [...declaredFields(pt, fields) ?? []] :
            (matchBodyFields(opname, pt) ?? []).map((name) => [name, own.get(name)])));
        const sent = [...body]
            .filter(([_name, field]) => null == field || (false !== field.a && fieldInOp(field, opname)))
            .map(([name]) => neededBy(points, { name, type: ANY, optional: true, in: 'body' }));
        return {
            action,
            items: [sent, carriedItems(points)].reduce(withMore, mergeParams(points, true).map(paramItem)),
            raw: 'Data' === OP_SUFFIX[opname] && points.some((pt) => 'raw' === pt?.rb?.kind),
        };
    });
}
// A body the definition does not name assumes the record's fields, none of them
// required. A name is `required` as every body of the operation has it, `needed` as this one.
function bodyMembers(pt, opname, fields) {
    const named = declaredFields(pt, fields);
    const described = null != pt?.co || null != pt?.rb;
    const says = null == named ? !described : null == pt.q?.['$action'];
    const out = new Map();
    if (null == named && (0, graphqlPoint_1.pointIsGraphql)(pt) && !(0, graphqlPoint_1.recordFillsInput)(pt)) {
        return out;
    }
    ;
    (named ?? new Map(fields.map((f) => [f.n, f]))).forEach((field, name) => {
        if (null == field || (false !== field.a && true !== field.ro && fieldInOp(field, opname))) {
            const required = says && null != field && !fieldOptional(field, opname, null);
            out.set(name, {
                field, required, needed: bodyRequires(pt)?.includes(name) ?? required,
                assumed: null == named && described,
            });
        }
    });
    return out;
}
function isFilePart(pt, name) {
    return 'multipart' === pt?.rb?.kind && (pt.rb.fields || [])
        .some((part) => name === part.name && true === part.binary && true !== part.list);
}
// What a type gives a name of the body: file content where every endpoint sends it as a
// file, and either that or its field's text where one of them sends a text.
function bodyType(name, field, points) {
    const files = points.filter((pt) => isFilePart(pt, name)).length;
    return 0 === files || 'STRING' !== (0, canonType_1.canonScalarKey)(field.t) ? field.t :
        files === points.length && !Array.isArray(field.t) ? BINARY : unionType(field.t, BINARY);
}
// In the record's order, each required only where every endpoint sends and requires it. A
// type goes by the operation's rule: a call that compiled before still does.
function bodyItems(op, opname, fields, typed) {
    const selectable = selectablePoints(op);
    const points = 0 < selectable.length ? selectable : [{}];
    const bodies = points.map((pt) => bodyMembers(pt, opname, fields));
    const found = new Map();
    bodies.forEach((body) => body.forEach((member, name) => found.set(name, found.get(name) ?? member.field)));
    const place = new Map(fields.map((f, i) => [f, i]));
    const at = (field) => place.get(field) ?? fields.length;
    return [...found]
        .sort(([aname, a], [bname, b]) => at(a) - at(b) || (aname < bname ? -1 : 1))
        .map(([name, field]) => {
        const having = (key) => points.filter((_pt, i) => true === bodies[i].get(name)?.[key]);
        const by = having('needed');
        const item = {
            name, optional: (typed ? having('required') : by).length < points.length,
            type: null == field ? ANY : !typed ? field.t :
                bodyType(name, field, points.filter((_pt, i) => bodies[i].has(name))),
        };
        if (item.optional && 0 < by.length) {
            item.requiredBy = by.map(pointRoute);
        }
        if (bodies.every((body) => false !== body.get(name)?.assumed)) {
            item.assumed = true;
        }
        return item;
    });
}
// Encoded as on the wire, so that no target's comment reads an escape in it.
function pointRoute(pt) {
    return (null == pt?.m ? '' : String(pt.m).toUpperCase() + ' ') +
        String(pt?.o ?? '').replace(/[\\#"]/g, (c) => '%' + c.charCodeAt(0).toString(16).toUpperCase());
}
// The ordered request-payload members for an entity op, with each member's
// required/optional decision baked in. `fromParams` records whether the op's
// declared params were used (true) or the entity-field fallback (false).
function opRequestShape(ent, opname) {
    return requestShape(ent, opname, false);
}
// The content of a raw body, under the name the runtime reads it by.
function rawItems(ent, opname) {
    const rb = 'Data' === OP_SUFFIX[opname] ? (0, media_1.opRawBody)(ent?.op?.[opname]) : undefined;
    return null == rb ? [] :
        [{ name: media_1.RAW_BODY, type: true === rb.binary ? BINARY : STRING, optional: true }];
}
// The names a call of the operation sends, less those the model only assumes.
function opTakes(ent, opname) {
    const op = ent?.op?.[opname];
    const body = 'Data' === OP_SUFFIX[opname] ?
        bodyItems(op, opname, ent.fields ? (0, jostraca_1.each)(ent.fields) : [], true)
            .filter((it) => !it.assumed) : matchBodyItems(ent, opname);
    return [...opTypeParams(op).map(paramItem), ...body, ...carriedItems(selectablePoints(op))]
        .map((it) => it.name);
}
// The type of an operation's request: opRequestShape's members in its order,
// each as every route decides it, then what else a route takes, so an added
// member never moves one a positional initializer sets.
function opTypeShape(ent, opname) {
    const typed = requestShape(ent, opname, true);
    const shape = declaresCredential(ent?.op?.[opname]) ? typed : opRequestShape(ent, opname);
    const param = Object.create(null);
    typed.items.forEach((it) => { param[it.name] = it; });
    const body = matchBodyItems(ent, opname);
    const own = shape.items.map((it) => param[it.name] ?? it);
    const points = selectablePoints(ent?.op?.[opname]);
    const items = [
        typed.items,
        body,
        carriedItems(points),
        rawItems(ent, opname),
    ].reduce(withMore, shape.fromParams ? own : own.map((it) => eitherType(it, body)));
    return {
        items,
        fromParams: shape.fromParams,
        actions: actionShapes(ent, opname),
        open: ['create', 'update', 'patch'].includes(opname) && points.some(media_1.openBody),
        closed: 0 === items.length && 0 < points.length && points.every(graphqlPoint_1.pointIsGraphql) &&
            0 === opActions(ent.op[opname]).length,
    };
}
// Where every route requires the client's own credential in the query, the type keeps
// the order it had when a call had to give that.
function declaresCredential(op) {
    const points = selectablePoints(op);
    return 0 < points.length && points.every((pt) => (activeArgs(pt?.g).query || []).some((q) => false !== q.r && (0, sentArg_1.isCredentialArg)(q)));
}
function withMore(items, more) {
    const have = new Set(items.map((it) => it.name));
    return items.concat(more.filter((it) => !have.has(it.name)));
}
function eitherType(it, body) {
    const sent = body.find((b) => it.name === b.name);
    return null == sent ? it :
        { ...it, type: [it.type, sent.type].includes(ANY) ? ANY : unionType(it.type, sent.type) };
}
function paramItem(p) {
    const item = { name: p.n, type: p.t, optional: false === p.r };
    if (null != p.requiredBy) {
        item.requiredBy = p.requiredBy;
    }
    if ((0, sentArg_1.isCredentialArg)(p)) {
        item.credential = true;
    }
    return item;
}
function requestShape(ent, opname, typed) {
    const op = ent && ent.op ? ent.op[opname] : null;
    if (null == op) {
        return { items: [], fromParams: false };
    }
    const isbodyop = 'create' === opname || 'update' === opname || 'patch' === opname;
    const paramItems = (typed ? opTypeParams(op) : opParams(op)).map(paramItem);
    const fields = ent.fields ? (0, jostraca_1.each)(ent.fields) : [];
    if (isbodyop) {
        const paramNames = new Set(paramItems.map((p) => p.name));
        return {
            items: paramItems.concat(bodyItems(op, opname, fields, typed)
                .filter((it) => !paramNames.has(it.name))),
            fromParams: false,
        };
    }
    const points = selectablePoints(op);
    const argumentsAlone = 0 < points.length &&
        points.every((pt) => (0, graphqlPoint_1.pointIsGraphql)(pt) && (null != pt.bf || !(0, graphqlPoint_1.recordFillsInput)(pt)));
    if (0 < paramItems.length || argumentsAlone) {
        return { items: paramItems, fromParams: true };
    }
    return {
        items: fields
            .filter((f) => false !== f.a && fieldInOp(f, opname))
            .map((f) => ({ name: f.n, type: f.t, optional: fieldOptional(f, opname, op) })),
        fromParams: false,
    };
}
function onlyPoints(ent, opname, points) {
    return { ...ent, op: { ...ent.op, [opname]: { ...ent.op[opname], points } } };
}
function pointRequestShape(ent, opname, pt) {
    return opRequestShape(onlyPoints(ent, opname, [pt]), opname);
}
// The entity as an example calls an operation of it: without the endpoints that end an
// upload in parts, where the operation has others.
function exampleView(ent, opname) {
    const points = selectablePoints(ent?.op?.[opname]);
    const shown = points.filter((pt) => true !== pt?.fact?.completes);
    return 0 === shown.length || points.length === shown.length ? ent : onlyPoints(ent, opname, shown);
}
function exampleRequired(ent, opname) {
    const { items, pt } = exampleReach(ent, opname);
    const sent = matchBodyItems(ent, opname, [pt]).filter((it) => null != it.requiredBy)
        .map(({ requiredBy: _by, ...it }) => ({ ...it, optional: false }));
    return [sent, carriedItems([pt]).filter((it) => !it.optional)].reduce(withMore, items);
}
// The endpoint an example reaches, picked as selectPoint picks it; where none
// is reached, the endpoint that needs fewest.
function exampleReach(entity, opname) {
    const ent = exampleView(entity, opname);
    const items = opRequestShape(ent, opname).items.filter((it) => !it.optional);
    const points = selectablePoints(ent?.op?.[opname]);
    if (points.length < 2) {
        return { items, pt: points[0] };
    }
    const given = items.map((it) => it.name);
    const reached = points.filter((pt) => pointRequires(pt).every((n) => given.includes(n)));
    if (0 === reached.length) {
        const fewest = points.reduce((a, b) => pointRequires(b).length < pointRequires(a).length ? b : a);
        return {
            items: pointRequestShape(ent, opname, fewest).items.filter((it) => !it.optional),
            pt: fewest,
        };
    }
    const named = (pt) => (activeArgs(pt?.g).params || [])
        .filter((p) => given.includes(p?.n)).length;
    const pt = reached.reduce((a, b) => named(a) < named(b) ? b : a);
    return {
        items: withMore(items, pointRequestShape(ent, opname, pt).items
            .filter((it) => !it.optional)),
        pt,
    };
}
// Whether the plain create that an example shows opens an upload in parts.
function opensUpload(ent) {
    const { pt } = exampleReach(ent, 'create');
    return null != pt && '' === pointAction(pt) && true !== pt.fact?.completes;
}
function entityIdField(ent) {
    if (null == ent) {
        return null;
    }
    const idName = (ent.id && ent.id.field) || 'id';
    const loadItems = opRequestShape(ent, 'load').items;
    if (loadItems.some((it) => it.name === idName)) {
        return idName;
    }
    if (loadItems.some((it) => it.name === 'id')) {
        return 'id';
    }
    // An entity with no load at all is still matched by its id where its
    // remove route names it, as Umbrella's permission is.
    if (null == (ent.op && ent.op.load) &&
        opRequestShape(ent, 'remove').items.some((it) => it.name === idName)) {
        return idName;
    }
    // No fallback to the record's fields: a record may hold an `id` its load does not
    // take. entityDataIdField decides whether an example reads `.id`.
    return null;
}
// The endpoints a slot's handle or an upload session's send calls.
function handlePoints(ent, opts = {}) {
    const session = entitySession(ent, opts);
    return [
        ...entitySlots(ent, opts).flatMap((slot) => SLOT_WAYS.flatMap((way) => [...slotPoints(ent, slot, way), ...slotLinkPoints(ent, slot, way)])),
        ...(null == session ? [] : isParts(session) ? partsPoints(ent, session, opts.parts) :
            [session.offset, session.append]
                .flatMap((opname) => selectablePoints(ent.op[opname])).filter((pt) => false !== pt?.a)),
    ];
}
// The endpoints that send() calls for an upload in parts, each with the arguments it leaves to
// the caller.
function partsPoints(ent, session, entities) {
    return [session.part, session.complete, session.held].flatMap((one) => null == one ? [] :
        sessionPoints(sessionOwner(ent, entities, one), one).map((pt) => ({
            ...pt, g: Object.fromEntries(Object.entries(activeArgs(pt.g))
                .map(([kind, args]) => [kind, args.filter((arg) => one.args?.includes(arg.n))])),
        })));
}
// What an entity's match holds: each field of its record, then each path
// parameter of a point of its operations, then what else a handle's endpoint
// takes, with every type any of them is given.
function entityMatchItems(ent, opts = {}) {
    const out = [];
    const byName = Object.create(null);
    const add = (name, type) => {
        if (null == name) {
            return;
        }
        const item = byName[name] ?? (byName[name] = { name: String(name), types: [] });
        if (!out.includes(item)) {
            out.push(item);
        }
        if (!item.types.some((t) => JSON.stringify(t) === JSON.stringify(type))) {
            item.types.push(type);
        }
    };
    (ent?.fields ? (0, jostraca_1.each)(ent.fields) : [])
        .filter((f) => false !== f?.a)
        .forEach((f) => add(f.n, f.t));
    (0, jostraca_1.each)(ent?.op || {}).forEach((op) => (0, jostraca_1.each)(op?.points || [])
        .filter((pt) => false !== pt?.a)
        .forEach((pt) => (activeArgs(pt?.g).params || [])
        .forEach((p) => add(p?.n, p?.t))));
    handlePoints(ent, opts).map((pt) => activeArgs(pt?.g)).forEach((g) => [
        ...(g.params || []), ...(g.query || []),
        ...CARRIED.flatMap((kind) => g[kind] || []).filter((p) => !(0, sentArg_1.isCredentialArg)(p)),
    ].forEach((p) => add(p?.n, p?.t)));
    return out;
}
// A value of another type for each scalar item type, which validate rejects.
const MISTYPED = {
    STRING: 1,
    BINARY: 1,
    NUMBER: 'x',
    INTEGER: 'x',
    BOOLEAN: 'x',
};
const WELLTYPED = {
    STRING: 'x',
    NUMBER: 1,
    INTEGER: 1,
    BOOLEAN: true,
};
// A request the validate feature rejects: the first generated operation whose
// request has a scalar-typed item, that item mistyped and every other required
// one filled, so the call still resolves its route.
const ADMITS = {
    STRING: (v) => 'string' === typeof v,
    BINARY: (v) => 'number' !== typeof v,
    NUMBER: (v) => 'number' === typeof v,
    INTEGER: (v) => Number.isInteger(v),
    BOOLEAN: (v) => 'boolean' === typeof v,
};
// A value every member of the type rejects, where there is one.
function mistypedValue(type) {
    const union = Array.isArray(type) && 'ONE' === (0, canonType_1.canonKey)(type[0]) && Array.isArray(type[1]);
    const keys = (union ? type[1] : [type]).map(canonType_1.canonScalarKey)
        .filter((k) => 'NULL' !== k);
    if (0 === keys.length || keys.some((k) => null == ADMITS[k])) {
        return undefined;
    }
    return keys.map((k) => MISTYPED[k])
        .find((v) => keys.every((k) => !ADMITS[k](v)));
}
function invalidRequest(ent) {
    for (const opname of entityOps(ent).filter((o) => CANON_OP_ORDER.includes(o))) {
        const { items } = opRequestShape(ent, opname);
        // Validate checks the operation's type, which may admit either of two.
        const checked = Object.create(null);
        opTypeShape(ent, opname).items.forEach((it) => { checked[it.name] = it.type; });
        const mistyped = (it) => mistypedValue(checked[it.name] ?? it.type);
        const bad = items.find((it) => true !== it.credential && null != mistyped(it));
        if (null == bad) {
            continue;
        }
        const args = {};
        for (const it of items) {
            if (it === bad) {
                args[it.name] = mistyped(it);
            }
            else if (!it.optional) {
                args[it.name] = WELLTYPED[(0, canonType_1.canonScalarKey)(it.type)] ?? 'x';
            }
        }
        if (opReachable(ent.op[opname], Object.keys(args))) {
            return { op: opname, field: bad.name, args };
        }
    }
    return null;
}
// The entity's ACTIVE op names that the bundled targets generate, in canonical
// CRUD order. Doc generators gate an op example on this, NOT on the raw
// `Object.keys(ent.op)`: an op outside `CANON_OP_ORDER` generates no method,
// and one whose every route is an action, or answers bytes, is refused when
// called plainly, so a plain example of any would fail.
const CANON_OP_ORDER = ['list', 'load', 'create', 'update', 'patch', 'remove'];
exports.CANON_OP_ORDER = CANON_OP_ORDER;
function entityOps(ent) {
    const ops = (ent && ent.op) || {};
    return CANON_OP_ORDER.filter((o) => ops[o] && ops[o].active !== false && !opNeedsAction(ops[o]) && !opNeedsHandle(ops[o]));
}
// Unlike entityOps, keeps action-only ops: the README introductions always have.
// None when no active entity has one.
function introOps(model) {
    const entity = model?.main?.[apidef_1.KIT]?.entity || {};
    const found = new Set();
    for (const e of Object.values(entity)) {
        if (!e || false === e.active)
            continue;
        for (const o of Object.keys(e.op || {})) {
            if (e.op[o] && false !== e.op[o].active)
                found.add(o);
        }
    }
    return CANON_OP_ORDER.filter((o) => found.has(o));
}
// The operations the active entities have a generated method for, in
// canonical order; none when no entity has one.
function generatedOps(model) {
    const entity = (0, apidef_1.getModelPath)(model, `main.${apidef_1.KIT}.entity`, { required: false }) || {};
    const found = new Set();
    for (const e of Object.values(entity)) {
        for (const o of entityOps(e))
            found.add(o);
    }
    return CANON_OP_ORDER.filter((o) => found.has(o));
}
// Every bundled target emits a method for the CANON_OP_ORDER ops and nothing
// else, so any other active op of an active entity has none in those SDKs.
function ungeneratedOps(model) {
    const entity = model?.main?.[apidef_1.KIT]?.entity;
    if (null == entity || 'object' !== typeof entity) {
        return [];
    }
    const out = [];
    for (const key of Object.keys(entity).sort()) {
        const ent = entity[key];
        if (null == ent || 'object' !== typeof ent || false === ent.active) {
            continue;
        }
        const ops = ent.op || {};
        for (const opname of Object.keys(ops).sort()) {
            const op = ops[opname];
            if (null == op || 'object' !== typeof op || false === op.active ||
                CANON_OP_ORDER.includes(opname)) {
                continue;
            }
            const points = (Array.isArray(op.points) ? op.points : [])
                .filter((pt) => null != pt && false !== pt.a)
                .map((pt) => [pt.m, pt.o].filter((s) => null != s).join(' '));
            out.push({
                entity: 'string' === typeof ent.name ? ent.name : key,
                op: opname,
                points,
            });
        }
    }
    return out;
}
// Speaks only for the bundled targets: a target from another package or the
// project's own may generate more ops, so it is named outside the claim.
function warnUngeneratedOps(model, log, origins) {
    const dropped = 0 === origins.bundled.length ? [] : ungeneratedOps(model);
    if (0 < dropped.length && log && log.warn) {
        const listed = dropped.map((d) => `${d.entity}.${d.op}` +
            (0 < d.points.length ? ` (${d.points.join(', ')})` : ''));
        const generated = CANON_OP_ORDER.slice(0, -1).join(', ') + ' and ' +
            CANON_OP_ORDER[CANON_OP_ORDER.length - 1];
        const outside = [
            ...origins.external.map((t) => `${t.name} from ${t.from}`),
            ...origins.owned.map((name) => `${name} (the project's own)`),
        ];
        log.warn({
            point: 'entity-op-ungenerated', ops: dropped,
            bundled: origins.bundled, external: origins.external, owned: origins.owned,
            note: 0 === outside.length
                ? `operation(s) in the model that the bundled targets do not ` +
                    `generate (each generates ${generated} only), so the SDK has no ` +
                    `method for them: ${listed.join(', ')}. To reach one, reclassify it ` +
                    `in the guide (.sdk/model/guide/guide.aontu); to accept the gap, ` +
                    `switch it off there with op: <name>: active: false on its path`
                : `operation(s) in the model that the bundled targets ` +
                    `(${origins.bundled.join(', ')}) do not generate (each generates ` +
                    `${generated} only), so their SDKs have no method for them: ` +
                    `${listed.join(', ')}. Targets from elsewhere may generate them, ` +
                    `so they are not judged here: ${outside.join(', ')}. ` +
                    `To reach one in a bundled target, reclassify it in the guide ` +
                    `(.sdk/model/guide/guide.aontu)`,
        });
    }
    return dropped;
}
// The op a single example shows: a read first, which needs no made-up match, and
// null where the entity has no op. Never write `load` in its place: an entity
// that only creates has no such method.
function entityPrimaryOp(ent) {
    const ops = entityOps(ent);
    for (const o of CANON_OP_ORDER) {
        if (ops.includes(o)) {
            return o;
        }
    }
    return ops[0] || null;
}
const _classNameCache = new WeakMap();
const _classNameCacheFold = new WeakMap();
// `fold` compares names without regard to case: the data type `Fooentity`
// and the class `FooEntity` are one name to it.
function entityClassNames(entityColl, fold = false) {
    const cache = fold ? _classNameCacheFold : _classNameCache;
    const cached = cache.get(entityColl);
    if (null != cached) {
        return cached;
    }
    const key = (name) => fold ? name.toLowerCase() : name;
    const ents = deriveEntityNames(entityColl);
    const taken = declaredTypeNames(ents, key);
    // 2. Assign each class name, avoiding all data types and prior classes.
    const out = {};
    ents.forEach((e) => {
        let name = e.Name + 'Entity';
        if (taken.has(key(name))) {
            const base = name + 'Client';
            name = base;
            let n = 1;
            while (taken.has(key(name))) {
                n++;
                name = base + n;
            }
        }
        taken.add(key(name));
        out[e.name] = name;
    });
    cache.set(entityColl, out);
    return out;
}
// The collision-free class name for one entity (see entityClassNames).
// `entityColl` is main.<KIT>.entity (the collection the entity belongs to).
function entityClassName(ent, entityColl, fold = false) {
    if (null == ent) {
        return '';
    }
    const map = entityClassNames(entityColl, fold);
    return map[ent.name] || (ent.Name + 'Entity');
}
function declaredTypeNames(ents, key) {
    const taken = new Set();
    ents.forEach((e) => {
        taken.add(key(e.Name));
        for (const op of CANON_OP_ORDER) {
            if (e.op && e.op[op]) {
                taken.add(key(opTypeName(e.Name, op)));
            }
        }
    });
    return taken;
}
const _typeCollisionCache = new WeakMap();
const _typeCollisionCacheFold = new WeakMap();
function entityTypeCollisions(entityColl, fold = false) {
    const cache = fold ? _typeCollisionCacheFold : _typeCollisionCache;
    const cached = cache.get(entityColl);
    if (null != cached) {
        return cached;
    }
    const key = (name) => fold ? name.toLowerCase() : name;
    const counts = {};
    const bump = (n) => { counts[key(n)] = (counts[key(n)] || 0) + 1; };
    deriveEntityNames(entityColl)
        .forEach((e) => {
        bump(e.Name);
        for (const op of CANON_OP_ORDER) {
            if (e.op && e.op[op]) {
                bump(opTypeName(e.Name, op));
            }
        }
    });
    const out = Object.keys(counts).filter((n) => 1 < counts[n]).sort();
    cache.set(entityColl, out);
    return out;
}
// Emitter convenience: warn (once per collection per target run) when the
// generated typed model would contain duplicate top-level type names.
function warnEntityTypeCollisions(entityColl, log, language) {
    const lang = language.name;
    const dups = entityTypeCollisions(entityColl, true === language.type?.fold);
    if (0 < dups.length && log && log.warn) {
        log.warn({
            point: 'entity-types-name-collision', lang, names: dups,
            note: `${lang}: duplicate generated type name(s) ${dups.join(', ')} — ` +
                `two entities produce the same PascalCase type name; rename one ` +
                `entity (or alias it) in the model or the generated typed model ` +
                `will not compile in statically-typed targets`,
        });
    }
    return dups;
}
function pickExampleEntity(entity) {
    const actives = (0, jostraca_1.each)(entity).filter((e) => e && e.active !== false);
    const readable = actives.filter((e) => {
        const op = entityPrimaryOp(e);
        return 'list' === op || 'load' === op;
    });
    const withOp = actives.filter((e) => null != entityPrimaryOp(e));
    // Prefer a readable entity, then any entity with an op, then anything at all, and
    // among those the one of median name length and field count: the first by name is often
    // a stub without fields.
    const pool = readable.length ? readable : (withOp.length ? withOp : actives);
    let chosen = pickMedianEntity(pool);
    // A bare list example cannot fill a nested route: prefer a reachable call.
    if (null != chosen && !exampleReachable(chosen)) {
        const reachable = pool.filter(exampleReachable);
        if (0 < reachable.length) {
            chosen = pickMedianEntity(reachable);
        }
    }
    return { entity: chosen, primaryOp: null == chosen ? null : entityPrimaryOp(chosen) };
}
// A list example passes nothing; the others pass the required members.
function exampleReachable(ent) {
    const opname = entityPrimaryOp(ent);
    if (null == opname) {
        return false;
    }
    const idF = entityIdField(ent);
    const shown = exampleView(ent, opname);
    const given = 'list' === opname ? [] : opRequestShape(shown, opname).items
        .filter((it) => !it.optional || it.name === idF)
        .map((it) => it.name);
    return opReachable(shown.op[opname], given);
}
// The pool entity closest to the median on both axes (name length, field
// count). Distance on each axis is normalised by that axis's own median so the
// two are comparable, then summed. Ties keep the pool's existing key-sorted
// order (each() is byte-stable), so the pick is deterministic.
function pickMedianEntity(pool) {
    if (0 === pool.length)
        return null;
    if (1 === pool.length)
        return pool[0];
    const fieldCount = (e) => (e && e.fields ? (0, jostraca_1.each)(e.fields).length : 0);
    const nameLen = (e) => (e && e.name ? String(e.name).length : 0);
    const medName = medianOf(pool.map(nameLen));
    const medField = medianOf(pool.map(fieldCount));
    let best = pool[0];
    let bestScore = Infinity;
    for (const e of pool) {
        const score = Math.abs(nameLen(e) - medName) / (medName || 1) +
            Math.abs(fieldCount(e) - medField) / (medField || 1);
        if (score < bestScore) {
            bestScore = score;
            best = e;
        }
    }
    return best;
}
function medianOf(xs) {
    const s = xs.slice().sort((a, b) => a - b);
    const m = Math.floor(s.length / 2);
    return 0 === s.length ? 0 : (s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2);
}
// The id field on the entity's DATA type (its fields{}), or null. DISTINCT from
// entityIdField (the load-MATCH key): an API can model a load match that carries
// an `id` param while the response entity itself has no `id` field, so `.id`
// access on a RETURNED record must be guarded on this, not on the match key.
function entityDataIdField(ent) {
    if (null == ent) {
        return null;
    }
    const idName = (ent.id && ent.id.field) || 'id';
    const fields = ent.fields ? (0, jostraca_1.each)(ent.fields) : [];
    if (fields.some((f) => f && f.n === idName)) {
        return idName;
    }
    if (fields.some((f) => f && f.n === 'id')) {
        return 'id';
    }
    return null;
}
function entityRecordIdField(ent) {
    return entityDataIdField(ent) ?? 'id';
}
//# sourceMappingURL=opShape.js.map