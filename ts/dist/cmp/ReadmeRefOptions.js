"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.ReadmeRefOptions = void 0;
exports.optionDocs = optionDocs;
const jostraca_1 = require("jostraca");
const apidef_1 = require("@voxgig/apidef");
const component_1 = require("../helpers/component");
const facts_1 = require("../helpers/facts");
// The client options a target's REFERENCE lists, in name order: every listed
// row of the option table but those under a name in `omit`.
function optionDocs(model, omit = []) {
    const rows = (0, facts_1.fact)(model.main[apidef_1.KIT], 'optdoc');
    return Object.values(rows)
        .filter((row) => true === row.listed &&
        !omit.some((name) => name === row.name || row.name.startsWith(name + '.')))
        .map((row) => ({
        name: row.name,
        type: row.type.raw,
        typeCell: row.type.cell,
        value: row.value?.codecell ?? '',
        desc: row.desc?.cell ?? '',
        credential: true === row.credential,
    }));
}
const ReadmeRefOptions = (0, component_1.cmp)(function ReadmeRefOptions(props) {
    const { ctx$, omit } = props;
    const options = optionDocs(ctx$.model, omit);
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
else the option schema's.${block}${credential}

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