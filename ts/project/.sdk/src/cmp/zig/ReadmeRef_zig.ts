
import { cmp, each, Content, codecTier, canonKey, canonScalarKey, File, isAuthActive, entityIdField, entityOps, bodyNote, fieldsComment, matchExampleItems, requestExampleItems, entityClassName, entityCollection, featureDocs, fact, optionDocs, requiredItems, optionPath, serverVariableOption, activationNote } from '@voxgig/sdkgen'
import {
  ReadmeRefActions, ReadmeRefEvents, ReadmeRefFeatures, ReadmeRefFieldUse, ReadmeRefFiles,
  ReadmeRefGraphql, ReadmeRefOptions, ReadmeRefServers,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { zigVarName, zigListMatch, zigOptions, quickOptions } from './utility_zig'
import { zigAccessor } from './Language_zig'
import { fileLang } from './fileexample_zig'


// Canonical type sentinel -> a zig type name for the field/param tables.
function zigType(type: any): string {
  const k = canonKey(type)
  if ('STRING' === k) return '[]const u8'
  if ('INTEGER' === k) return 'i64'
  if ('NUMBER' === k) return 'f64'
  if ('BOOLEAN' === k) return 'bool'
  if ('ARRAY' === k) return 'Value (array)'
  if ('OBJECT' === k) return 'Value (object)'
  return 'Value'
}


// A type-correct zig expression constructing a voxgig struct Value.
function zigLit(type: any, placeholder: string = 'example'): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'h.vnull()'
  if ('INTEGER' === k || 'NUMBER' === k) return 'h.vnum(1)'
  if ('BOOLEAN' === k) return 'h.vbool(true)'
  if ('ARRAY' === k) return 'h.olist()'
  if ('OBJECT' === k) return 'h.omap()'
  return `h.vstr(${JSON.stringify(placeholder)})`
}



const LIST_ALL = ' The match is optional — pass `h.vnull()` to list all records.'

const ReadmeRef = cmp(function ReadmeRef(props: any) {
  const { target } = props
  const { model } = props.ctx$

  const entity = getModelPath(model, `main.${KIT}.entity`)
  const publishedEntities = each(entity).filter((e: any) => e.active !== false)

  const OP_SIGNATURES: Record<string, { sig: string, desc: string }> = {
    load: {
      sig: 'load(reqmatch: Value, ctrl: Value) EntResult',
      desc: 'Load a single entity matching the given criteria. `.ok` carries the entity, whose record `asEntity().data(null)` reads, and `.err` the branded error.',
    },
    list: {
      sig: 'list(reqmatch: Value, ctrl: Value) EntListResult',
      desc: 'List entities matching the given criteria.' + LIST_ALL + ' `.ok` is a slice of entities, one per record.',
    },
    create: {
      sig: 'create(reqdata: Value, ctrl: Value) EntResult',
      desc: 'Create a new entity with the given data. `.ok` carries the created entity.',
    },
    update: {
      sig: 'update(reqdata: Value, ctrl: Value) EntResult',
      desc: 'Update an existing entity. The data must include the entity id. `.ok` carries the updated entity.',
    },
    patch: {
      sig: 'patch(reqdata: Value, ctrl: Value) EntResult',
      desc: 'Change part of an existing entity: only the fields given are sent. The data must include the entity id. `.ok` carries the patched entity.',
    },
    remove: {
      sig: 'remove(reqmatch: Value, ctrl: Value) EntResult',
      desc: 'Remove the entity matching the given criteria. `.ok` carries the entity, marked as deleted, and `.err` the branded error.',
    },
  }


  File({ name: 'REFERENCE.md' }, () => {

    Content(`# ${model.Name} ${target.title} SDK Reference

Complete API reference for the ${model.Name} ${target.title} SDK.


## ${model.Name}SDK

### Constructor

`)

    const optionKeys = 0 === optionDocs(model, ['extend', 'utility'], target).length ? '' :
      'The keys `options` takes are listed under [Client options](#client-options).\n'

    const required = fact(model.main[KIT], 'server').filter((v: any) => v.required)
      .map((v: any) => '`' + v.name + '`')
    const server = optionPath(model, serverVariableOption(model))
    const refusal = 0 === required.length || null == server ? '' : `
Construction refuses \`options\` without a \`${server}\` value for ${required.join(' or ')}:
\`new\` returns \`.err\`, a \`*${model.const.Name}Error\` whose \`code\` is
\`server_var_required\` and whose message names the variable.
`

    Content(`\`\`\`zig
const std = @import("std");
const sdk = @import("sdk");
const h = sdk.h;

const client = switch (sdk.${model.const.Name}SDK.new(options)) {
    .ok => |c| c,
    .err => |e| std.debug.panic("{s}", .{e.msg}),
};
\`\`\`

Create a new SDK client instance. \`options\` is a \`Value\` map
(\`h.vnull()\` for none).
${refusal}
${optionKeys}`)

    ReadmeRefServers({ target })


    Content(`
### Static Functions

`)

    Content(`#### \`test_sdk(testopts: Value, sdkopts: Value) *${model.const.Name}SDK\`

Create a test client with mock features active. Both arguments may be
\`h.vnull()\`.

\`\`\`zig
const client = sdk.test_sdk(h.vnull(), h.vnull());
\`\`\`

`)


    Content(`
### Instance Methods

`)


    // Entity factory methods
    publishedEntities.map((ent: any) => {
      Content(`#### \`${zigAccessor(ent.name)}(entopts: Value) *${entityClassName(ent, entityCollection(model))}\`

Create a new \`${entityClassName(ent, entityCollection(model))}\` instance. Pass \`h.vnull()\` for none.
Its \`active\` member is an entity option; any other member starts the
entity's match, such as a parent path parameter.

`)
    })


    Content(`#### \`options() Value\`

Return a deep copy of the current SDK options.

#### \`get_utility() *Utility\`

Return a copy of the SDK utility object.

#### \`direct(fetchargs: Value) Value\`

Make a direct HTTP request to any API endpoint. Returns a result \`Value\`
map with \`ok\`, \`status\`, \`headers\`, \`data\`, and \`text\` (or \`err\` on failure).
This escape hatch returns a map even on a non-2xx response — branch on
\`h.get_bool(result, "ok")\`.

**Parameters (\`fetchargs\` map keys):**

| Key | Value type | Description |
| --- | --- | --- |
| \`path\` | \`string\` | URL path with optional \`{param}\` placeholders. It can hold a query. |
| \`method\` | \`string\` | HTTP method (default: \`"GET"\`). |
| \`params\` | \`map\` | Path parameter values. |
| \`query\` | \`map\` | Query string parameters, added after a query in the path. |
| \`headers\` | \`map\` | Request headers (merged with defaults). |
| \`body\` | \`any\` | Request body (maps are JSON-serialized). |

#### \`prepare(fetchargs: Value) E!Value\`

Prepare a fetch definition without sending. Returns the fetchdef (use
\`catch\`/\`try\` to handle the error union).

`)


    ReadmeRefGraphql({ target })

    ReadmeRefEvents({ target, data: '`data(null)`', direct: '`direct()`' })


    // Entity reference sections
    publishedEntities.map((ent: any) => {
      const opnames = entityOps(ent)
      const fields = Object.values(ent.fields || {})
      const idF = entityIdField(ent)
      const eVar = zigVarName(ent.name)
      const method = zigAccessor(ent.name)

      Content(`
---

## ${entityClassName(ent, entityCollection(model))}

`)

      if (fact(ent, 'desc').inline) {
        Content(`${fact(ent, 'desc').inline}

`)
      }

      Content(`\`\`\`zig
const ${eVar} = client.${method}(h.vnull());
\`\`\`

`)


      // Field schema
      if (fields.length > 0) {
        Content(`### Fields

| Field | Type | Required | Description |
| --- | --- | --- | --- |
`)
        each(fields, (field: any) => {
          const req = field.r ? 'Yes' : 'No'
          const desc = fact(model.main[KIT], 'field')[ent.name]?.[field.n]?.desc.cell ?? ''
          Content(`| \`${field.n}\` | \`${zigType(field.t)}\` | ${req} | ${desc} |
`)
        })

        Content(`
`)

        ReadmeRefFieldUse({ entity: ent })
      }


      const bodyWords = () => ({
        tier: codecTier(target),
        values: 'a string value holding the bytes',
        source: 'a source made by `sdk.BinarySource.bytes(data, name, type)`, beside the ' +
          'data in `OpWith.sources` to the operation\'s `_with` form',
        feature: featureDocs(model, target).some((f: any) => 'binary' === f.name),
      })

      ReadmeRefActions({
        target,
        entity: ent,
        words: bodyWords,
        handle: fileLang(model, ent, target).handle,
        call: (op: string, args: any[]) => {
          const print = 'std.debug.print("{s}\\n", .{h.stringify(result.asEntity().data(null))})'
          return `switch (client.${method}(h.vnull()).${op}(h.jo(&.{
${args.map((it) => `    .{ ${JSON.stringify(it.name)}, ${zigLit(it.type, it.text)} },\n`).join('')}}), h.vnull())) {
${'list' === op ? `    .ok => |results| {
        for (results) |result| {
            ${print};
        }
    },` : `    .ok => |result| ${print},`}
    .err => |e| std.debug.print("${op} failed: {s}\\n", .{e.msg}),
}`
        },
      })


      // Operation details
      if (opnames.length > 0) {
        Content(`### Operations

`)

        opnames.map((opname: string) => {
          const info = OP_SIGNATURES[opname]
          if (!info) return
          const needs = requiredItems(ent, opname).map((it: any) => it.name)
          const desc = info.desc.replace(' The data must include the entity id.',
            null != idF && needs.includes(idF) ? ' The data must include the entity `' + idF + '`.' : '')
            .replace(LIST_ALL, 0 === needs.length ? LIST_ALL : ' The match must include ' + needs.map((n: string) => '`' + n + '`').join(', ') + '.')

          Content(`#### \`${info.sig}\`

${desc}

`)

          if ('load' === opname || 'remove' === opname) {
            const matchItems = matchExampleItems(ent, opname, idF)
              .sort((a: any, b: any) =>
                (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
            const arg = 0 < matchItems.length
              ? `h.jo(&.{${matchItems.map((it: any) =>
                `.{ ${JSON.stringify(it.name)}, ${zigLit(it.type,
                  it.name === idF ? ent.name + '_id' : it.name)} }`).join(', ')}})`
              : 'h.vnull()'
            Content(`\`\`\`zig
switch (client.${method}(h.vnull()).${opname}(${arg}, h.vnull())) {
    .ok => |result| std.debug.print("{s}\\n", .{h.stringify(result.asEntity().data(null))}),
    .err => |e| std.debug.print("${opname} failed: {s}\\n", .{e.msg}),
}
\`\`\`

`)
          }
          else if ('list' === opname) {
            Content(`\`\`\`zig
switch (client.${method}(h.vnull()).list(${zigListMatch(ent)}, h.vnull())) {
    .ok => |results| {
        for (results) |result| {
            std.debug.print("{s}\\n", .{h.stringify(result.asEntity().data(null))});
        }
    },
    .err => |e| std.debug.print("list failed: {s}\\n", .{e.msg}),
}
\`\`\`

`)
          }
          else if ('create' === opname) {
            const createItems = requestExampleItems(ent, 'create')
              .filter((it: any) => !it.optional)
            Content(`\`\`\`zig
switch (client.${method}(h.vnull()).create(h.jo(&.{
`)
            createItems.map((it: any) => {
              Content(`    .{ ${JSON.stringify(it.name)}, ${zigLit(it.type, 'example_' + it.name)} }, // ${zigType(it.type)}
`)
            })
            Content(`}), h.vnull())) {
    .ok => |result| std.debug.print("{s}\\n", .{h.stringify(result.asEntity().data(null))}),
    .err => |e| std.debug.print("create failed: {s}\\n", .{e.msg}),
}
\`\`\`

`)
          }
          else if ('update' === opname || 'patch' === opname) {
            const updateItems = requestExampleItems(ent, opname)
              .filter((it: any) => !it.optional || it.name === idF)
              .sort((a: any, b: any) =>
                (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
            const updateLines = updateItems.map((it: any) =>
              `    .{ ${JSON.stringify(it.name)}, ${zigLit(it.type,
                it.name === idF ? ent.name + '_id' : it.name)} },\n`).join('') +
              fieldsComment(ent.op[opname], opname, '    // ')

            Content(`\`\`\`zig
switch (client.${method}(h.vnull()).${opname}(h.jo(&.{
${updateLines}}), h.vnull())) {
    .ok => |result| std.debug.print("{s}\\n", .{h.stringify(result.asEntity().data(null))}),
    .err => |e| std.debug.print("${opname} failed: {s}\\n", .{e.msg}),
}
\`\`\`

`)
          }

          if ('create' === opname || 'update' === opname || 'patch' === opname) {
            const note = bodyNote(ent.op[opname], bodyWords())
            if ('' !== note) Content(note)
          }
        })
      }


      ReadmeRefFiles({ target, entity: ent, lang: fileLang(model, ent, target) })


      // Common methods
      Content(`### Common Methods

#### \`data(args: ?Value) Value\`

Get the entity data. Pass a map to set it.

#### \`matchv(args: ?Value) Value\`

Get the entity match criteria. Pass a map to set it.

#### \`stream(action: []const u8, args: Value, callopts: Value) StreamResult\`

Run an operation through the pipeline and materialise its result items.
\`StreamResult\` is \`.ok\` with the items, or \`.err\` with the error that
failed the operation, as an operation call reports it. Under \`throw: false\`
in \`callopts.ctrl\`, a failed stream is \`.ok\` with whatever data the
failure left.

#### \`get_name() []const u8\`

Return the entity name.

`)
    })


    // A closed value union holds no feature instance or function, so `extend`
    // and `utility` change nothing here.
    ReadmeRefOptions({ target, omit: ['extend', 'utility'] })


    // Features section
    const activeFeatures = featureDocs(model, target)
    if (activeFeatures.length > 0) {
      Content(`
---

## Features

| Feature | Version | Description |
| --- | --- | --- |
`)

      activeFeatures.map((f: any) => {
        Content(`| \`${f.name}\` | ${f.version} | ${f.titleCell} |
`)
      })

      const off = activeFeatures.filter((f: any) => !f.on)
      if (0 < off.length) {
        const auth = fact(model.main[KIT], 'auth')
        const options = quickOptions(model, target, auth.refuses, auth.refuses && auth.secret,
          off.map((f: any): [string, any] => [`feature.${f.name}.active`, 'h.vbool(true)']),
          off.map((f: any) => f.name))
        Content(`

${activationNote(off)}

\`\`\`zig
const client = switch (sdk.${model.const.Name}SDK.new(${zigOptions(options, '', true, 2)})) {
    .ok => |c| c,
    .err => |e| std.debug.panic("{s}", .{e.msg}),
};
\`\`\`

`)
      }
      ReadmeRefFeatures({ target })
    }

  })
})


export {
  ReadmeRef
}
