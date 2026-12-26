
import type {
  ModelEntity
} from '@voxgig/apidef'

import { cmp, each, Folder, File, Content, entityCollection, routeParams } from '@voxgig/sdkgen'

import { TestEntity } from './TestEntity_zig'
import { TestDirect } from './TestDirect_zig'
import { TestClean } from './TestClean_zig'
import { TestCodec } from './TestCodec_zig'
import { ReadmeExamplesTest } from './ReadmeExamplesTest_zig'
import { zigAccessor } from './Language_zig'


const Test = cmp(function Test(props: any) {
  const { model } = props.ctx$
  const { target } = props

  const entity = each(entityCollection(model))
    .filter((e: any) => false !== e.active)

  Folder({ name: 'test' }, () => {
    File({ name: 'generated_test.' + target.ext }, () => {

      Content(`// Generated smoke tests (model-driven). Drive each entity through the
// offline test transport and assert a non-error result.

const std = @import("std");
const sdk = @import("sdk");
const fh = @import("fh.zig");
const h = sdk.h;
const Value = sdk.Value;

fn vnull() Value {
    return Value{ .null = {} };
}

test "sdk_constructs_in_test_mode" {
    const testsdk = sdk.testSdk();
    try std.testing.expect(std.mem.eql(u8, testsdk.mode, "test"));
}
`)

      each(entity, (ent: ModelEntity) => {
        TestEntity({ target, entity: ent })
        TestDirect({ target, entity: ent })
      })

      // Validate the documented zig quick-start examples run.
      ReadmeExamplesTest({ target })

      SharedConfigTest({ entity })
    })

    // The canary sweep, its own file: build.zig names every test file, and
    // the generator's compile lane runs this one alone as `test-clean`.
    TestClean({ target })

    TestCodec({ target })
  })
})


// The suites run as several test artifacts, each a process, so no test runs
// after them all: this one loads through a route whose path parameter the
// mock selects, then compares.
function SharedConfigTest({ entity }: { entity: any[] }) {
  const found = entity.find((e: any) => 0 < routeParams(e.op?.load).length)
  const load = null == found ? '' : '    _ = testsdk.' + zigAccessor(found.name) + '(vnull()).load(h.jo(&.{' +
    routeParams(found.op.load).map((p) => '.{ ' + JSON.stringify(p.name) + ', ' +
      ('number' === typeof p.value ? 'h.vnum(' + p.value + ')' : 'h.vstr(' + JSON.stringify(p.value) + ')') +
      ' }').join(', ') + '}), vnull());\n'

  Content(`
// Every client reads one config, so an operation that wrote into it changed
// what each client after it read.
test "test_mode_operations_leave_the_shared_config_as_built" {
    const testsdk = sdk.test_sdk(vnull(), vnull());
${load}    try std.testing.expect(h.veq(testsdk.get_root_ctx().config, sdk.make_config()));
}
`)
}


export {
  Test
}
