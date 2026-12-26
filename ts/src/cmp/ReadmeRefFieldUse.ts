import { Content } from 'jostraca'
import { cmp } from '../helpers/component'

import { entityOps, opTakes } from '../helpers/opShape'


const COLUMNS = ['load', 'list', 'create', 'update', 'patch', 'remove']


// Which operations take each field, inside an entity's REFERENCE entry, where the model
// gives one a need or a type of its own in some operation.
const ReadmeRefFieldUse = cmp(function ReadmeRefFieldUse(props: any) {
  const { entity } = props
  const fields: any[] = Object.values(entity.fields ?? {})
  const has = entityOps(entity)
  const ops = COLUMNS.filter((op) => has.includes(op))
  const taken = ops.map((op) => opTakes(entity, op))

  if (!fields.some((f) => 0 < Object.keys(f.op ?? {}).length) ||
    !fields.some((f) => taken.some((names) => names.includes(f.n)))) {
    return
  }

  Content(`### Field Usage by Operation

This table shows the fields that a call of each operation takes, not those it returns.

| Field | ${ops.join(' | ')} |
| --- | ${ops.map(() => '---').join(' | ')} |
`)

  for (const field of fields) {
    Content(`| \`${field.n}\` | ${taken.map((names) => names.includes(field.n) ? 'Yes' : '-').join(' | ')} |
`)
  }

  Content(`
`)
})


export {
  ReadmeRefFieldUse,
}
