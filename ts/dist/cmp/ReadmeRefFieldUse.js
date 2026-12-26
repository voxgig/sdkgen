"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.ReadmeRefFieldUse = void 0;
const jostraca_1 = require("jostraca");
const component_1 = require("../helpers/component");
const opShape_1 = require("../helpers/opShape");
const COLUMNS = ['load', 'list', 'create', 'update', 'patch', 'remove'];
// Which operations take each field, inside an entity's REFERENCE entry, where the model
// gives one a need or a type of its own in some operation.
const ReadmeRefFieldUse = (0, component_1.cmp)(function ReadmeRefFieldUse(props) {
    const { entity } = props;
    const fields = Object.values(entity.fields ?? {});
    const has = (0, opShape_1.entityOps)(entity);
    const ops = COLUMNS.filter((op) => has.includes(op));
    const taken = ops.map((op) => (0, opShape_1.opTakes)(entity, op));
    if (!fields.some((f) => 0 < Object.keys(f.op ?? {}).length) ||
        !fields.some((f) => taken.some((names) => names.includes(f.n)))) {
        return;
    }
    (0, jostraca_1.Content)(`### Field Usage by Operation

This table shows the fields that a call of each operation takes, not those it returns.

| Field | ${ops.join(' | ')} |
| --- | ${ops.map(() => '---').join(' | ')} |
`);
    for (const field of fields) {
        (0, jostraca_1.Content)(`| \`${field.n}\` | ${taken.map((names) => names.includes(field.n) ? 'Yes' : '-').join(' | ')} |
`);
    }
    (0, jostraca_1.Content)(`
`);
});
exports.ReadmeRefFieldUse = ReadmeRefFieldUse;
//# sourceMappingURL=ReadmeRefFieldUse.js.map