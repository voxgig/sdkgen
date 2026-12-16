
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
import { crateIdent, rustVarName } from './utility_rust'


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


export {
  Test
}
