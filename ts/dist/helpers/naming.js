"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.isReservedName = isReservedName;
exports.safeVarName = safeVarName;
exports.exampleVarName = exampleVarName;
exports.fileExampleVarName = fileExampleVarName;
exports.entityItemsPhrase = entityItemsPhrase;
exports.entityOpPhrase = entityOpPhrase;
exports.entityListVar = entityListVar;
exports.entityCacheField = entityCacheField;
exports.entityNames = entityNames;
exports.constructorNames = constructorNames;
exports.matchTypeNames = matchTypeNames;
exports.memberNames = memberNames;
exports.prefixLeadingDigit = prefixLeadingDigit;
exports.safeNames = safeNames;
exports.typeNames = typeNames;
const opShape_1 = require("./opShape");
const text_1 = require("./text");
// The name each entity takes over a whole collection: a reserved one takes
// `suffix`, and one another entity holds the lowest free number from 2.
function safeNames(all, taken, reserved, suffix, fold = false) {
    const key = (name) => fold ? name.toLowerCase() : name;
    const held = new Set(taken.map(key));
    const out = {};
    for (const name of all) {
        let safe = reserved(name) ? name + suffix : name;
        if (safe !== name) {
            for (let n = 2; held.has(key(safe)); n++) {
                safe = name + suffix + n;
            }
            held.add(key(safe));
        }
        out[name] = safe;
    }
    return out;
}
function entityNames(entityColl) {
    return [...new Set(Object.values(entityColl || {})
            .map((e) => e?.name)
            .filter((n) => 'string' === typeof n))]
        .sort();
}
const TYPE_OPS = opShape_1.CANON_OP_ORDER;
const _typeNames = new WeakMap();
// The data type each entity declares: an escaped name never lands on one
// another entity derives. The result is kept under `key`, the caller's rule.
function typeNames(entityColl, key, reserved, fold = false) {
    const byKey = _typeNames.get(entityColl) || {};
    if (null != byKey[key]) {
        return byKey[key];
    }
    const ents = (0, opShape_1.deriveEntityNames)(entityColl);
    const all = [...new Set(ents.map((e) => String(e.Name)))].sort();
    const taken = [];
    for (const e of ents) {
        if (!reserved(e.Name)) {
            taken.push(e.Name);
        }
        for (const op of TYPE_OPS) {
            if (e.op && e.op[op]) {
                taken.push((0, opShape_1.opTypeName)(e.Name, op));
            }
        }
    }
    byKey[key] = safeNames(all, taken, reserved, 'Type', fold);
    if (null != entityColl && 'object' === typeof entityColl) {
        _typeNames.set(entityColl, byKey);
    }
    return byKey[key];
}
const _constructorNames = new WeakMap();
// The constructor each entity's class takes, as `form` writes it, numbered
// from 2 where a data, op or class name or another constructor holds it.
function constructorNames(entityColl, key, form) {
    const byKey = _constructorNames.get(entityColl) || {};
    if (null != byKey[key]) {
        return byKey[key];
    }
    const ents = (0, opShape_1.deriveEntityNames)(entityColl);
    const classes = (0, opShape_1.entityClassNames)(entityColl);
    const taken = new Set(Object.values(classes));
    for (const e of ents) {
        taken.add(e.Name);
        for (const op of TYPE_OPS) {
            if (e.op && e.op[op]) {
                taken.add((0, opShape_1.opTypeName)(e.Name, op));
            }
        }
    }
    const out = {};
    for (const e of ents) {
        const base = form(classes[e.name]);
        let name = base;
        for (let n = 2; taken.has(name); n++) {
            name = base + n;
        }
        taken.add(name);
        out[e.name] = name;
    }
    byKey[key] = out;
    if (null != entityColl && 'object' === typeof entityColl) {
        _constructorNames.set(entityColl, byKey);
    }
    return out;
}
// The member a type declares for each of `names`, as `form` writes it: a name
// that is its own form keeps it, and one that meets it is numbered from 2.
function memberNames(names, form) {
    const taken = new Set(names.filter((name) => name === form(name)));
    return names.map((name) => {
        const base = form(name);
        if (name === base)
            return name;
        let member = base;
        for (let n = 2; taken.has(member); n++) {
            member = base + n;
        }
        taken.add(member);
        return member;
    });
}
const _matchTypeNames = new WeakMap();
// The type an entity's match takes, `<Name>Match`, numbered from 2 where a
// data, op or class name, a name the rule holds, or another match type has it.
function matchTypeNames(entityColl, key, rule = {}) {
    const byKey = _matchTypeNames.get(entityColl) || {};
    if (null != byKey[key]) {
        return byKey[key];
    }
    const ents = (0, opShape_1.deriveEntityNames)(entityColl);
    const held = new Set(Object.values((0, opShape_1.entityClassNames)(entityColl)));
    if (null != rule.held) {
        rule.held(entityColl).forEach((n) => held.add(n));
    }
    for (const e of ents) {
        held.add(null != rule.typeName ? rule.typeName(e, entityColl) : e.Name);
        for (const op of TYPE_OPS) {
            if (e.op && e.op[op]) {
                held.add((0, opShape_1.opTypeName)(e.Name, op));
            }
        }
    }
    const out = {};
    for (const e of ents) {
        let name = e.Name + 'Match';
        for (let n = 2; held.has(name); n++) {
            name = e.Name + 'Match' + n;
        }
        held.add(name);
        out[e.name] = name;
    }
    byKey[key] = out;
    if (null != entityColl && 'object' === typeof entityColl) {
        _matchTypeNames.set(entityColl, byKey);
    }
    return out;
}
function isReservedName(name, language) {
    return true === language.reserved?.has(name);
}
// The name, with a trailing `_` where the language reserves it.
function safeVarName(name, language) {
    return isReservedName(name, language) ? name + '_' : name;
}
// Backing fields the generated SDK object already holds, in every target that
// caches its entity accessors in `_<name>`: an accessor's cache slot of the
// same name would hand back the SDK's own field.
const SDK_FIELDS = new Set([
    'binary', 'client', 'entctx', 'op_allowed', 'op_denied', 'options', 'raw_request', 'rootctx',
    'secrets', 'utility',
]);
function entityCacheField(name) {
    return SDK_FIELDS.has(String(name).toLowerCase()) ? name + '_' : name;
}
function exampleVarName(name, language) {
    const v = safeVarName(name, language);
    if ('client' === v)
        return v + '_';
    if ((language.globals || []).includes(v))
        return v + '_';
    return v;
}
// A file example's variable for its entity: the entity's usual example name,
// unless the example declares that name for something of its own.
function fileExampleVarName(name, language, locals) {
    let v = exampleVarName(name, language);
    while (locals.includes(v)) {
        v += '_';
    }
    return v;
}
// Plurals go on a fixed noun, never on an entity name.
function entityItemsPhrase(name) {
    return 'the ' + name + ' items';
}
// What an example's call does, as the comment over it says.
function entityOpPhrase(op, name) {
    return op.charAt(0).toUpperCase() + op.slice(1) +
        ('create' === op ? ' a new ' : ' a specific ') + name;
}
// The variable holding a list result, from the variable for one of its items.
function entityListVar(name, language) {
    const base = (0, text_1.trimCharEnd)(String(name), '_');
    if ('kebab' === language.words)
        return base + '-list';
    if ('snake' === language.words)
        return base + '_list';
    return base + 'List';
}
function prefixLeadingDigit(s) {
    if (null == s || '' === s)
        return s;
    const first = s.charCodeAt(0);
    if (first < 48 || first > 57)
        return s;
    const letter = s.match(/[a-zA-Z]/);
    const upper = null != letter && letter[0] >= 'A' && letter[0] <= 'Z';
    return (upper ? 'N' : 'n') + s;
}
//# sourceMappingURL=naming.js.map