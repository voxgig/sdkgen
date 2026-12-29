"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.ReadmeEntityActions = exports.ReadmeRefActions = void 0;
const jostraca_1 = require("jostraca");
const component_1 = require("../helpers/component");
const canonType_1 = require("../helpers/canonType");
const codec_1 = require("../helpers/codec");
const media_1 = require("../helpers/media");
const opShape_1 = require("../helpers/opShape");
const targetLanguage_1 = require("../helpers/targetLanguage");
// An entity's actions, inside its REFERENCE entry, with a call of one. `call` writes that
// call in the target's words, from its operation and its arguments: each has a name, a type
// and the `text` that a value of a text type holds.
const ReadmeRefActions = (0, component_1.cmp)(function ReadmeRefActions(props) {
    const { ctx$, target, entity, call } = props;
    const uses = (0, opShape_1.actionUses)(entity);
    if (0 === uses.length) {
        return;
    }
    const code = (text) => '`' + text.replace(/\|/g, '\\|') + '`';
    const shared = uses.some((use, i) => use.op === uses[i - 1]?.op && use.action === uses[i - 1].action);
    const raw = uses.some((use) => use.needs.some((it) => media_1.RAW_BODY === it.name));
    const bodies = uses.map((use) => use.body).filter((body) => null != body);
    (0, jostraca_1.Content)(`### Actions

An action is an endpoint of this entity that a call uses only when it asks for
it by name. Pass the name as \`$action\` to the action's operation, beside the
arguments that the action requires.${shared ? `
Where several endpoints share a name, the arguments of the call choose one. If
two ask for the same arguments, the call goes to the first.` : ''}${raw ? `
\`${media_1.RAW_BODY}\` is the whole body of the request.` : ''}${0 < bodies.length ? `
The fields of ${bodies.includes('') ? 'a body' : 'an input type'} are arguments too, and the API definition says
which ones are required.` : ''}

| Action | Operation | Endpoint | Required arguments |
| --- | --- | --- | --- |
`);
    for (const use of uses) {
        const needs = use.needs.map((it) => code(it.name))
            .concat(null == use.body ? [] : `what ${'' === use.body ? 'the body' : code(use.body)} requires`);
        (0, jostraca_1.Content)(`| ${code(use.action)} | ${code(use.op)} | ${code(use.route)} | ${needs.join(', ') || 'none'} |
`);
    }
    // Shown is the action that a call can give the most of: a file counts against it most, then
    // needs left to the definition, then one of an unknown type. A whole file is shown by its slot.
    const lacks = (use) => (null == use.file ? 0 : 4) + (null == use.body ? 0 : 2) +
        (use.needs.some((it) => 'ANY' === (0, canonType_1.canonScalarKey)(it.type)) ? 1 : 0);
    const shown = uses.filter((use) => 'whole' !== use.file).sort((a, b) => lacks(a) - lacks(b))[0];
    if (null != shown) {
        const args = shown.needs.map((it) => ({ name: it.name, type: it.type, text: 'example_' + it.name.replace(/^\$/, '') }));
        (0, jostraca_1.Content)(`
Call ${code(shown.action)}${null == shown.body ? '' :
            `, and add what ${'' === shown.body ? 'its body' : code(shown.body)} requires`}:

\`\`\`${(0, targetLanguage_1.targetLanguage)(ctx$, target).fence ?? ''}
${call(shown.op, [{ name: '$action', type: '`$STRING`', text: shown.action }, ...args])}
\`\`\`
`);
    }
    const slots = (0, codec_1.atTier)(target, 'encoded') ?
        (0, opShape_1.entitySlots)(entity).filter((slot) => '' !== slot.action).map((slot) => code(slot.action)) : [];
    (0, jostraca_1.Content)(`${0 === slots.length ? '' : `
To move the file of ${slots.join(' or ')}, use the slot of its name: see Files below.
`}
The API definition gives the type of each argument and says what else an action
takes. An action's answer need not be a record of this entity.

`);
});
exports.ReadmeRefActions = ReadmeRefActions;
// The README's word on an entity's actions.
const ReadmeEntityActions = (0, component_1.cmp)(function ReadmeEntityActions(props) {
    const { entity } = props;
    if (0 === (0, opShape_1.actionUses)(entity).length) {
        return;
    }
    (0, jostraca_1.Content)(`\`${entity.Name}\` has actions: endpoints that a call uses only when it asks for
them by name. [REFERENCE.md](REFERENCE.md) lists them.

`);
});
exports.ReadmeEntityActions = ReadmeEntityActions;
//# sourceMappingURL=ReadmeRefActions.js.map