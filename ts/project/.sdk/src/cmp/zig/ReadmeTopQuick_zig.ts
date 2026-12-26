
import { cmp, Content, canonKey, canonScalarKey, entityIdField, opRequestShape, matchExampleItems, entityOps, fact, entityListVar, entityItemsPhrase, entityPrimaryOp, entityOpPhrase, exampleParts } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { quickClient, zigVarName, zigListMatch } from './utility_zig'

import { LANG, zigAccessor } from './Language_zig'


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

  const quick = fact(model.main[KIT], 'quick').top
  const exampleEntity = entity[quick.entity]

  const showKey = quick.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const ctor = quickClient(model, target, showKey, showSecret)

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
    const method = zigAccessor(exampleEntity.name)
    const opnames = entityOps(exampleEntity)
    const primary = entityPrimaryOp(exampleEntity)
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

    if (null != primary && 'list' !== primary && 'load' !== primary) {
      const { v, factory, arg } = exampleParts(LANG, { model, ent: exampleEntity, op: primary, idF })
      const ok = 'remove' === primary ? `.ok => std.debug.print("removed\\n", .{}),` :
        `.ok => |${v}| std.debug.print("{s}\\n", .{h.stringify(${v}.asEntity().data(null))}),`
      Content(`// ${entityOpPhrase(primary, eName.toLowerCase())} (${'remove' === primary ? '' : '.ok is the entity, '}.err on failure)
switch (${factory}.${primary}(${arg}, h.vnull())) {
    ${ok}
    .err => |e| std.debug.print("${primary} failed: {s}\\n", .{e.msg}),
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
