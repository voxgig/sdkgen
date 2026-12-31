"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.ReadmeEntityActions = exports.ReadmeRefActions = void 0;
const jostraca_1 = require("jostraca");
const component_1 = require("../helpers/component");
const canonType_1 = require("../helpers/canonType");
const codec_1 = require("../helpers/codec");
const doctext_1 = require("../helpers/doctext");
const text_1 = require("../helpers/text");
const media_1 = require("../helpers/media");
const opShape_1 = require("../helpers/opShape");
const targetLanguage_1 = require("../helpers/targetLanguage");
const FeatureDocs_1 = require("./FeatureDocs");
const ReadmeFiles_1 = require("./ReadmeFiles");
// An entity's actions, inside its REFERENCE entry, with a call of one. `call` writes that
// call in the target's words, from its operation and its arguments: each has a name, a type
// and the `text` that a value of a text type holds. `words`, where given, gives those of an
// operation's `bodyNote`, and `handle` the handle of a slot.
const ReadmeRefActions = (0, component_1.cmp)(function ReadmeRefActions(props) {
    const { ctx$, target, entity, call, words, handle } = props;
    const uses = (0, opShape_1.actionUses)(entity);
    if (0 === uses.length) {
        return;
    }
    const again = (use, i) => use.op === uses[i - 1]?.op && use.action === uses[i - 1].action;
    const notes = null == words ? [] : uses.filter((use, i) => !again(use, i))
        .map((use) => (0, media_1.bodyNote)(entity.op[use.op], words(use.op), use.action));
    const bodies = uses.map((use) => use.body).filter((body) => null != body);
    // An operation refuses an answer that is a file: a slot's handle runs it.
    const files = (0, codec_1.atTier)(target, 'encoded');
    const slots = files ? (0, opShape_1.entitySlots)(entity).filter((slot) => '' !== slot.action) : [];
    const ran = null == handle ? [] : slots.filter(opShape_1.sendsData);
    const ranBy = (use) => 'whole' !== use.file ? undefined :
        ran.find((slot) => use.action === slot.action && use.op === slot.read);
    const alone = uses.every(ranBy);
    (0, jostraca_1.Content)(`### Actions

An action is an endpoint of this entity that a call uses only when it asks for
it by name. ${alone ? `Each of these answers a file: give its arguments to the entity's
match, and read the file through the handle that the table names. See Files
below.` : `Pass the name as \`$action\` to the action's operation, beside the
arguments that the action requires.`}${uses.some(again) ? `
Where several endpoints share a name, the arguments of the call choose one. If
two ask for the same arguments, the call goes to the first.` : ''}${0 < bodies.length ? `
The fields of ${bodies.includes('') ? 'a body' : 'an input type'} are arguments too, and the API definition says
which ones are required.` : ''}

| Action | Operation | Endpoint | Required arguments |
| --- | --- | --- | --- |
`);
    for (const use of uses) {
        const needs = use.needs.map((it) => (0, doctext_1.codeCell)(it.name))
            .concat(null == use.body ? [] : `what ${'' === use.body ? 'the body' : (0, doctext_1.codeCell)(use.body)} requires`);
        const slot = ranBy(use);
        (0, jostraca_1.Content)(`| ${(0, doctext_1.codeCell)(use.action)} | ${(0, doctext_1.codeCell)(null == slot ? use.op : handle(slot.name))} | ${(0, doctext_1.codeCell)(use.route)} | ${needs.join(', ') || 'none'} |
`);
    }
    // Shown is the action that a call can give the most of: a file counts against it most, then
    // needs left to the definition, then one of an unknown type.
    const lacks = (use) => (null == use.file ? 0 : 4) + (null == use.body ? 0 : 2) +
        (use.needs.some((it) => 'ANY' === (0, canonType_1.canonScalarKey)(it.type)) ? 1 : 0);
    const shown = (0, opShape_1.namedActions)(entity).sort((a, b) => lacks(a) - lacks(b))[0];
    if (null != shown) {
        const args = shown.needs.map((it) => ({ name: it.name, type: it.type, text: 'example_' + it.name.replace(/^\$/, '') }));
        (0, jostraca_1.Content)(`
Call \`${shown.action}\`${null == shown.body ? '' :
            `, and add what ${'' === shown.body ? 'its body' : `\`${shown.body}\``} requires`}:

\`\`\`${(0, targetLanguage_1.targetLanguage)(ctx$, target).fence ?? ''}
${call(shown.op, [{ name: '$action', type: '`$STRING`', text: shown.action }, ...args])}
\`\`\`
`);
    }
    const moved = slots.filter((slot) => !ran.includes(slot)).map((slot) => `\`${slot.action}\``);
    const { links = [] } = (0, ReadmeFiles_1.fileMethods)(ctx$.model, target);
    const linking = (!files ? [] : (0, opShape_1.entitySlots)(entity, { links })).flatMap((slot) => links.filter((way) => (0, ReadmeFiles_1.byLink)(slot, way) && '' !== slot.link[way].action)
        .map((way) => ({ way, slot: slot.name, action: slot.link[way].action })));
    (0, jostraca_1.Content)(`${0 === moved.length ? '' : `
To move the file of ${moved.join(' or ')}, use the slot of its name: see Files below.
`}${0 === ran.length || alone ? '' : '\n' + (0, text_1.wrapText)((0, FeatureDocs_1.codeList)(ran.map((slot) => slot.action)) + (1 === ran.length ?
        ' answers a file: give its arguments to the entity\'s match, and read the file' :
        ' answer files: give an action\'s arguments to the entity\'s match, and read its file') +
        ' through the handle that the table names. See Files below.') + '\n'}${linking.map(({ way, slot, action }) => `
${(0, doctext_1.codeCell)(action)} answers with a link to a file. To ${way} the file, use the entity's ${'' === slot ? 'unnamed slot' : `slot ${(0, doctext_1.codeCell)(slot)}`}: see Files below.
`).join('')}
${notes.join('')}The API definition gives the type of each argument and says what else an action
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