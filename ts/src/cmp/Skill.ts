
import { each, Content, File } from 'jostraca'
import { cmp } from '../helpers/component'

import { KIT, getModelPath } from '../types'
import { fact } from '../helpers/facts'
import { CANON_OP_ORDER, entityOps } from '../helpers/opShape'
import { apiName, repoInfo } from '../helpers/packageMeta'
import { seriesList, wrapText } from '../helpers/text'
import { hasDirect, hasEntityOp, returnsEntity, setupItems, titles } from './ReadmeAgentSetup'
import { graphqlApi } from './ReadmeGraphql'


// The Agent Skills limits on the frontmatter (agentskills.io/specification).
const NAME_MAX = 64
const DESCRIPTION_MAX = 1024


function skillWord(part: string): string {
  return part.toLowerCase().replace(/[^a-z0-9-]+/g, '-').replace(/-+/g, '-').replace(/^-|-$/g, '')
}


// The repository's name, then the target's: the target keeps its place in the
// limit however long the repository's name is, which keeps the names distinct.
function skillName(repo: string, target?: string): string {
  const tail = null == target ? '' : '-' + skillWord(target).slice(0, NAME_MAX / 2 - 1)
  return skillWord(repo).slice(0, NAME_MAX - tail.length).replace(/-$/, '') + tail
}


// What an entity operation returns, in the SDKs the skill covers; `list` is
// named only where an entity has it.
function resultRule(model: any, sdks: any[], listed: boolean): string {
  const entity = 'Every entity operation returns the entity, not plain data: ' +
    (listed ? '`list` returns one entity per record, and the record' : 'the record') +
    " is read through the entity's data accessor."
  const values = sdks.filter((t: any) => !returnsEntity(model, t.name))
  return 0 === values.length ? entity
    : values.length === sdks.length
      ? 'Every entity operation returns its result as a plain value: this SDK has no ' +
        'entity instance, so there is no data accessor to read.'
      : entity + ' In ' + seriesList(values.map((t: any) => String(fact(t, 'title')))) +
        ', an operation returns its result as a plain value: that SDK has no entity instance.'
}


// How the SDKs the skill covers reach a route no entity operation does.
function directRule(ops: boolean, sdks: any[], directless: any[], graphql: boolean): string {
  if (0 < sdks.length && directless.length === sdks.length) {
    return ops
      ? 'The client has no direct or prepare method: every call is an entity operation.'
      : 'No entity carries an operation, and the client has no direct method, so this SDK ' +
        'reaches no route.'
  }
  const rule = graphql
    ? "The client's graphql method sends a document of your own, for a field or a selection " +
      'of fields that no entity covers.'
    : ops
    ? "The client's direct method sends a request to a route no entity covers, and its " +
      'prepare method builds the request without sending it.'
    : "No entity carries an operation: every route is reached through the client's " +
      'direct method, and its prepare method builds the request without sending it.'
  return 0 === directless.length ? rule : rule + ' In ' + titles(directless) +
    ', the client has ' + (graphql ? 'no such method' : 'neither method') +
    (ops ? ': every call is an entity operation.' : '.')
}


// The route an operation sends to: its first point that is not an action.
function opRoute(op: any): { method: string, path: string } {
  const points: any[] = op?.points ? each(op.points) : []
  const pick = points.find((pt: any) => null == pt?.q?.['$action']) ?? points[0]
  return { method: String(pick?.m ?? '').toUpperCase(), path: String(pick?.o ?? '') }
}


function skillDescription(api: string, langs: string, entities: any[]): string {
  const lead = `Call the ${api} API through its generated SDK${langs}: build a client, ` +
    'test offline with the mock client, and use its entities'
  const tail = '. Use when writing or changing code that calls this API.'
  const names = entities.map((e: any) => e.Name)
  for (let n = names.length; 0 <= n; n--) {
    const list = 0 === n ? '' : ' (' + names.slice(0, n).join(', ') +
      (n < names.length ? ', and more' : '') + ')'
    const text = lead + list + tail
    if (text.length <= DESCRIPTION_MAX) return text
  }
  return (lead + tail).slice(0, DESCRIPTION_MAX)
}


// An Agent Skill for the SDK: at the root for every target, or beside one target.
const Skill = cmp(function Skill(props: any) {
  const { targets, target } = props
  const { model } = props.ctx$

  const kit = model.main[KIT]
  const api = apiName(model)
  const sdks: any[] = null == target ? targets : [target]
  const repo = repoInfo(model).repo
  const name = null == target ? skillName(repo) : skillName(repo, target.name)
  const langs = 1 === sdks.length ? ' for ' + fact(sdks[0], 'title') :
    0 === sdks.length ? '' : ' in ' + sdks.map((t: any) => fact(t, 'title')).join(', ')

  const entity = getModelPath(model, `main.${KIT}.entity`) || {}
  const entities = each(entity).filter((e: any) => e && e.active !== false)

  File({ name: 'SKILL.md' }, () => {
    Content(`---
name: ${name}
description: ${JSON.stringify(skillDescription(api, langs, entities))}
---

# ${model.const.Name} SDK${null == target ? '' : langs}

`)

    const summary = fact(kit, 'text').summary.inline
    if ('' !== summary) Content(summary + '\n\n')

    if (0 < sdks.length) {
      const tagsUrl = repoInfo(model).tagsUrl
      Content(`## Set up

${setupItems(model, sdks, ' at ' + tagsUrl).map((s, i) =>
  `- ${s.title}${null == target && 'folder' === fact(sdks[i], 'place') ? ' (`' + sdks[i].name + '/`)' : ''}: ${s.install}. ` +
  `The test client is ${s.client}.`).join('\n')}

`)
    }

    const graphql = graphqlApi(model)
    const ops = hasEntityOp(model)
    const listed = entities.some((e: any) => entityOps(e).includes('list'))
    const directless = sdks.filter((t: any) => !hasDirect(model, t.name))
    const rules = [
      ...(ops ? [resultRule(model, sdks, listed)] : []),
      'The test client answers from an in-memory mock, with no network and no credentials, ' +
        'so a first test needs neither.',
      directRule(ops, sdks, directless, graphql),
    ]
    Content(`## Rules

${rules.map((rule) => wrapText(rule, 72, '- ', '  ')).join('\n')}

`)

    if (0 < entities.length) {
      Content(`## Entities

`)
      for (const ent of entities) {
        const desc = fact(ent, 'desc').inline
        const ops = entityOps(ent)
        Content(`### ${ent.Name}

${'' === desc ? '' : desc + '\n\n'}`)
        if (0 === ops.length) {
          Content(directless.length === sdks.length && 0 < sdks.length
            ? `No operation, and this SDK has no \`direct()\` to reach its routes.

`
            : graphql ? `No operation; ask for it with a document of your own.

`
            : `No operation; reach its routes with \`direct()\`${0 < directless.length
              ? ', which ' + titles(directless) + (1 === directless.length ? ' does' : ' do') +
                ' not have' : ''}.

`)
          continue
        }
        const rows = CANON_OP_ORDER.filter((o: string) => ops.includes(o))
          .map((o: string) => ({ op: o, ...opRoute(ent.op[o]) }))
        Content(graphql ? `| Operation | GraphQL field |
| --- | --- |
${rows.map((row) => `| \`${row.op}\` | \`${row.path}\` |`).join('\n')}

` : `| Operation | Method | Route |
| --- | --- | --- |
${rows.map((row) => `| \`${row.op}\` | ${row.method} | \`${row.path}\` |`).join('\n')}

`)
      }
    }

    Content(`## Reference

${null == target
  ? 'Each language directory holds its own README.md, REFERENCE.md and SKILL.md.'
  : 'README.md and REFERENCE.md beside this file give every signature and example.'}
`)
  })
})


export {
  Skill,
  skillName,
}
