
import * as Path from 'node:path'

import {
  cmp, each, deriveEntityNames, entityIdField, mcpTools, matchArg, requiredItems, dataArg, idLiteral,
  consumedTarget, fact, targetFeatures, entitySlots, fileMethods, slotMatchItems, slotArgsItems, activeArgs,
  opRequestShape,
  File, Content, Fragment, Slot, packageVersion, MCP_WRITE_OPS,
  credentialIds, optionPath, optionVariables, serverVariableOption, JSON_LANG,
} from '@voxgig/sdkgen'

import type { McpTool, OptionVariable } from '@voxgig/sdkgen'

import type {
  ModelEntity,
} from '@voxgig/apidef'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { goModule, goVersion, goAccessor } from './Language_go-mcp'


const MCP_GO_SDK_VERSION = 'v1.6.0'

// go.sum entries for MCP_GO_SDK_VERSION and its transitive deps. The Go SDK
// has none: a local build reads it through go.work. Deterministic because the version
// is pinned above — regenerate with `go mod tidy` and update BOTH constants
// together when bumping MCP_GO_SDK_VERSION.
const MCP_GO_SDK_GOSUM = `github.com/golang-jwt/jwt/v5 v5.3.1 h1:kYf81DTWFe7t+1VvL7eS+jKFVWaUnK9cB1qbwn63YCY=
github.com/golang-jwt/jwt/v5 v5.3.1/go.mod h1:fxCRLWMO43lRc8nhHWY6LGqRcf+1gQWArsqaEUEa5bE=
github.com/google/go-cmp v0.7.0 h1:wk8382ETsv4JYUZwIsn6YpYiWiBsYLSJiTsyBybVuN8=
github.com/google/go-cmp v0.7.0/go.mod h1:pXiqmnSA92OHEEa9HXL2W4E7lf9JzCmGVUdgjX3N/iU=
github.com/google/jsonschema-go v0.4.3 h1:/DBOLZTfDow7pe2GmaJNhltueGTtDKICi8V8p+DQPd0=
github.com/google/jsonschema-go v0.4.3/go.mod h1:r5quNTdLOYEz95Ru18zA0ydNbBuYoo9tgaYcxEYhJVE=
github.com/modelcontextprotocol/go-sdk v1.6.0 h1:PPLS3kn7WtOEnR+Af4X5H96SG0qSab8R/ZQT/HkhPkY=
github.com/modelcontextprotocol/go-sdk v1.6.0/go.mod h1:kzm3kzFL1/+AziGOE0nUs3gvPoNxMCvkxokMkuFapXQ=
github.com/segmentio/asm v1.1.3 h1:WM03sfUOENvvKexOLp+pCqgb/WDjsi7EK8gIsICtzhc=
github.com/segmentio/asm v1.1.3/go.mod h1:Ld3L4ZXGNcSLRg4JBsZ3//1+f/TjYl0Mzen/DQy1EJg=
github.com/segmentio/encoding v0.5.4 h1:OW1VRern8Nw6ITAtwSZ7Idrl3MXCFwXHPgqESYfvNt0=
github.com/segmentio/encoding v0.5.4/go.mod h1:HS1ZKa3kSN32ZHVZ7ZLPLXWvOVIiZtyJnO1gPH1sKt0=
github.com/yosida95/uritemplate/v3 v3.0.2 h1:Ed3Oyj9yrmi9087+NczuL5BwkIc4wvTb5zIM+UJPGz4=
github.com/yosida95/uritemplate/v3 v3.0.2/go.mod h1:ILOh0sOhIJR3+L/8afwt/kE++YT040gmv5BQTMR2HP4=
golang.org/x/oauth2 v0.35.0 h1:Mv2mzuHuZuY2+bkyWXIHMfhNdJAdwW3FuWeCPYN5GVQ=
golang.org/x/oauth2 v0.35.0/go.mod h1:lzm5WQJQwKZ3nwavOZ3IS5Aulzxi68dUSgRHujetwEA=
golang.org/x/sys v0.41.0 h1:Ivj+2Cp/ylzLiEU89QhWblYnOE9zerudt9Ftecq2C6k=
golang.org/x/sys v0.41.0/go.mod h1:OgkHotnGiDImocRcuBABYBEXf8A9a87e/uXjp9XT3ks=
golang.org/x/tools v0.42.0 h1:uNgphsn75Tdz5Ji2q36v/nsFSfR/9BRFvqhGBaJGd5k=
golang.org/x/tools v0.42.0/go.mod h1:Ma6lCIwGZvHK6XtgbswSoWroEkhugApmsXyrUmBhfr0=
`


type ToolSpec = {
  type: string, field: string, key: string, optional: boolean, help: string,
  summary: string, verb: string, returns: string, annotations: string,
}

// What each tool takes and says. `field` is the argument the operation reads.
// What the list, load and remove tools say of their query depends on the
// entities they serve; see specOf.
const TOOL_SPEC: Record<string, ToolSpec> = {
  list: {
    type: 'ListArgs', field: 'Query', key: 'query', optional: true,
    help: 'optional filter map',
    summary: 'records', verb: 'List records from',
    returns: 'the records under `items`', annotations: 'ReadOnlyHint: true',
  },
  load: {
    type: 'LoadArgs', field: 'Query', key: 'query', optional: false,
    help: 'match map naming the record',
    summary: 'one record', verb: 'Load one record from',
    returns: 'the record', annotations: 'ReadOnlyHint: true',
  },
  create: {
    type: 'CreateArgs', field: 'Data', key: 'data', optional: false,
    help: "the new record's fields",
    summary: 'a new record', verb: 'Create a record in',
    returns: 'the created record', annotations: 'DestructiveHint: hint(false)',
  },
  update: {
    type: 'UpdateArgs', field: 'Data', key: 'data', optional: false,
    help: "the record's id and the fields to change",
    summary: "change a record's fields", verb: 'Update a record in',
    returns: 'the updated record', annotations: 'DestructiveHint: hint(true)',
  },
  patch: {
    type: 'PatchArgs', field: 'Data', key: 'data', optional: false,
    help: "the record's id and only the fields to change",
    summary: "change some of a record's fields", verb: 'Patch a record in',
    returns: 'the patched record', annotations: 'DestructiveHint: hint(true)',
  },
  remove: {
    type: 'RemoveArgs', field: 'Query', key: 'query', optional: false,
    help: 'match map naming the record',
    summary: 'delete a record', verb: 'Remove a record from',
    returns: 'the removed record', annotations: 'DestructiveHint: hint(true)',
  },
}


// A tool's spec for the entities it serves: a list says which of them need a
// parent, and the first page only when the SDK pages; a load or remove shows
// the match its entities share, if they share one, and which need none. The
// query is required only where every entity needs it: the SDK names the
// parameter a call leaves out.
function specOf(tool: McpTool, paging: boolean): ToolSpec {
  const spec = { ...TOOL_SPEC[tool.op] }
  const names = entityNames(tool)
  if ('list' === tool.op) {
    const parented = tool.entities
      .filter((ent: any) => requiredItems(ent, 'list').some((it: any) => null == it.wire))
      .map((ent: any) => String(ent.name).toLowerCase())
    const rest = paging ? 'omit it for the first page' : 'omit it to list without a filter'
    spec.optional = parented.length < names.length
    spec.help = 0 === parented.length ? 'optional filter map; ' + rest :
      !spec.optional ? 'filter map naming the parent the records are listed under' :
        'filter map; ' + phrase(parented) + (1 < parented.length ? ' need' : ' needs') +
        ' one naming the parent, and for the others ' + rest
    spec.summary = paging ? 'first page of records' : 'records'
    spec.returns = paging ? 'the first page of records under `items`' : 'the records under `items`'
  }
  else if ('load' === tool.op || 'remove' === tool.op) {
    const matches = tool.entities.map((ent: any) => JSON.stringify(JSON.parse(matchOf(ent, tool.op))))
    const naming = [...new Set(matches.filter((match) => '{}' !== match))]
    const unnamed = names.filter((_name, i) => '{}' === matches[i])
    spec.optional = 0 < unnamed.length
    spec.help = 0 === naming.length ? 'optional match map; omit it, as the record needs no naming' :
      spec.help + (1 === naming.length ? ', such as ' + naming[0] : ' by its identifying fields') +
      (spec.optional ? '; ' + phrase(unnamed) + (1 < unnamed.length ? ' need none' : ' needs none') : '')
  }
  return spec
}


// The match a load or remove of the entity must send, as JSON.
function matchOf(ent: any, op: string): string {
  const idF = entityIdField(ent)
  return matchArg(JSON_LANG, ent, op, idF, idLiteral(ent, op, idF))
}


function entityNames(tool: McpTool): string[] {
  return tool.entities.map((ent: any) => String(ent.name).toLowerCase())
}


// The arguments an agent sends to the tool, for its first entity: a query only
// where the call must fill a parameter.
function toolExample(tool: McpTool): string {
  const ent: any = tool.entities[0]
  const name = String(ent.name).toLowerCase()
  const spec = TOOL_SPEC[tool.op]
  const arg = 'Data' === spec.field ? dataArg(JSON_LANG, ent, tool.op, entityIdField(ent)) :
    matchOf(ent, tool.op)
  return 'Query' === spec.field && '{}' === arg ? `{ "entity": "${name}" }` :
    `{ "entity": "${name}", "${spec.key}": ${arg} }`
}


function phrase(items: string[]): string {
  return items.length < 2 ? items.join('') :
    items.slice(0, -1).join(', ') + ' and ' + items[items.length - 1]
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


// The arguments that a slot needs beside its path, which no other tool tells an agent.
function slotNeeds(slotted: any[], way: 'read' | 'write'): string {
  return slotted.flatMap((item: any) => item.slots.filter((slot: any) => moves(slot, way)).map((slot: any) => {
    const inPath = each(item.ent.op[slot[way] ?? slot.link[way].op].points)
      .flatMap((pt: any) => (activeArgs(pt?.g).params || []).map((p: any) => p.n))
    const names = [...slotMatchItems(item.ent, slot, way), ...slotArgsItems(item.ent, slot, way)]
      .filter((it: any) => !it.optional && !inPath.includes(it.name)).map((it: any) => it.name)
    return 0 === names.length ? '' : '; ' + String(item.ent.name).toLowerCase() +
      ('' === slot.name ? '' : ' ' + slot.name) + ' also needs ' + phrase(names)
  })).join('')
}


// A Go struct tag value carries its quotes escaped.
function tagText(text: string): string {
  return text.replace(/\\/g, '\\\\').replace(/"/g, '\\"')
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
      `\t\t\tlog.Fatalf("${name} is not JSON: %v", err)\n` + '\t\t}\n') +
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


// The file tools this server can offer, the entities they reach, and why it
// has none where it has none: the SDK's binary feature, its fs plugin and a
// slot in the model must all be there. An upload is a write tool.
function fileTools(model: any, sdkName: string, slug: string, write: boolean) {
  const binary = targetFeatures(model, sdkName).binary
  const entities = each(getModelPath(model, `main.${KIT}.entity`) || {})
    .filter((ent: any) => null != ent && false !== ent.active)
  const { links, sessions } = fileMethods(model, model.main[KIT].target[sdkName])
  const slotted = entities.map((ent: any) => ({ ent, slots: entitySlots(ent, { links, sessions })
    .filter((slot: any) => moves(slot, 'read') || moves(slot, 'write')) }))
    .filter((item: any) => 0 < item.slots.length)
  const shipped = null != binary && false !== binary.active && 0 < slotted.length
  const fsOn = shipped && true === binary.plugin?.fs?.active
  const readers = slotted.filter((item: any) => item.slots.some((slot: any) => moves(slot, 'read')))
  const writers = slotted.filter((item: any) => item.slots.some((slot: any) => moves(slot, 'write')))
  const tools = !fsOn ? [] : [
    ...(0 < readers.length ? [
      { name: slug + '_save_file', kind: 'save', type: 'SaveFileArgs', entities: readers },
      { name: slug + '_save_file_into', kind: 'saveinto', type: 'SaveFileIntoArgs', entities: readers },
    ] : []),
    ...(write && 0 < writers.length ?
      [{ name: slug + '_put_file', kind: 'put', type: 'PutFileArgs', entities: writers }] : []),
  ]
  return { tools, slotted, needsFs: shipped && !fsOn, uploads: 0 < writers.length }
}


const FILE_TOOL_TEXT: Record<string, { verb: string, args: string, returns: string, hints: string, annotations: string }> = {
  save: {
    verb: 'Download a slot of a record into a file',
    args: '`entity`, `slot`, `query`, `path` (required), `overwrite`',
    returns: 'What was written: path under the root, size, type, etag, digest, name',
    hints: 'additive', annotations: 'DestructiveHint: hint(false)',
  },
  saveinto: {
    verb: "Download a slot of a record into a directory, under the server's file name made safe",
    args: '`entity`, `slot`, `query`, `dir` (required; `""` is the root), `name`, `overwrite`',
    returns: 'What was written: path under the root, size, type, etag, digest, name',
    hints: 'additive', annotations: 'DestructiveHint: hint(false)',
  },
  put: {
    verb: 'Upload a file as a slot of a record',
    args: '`entity`, `slot`, `query`, `path` (required), `if_match`',
    returns: 'What was sent: path under the root, size',
    hints: 'destructive', annotations: 'DestructiveHint: hint(true)',
  },
}


const Main = cmp(function Main(props: any) {
  const { target } = props
  const { model } = props.ctx$

  const sdk = consumedTarget(model, target, props.ctx$.stdrep.SDKREL)
  const sdkModule = goModule(model, sdk.name)
  const mcpModule = goModule(model, target.name)
  // What `go build` names the binary when no -o is given.
  const built = Path.posix.basename(mcpModule)

  const entityMap: any = getModelPath(model, `main.${KIT}.entity`)
  deriveEntityNames(entityMap)
  const entityCount = Object.keys(entityMap).length

  // The slug prefixes every tool name, so an MCP host with several SDK
  // servers installed sees unambiguous tool ids.
  const slugLower = model.name.toLowerCase()
  const tools = mcpTools(model, target.name)
  const write = true === target.tool?.write
  const paging = null != targetFeatures(model, sdk.name).paging
  const files = fileTools(model, sdk.name, slugLower, write)

  const FRAGMENT = Path.normalize(__dirname + '/../../../src/cmp/go-mcp/fragment')

  File({ name: '.gitignore' }, () => Content(`/dist/
/${model.name}-mcp
/${built}
/go.work
/go.work.sum
`))

  const bin = `${model.name}-mcp`
  const toolNames = phrase(tools.map((tool) => '`' + tool.name + '`'))
  const toolNoun = 1 === tools.length ? 'tool' : 'tools'
  const first = tools[0]

  const env = fact(model.main[KIT], 'env')
  const baseEnv = env.base
  const required = optionVariables(model, sdk.name, 0 < files.tools.length ? ['binary'] : [])
  const options = ownOptions(model, required)
  const needs = environment(model, options)
  const keyed = needs.some((need) => 'apikey' === need.kind)
  const servered = needs.some((need) => 'server' === need.kind)
  // What the server is set up with before its first call: the credential only
  // where the facts show it for the calls its tools can make.
  const quick = fact(model.main[KIT], 'quick').surface
  const setup = quick.key ? needs : needs.filter((need) => 'apikey' !== need.kind && 'secret' !== need.kind)
  const setupKeyed = quick.key && keyed
  const said = quick.text.env.text

  const toggle = `\`main: kit: target: '${target.name}': tool: write: true\``
  const writeOps = tools.map((tool) => tool.op).filter((op) => MCP_WRITE_OPS.includes(op))
  const writeNames = phrase(writeOps)
  // The write tools the toggle would add, which the model may have none of.
  const writable = mcpTools(model, target.name, true).map((tool) => tool.op)
    .filter((op) => MCP_WRITE_OPS.includes(op))
  const writableNames = phrase(writable)
  const writeText = 0 < writeOps.length ?
    `${writeNames.charAt(0).toUpperCase() + writeNames.slice(1)} ${1 < writeOps.length ? 'are' : 'is'} on, as the SDK's model sets
${toggle}. Each tool carries the MCP hints an agent host reads before calling
it, listed in the reference below.` : 0 === writable.length ? (write ?
      `The server only reads: the SDK's model sets ${toggle}, but no entity
has a create, update, patch or remove a plain call runs.` :
      'The server only reads: no entity has a create, update, patch or remove a plain call runs.') :
      `The server only reads. ${writableNames.charAt(0).toUpperCase() + writableNames.slice(1)} ${1 < writable.length ?
        'become tools' : 'becomes a tool'} too when the
SDK's own model sets ${toggle}; ${1 < writable.length ? 'they are' : 'it is'} off by default, as an agent calling
${1 < writable.length ? 'them' : 'it'} changes the API's data.`

  const toggleHowto = 0 === writable.length ? '' : `### ${write ? 'Turn the write tools off' : 'Turn on the write tools'}

In the SDK's own model (\`.sdk/model/sdk.aontu\`), then regenerate:

\`\`\`
main: kit: target: '${target.name}': tool: write: ${write ? 'false' : 'true'}
\`\`\`

`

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
go install ${mcpModule}@latest   # -> $(go env GOPATH)/bin/${built}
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

  const exports = [...needs.map((need) => [`export ${need.name}=${need.value}`, need.note]),
    [`export ${baseEnv}=https://api.example.com`,
      servered ? 'or: the whole API base URL' : 'optional: override the API base URL']]
  const width = Math.max(...exports.map(([line]) => line.length)) + 1
  const exportLines = exports.map(([line, note]) => line.padEnd(width) + ' # ' + note).join('\n')

  const exampleCalls = tools.map((tool) =>
    `// ${tool.name}: ${specOf(tool, paging).summary}\n${toolExample(tool)}`).join('\n\n')

  const howtoCalls = tools.map((tool) => {
    const spec = specOf(tool, paging)
    return `### Call the \`${tool.name}\` tool

Args: \`entity\` (required), \`${spec.key}\` (${spec.optional ? 'optional' : 'required'}: ${spec.help}).
Returns ${spec.returns} as JSON:

\`\`\`jsonc
${toolExample(tool)}
\`\`\`
`
  }).join('\n')

  const toolRows = tools.map((tool) => {
    const spec = specOf(tool, paging)
    const hints = 'ReadOnlyHint: true' === spec.annotations ? 'read-only' :
      'DestructiveHint: hint(false)' === spec.annotations ? 'additive' : 'destructive'
    return `| \`${tool.name}\` | \`entity\`, \`${spec.key}\` (${spec.optional ? 'optional' : 'required'} map) | ${spec.returns.charAt(0).toUpperCase() + spec.returns.slice(1)} as JSON | ${hints} |`
  }).join('\n')

  const entityRows = tools.map((tool) =>
    `| \`${tool.name}\` | ${entityNames(tool).join(', ')} |`).join('\n')

  // A server with no tool has nothing to call, list or look up.
  const callText = null == first ? '' : `Tool-call arguments (what an agent sends):

\`\`\`jsonc
${exampleCalls}
\`\`\`

`

  // The tutorial's steps, numbered by what the API needs set first.
  const tutorialEnv = 0 === setup.length ? '' : `2. **Set ${phrase([
    ...(setupKeyed ? ['your API key'] : []),
    ...(setup.some((need) => 'secret' === need.kind) ? ['secret'] : []),
    ...(servered ? ['the server variables'] : []),
    ...(0 < options.length ? ['the required option' + (1 < options.length ? 's' : '')] : []),
  ])}:**

   \`\`\`sh
${setup.map((need) => `   export ${need.name}=${need.value}`).join('\n')}
   \`\`\`

`
  const installStep = 0 === setup.length ? 2 : 3

  const restart = null == first ?
    `${installStep + 1}. **Restart Claude Code.** The server registers no tools for this SDK, so
   none appear.` :
    `${installStep + 1}. **Restart Claude Code.** The ${toolNames} ${toolNoun} now appear in new
   sessions. Ask the agent to *"${first.op} ${entityNames(first)[0]} using ${slugLower}"*
   and it calls \`${first.name}\` with \`${toolExample(first).replace(/ /g, '')}\`.`

  const toolRef = null == first ? `The server registers no tools for this SDK.

` : `### Tools

| Tool | Args | Returns | MCP hints |
|------|------|---------|-----------|
${toolRows}

A list tool returns an object, \`{ "items": [...] }\`, as MCP requires a tool's
\`structuredContent\` to be a JSON object; every other tool returns the record
itself. The same JSON is the result's text content.

On error, a tool returns an MCP error result (\`isError: true\`) whose text is the
failure message (e.g. unknown entity, or an API error).

### Entities

Each tool takes as its \`entity\` argument one of the entities that has its
operation, of the ${entityCount} the SDK has:

| Tool | Entities |
|------|----------|
${entityRows}

JSON schemas are emitted by the SDK from each tool's argument struct's
\`json\` / \`jsonschema\` tags — no schema is hand-written. Each tool's
\`entity\` is an \`enum\` of the entities in its row, so the server refuses
any other before it runs a call.

`

  const smoke = null == first ? '' : `
### Smoke test via HTTP (raw JSON-RPC)

\`\`\`sh
./${bin} -transport http -addr :18080 &

# initialize, grab the session id
curl -sN -X POST http://localhost:18080 \\
  -H 'Content-Type: application/json' \\
  -H 'Accept: application/json, text/event-stream' \\
  -D headers \\
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"smoke","version":"0"}}}'

SESSION=$(awk '/Mcp-Session-Id/ {print $2}' headers | tr -d '\\r')

curl -sN -X POST http://localhost:18080 \\
  -H 'Content-Type: application/json' \\
  -H 'Accept: application/json, text/event-stream' \\
  -H "Mcp-Session-Id: $SESSION" \\
  -d '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"${first.name}","arguments":${JSON.stringify(JSON.parse(toolExample(first)))}}}'
\`\`\`
`

  const fileHowto = 0 < files.tools.length ? `### Give the agent files

The file tools exist only when the server is started with a root directory,
and every path an agent names is confined to it:

\`\`\`sh
./${bin} -transport stdio -files-root ./agent-files
\`\`\`

Without \`-files-root\` the tool list is exactly as above, with nothing about
files. With it, ${phrase(files.tools.map((tool: any) => '\`' + tool.name + '\`'))} appear. A path is
relative to the root: an absolute path, \`..\` and a link that leads out of
the root are refused before any request, and the root is never listed. A file
is never replaced unless the call says \`overwrite\`, a name the server chose is
made safe and kept inside the directory named, and a transfer is complete or
leaves no file. A tool answers with what it moved (its path under the root,
size, type and, where the server gave them, etag, digest and name), never the
file's bytes.${files.uploads && !write ? `

The upload tool is a write tool: it appears only with ${toggle}.` : ''}

` : files.needsFs ? `### Give the agent files

The SDK's model has file slots, but its binary feature's \`fs\` plugin is off,
so this server has no file tools. Turn it on with
\`main: kit: feature: binary: plugin: fs: active: true\` and regenerate.

` : ''
  const fileRef = 0 === files.tools.length ? '' : `### File tools

Listed only when the server runs with \`-files-root\`:

| Tool | Args | Returns | MCP hints |
|------|------|---------|-----------|
${files.tools.map((tool: any) => {
    const text = FILE_TOOL_TEXT[tool.kind]
    return '| \`' + tool.name + '\` | ' + text.args + ' | ' + text.returns + ' | ' + text.hints + ' |'
  }).join('\n')}

The slots each entity has, by the \`slot\` argument (empty for the entity's own):

| Entity | Slots |
|--------|-------|
${files.slotted.map((item: any) => '| \`' + String(item.ent.name).toLowerCase() + '\` | ' +
    item.slots.map((slot: any) => '' === slot.name ? 'its own' : '\`' + slot.name + '\`').join(', ') + ' |').join('\n')}

`

  File({ name: 'README.md' }, () => Content(`# ${model.name}-mcp

[MCP](https://modelcontextprotocol.io) server exposing the ${model.Name} SDK as
${0 === tools.length ? 'no agent tools, as no entity has an operation a plain call runs,' :
  tools.length + ' agent ' + toolNoun + ', ' + toolNames + ','} built on the
[official Go MCP SDK](https://github.com/modelcontextprotocol/go-sdk) and
${goSdk}. Runs over **stdio** (default, for spawnable installs)
or **streamable HTTP** (one shared server for several agents).

${writeText}

## Examples

\`\`\`sh
# 1. Build a native binary (-> dist/<os>-<arch>/${bin})
make build

${0 === setup.length ? '' : `# 2. ${setupKeyed ? 'Provide credentials' : 'Configure it'} via the environment
${setup.map((need) => `export ${need.name}=${need.value}`).join('\n')}

`}# ${installStep}a. Install into Claude Code over stdio (most common)
claude mcp add --scope user ${slugLower} \\
  -- /absolute/path/to/${bin} -transport stdio

# ${installStep}b. …or run a shared HTTP server instead
./${bin} -transport http -addr :8080
\`\`\`

${'' === said ? '' : said + '\n\n'}${callText}> The rest of this guide follows the [Diátaxis](https://diataxis.fr) framework:
> a hands-on **Tutorial**, task-focused **How-to guides**, a factual
> **Reference**, and background **Explanation**.

## Tutorial: install and call a tool

1. **Build** the server from ${here}:

   \`\`\`sh
   make build          # -> dist/<os>-<arch>/${bin}
   \`\`\`

${tutorialEnv}${installStep}. **Install it into Claude Code** (stdio transport):

   \`\`\`sh
   claude mcp add --scope user ${slugLower} \\
     -- "$PWD"/dist/*/${bin} -transport stdio
   \`\`\`

${restart}

## How-to guides

### ${keyed ? 'Authenticate and choose' : 'Choose'} an environment

Configuration is read from the environment — nothing is written to disk:

\`\`\`sh
${exportLines}
\`\`\`

Set ${1 < exports.length ? 'these' : 'it'} in the shell that launches the server (or in the \`claude mcp add\`
environment) so every tool call ${keyed ? 'is authenticated' : 'reaches the API'}.

### Run as a shared HTTP server

\`\`\`sh
./${bin} -transport http -addr :8080
\`\`\`

Streamable HTTP lets several agents share one running process; stdio (the
default) spawns a fresh process per client.

${howtoCalls}
${fileHowto}${toggleHowto}### Cross-compile release binaries

\`\`\`sh
make build       # native binary for this machine
make build-all   # linux/darwin/windows x amd64/arm64, under dist/<os>-<arch>/
\`\`\`

${installHowto}## Reference

${toolRef}${fileRef}### Transports & flags

| Flag | Default | Purpose |
|------|---------|---------|
| \`-transport\` | \`stdio\` | \`stdio\` (spawnable) or \`http\` (streamable HTTP). |
| \`-addr\` | \`:8080\` | Listen address for the \`http\` transport. |${0 === files.tools.length ? '' : `
| \`-files-root\` | none | The directory the file tools are confined to; without it there are none. |`}

### Environment variables

| Variable | Purpose |
|----------|---------|
${needs.map((need) => `| \`${need.name}\` | ${need.row} |\n`).join('')}| \`${baseEnv}\` | ${servered ?
    'The whole API base URL, in place of the server variables.' :
    'Optional override of the API base URL.'} |
${refusedText(requiredNames(model, required), 'the server logs the SDK\'s error, then', 'and exits')}${
  fact(model.main[KIT], 'auth').refuses ? '' :
    unsetText(credentialNames(model), 'a tool call', 'the tool\'s error text ends with', 'on a line of its own', '.')}${smoke}
## Explanation

### How tools map to the SDK

\`main.go\` builds the SDK client (configured from the environment) and registers
one tool per operation the SDK's entities have. Each dispatches on the
\`entity\` argument to the matching entity in ${goSdk},
calls its operation, unwraps the \`Entity\` wrappers to plain data, and returns
it as pretty-printed JSON, a list under \`items\`.

${resolveText}### Why two transports

**stdio** is the standard for agent hosts that spawn a server per client
(Claude Code's \`claude mcp add\`). **streamable HTTP** keeps one process running
that many agents can share — handy for a long-lived deployment.

### Schema generation

The input schema is derived from each tool's argument struct's \`json\` /
\`jsonschema\` tags at registration time, so the advertised tool schema can
never drift from the code that consumes it. The \`entity\` enum comes from the
same list the tool is registered for.

## Generated by

sdkgen \`${target.name}\` target. See the target source under \`.sdk/src/cmp/${target.name}/\` in
${source}, or upstream at
\`github.com/voxgig/sdkgen/project/.sdk/src/cmp/${fact(target, 'origin')}/\`.
`))

  File({ name: 'go.mod' }, () => Content(`module ${mcpModule}

go ${goVersion(model, target.name, '1.25.0')}

require ${sdkModule} v${packageVersion(model, sdk.name)}
require github.com/modelcontextprotocol/go-sdk ${MCP_GO_SDK_VERSION}

require github.com/google/jsonschema-go v0.4.3

require (
	github.com/segmentio/asm v1.1.3 // indirect
	github.com/segmentio/encoding v0.5.4 // indirect
	github.com/yosida95/uritemplate/v3 v3.0.2 // indirect
	golang.org/x/oauth2 v0.35.0 // indirect
	golang.org/x/sys v0.41.0 // indirect
)
`))

  File({ name: 'go.sum' }, () => Content(MCP_GO_SDK_GOSUM))

  File({ name: 'Makefile' }, () => Content(`# ${model.name}-mcp build. GENERATED by @voxgig/sdkgen ${target.name} target.
BINARY := ${model.name}-mcp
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

# Native build for the current machine -> dist/<os>-<arch>/${model.name}-mcp.
build: go.work
\tgo build -o $(DIST)/$(GOOS)-$(GOARCH)/$(BINARY)$(EXT) .

# Cross-compiled release binaries: three desktop OSes x amd64/arm64, each named
# ${model.name}-mcp (+ .exe on windows) inside its own dist/<os>-<arch>/ folder.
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
          '/[ \\t]*\\/\\/ #Options\\n/': () => Content(readOptions(model, options)),
          '/[ \\t]*\\/\\/ #ImportJson\\n/': () => Content(options.some((one) => !one.text) ?
            '\t"encoding/json"\n' : ''),
          '/[ \\t]*\\/\\/ #FilesFlag\\n/': () => Content(0 === files.tools.length ? '' :
            '\tfilesRoot := flag.String("files-root", "", "directory the file tools are confined to; without it there are none")\n'),
          '/[ \\t]*\\/\\/ #FilesTools\\n/': () => Content(0 === files.tools.length ? '' :
            '\tif err := registerFileTools(server, opts, *filesRoot); err != nil {\n\t\tlog.Fatal(err)\n\t}\n'),
        },
      },
      () => {
        Slot({ name: 'serverName' }, () => Content(slugLower))
        // The version the deploy tags this port with.
        Slot({ name: 'serverVersion' }, () => Content(packageVersion(model, target.name)))
      },
    )
  })

  const lower = (ent: any) => String(ent.name).toLowerCase()
  const slotHelp = files.slotted.map((item: any) => lower(item.ent) + ': ' +
    item.slots.map((slot: any) => '' === slot.name ? 'empty, its own' : slot.name).join(', ')).join('; ')
  if (0 < files.tools.length) File({ name: 'files.go' }, () => {
    Fragment(
      {
        from: Path.join(FRAGMENT, 'files.fragment.go'),
        replace: {
          ...props.ctx$.stdrep,
          GOMODULE: sdkModule,
          '/[ \\t]*\\/\\/ #BinaryOn\\n/': () => Content(binaryOn(model, options, '\t\t\t')),
        },
      },
      () => {
        Slot({ name: 'fileSlots' }, () => Content(files.slotted.map((item: any) =>
          `\t${JSON.stringify(lower(item.ent))}: {\n` + item.slots.map((slot: any) =>
            `\t\t${JSON.stringify(slot.name)}: ${slotEntry(item.ent, slot)},\n`)
            .join('') + '\t},').join('\n')))
        const arg = (field: string, json: string, help: string, type = 'string') =>
          [field, type, `\`json:"${json}" jsonschema:"${tagText(help)}"\``]
        const struct = (rows: string[][]) => {
          const width = Math.max(...rows.map((row) => row[0].length))
          return rows.map(([field, type, tag]) => `\t${field.padEnd(width)} ${type.padEnd(14)} ${tag}`).join('\n')
        }
        const common = (ents: any[], way: 'read' | 'write') => [
          arg('Entity', 'entity', 'one of: ' + ents.map(lower).join(' | ')),
          arg('Slot', 'slot,omitempty', 'the slot, by entity (empty for the entity\'s own): ' + slotHelp),
          arg('Query', 'query', 'match map naming the record' + slotNeeds(files.slotted, way), 'map[string]any'),
        ]
        const readers = files.slotted.filter((item: any) => item.slots.some((slot: any) => moves(slot, 'read')))
          .map((item: any) => item.ent)
        const writers = files.slotted.filter((item: any) => item.slots.some((slot: any) => moves(slot, 'write')))
          .map((item: any) => item.ent)
        Slot({ name: 'fileArgs' }, () => Content(`// SaveFileArgs is what an agent sends to save a slot into a file.
type SaveFileArgs struct {
${struct([...common(readers, 'read'),
    arg('Path', 'path', 'the file to write, relative to the file root'),
    arg('Overwrite', 'overwrite,omitempty', 'true replaces an existing file', 'bool')])}
}

// SaveFileIntoArgs is what an agent sends to save a slot into a directory.
type SaveFileIntoArgs struct {
${struct([...common(readers, 'read'),
    arg('Dir', 'dir', 'the directory to save into, relative to the file root; empty for the root'),
    arg('Name', 'name,omitempty', 'the file name to use when the server gives none'),
    arg('Overwrite', 'overwrite,omitempty', 'true replaces an existing file', 'bool')])}
}

// PutFileArgs is what an agent sends to upload a file as a slot.
type PutFileArgs struct {
${struct([...common(0 < writers.length ? writers : readers, 'write'),
    arg('Path', 'path', 'the file to send, relative to the file root'),
    arg('IfMatch', 'if_match,omitempty', 'send only if the slot still has this etag')])}
}`))
        Slot({ name: 'fileRegistrations' }, () => Content(files.tools.map((tool: any) => {
          const text = FILE_TOOL_TEXT[tool.kind]
          const run = ({ save: 'saveFile', saveinto: 'saveFileInto', put: 'putFile' } as any)[tool.kind]
          return `	mcp.AddTool(server, &mcp.Tool{
		Name:        ${JSON.stringify(tool.name)},
		Description: ${JSON.stringify(text.verb + ' of ' + model.Name + '. ')} + sandboxText + ${JSON.stringify(' Returns a description of the file as JSON, never its bytes.')},
		Annotations: &mcp.ToolAnnotations{${text.annotations}},
		InputSchema: entitySchema[${tool.type}](${tool.entities.map((item: any) => JSON.stringify(lower(item.ent))).join(', ')}),
	}, func(ctx context.Context, req *mcp.CallToolRequest, args ${tool.type}) (*mcp.CallToolResult, any, error) {
		return ${run}(ctx, files, root, args)
	})`
        }).join('\n')))
        Slot({ name: 'fileHandles' }, () => Content(files.slotted.map((item: any) => {
          const own = item.slots.every((slot: any) => '' === slot.name)
          const named = item.slots.some((slot: any) => '' === slot.name) ? '...string' : 'string'
          return `\tcase ${JSON.stringify(lower(item.ent))}:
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

  File({ name: 'tools.go' }, () => {
    Fragment(
      {
        from: Path.join(FRAGMENT, 'tools.fragment.go'),
        replace: {
          ...props.ctx$.stdrep,
          GOMODULE: sdkModule,
          '/[ \\t]*\\/\\/ #CredentialVars\\n/': () => Content(namesVar('credentialVars', credentialNames(model))),
          '/[ \\t]*\\/\\/ #RequiredVars\\n/': () => Content(
            namesVar('requiredVars', requiredNames(model, required))),
        },
      },
      () => {
        Slot({ name: 'toolArgs' }, () => Content(tools.map((tool) => {
          const spec = specOf(tool, paging)
          const json = spec.key + (spec.optional ? ',omitempty' : '')
          return `// ${spec.type} is what an agent sends to ${tool.name}.
type ${spec.type} struct {
	Entity string         \`json:"entity" jsonschema:"${tagText('one of: ' + entityNames(tool).join(' | '))}"\`
	${spec.field.padEnd(6)} map[string]any \`json:"${json}" jsonschema:"${tagText(spec.help)}"\`
}`
        }).join('\n\n')))
        Slot({ name: 'toolRegistrations' }, () => Content(tools.map((tool) => {
          const spec = specOf(tool, paging)
          return `	mcp.AddTool(server, &mcp.Tool{
		Name:        ${JSON.stringify(tool.name)},
		Description: ${JSON.stringify(spec.verb + ' ' + model.Name + '. Args: entity, ' + spec.key + ' (' + spec.help + '). Returns ' + spec.returns + ' as JSON.')},
		Annotations: &mcp.ToolAnnotations{${spec.annotations}},
		InputSchema: entitySchema[${spec.type}](${entityNames(tool).map((name) => JSON.stringify(name)).join(', ')}),
	}, func(ctx context.Context, req *mcp.CallToolRequest, args ${spec.type}) (*mcp.CallToolResult, any, error) {
		return runOp(ctx, client, ${JSON.stringify(tool.op)}, args.Entity, args.${spec.field})
	})`
        }).join('\n')))
        Slot({ name: 'entityCases' }, () => {
          const cases: string[] = []
          each(entityMap, (entity: ModelEntity) => {
            cases.push(`\tcase "${entity.name.toLowerCase()}":
\t\treturn client.${goAccessor((entity as any).Name)}(nil), nil`)
          })
          Content(cases.join('\n'))
        })
      },
    )
  })
})


export {
  Main
}
