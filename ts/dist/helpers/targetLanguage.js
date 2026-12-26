"use strict";
/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */
Object.defineProperty(exports, "__esModule", { value: true });
exports.legacyTitle = exports.legacyTerm = exports.legacyProjectPackages = exports.legacyConsumer = void 0;
exports.bindTargets = bindTargets;
exports.languageFor = languageFor;
exports.wordingFor = wordingFor;
exports.targetLanguage = targetLanguage;
exports.targetWording = targetWording;
const types_1 = require("../types");
const utility_1 = require("../utility");
const consumer_1 = require("../legacy/consumer");
Object.defineProperty(exports, "legacyConsumer", { enumerable: true, get: function () { return consumer_1.legacyConsumer; } });
Object.defineProperty(exports, "legacyTerm", { enumerable: true, get: function () { return consumer_1.legacyTerm; } });
const language_1 = require("../legacy/language");
const package_1 = require("../legacy/package");
Object.defineProperty(exports, "legacyProjectPackages", { enumerable: true, get: function () { return package_1.legacyProjectPackages; } });
const title_1 = require("../legacy/title");
Object.defineProperty(exports, "legacyTitle", { enumerable: true, get: function () { return title_1.legacyTitle; } });
const wording_1 = require("../legacy/wording");
// A lookup on the model itself, which a copy of the model, a fresh load of
// this module and a reader that wraps the model's objects all pass on.
const BOUND = Symbol.for('@voxgig/sdkgen/targets');
// A target that supplies no module reads as its origin did before targets
// owned theirs. `base` says where the targets' compiled components are.
function supplied(base, model, name) {
    const own = (file, key) => null == base ? undefined :
        (0, utility_1.loadOptional)(base, `./cmp/${name}/${file}_${name}`)?.[key];
    const orig = model?.main?.[types_1.KIT]?.target?.[name]?.origname;
    const origin = (null != orig && '' !== orig) ? String(orig) : String(name);
    return {
        language: own('Language', 'LANG') ?? (0, language_1.legacyLanguage)(origin),
        wording: own('Wording', 'WORDING') ?? (0, wording_1.legacyWording)(origin),
    };
}
// Once for a generation: a helper that is given only the model then reads
// what each of its targets supplies.
function bindTargets(model, folder) {
    const targets = new Map();
    for (const name of Object.keys(model?.main?.[types_1.KIT]?.target ?? {})) {
        targets.set(name, supplied({ folder }, model, name));
    }
    model[BOUND] = (name) => targets.get(name);
}
function suppliedBy(model, name, base) {
    const lookup = null != model && 'object' === typeof model ? model[BOUND] : undefined;
    return ('function' === typeof lookup ? lookup(name) : undefined) ?? supplied(base, model, name);
}
function languageFor(model, name) {
    return suppliedBy(model, name).language;
}
function wordingFor(model, name) {
    return suppliedBy(model, name).wording;
}
function targetLanguage(ctx$, target) {
    return suppliedBy(ctx$?.model, target?.name, ctx$).language;
}
function targetWording(ctx$, target) {
    return suppliedBy(ctx$?.model, target?.name, ctx$).wording;
}
//# sourceMappingURL=targetLanguage.js.map