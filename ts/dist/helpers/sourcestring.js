"use strict";
/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */
Object.defineProperty(exports, "__esModule", { value: true });
exports.swiftString = exports.JVM_CHUNK_BYTES = exports.DOLLAR = void 0;
exports.cString = cString;
exports.cljString = cljString;
exports.csString = csString;
exports.elixirString = elixirString;
exports.jvmStringChunks = jvmStringChunks;
exports.ocamlString = ocamlString;
exports.perlString = perlString;
exports.sourceString = sourceString;
exports.stringLiteral = stringLiteral;
exports.templateSafe = templateSafe;
const naming_1 = require("./naming");
// How each language writes `$` inside an escape-processing string literal, so
// that vendor text a copy prints never shows jostraca's template pass a `$$`.
// C's hex escape runs on through every hex digit after it, so C and C++ take
// the fixed three-digit octal form.
const DOLLAR = {
    json: '\\u0024',
    ts: '\\u0024',
    js: '\\u0024',
    java: '\\u0024',
    kotlin: '\\u0024',
    scala: '\\u0024',
    csharp: '\\u0024',
    clojure: '\\u0024',
    elixir: '\\u0024',
    go: '\\u0024',
    py: '\\u0024',
    rb: '\\u0024',
    swift: '\\u{24}',
    rust: '\\u{24}',
    lua: '\\u{24}',
    php: '\\u{24}',
    perl: '\\x{24}',
    zig: '\\x24',
    ocaml: '\\x24',
    c: '\\044',
    cpp: '\\044',
};
exports.DOLLAR = DOLLAR;
// The text for the inside of a string literal of `lang`, which the copy
// writes double-quoted, every `$` escaped. A language with no entry fails.
function sourceString(lang, text) {
    const dollar = DOLLAR[lang];
    if (null == dollar) {
        throw new Error(`sdkgen: no string escape for the language '${lang}'`);
    }
    return String(text).replace(/\$/g, dollar);
}
// Formatted source with only its `$$` runs escaped, which is all the template
// pass reads; each such run lies inside a string literal of `lang`.
function templateSafe(lang, text) {
    return String(text).replace(/\${2,}/g, (run) => sourceString(lang, run));
}
const hex = (c, width) => c.codePointAt(0).toString(16).padStart(width, '0');
// Octal for a control character, as in DOLLAR; `?` so no trigraph forms.
function cString(s) {
    return '"' + String(s).replace(/[\\"?\x00-\x1f\x7f]/g, (c) => '\\' === c || '"' === c || '?' === c ? '\\' + c
        : '\\' + c.charCodeAt(0).toString(8).padStart(3, '0')) + '"';
}
function ocamlString(s) {
    let out = '';
    for (const c of s) {
        const code = c.charCodeAt(0);
        if ('\\' === c)
            out += '\\\\';
        else if ('"' === c)
            out += '\\"';
        else if ('\n' === c)
            out += '\\n';
        else if ('\r' === c)
            out += '\\r';
        else if ('\t' === c)
            out += '\\t';
        else if (code < 0x20)
            out += '\\' + String(code).padStart(3, '0');
        else
            out += c;
    }
    return '"' + out + '"';
}
function bracedString(s) {
    return '"' + String(s).replace(/[\\"\x00-\x1f\x7f]/g, (c) => '\\' === c || '"' === c ? '\\' + c
        : '\n' === c ? '\\n' : '\r' === c ? '\\r' : '\t' === c ? '\\t'
            : '\\u{' + hex(c, 1) + '}') + '"';
}
const swiftString = (s) => bracedString(s);
exports.swiftString = swiftString;
// `#` too: a double-quoted elixir string interpolates `#{...}`.
function elixirString(s) {
    return '"' + s.replace(/\\/g, '\\\\').replace(/"/g, '\\"').replace(/#/g, '\\#')
        .replace(/\n/g, '\\n').replace(/\t/g, '\\t').replace(/\r/g, '\\r') + '"';
}
function cljString(s) {
    return '"' + s.replace(/\\/g, '\\\\').replace(/"/g, '\\"')
        .replace(/\n/g, '\\n').replace(/\t/g, '\\t').replace(/\r/g, '\\r') + '"';
}
// A single-quoted perl string, so a `$` or `@` in it is never interpolated.
function perlString(s) {
    return "'" + s.replace(/\\/g, '\\\\').replace(/'/g, "\\'") + "'";
}
// U+0085, U+2028 and U+2029 end a C# string literal.
function csString(s) {
    return JSON.stringify(s).replace(/[\u0085\u2028\u2029]/g, (c) => '\\u' + c.charCodeAt(0).toString(16).padStart(4, '0'));
}
function phpString(s) {
    return `"${String(s).replace(/[\\"$]/g, '\\$&').replace(/\n/g, '\\n').replace(/\r/g, '\\r')}"`;
}
function rbString(s) {
    return JSON.stringify(s).replace(/#(?=[{$@])/g, '\\#');
}
// The whole literal, quotes included, with every quote, escape and interpolation form inert.
const STRING_LITERAL = {
    json: JSON.stringify,
    ts: naming_1.jsQuote,
    js: naming_1.jsQuote,
    py: JSON.stringify,
    go: JSON.stringify,
    java: JSON.stringify,
    scala: JSON.stringify,
    kotlin: (s) => JSON.stringify(s).replace(/\\\\|\\f|\$/g, (m) => '\\f' === m ? '\\u000c' : '$' === m ? '\\$' : m),
    csharp: csString,
    php: phpString,
    rb: rbString,
    lua: naming_1.luaString,
    perl: perlString,
    clojure: cljString,
    elixir: elixirString,
    ocaml: ocamlString,
    swift: swiftString,
    rust: bracedString,
    zig: bracedString,
    c: cString,
    cpp: cString,
};
function stringLiteral(lang, text) {
    const lit = STRING_LITERAL[lang];
    if (null == lit) {
        throw new Error(`sdkgen: no string literal for the language '${lang}'`);
    }
    return lit(String(text));
}
// A class-file string constant holds under 64 KB of modified UTF-8. Pieces
// this size keep a method of one append per piece small at any model size.
const JVM_CHUNK_BYTES = 20000;
exports.JVM_CHUNK_BYTES = JVM_CHUNK_BYTES;
// Counted as modified UTF-8, which writes NUL in a two-byte form and each half
// of a surrogate pair in three; a pair is never cut.
function jvmStringChunks(text, maxBytes = JVM_CHUNK_BYTES) {
    const chunks = [];
    let start = 0;
    let bytes = 0;
    for (let i = 0; i < text.length; i++) {
        const code = text.charCodeAt(i);
        bytes += 0 < code && code < 0x80 ? 1 : code < 0x800 ? 2 : 3;
        if (maxBytes <= bytes && !(0xd800 <= code && code <= 0xdbff)) {
            chunks.push(text.slice(start, i + 1));
            start = i + 1;
            bytes = 0;
        }
    }
    if (start < text.length) {
        chunks.push(text.slice(start));
    }
    return 0 === chunks.length ? [''] : chunks;
}
//# sourceMappingURL=sourcestring.js.map