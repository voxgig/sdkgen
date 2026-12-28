import { featureApplies } from '../helpers/applicability'
import { fact } from '../helpers/facts'
import { featureOptions } from '../helpers/option'
import type { OptionRecord } from '../helpers/option'
import { languageFor } from '../helpers/targetLanguage'

import { camelify, each } from 'jostraca'

import { KIT, getModelPath } from '../types'



type FeatureDoc = {
  name: string
  Name: string
  version: string
  title: string
  titleCell: string
  transport: string
  wraps: boolean
  signs: boolean
  on: boolean
  // Where a caller switches the feature on or off.
  at: string
  // Active hooks, which a wrapping feature such as cost may also declare.
  hooks: string[]
  // Each option by the name a caller sets it under: those with a default, then
  // those with none.
  options: Array<{ name: string, code: string }>
  extras: Array<{ name: string, type: string }>
  // The names set outside the feature's entry, as client options of their own.
  outside: string[]
  // The names a live client with the feature on is refused without.
  required: string[]
}


function isWrapping(feat: any): boolean {
  return 'wrap' === feat.transport
}


function featureDocs(model: any, target?: any): FeatureDoc[] {
  const feature = getModelPath(model, `main.${KIT}.feature`)
  const asked: string[] = fact(model.main[KIT], 'required')

  return each(feature)
    .filter((f: any) => false !== f.active && 'base' !== f.name)
    .filter((f: any) => null == target || featureApplies(f, target))
    .map((f: any) => {
      const own = featureOptions(f, Object.values(fact(model.main[KIT], 'option')) as OptionRecord[],
        target?.name).sort(([a], [b]) => a < b ? -1 : a > b ? 1 : 0)
      const texts = 0 === own.length ? {} : fact(f, 'option')
      const options = own.filter(([name]) => null != texts[name].value)
        .map(([name]) => ({ name, code: texts[name].value.codecell }))
      const extras = own.filter(([name]) => null == texts[name].value)
        .map(([name]) => ({ name, type: texts[name].type.cell }))
      const outside = own.filter(([name, rec]) => name === rec.path).map(([name]) => name)
      const required = own.filter(([, rec]) => asked.includes(rec.name)).map(([name]) => name)
      return {
        name: f.name,
        Name: f.Name || camelify(f.name),
        version: String(f.version ?? ''),
        title: fact(f, 'title').inline,
        titleCell: fact(f, 'title').cell,
        transport: f.transport || 'none',
        wraps: isWrapping(f),
        signs: 'sign' === f.transport,
        on: true === fact(f, 'on'),
        at: own.find(([, rec]) => 'active' === rec.key)?.[1].path ?? `feature.${f.name}.active`,
        hooks: Object.keys(f.hook || {}).filter((h: string) => true === f.hook[h]?.active).sort(),
        options,
        extras,
        outside,
        required,
      }
    })
    .sort((a: FeatureDoc, b: FeatureDoc) => a.name.localeCompare(b.name))
}




// `a`, `a` and `b`, `a`, `b` and `c`.
function codeList(names: string[]): string {
  const code = names.map((n: string) => '`' + n + '`')
  return code.length < 2 ? code.join('') :
    code.slice(0, -1).join(', ') + ' and ' + code[code.length - 1]
}


// What a dotted name in the feature tables means, by one they hold; '' where
// they hold none.
function dottedNote(features: FeatureDoc[]): string {
  const name = features.flatMap((f) => [...f.options, ...f.extras])
    .map((o) => o.name).find((n) => n.includes('.'))
  if (null == name) {
    return ''
  }
  const at = name.lastIndexOf('.')
  return `A dotted name is a key inside a block, so \`${name}\` is the
\`${name.slice(at + 1)}\` key of \`${name.slice(0, at)}\`.`
}


// Where to set the options a project's model moves out of the feature's entry.
function outsideNote(f: FeatureDoc): string {
  return 0 === f.outside.length ? '' :
    `Set ${codeList(f.outside)} at the top of the client options, not in the \`${f.name}\` entry.

`
}


// Leads into a client with these features switched on.
function activationNote(features: FeatureDoc[]): string {
  return 'Features are activated ' + (features.some((f) => f.outside.includes(f.at)) ?
    'in the client options:' : 'via the `feature` option:')
}


function requiredNote(f: FeatureDoc): string {
  return 0 === f.required.length ? '' :
    `With \`${f.name}\` on, a client made without ${codeList(f.required)} is refused, except in test mode.

`
}


// Whether a target's features run in the order they were added.
function honoursActivationOrder(model: any, name: string): boolean {
  return false !== languageFor(model, name).sdk?.ordered
}


export {
  activationNote,
  featureDocs,
  codeList,
  dottedNote,
  outsideNote,
  requiredNote,
  honoursActivationOrder,
}

export type { FeatureDoc }
