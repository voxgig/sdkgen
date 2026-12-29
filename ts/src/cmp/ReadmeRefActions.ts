import { Content } from 'jostraca'
import { cmp } from '../helpers/component'

import { atTier } from '../helpers/codec'
import { RAW_BODY } from '../helpers/media'
import { actionUses, entitySlots } from '../helpers/opShape'
import { targetLanguage } from '../helpers/targetLanguage'


// An entity's actions, inside its REFERENCE entry, with a call of one. `call` writes that
// call in the target's words, from its operation and its arguments: each has a name, a type
// and the `text` that a value of a text type holds.
const ReadmeRefActions = cmp(function ReadmeRefActions(props: any) {
  const { ctx$, target, entity, call } = props
  const uses = actionUses(entity)

  if (0 === uses.length) {
    return
  }

  const code = (text: string) => '`' + text.replace(/\|/g, '\\|') + '`'
  const shared = uses.some((use, i) =>
    use.op === uses[i - 1]?.op && use.action === uses[i - 1].action)
  const raw = uses.some((use) => use.needs.some((it) => RAW_BODY === it.name))
  const bodies = uses.map((use) => use.body).filter((body) => null != body)

  Content(`### Actions

An action is an endpoint of this entity that a call uses only when it asks for
it by name. Pass the name as \`$action\` to the action's operation, beside the
arguments that the action requires.${shared ? `
Where several endpoints share a name, the arguments of the call choose one.` : ''}${raw ? `
\`${RAW_BODY}\` is the whole body of the request.` : ''}${0 < bodies.length ? `
The fields of ${bodies.includes('') ? 'a body' : 'an input type'} are arguments too, and the API definition says
which ones are required.` : ''}

| Action | Operation | Endpoint | Required arguments |
| --- | --- | --- | --- |
`)

  for (const use of uses) {
    const needs = use.needs.map((it) => code(it.name))
      .concat(null == use.body ? [] : `what ${'' === use.body ? 'the body' : code(use.body)} requires`)
    Content(`| ${code(use.action)} | ${code(use.op)} | ${code(use.route)} | ${needs.join(', ') || 'none'} |
`)
  }

  // An action that the table says all of shows best, and one that is a whole file is shown by its slot.
  const unfiled = uses.filter((use) => null == use.file)
  const shown = unfiled.find((use) => null == use.body) ?? unfiled[0] ?? uses.find((use) => 'part' === use.file)
  if (null != shown) {
    const args = shown.needs.map((it) =>
      ({ name: it.name, type: it.type, text: 'example_' + it.name.replace(/^\$/, '') }))
    Content(`
Call ${code(shown.action)}${null == shown.body ? '' :
      `, and add what ${'' === shown.body ? 'its body' : code(shown.body)} requires`}:

\`\`\`${targetLanguage(ctx$, target).fence ?? ''}
${call(shown.op, [{ name: '$action', type: '`$STRING`', text: shown.action }, ...args])}
\`\`\`
`)
  }

  const slots = atTier(target, 'encoded') ?
    entitySlots(entity).filter((slot) => '' !== slot.action).map((slot) => code(slot.action)) : []
  Content(`${0 === slots.length ? '' : `
To move the file of ${slots.join(' or ')}, use the slot of its name: see Files below.
`}
The API definition says what else an action takes and what it answers, which
need not be a record of this entity.

`)
})


// The README's word on an entity's actions.
const ReadmeEntityActions = cmp(function ReadmeEntityActions(props: any) {
  const { entity } = props

  if (0 === actionUses(entity).length) {
    return
  }

  Content(`\`${entity.Name}\` has actions: endpoints that a call uses only when it asks for
them by name. [REFERENCE.md](REFERENCE.md) lists them.

`)
})


export {
  ReadmeRefActions,
  ReadmeEntityActions,
}
