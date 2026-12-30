
import { Content } from 'jostraca'
import { cmp } from '../helpers/component'

import { KIT, getModelPath } from '../types'
import { quickCredential } from '../utility'
import { fact } from '../helpers/facts'
import { optionalComponent } from '../helpers/optional'
import { entityOps } from '../helpers/opShape'
import { seriesList } from '../helpers/text'


const ReadmeQuick = cmp(function ReadmeQuick(props: any) {
  const { target, ctx$ } = props
  const quick = fact(ctx$.model.main[KIT], 'quick').readme
  const said = [quickCredential(ctx$.model, 'readme'), quick.before.text]
    .filter((text) => '' !== text).join(' ')
  const ops = entityOps((getModelPath(ctx$.model, `main.${KIT}.entity`, { required: false }) || {})[quick.entity])

  Content(`
## Tutorial: your first API call

This tutorial walks through ${seriesList(['creating a client',
    ...(ops.includes('list') ? ['listing entities'] : []),
    ...(ops.includes('load') ? ['loading a specific record'] : [])])}.${'' === said ? '' : ' ' + said}

`)

  const ReadmeQuick_sdk =
    optionalComponent(ctx$, target, 'ReadmeQuick')

  if (ReadmeQuick_sdk) {
    ReadmeQuick_sdk['ReadmeQuick']({ target })
  }

  if (quick.actions) {
    Content(`
Each endpoint of this API is an action, which a call asks for by name.
[REFERENCE.md](REFERENCE.md) lists them for each entity and shows a call.

`)
  }
})




export {
  ReadmeQuick
}
