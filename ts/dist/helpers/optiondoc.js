"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.chooseOptionDescs = chooseOptionDescs;
exports.optionDocRows = optionDocRows;
exports.optionDocFacts = optionDocFacts;
exports.optionDocTexts = optionDocTexts;
exports.optionType = optionType;
const apidef_1 = require("@voxgig/apidef");
const utility_1 = require("../utility");
const canonSpec_1 = require("./canonSpec");
const doctext_1 = require("./doctext");
const optspec_1 = require("./optspec");
const S_CHILD = (0, canonSpec_1.sentinel)('CHILD');
const S_OPEN = (0, canonSpec_1.sentinel)('OPEN');
function isMap(v) {
    return null != v && 'object' === typeof v && !Array.isArray(v);
}
function isSentinel(v) {
    return 'string' === typeof v && /^`\$/.test(v);
}
// Struct's own keys, and internal keys wrapped in double underscores, name no option.
function isOptionKey(key) {
    return !isSentinel(key) && !/^__\w+__$/.test(key);
}
// A map whose keys the caller chooses is one row; any other map is a block.
function isOpenMap(spec) {
    return undefined !== spec[S_CHILD] || true === spec[S_OPEN] ||
        0 === Object.keys(spec).filter(isOptionKey).length;
}
// Struct's word for a spec, as the feature reference prints a type.
function optionType(spec) {
    if (isMap(spec)) {
        return 'map';
    }
    if (Array.isArray(spec)) {
        const members = (0, canonSpec_1.isAnyOf)(spec) ? (0, canonSpec_1.alternatives)(spec) : isSentinel(spec[0]) ? spec.slice(1) : null;
        return null == members ? 'list' : [...new Set(members.map(optionType))].join(' | ');
    }
    return isSentinel(spec) ? (0, doctext_1.sentinelName)(spec) : typeof spec;
}
// What validate fills for an absent option.
function specDefault(spec) {
    if (isMap(spec)) {
        return Object.fromEntries(Object.keys(spec).filter(isOptionKey)
            .map((key) => [key, specDefault(spec[key])])
            .filter(([, dflt]) => undefined !== dflt));
    }
    return Array.isArray(spec) || isSentinel(spec) ? undefined : spec;
}
// The generated config's value, else the spec's. A map's empty entries set
// nothing, and a map left with no entry has no default.
function startValue(spec, configured) {
    if (!isMap(spec)) {
        return undefined === configured ? specDefault(spec) : configured;
    }
    const entries = Object.entries({ ...specDefault(spec), ...(isMap(configured) ? configured : {}) })
        .filter(([, v]) => !(isMap(v) && 0 === Object.keys(v).length));
    return 0 === entries.length ? undefined : Object.fromEntries(entries);
}
function valueAt(obj, path) {
    return path.reduce((at, key) => isMap(at) ? at[key] : undefined, obj);
}
// One row per option of the assembled spec, in name order. A block's members
// are rows of their own, named by their dotted path, and the block is a row
// before them where `optdoc` describes it.
function optionDocRows(model) {
    const kit = model?.main?.[apidef_1.KIT];
    if (!isMap(kit?.optspec)) {
        return [];
    }
    const configured = (0, utility_1.configOptions)(model);
    const docs = isMap(kit.optdoc) ? kit.optdoc : {};
    const rows = [];
    // A block's value leaves out the members whose own default is not printed.
    const shown = (value, name) => !isMap(value) ? value :
        Object.fromEntries(Object.entries(value)
            .filter(([key]) => true !== docs[name + '.' + key]?.credential)
            .map(([key, member]) => [key, shown(member, name + '.' + key)]));
    const walk = (spec, path) => {
        for (const key of Object.keys(spec).filter(isOptionKey).sort()) {
            const at = [...path, key];
            const name = at.join('.');
            const block = isMap(spec[key]) && !isOpenMap(spec[key]);
            if (!block || isMap(docs[name])) {
                const doc = isMap(docs[name]) ? docs[name] : {};
                const credential = true === doc.credential;
                rows.push({
                    name,
                    type: optionType(spec[key]),
                    value: credential ? undefined : shown(startValue(spec[key], valueAt(configured, at)), name),
                    desc: 'string' === typeof doc.desc ? doc.desc : '',
                    required: 'string' === typeof doc.required ? doc.required : '',
                    credential,
                });
            }
            if (block) {
                walk(spec[key], at);
            }
        }
    };
    walk((0, optspec_1.assembledOptionSpec)(model), []);
    return rows;
}
// Each row's fact, in table order; its escaped texts are placed beside it.
function optionDocFacts(rows, decided) {
    return Object.fromEntries(rows.map((row) => [row.name, {
            name: row.name,
            credential: row.credential,
            listed: false !== (isMap(decided) ? decided[row.name]?.listed : undefined),
        }]));
}
function optionDocTexts(kit, rows) {
    const texts = [];
    const add = (row, part, raw) => texts.push({ raw, vendor: false, at: kit, path: ['optdoc', row.name, part] });
    for (const row of rows) {
        add(row, 'type', row.type);
        if (undefined !== row.value) {
            add(row, 'value', (0, doctext_1.renderValue)(row.value));
        }
        if ('' !== row.desc) {
            add(row, 'desc', row.desc);
        }
        if ('' !== row.required) {
            add(row, 'required', row.required);
        }
    }
    return texts;
}
// Once the auth facts are known, a row's escaped `required` text replaces its desc.
function chooseOptionDescs(kit, rows) {
    const required = true === kit.fact?.auth?.required;
    for (const row of rows) {
        const doc = kit.fact?.optdoc?.[row.name];
        if (isMap(doc) && undefined !== doc.required) {
            if (required) {
                doc.desc = doc.required;
            }
            delete doc.required;
        }
    }
}
//# sourceMappingURL=optiondoc.js.map