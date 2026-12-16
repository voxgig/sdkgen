"use strict";
/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */
Object.defineProperty(exports, "__esModule", { value: true });
exports.sourceString = sourceString;
exports.stringLiteral = stringLiteral;
exports.templateSafe = templateSafe;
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
//# sourceMappingURL=sourcestring.js.map