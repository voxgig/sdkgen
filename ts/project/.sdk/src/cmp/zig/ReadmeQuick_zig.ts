
import { cmp, Content, envName, canonKey, canonScalarKey, opRequestShape, entityIdField, entityOps, matchExampleItems, requiredItems, requestExampleItems, sendsId, fact, seriesList, entityListVar, hasParamAncestors } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { zigVarName, zigListMatch } from './utility_zig'

import { LANG } from './Language_zig'


const ReadmeQuick = cmp(function ReadmeQuick(props: any) {
  const { target, ctx$: { model } } = props
  let step = 0

  const entity = getModelPath(model, `main.${KIT}.entity`)

  const exampleEntity = Object.values(entity).find((e: any) => e.active !== false) as any

  // Find a nested entity if available: one with a parent chain
  // (relations.ancestors), an active load op, and a required non-id load
  // param to demonstrate (the parent key, e.g. page_id).
  const nestedEntity = Object.values(entity).find((e: any) =>
    e.active !== false &&
    hasParamAncestors(e) &&
    entityOps(e).includes('load') &&
    opRequestShape(e, 'load').items.some((it: any) =>
      !it.optional && it.name !== entityIdField(e))
  ) as any

  const showKey = fact(model.main[KIT], 'quick').readme.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  // The constructor refuses a templated URL it has no value for, so the quick
  // start passes each variable the URL uses with no default.
  const svars = fact(model.main[KIT], 'server').filter((v: any) => v.required)
  const ctorFields = [
    ...(showKey ? [`.{ "apikey", h.vstr(init.environ_map.get("${envName(model)}_APIKEY") orelse "") },`] : []),
    ...(showSecret ? [`.{ "secret", h.vstr(init.environ_map.get("${envName(model)}_SECRET") orelse "") },`] : []),
    ...(0 === svars.length ? [] : [`.{ "server", h.jo(&.{ ` +
      svars.map((v: any) => `.{ "${v.name}", h.vstr("<${v.name}>") }`).join(', ') + ` }) },`]),
  ]
  const ctor = 0 === ctorFields.length
    ? `sdk.${model.const.Name}SDK.new(h.vnull())`
    : `sdk.${model.const.Name}SDK.new(h.jo(&.{${ctorFields.map((f: string) => '\n    ' + f).join('')}\n}))`

  // A type-correct zig expression constructing a voxgig struct Value.
  const zigLit = (type: any, placeholder: string = 'example'): string => {
    const k = canonScalarKey(type)
    if ('NULL' === k) return 'h.vnull()'
    if ('INTEGER' === k || 'NUMBER' === k) return 'h.vnum(1)'
    if ('BOOLEAN' === k) return 'h.vbool(true)'
    if ('ARRAY' === k) return 'h.olist()'
    if ('OBJECT' === k) return 'h.omap()'
    return `h.vstr(${JSON.stringify(placeholder)})`
  }

  Content(`### ${++step}. Create a client

\`\`\`zig
const std = @import("std");
const sdk = @import("sdk");
const h = sdk.h;

${showKey ? '// init is the std.process.Init that main receives.\n' : ''}const client = switch (${ctor}) {
    .ok => |c| c,
    .err => |e| std.debug.panic("{s}", .{e.msg}),
};
\`\`\`

`)

  if (exampleEntity) {
    const eName = nom(exampleEntity, 'Name')
    const article = /^[aeiou]/i.test(eName) ? 'an' : 'a'
    const eVar = zigVarName(exampleEntity.name)
    const method = zigVarName(exampleEntity.name)
    const opnames = entityOps(exampleEntity)
    const idF = entityIdField(exampleEntity)

    if (opnames.includes('list')) {
      Content(`### ${++step}. List ${eName.toLowerCase()} records

\`list()\`'s \`.ok\` is a slice of entities, one per record — \`switch\` on
it. \`asEntity().data(null)\` reads an entity's record.

\`\`\`zig
switch (client.${method}(h.vnull()).list(${zigListMatch(exampleEntity)}, h.vnull())) {
    .ok => |${entityListVar(eVar, LANG)}| {
        for (${entityListVar(eVar, LANG)}) |${eVar}| {
            std.debug.print("{s}\\n", .{h.stringify(${eVar}.asEntity().data(null))});
        }
    },
    .err => |e| std.debug.print("list failed: {s}\\n", .{e.msg}),
}
\`\`\`

`)
    }

    if (nestedEntity) {
      const neName = nom(nestedEntity, 'Name')
      const neArticle = /^[aeiou]/i.test(neName) ? 'an' : 'a'
      const neVar = zigVarName(nestedEntity.name)
      const neMethod = zigVarName(nestedEntity.name)

      const neIdF = entityIdField(nestedEntity)
      const neRequired = requiredItems(nestedEntity, 'load')
        .sort((a: any, b: any) =>
          (a.name === neIdF ? 1 : 0) - (b.name === neIdF ? 1 : 0))
      const parentItem = neRequired.find((it: any) => it.name !== neIdF) as any
      const parentParam = parentItem && parentItem.name
      const parentName = parentParam ? parentParam.replace(/_id$/, '') : 'its parent'
      const neMatch = neRequired.map((it: any) =>
        `.{ ${JSON.stringify(it.name)}, ${zigLit(it.type,
          it.name === neIdF ? 'example_id' : 'example_' + it.name)} }`)

      Content(`### ${++step}. Load ${neArticle} ${neName.toLowerCase()}

${neName} is nested under ${parentName}, so provide the \`${parentParam}\`.
\`load()\`'s \`.ok\` carries the entity; \`asEntity().data(null)\` reads its
record.

\`\`\`zig
switch (client.${neMethod}(h.vnull()).load(h.jo(&.{${neMatch.join(', ')}}), h.vnull())) {
    .ok => |${neVar}| std.debug.print("{s}\\n", .{h.stringify(${neVar}.asEntity().data(null))}),
    .err => |e| std.debug.print("load failed: {s}\\n", .{e.msg}),
}
\`\`\`

`)
    }
    else if (opnames.includes('load')) {
      const loadRequired = matchExampleItems(exampleEntity, 'load', idF)
        .sort((a: any, b: any) =>
          (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
      const loadArg = 0 < loadRequired.length
        ? `h.jo(&.{${loadRequired.map((it: any) =>
          `.{ ${JSON.stringify(it.name)}, ${zigLit(it.type,
            it.name === idF ? 'example_id' : 'example_' + it.name)} }`).join(', ')}})`
        : 'h.vnull()'

      Content(`### ${++step}. Load ${article} ${eName.toLowerCase()}

\`load()\`'s \`.ok\` carries the entity; \`asEntity().data(null)\` reads its
record.

\`\`\`zig
switch (client.${method}(h.vnull()).load(${loadArg}, h.vnull())) {
    .ok => |${eVar}| std.debug.print("{s}\\n", .{h.stringify(${eVar}.asEntity().data(null))}),
    .err => |e| std.debug.print("load failed: {s}\\n", .{e.msg}),
}
\`\`\`

`)
    }

    // Model-driven example fields: derive the create/update body from the op
    // shape so the docs reference REAL writable fields.
    const examplePairs = (opname: string): string[] => {
      const items = requestExampleItems(exampleEntity, opname)
        .filter((it: any) => (it.name !== idF && (it.name !== 'id' || !it.optional)) ||
          ('create' === opname && !it.optional))
      const required = items.filter((it: any) => !it.optional)
      const optional = items.filter((it: any) => it.optional)
      const chosen = 'create' === opname
        ? (required.length ? required : items.slice(0, 2))
        : required.concat(optional).slice(0, Math.max(2, required.length))
      return chosen.map((it: any) => `.{ ${JSON.stringify(it.name)}, ${zigLit(it.type, 'example_' + it.name)} }`)
    }

    const idParamType = (opname: string): any => {
      const it = opRequestShape(exampleEntity, opname).items.find((x: any) => x.name === idF)
      return it && it.type
    }
    const idValueFor = (opname: string): string => zigLit(idParamType(opname), 'example_id')

    if (opnames.includes('create') || opnames.includes('update') || opnames.includes('patch') ||
      opnames.includes('remove')) {
      Content(`### ${++step}. ${seriesList(['create', 'update', 'patch', 'remove']
        .filter((o: string) => opnames.includes(o))).replace(/^./, (c: string) => c.toUpperCase())}

\`\`\`zig
`)
      if (opnames.includes('create')) {
        Content(`// Create — .ok carries the created entity
switch (client.${method}(h.vnull()).create(h.jo(&.{${examplePairs('create').join(', ')}}), h.vnull())) {
    .ok => |created| std.debug.print("{s}\\n", .{h.stringify(created.asEntity().data(null))}),
    .err => |e| std.debug.print("create failed: {s}\\n", .{e.msg}),
}

`)
      }
      if (opnames.includes('update')) {
        const updatePairs = (sendsId(exampleEntity, 'update', idF) ? [`.{ ${JSON.stringify(idF)}, ${idValueFor('update')} }`] : []).concat(examplePairs('update'))
        Content(`// Update
switch (client.${method}(h.vnull()).update(h.jo(&.{${updatePairs.join(', ')}}), h.vnull())) {
    .ok => |updated| std.debug.print("{s}\\n", .{h.stringify(updated.asEntity().data(null))}),
    .err => |e| std.debug.print("update failed: {s}\\n", .{e.msg}),
}

`)
      }
      if (opnames.includes('patch')) {
        const patchPairs = (sendsId(exampleEntity, 'patch', idF) ? [`.{ ${JSON.stringify(idF)}, ${idValueFor('patch')} }`] : []).concat(examplePairs('patch'))
        Content(`// Patch — sends only the fields given
switch (client.${method}(h.vnull()).patch(h.jo(&.{${patchPairs.join(', ')}}), h.vnull())) {
    .ok => |patched| std.debug.print("{s}\\n", .{h.stringify(patched.asEntity().data(null))}),
    .err => |e| std.debug.print("patch failed: {s}\\n", .{e.msg}),
}

`)
      }
      if (opnames.includes('remove')) {
        const removePairs = matchExampleItems(exampleEntity, 'remove', idF)
          .sort((a: any, b: any) =>
            (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
          .map((it: any) => it.name === idF
            ? `.{ ${JSON.stringify(it.name)}, ${idValueFor('remove')} }`
            : `.{ ${JSON.stringify(it.name)}, ${zigLit(it.type, 'example_' + it.name)} }`)
        Content(`// Remove
switch (client.${method}(h.vnull()).remove(${removePairs.length ? `h.jo(&.{${removePairs.join(', ')}})` : 'h.vnull()'}, h.vnull())) {
    .ok => std.debug.print("removed\\n", .{}),
    .err => |e| std.debug.print("remove failed: {s}\\n", .{e.msg}),
}
`)
      }
      Content(`\`\`\`

`)
    }
  }
})


export {
  ReadmeQuick
}
