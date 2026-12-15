"use strict";
/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */
Object.defineProperty(exports, "__esModule", { value: true });
exports.targetLanguage = targetLanguage;
const types_1 = require("../types");
const utility_1 = require("../utility");
const language_1 = require("../legacy/language");
// A target that supplies no language module reads as the language its
// origin had before targets owned theirs.
function targetLanguage(ctx$, target) {
    const name = target?.name;
    const own = (0, utility_1.loadOptional)(ctx$, `./cmp/${name}/Language_${name}`)?.LANG;
    if (null != own) {
        return own;
    }
    const orig = ctx$?.model?.main?.[types_1.KIT]?.target?.[name]?.origname;
    return (0, language_1.legacyLanguage)((null != orig && '' !== orig) ? String(orig) : String(name));
}
//# sourceMappingURL=targetLanguage.js.map