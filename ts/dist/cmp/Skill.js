"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.Skill = void 0;
exports.skillName = skillName;
const jostraca_1 = require("jostraca");
const component_1 = require("../helpers/component");
const types_1 = require("../types");
const codec_1 = require("../helpers/codec");
const facts_1 = require("../helpers/facts");
const opShape_1 = require("../helpers/opShape");
const packageMeta_1 = require("../helpers/packageMeta");
const text_1 = require("../helpers/text");
const ReadmeAgentSetup_1 = require("./ReadmeAgentSetup");
const ReadmeGraphql_1 = require("./ReadmeGraphql");
// The Agent Skills limits on the frontmatter (agentskills.io/specification).
const NAME_MAX = 64;
const DESCRIPTION_MAX = 1024;
function skillWord(part) {
    return part.toLowerCase().replace(/[^a-z0-9-]+/g, '-').replace(/-+/g, '-').replace(/^-|-$/g, '');
}
// The repository's name, then the target's: the target keeps its place in the
// limit however long the repository's name is, which keeps the names distinct.
function skillName(repo, target) {
    const tail = null == target ? '' : '-' + skillWord(target).slice(0, NAME_MAX / 2 - 1);
    return skillWord(repo).slice(0, NAME_MAX - tail.length).replace(/-$/, '') + tail;
}
// What an entity operation returns, in the SDKs the skill covers; `list` is
// named only where an entity has it.
function resultRule(model, sdks, listed) {
    const entity = 'Every entity operation returns the entity, not plain data: ' +
        (listed ? '`list` returns one entity per record, and the record' : 'the record') +
        " is read through the entity's data accessor.";
    const values = sdks.filter((t) => !(0, ReadmeAgentSetup_1.returnsEntity)(model, t.name));
    return 0 === values.length ? entity
        : values.length === sdks.length
            ? 'Every entity operation returns its result as a plain value: this SDK has no ' +
                'entity instance, so there is no data accessor to read.'
            : entity + ' In ' + (0, text_1.seriesList)(values.map((t) => String((0, facts_1.fact)(t, 'title')))) +
                ', an operation returns its result as a plain value: that SDK has no entity instance.';
}
// How the SDKs the skill covers reach a route no entity operation does. `ops` says whether an
// entity has any call: a plain operation, an action or a file.
function directRule(ops, sdks, directless, graphql) {
    if (0 < sdks.length && directless.length === sdks.length) {
        return ops
            ? 'The client has no direct or prepare method: every call is an entity operation.'
            : 'No entity carries an operation, and the client has no direct method, so this SDK ' +
                'reaches no route.';
    }
    const rule = graphql
        ? "The client's graphql method sends a document of your own, for a field or a selection " +
            'of fields that no entity covers.'
        : ops
            ? "The client's direct method sends a request to a route no entity covers, and its " +
                'prepare method builds the request without sending it.'
            : "No entity carries an operation: every route is reached through the client's " +
                'direct method, and its prepare method builds the request without sending it.';
    return 0 === directless.length ? rule : rule + ' In ' + (0, ReadmeAgentSetup_1.titles)(directless) +
        ', the client has ' + (graphql ? 'no such method' : 'neither method') +
        (ops ? ': every call is an entity operation.' : '.');
}
// An entity's actions, an item for each operation that takes some.
function actionItems(ent) {
    const uses = (0, opShape_1.namedActions)(ent);
    return opShape_1.CANON_OP_ORDER.map((op) => ({
        op, names: [...new Set(uses.filter((use) => op === use.op).map((use) => `\`${use.action}\``))],
    })).filter(({ names }) => 0 < names.length)
        .map(({ op, names }) => (0, text_1.wrapText)(`\`${op}\`: ${names.join(', ')}`, 72, '- ', '  '));
}
// An entity's slots, where an SDK moves files.
function movedSlots(ent, sdks) {
    return sdks.some((t) => (0, codec_1.atTier)(t, 'encoded')) ? (0, opShape_1.entitySlots)(ent) : [];
}
function skillDescription(api, langs, entities) {
    const lead = `Call the ${api} API through its generated SDK${langs}: build a client, ` +
        'test offline with the mock client, and use its entities';
    const tail = '. Use when writing or changing code that calls this API.';
    const names = entities.map((e) => e.Name);
    for (let n = names.length; 0 <= n; n--) {
        const list = 0 === n ? '' : ' (' + names.slice(0, n).join(', ') +
            (n < names.length ? ', and more' : '') + ')';
        const text = lead + list + tail;
        if (text.length <= DESCRIPTION_MAX)
            return text;
    }
    return (lead + tail).slice(0, DESCRIPTION_MAX);
}
// An Agent Skill for the SDK: at the root for every target, or beside one target.
const Skill = (0, component_1.cmp)(function Skill(props) {
    const { targets, target } = props;
    const { model } = props.ctx$;
    const kit = model.main[types_1.KIT];
    const api = (0, packageMeta_1.apiName)(model);
    const sdks = null == target ? targets : [target];
    const repo = (0, packageMeta_1.repoInfo)(model).repo;
    const name = null == target ? skillName(repo) : skillName(repo, target.name);
    const langs = 1 === sdks.length ? ' for ' + (0, facts_1.fact)(sdks[0], 'title') :
        0 === sdks.length ? '' : ' in ' + sdks.map((t) => (0, facts_1.fact)(t, 'title')).join(', ');
    const entity = (0, types_1.getModelPath)(model, `main.${types_1.KIT}.entity`) || {};
    const entities = (0, jostraca_1.each)(entity).filter((e) => e && e.active !== false);
    (0, jostraca_1.File)({ name: 'SKILL.md' }, () => {
        (0, jostraca_1.Content)(`---
name: ${name}
description: ${JSON.stringify(skillDescription(api, langs, entities))}
---

# ${model.const.Name} SDK${null == target ? '' : langs}

`);
        const summary = (0, facts_1.fact)(kit, 'text').summary.inline;
        if ('' !== summary)
            (0, jostraca_1.Content)(summary + '\n\n');
        if (0 < sdks.length) {
            const tagsUrl = (0, packageMeta_1.repoInfo)(model).tagsUrl;
            (0, jostraca_1.Content)(`## Set up

${(0, ReadmeAgentSetup_1.setupItems)(model, sdks, ' at ' + tagsUrl).map((s, i) => `- ${s.title}${null == target && 'folder' === (0, facts_1.fact)(sdks[i], 'place') ? ' (`' + sdks[i].name + '/`)' : ''}: ${s.install}. ` +
                `The test client is ${s.client}.`).join('\n')}

`);
        }
        const graphql = (0, ReadmeGraphql_1.graphqlApi)(model);
        const acts = entities.some((e) => 0 < actionItems(e).length);
        const files = entities.flatMap((e) => movedSlots(e, sdks));
        const called = (0, ReadmeAgentSetup_1.hasEntityOp)(model) || acts;
        const listed = entities.some((e) => (0, opShape_1.entityOps)(e).includes('list') ||
            (0, opShape_1.namedActions)(e).some((use) => 'list' === use.op));
        const directless = sdks.filter((t) => !(0, ReadmeAgentSetup_1.hasDirect)(model, t.name));
        const rules = [
            ...(called ? [resultRule(model, sdks, listed)] : []),
            ...(acts ? ['An action is an endpoint that a call uses only when it asks for it by name: pass ' +
                    'the name as `$action` to its operation, beside the arguments that REFERENCE.md gives for it.'] : []),
            ...(0 < files.length ? ["A file stays out of its entity's data: the entity's binary handle reads and " +
                    'writes it, as REFERENCE.md shows under Files.' + (!files.some(opShape_1.sendsData) ? '' :
                    " Where another operation than `load` answers the file, the entity's match holds what that operation " +
                        'sends.')] : []),
            'The test client answers from an in-memory mock, with no network and no credentials, ' +
                'so a first test needs neither.',
            directRule(called || 0 < files.length, sdks, directless, graphql),
        ];
        (0, jostraca_1.Content)(`## Rules

${rules.map((rule) => (0, text_1.wrapText)(rule, 72, '- ', '  ')).join('\n')}

`);
        if (0 < entities.length) {
            (0, jostraca_1.Content)(`## Entities

`);
            for (const ent of entities) {
                const desc = (0, facts_1.fact)(ent, 'desc').inline;
                const ops = (0, opShape_1.entityOps)(ent);
                const actions = actionItems(ent);
                const slots = movedSlots(ent, sdks).map((slot) => slot.name);
                (0, jostraca_1.Content)(`### ${ent.Name}

${'' === desc ? '' : desc + '\n\n'}`);
                if (0 === ops.length + actions.length + slots.length) {
                    (0, jostraca_1.Content)(directless.length === sdks.length && 0 < sdks.length
                        ? `No operation, and this SDK has no \`direct()\` to reach its routes.

`
                        : graphql ? `No operation; ask for it with a document of your own.

`
                            : `No operation; reach its routes with \`direct()\`${0 < directless.length
                                ? ', which ' + (0, ReadmeAgentSetup_1.titles)(directless) + (1 === directless.length ? ' does' : ' do') +
                                    ' not have' : ''}.

`);
                    continue;
                }
                if (0 < ops.length) {
                    const rows = opShape_1.CANON_OP_ORDER.filter((o) => ops.includes(o)).map((o) => {
                        const pt = (0, opShape_1.ownRoute)(ent.op[o], o);
                        return { op: o, method: String(pt?.m ?? '').toUpperCase(), path: String(pt?.o ?? '') };
                    });
                    (0, jostraca_1.Content)(graphql ? `| Operation | GraphQL field |
| --- | --- |
${rows.map((row) => `| \`${row.op}\` | \`${row.path}\` |`).join('\n')}

` : `| Operation | Method | Route |
| --- | --- | --- |
${rows.map((row) => `| \`${row.op}\` | ${row.method} | \`${row.path}\` |`).join('\n')}

`);
                }
                if (0 < actions.length) {
                    (0, jostraca_1.Content)(`Actions, by operation:

${actions.join('\n')}

`);
                }
                if (0 < slots.length) {
                    const named = slots.filter((slot) => '' !== slot).map((slot) => `\`${slot}\``);
                    (0, jostraca_1.Content)(0 === named.length ? `Its binary handle moves its file.

` : `Slots of its binary handle: ${(named.length < slots.length ? ['its own file'] : []).concat(named).join(', ')}.

`);
                }
            }
        }
        (0, jostraca_1.Content)(`## Reference

${null == target
            ? 'Each language directory holds its own README.md, REFERENCE.md and SKILL.md.'
            : 'README.md and REFERENCE.md beside this file give every signature and example.'}
`);
    });
});
exports.Skill = Skill;
//# sourceMappingURL=Skill.js.map