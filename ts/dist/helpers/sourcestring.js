"use strict";
/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */
Object.defineProperty(exports, "__esModule", { value: true });
exports.sourceString = sourceString;
exports.stringLiteral = stringLiteral;
exports.templateSafe = templateSafe;
exports.valueLiteral = valueLiteral;
// The text for the inside of a string literal of the language, which the copy
// writes double-quoted, every `$` escaped so that vendor text a copy prints
// never shows jostraca's template pass a `$$`.
function sourceString(language, text) {
    const dollar = language.string?.dollar;
    if (null == dollar) {
        throw new Error(`sdkgen: no string escape for the language '${language.name}'`);
    }
    return String(text).replace(/\$/g, dollar);
}
// Formatted source with only its `$$` runs escaped, which is all the template
// pass reads; each such run lies inside a string literal of the language.
function templateSafe(language, text) {
    return String(text).replace(/\${2,}/g, (run) => sourceString(language, run));
}
// The whole literal, quotes included, with every quote, escape and interpolation form inert.
function stringLiteral(language, text) {
    const literal = language.string?.literal;
    if (null == literal) {
        throw new Error(`sdkgen: no string literal for the language '${language.name}'`);
    }
    return literal(String(text));
}
// A JSON value as code on one line.
function valueLiteral(language, val) {
    const { str, num, truth, nul, list, map } = language.value ?? {};
    if (null == val) {
        return nul ?? 'null';
    }
    if ('string' === typeof val) {
        return null == str ? stringLiteral(language, val) : str(val);
    }
    if (Array.isArray(val)) {
        const items = val.map((item) => valueLiteral(language, item));
        return null == list ? '[' + items.join(', ') + ']' : list(items);
    }
    if ('object' === typeof val) {
        const pairs = Object.entries(val).map(([k, v]) => [k, valueLiteral(language, v)]);
        return null != map ? map(pairs) : 0 === pairs.length ? '{}' :
            '{ ' + pairs.map(([k, v]) => stringLiteral(language, k) + ': ' + v).join(', ') + ' }';
    }
    return 'boolean' === typeof val ? (truth ?? String)(val) : (num ?? String)(val);
}
//# sourceMappingURL=sourcestring.js.map