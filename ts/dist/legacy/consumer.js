"use strict";
/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */
Object.defineProperty(exports, "__esModule", { value: true });
exports.legacyConsumer = legacyConsumer;
// What each bundled consumer was and wrapped before its definition declared
// `surface` and `consumes`.
const CONSUMERS = {
    'go-cli': { surface: 'cli', consumes: 'go' },
    'go-mcp': { surface: 'mcp', consumes: 'go' },
    'py-data': { surface: 'data', consumes: 'py' },
};
function legacyConsumer(origin) {
    return Object.prototype.hasOwnProperty.call(CONSUMERS, origin) ?
        CONSUMERS[origin] : { surface: '', consumes: '' };
}
//# sourceMappingURL=consumer.js.map