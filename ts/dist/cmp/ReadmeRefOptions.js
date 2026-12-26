"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.ReadmeRefOptions = void 0;
exports.optionDocs = optionDocs;
const jostraca_1 = require("jostraca");
const apidef_1 = require("@voxgig/apidef");
const component_1 = require("../helpers/component");
const facts_1 = require("../helpers/facts");
const optspec_1 = require("../helpers/optspec");
const optionkey_1 = require("../helpers/optionkey");
// The server variables of a templated URL, on the row a caller passes them in,
// and a mark on each row a live client is refused without.
function withRequired(model, rows) {
    const svars = (0, facts_1.fact)(model.main[apidef_1.KIT], 'server');
    const id = (0, optionkey_1.serverVariableOption)(model);
    const row = 0 === svars.length ? undefined : rows.find((o) => id === o.id);
    if (null != row) {
        const named = [...svars.filter((v) => v.required).map((v) => '`' + v.name + '`'),
            ...svars.filter((v) => !v.required).map((v) => '`' + v.name + '` (default `' + v.dflt + '`)')];
        row.desc = ('' === row.desc ? '' : row.desc + ' ') + 'The base URL\'s variables: ' + named.join(', ') + '.';
    }
    const required = [...(0, facts_1.fact)(model.main[apidef_1.KIT], 'required'), ...(svars.some((v) => v.required) ? [id] : [])];
    rows.filter((o) => required.includes(o.id))
        .forEach((o) => { o.desc = ('**Required.** ' + o.desc).trim(); });
}
// The client options a target's REFERENCE lists, by group and then by name:
// every listed row of the option table but those whose record is named in
// `omit`, by id, where a block's name leaves out each of its members, and
// those the target holds off.
function optionDocs(model, omit = [], target) {
    const rows = (0, facts_1.fact)(model.main[apidef_1.KIT], 'optdoc');
    const off = (0, optspec_1.heldOff)(model, target);
    const docs = Object.values(rows)
        .filter((row) => {
        const id = row.id ?? row.name;
        return true === row.listed && !off.has(id) &&
            !omit.some((name) => name === id || id.startsWith(name + '.'));
    })
        .map((row) => ({
        name: row.name,
        id: row.id ?? row.name,
        group: row.group ?? '',
        type: row.type.raw,
        typeCell: row.type.cell,
        value: row.value?.codecell ?? '',
        desc: row.desc?.cell ?? '',
        credential: true === row.credential,
    }));
    withRequired(model, docs);
    return docs;
}
const ReadmeRefOptions = (0, component_1.cmp)(function ReadmeRefOptions(props) {
    const { ctx$, omit, target } = props;
    const options = optionDocs(ctx$.model, omit, target);
    if (0 === options.length) {
        return;
    }
    const dotted = options.find((o) => o.name.includes('.'))?.name;
    const block = null == dotted ? '' : `
A dotted name is a key inside a block, so \`${dotted}\` is the
\`${dotted.slice(dotted.lastIndexOf('.') + 1)}\` key of \`${dotted.slice(0, dotted.lastIndexOf('.'))}\`.`;
    const credential = !options.some((o) => o.credential) ? '' : `
A credential's default is never printed.`;
    (0, jostraca_1.Content)(`
---

## Client options

A client takes these options when it is created. Where you leave one out, it
starts from the default shown: the SDK's own configuration where it sets one,
else the option schema's. The rows run by concern, from the credential to the
code a caller supplies, and by name within each.${block}${credential}

| Option | Type | Default | Description |
| --- | --- | --- | --- |
`);
    for (const o of options) {
        (0, jostraca_1.Content)(`| \`${o.name}\` | ${o.typeCell} | ${'' === o.value ? 'none' : o.value} | ${o.desc} |
`);
    }
    (0, jostraca_1.Content)(`
`);
});
exports.ReadmeRefOptions = ReadmeRefOptions;
//# sourceMappingURL=ReadmeRefOptions.js.map