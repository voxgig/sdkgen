"use strict";
/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */
Object.defineProperty(exports, "__esModule", { value: true });
exports.EXAMPLE_LANGS = exports.EXAMPLE = void 0;
exports.helperLang = helperLang;
exports.javaMap = javaMap;
exports.javaMapOf = javaMapOf;
exports.javaMapItems = javaMapItems;
const canonType_1 = require("../helpers/canonType");
const names_1 = require("./names");
const strings_1 = require("./strings");
// The call languages, in the order a reader is likeliest to want one.
const EXAMPLE_LANGS = ['ts', 'js', 'py', 'go', 'php', 'rb', 'lua'];
exports.EXAMPLE_LANGS = EXAMPLE_LANGS;
// The language of a section shared by every target: its own, else TypeScript.
function helperLang(target) {
    return EXAMPLE_LANGS.includes(target) ? target : 'ts';
}
const JS_EXAMPLE = {
    nul: 'null',
    pair: (name, value) => `${(0, names_1.jsKey)(name)}: ${value}`,
};
const EXAMPLE = {
    ts: JS_EXAMPLE,
    js: JS_EXAMPLE,
    py: {
        nul: 'None',
        truth: 'True',
        match: ['{', '}'],
    },
    php: {
        nul: 'null',
        object: '[]',
        pair: (name, value) => `${(0, strings_1.phpString)(name)} => ${value}`,
        match: ['[', ']'],
        data: ['[', ']'],
        // The accessor is mangled where it would collide with an SDK class member.
        factory: (Name) => `$client->${(0, names_1.phpEntityAccessor)(Name)}()`,
        sep: '->',
    },
    rb: {
        nul: 'nil',
        pair: (name, value) => `${(0, strings_1.rbString)(name)} => ${value}`,
        factory: (Name) => `client.${Name}`,
    },
    lua: {
        nul: 'nil',
        array: '{}',
        pair: (name, value) => `${(0, names_1.luaKey)(name)} = ${value}`,
        factory: (Name) => `client:${Name}()`,
        sep: ':',
    },
    go: {
        nul: 'nil',
        array: '[]any{}',
        object: 'map[string]any{}',
        match: ['map[string]any{', '}'],
        noMatch: 'nil',
        data: ['map[string]any{', '}'],
        method: (op) => op.charAt(0).toUpperCase() + op.slice(1),
        factory: (Name) => `client.${Name}(nil)`,
        noArg: 'nil',
        args: (arg) => arg + ', nil',
    },
};
exports.EXAMPLE = EXAMPLE;
// Java's Map.of has an overload per pair count up to ten, and Map.ofEntries takes any.
function javaMap(count, pkg = '') {
    const many = 10 < count;
    return {
        open: pkg + (many ? 'Map.ofEntries(' : 'Map.of('),
        pair: (kv) => many ? pkg + 'Map.entry(' + kv + ')' : kv,
    };
}
function javaMapOf(pairs, pkg = '') {
    const map = javaMap(pairs.length, pkg);
    return map.open + pairs.map(map.pair).join(', ') + ')';
}
// Map.of rejects a null value, so a Java or Scala map leaves out a null-only member.
function javaMapItems(items) {
    return items.filter((it) => 'NULL' !== (0, canonType_1.canonScalarKey)(it.type));
}
//# sourceMappingURL=example.js.map