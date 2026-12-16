
import type {
  ModelEntity
} from '@voxgig/apidef'

import { cmp, each, Folder, File, Content, entityCollection,
  TestControl } from '@voxgig/sdkgen'


import { TestEntity } from './TestEntity_rust'
import { TestDirect } from './TestDirect_rust'
import { TestClean } from './TestClean_rust'
import { TestCodec } from './TestCodec_rust'
import { ReadmeExamplesTest } from './ReadmeExamplesTest_rust'
import { crateIdent, rustMethodName, rustVarName } from './utility_rust'


const Test = cmp(function Test(props: any) {
  const { model } = props.ctx$
  const { target } = props

  const rustcrate = crateIdent(model)

  Folder({ name: 'tests' }, () => {

    // Write-once: a project's edited control file survives regeneration.
    TestControl({ target, dir: 'tests' })

    // exists test — the SDK constructs in test mode.
    File({ name: 'exists_test.' + target.ext }, () => {
      Content(`// Generated existence test: the SDK constructs in test mode.

use ${rustcrate}::{test_sdk, Value};

#[test]
fn exists_test_mode() {
    let testsdk = test_sdk(Value::Noval, Value::Noval);
    assert_eq!(*testsdk.mode.borrow(), "test");
}
`)
    })

    const entity = each(entityCollection(model))
      .filter((e: any) => false !== e.active)

    // cargo makes each file directly under tests/ a binary, so the files keep
    // the ts tree's names in one folder and main.rs, rust's own, roots them.
    Folder({ name: 'entity' }, () => {
      const stems: string[] = []
      each(entity, (entity: ModelEntity) => {
        TestEntity({ target, entity, rustcrate, stems })
        TestDirect({ target, entity, rustcrate, stems })
      })
      EntityTestRoot({ stems })
    })

    TestClean({ target, rustcrate })

    TestCodec({ target, rustcrate })

    SharedConfigTest({ target, entity, rustcrate, Name: model.const.Name })

    // Validate the documented rust examples in the READMEs are well-formed.
    ReadmeExamplesTest({ target })
  })
})


// Declares exactly the files the entity and direct tests wrote.
const EntityTestRoot = cmp(function EntityTestRoot(props: any) {
  const stems: string[] = props.stems
  if (0 === stems.length) {
    return
  }

  File({ name: 'main.rs' }, () => {
    Content(`// Generated crate root of the entity and direct tests: one test binary for
// every entity. A test's name starts with its file's module, so
// \`cargo test <entity>_direct_test\` runs one entity's direct tests.

#[path = "../common/mod.rs"]
mod common;

${stems.map((stem: string) => {
      const ident = rustVarName(stem)
      return (ident === stem ? '' : `#[path = "${stem}.rs"]\n`) + `mod ${ident};\n`
    }).join('')}`)
  })
})


// cargo runs tests on a pool of threads, each with a shared config of its own,
// so one test calls each operation at each endpoint, then compares there.
const SharedConfigTest = cmp(function SharedConfigTest(props: any) {
  const { target, entity, rustcrate, Name } = props
  const calls: string[] = []
  each(entity, (e: any) => {
    for (const opname of ['load', 'list', 'create', 'update', 'patch', 'remove']) {
      each(e.op?.[opname]?.points || [], (pt: any) => {
        const names = new Set<string>()
        for (const kind of ['params', 'query']) {
          each(pt?.g?.[kind] || [], (arg: any) => { if (null != arg?.n) { names.add(String(arg.n)) } })
        }
        const args = [...names].map((n) => '(' + JSON.stringify(n) + ', Value::str("p1"))').join(', ')
        calls.push('    let _ = client.' + rustMethodName(e.name) + '(Value::Noval).' + opname +
          '(jo(vec![' + args + ']), Value::Noval);\n    calls += 1;\n')
      })
    }
  })
  if (0 === calls.length) {
    return
  }

  File({ name: 'shared_config_test.' + target.ext }, () => {
    Content(`// Generated: the shared config after test-mode operations.
//
// Every client on a thread reads one config, so an operation that writes into
// it changes what each client after it reads. This test calls each operation
// at each endpoint, with every path and query parameter given, then compares.

use ${rustcrate}::core::config::shared_config;
use ${rustcrate}::core::helpers::jo;
use ${rustcrate}::{make_config, test_sdk, ${Name}EntityBase, Value};

#[test]
fn test_mode_operations_leave_the_shared_config_as_built() {
    let client = test_sdk(Value::Noval, Value::Noval);
    let mut calls = 0;
${calls.join('')}
    assert!(0 < calls, "no operation was called");
    assert!(
        shared_config() == make_config(),
        "a test-mode operation changed the config every client shares"
    );
}
`)
  })
})


export {
  Test
}
