"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.EXAMPLE_LANGS = void 0;
exports.helperLang = helperLang;
exports.primaryOpCall = primaryOpCall;
exports.idLiteral = idLiteral;
exports.requiredItems = requiredItems;
exports.requestExampleItems = requestExampleItems;
exports.sendsId = sendsId;
exports.matchExampleItems = matchExampleItems;
exports.matchArg = matchArg;
exports.listMatchArg = listMatchArg;
exports.seededList = seededList;
exports.dataArg = dataArg;
exports.dataItems = dataItems;
exports.exampleArgItems = exampleArgItems;
exports.javaMap = javaMap;
exports.javaMapOf = javaMapOf;
exports.javaMapItems = javaMapItems;
exports.litFor = litFor;
exports.litPair = litPair;
exports.litString = litString;
const canonType_1 = require("./canonType");
const opShape_1 = require("./opShape");
const naming_1 = require("./naming");
// The call languages, in the order a reader is likeliest to want one.
const EXAMPLE_LANGS = ['ts', 'js', 'py', 'go', 'php', 'rb', 'lua'];
exports.EXAMPLE_LANGS = EXAMPLE_LANGS;
// The language of a section shared by every target: its own, else TypeScript.
function helperLang(target) {
    return EXAMPLE_LANGS.includes(target) ? target : 'ts';
}
function cap(s) {
    return s.charAt(0).toUpperCase() + s.slice(1);
}
const NULL_LIT = {
    ts: 'null', js: 'null', py: 'None', php: 'null', rb: 'nil', lua: 'nil', go: 'nil', json: 'null',
};
// A type-correct literal for a canonical type sentinel, in the target language.
function litFor(lang, type, text = 'example') {
    const k = (0, canonType_1.canonScalarKey)(type);
    if ('NULL' === k)
        return NULL_LIT[lang];
    if ('INTEGER' === k || 'NUMBER' === k)
        return '1';
    if ('BOOLEAN' === k)
        return 'py' === lang ? 'True' : ('rb' === lang ? 'true' : 'true');
    if ('ARRAY' === k)
        return ('lua' === lang) ? '{}' : ('go' === lang ? '[]any{}' : '[]');
    // PHP has no `{}` literal (`["data" => {}]` does not parse) and its arrays
    // serve as maps; Ruby and Lua spell an empty map their own way too.
    if ('OBJECT' === k) {
        if ('go' === lang)
            return 'map[string]any{}';
        if ('php' === lang)
            return '[]';
        if ('rb' === lang)
            return '{}';
        if ('lua' === lang)
            return '{}';
        if ('py' === lang)
            return '{}';
        return '{}';
    }
    return `"${text}"`;
}
function idLiteral(ent, op, idF) {
    if (null == idF)
        return '"example_id"';
    const item = (0, opShape_1.opRequestShape)(ent, op).items.find((it) => it.name === idF);
    const k = (0, canonType_1.canonScalarKey)(item && item.type);
    return ('INTEGER' === k || 'NUMBER' === k) ? '1' : '"example_id"';
}
// A string literal in the target language.
function litString(lang, s) {
    switch (lang) {
        case 'php': return `"${s.replace(/[\\"$]/g, '\\$&')}"`;
        case 'rb': return JSON.stringify(s).replace(/#(?=[{$@])/g, '\\#');
        case 'lua': return (0, naming_1.luaString)(s);
        case 'ts':
        case 'js': return (0, naming_1.jsQuote)(s);
        default: return JSON.stringify(s);
    }
}
function litPair(lang, name, value) {
    switch (lang) {
        case 'php':
        case 'rb': return `${litString(lang, name)} => ${value}`;
        case 'lua': return `${(0, naming_1.luaKey)(name)} = ${value}`;
        case 'ts':
        case 'js': return `${(0, naming_1.jsKey)(name)}: ${value}`;
        default: return `${litString(lang, name)}: ${value}`;
    }
}
// The members an example call must give. Points of one route that each need
// a selector of their own share none, so the example takes the point that
// needs fewest when no point is reached by those every point needs.
function requiredItems(ent, op) {
    const needed = (e) => (0, opShape_1.opRequestShape)(e, op).items.filter((it) => !it.optional);
    const items = needed(ent);
    const given = items.map((it) => it.name);
    const points = (0, opShape_1.selectablePoints)(ent?.op?.[op]);
    if (points.length < 2 || points.some((pt) => (0, opShape_1.pointRequires)(pt).every((n) => given.includes(n)))) {
        return items;
    }
    const fewest = points.reduce((a, b) => (0, opShape_1.pointRequires)(b).length < (0, opShape_1.pointRequires)(a).length ? b : a);
    return needed({ ...ent, op: { ...ent.op, [op]: { ...ent.op[op], points: [fewest] } } });
}
// Shape-ordered request members, required as requiredItems decides, so an example reaches a route.
function requestExampleItems(ent, op) {
    const required = new Set(requiredItems(ent, op).map((it) => it.name));
    return (0, opShape_1.opRequestShape)(ent, op).items.map((it) => ({ ...it, optional: !required.has(it.name) }));
}
function sendsId(ent, op, idF) {
    return null != idF && (0, opShape_1.opRequestShape)(ent, op).items.some((it) => it.name === idF);
}
// A load or remove example's members: requiredItems and the id, in shape order.
function matchExampleItems(ent, op, idF) {
    const required = Object.create(null);
    requiredItems(ent, op).forEach((it) => { required[it.name] = it; });
    return (0, opShape_1.opRequestShape)(ent, op).items
        .filter((it) => null != required[it.name] || it.name === idF)
        .map((it) => required[it.name] || it);
}
function matchArg(lang, ent, op, idF, idLit) {
    const items = requiredItems(ent, op);
    if (0 === items.length)
        return 'go' === lang ? 'nil' : ('json' === lang ? '{}' : '');
    const pairs = items.map((it) => litPair(lang, it.name, it.name === idF ? idLit : litFor(lang, it.type)));
    switch (lang) {
        case 'py': return `{${pairs.join(', ')}}`;
        case 'php': return `[${pairs.join(', ')}]`;
        case 'go': return `map[string]any{${pairs.join(', ')}}`;
        default: return `{ ${pairs.join(', ')} }`;
    }
}
// Java's Map.of has an overload per pair count up to ten, and Map.ofEntries takes any.
function javaMap(count, pkg = '') {
    const many = 10 < count;
    return {
        open: pkg + (many ? 'Map.ofEntries(' : 'Map.of('),
        pair: (kv) => many ? pkg + 'Map.entry(' + kv + ')' : kv,
    };
}
function javaMapOf(pairs, pkg = '') {
    const map = javaMap(pairs.length, pkg);
    return map.open + pairs.map(map.pair).join(', ') + ')';
}
// Map.of rejects a null value, so a Java or Scala map leaves out a null-only member.
function javaMapItems(items) {
    return items.filter((it) => 'NULL' !== (0, canonType_1.canonScalarKey)(it.type));
}
// A list's required route and query parameters.
function listMatchArg(lang, ent) {
    return matchArg(lang, ent, 'list', null, '');
}
// A test-mode list call's pairs and the record seeded for it: the mock gives a
// seeded record its key as `id`, so `id` and the load key are sent as that key.
function seededList(lang, ent, idF, key) {
    const items = [...requiredItems(ent, 'list')]
        .sort((a, b) => (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1));
    const lit = (it) => litFor(lang, it.type, it.name === idF || 'id' === it.name ? key : 'example');
    const record = new Map(null == idF ? [] : [[idF, `"${key}"`]]);
    items.forEach((it) => record.set(it.name, 'id' === it.name ? `"${key}"` : lit(it)));
    return {
        call: items.map((it) => litPair(lang, it.name, lit(it))),
        record: [...record].map(([name, value]) => litPair(lang, name, value)),
    };
}
// An update or patch addressed only by id and route also changes a field.
function dataItems(ent, op, idF) {
    const routed = new Set((0, opShape_1.opParams)(ent?.op?.[op]).map((p) => p.n));
    const addresses = (it) => it.name === idF || it.name === 'id' || routed.has(it.name);
    const items = requestExampleItems(ent, op)
        .filter((it) => (it.name !== idF && it.name !== 'id') || !it.optional);
    const required = items.filter((it) => !it.optional);
    const changed = ('update' === op || 'patch' === op) && required.every(addresses) ?
        items.filter((it) => it.optional && !addresses(it)).slice(0, 1) : [];
    return required.length ? [...required, ...changed] : items.slice(0, 3);
}
function dataArg(lang, ent, op, idF) {
    const chosen = dataItems(ent, op, idF);
    const pairs = chosen.map((it) => litPair(lang, it.name, litFor(lang, it.type)));
    switch (lang) {
        case 'php': return `[${pairs.join(', ')}]`;
        case 'lua': return `{ ${pairs.join(', ')} }`;
        case 'go': return `map[string]any{${pairs.join(', ')}}`;
        default: return `{ ${pairs.join(', ')} }`;
    }
}
// The members a primary-op example sends: those matchArg, listMatchArg and
// dataArg write, each marked when it carries the entity's id.
function exampleArgItems(ent, op, idF) {
    const item = (it, id) => ({ name: it.name, type: it.type, id });
    if ('list' === op) {
        return requiredItems(ent, 'list').map((it) => item(it, false));
    }
    if ('load' === op || 'remove' === op) {
        return requiredItems(ent, op).map((it) => item(it, it.name === idF));
    }
    if ('create' === op || 'update' === op || 'patch' === op) {
        return dataItems(ent, op, idF).map((it) => item(it, false));
    }
    return [];
}
// Render the entity's PRIMARY-op invocation in `lang`. `eName` is the
// Capitalised entity name, `eLower` the variable-safe lowercase name, `op` the
// primary op name. Method spelling / factory syntax follow each language's
// idiom (Go PascalCase + ctrl arg, Lua `:` calls, Ruby paren-less factory).
function primaryOpCall(lang, eName, eLower, op, idF, ent) {
    const isMatch = 'load' === op || 'remove' === op;
    const isList = 'list' === op;
    const isData = 'create' === op || 'update' === op || 'patch' === op;
    const idLit = idLiteral(ent, op, idF);
    const method = 'go' === lang ? cap(op) : op;
    let factory;
    let sep;
    if ('go' === lang) {
        factory = `client.${eName}(nil)`;
        sep = '.';
    }
    else if ('lua' === lang) {
        factory = `client:${eName}()`;
        sep = ':';
    }
    else if ('rb' === lang) {
        factory = `client.${eName}`;
        sep = '.';
    }
    // php mangles an accessor that would collide with an SDK class member
    // (see phpEntityAccessor); the example has to call the name that is
    // actually declared, or it invokes the SDK's own method instead.
    else if ('php' === lang) {
        factory = `$client->${(0, naming_1.phpEntityAccessor)(eName)}()`;
        sep = '->';
    }
    else {
        factory = `client.${eName}()`;
        sep = '.';
    }
    let arg;
    if (isList) {
        arg = listMatchArg(lang, ent);
    }
    else if (isMatch) {
        arg = matchArg(lang, ent, op, idF, idLit);
    }
    else if (isData) {
        arg = dataArg(lang, ent, op, idF);
    }
    else {
        arg = 'go' === lang ? 'nil' : '';
    }
    if ('go' === lang) {
        arg = arg + ', nil';
    }
    const expr = `${factory}${sep}${method}(${arg})`;
    const resultVar = isList ? (0, naming_1.entityListVar)(eLower, lang) : eLower;
    return { expr, resultVar, isVoid: 'remove' === op };
}
//# sourceMappingURL=opExample.js.map