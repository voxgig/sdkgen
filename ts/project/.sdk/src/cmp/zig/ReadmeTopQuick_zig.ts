
import { cmp, Content, envName, canonKey, canonScalarKey, entityIdField, opRequestShape, matchExampleItems, entityOps, fact, entityListVar, entityItemsPhrase } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { zigVarName, zigListMatch } from './utility_zig'

import { LANG } from './Language_zig'


// A type-correct zig expression constructing a voxgig struct Value for a
// param. Strings render the quoted placeholder; numeric/boolean/array/object
// render a typed literal.
function zigLit(type: any, placeholder: string = 'example'): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'h.vnull()'
  if ('INTEGER' === k || 'NUMBER' === k) return 'h.vnum(1)'
  if ('BOOLEAN' === k) return 'h.vbool(true)'
  if ('ARRAY' === k) return 'h.olist()'
  if ('OBJECT' === k) return 'h.omap()'
  return `h.vstr(${JSON.stringify(placeholder)})`
}


const ReadmeTopQuick = cmp(function ReadmeTopQuick(props: any) {
  const { target, ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)

  const exampleEntity = Object.values(entity).find((e: any) => e.active !== false) as any

  const showKey = fact(model.main[KIT], 'quick').top.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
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

  Content(`\`\`\`zig
const std = @import("std");
const sdk = @import("sdk");
const h = sdk.h;

${showKey ? '// init is the std.process.Init that main receives.\n' : ''}const client = switch (${ctor}) {
    .ok => |c| c,
    .err => |e| std.debug.panic("{s}", .{e.msg}),
};

`)

  if (exampleEntity) {
    const eName = nom(exampleEntity, 'Name')
    const eVar = zigVarName(exampleEntity.name)
    const method = zigVarName(exampleEntity.name)
    const opnames = entityOps(exampleEntity)
    // Model-driven id key: null when the entity has no id-like field, in which
    // case the load example takes no match argument.
    const idF = entityIdField(exampleEntity)

    if (opnames.includes('list')) {
      Content(`// List all ${entityItemsPhrase(eName)} (one entity per record, .err on failure)
switch (client.${method}(h.vnull()).list(${zigListMatch(exampleEntity)}, h.vnull())) {
    .ok => |${entityListVar(eVar, LANG)}| {
        for (${entityListVar(eVar, LANG)}) |${eVar}| {
            std.debug.print("{s}\\n", .{h.stringify(${eVar}.asEntity().data(null))});
        }
    },
    .err => |e| std.debug.print("list failed: {s}\\n", .{e.msg}),
}
`)
    }

    if (opnames.includes('load')) {
      // Every REQUIRED load-match key (id first, then parent path params like
      // page_id) — the same shape the runtime resolves path params from, so
      // the example always works.
      const loadItems = matchExampleItems(exampleEntity, 'load', idF)
        .sort((a: any, b: any) =>
          (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
      const loadArg = 0 < loadItems.length
        ? `h.jo(&.{${loadItems.map((it: any) =>
          `.{ ${JSON.stringify(it.name)}, ${zigLit(it.type,
            it.name === idF ? 'example_id' : 'example_' + it.name)} }`).join(', ')}})`
        : 'h.vnull()'
      Content(`
// Load a specific ${eName.toLowerCase()} (.ok is the entity, .err on failure)
switch (client.${method}(h.vnull()).load(${loadArg}, h.vnull())) {
    .ok => |${eVar}| std.debug.print("{s}\\n", .{h.stringify(${eVar}.asEntity().data(null))}),
    .err => |e| std.debug.print("load failed: {s}\\n", .{e.msg}),
}
`)
    }
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopQuick
}
