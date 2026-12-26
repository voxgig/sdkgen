// makeOptions as each reference target ships it, with the option table, spec
// and config a model of that shape generates.

import Path from 'node:path'

import { throws, ok, strictEqual } from 'node:assert'

import { configDefinition } from '../dist/sdkgen'
import { optionSpec, optionTable } from '../dist/helpers/optspec'

import { API_MODEL, makeModel } from './generateharness'
import { sandboxLoad, struct } from './featureharness'


const TM = Path.resolve(__dirname, '..', 'project', '.sdk', 'tm')

// The API's security as apidef records it.
const SECURED = API_MODEL.replace('auth: false', 'auth: true')


// As the Root prepares the model before a target's config reads it.
function defOf(model: any): any {
  model.const = { name: model.name, Name: 'Demo' }
  return configDefinition(model, 'ts').def
}


function shipped(lang: 'ts' | 'js', extra: string, api: string = SECURED,
  features: string[] = ['test', 'secrets'], prepare?: (model: any) => void):
  { makeOptions: any, config: any } {
  const model = makeModel(['ts'], undefined, extra, features, undefined, api, prepare)
  const config = defOf(model)
  const OPTION = Object.fromEntries(optionTable(model, 'ts').map(({ id, ...entry }) => [id, entry]))
  const sch = { OPTION, OPTSPEC: optionSpec(model, 'ts'), ENTITYSPEC: {} }
  const dir = Path.join(TM, lang, 'src', 'utility')
  const ext = 'ts' === lang ? '.ts' : '.js'
  const media = sandboxLoad(Path.join(dir, 'MediaUtility' + ext), {})
  const clean = sandboxLoad(Path.join(dir, 'CleanUtility' + ext),
    { '../types': {}, '../Schema': sch, './MediaUtility': media })
  const option = sandboxLoad(Path.join(dir, 'OptionUtility' + ext),
    { '../types': {}, '../Schema': sch, './StructUtility': struct })
  const makeOptions = sandboxLoad(Path.join(dir, 'MakeOptionsUtility' + ext),
    { '../types': {}, '../Schema': sch, './CleanUtility': clean, './OptionUtility': option }).makeOptions
  return { makeOptions, config }
}


const ctxerror = (code: string, msg: string) => Object.assign(new Error(msg), { code })

function construct(makeOptions: any, options: any, config: any): any {
  return makeOptions({ utility: { struct }, config: struct.clone(config), options, error: ctxerror })
}

function refused(run: () => any, code: string, ...words: string[]): void {
  throws(run, (err: any) => {
    strictEqual(err.code, code, err.message)
    for (const word of words) {
      ok(err.message.includes(word), 'the message names ' + word + ': ' + err.message)
    }
    return true
  })
}


export {
  SECURED,
  construct,
  defOf,
  refused,
  shipped,
}
