"use strict";
/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */
Object.defineProperty(exports, "__esModule", { value: true });
exports.JSON_LANG = void 0;
// JSON is the generator's own notation for data, which every target embeds.
const JSON_LANG = {
    name: 'json',
    string: { dollar: '\\u0024', literal: JSON.stringify },
    example: { noMatch: '{}' },
};
exports.JSON_LANG = JSON_LANG;
//# sourceMappingURL=language.js.map