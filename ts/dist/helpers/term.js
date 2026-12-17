"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.TERM_SINCE = exports.SURFACE_TERM = void 0;
exports.ownTerm = ownTerm;
exports.termFacts = termFacts;
const resolve_1 = require("../action/resolve");
const targetLanguage_1 = require("./targetLanguage");
// The surfaces the generator words itself; a target words another with `term`.
const SURFACE_TERM = new Map([
    ['sdk', { since: '4.47.0', word: 'SDK', noun: 'SDK' }],
    ['cli', { since: '4.47.0', word: 'CLI', noun: 'CLI' }],
    ['mcp', { since: '4.47.0', word: 'MCP', noun: 'MCP server' }],
]);
exports.SURFACE_TERM = SURFACE_TERM;
const TERM_SINCE = '4.80.0';
exports.TERM_SINCE = TERM_SINCE;
function given(value) {
    return 'string' === typeof value && '' !== value;
}
function ownTerm(decl) {
    return given(decl?.term?.word) && given(decl?.term?.noun) ?
        { word: decl.term.word, noun: decl.term.noun } : null;
}
// The generator's words, else the target's own, else those an older copy of a
// bundled consumer had; with none, a document names the target by its title.
function termFacts(target) {
    for (const [name, decl] of Object.entries(target || {})) {
        if (null == decl?.fact || 'object' !== typeof decl.fact) {
            continue;
        }
        const known = SURFACE_TERM.get(decl.fact.surface);
        const before = (0, resolve_1.resolvesBundled)(decl, name) ?
            (0, targetLanguage_1.legacyTerm)(decl.fact.origin, decl.fact.surface) : undefined;
        decl.fact.term = null != known ? { word: known.word, noun: known.noun } :
            ownTerm(decl) ?? before ?? { word: '', noun: '' };
    }
}
//# sourceMappingURL=term.js.map