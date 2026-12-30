import { Content } from 'jostraca'
import { cmp } from '../helpers/component'

import { canonScalarKey } from '../helpers/canonType'
import { atTier } from '../helpers/codec'
import { codeCell } from '../helpers/doctext'
import { bodyNote } from '../helpers/media'
import { actionUses, entitySlots } from '../helpers/opShape'
import { targetLanguage } from '../helpers/targetLanguage'
import { fileMethods } from './ReadmeFiles'


// An entity's actions, inside its REFERENCE entry, with a call of one. `call` writes that
// call in the target's words, from its operation and its arguments: each has a name, a type
// and the `text` that a value of a text type holds. `words`, where given, gives those of an
// operation's `bodyNote`.
const ReadmeRefActions = cmp(function ReadmeRefActions(props: any) {
  const { ctx$, target, entity, call, words } = props
  const uses = actionUses(entity)

  if (0 === uses.length) {
    return
  }

  const again = (use: (typeof uses)[number], i: number) =>
    use.op === uses[i - 1]?.op && use.action === uses[i - 1].action
  const notes = null == words ? [] : uses.filter((use, i) => !again(use, i))
    .map((use) => bodyNote(entity.op[use.op], words(use.op), use.action))
  const bodies = uses.map((use) => use.body).filter((body) => null != body)

  Content(`### Actions

An action is an endpoint of this entity that a call uses only when it asks for
it by name. Pass the name as \`$action\` to the action's operation, beside the
arguments that the action requires.${uses.some(again) ? `
Where several endpoints share a name, the arguments of the call choose one. If
two ask for the same arguments, the call goes to the first.` : ''}${0 < bodies.length ? `
The fields of ${bodies.includes('') ? 'a body' : 'an input type'} are arguments too, and the API definition says
which ones are required.` : ''}

| Action | Operation | Endpoint | Required arguments |
| --- | --- | --- | --- |
`)

  for (const use of uses) {
    const needs = use.needs.map((it) => codeCell(it.name))
      .concat(null == use.body ? [] : `what ${'' === use.body ? 'the body' : codeCell(use.body)} requires`)
    Content(`| ${codeCell(use.action)} | ${codeCell(use.op)} | ${codeCell(use.route)} | ${needs.join(', ') || 'none'} |
`)
  }

  // Shown is the action that a call can give the most of: a file counts against it most, then
  // needs left to the definition, then one of an unknown type. A whole file is shown by its slot.
  const lacks = (use: (typeof uses)[number]) => (null == use.file ? 0 : 4) + (null == use.body ? 0 : 2) +
    (use.needs.some((it) => 'ANY' === canonScalarKey(it.type)) ? 1 : 0)
  const shown = uses.filter((use) => 'whole' !== use.file).sort((a, b) => lacks(a) - lacks(b))[0]
  if (null != shown) {
    const args = shown.needs.map((it) =>
      ({ name: it.name, type: it.type, text: 'example_' + it.name.replace(/^\$/, '') }))
    Content(`
Call \`${shown.action}\`${null == shown.body ? '' :
      `, and add what ${'' === shown.body ? 'its body' : `\`${shown.body}\``} requires`}:

\`\`\`${targetLanguage(ctx$, target).fence ?? ''}
${call(shown.op, [{ name: '$action', type: '`$STRING`', text: shown.action }, ...args])}
\`\`\`
`)
  }

  const files = atTier(target, 'encoded')
  const slots = !files ? [] :
    entitySlots(entity).filter((slot) => '' !== slot.action).map((slot) => `\`${slot.action}\``)
  const { links = [] } = fileMethods(ctx$.model, target)
  const linking = (!files ? [] : entitySlots(entity, { links })).flatMap((slot) =>
    links.filter((way) => null == slot[way] && '' !== (slot.link?.[way]?.action ?? ''))
      .map((way) => ({ way, slot: slot.name, action: slot.link![way]!.action })))
  Content(`${0 === slots.length ? '' : `
To move the file of ${slots.join(' or ')}, use the slot of its name: see Files below.
`}${linking.map(({ way, slot, action }) => `
${codeCell(action)} answers with a link to a file. To ${way} the file, use the entity's ${
    '' === slot ? 'unnamed slot' : `slot ${codeCell(slot)}`}: see Files below.
`).join('')}
${notes.join('')}The API definition gives the type of each argument and says what else an action
takes. An action's answer need not be a record of this entity.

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
