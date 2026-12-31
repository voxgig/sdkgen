"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.ReadmeQuick = void 0;
const jostraca_1 = require("jostraca");
const component_1 = require("../helpers/component");
const types_1 = require("../types");
const utility_1 = require("../utility");
const facts_1 = require("../helpers/facts");
const optional_1 = require("../helpers/optional");
const opShape_1 = require("../helpers/opShape");
const text_1 = require("../helpers/text");
const ReadmeQuick = (0, component_1.cmp)(function ReadmeQuick(props) {
    const { target, ctx$ } = props;
    const quick = (0, facts_1.fact)(ctx$.model.main[types_1.KIT], 'quick').readme;
    const said = [(0, utility_1.quickCredential)(ctx$.model, 'readme'), quick.before.text]
        .filter((text) => '' !== text).join(' ');
    const ops = (0, opShape_1.entityOps)(((0, types_1.getModelPath)(ctx$.model, `main.${types_1.KIT}.entity`, { required: false }) || {})[quick.entity]);
    (0, jostraca_1.Content)(`
## Tutorial: your first API call

This tutorial walks through ${(0, text_1.seriesList)(['creating a client',
        ...(ops.includes('list') ? ['listing entities'] : []),
        ...(ops.includes('load') ? ['loading a specific record'] : [])])}.${'' === said ? '' : ' ' + said}

`);
    const ReadmeQuick_sdk = (0, optional_1.optionalComponent)(ctx$, target, 'ReadmeQuick');
    if (ReadmeQuick_sdk) {
        ReadmeQuick_sdk['ReadmeQuick']({ target });
    }
    if (quick.actions) {
        (0, jostraca_1.Content)(`
Each endpoint of this API is an action, which a call asks for by name.
[REFERENCE.md](REFERENCE.md) lists them for each entity and shows a call.

`);
    }
});
exports.ReadmeQuick = ReadmeQuick;
//# sourceMappingURL=ReadmeQuick.js.map