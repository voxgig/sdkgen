"use strict";
/* Copyright (c) 2026 Voxgig Ltd, MIT License */
Object.defineProperty(exports, "__esModule", { value: true });
exports.definitionPlan = definitionPlan;
exports.pointCredentials = pointCredentials;
const apidef_1 = require("@voxgig/apidef");
const jostraca_1 = require("jostraca");
const media_1 = require("./media");
const opShape_1 = require("./opShape");
const pointPath_1 = require("./pointPath");
const sentArg_1 = require("./sentArg");
const resolved_1 = require("./resolved");
const utility_1 = require("../utility");
// The operations every target generates a method for. The model may hold
// others, which no SDK can be called with.
const GENERATED_OPS = opShape_1.CANON_OP_ORDER;
const BODY_OPS = ['create', 'update', 'patch'];
const MAX_ITEMS = 3;
const MAX_DEPTH = 8;
const MAX_SAMPLE = 32 * 1024;
function definitionPlan(ctx$) {
    const model = ctx$?.model;
    const plan = [];
    const unchecked = false === model?.main?.[apidef_1.KIT]?.config?.auth?.active ||
        false === model?.main?.[apidef_1.KIT]?.info?.auth;
    // A generated SDK sends one credential, under the scheme its placement meets.
    const own = (0, utility_1.resolveAuthScheme)(model);
    // Where prepareAuth puts any key, though LearnWorlds declares no scheme (and
    // its header as a parameter) and open-meteo applies its query key nowhere.
    const ownHeader = !(0, utility_1.isAuthSuppressed)(model) && 'header' === (0, utility_1.resolveAuthIn)(model) ?
        (0, utility_1.resolveAuthName)(model).toLowerCase() : null;
    const ownQuery = !(0, utility_1.isAuthSuppressed)(model) && 'query' === (0, utility_1.resolveAuthIn)(model) ?
        (0, utility_1.resolveAuthName)(model) : null;
    const ownCookie = !(0, utility_1.isAuthSuppressed)(model) && 'cookie' === (0, utility_1.resolveAuthIn)(model) ?
        (0, utility_1.resolveAuthName)(model) : null;
    const credentialArgs = (g) => [
        ...(g?.header || []).filter((arg) => ownHeader === String(arg.or || arg.n).toLowerCase()),
        ...(g?.cookie || []).filter((arg) => ownCookie === String(arg.or || arg.n)),
        ...(g?.query || []).filter((arg) => ownQuery === String(arg.or || arg.n)),
    ].map((arg) => arg.n);
    const schemes = describedSchemes(model);
    // A model from before apidef recorded media types sends neither header.
    const recorded = recordsMedia(model);
    for (const entity of Object.values((0, opShape_1.entityCollection)(model))) {
        if (false === entity.active)
            continue;
        const slots = (0, opShape_1.entitySlots)(entity);
        for (const [op, operation] of Object.entries(entity.op || {})) {
            if (false === operation?.active || !GENERATED_OPS.includes(op))
                continue;
            const points = (operation?.points || []).filter((p) => false !== p.a);
            for (const point of points) {
                if ('graphql' === point.k)
                    continue;
                const facts = (0, resolved_1.pointFacts)(ctx$, point);
                if ('http' !== facts?.protocol)
                    continue;
                // Points the SDK cannot tell apart are selected by order, not input.
                const select = (0, sentArg_1.pointSelect)(point) || {};
                const same = points.filter((p) => JSON.stringify((0, sentArg_1.pointSelect)(p) || {}) === JSON.stringify(select));
                if (1 !== same.length)
                    continue;
                const params = Array.isArray(facts.parameters) ? facts.parameters : [];
                const placed = pathPlaceholders(point);
                const args = (point.g?.params || []).map((arg, i) => {
                    const wire = placed[arg.n] ?? (arg.or || arg.n);
                    const def = params.find((p) => 'path' === p?.in && wire === p?.name);
                    return { name: arg.n, wire, value: scalar(def?.example ?? def?.schema?.example) ?? 'p' + (i + 1) };
                });
                // A call's own value can go out in the credential's place, so an argument
                // under its name is passed only where the call needs it to reach the route.
                const needs = [...args.map((a) => a.name),
                    ...(1 < points.length ? select.exist || [] : [])];
                const ownNames = credentialArgs(point.g);
                const given = ownNames.some((name) => needs.includes(name));
                const left = given ? [] : ownNames;
                // A header argument is sent too, and must arrive as a header under
                // the definition's name, never in the query.
                const headers = (point.g?.header || [])
                    .filter((arg) => false !== arg.a && !left.includes(arg.n) &&
                    'content-type' !== String(arg.or || arg.n).toLowerCase())
                    .map((arg, i) => {
                    const wire = String(arg.or || arg.n);
                    const def = params.find((p) => 'header' === p?.in &&
                        wire.toLowerCase() === String(p?.name).toLowerCase());
                    const shared = args.find((a) => a.name === arg.n);
                    return { name: arg.n, wire, value: shared?.value ?? scalar(arg.ex ?? def?.example ?? def?.schema?.example) ?? 'h' + (i + 1) };
                });
                // A cookie argument is sent too, in the cookie header, never in the query.
                const cookies = (point.g?.cookie || [])
                    .filter((arg) => false !== arg.a && !left.includes(arg.n))
                    .map((arg, i) => {
                    const wire = String(arg.or || arg.n);
                    const def = params.find((p) => 'cookie' === p?.in && wire === p?.name);
                    const shared = args.find((a) => a.name === arg.n) ?? headers.find((h) => h.name === arg.n);
                    return { name: arg.n, wire, value: shared?.value ?? scalar(arg.ex ?? def?.example ?? def?.schema?.example) ?? 'c' + (i + 1) };
                });
                const selected = {};
                for (const key of select.exist || []) {
                    if (left.includes(key) || args.some((a) => a.name === key) ||
                        headers.some((h) => h.name === key) || cookies.some((c) => c.name === key))
                        continue;
                    const def = params.find((p) => key === p?.name);
                    selected[key] = scalar(def?.example ?? def?.schema?.example) ?? 'v1';
                }
                // Every query argument is sent too, so a name that goes out in the
                // model's spelling fails even where no point selects on it. One that
                // another point selects on would move the SDK to that point.
                const elsewhere = new Set(points.filter((p) => p !== point)
                    .flatMap((p) => (0, sentArg_1.pointSelect)(p)?.exist || []));
                for (const arg of point.g?.query || []) {
                    if (false === arg.a || left.includes(arg.n) || undefined !== selected[arg.n] ||
                        elsewhere.has(arg.n))
                        continue;
                    const shared = cookies.find((c) => c.name === arg.n) ?? headers.find((h) => h.name === arg.n);
                    const def = params.find((p) => 'query' === p?.in && (arg.or || arg.n) === p?.name);
                    selected[arg.n] = shared?.value ?? scalar(arg.ex ?? def?.example ?? def?.schema?.example) ?? 'v1';
                }
                const success = successResponse(facts.responses);
                const media = null == success ? undefined : jsonMedia(success.response);
                const responseMedia = recorded ? successMedia(facts) : [];
                const rawBody = recorded && BODY_OPS.includes(op) ?
                    rawRequestBody(facts) : undefined;
                const slot = byteSlot(op, point, slots, rawBody);
                const reads = 'load' !== op && slots.some((s) => slot === s.action && op === s.read);
                // Refused by its operation, and no slot's handle runs it.
                if (null == slot && (0, opShape_1.answersBytes)(point))
                    continue;
                // Only a match has a query: a create, update or patch has one through a slot's handle alone.
                const queryArgs = BODY_OPS.includes(op) && null == slot ? [] :
                    (point.g?.query || [])
                        .filter((arg) => undefined !== selected[arg.n] &&
                        !args.some((a) => a.name === arg.n))
                        .map((arg) => ({ name: arg.n, wire: String(arg.or || arg.n) }))
                        .filter((q) => params.some((p) => 'query' === p?.in && q.wire === p?.name));
                // An argument the request body declares writable goes out in both, from one value.
                const declared = ('create' === op || 'update' === op) && null == rawBody ?
                    bodyProperties(facts) : [];
                const bodyArgs = [...new Set([...headers, ...cookies].map((a) => a.name)
                        .concat((point.g?.query || []).map((a) => a.n)
                        .filter((name) => undefined !== selected[name])))]
                    .filter((name) => declared.includes(name));
                const taken = [...Object.keys(selected), ...elsewhere,
                    ...Object.values(point.g || {}).flat().map((arg) => arg?.n)];
                const body = !reads || null != rawBody ? [] :
                    bodyValues(facts, point, (0, jostraca_1.each)(entity.fields || []), taken);
                plan.push({
                    entity: entity.name,
                    accessor: (0, apidef_1.nom)(entity, 'Name'),
                    op,
                    method: String(point.m).toUpperCase(),
                    path: point.o,
                    ...(null == select.$action ? {} : { action: select.$action }),
                    args,
                    select: selected,
                    headers,
                    cookies,
                    ...(0 === responseMedia.length ? {} : { responseMedia }),
                    ...(null == rawBody ? {} : { rawBody }),
                    ...((0, media_1.declaresNoBody)(point) && !declaresBody(facts) ? { noBody: true } : {}),
                    ...(null == slot ? {} : { slot }),
                    ...(reads ? { reads: true } : {}),
                    ...(0 === body.length ? {} : { body }),
                    query: params.filter((p) => 'query' === p?.in).map((p) => p.name).concat(pathQueryNames(point.o)),
                    queryArgs,
                    ...(0 === bodyArgs.length ? {} : { bodyArgs }),
                    auth: unchecked || given ? null : credentialSets(facts, schemes, own),
                    status: success?.status ?? 200,
                    sample: null != slot || null == media ? null :
                        boundedSample(fitting(sampleOf(media), media.schema)),
                    idField: entity.id?.field || 'id',
                    ...(null == ownQuery ? {} : { ownQuery }),
                });
            }
        }
    }
    return plan;
}
// A point that answers bytes is refused by its operation; its slot's handle
// moves them instead: a read for the slot's reader, a write for its writer.
function byteSlot(op, point, slots, rawBody) {
    if (!(0, opShape_1.answersBytes)(point))
        return undefined;
    const action = String(point.q?.$action ?? '');
    const slot = slots.find((s) => action === s.action);
    const moves = op === slot?.read || (op === slot?.write && null != rawBody);
    return moves ? action : undefined;
}
// What a slot's read sends as its body: each value the definition requires, else the first it
// names. A name the point takes elsewhere is left out, and so is one that chooses another point.
function bodyValues(facts, point, fields, taken) {
    const schemas = bodySchemas(facts);
    const props = new Map(schemas.flatMap((schema) => Object.entries(schema.properties || {})));
    const files = new Map((point.rb?.fields || [])
        .filter((f) => true === f.binary).map((f) => [f.name, f]));
    const names = (0, opShape_1.bodyFieldNames)(point, fields).filter((name) => !taken.includes(name) &&
        (files.has(name) || (props.has(name) && true !== props.get(name)?.readOnly)));
    const required = names.filter((name) => true === files.get(name)?.required ||
        schemas.some((schema) => (schema.required || []).includes?.(name)));
    return (0 < required.length ? required : names.slice(0, 1)).map((name) => files.has(name) ?
        { name, file: true === files.get(name).list ? 'list' : 'one' } :
        { name, value: boundedSample(synthesize(props.get(name), 0)) ?? 'x' });
}
// The definition's name for each path parameter, keyed by the model's. The
// model may rename a placeholder, but it keeps the placeholder's place in the
// path, so position pairs each with its model name whatever `or` holds.
function pathPlaceholders(point) {
    const orig = String(point.o || '').split('/').filter((part) => '' !== part);
    const segments = (0, pointPath_1.pointSegments)(point);
    const out = {};
    if (orig.length !== segments.length)
        return out;
    segments.forEach((seg, i) => {
        const m = /^\{([^}]+)\}$/.exec(orig[i]);
        if (null != seg.var && null != m)
            out[seg.var] = m[1];
    });
    return out;
}
// An argument's example, on one line, since no header holds a break.
function scalar(value) {
    return 'string' === typeof value ? value.trim().replace(/\s*[\r\n]\s*/g, ' ') :
        'number' === typeof value ? value : undefined;
}
function pathQueryNames(path) {
    const [, own] = String(path).split('?');
    return [...new URLSearchParams(own ?? '').keys()];
}
function successResponse(responses) {
    if (null == responses || 'object' !== typeof responses)
        return undefined;
    const code = Object.keys(responses).filter((c) => /^2\d\d$/.test(c)).sort()[0] ??
        (null != responses['2XX'] ? '2XX' : undefined);
    return null == code ? undefined :
        { status: '2XX' === code ? 200 : Number(code), response: responses[code] };
}
function jsonMedia(response) {
    const content = response?.content;
    if (null != content && 'object' === typeof content) {
        const type = Object.keys(content).find((t) => /json/i.test(t) || '*/*' === t);
        return null == type ? undefined : content[type];
    }
    // Swagger puts the schema and examples on the response itself.
    if (null != response?.schema || null != response?.examples) {
        return { schema: response.schema, example: response.examples?.['application/json'] };
    }
    return undefined;
}
function recordsMedia(model) {
    return Object.values((0, opShape_1.entityCollection)(model)).some((entity) => Object.values(entity?.op || {}).some((operation) => (operation?.points || []).some((p) => null != p.rs || null != p.rb)));
}
// Every type a success response declares: OpenAPI 3 content, or Swagger's
// `produces` (else JSON) for a response with a schema.
function successMedia(facts) {
    const out = [];
    const add = (types) => types.forEach((t) => out.includes(t) || out.push(t));
    for (const [code, res] of Object.entries(facts.responses || {})) {
        if (!/^2(\d\d|XX)$/i.test(code))
            continue;
        if (null != res?.content && 'object' === typeof res.content) {
            add(Object.keys(res.content));
        }
        else if (null != res?.schema) {
            add(Array.isArray(facts.produces) && 0 < facts.produces.length ?
                facts.produces : ['application/json']);
        }
    }
    return out;
}
function declaresBody(facts) {
    return null != facts.requestBody ||
        (facts.parameters || []).some((p) => ['body', 'formData'].includes(p?.in));
}
// A request body declared in concrete raw types alone, which no SDK may
// encode: no JSON, form, multipart or range.
function rawRequestBody(facts) {
    const content = facts.requestBody?.content;
    const types = null != content && 'object' === typeof content ? Object.keys(content) :
        (facts.parameters || []).some((p) => 'body' === p?.in) && Array.isArray(facts.consumes) ?
            facts.consumes : [];
    const raw = (t) => !/json|^application\/x-www-form-urlencoded|^multipart\/|\*/i
        .test(t.split(';')[0].trim());
    if (0 === types.length || !types.every(raw))
        return undefined;
    return {
        media: types,
        text: types.every((t) => /^text\/|^application\/xml|\+xml/i.test(t.split(';')[0].trim())),
    };
}
// The schemas that declare a request body's fields, an allOf's parts among them: of its JSON,
// else, where `encoded` asks for it, of its form or multipart, which Swagger writes as parameters.
function bodySchemas(facts, encoded = true) {
    const content = facts.requestBody?.content;
    const types = null != content && 'object' === typeof content ? Object.keys(content) : [];
    const type = types.find((t) => /json/i.test(t)) ??
        (encoded ? types.find((t) => /form/i.test(t)) : undefined);
    const params = facts.parameters || [];
    const form = params.filter((p) => 'formData' === p?.in);
    const schema = 0 < types.length ? content[type ?? '']?.schema :
        params.find((p) => 'body' === p?.in)?.schema ?? (!encoded || 0 === form.length ? undefined : {
            properties: Object.fromEntries(form.map((p) => [p.name, p])),
            required: form.filter((p) => true === p.required).map((p) => p.name),
        });
    return [schema, ...(Array.isArray(schema?.allOf) ? schema.allOf : [])]
        .filter((part) => null != part && 'object' === typeof part);
}
// The top-level properties a JSON request body declares, less any that a declaration marks read-only.
function bodyProperties(facts) {
    const props = bodySchemas(facts, false).flatMap((part) => Object.entries(part.properties || {}));
    const readOnly = new Set(props.filter(([, prop]) => true === prop?.readOnly)
        .map(([name]) => name));
    return props.map(([name]) => name).filter((name) => !readOnly.has(name));
}
function sampleOf(media) {
    if (undefined !== media.example)
        return media.example;
    const named = Object.values(media.examples || {}).find((e) => undefined !== e?.value);
    if (null != named)
        return named.value;
    if (undefined !== media.schema?.example)
        return media.schema.example;
    return synthesize(media.schema, 0);
}
// An example whose top level contradicts its own schema proves nothing, such
// as GitHub's page of deployment rule apps written as a list of its halves.
function fitting(sample, schema) {
    const type = Array.isArray(schema?.type) ?
        schema.type.find((t) => 'null' !== t) : schema?.type;
    const object = 'object' === type || (null == type && null != schema?.properties);
    const array = 'array' === type || (null == type && null != schema?.items);
    if (object && (Array.isArray(sample) || null == sample || 'object' !== typeof sample)) {
        return undefined;
    }
    return array && !Array.isArray(sample) ? undefined : sample;
}
// Schema-shaped data where the definition gives no example: every property, one item
// per array, a union's first branch, an allOf's objects merged, else a value its parts give.
function synthesize(schema, depth) {
    if (null == schema || 'object' !== typeof schema || depth > 6)
        return undefined;
    if (undefined !== schema.example)
        return schema.example;
    if (Array.isArray(schema.enum) && 0 < schema.enum.length)
        return schema.enum[0];
    if (Array.isArray(schema.allOf)) {
        const values = schema.allOf.map((s) => synthesize(s, depth + 1));
        const parts = values.filter((v) => null != v && 'object' === typeof v && !Array.isArray(v));
        if (0 < parts.length)
            return Object.assign({}, ...parts);
        const declared = declaredValue(schema.allOf);
        return undefined !== declared ? declared : values.find((v) => undefined !== v);
    }
    const union = schema.oneOf ?? schema.anyOf;
    if (Array.isArray(union) && 0 < union.length)
        return synthesize(union[0], depth + 1);
    const type = Array.isArray(schema.type) ?
        schema.type.find((t) => 'null' !== t) : schema.type;
    if ('array' === type || null != schema.items) {
        const item = synthesize(schema.items, depth + 1);
        return undefined === item ? [] : [item];
    }
    if ('object' === type || null != schema.properties) {
        const out = {};
        for (const [key, prop] of Object.entries(schema.properties || {})) {
            const value = synthesize(prop, depth + 1);
            if (undefined !== value)
                out[key] = value;
        }
        return out;
    }
    if ('integer' === type || 'number' === type)
        return 1;
    if ('boolean' === type)
        return true;
    if ('string' === type) {
        return 'date-time' === schema.format ? '2026-01-01T00:00:00Z' :
            'date' === schema.format ? '2026-01-01' : 'x';
    }
    return undefined;
}
// Whichever part declares it: an example, then an enum's first value, then a default.
function declaredValue(parts) {
    const schemas = parts.filter((part) => null != part && 'object' === typeof part);
    const shown = schemas.find((part) => undefined !== part.example ||
        (Array.isArray(part.examples) && 0 < part.examples.length));
    if (null != shown)
        return undefined !== shown.example ? shown.example : shown.examples[0];
    const listed = schemas.find((part) => Array.isArray(part.enum) && 0 < part.enum.length);
    if (null != listed)
        return listed.enum[0];
    return schemas.find((part) => undefined !== part.default)?.default;
}
function boundedSample(sample) {
    const bound = (node, depth) => {
        if (null == node || 'object' !== typeof node)
            return node;
        if (depth > MAX_DEPTH)
            return null;
        if (Array.isArray(node))
            return node.slice(0, MAX_ITEMS).map((v) => bound(v, depth + 1));
        return Object.fromEntries(Object.entries(node).map(([k, v]) => [k, bound(v, depth + 1)]));
    };
    const out = bound(sample, 0);
    return undefined === out || MAX_SAMPLE < JSON.stringify(out).length ? null : out;
}
// Alternatives of credentials, every one of a set needed together. Empty is a
// public operation; null is one whose schemes no SDK option can express. Only
// those the SDK's one scheme meets count, so Petstore's OAuth pets are null.
function credentialSets(facts, described, own) {
    const security = facts.security;
    if (!Array.isArray(security) || 0 === security.length)
        return [];
    if (security.some((req) => null == req || 0 === Object.keys(req).length))
        return [];
    const reqs = 'string' === typeof own && '' !== own ?
        security.filter((req) => Object.keys(req).every((name) => name === own)) : security;
    const schemes = { ...described, ...facts.securitySchemes };
    const sets = [];
    for (const req of reqs) {
        const set = Object.keys(req).map((name) => credentialOf(schemes[name]));
        if (set.every((c) => null != c))
            sets.push(set);
    }
    return 0 === sets.length ? null : sets;
}
// Where a call of the point may carry the client's credential: the sets its own
// security names, and the place the client puts its key in whatever that says.
function pointCredentials(ctx$, point) {
    const model = ctx$?.model;
    const sets = credentialSets((0, resolved_1.pointFacts)(ctx$, point) ?? {}, describedSchemes(model), (0, utility_1.resolveAuthScheme)(model)) ?? [];
    return [...sets, [{ in: (0, utility_1.resolveAuthIn)(model), name: (0, utility_1.resolveAuthName)(model) }]];
}
// A scheme only the guide declares is in the model, not the definition.
function describedSchemes(model) {
    const security = model?.main?.[apidef_1.KIT]?.info?.security;
    const alternatives = Array.isArray(security?.alternatives) ? security.alternatives.flat() : [];
    return Object.fromEntries([...alternatives, security]
        .filter((scheme) => 'string' === typeof scheme?.scheme)
        .map((scheme) => [scheme.scheme, { ...scheme, scheme: scheme.prefix }]));
}
function credentialOf(scheme) {
    const type = String(scheme?.type || '').toLowerCase();
    const http = String(scheme?.scheme || '').toLowerCase();
    if (('http' === type && 'basic' === http) || 'basic' === type) {
        return { in: 'header', name: 'authorization', scheme: 'basic' };
    }
    if (('http' === type && 'bearer' === http) || 'oauth2' === type || 'openidconnect' === type) {
        return { in: 'header', name: 'authorization', scheme: 'bearer' };
    }
    if ('apikey' === type && 'string' === typeof scheme.name &&
        ['header', 'query', 'cookie'].includes(scheme.in)) {
        return { in: scheme.in, name: 'header' === scheme.in ? scheme.name.toLowerCase() : scheme.name };
    }
    return undefined;
}
//# sourceMappingURL=definitionPlan.js.map