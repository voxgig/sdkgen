import type {
  Model,
  ModelEntity
} from '@voxgig/apidef'

import { cmp, each, Content, File, Folder, entityCollection,
  TestControl } from '@voxgig/sdkgen'


import { entityTestEmitted, TestEntity } from './TestEntity_cpp'
import { directTestEmitted, TestDirect } from './TestDirect_cpp'
import { TestClean } from './TestClean_cpp'
import { ReadmeExamplesTest } from './ReadmeExamplesTest_cpp'
import { cppAccessor } from './Language_cpp'
import { cppEntityTest } from './utility_cpp'


type EntityTest = { file: string, suite: string }


// Entities per grouped test program. A group compiles the SDK's headers once
// for all of its tests, and the bound keeps the memory its tests add to that
// one compile from growing with the model.
const GROUP_ENTITIES = 16


// The entity and direct tests, an entity's two together, in the fewest
// groups of at most GROUP_ENTITIES entities, as even as possible.
function testGroups(model: Model, entity: ModelEntity[]): EntityTest[][] {
  const tests = entity.map((e: ModelEntity) => [
    ...(entityTestEmitted(model, e) ? [cppEntityTest(e, 'entity')] : []),
    ...(directTestEmitted(e) ? [cppEntityTest(e, 'direct')] : []),
  ]).filter((t: EntityTest[]) => 0 < t.length)

  const count = Math.ceil(tests.length / GROUP_ENTITIES)
  const groups: EntityTest[][] = []
  for (let g = 0; g < count; g++) {
    groups.push(tests.slice(Math.floor(g * tests.length / count),
      Math.floor((g + 1) * tests.length / count)).flat())
  }
  return groups
}


const groupFile = (index: number) => 'entities_' + (index + 1) + '_test.cpp'


const Test = cmp(function Test(props: any) {
  const { model } = props.ctx$
  const { target } = props

  Folder({ name: 'test' }, () => {

    // Write-once: a project's edited control file survives regeneration.
    TestControl({ target, dir: 'test' })
    const entity = each(entityCollection(model))
      .filter((e: any) => false !== e.active)
    each(entity, (entity: ModelEntity) => {
      TestEntity({ target, entity })
      TestDirect({ target, entity })
    })

    const groups = testGroups(model, entity)
    groups.forEach((group: EntityTest[], index: number) => {
      File({ name: groupFile(index) }, () => {
        Content(`// Generated: ${group.length} entity and direct tests as one program, so the
// SDK's headers are compiled once for all of them. Each test still builds
// alone as test/<name>.out, where SDK_TEST_GROUPED is not defined.

#define SDK_TEST_GROUPED

${group.map((t: EntityTest) => `#include "${t.file}"\n`).join('')}
int main() {
  int failed = 0;
${group.map((t: EntityTest) => `  failed |= sdktest::grouped(${t.suite}::suite);\n`).join('')}  return failed;
}
`)
      })
    })

    if (0 < groups.length) {
      File({ name: 'entities.mk' }, () => {
        Content(`# Generated beside the test/entities_<k>_test.cpp programs: the entity and
# direct tests they include, read by the Makefile through
# \`-include test/entities.mk\`, which builds those tests in their groups
# rather than as programs of their own. Do not hand-edit - regenerate.

ENTITY_GROUP_SRCS := ${groups.map((_g: EntityTest[], index: number) =>
  'test/' + groupFile(index)).join(' ')}
GROUPED_TEST_SRCS := \\
${groups.flat().map((t: EntityTest) => '  test/' + t.file).join(' \\\n')}
`)
      })
    }

    Operate({ entity })

    TestClean({ target })

    // Validate the documented C++ examples in the READMEs are well-formed.
    ReadmeExamplesTest({ target })
  })
})


// A template cannot name an entity in C++, which binds each to an accessor of
// its own, so the first with each operation is named here.
const Operate = cmp(function Operate(props: any) {
  const calls = ['load', 'create', 'update', 'patch', 'remove'].flatMap((opname: string) => {
    const e: any = props.entity.find((e: any) =>
      each(e.op?.[opname]?.points || []).some((pt: any) => false !== pt?.a))
    return null == e ? [] :
      [`  if ("${opname}" == op) return client.${cppAccessor(e.name)}()->${opname}(arg, ctrl);\n`]
  })

  File({ name: 'operate.hpp' }, () => {
    Content(`// Generated: runs an operation of the first entity that has it.

#ifndef SDK_TEST_OPERATE_HPP
#define SDK_TEST_OPERATE_HPP

#include <string>

#include "../core/sdk.hpp"

namespace sdktest {

// Null where no entity has it.
inline sdk::SdkEntityPtr operate(sdk::ProjectNameSDK& client, const std::string& op, const sdk::Value& arg,
                                 const sdk::Value& ctrl) {
${calls.join('')}  return nullptr;
}

} // namespace sdktest

#endif // SDK_TEST_OPERATE_HPP
`.replace(/ProjectName/g, props.ctx$.model.const.Name))
  })
})


export {
  GROUP_ENTITIES,
  Test
}
