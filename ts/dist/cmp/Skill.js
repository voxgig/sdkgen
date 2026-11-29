"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.Skill = void 0;
exports.skillName = skillName;
const jostraca_1 = require("jostraca");
const component_1 = require("../helpers/component");
const types_1 = require("../types");
const facts_1 = require("../helpers/facts");
const opShape_1 = require("../helpers/opShape");
const packageMeta_1 = require("../helpers/packageMeta");
const ReadmeAgentSetup_1 = require("./ReadmeAgentSetup");
// The Agent Skills limits on the frontmatter (agentskills.io/specification).
const NAME_MAX = 64;
const DESCRIPTION_MAX = 1024;
function skillName(...parts) {
    return parts.join('-').toLowerCase().replace(/[^a-z0-9-]+/g, '-')
        .replace(/-+/g, '-').replace(/^-|-$/g, '').slice(0, NAME_MAX).replace(/-$/, '');
}
// The route an operation sends to: its first point that is not an action.
function opRoute(op) {
    const points = op?.points ? (0, jostraca_1.each)(op.points) : [];
    const pick = points.find((pt) => null == pt?.q?.['$action']) ?? points[0];
    return { method: String(pick?.m ?? '').toUpperCase(), path: String(pick?.o ?? '') };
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
        (0, jostraca_1.Content)(`## Rules

- Every entity operation returns the entity, not plain data: \`list\`
  returns one entity per record, and the record is read through the
  entity's data accessor.
- The test client answers from an in-memory mock, with no network and
  no credentials, so a first test needs neither.
- The client's direct method sends a request to a route no entity
  covers, and its prepare method builds that request without sending it.

`);
        if (0 < entities.length) {
            (0, jostraca_1.Content)(`## Entities

`);
            for (const ent of entities) {
                const desc = (0, facts_1.fact)(ent, 'desc').inline;
                const ops = (0, opShape_1.entityOps)(ent);
                (0, jostraca_1.Content)(`### ${ent.Name}

${'' === desc ? '' : desc + '\n\n'}`);
                if (0 === ops.length) {
                    (0, jostraca_1.Content)(`No operation; reach its routes with \`direct()\`.

`);
                    continue;
                }
                (0, jostraca_1.Content)(`| Operation | Method | Route |
| --- | --- | --- |
${opShape_1.CANON_OP_ORDER.filter((o) => ops.includes(o)).map((o) => {
                    const route = opRoute(ent.op[o]);
                    return `| \`${o}\` | ${route.method} | \`${route.path}\` |`;
                }).join('\n')}

`);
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