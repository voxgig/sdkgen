"use strict";
/* Copyright (c) 2026 Voxgig Ltd, MIT License */
Object.defineProperty(exports, "__esModule", { value: true });
exports.RAW_BODY = void 0;
exports.activePoints = activePoints;
exports.opBodies = opBodies;
exports.bodyNote = bodyNote;
exports.configBody = configBody;
exports.declaresNoBody = declaresNoBody;
exports.openBody = openBody;
exports.fieldsComment = fieldsComment;
exports.opRawBody = opRawBody;
exports.opRequestBody = opRequestBody;
const jostraca_1 = require("jostraca");
const RAW_BODY = '$body';
exports.RAW_BODY = RAW_BODY;
// A point's `rb` and `rs` reach the generated config as `body` and `response`, less the
// flag of a field the body requires, which only the documents and the types read.
function configBody(body) {
    const less = (one) => !Array.isArray(one?.fields) ? one :
        { ...one, fields: one.fields.map(({ required: _required, ...field }) => field) };
    return !Array.isArray(body?.alternatives) ? less(body) :
        { ...less(body), alternatives: body.alternatives.map(less) };
}
// The definition declares no request body for the point (`nb`). An absent `nb` says nothing.
function declaresNoBody(pt) {
    return true === pt?.nb && 'graphql' !== pt.k;
}
// A definition that names no field of a JSON body leaves the names to the caller.
function openBody(pt) {
    return false === pt?.bf && 'graphql' !== pt.k;
}
function activePoints(op) {
    const points = op?.points ? (0, jostraca_1.each)(op.points) : [];
    return points.filter((pt) => false !== pt?.a);
}
// The bodies an operation's active points declare that are not JSON.
function opBodies(op) {
    return activePoints(op)
        .map((pt) => pt?.rb)
        .filter((rb) => null != rb && 'json' !== rb.kind);
}
// A raw body first: it is the one that needs the caller's `$body`.
function opRequestBody(op) {
    const bodies = opBodies(op);
    return bodies.find((rb) => 'raw' === rb.kind) || bodies[0];
}
function opRawBody(op) {
    const rb = opRequestBody(op);
    return 'raw' === rb?.kind ? rb : undefined;
}
// What a call without an action reaches. An action is documented by itself.
function plainPoints(op) {
    const points = activePoints(op);
    const plain = points.filter((pt) => null == pt?.q?.['$action']);
    return 0 < plain.length ? plain : points;
}
// How a note on a body begins: with the action, and with the endpoints it holds for if not for each.
function noteCalls(points, rb, action, all, some) {
    const same = (other) => rb.kind === other?.kind && rb.media === other?.media;
    const routes = points.filter((pt) => same(pt.rb)).map((pt) => pt.o)
        .filter((route) => 'string' === typeof route);
    const to = 0 === routes.length || points.every((pt) => same(pt.rb)) ? '' :
        ' to ' + routes.map((route) => '`' + route + '`').join(' or ');
    const of = '' === action ? '' : ' of `' + action + '`';
    return '' === of + to ? all : 'A call' + of + to + ' ' + some;
}
function codeList(types) {
    return types.map((t) => '`' + t + '`').join(', ');
}
function noneDeclared(op) {
    const points = activePoints(op);
    return 0 < points.length && points.every(declaresNoBody);
}
// The comment that ends an update's example, `open` before it: none where the
// definition declares no body to put a field in.
function fieldsComment(op, opname, open, close = '') {
    return noneDeclared(op) ? '' :
        open + ('patch' === opname ? 'Only the fields to change' : 'Fields to update') + close + '\n';
}
// The reference note for no body, or one that is not JSON. `values` names what
// the target accepts as `$body`, `once` the stream among them, `binary: false` a
// target without bytes, `tier` its codec tier, `source` how a caller builds a
// file part, and `feature: false` an SDK generated without the binary feature.
function bodyNote(entop, target, action = '') {
    const op = { points: '' === action ? plainPoints(entop) :
            activePoints(entop).filter((pt) => action === pt?.q?.['$action']) };
    if (noneDeclared(op)) {
        return '' !== action ? '' :
            'Declares no request body: a call sends one, as JSON, only for a name that is none of ' +
                'the operation\'s arguments.\n\n';
    }
    if ('' === action && 0 < op.points.length && op.points.every(openBody)) {
        return 'Declares a request body without naming its fields: a call may give any name, and ' +
            'each that is none of the operation\'s arguments goes out in the body, as JSON.\n\n';
    }
    const rb = opRequestBody(op);
    if (null == rb || 'string' !== typeof rb.media) {
        return '';
    }
    const encodes = ENCODING_TIERS.includes(String(target.tier));
    const sends = noteCalls(op.points, rb, action, 'Sends', 'sends');
    const takes = noteCalls(op.points, rb, action, 'Declares', 'takes');
    if ('raw' !== rb.kind) {
        if (!encodes) {
            return takes + ' a `' + rb.media + '` body, which this SDK does not encode yet: ' +
                'it sends the data as JSON.\n\n';
        }
        return encodedNote(rb, target, sends);
    }
    if (true === rb.binary && false === target.binary) {
        return takes + ' a binary `' + rb.media + '` body, which this SDK cannot send yet.\n\n';
    }
    const others = (Array.isArray(rb.alternatives) ? rb.alternatives : [])
        .map((alt) => alt?.media).filter((m) => 'string' === typeof m);
    const encoded = encodes ? [] : opBodies(op).filter((b) => 'raw' !== b.kind)
        .map((b) => b.media).filter((m) => 'string' === typeof m);
    const streams = true !== rb.binary || false === target.feature ? '' :
        STREAMING_TIERS.includes(String(target.tier)) ?
            ' With the `binary` feature, a stream or a file source is sent as it is read, at ' +
                'constant memory.' : ' This SDK sends it from memory: it does not stream a body yet.';
    return sends + ' its body unencoded, as `' + rb.media + '`: pass it as `' + RAW_BODY +
        '`, ' + target.values + '.' +
        (null == target.once ? '' : ' ' + target.once.charAt(0).toUpperCase() + target.once.slice(1) +
            ' is read in full before the request is sent, so that a retry sends the same bytes.') +
        (0 < others.length ? ' The operation also accepts ' + codeList(others) +
            ': a `content-type` header option that is not JSON replaces the declared one.' : '') +
        (0 < encoded.length ? ' Its other endpoints declare ' + codeList(encoded) +
            ' bodies, which this SDK sends as JSON.' : '') +
        streams + '\n\n';
}
const ENCODING_TIERS = ['encoded', 'streamed', 'resumable'];
const STREAMING_TIERS = ['streamed', 'resumable'];
function encodedNote(rb, target, sends) {
    const fields = Array.isArray(rb.fields) ? rb.fields : [];
    const files = fields.filter((f) => true === f?.binary).map((f) => String(f.name));
    const how = 'form' === rb.kind ? 'form-encoded' : 'as multipart parts';
    return sends + ' its data ' + how + ', as `' + rb.media + '`.' +
        (0 < files.length ? ' ' + (1 === files.length ? 'The field ' : 'The fields ') +
            codeList(files) + ' ' + (1 === files.length ? 'carries' : 'carry') +
            ' a file: pass ' + (target.source ?? 'a binary source') +
            ', or bytes; a string there is sent as its content, never read as a path.' : '') +
        '\n\n';
}
//# sourceMappingURL=media.js.map