"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.documentOrder = documentOrder;
exports.externalName = externalName;
exports.surfaceName = surfaceName;
exports.surfaceOf = surfaceOf;
const types_1 = require("../types");
const facts_1 = require("./facts");
const targetLanguage_1 = require("./targetLanguage");
// A surface the generator branches on or the target words itself; '' for any
// other, which a document names by the target's title alone.
function surfaceOf(target) {
    return '' === (0, facts_1.fact)(target, 'term').word ? '' : (0, facts_1.fact)(target, 'surface');
}
function surfaceName(target) {
    return titledSurface(String((0, facts_1.fact)(target, 'title')), (0, facts_1.fact)(target, 'term').noun);
}
// The title and the noun for what the target is, with the noun's words the
// title already ends with said once: "<title> CLI", not "<title> CLI CLI".
function titledSurface(titleText, nounText) {
    const title = titleText.split(' ');
    const noun = ('' === nounText ? 'package' : nounText).split(' ');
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
    const name = titledSurface(target.title, target.term.noun);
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