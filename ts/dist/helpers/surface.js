"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.SURFACE_WORD = exports.SURFACE_SINCE = exports.SURFACES = void 0;
exports.documentOrder = documentOrder;
exports.externalName = externalName;
exports.surfaceName = surfaceName;
exports.surfaceOf = surfaceOf;
const types_1 = require("../types");
const facts_1 = require("./facts");
const targetLanguage_1 = require("./targetLanguage");
// What the `surface` slot may hold, with the release that first reads each
// word. A document names a target with any other word by its title alone.
const SURFACE_SINCE = {
    sdk: '4.47.0',
    cli: '4.47.0',
    mcp: '4.47.0',
    data: '4.47.0',
    'seneca-provider': '4.47.0',
};
exports.SURFACE_SINCE = SURFACE_SINCE;
const SURFACES = Object.keys(SURFACE_SINCE);
exports.SURFACES = SURFACES;
const SURFACE_WORD = {
    sdk: 'SDK',
    cli: 'CLI',
    mcp: 'MCP',
    data: 'data',
    'seneca-provider': 'Seneca provider',
};
exports.SURFACE_WORD = SURFACE_WORD;
const SURFACE_NOUN = {
    sdk: 'SDK',
    cli: 'CLI',
    mcp: 'MCP server',
    data: 'data package',
    'seneca-provider': 'Seneca provider',
};
function knownSurface(surface) {
    return SURFACES.includes(surface) ? surface : '';
}
function surfaceOf(target) {
    return knownSurface((0, facts_1.fact)(target, 'surface'));
}
function surfaceName(target) {
    return titledSurface(String((0, facts_1.fact)(target, 'title')), surfaceOf(target));
}
// The title and the noun for what the target is, with the noun's words the
// title already ends with said once: "<title> CLI", not "<title> CLI CLI".
function titledSurface(titleText, surface) {
    const title = titleText.split(' ');
    const noun = (SURFACE_NOUN[knownSurface(surface)] ?? 'package').split(' ');
    for (let k = Math.min(title.length, noun.length); 0 < k; k--) {
        if (title.slice(-k).join(' ').toLowerCase() === noun.slice(0, k).join(' ').toLowerCase()) {
            return [...title, ...noun.slice(k)].join(' ');
        }
    }
    return [...title, ...noun].join(' ');
}
// A target the `external` fact lists, as this repository's documents name it:
// linked to its own repository when the model names one.
function externalName(target) {
    const name = titledSurface(target.title, target.surface);
    return '' === target.url ? name : `[${name}](${target.url})`;
}
// The languages in the project's order, by origin, or by their own ranks
// where it gives none; then the rest, then the CLI and MCP server.
function documentOrder(model, targets) {
    const order = (0, types_1.getModelPath)(model, `main.${types_1.KIT}.config.docs_order`, { only_active: false, required: false }) || [];
    const place = (t) => {
        const at = 0 < order.length ? order.indexOf((0, facts_1.fact)(t, 'origin')) :
            ((0, targetLanguage_1.languageFor)(model, t.name).rank ?? -1);
        if (-1 !== at)
            return [0, at];
        const surface = surfaceOf(t);
        return ['cli' === surface ? 2 : 'mcp' === surface ? 3 : 1, 0];
    };
    return targets.slice().sort((a, b) => {
        const x = place(a);
        const y = place(b);
        return x[0] - y[0] || x[1] - y[1];
    });
}
//# sourceMappingURL=surface.js.map