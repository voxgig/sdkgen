
import { cmp, Content, pickExampleEntity, entityListVar } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { zigVarName, testExample } from './utility_zig'

import { LANG, zigAccessor } from './Language_zig'


const ReadmeTopTest = cmp(function ReadmeTopTest(props: any) {
  const { ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)

  // Pick an entity with a real op (prefer a read op) — never fabricate a
  // `load` on an op-less entity.
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const { client, arg, seeded } = testExample(model, exampleEntity, primaryOp)

  Content(`\`\`\`zig
const std = @import("std");
const sdk = @import("sdk");
const h = sdk.h;

${seeded ? '// Seed fixture data so offline calls resolve without a live server.\n' : ''}const client = ${client};
`)

  if (exampleEntity && primaryOp) {
    const method = zigAccessor(exampleEntity.name)
    const eVar = zigVarName(exampleEntity.name)
    const ok = 'list' === primaryOp
      ? `.ok => |${entityListVar(eVar, LANG)}| {
        for (${entityListVar(eVar, LANG)}) |${eVar}| {
            std.debug.print("{s}\\n", .{h.stringify(${eVar}.asEntity().data(null))});
        }
    },`
      : `.ok => |${eVar}| std.debug.print("{s}\\n", .{h.stringify(${eVar}.asEntity().data(null))}),`
    Content(`switch (client.${method}(h.vnull()).${primaryOp}(${arg}, h.vnull())) {
    ${ok}
    .err => |e| std.debug.print("${primaryOp} failed: {s}\\n", .{e.msg}),
}
`)
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopTest
}
