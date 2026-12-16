
import {
  File, Content,
} from 'jostraca'
import { cmp } from '../helpers/component'

import { requirePath } from '../utility'

import { ensureStdrep } from '../helpers/stdrep'
import { targetLanguage } from '../helpers/targetLanguage'


import { liveHint } from '../helpers/resolved'

import {
  KIT,
  getModelPath
} from '../types'


const Test = cmp(function Test(props: any) {
  const { target, ctx$ } = props
  const { model, log } = ctx$
  const stdrep = ensureStdrep(ctx$, target)

  const points = Object.values(model.main.kit.entity || {}).flatMap((entity: any) =>
    Object.values(entity.op || {}).flatMap((op: any) => op.points || [])) as any[]
  if (points.some(point => liveHint(point))) {
    const supported = true === targetLanguage(ctx$, target).sdk?.recipes
    File({ name: 'live-coverage.json' }, () => Content(JSON.stringify({
      version: 1, target: target.name, scenarios: supported ? 'supported' : 'unsupported',
      points: points.map(point => point.co?.id || point.m + ' ' + point.o),
      ...(!supported ? { reason: 'This target does not yet execute declarative live recipes. Its existing tests do not establish full operation coverage.' } : {}),
    }, null, 2)))
    if (!supported) log.warn({ point: 'live-scenarios-unsupported', note: 'Declarative live recipes are not executed by target ' + target.name })
  }

  const Test_sdk = requirePath(ctx$, `./cmp/${target.name}/Test_${target.name}`)
  Test_sdk['Test']({ model, target, stdrep })

  log.info({
    point: 'generate-test', target,
    note: 'target:' + target.name
  })
})


export {
  Test
}
