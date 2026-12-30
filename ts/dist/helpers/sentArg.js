"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.isCallerArg = isCallerArg;
exports.isCredentialArg = isCredentialArg;
exports.pointSelect = pointSelect;
exports.sentArgFacts = sentArgFacts;
const MARKED = ['header', 'cookie', 'query'];
const READS = ['load', 'list', 'remove'];
const values = (map) => Object.values(map ?? {});
const within = (names, others) => names.every((name) => others.includes(name));
const same = (names, others) => within(names, others) && within(others, names);
// Marks each argument the client sends by itself: a header, cookie or query one
// that carries its credential, by any scheme the API declares, and one of the
// model's default headers.
function sentArgFacts(kit) {
    const { auth, schemes } = kit.fact;
    const place = (kind, name) => kind + ':' + ('header' === kind ? String(name).toLowerCase() : name);
    const credential = new Set(auth.suppressed ? [] : [auth, ...schemes].map((s) => null == s.hmac ? place(s.in, s.name) : place('header', s.hmac.header)));
    const defaults = new Set(Object.keys(kit.config?.headers ?? {})
        .map((name) => place('header', name)));
    const mark = (kind, arg) => {
        const at = place(kind, arg?.or ?? arg?.n);
        const sent = credential.has(at) ? 'credential' : defaults.has(at) ? 'default' : undefined;
        if (null != arg && sent !== arg.fact?.sent) {
            arg.fact = { ...arg.fact, sent };
        }
    };
    // The arguments of a GraphQL operation are variables of its body.
    for (const [ent, op] of values(kit.entity).flatMap((ent) => values(ent?.op).map((op) => [ent, op]))) {
        const points = values(op?.points).filter((pt) => null != pt && 'graphql' !== pt.k);
        points.forEach((pt) => MARKED.forEach((kind) => values(pt.g?.[kind]).forEach((arg) => mark(kind, arg))));
        const active = points.filter((pt) => false !== pt.a);
        existFacts(active);
        unlessFacts(op, active, ent.id);
    }
}
// A call leaves out what its client sends. A point asks for that only where it would
// else take the calls of another: one that asks for the same, or a later one for more.
function existFacts(points) {
    const asked = points.map((pt) => pt.q?.exist ?? []);
    let exist = points.map((pt, i) => {
        const sent = sentNames(pt);
        return asked[i].filter((name) => !sent.includes(name));
    });
    const takes = (i, j) => points[i].q?.$action === points[j].q?.$action &&
        (same(exist[i], exist[j]) ? !same(asked[i], asked[j]) :
            i < j && within(exist[i], exist[j]) && !within(asked[i], asked[j]));
    for (let settled = false; !settled;) {
        const next = exist.map((names, i) => points.some((_, j) => takes(i, j)) ? asked[i] : names);
        settled = next.every((names, i) => names === exist[i]);
        exist = next;
    }
    points.forEach((pt, i) => {
        const left = exist[i].length < asked[i].length ? exist[i] : undefined;
        if (left !== pt.fact?.exist) {
            pt.fact = { ...pt.fact, exist: left };
        }
    });
}
// The SDK takes the point whose path the call names most, then the first. A point it passes
// over can ask for all that one does, its identity by the field's name included, and more:
// a call that gives the rest sets that one aside. A write's body may hold any name it lists.
function unlessFacts(op, points, id) {
    const path = points.map((pt) => argNames({ params: pt.g?.params }));
    const asked = points.map((pt, i) => [...new Set([...path[i], ...pointSelect(pt)?.exist ?? []])]);
    const byField = (names) => names.map((name) => (id?.name ?? 'id') === name ? id?.field ?? name : name);
    const mayAsk = (pt, names) => READS.includes(op.name) ||
        Array.isArray(pt.bf) && !names.some((name) => pt.bf.includes(name));
    const wins = (i, j) => points[i].q?.$action === points[j].q?.$action &&
        (path[i].length === path[j].length ? i < j : path[i].length > path[j].length);
    points.forEach((pt, i) => {
        const taken = argNames(pt.g);
        const more = points
            .map((_, j) => wins(i, j) && within(byField(asked[i]), byField(asked[j])) ?
            asked[j].filter((name) => !asked[i].includes(name)) : [])
            .filter((names) => !within(names, taken) && mayAsk(pt, names));
        const unless = 0 < more.length ? more : undefined;
        if (JSON.stringify(unless) !== JSON.stringify(pt.fact?.unless)) {
            pt.fact = { ...pt.fact, unless };
        }
    });
}
function argNames(args) {
    return values(args).flatMap(values)
        .filter((arg) => null != arg && false !== arg.a).map((arg) => arg.n);
}
// The names of which the client sends every argument.
function sentNames(pt) {
    const args = values(pt.g).flatMap(values).filter((arg) => null != arg && false !== arg.a);
    const given = args.filter((arg) => null == arg.fact?.sent).map((arg) => arg.n);
    return args.map((arg) => arg.n).filter((name) => !given.includes(name));
}
function pointSelect(pt) {
    const { exist, unless } = pt?.fact ?? {};
    return null == exist && null == unless ? pt?.q :
        { ...pt.q, ...(null == exist ? {} : { exist }), ...(null == unless ? {} : { unless }) };
}
function isCredentialArg(arg) {
    return 'credential' === arg?.fact?.sent;
}
// The client's own credential is the caller's to give where it chooses the point.
function isCallerArg(pt, arg) {
    return !isCredentialArg(arg) || true === pointSelect(pt)?.exist?.includes(arg.n);
}
//# sourceMappingURL=sentArg.js.map