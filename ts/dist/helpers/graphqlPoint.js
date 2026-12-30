"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.definitionKind = definitionKind;
exports.exampleDocument = exampleDocument;
exports.pointIsGraphql = pointIsGraphql;
exports.pointGraphql = pointGraphql;
exports.ownPointFirst = ownPointFirst;
exports.primaryPoint = primaryPoint;
exports.graphqlDirectSkip = graphqlDirectSkip;
exports.graphqlNeeds = graphqlNeeds;
exports.recordFillsInput = recordFillsInput;
const jostraca_1 = require("jostraca");
const apidef_1 = require("@voxgig/apidef");
const sentArg_1 = require("./sentArg");
function pointIsGraphql(point) {
    return 'graphql' === point?.k;
}
// What the model was built from, as its active entities' points agree: '' when
// they do not, or there are none.
function definitionKind(model) {
    const kinds = new Set();
    for (const ent of Object.values(model?.main?.[apidef_1.KIT]?.entity || {})) {
        if (false === ent?.active) {
            continue;
        }
        for (const op of Object.values(ent?.op || {})) {
            for (const point of Object.values(op?.points || {})) {
                kinds.add(pointIsGraphql(point) ? 'graphql' : 'openapi');
            }
        }
    }
    return 1 === kinds.size ? [...kinds][0] : '';
}
// What an operation's own document asks for of its record, from the first name on, and ''
// where its field has no selection.
function recordSelection(point) {
    const [operation, fragment] = String(point.gq?.doc).split(' fragment ');
    const own = fragment ?? operation.slice(operation.indexOf(' ' + point.gq?.field));
    const open = own.indexOf('{');
    return open < 0 ? '' : own.slice(open + 1);
}
// Names of a selection that take no arguments and have no selection of their own, `id` first.
function plainFields(selection) {
    const names = [];
    let depth = 0;
    for (const part of selection.matchAll(/([{(])|([})])|(\.\.\.)? *(\w+)(?=( *[({])?)/g)) {
        depth += null != part[1] ? 1 : null != part[2] ? -1 : 0;
        if (depth < 0) {
            break;
        }
        if (0 === depth && null != part[4] && null == part[3] && null == part[5]) {
            names.push(part[4]);
        }
    }
    const ordered = [...names.filter((n) => 'id' === n), ...names.filter((n) => 'id' !== n)];
    return 0 === ordered.length ? ['__typename'] : ordered.slice(0, 2);
}
// The document a page shows as one of the caller's own: a record by its id, or, where no
// operation loads one so, what any server answers.
function exampleDocument(model) {
    const entity = model?.main?.[apidef_1.KIT]?.entity || {};
    for (const name of Object.keys(entity).sort()) {
        const points = false === entity[name]?.active ? [] :
            ownPointFirst(Object.values(entity[name]?.op?.load?.points || {}), name, 'load');
        for (const point of points.filter(pointIsGraphql)) {
            const vars = point.gq?.vars || [];
            const selection = recordSelection(point);
            if ('' !== selection && 1 === vars.length && 'id' === vars[0].name &&
                /^(ID|String)!$/.test(vars[0].gqltype)) {
                return {
                    text: `query($id: ${vars[0].gqltype}) { ${point.gq.field}(id: $id) { ` +
                        `${plainFields(selection).join(' ')} } }`,
                    vars: { id: 'example_id' },
                };
            }
        }
    }
    return { text: 'query { __typename }', vars: {} };
}
// Whether an argument is an input object or a list of them, which goes out in its JSON form
// even where the value has a text of its own.
function takesObjects(point, spec) {
    const type = (point.g?.params || []).find((param) => spec.from === param.n)?.t;
    return '`$OBJECT`' === type ||
        ('`$ARRAY`' === type && !/^\W*(ID|String|Int|Float|Boolean)\W*$/.test(String(spec.gqltype)));
}
// A list's own field is the entity's plural (`teams`), any other op's the singular.
function ownField(point, entityName, opname) {
    const field = point?.gq?.field;
    if (!pointIsGraphql(point) || 'string' !== typeof field || '' === field) {
        return false;
    }
    const snake = (0, jostraca_1.snakify)(field);
    return 'list' === opname ?
        snake !== entityName && (0, apidef_1.depluralize)(snake) === entityName :
        snake === entityName;
}
// The type of each variable that a field requires, and the argument it is filled from: ''
// where that is all of them, as the fields of an input object.
function graphqlNeeds(point) {
    return (point?.gq?.vars || [])
        .filter((v) => String(v.gqltype).endsWith('!'))
        .map((v) => ({ from: v.from ?? '', type: String(v.gqltype).replace(/\W/g, '') }));
}
function recordFillsInput(point) {
    return (point?.gq?.vars || []).some((v) => '' === (v.from ?? ''));
}
function pointExist(point) {
    const exist = (0, sentArg_1.pointSelect)(point)?.exist;
    return Array.isArray(exist) ? exist.map(String) : [];
}
// Ahead of every earlier point a call reaching it would select first; a
// point with a narrower selector keeps its place, and stays reachable.
function ownPointFirst(points, entityName, opname) {
    const own = points.findIndex((pt) => ownField(pt, entityName, opname));
    if (own < 1) {
        return points;
    }
    const target = points[own];
    const exist = pointExist(target);
    const action = target?.q?.['$action'];
    const at = points.findIndex((pt, i) => i < own &&
        action === pt?.q?.['$action'] &&
        pointExist(pt).every((key) => exist.includes(key)));
    if (at < 0) {
        return points;
    }
    const out = points.slice();
    out.splice(own, 1);
    out.splice(at, 0, target);
    return out;
}
// Where the model records no connection path, the response path to the
// nodes less its `body.` root and the nodes field: `data.issues`.
function pointGraphql(point) {
    const gq = null == point?.gq?.vars ? point?.gq : { ...point.gq, vars: point.gq.vars.map((spec) => takesObjects(point, spec) ? { ...spec, json: true } : spec) };
    const page = gq?.page;
    if (null == page || 'object' !== typeof page ||
        (null != page.connpath && '' !== page.connpath)) {
        return gq;
    }
    const res = String(point?.t?.res ?? '').replace(/^`(.*)`$/, '$1');
    const nodes = '.' + String(page.nodes ?? 'nodes');
    if (!res.startsWith('body.') || !res.endsWith(nodes) ||
        res.length <= 'body.'.length + nodes.length) {
        return gq;
    }
    return { ...gq, page: { ...page, connpath: res.slice('body.'.length, -nodes.length) } };
}
function primaryPoint(points, entityName, opname) {
    return points.find((pt) => ownField(pt, entityName, opname)) ?? points[0];
}
function graphqlDirectSkip(opname, entityName) {
    return 'direct-' + opname + '-' + entityName +
        ': a GraphQL point, which this direct test does not cover';
}
//# sourceMappingURL=graphqlPoint.js.map