"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.titleFacts = titleFacts;
const targetLanguage_1 = require("./targetLanguage");
function given(value) {
    return null != value && '' !== value;
}
// The title fact: the declared title, else the label an origin had before
// its definition declared one, else the key. Code, not a rule: aontu has no
// fallback for a member's absent field (aontu-lang/aontu#849).
function titleFacts(target) {
    for (const [name, t] of Object.entries(target || {})) {
        const decl = t;
        if (null != decl?.fact && 'object' === typeof decl.fact) {
            decl.fact.title = given(decl.title) ? String(decl.title) :
                ((0, targetLanguage_1.legacyTitle)(decl.fact.origin) ?? name);
        }
    }
}
//# sourceMappingURL=title.js.map