import { Content, each } from 'jostraca'

import { cmp } from '../helpers/component'

import {
  KIT,
  getModelPath
} from '../types'

import { fact } from '../helpers/facts'
import { entityOps } from '../helpers/opShape'
import { hasDirect } from './ReadmeAgentSetup'


// What goes out for a value of a type the language has beyond JSON's own.
// `forms` pairs such a type with its JSON form, `formless` names one that has
// none, `map` what the language calls one, `direct` the raw call and `names`
// what it takes its headers from, all in the target's words.
const ReadmeRefValues = cmp(function ReadmeRefValues(props: any) {
  const { ctx$, target, forms, map = 'a map', formless, direct, names, body } = props
  const { model } = ctx$

  const entity = getModelPath(model, `main.${KIT}.entity`, { required: false }) || {}
  const raw = hasDirect(model, target.name)

  if (!raw && !each(entity).some((ent: any) => 0 < entityOps(ent).length)) {
    return
  }

  const deep = fact(model.main[KIT], 'deepObject')
  const declared = [
    ...(deep.query ? ['a query parameter'] : []),
    ...(deep.field ? ['a field of a form or a multipart body'] : []),
  ].join(' or ')

  Content(`
### Values a call takes

Besides values of JSON's own types, a call takes the ones below, as an
argument, as a field or inside one, and sends each in its JSON form:

| You pass | What goes out |
| --- | --- |
${forms.map(([type, form]: [string, string]) => `| ${type} | ${form} |`).join('\n')}

In a path or a header, a list goes out as its items with commas between them,
and ${map} as its names and values in turn. A list or ${map} inside another
goes out as its JSON text, such as \`{"a":1}\`, in a query and a cookie too.
${'' === declared ? '' : `
Where the API declares
${declared} as a \`deepObject\`,
its value goes out in brackets instead: ${map} as \`name[key]=value\`, at any
depth, and a list as \`name[]=value\` for each of its items, or as
\`name[0]=value\`, by their positions, where one of them is a list or ${map}.${!deep.query ? '' : `
In a query, a list of plain values directly under one of the names goes out as
one value, with commas: \`name[key]=a,b\`.`}
`}
A body that holds a value without a JSON form is not sent, for example
${formless}. The call fails with the code
\`request_body_encode\`, and the error names the place of the value. A value
without a text, such as a function, fails a call with the code
\`request_param_encode\` where a path, a query, a header or a cookie would
hold it.
${raw ? `
${direct} takes its headers, its query and its path parameters from
${names}.
It takes the query as text too. One of these three in another type fails the
call with the code \`request_args_invalid\`.${null == body ? '' : ' ' + body}
` : ''}
`)
})


export {
  ReadmeRefValues
}
