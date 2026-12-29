import { Content, each } from 'jostraca'

import { cmp } from '../helpers/component'

import {
  KIT,
  getModelPath
} from '../types'

import { entityOps } from '../helpers/opShape'
import { hasDirect } from './ReadmeAgentSetup'


// What goes out for a value of a type the language has beyond JSON's own.
// `forms` pairs such a type with its JSON form, `formless` names one that has
// none, `direct` the raw call and `names` what it takes its headers from, all
// in the target's words.
const ReadmeRefValues = cmp(function ReadmeRefValues(props: any) {
  const { ctx$, target, forms, formless, direct, names, body } = props
  const { model } = ctx$

  const entity = getModelPath(model, `main.${KIT}.entity`, { required: false }) || {}
  const raw = hasDirect(model, target.name)

  if (!raw && !each(entity).some((ent: any) => 0 < entityOps(ent).length)) {
    return
  }

  Content(`
### Values a call takes

Besides values of JSON's own types, a call takes the ones below, as an
argument, as a field or inside one, and sends each in its JSON form:

| You pass | What goes out |
| --- | --- |
${forms.map(([type, form]: [string, string]) => `| ${type} | ${form} |`).join('\n')}

A body that holds a value without a JSON form, for example ${formless}, is not
sent. The call fails with the code \`request_body_encode\`, and the error names
the place of the value.
${raw ? `
${direct} takes its headers, its query and its path parameters from ${names}.
It takes the query as text too. One of these three in another type fails the
call with the code \`request_args_invalid\`.${null == body ? '' : ' ' + body}
` : ''}
`)
})


export {
  ReadmeRefValues
}
