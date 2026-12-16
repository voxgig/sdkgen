"use strict";
/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */
Object.defineProperty(exports, "__esModule", { value: true });
exports.legacyLanguage = legacyLanguage;
exports.legacyUses = legacyUses;
exports.languageOf = languageOf;
const language_1 = require("../helpers/language");
const call_1 = require("./call");
const canon_1 = require("./canon");
const example_1 = require("./example");
const names_1 = require("./names");
const package_1 = require("./package");
const sdk_1 = require("./sdk");
const strings_1 = require("./strings");
const built = new Map();
const used = new Set();
// The language a target name stood for while the generator held every
// target's tables: for a target that supplies no language module, and for a
// caller that still passes a name.
function legacyLanguage(name) {
    used.add(name);
    let language = built.get(name);
    if (null == language) {
        language = build(name);
        built.set(name, language);
    }
    return language;
}
function build(name) {
    const own = (table) => Object.prototype.hasOwnProperty.call(table, name) ? table[name] : undefined;
    const canon = {};
    for (const key of Object.keys(canon_1.CANON_TYPE)) {
        const type = own(canon_1.CANON_TYPE[key]);
        if (null != type) {
            canon[key] = type;
        }
    }
    return {
        name,
        type: {
            canon,
            any: own(canon_1.CANON_ANY),
            union: own(canon_1.CANON_UNION_JOIN),
            fold: 'php' === name,
        },
        string: {
            dollar: own(strings_1.DOLLAR),
            literal: own(strings_1.STRING_LITERAL),
        },
        reserved: own(names_1.RESERVED),
        globals: own(names_1.EXAMPLE_GLOBALS),
        words: names_1.KEBAB_VARS.has(name) ? 'kebab' : names_1.SNAKE_VARS.has(name) ? 'snake' : 'camel',
        example: own(example_1.EXAMPLE),
        call: null == own(call_1.GRAMMAR) ? undefined :
            { varName: own(call_1.VAR_NAME), factory: own(call_1.FACTORY), grammar: own(call_1.GRAMMAR) },
        fence: (0, sdk_1.legacyFence)(name),
        rank: (0, sdk_1.legacyRank)(name),
        placeholders: (0, sdk_1.legacyPlaceholders)(name),
        package: (0, package_1.legacyPackage)(name),
        sdk: (0, sdk_1.legacySdk)(name),
        commands: (0, sdk_1.legacyCommands)(name),
    };
}
function languageOf(language) {
    if ('string' !== typeof language) {
        return language;
    }
    return 'json' === language ? language_1.JSON_LANG : legacyLanguage(language);
}
// The names resolved since the last call: a bundled target that reaches one
// has not taken its language as its own.
function legacyUses() {
    const names = [...used].sort();
    used.clear();
    return names;
}
//# sourceMappingURL=language.js.map