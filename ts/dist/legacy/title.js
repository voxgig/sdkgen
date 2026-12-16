"use strict";
/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */
Object.defineProperty(exports, "__esModule", { value: true });
exports.LANG_LABEL = void 0;
exports.langLabel = langLabel;
exports.legacyTitle = legacyTitle;
// A target's display name when its model declares no title, by the target's
// origin. A test holds each equal to the title its bundled model declares.
const LANG_LABEL = {
    c: 'C',
    clojure: 'Clojure',
    cpp: 'C++',
    csharp: 'C#',
    elixir: 'Elixir',
    go: 'Go',
    'go-cli': 'Go CLI',
    'go-mcp': 'Go MCP server',
    java: 'Java',
    js: 'JavaScript',
    kotlin: 'Kotlin',
    lua: 'Lua',
    ocaml: 'OCaml',
    perl: 'Perl',
    php: 'PHP',
    py: 'Python',
    'py-data': 'Python Data',
    rb: 'Ruby',
    rust: 'Rust',
    scala: 'Scala',
    swift: 'Swift',
    ts: 'TypeScript',
    zig: 'Zig',
};
exports.LANG_LABEL = LANG_LABEL;
function langLabel(target) {
    return LANG_LABEL[target] || target;
}
function legacyTitle(origin) {
    return Object.prototype.hasOwnProperty.call(LANG_LABEL, origin) ? LANG_LABEL[origin] : undefined;
}
//# sourceMappingURL=title.js.map