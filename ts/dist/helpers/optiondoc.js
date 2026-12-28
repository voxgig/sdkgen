"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.chooseOptionDescs = chooseOptionDescs;
exports.featureOptionTexts = featureOptionTexts;
exports.optionDocRows = optionDocRows;
exports.optionDocFacts = optionDocFacts;
exports.optionDocTexts = optionDocTexts;
exports.optionType = optionType;
const apidef_1 = require("@voxgig/apidef");
const utility_1 = require("../utility");
const applicability_1 = require("./applicability");
const canonSpec_1 = require("./canonSpec");
const doctext_1 = require("./doctext");
const option_1 = require("./option");
const S_CHILD = (0, canonSpec_1.sentinel)('CHILD');
const S_OPEN = (0, canonSpec_1.sentinel)('OPEN');
function isMap(v) {
    return null != v && 'object' === typeof v && !Array.isArray(v);
}
function isSentinel(v) {
    return 'string' === typeof v && /^`\$/.test(v);
}
// A map whose keys the caller chooses is one row; any other map is a block.
function isOpenMap(spec) {
    return undefined !== spec[S_CHILD] || true === spec[S_OPEN] ||
        0 === Object.keys(spec).filter(option_1.isOptionKey).length;
}
// Struct's word for a spec, as the feature reference prints a type.
function optionType(spec) {
    if (isMap(spec)) {
        return 'map';
    }
    if (Array.isArray(spec)) {
        if (S_CHILD === spec[0]) {
            return 'list';
        }
        const members = (0, canonSpec_1.isAnyOf)(spec) ? (0, canonSpec_1.alternatives)(spec) : isSentinel(spec[0]) ? spec.slice(1) : null;
        return null == members ? 'list' : [...new Set(members.map(optionType))].join(' | ');
    }
    return isSentinel(spec) ? (0, doctext_1.sentinelName)(spec) : typeof spec;
}
// What validate fills for an absent option.
function specDefault(spec) {
    if (isMap(spec)) {
        return Object.fromEntries(Object.keys(spec).filter(option_1.isOptionKey)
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
// A record typed apart from its default: the spec holds the type, the table the default.
function typedDefault(rec) {
    return undefined === rec?.type ? undefined : rec.default;
}
function valueAt(obj, path) {
    return path.reduce((at, key) => isMap(at) ? at[key] : undefined, obj);
}
// A group's place in the table: the concerns in their order, then any other
// group by name, then rows with none.
function groupRank(group) {
    const at = option_1.OPTION_GROUPS.indexOf(group);
    return -1 < at ? [at, ''] : '' === group ? [option_1.OPTION_GROUPS.length + 1, ''] :
        [option_1.OPTION_GROUPS.length, group];
}
function byGroup(a, b) {
    const [ra, ga] = groupRank(a.group);
    const [rb, gb] = groupRank(b.group);
    return ra - rb || (ga < gb ? -1 : ga > gb ? 1 : 0) || (a.name < b.name ? -1 : a.name > b.name ? 1 : 0);
}
// One row per option of the assembled spec, by group and then by name. A
// block's members are rows of their own, named by their dotted path, and the
// block is a row before them where a record is set at its path.
function optionDocRows(model, records) {
    const client = new Map(records
        .filter((rec) => rec.active && null == rec.feature)
        .map((rec) => [rec.path, rec]));
    if (0 === client.size) {
        return [];
    }
    const configured = (0, option_1.clone)((0, utility_1.configOptions)(model));
    (0, option_1.placeDefaults)(records, configured, {});
    const rows = [];
    // A block's value leaves out the members whose own default is not printed.
    const shown = (value, name) => !isMap(value) ? value :
        Object.fromEntries(Object.entries(value)
            .filter(([key]) => true !== client.get(name + '.' + key)?.secret)
            .map(([key, member]) => [key, shown(member, name + '.' + key)]));
    const walk = (spec, path) => {
        for (const key of Object.keys(spec).filter(option_1.isOptionKey).sort()) {
            const at = [...path, key];
            const name = at.join('.');
            const block = isMap(spec[key]) && !isOpenMap(spec[key]);
            const rec = client.get(name);
            if (!block || undefined !== rec) {
                const credential = true === rec?.secret;
                rows.push({
                    name,
                    id: rec?.name,
                    group: rec?.group ?? '',
                    type: optionType(true === rec?.required ? rec.type ?? spec[key] : spec[key]),
                    value: credential ? undefined : shown(startValue(spec[key], valueAt(configured, at) ?? typedDefault(rec)), name),
                    desc: rec?.desc ?? '',
                    required: rec?.when?.required.desc ?? '',
                    credential,
                });
            }
            if (block) {
                walk(spec[key], at);
            }
        }
    };
    walk((0, option_1.assembleOptionSpec)(records, (0, applicability_1.targetFeatures)(model, undefined), undefined, (0, option_1.legacyRoot)(model.main[apidef_1.KIT])), []);
    return rows.sort(byGroup);
}
// Each row's fact, in table order; its escaped texts are placed beside it.
// `decided` is keyed by record id.
function optionDocFacts(rows, decided) {
    return Object.fromEntries(rows.map((row) => [row.name, {
            name: row.name,
            ...(null == row.id ? {} : { id: row.id }),
            group: row.group,
            credential: row.credential,
            listed: false !== (isMap(decided) && null != row.id ? decided[row.id]?.listed : undefined),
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
// Each option of a feature by the name a caller sets it under: its default,
// else its type, beside the feature.
function featureOptionTexts(kit, records) {
    return Object.values(kit.feature ?? {}).flatMap((feat) => (0, option_1.featureOptions)(feat, records).map(([name, rec]) => {
        const typed = undefined === rec.default || rec.secret;
        return {
            raw: typed ? optionType(rec.type ?? rec.default) : (0, doctext_1.renderValue)(rec.default),
            vendor: false, at: feat, path: ['option', name, typed ? 'type' : 'value'],
        };
    }));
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