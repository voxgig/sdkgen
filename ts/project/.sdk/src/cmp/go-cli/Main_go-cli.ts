
import * as Path from 'node:path'

import {
  cmp, each, deriveEntityNames, entityOps, consumedTarget, fact, targetFeatures, entitySlots, fileMethods,
  entityIdField, matchArg, listMatchArg, dataArg, idLiteral, slotMatchItems, slotArgsItems, litFor,
  activeArgs, opRequestShape,
  File, Content, Fragment, Slot, packageVersion,
  credentialIds, optionPath, optionVariables, serverVariableOption, JSON_LANG,
} from '@voxgig/sdkgen'

import type { OptionVariable } from '@voxgig/sdkgen'

import type {
  ModelEntity,
} from '@voxgig/apidef'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { goModule, goVersion, goAccessor } from './Language_go-cli'


// The boru modules the binary is built on, each at its own release tag: the
// engine a Go program embeds boru with, and the kernel, whose values a word
// reads and gives back.
const BORU = 'github.com/boru-lang/boru'
const BORU_HOST_VERSION = 'v0.0.1'
const BORU_CORE_VERSION = 'v0.0.1'

// What those two require in turn, as go.mod lists it, and the go.sum lines
// of them all. The Go SDK has no line: a local build reads it through
// go.work. Both follow from the versions above: `go mod tidy` writes them.
const BORU_INDIRECT = `	github.com/boru-lang/boru/check/go v0.0.1 // indirect
	github.com/boru-lang/boru/parser/go v0.0.1 // indirect
	github.com/cockroachdb/apd/v3 v3.2.3 // indirect
	github.com/tabnas/json/go v0.5.21 // indirect
	github.com/tabnas/jsonic/go v0.7.12 // indirect
	github.com/tabnas/parser/go v0.12.22 // indirect
`

const BORU_GOSUM = `github.com/boru-lang/boru/basic/go v0.0.1 h1:HtC1cWz2JR9skXqCrJ2N9HQKqyU2fcZp+hF3CRKj938=
github.com/boru-lang/boru/basic/go v0.0.1/go.mod h1:+SX+6iuvYF81+7fQ8zXoRj+Z2coY187ipOOSYFKnlWA=
github.com/boru-lang/boru/check/go v0.0.1 h1:MZZ/bvs+n9xbDQOJQ3lD9gI42yV7rw6tU2cbJnhof8U=
github.com/boru-lang/boru/check/go v0.0.1/go.mod h1:u+iEPxNLlaoCY2j7z7apcvuV21/7bzLaMBuBPVRqYHw=
github.com/boru-lang/boru/core/go v0.0.1 h1:P40DdKlrkd/WK3mX5xvRngegAI5tuqUJZWM2tAWuawQ=
github.com/boru-lang/boru/core/go v0.0.1/go.mod h1:Bp2MIjYf7UQafmVRX+82qybx/Q32sZRuqIumDPOGBPI=
github.com/boru-lang/boru/host/go v0.0.1 h1:N08qxyTz16g1PZ9rSiGTmebZMX1DD6LoA8N4jX6HIsg=
github.com/boru-lang/boru/host/go v0.0.1/go.mod h1:LvDKqYVgC0XYXW2mbtvDFtfpUxeGMT71o2EtdSjVhVA=
github.com/boru-lang/boru/parser/go v0.0.1 h1:Zmk7wdn0ftAq1/ytWhPGij8kX2OhntqBxiUhi373p8Y=
github.com/boru-lang/boru/parser/go v0.0.1/go.mod h1:ALYskKdGJObX2FYeTKXHEZtHtbzIeBEREEz1FfRhW9g=
github.com/boru-lang/boru/pure/go v0.0.1 h1:lgYzBpYUKXAcnKih7phe8fEOkYXR58b1YUcCU5spkCs=
github.com/boru-lang/boru/pure/go v0.0.1/go.mod h1:gjN6QLtuBmp7VI/R64MwU/414ugV+YP0A6DBNrkeBNw=
github.com/cockroachdb/apd/v3 v3.2.3 h1:4Zx+I3R35bFXMnltzmjP79i2cravE4jTRL6ps9Aux80=
github.com/cockroachdb/apd/v3 v3.2.3/go.mod h1:klXJcjp+FffLTHlhIG69tezTDvdP065naDsHzKhYSqc=
github.com/lib/pq v1.10.7 h1:p7ZhMD+KsSRozJr34udlUrhboJwWAgCg34+/ZZNvZZw=
github.com/lib/pq v1.10.7/go.mod h1:AlVN5x4E4T544tWzH6hKfbfQvm3HdbOxrmggDNAPY9o=
github.com/tabnas/debug/go v0.3.13 h1:Y4iIyMVftR6uZgOYmVmWy9WpWeAsYHNF4UwIuIqp1bg=
github.com/tabnas/debug/go v0.3.13/go.mod h1:tfu9bTyKlwrYdmKItt6LrGKKckCrWcNCrHMGzSxMcbM=
github.com/tabnas/json/go v0.5.21 h1:NUY9BPkaBq6NaD1YErkMUVF+x/EjthaIWEJ6CHvyWAw=
github.com/tabnas/json/go v0.5.21/go.mod h1:IxTRUt+1ScGxLEHZIHNCzlp4jOI/0E7pVovZb+3yKLY=
github.com/tabnas/jsonic/go v0.7.12 h1:J0yQK0qYay1aun5ZpYPFsCcIMvkUtm6CsiO2Sb2MAy8=
github.com/tabnas/jsonic/go v0.7.12/go.mod h1:YNdg7KJn/mClF5oY4yPcRhIEh6T1+Qv525Dj+2E62EM=
github.com/tabnas/parser/go v0.12.22 h1:FxgOZIBmb1LXC2mGWB421NPul2maP4ElSnWMOSodRo4=
github.com/tabnas/parser/go v0.12.22/go.mod h1:WrlfEVyZ1QjEIowWiyEu3K1iHj7wxuPut5zoH9Trehk=
github.com/tabnas/support/go v0.3.9 h1:tGaoMTNnPrBw9rtRqQZDmvHpkFgMiMzr3BibEKrtZkc=
github.com/tabnas/support/go v0.3.9/go.mod h1:q+EGPO8fRFQAYDwRHFH4lafD5l5W/NCdY8vhN9IJOkY=
`


// A boru map of what an example sends, from the JSON the SDK documents'
// examples are built from; '' when it sends nothing.
function boruMap(json: string): string {
  const members = Object.entries(JSON.parse(json))
  return 0 === members.length ? '' : '{' + members.map(([key, val]) =>
    (/^[A-Za-z_][A-Za-z0-9_]*$/.test(key) ? key : JSON.stringify(key)) + ':' +
    JSON.stringify(val)).join(',') + '}'
}


function queryOf(ent: any, op: string): string {
  const idF = entityIdField(ent)
  return boruMap('list' === op ? listMatchArg(JSON_LANG, ent) :
    'update' === op ? dataArg(JSON_LANG, ent, 'update', idF) :
    matchArg(JSON_LANG, ent, op, idF, idLiteral(ent, op, idF)))
}


// One command for an operation of an entity, as the shell passes it and as
// the REPL reads it, and the scalar that stands for its query, if one does.
function commandOf(ent: any, op: string):
  { query: string, shell: string, repl: string, scalar: string } {
  const query = queryOf(ent, op)
  const name = String(ent.name).toLowerCase()
  const scalar = /^\{id:-?\d+(\.\d+)?\}$/.test(query) ? query.slice(4, -1) : ''
  return {
    query,
    shell: [op, ...('' === query ? [] : ["'" + query.replace(/'/g, "'\\''") + "'"]), name].join(' '),
    repl: [op, ...('' === query ? [] : [query]), name].join(' '),
    scalar,
  }
}


function phrase(items: string[]): string {
  return items.length < 2 ? items.join('') :
    items.slice(0, -1).join(', ') + ' and ' + items[items.length - 1]
}


type Need = { kind: string, name: string, value: string, note: string, row: string, help: string }

// Whether the primary scheme signs each request: its secret is never sent.
function signs(kit: any): boolean {
  return (fact(kit, 'schemes') as any[]).some((s) => s.primary && 'hmac' === s.kind)
}


function shellValue(text: string): string {
  return /^[\w.:/-]+$/.test(text) ? text : "'" + text.replace(/'/g, "'\\''") + "'"
}


// What a run reads from the environment beyond the base URL: the credential,
// each server variable the API requires and each option the project does, with
// an example value each.
function environment(model: any, options: OptionVariable[]): Need[] {
  const kit = model.main[KIT]
  const auth = fact(kit, 'auth')
  const env = fact(kit, 'env')
  const signed = signs(kit)
  return [
    ...(auth.apikey ? [{ kind: 'apikey', name: env.apikey, value: 'apikey_xxx', note: 'API key',
      row: signed ? 'Id of the key each request is signed with.' : 'API key sent with every request.',
      help: 'api key' }] : []),
    ...(auth.secret ? [{ kind: 'secret', name: env.secret, value: 'secret_xxx', note: 'API secret',
      row: signed ? 'Secret each request is signed with. It is never sent.' :
        'Secret sent with the API key, as HTTP Basic credentials.',
      help: 'api secret' }] : []),
    ...(fact(kit, 'server') as any[]).filter((v: any) => v.required).map((v: any) => ({
      kind: 'server', name: env.server[v.name],
      value: 'your-' + v.name.toLowerCase().replace(/[^a-z0-9]+/g, '-'),
      note: `the ${v.name} of the API URL`,
      row: `The \`${v.name}\` variable of the API's server URL, which has no default.`,
      help: `${v.name} in the url`,
    })),
    ...options.map(({ path, name, text, example }) => {
      const json = text ? '' : ' as JSON'
      const desc = fact(kit, 'optdoc')[path]?.desc?.cell ?? ''
      return {
        kind: 'option', name, value: shellValue(text ? example : JSON.stringify(example)),
        note: `the ${path} option${json}`,
        row: `Required: the \`${path}\` option${json}.${'' === desc ? '' : ' ' + desc}`,
        help: `${path} option${json}`,
      }
    }),
  ]
}


// The options the project requires of every client that no variable of the
// credential, the server or the base URL sets.
function ownOptions(model: any, required: OptionVariable[]): OptionVariable[] {
  const read = Object.values(readPaths(model))
  return required.filter(({ path }) => !read.includes(path))
}


// The variables that set the options the scheme takes. None where the primary
// scheme signs, unless construction refuses a client without them: the hmac
// feature refuses before sending while one is unset.
function credentialNames(model: any): string[] {
  const kit = model.main[KIT]
  const env = fact(kit, 'env')
  if (!fact(kit, 'auth').refuses && signs(kit)) {
    return []
  }
  const byPath: Record<string, string> = {}
  const ids = credentialIds(model)
  for (const [id, name] of [[ids[0], env.apikey], [ids[1], env.secret]]) {
    const path = null == id ? null : optionPath(model, id)
    if (null != path) {
      byPath[path] = name
    }
  }
  return (fact(kit, 'auth').needs as string[]).map((need) => byPath[need]).filter((name) => null != name)
}


// The README's sentence on the line a refusal adds, where a credential is read
// from the environment.
function unsetText(names: string[], what: string, says: string, where: string, stop: string): string {
  const line = 1 === names.length ? names[0] + ' is not set' : names.join(' and ') + ' are not set'
  return 0 === names.length ? '' : `
When ${what} is refused with \`401\` or \`403\` while ${phrase(names.map((name) => '`' + name + '`'))
    .replace(' and ', ' or ')} is unset, ${says} \`${line}${stop}\`${1 < names.length ?
    ', or names only the one that is unset,' : ''} ${where}. The SDK's own message is unchanged.
`
}


// The variables that set what construction refuses a client without.
function requiredNames(model: any, required: OptionVariable[]): string[] {
  const kit = model.main[KIT]
  const env = fact(kit, 'env')
  const paths = readPaths(model)
  const servers = (fact(kit, 'server') as any[]).filter((v: any) => v.required)
    .map((v: any) => env.server[v.name])
  return [...(fact(kit, 'auth').refuses ? credentialNames(model) : []),
    ...required.flatMap(({ path, name }) => path === paths.base ? [env.base] :
      path === paths.server ? servers : [name])]
}


// The README's sentence on the line a refused client adds.
function refusedText(names: string[], says: string, where: string): string {
  const line = 1 === names.length ? names[0] + ' is not set' : phrase(names) + ' are not set'
  return 0 === names.length ? '' : `
With ${phrase(names.map((name) => '`' + name + '`')).replace(' and ', ' or ')} unset, the client is
refused before any request is sent, and ${says} \`${line}\`${2 < names.length ?
    ', or names only those that are unset,' : 1 < names.length ?
      ', or names only the one that is unset,' : ''} ${where}. The SDK's own message is unchanged.
`
}


// The variables a refusal names, as a Go slice; empty where it names none.
function namesVar(name: string, names: string[]): string {
  return `var ${name} = []string{${names.map((one) => JSON.stringify(one)).join(', ')}}\n`
}


// The options read from the environment, each at its path: none the model retired.
function readPaths(model: any): { [read in 'apikey' | 'secret' | 'server' | 'base']: string | null } {
  const kit = model.main[KIT]
  const auth = fact(kit, 'auth')
  const servers = (fact(kit, 'server') as any[]).filter((v: any) => v.required)
  const [credId, secretId] = credentialIds(model)
  return {
    apikey: auth.apikey && null != credId ? optionPath(model, credId) : null,
    secret: auth.secret && null != secretId ? optionPath(model, secretId) : null,
    server: 0 < servers.length ? optionPath(model, serverVariableOption(model)) : null,
    base: optionPath(model, 'base'),
  }
}


function goMapLiteral(keys: string[], val: string): string {
  return keys.reduceRight((inner, key) => `map[string]any{${JSON.stringify(key)}: ${inner}}`, val)
}


// Go that sets a value at an option's path in a map: one assignment where the
// path is one key, else a walk that copies each map on the way.
function placeAt(map: string, path: string, val: string, indent: string): string {
  const keys = path.split('.')
  const last = `[${JSON.stringify(keys[keys.length - 1])}] = ${val}\n`
  if (1 === keys.length) {
    return indent + map + last
  }
  return `${indent}at := ${map}\n` +
    `${indent}for _, key := range []string{${keys.slice(0, -1).map((k) => JSON.stringify(k)).join(', ')}} {\n` +
    `${indent}\tnext := map[string]any{}\n` +
    `${indent}\tif held, ok := at[key].(map[string]any); ok {\n` +
    `${indent}\t\tfor k, v := range held {\n${indent}\t\t\tnext[k] = v\n${indent}\t\t}\n${indent}\t}\n` +
    `${indent}\tat[key] = next\n${indent}\tat = next\n${indent}}\n` +
    indent + 'at' + last
}


// Go that reads the credential, the server variables, the base URL and the
// required options into the SDK options.
function readOptions(model: any, options: OptionVariable[]): string {
  const kit = model.main[KIT]
  const env = fact(kit, 'env')
  const paths = readPaths(model)
  const set = (path: string, val: string) =>
    `\t\tif opts == nil {\n\t\t\topts = map[string]any{}\n\t\t}\n` + placeAt('opts', path, val, '\t\t')
  const servers = (fact(kit, 'server') as any[]).filter((v: any) => v.required)
  const apikey = null == paths.apikey ? '' :
    `\tif apikey := os.Getenv(${JSON.stringify(env.apikey)}); apikey != "" {\n` +
    `\t\topts = ${goMapLiteral(paths.apikey.split('.'), 'apikey')}\n\t}\n`
  const secret = null == paths.secret ? '' :
    `\tif secret := os.Getenv(${JSON.stringify(env.secret)}); secret != "" {\n` +
    set(paths.secret, 'secret') + '\t}\n'
  const vars = null == paths.server ? '' :
    '\tserverVars := map[string]any{}\n' +
    `\tfor name, key := range map[string]string{${servers.map((v: any) =>
      JSON.stringify(v.name) + ': ' + JSON.stringify(env.server[v.name])).join(', ')}} {\n` +
    '\t\tif val := os.Getenv(key); val != "" {\n\t\t\tserverVars[name] = val\n\t\t}\n\t}\n' +
    '\tif 0 < len(serverVars) {\n' + set(paths.server, 'serverVars') + '\t}\n'
  const base = null == paths.base ? '' :
    `\tif base := os.Getenv(${JSON.stringify(env.base)}); base != "" {\n` +
    set(paths.base, 'base') + '\t}\n'
  const own = options.map(({ path, name, text }) =>
    `\tif text := os.Getenv(${JSON.stringify(name)}); text != "" {\n` + (text ? '' :
      '\t\tvar val any\n\t\tif err := json.Unmarshal([]byte(text), &val); err != nil {\n' +
      `\t\t\tfmt.Fprintf(errOut, "${name} is not JSON: %v\\n", err)\n\t\t\treturn 1\n` + '\t\t}\n') +
    set(path, text ? 'text' : 'val') + '\t}\n').join('')
  return apikey + secret + vars + base + own
}


// Go that switches the binary feature on in a copy of those options: one
// assignment, unless an option read shares the first key of its path.
function binaryOn(model: any, options: OptionVariable[], indent: string): string {
  const path = optionPath(model, 'feature.binary.active')
  if (null == path) {
    return ''
  }
  const keys = path.split('.')
  const shared = [...Object.values(readPaths(model)), ...options.map(({ path }) => path)]
    .some((read) => null != read && read.split('.')[0] === keys[0])
  return shared ? placeAt('fopts', path, 'true', indent) :
    `${indent}fopts[${JSON.stringify(keys[0])}] = ${goMapLiteral(keys.slice(1), 'true')}\n`
}


// Whether a call can move a slot's bytes one way: not where only a record that was
// answered before holds the link.
function moves(slot: any, way: 'read' | 'write'): boolean {
  const link = slot.link?.[way]
  return null != slot[way] || (null != link && ('' !== link.action || 'load' === link.op))
}


// What the operation that hands out a slot's link takes in its body, but for a name that
// the slot's own endpoint takes.
function linkArgs(ent: any, slot: any, way: 'read' | 'write'): string[] {
  const link = slot.link?.[way]
  if (null == link) {
    return []
  }
  const pointsOf = (op: string, action: string) =>
    each(ent.op[op].points).filter((pt: any) => action === String(pt?.q?.['$action'] ?? ''))
  const points = pointsOf(link.op, link.action)
  const own = null == slot[way] ? [] : pointsOf(slot[way], slot.action)
  const placed = [...points, ...own].flatMap((pt: any) => Object.values(activeArgs(pt?.g)).flat())
    .map((arg: any) => arg?.n)
  return opRequestShape({ ...ent, op: { ...ent.op, [link.op]: { ...ent.op[link.op], points } } }, link.op).items
    .filter((it: any) => !it.assumed && null == it.in && !placed.includes(it.name)).map((it: any) => it.name)
}


// A slot's entry in the table that the file calls read.
function slotEntry(ent: any, slot: any): string {
  const args = (['read', 'write'] as const).map((way) => ({ way, names: linkArgs(ent, slot, way) }))
    .filter(({ names }) => 0 < names.length)
    .map(({ way, names }) => `, ${way}Args: []string{${names.map((name) => JSON.stringify(name)).join(', ')}}`)
  return `{read: ${moves(slot, 'read')}, write: ${moves(slot, 'write')}${args.join('')}}`
}


// The file words this CLI registers, the entities they reach, and why it
// has none where it has none: the SDK's binary feature, its fs plugin and a
// slot in the model must all be there.
function fileWords(model: any, sdkName: string, entities: any[]) {
  const binary = targetFeatures(model, sdkName).binary
  const { links, sessions } = fileMethods(model, model.main[KIT].target[sdkName])
  const slotted = entities.map((ent: any) => ({ ent, slots: entitySlots(ent, { links, sessions })
    .filter((slot: any) => moves(slot, 'read') || moves(slot, 'write')) }))
    .filter((item: any) => 0 < item.slots.length)
  const shipped = null != binary && false !== binary.active && 0 < slotted.length
  const fsOn = shipped && true === binary.plugin?.fs?.active
  const reads = slotted.some((item: any) => item.slots.some((slot: any) => moves(slot, 'read')))
  const writes = slotted.some((item: any) => item.slots.some((slot: any) => moves(slot, 'write')))
  const words = !fsOn ? [] : [...(reads ? ['save', 'saveinto'] : []), ...(writes ? ['put'] : [])]
  return { words, slotted, needsFs: shipped && !fsOn }
}


const Main = cmp(function Main(props: any) {
  const { target } = props
  const { model } = props.ctx$

  const sdk = consumedTarget(model, target, props.ctx$.stdrep.SDKREL)
  const sdkModule = goModule(model, sdk.name)
  const cliModule = goModule(model, target.name)
  // What `go build` names the binary when no -o is given.
  const built = Path.posix.basename(cliModule)

  const entityMap: any = getModelPath(model, `main.${KIT}.entity`)
  deriveEntityNames(entityMap)
  const entityNames = Object.keys(entityMap).map(n => n.toLowerCase())

  const FRAGMENT = Path.normalize(__dirname + '/../../../src/cmp/go-cli/fragment')

  File({ name: '.gitignore' }, () => Content(`/dist/
/${model.name}-cli
/${built}
/go.work
/go.work.sum
.jostraca/
`))

  const bin = `${model.name}-cli`
  const entityCount = entityNames.length

  const activeEntityObjs: any[] =
    Object.values(entityMap).filter((e: any) => e && e.active !== false)
  const files = fileWords(model, sdk.name, activeEntityObjs)

  const env = fact(model.main[KIT], 'env')
  const baseEnv = env.base
  const required = optionVariables(model, sdk.name, 0 < files.words.length ? ['binary'] : [])
  const options = ownOptions(model, required)
  const needs = environment(model, options)
  const keyed = needs.some((need) => 'apikey' === need.kind)
  const servered = needs.some((need) => 'server' === need.kind)
  // What a run is set up with before its first call: the credential only where
  // the facts show it for the calls this CLI can make.
  const quick = fact(model.main[KIT], 'quick').surface
  const setup = quick.key ? needs : needs.filter((need) => 'apikey' !== need.kind && 'secret' !== need.kind)
  const setupKeyed = quick.key && keyed
  const said = quick.text.env.text

  const CLI_VERB_ROWS: Record<string, string> = {
    list:   '| `list`   | `list <entity>` · `list <query> <entity>`     | First page of records          |',
    load:   '| `load`   | `load <entity>` · `load <query> <entity>`     | A single record                |',
    update: '| `update` | `update <query> <entity>`                     | Update a record, return it     |',
  }

  // Concrete examples, each gated on the ops the entity it names can run
  // without an action, so no example is refused.
  const firstEntityObj: any = activeEntityObjs[0]
  const firstEntity = firstEntityObj
    ? String(firstEntityObj.name).toLowerCase()
    : (entityNames[0] || 'entity')
  const hasOp = (entity: any, op: string) => entityOps(entity).includes(op)
  const firstHas = (op: string) => hasOp(firstEntityObj, op)
  const wordsOf = (entity: any) => ['list', 'load', 'update'].filter((op) => hasOp(entity, op))
  const wordless = activeEntityObjs.filter((ent: any) => 0 === wordsOf(ent).length)
  // The words the binary registers: those an active entity runs.
  const words = ['list', 'load', 'update'].filter((op) => activeEntityObjs.some((ent: any) => hasOp(ent, op)))
  const wordList = words.map((op) => '\`' + op + '\`').join(' / ')
  const verbRows = words.map((op) => CLI_VERB_ROWS[op]).join('\n')
  const fileUsage = files.words.map((word) => word + ' {<record>,' + ({
    save: '"$to":<file>', saveinto: '"$dir":<directory>', put: '"$from":<file>' } as any)[word] + '} <entity>').join(' / ')
  const bare = [...(servered ? ['a server variable'] : []), ...(0 < options.length ? ['a required option'] : [])]
  const usage = [...needs.map((need) => `${need.name} (${need.help})`), `${baseEnv} (base url override)`]
  const otherLister = activeEntityObjs.slice(1).find((e: any) => hasOp(e, 'list'))
  const entityNoun = entityCount === 1 ? 'entity' : 'entities'
  // The best single example expression this SDK can actually run, for the
  // tutorial/REPL walkthroughs (never demonstrates an unsupported op).
  const exampleWord = ['list', 'load', 'update'].find((op) => firstHas(op))
  const example = null == exampleWord ? null : commandOf(firstEntityObj, exampleWord)
  const exampleOp = null == example ? '' : example.repl
  // Fallback differs by context: a COMMAND-LINE arg uses the `--help` flag;
  // the `/`-prefixed meta-command is only valid INSIDE the REPL.
  const cliExampleExpr = null == example ? '--help' : example.shell
  const replExampleExpr = exampleOp || '/help'

  const list = firstHas('list') ? commandOf(firstEntityObj, 'list') : null
  const load = firstHas('load') ? commandOf(firstEntityObj, 'load') : null
  const update = firstHas('update') ? commandOf(firstEntityObj, 'update') : null
  // A query a scalar stands for, shown both ways, with the comments aligned.
  const loads: [string, string][] = null == load ? [] : '' === load.scalar ? [[load.shell, '']] : [
    [`load ${load.scalar} ${firstEntity}`, `{id:${load.scalar}} shorthand`],
    [load.shell, 'explicit match map'],
  ]
  const loadWidth = Math.max(0, ...loads.map(([cmd]) => cmd.length))
  const loadLines = (pad: number) => loads.map(([cmd, note]) =>
    `./${bin} ` + ('' === note ? cmd : cmd.padEnd(loadWidth + pad) + ' # ' + note))

  const ex: string[] = []
  let step = 0
  ex.push(`# ${++step}. Build a native binary (-> dist/<os>-<arch>/${bin})`)
  ex.push('make build')
  ex.push('')
  ex.push(`# ${++step}. See usage (words, entities, env vars)`)
  ex.push(`./${bin} --help`)
  ex.push('')
  if (0 < setup.length) {
    ex.push(`# ${++step}. ${setupKeyed ? 'Provide credentials' : 'Configure it'} once, via the environment`)
    setup.forEach((need) => ex.push(`export ${need.name}=${need.value}`))
    ex.push('')
  }
  ex.push(`# ${++step}. Each command line is ONE boru expression, run against the API:`)
  if (null != list) ex.push(`./${bin} ${list.shell}`)
  ex.push(...loadLines(11))
  if (null != update) ex.push(`./${bin} ${update.shell}`)
  if (null != otherLister) {
    ex.push(`./${bin} ${commandOf(otherLister, 'list').shell}`)
  }
  ex.push('')
  ex.push(`# ${++step}. Override the API base URL for a single call`)
  ex.push(`${baseEnv}=https://api.example.com ./${bin} ${cliExampleExpr}`)
  ex.push('')
  ex.push(`# ${++step}. No arguments -> interactive REPL`)
  ex.push(`./${bin}`)
  ex.push(`${model.name}> ${replExampleExpr}`)
  ex.push(`${model.name}> /quit`)
  const exampleBlock = ex.join('\n')

  const howtos: string[] = []
  if (null != list) howtos.push(`### List the records of an entity

\`\`\`sh
./${bin} ${list.shell}
\`\`\`

${'' === list.query ? '\`list <entity>\` returns the first page of records.' :
    '\`list <query> <entity>\` returns the first page of records under the parent the query names.'} \`<entity>\` is a bareword —
it is auto-quoted as an boru atom, so no quotes are needed.`)

  if (null != load) howtos.push(`### Load a single record

\`\`\`sh
${loadLines(5).map((line) => line.replace(/ # \{id:(.*)\} shorthand$/, ' # scalar shorthand for {id:$1}')).join('\n')}
\`\`\`

${'' === load.query ?
    `\`load <entity>\` needs no query for \`${firstEntity}\`, which has one record.` :
    `The query is a **match map** naming the record (\`${load.query}\`)${'' === load.scalar ? '' :
      ', or a **scalar**, treated as \`{id:<scalar>}\`'}. Quote the map so your shell passes it through intact.`}`)

  if (null != update) howtos.push(`### Update a record

\`\`\`sh
./${bin} ${update.shell}
\`\`\`

The match map names the record and carries any new field values; the updated
record is printed back.`)

  const fileItem: any = files.slotted[0]
  if (0 < files.words.length) {
    const ent = fileItem.ent
    const name = String(ent.name).toLowerCase()
    const byLink = files.slotted.some((item: any) => item.slots.some((slot: any) => null != slot.link))
    const readSlot = fileItem.slots.find((one: any) => moves(one, 'read'))
    const writeSlot = fileItem.slots.find((one: any) => moves(one, 'write'))
    const idF = entityIdField(ent)
    const keyed = (slot: any, way: 'read' | 'write', keys: string) => {
      const op = String(slot[way] ?? slot.link[way].op)
      const items = [...slotMatchItems(ent, slot, way), ...slotArgsItems(ent, slot, way)]
      const record = Object.fromEntries(items.map((it: any) => [it.name,
        JSON.parse(idF === it.name ? idLiteral(ent, op, idF) : litFor(JSON_LANG, it.type))]))
      return "'{" + [boruMap(JSON.stringify(record)).slice(1, -1), ...('' === slot.name ? [] :
        ['"$action":' + JSON.stringify(slot.name)]), keys].filter((part) => '' !== part).join(',') + "}'"
    }
    const lines = [
      ...(null == readSlot ? [] : [`./${bin} save ${keyed(readSlot, 'read', '"$to":"./' + name + '.bin"')} ${name}`,
        `./${bin} saveinto ${keyed(readSlot, 'read', '"$dir":"./downloads"')} ${name}`]),
      ...(null == writeSlot ? [] :
        [`./${bin} put ${keyed(writeSlot, 'write', '"$from":"./' + name + '.bin"')} ${name}`]),
    ]
    howtos.push(`### Save and send files

\`\`\`sh
${lines.join('\n')}
\`\`\`

The map names the record, gives each other argument the slot's endpoint takes,
${byLink ? "or the one that hands out the slot's link,\n" : ''}and names the slot as \`"$action"\` (left out for the entity's own). A file is
never replaced unless the map says \`"$overwrite":true\`; \`saveinto\` takes the
server's file name, made safe, inside a directory that must exist. Each word
prints what it moved (path, size, type and, where the server gave them, its
etag, digest and name), never the bytes.`)
  }

  const code = (text: string) => '`' + text + '`'
  const slotRows = files.slotted.flatMap((item: any) => item.slots.map((slot: any) =>
    `| ${code(String(item.ent.name).toLowerCase())} | ${'' === slot.name ? 'its own' : code(slot.name)} | ` +
    files.words.filter((word) => moves(slot, 'put' === word ? 'write' : 'read'))
      .map(code).join(', ') + ' |')).join('\n')

  const exports = [...needs.map((need) => [`export ${need.name}=${need.value}`, need.note]),
    [`export ${baseEnv}=https://api.example.com`,
      servered ? 'or: the whole API base URL' : 'optional: override the API base URL']]
  const width = Math.max(...exports.map(([line]) => line.length)) + 1
  howtos.push(`### ${keyed ? 'Authenticate and choose' : 'Choose'} an environment

Configuration is read from the environment — nothing is written to disk:

\`\`\`sh
${exports.map(([line, note]) => line.padEnd(width) + ' # ' + note).join('\n')}
./${bin} ${cliExampleExpr}
\`\`\`

${1 === exports.length ? 'It is' : 2 === exports.length ? 'Both are' : 'Each is'} injectable by a secrets vault${keyed ?
    ', so the key never has to be typed inline' : ''}.`)

  howtos.push(`### Explore interactively with the REPL

Run with no arguments to open a REPL (prompt \`${model.name}>\`). Each line is
evaluated as its own boru expression:

\`\`\`text
$ ./${bin}
${exampleOp ? `${model.name}> ${exampleOp}\n` : ''}${model.name}> /help
${model.name}> /quit
\`\`\``)

  howtos.push(`### Cross-compile release binaries

\`\`\`sh
make build       # native binary for this machine
make build-all   # linux/darwin/windows x amd64/arm64, under dist/<os>-<arch>/
\`\`\``)

  howtos.push(`### Discover the available entities

\`/help\` in the REPL lists the entities a word runs on, as [Entities](#entities)
below does — this SDK exposes ${entityCount} ${entityNoun}.`)

  const howtoBlock = howtos.join('\n\n')

  const tutorialEnv = 0 === setup.length ? '' : `2. **Set ${phrase([
    ...(setupKeyed ? ['your API key'] : []),
    ...(setup.some((need) => 'secret' === need.kind) ? ['secret'] : []),
    ...(servered ? ['the server variables'] : []),
    ...(0 < options.length ? ['the required option' + (1 < options.length ? 's' : '')] : []),
  ])}** (read from the environment):

   \`\`\`sh
${setup.map((need) => `   export ${need.name}=${need.value}`).join('\n')}
   \`\`\`

`
  const tutorialStep = 0 === setup.length ? 1 : 2

  const goSdk = '' !== sdk.dir ? `the sibling Go SDK at \`${sdk.path}\`` :
    sdk.away ? 'the Go SDK in ' + ('' === sdk.url ? 'its own repository' :
      `[its own repository](${sdk.url})`) : `the Go SDK at \`${sdk.path}\``
  const here = 'folder' === fact(target, 'place') ? `this \`${target.name}/\` directory` :
    'the repository root'
  const source = 'external' === fact(target, 'place') ? 'the SDK project' : 'this repo'

  // go install reads go.mod alone, so only a released SDK tag satisfies it.
  const sdkVersion = 'v' + packageVersion(model, sdk.name)
  const installHowto = '' === fact(target, 'tag') ? '' : `### Install with go install

Once this module's release tag is on its repository, Go builds and installs the
binary without a clone:

\`\`\`sh
go install ${cliModule}@latest   # -> $(go env GOPATH)/bin/${built}
\`\`\`

The binary takes the module's last path element as its name, \`${built}\`.

`
  const resolveText = `### How the SDK is resolved

\`go.mod\` requires \`${sdkModule}\` at \`${sdkVersion}\`, the SDK's own release
tag, with no \`replace\`, so \`go install\` and the Go module proxy can resolve it.
\`make build\` first writes a \`go.work\`, which git ignores, that replaces the SDK
with ${goSdk}, so a local build reads the SDK
checkout instead of the release. The release tag of this module is cut
only once the SDK's own \`${sdkVersion}\` tag is on the repository.

`

  File({ name: 'README.md' }, () => Content(`# ${model.name}-cli

boru-driven command-line client **and** interactive REPL for the ${model.Name}
SDK. Each command line is parsed as a single [boru](https://github.com/boru-lang/boru)
expression and evaluated against the live API; run it with no arguments to drop
into a REPL. Built on \`${BORU}/host/go\` and
${goSdk}.

## Examples

\`\`\`sh
${exampleBlock}
\`\`\`

${'' === said ? '' : said + '\n\n'}> The rest of this guide follows the [Diátaxis](https://diataxis.fr) framework:
> a hands-on **Tutorial**, task-focused **How-to guides**, a factual
> **Reference**, and background **Explanation**.

## Tutorial: your first query in under a minute

1. **Build the binary.** From ${here}:

   \`\`\`sh
   make build          # -> dist/<os>-<arch>/${bin}
   \`\`\`

${tutorialEnv}${tutorialStep + 1}. **Run a query.** Evaluate an boru expression against the API (or run with no
   arguments to open the REPL):

   \`\`\`sh
   ./dist/*/${bin} ${cliExampleExpr}
   \`\`\`

${tutorialStep + 2}. **Go interactive.** Run the binary with no arguments to open the REPL, then
   type \`/help\` for the word and entity lists and \`/quit\` to leave.

That is the whole loop: *build → ${setupKeyed ? 'set key → ' : 0 < setup.length ? 'configure → ' : ''}evaluate boru expressions*.

## How-to guides

${howtoBlock}

${installHowto}## Reference

### Words

${0 === words.length ? 'The CLI registers no boru words: no entity has a list, load or update.' :
    `The CLI registers these boru words, each bound to the SDK:

| Word     | Signatures                                    | Returns                        |
|----------|-----------------------------------------------|--------------------------------|
${verbRows}`}

- \`<entity>\` is a bareword, auto-quoted as an boru atom (e.g. \`${firstEntity}\`).
- \`<query>\` is either a **Map** naming the record, or a **Scalar**, which is
  always wrapped as \`{id:<value>}\`.

${0 < files.words.length ? `### File words

| Word | Keys beyond the record's | Does |
|------|--------------------------|------|
${files.words.map((word) => ({
    save: '| \`save\` | \`"$action"\`, \`"$to"\` (required), \`"$overwrite"\` | Writes the slot to the file \`$to\` names |',
    saveinto: '| \`saveinto\` | \`"$action"\`, \`"$dir"\` (required), \`"$name"\`, \`"$overwrite"\` | Writes the slot under the server\'s file name, made safe, inside \`$dir\` |',
    put: '| \`put\` | \`"$action"\`, \`"$from"\` (required), \`"$ifmatch"\` | Sends the file \`$from\` names as the slot |',
  } as any)[word]).join('\n')}

The slots each entity has:

| Entity | Slot | Words |
|--------|------|-------|
${slotRows}

A slot or a key the model does not have is refused before any request.

` : files.needsFs ? `### File words

The SDK's model has file slots, but its binary feature's \`fs\` plugin is off,
so this CLI registers no file words. Turn it on with
\`main: kit: feature: binary: plugin: fs: active: true\` and regenerate.

` : ''}### Environment variables

| Variable | Purpose |
|----------|---------|
${needs.map((need) => `| \`${need.name}\` | ${need.row} |\n`).join('')}| \`${baseEnv}\` | ${servered ?
    'The whole API base URL, in place of the server variables.' :
    'Optional override of the API base URL.'} |

Unset variables fall back to the SDK's built-in defaults${0 === bare.length ? '' :
    ', and ' + bare.join(' or ') + ' has none'}.
${refusedText(requiredNames(model, required), 'the CLI prints', 'on its own line after the SDK\'s error')}${
  fact(model.main[KIT], 'auth').refuses ? '' :
    unsetText(credentialNames(model), 'a command', 'the CLI prints', 'on its own line after the error', '')}
### CLI flags

- \`--help\` / \`-h\` — print usage (words, entities, env vars) and exit.

### REPL commands

A line that starts with \`/\` is a command of the REPL. Every other line is
evaluated as boru, and an expression a line leaves open, such as a map that is
not closed yet, goes on with the next line:

- \`/help\` — the word list, the entity list and these commands
- \`/quit\` — leave the REPL, as the end of the input does
- \`/stack [n]\` — the values the last line left, or the last \`n\` of them
- \`/describe [name]\` — the names a line can use, or what one of them is

### Exit codes

| Code | Meaning |
|------|---------|
| \`0\` | Success (also the normal REPL exit). |
| \`1\` | Parse error, word-registration error, or an API/evaluation error. |

### Build targets

| Target | Result |
|--------|--------|
| \`make build\` | Native binary at \`dist/<os>-<arch>/${bin}\`. |
| \`make build-all\` | linux/darwin/windows x amd64/arm64, each under its own \`dist/<os>-<arch>/\`. |
| \`make clean\` | Remove \`dist/\` and any stray binaries. |

### Entities

${wordless.length === activeEntityObjs.length ? 'No word runs on any entity of this SDK.' :
    `The entities a word runs on, each with its words:

| Entity | Words |
|--------|-------|
${activeEntityObjs.filter((ent: any) => !wordless.includes(ent)).map((ent: any) =>
      `| \`${String(ent.name).toLowerCase()}\` | ${wordsOf(ent).map((op) => '\`' + op + '\`').join(', ')} |`).join('\n')}`}
${0 === wordless.length ? '' : `
The SDK's other ${1 === wordless.length ? 'entity' : 'entities'}, ${phrase(wordless.map((ent: any) =>
    '\`' + String(ent.name).toLowerCase() + '\`'))}, ${1 === wordless.length ? 'has' : 'have'} no list, load or update.
`}
## Explanation

### Why boru?

The whole command line is one [boru](https://github.com/boru-lang/boru) expression,
not a fixed \`verb --flag\` grammar. That means the same binary works one-shot
(\`./${bin} <expr>\`) and interactively (the REPL), and expressions compose the
same way in both. ${0 === words.length ? 'Each' : `${wordList} ${1 < words.length ? 'are' : 'is an'}`} ordinary boru *word${1 < words.length ? 's' : ''}* bound to
the SDK — adding SDK operations is adding words, not re-parsing flags.

### How it is wired

\`main.go\` builds the SDK client (configured from the environment), creates a
boru engine with \`host.New\`, and ${0 === words.length ?
    `\`words.go\` declares no words, as no entity has a list, load or update; the
binary is built on ${goSdk}.` :
    `\`words.go\` declares ${wordList} on it with
\`Command\`: word${1 < words.length ? 's that dispatch' : ' that dispatches'} on the entity atom and call${1 < words.length ? '' : 's'} ${goSdk}.`}
Results are unwrapped from their \`Entity\` wrappers to plain data before being
printed. The engine has no other word: what a command line can say is what
\`/help\` lists. The REPL is the engine's own loop (\`host/go/repl\`).

${resolveText}### Output format

Each result value is printed as boru writes it (a JSON-like rendering of the
record or list of records, a map's keys sorted), with every character a
terminal would act on escaped. One-shot mode prints each value on a line of its
own to stdout; the REPL shows the values a line left on one line. An error is
reported on stderr as \`error:\` and boru's report of it — its code, its message
and the place in the expression — with a non-zero exit code in one-shot mode.

## Generated by

sdkgen \`${target.name}\` target. See the target source under \`.sdk/src/cmp/${target.name}/\` in
${source}, or upstream at
\`github.com/voxgig/sdkgen/project/.sdk/src/cmp/${fact(target, 'origin')}/\`.
`))

  // go.mod — the Go SDK at its release tag, which `go install` resolves; a
  // replace would make the module uninstallable. The go directive must be
  // >= the boru modules' own (go 1.27.0) — keep in step with their versions.
  File({ name: 'go.mod' }, () => Content(`module ${cliModule}

go ${goVersion(model, target.name, '1.27.0')}

require ${sdkModule} v${packageVersion(model, sdk.name)}

require (
	${BORU}/core/go ${BORU_CORE_VERSION}
	${BORU}/host/go ${BORU_HOST_VERSION}
)

require (
${BORU_INDIRECT})
`))

  // go.sum — required for `go build` to accept the boru modules and what they
  // require. Pinned alongside their versions above.
  File({ name: 'go.sum' }, () => Content(BORU_GOSUM))

  File({ name: 'Makefile' }, () => Content(`# ${model.name}-cli build. GENERATED by @voxgig/sdkgen ${target.name} target.
BINARY := ${model.name}-cli
DIST := dist
GOOS := $(shell go env GOOS)
GOARCH := $(shell go env GOARCH)
EXT := $(if $(filter windows,$(GOOS)),.exe,)

.PHONY: build build-all clean

# go.mod requires the Go SDK at its release tag. A local build reads the SDK
# checkout instead, through a workspace file that git ignores.
go.work:
\tgo work init .
\tgo work edit -replace ${sdkModule}=${sdk.path}

# Native build for the current machine -> dist/<os>-<arch>/${model.name}-cli.
build: go.work
\tgo build -o $(DIST)/$(GOOS)-$(GOARCH)/$(BINARY)$(EXT) .

# Cross-compiled release binaries: three desktop OSes x amd64/arm64, each named
# ${model.name}-cli (+ .exe on windows) inside its own dist/<os>-<arch>/ folder.
build-all: clean go.work
\tGOOS=linux   GOARCH=amd64 go build -o $(DIST)/linux-amd64/$(BINARY) .
\tGOOS=linux   GOARCH=arm64 go build -o $(DIST)/linux-arm64/$(BINARY) .
\tGOOS=darwin  GOARCH=amd64 go build -o $(DIST)/darwin-amd64/$(BINARY) .
\tGOOS=darwin  GOARCH=arm64 go build -o $(DIST)/darwin-arm64/$(BINARY) .
\tGOOS=windows GOARCH=amd64 go build -o $(DIST)/windows-amd64/$(BINARY).exe .
\tGOOS=windows GOARCH=arm64 go build -o $(DIST)/windows-arm64/$(BINARY).exe .

clean:
\trm -rf $(DIST) $(BINARY) ${built}
`))

  File({ name: 'main.go' }, () => {
    Fragment(
      {
        from: Path.join(FRAGMENT, 'main.fragment.go'),
        replace: {
          ...props.ctx$.stdrep,
          GOMODULE: sdkModule,
          CLIBINNAME: bin,
          TARGETNAME: target.name,
          '/[ \\t]*\\/\\/ #Options\\n/': () => Content(readOptions(model, options)),
          '/[ \\t]*\\/\\/ #ImportJson\\n/': () => Content(options.some((one) => !one.text) ?
            '\t"encoding/json"\n' : ''),
          '/[ \\t]*\\/\\/ #CredentialVars\\n/': () => Content(namesVar('credentialVars', credentialNames(model))),
          '/[ \\t]*\\/\\/ #RequiredVars\\n/': () => Content(
            namesVar('requiredVars', requiredNames(model, required))),
          '/[ \\t]*\\/\\/ #UsageWords\\n/': () => Content(0 === words.length ? '' :
            `\tfmt.Fprintln(out, "Words:    ${words.join(' / ')} <query?> <entity>")\n`),
          '/[ \\t]*\\/\\/ #UsageFiles\\n/': () => Content(0 === files.words.length ? '' :
            `\tfmt.Fprintln(out, ${JSON.stringify('Files:    ' + fileUsage)})\n`),
          '/[ \\t]*\\/\\/ #ReplFiles\\n/': () => Content(0 === files.words.length ? '' :
            `\tfmt.Fprintln(c.Out, ${JSON.stringify('files:    ' + fileUsage)})\n`),
          '/[ \\t]*\\/\\/ #FileWords\\n/': () => Content(0 === files.words.length ? '' :
            '\tif err := declareFileWords(eng, opts); err != nil {\n' +
            '\t\tfmt.Fprintf(errOut, "word registration: %v\\n", err)\n\t\treturn 1\n\t}\n'),
          '/[ \\t]*\\/\\/ #UsageEnv\\n/': () => Content(`\tfmt.Fprintln(out, "Env:      ${usage.join(', ')}")\n`),
          '/[ \\t]*\\/\\/ #ReplWords\\n/': () => Content(0 === words.length ? '' :
            `\tfmt.Fprintln(c.Out, "words:    ${words.join(' / ')} <query?> <entity>")\n`),
        },
      },
      () => {
        Slot({ name: 'promptName' }, () => Content(model.name))
        Slot({ name: 'entityNamesSpaced' }, () => Content(activeEntityObjs
          .filter((ent: any) => !wordless.includes(ent))
          .map((ent: any) => String(ent.name).toLowerCase()).join(' ')))
      },
    )
  })

  if (0 < files.words.length) File({ name: 'files.go' }, () => {
    Fragment(
      {
        from: Path.join(FRAGMENT, 'files.fragment.go'),
        replace: {
          ...props.ctx$.stdrep,
          GOMODULE: sdkModule,
          TARGETNAME: target.name,
          FILEWORDS: files.words.map((word) => JSON.stringify(word)).join(', '),
          '/[ \\t]*\\/\\/ #BinaryOn\\n/': () => Content(binaryOn(model, options, '\t\t\t')),
        },
      },
      () => {
        Slot({ name: 'fileSlots' }, () => Content(files.slotted.map((item: any) =>
          `\t${JSON.stringify(String(item.ent.name).toLowerCase())}: {\n` + item.slots.map((slot: any) =>
            `\t\t${JSON.stringify(slot.name)}: ${slotEntry(item.ent, slot)},\n`)
            .join('') + '\t},').join('\n')))
        Slot({ name: 'fileHandles' }, () => Content(files.slotted.map((item: any) => {
          const own = item.slots.every((slot: any) => '' === slot.name)
          const named = item.slots.some((slot: any) => '' === slot.name) ? '...string' : 'string'
          return `\tcase ${JSON.stringify(String(item.ent.name).toLowerCase())}:
\t\tent := client.${goAccessor(item.ent.Name)}(nil)
\t\tent.Data(record)
\t\tent.Match(record)
\t\tif slotted, ok := ent.(interface {
\t\t\tBinary(${own ? '' : named}) *codec.BinaryHandle
\t\t}); ok {
\t\t\treturn slotted.Binary(${own ? '' : 'slot'})
\t\t}`
        }).join('\n')))
      },
    )
  })

  File({ name: 'words.go' }, () => {
    Fragment(
      {
        from: Path.join(FRAGMENT, 'words.fragment.go'),
        replace: {
          ...props.ctx$.stdrep,
          GOMODULE: sdkModule,
          TARGETNAME: target.name,
          CLIWORDS: words.map((op) => JSON.stringify(op)).join(', '),
          // With no word, a case still reads ent and arg, which Go requires.
          '/[ \\t]*\\/\\/ #WordCases\\n/': () => Content(words.map((op) =>
            `\tcase ${JSON.stringify(op)}:\n\t\tresult, err = ent.${op.charAt(0).toUpperCase() + op.slice(1)}(arg, nil)\n`)
            .join('') || '\tcase "":\n\t\tresult = []any{ent, arg}\n'),
        },
      },
      () => {
        Slot({ name: 'entityCases' }, () => {
          each(entityMap, (entity: ModelEntity) => {
            const lower = entity.name.toLowerCase()
            const pascal = (entity as any).Name
            Content(`\tcase "${lower}":
\t\treturn client.${pascal}(nil), nil
`)
          })
        })
      },
    )
  })
})


export {
  Main
}
