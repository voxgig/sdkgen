"use strict";
/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */
Object.defineProperty(exports, "__esModule", { value: true });
exports.legacyConsumer = legacyConsumer;
exports.legacyTerm = legacyTerm;
// What each bundled consumer was and wrapped before its definition declared
// `surface` and `consumes`, and the words of a surface the generator does not
// word itself before the definition declared `term`.
const CONSUMERS = {
    'go-cli': { surface: 'cli', consumes: 'go' },
    'go-mcp': { surface: 'mcp', consumes: 'go' },
    'py-data': { surface: 'data', consumes: 'py', term: { word: 'data', noun: 'data package' } },
};
function consumer(origin) {
    return Object.prototype.hasOwnProperty.call(CONSUMERS, origin) ? CONSUMERS[origin] : undefined;
}
function legacyConsumer(origin) {
    const was = consumer(origin);
    return null == was ? { surface: '', consumes: '' } :
        { surface: was.surface, consumes: was.consumes };
}
// Only while the copy still declares the surface those words were for.
function legacyTerm(origin, surface) {
    const was = consumer(origin);
    return null == was?.term || surface !== was.surface ? undefined :
        { word: was.term.word, noun: was.term.noun };
}
//# sourceMappingURL=consumer.js.map