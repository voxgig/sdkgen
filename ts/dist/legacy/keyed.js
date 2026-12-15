"use strict";
/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */
Object.defineProperty(exports, "__esModule", { value: true });
exports.canonToType = canonToType;
exports.dataArg = dataArg;
exports.packageName = packageName;
exports.entityListVar = entityListVar;
exports.exampleParts = exampleParts;
exports.exampleVarName = exampleVarName;
exports.fileExampleVarName = fileExampleVarName;
exports.introCall = introCall;
exports.isReservedName = isReservedName;
exports.listMatchArg = listMatchArg;
exports.litFor = litFor;
exports.litPair = litPair;
exports.litString = litString;
exports.matchArg = matchArg;
exports.primaryOpCall = primaryOpCall;
exports.safeVarName = safeVarName;
exports.seededList = seededList;
exports.sourceString = sourceString;
exports.stringLiteral = stringLiteral;
exports.templateSafe = templateSafe;
exports.warnEntityTypeCollisions = warnEntityTypeCollisions;
const canonType_1 = require("../helpers/canonType");
const naming_1 = require("../helpers/naming");
const exampleCall_1 = require("../helpers/exampleCall");
const opExample_1 = require("../helpers/opExample");
const opShape_1 = require("../helpers/opShape");
const sourcestring_1 = require("../helpers/sourcestring");
const language_1 = require("./language");
const package_1 = require("./package");
const packageMeta_1 = require("../helpers/packageMeta");
function canonToType(sentinel, language) {
    return (0, canonType_1.canonToType)(sentinel, (0, language_1.languageOf)(language));
}
function warnEntityTypeCollisions(entityColl, log, language) {
    return (0, opShape_1.warnEntityTypeCollisions)(entityColl, log, (0, language_1.languageOf)(language));
}
function sourceString(language, text) {
    return (0, sourcestring_1.sourceString)((0, language_1.languageOf)(language), text);
}
function stringLiteral(language, text) {
    return (0, sourcestring_1.stringLiteral)((0, language_1.languageOf)(language), text);
}
function templateSafe(language, text) {
    return (0, sourcestring_1.templateSafe)((0, language_1.languageOf)(language), text);
}
function isReservedName(name, language) {
    return (0, naming_1.isReservedName)(name, (0, language_1.languageOf)(language));
}
function safeVarName(name, language) {
    return (0, naming_1.safeVarName)(name, (0, language_1.languageOf)(language));
}
function exampleVarName(name, language) {
    return (0, naming_1.exampleVarName)(name, (0, language_1.languageOf)(language));
}
function fileExampleVarName(name, language, locals) {
    return (0, naming_1.fileExampleVarName)(name, (0, language_1.languageOf)(language), locals);
}
function entityListVar(name, language) {
    return (0, naming_1.entityListVar)(name, (0, language_1.languageOf)(language));
}
function litFor(language, type, text) {
    return (0, opExample_1.litFor)((0, language_1.languageOf)(language), type, text);
}
function litString(language, s) {
    return (0, opExample_1.litString)((0, language_1.languageOf)(language), s);
}
function litPair(language, name, value) {
    return (0, opExample_1.litPair)((0, language_1.languageOf)(language), name, value);
}
function matchArg(language, ent, op, idF, idLit) {
    return (0, opExample_1.matchArg)((0, language_1.languageOf)(language), ent, op, idF, idLit);
}
function listMatchArg(language, ent) {
    return (0, opExample_1.listMatchArg)((0, language_1.languageOf)(language), ent);
}
function seededList(language, ent, idF, key) {
    return (0, opExample_1.seededList)((0, language_1.languageOf)(language), ent, idF, key);
}
function dataArg(language, ent, op, idF) {
    return (0, opExample_1.dataArg)((0, language_1.languageOf)(language), ent, op, idF);
}
function primaryOpCall(language, eName, eLower, op, idF, ent) {
    return (0, opExample_1.primaryOpCall)((0, language_1.languageOf)(language), eName, eLower, op, idF, ent);
}
function exampleParts(language, x) {
    return (0, exampleCall_1.exampleParts)((0, language_1.languageOf)(language), x);
}
function introCall(language, x) {
    return (0, opExample_1.introCall)((0, language_1.languageOf)(language), x);
}
// A target's package name, or an ecosystem's: `npm` asked for the ts target's.
function packageName(model, name) {
    return (0, package_1.ecoPackageName)(model, name) ?? (0, packageMeta_1.packageName)(model, name);
}
//# sourceMappingURL=keyed.js.map