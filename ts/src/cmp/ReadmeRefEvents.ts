import { Content, each } from 'jostraca'

import { cmp } from '../helpers/component'

import {
  KIT,
  getModelPath
} from '../types'

import { entityOps } from '../helpers/opShape'
import { optionPath } from '../helpers/optionkey'
import { hasDirect } from './ReadmeAgentSetup'


// What a call gives when the server answers it with an event stream. `data`
// and `direct` are the target's own words for an entity's data and the call.
const ReadmeRefEvents = cmp(function ReadmeRefEvents(props: any) {
  const { ctx$, target, data, direct } = props
  const { model } = ctx$

  const entity = getModelPath(model, `main.${KIT}.entity`, { required: false }) || {}
  const ops = new Set(each(entity).flatMap((ent: any) => entityOps(ent)))
  const listed = ops.delete('list')
  const text = 0 < ops.size
  const raw = hasDirect(model, target.name)
  const limit = optionPath(model, 'limit.buffer')
  const transport = optionPath(model, 'system.fetch')

  if (!text && !raw) {
    return
  }

  Content(`
### Event streams

A server can answer a call with an event stream, a body of the type
\`text/event-stream\`, where the API declares JSON. The call returns when the
server has ended the stream.${text ? `
An operation's entity then holds the text in its data, under \`$body\`: read it
from ${data}.${null == limit ? '' : `
A text longer than the \`${limit}\` option fails the operation with the code
\`response_too_large\`.`}` : ''}${listed ? `
A \`list\` fails with the code \`response_content_type\`, because a stream is no
list of records.` : ''}${raw ? `
${direct} gives the text as its \`data\`.` : ''}
A body that is one JSON value is read as JSON, whatever its type says.${null == transport ? '' : `
To read the events one by one, give the client a transport of your own through
the \`${transport}\` option.`}

`)
})


export {
  ReadmeRefEvents
}
