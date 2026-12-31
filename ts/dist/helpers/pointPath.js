"use strict";
/* Copyright (c) 2024-2025 Voxgig, MIT License */
Object.defineProperty(exports, "__esModule", { value: true });
exports.pathNames = pathNames;
exports.pointSegments = pointSegments;
exports.pointParts = pointParts;
exports.pointSlash = pointSlash;
exports.pointPlaceholders = pointPlaceholders;
exports.pointLeadParams = pointLeadParams;
exports.pointTerminalParam = pointTerminalParam;
exports.pointPathKey = pointPathKey;
const utility_1 = require("../utility");
function pointSegments(point) {
    const segments = point && point.s;
    if (!Array.isArray(segments) && (Array.isArray(point?.parts) || Array.isArray(point?.segments))) {
        throw new utility_1.SdkGenError('model: the point for `' + (point?.o || point?.orig || '(unknown path)') +
            '` uses an obsolete path shape. Typed segments belong in `s`. ' +
            'Run `npm run generate` in the project\'s `.sdk` to regenerate the API model.');
    }
    return Array.isArray(segments) ? segments : [];
}
function pointParts(point) {
    return pointSegments(point).map((seg) => null == seg.var ? String(seg.lit ?? '') : '{' + seg.var + '}');
}
// The trailing slash a route declares, which its segments do not hold.
function pointSlash(point) {
    const orig = point?.o ?? point?.orig;
    return 'string' === typeof orig && orig.endsWith('/') ? '/' : '';
}
// The names of the {name} placeholders in a text, in order.
function pathNames(text) {
    return [...String(text ?? '').matchAll(/\{([^{}/]+)\}/g)].map((found) => found[1]);
}
// The path parameters a point's URL needs, including a placeholder inside a
// literal segment such as `{version}.mod`.
function pointPlaceholders(point) {
    return pointSegments(point).flatMap((seg) => null == seg.var ? pathNames(seg.lit) : [String(seg.var)]);
}
// The parameter each part of a point's path starts with, where it starts with
// one: `id` for `{id}.{format}`. The last names a record route's own record.
function pointLeadParams(point) {
    return pointParts(point).filter((part) => part.startsWith('{'))
        .flatMap((part) => pathNames(part).slice(0, 1));
}
function pointTerminalParam(point) {
    const parts = pointParts(point);
    const last = 0 < parts.length ? parts[parts.length - 1] : '';
    return 0 === last.indexOf('{');
}
function pointPathKey(point) {
    return pointSegments(point)
        .map((seg) => null == seg.var ? 'l:' + String(seg.lit ?? '') : 'v:' + seg.var)
        .join('/');
}
//# sourceMappingURL=pointPath.js.map