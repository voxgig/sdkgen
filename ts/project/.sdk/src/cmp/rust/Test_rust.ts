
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
      AnswerTest({ target, entity, rustcrate, Name: model.const.Name, stems })
      EntityTestRoot({ stems })
    })

    TestClean({ target, rustcrate })

    TestCodec({ target, rustcrate })

    SharedConfigTest({ target, entity, rustcrate, Name: model.const.Name })

    // Validate the documented rust examples in the READMEs are well-formed.
    ReadmeExamplesTest({ target })
  })
})


// What an entity holds of an answer. A template cannot name an entity in rust,
// which dispatches statically, so the first with each operation is named here.
const AnswerTest = cmp(function AnswerTest(props: any) {
  const { target, entity, rustcrate, Name, stems } = props
  const calls = ['load', 'create', 'update', 'patch', 'remove'].flatMap((opname: string) => {
    const e: any = entity.find((e: any) => each(e.op?.[opname]?.points || []).some((pt: any) => false !== pt?.a))
    return null == e ? [] : [`        "${opname}" => client.${rustMethodName(e.name)}(Value::Noval).${opname}(arg, ctrl).map(|e| e as Rc<dyn Entity>),`]
  })
  if (0 === calls.length) {
    return
  }

  stems.push('answer_test')
  File({ name: 'answer_test.' + target.ext }, () => {
    Content(`// Generated: what an entity holds of an answer, and what a request holds of the
// caller's data, where a transform is one path.

use std::cell::RefCell;
use std::rc::Rc;

use crate::common::at_path;
use ${rustcrate}::core::helpers::{getp, ja, jo, setp, vfn};
use ${rustcrate}::{Context, Entity, Feature, OutVal, ${Name}EntityBase, ${Name}Error, ${Name}SDK, Value};

fn operate(client: &Rc<${Name}SDK>, op: &str, arg: Value, ctrl: Value) -> Option<Result<Rc<dyn Entity>, ${Name}Error>> {
    Some(match op {
${calls.join('\n')}
        _ => return None,
    })
}

const SINGLE: [&str; 5] = ["load", "create", "update", "patch", "remove"];

// Gives each operation the test's own endpoint, and keeps its context.
struct Driver {
    ctx: Rc<RefCell<Option<Rc<Context>>>>,
    write: Rc<RefCell<bool>>,
}

impl Feature for Driver {
    fn name(&self) -> String {
        "driver".to_string()
    }
    fn active(&self) -> bool {
        true
    }
    fn pre_point(&mut self, ctx: &Rc<Context>) {
        let transform = jo(vec![("req", Value::str("\`reqdata\`")), ("res", Value::str("\`body.items\`"))]);
        let point = jo(vec![
            ("method", Value::str(if "load" == ctx.op.borrow().name { "GET" } else { "POST" })),
            ("parts", ja(vec![Value::str("a")])),
            ("params", Value::empty_list()),
            ("args", Value::empty_map()),
            ("transform", transform),
        ]);
        ctx.out_set("point", OutVal::Val(point));
        *self.ctx.borrow_mut() = Some(ctx.clone());
    }
    fn pre_request(&mut self, ctx: &Rc<Context>) {
        if *self.write.borrow() {
            let spec = ctx.spec.borrow().clone().expect("a spec");
            change(&spec.borrow().body);
        }
    }
}

fn record() -> Value {
    jo(vec![
        ("id", Value::str("item0")),
        ("list", ja(vec![Value::Num(1.0), jo(vec![("deep", Value::Num(2.5))])])),
        ("none", Value::Null),
    ])
}

fn change(data: &Value) {
    if let Value::List(list) = getp(data, "list") {
        setp(&list.borrow()[1], "deep", Value::str("changed"));
    }
    setp(data, "id", Value::str("changed"));
}

struct Driven {
    client: Rc<${Name}SDK>,
    ctx: Rc<RefCell<Option<Rc<Context>>>>,
    write: Rc<RefCell<bool>>,
    sent: Rc<RefCell<Vec<Value>>>,
}

// Its hooks are the test's alone, so that no feature of the project takes a part.
fn driven(clean: bool) -> Driven {
    let sent = Rc::new(RefCell::new(Vec::new()));
    let seen = sent.clone();
    let fetch = vfn(move |args| {
        if let Value::List(list) = args {
            seen.borrow_mut().push(getp(&list.borrow()[1], "body"));
        }
        jo(vec![
            ("status", Value::Num(200.0)),
            ("statusText", Value::str("OK")),
            ("headers", Value::empty_map()),
            ("json", vfn(|_| jo(vec![("items", record())]))),
        ])
    });
    let off = || jo(vec![("active", Value::Bool(false))]);
    let opts = jo(vec![
        ("base", Value::str("http://h")),
        ("auth", off()),
        ("clean", jo(vec![("active", Value::Bool(clean))])),
        ("feature", jo(vec![("retry", off()), ("cache", off())])),
        ("system", jo(vec![("fetch", fetch)])),
    ]);
    let client = ${Name}SDK::new(at_path(&opts)).unwrap_or_else(|err| panic!("no client: {}", err.msg));
    let (ctx, write) = (Rc::new(RefCell::new(None)), Rc::new(RefCell::new(false)));
    let driver = Driver { ctx: ctx.clone(), write: write.clone() };
    *client.features.borrow_mut() = vec![Rc::new(RefCell::new(driver))];
    Driven { client, ctx, write, sent }
}

impl Driven {
    // None where no entity has the operation.
    fn run(&self, op: &str, arg: Value, ctrl: Value) -> Option<(Rc<dyn Entity>, Rc<Context>)> {
        self.ctx.replace(None);
        let done = operate(&self.client, op, arg, ctrl)?;
        let ent = done.unwrap_or_else(|err| panic!("{}: {}", op, err.msg));
        let ctx = self.ctx.borrow().clone().expect("a hook of the operation");
        Some((ent, ctx))
    }
}

#[test]
fn an_entity_holds_the_record_itself_and_hands_out_copies() {
    for op in SINGLE {
        let Some((ent, ctx)) = driven(true).run(op, Value::empty_map(), Value::Noval) else {
            continue;
        };
        change(&ent.data(None));
        assert_eq!(record(), ent.data(None), "{}: a change to what data() gave reached the entity", op);
        let result = ctx.result.borrow().clone().expect("a result");
        change(&getp(&result.borrow().body, "items"));
        assert_eq!(Value::str("changed"), getp(&ent.data(None), "id"), "{}: the record was copied", op);
    }
}

#[test]
fn a_body_is_a_copy_which_a_hook_may_write_into() {
    for op in ["create", "update", "patch"] {
        let (run, data) = (driven(true), record());
        for write in [false, true] {
            run.write.replace(write);
            run.run(op, data.clone(), Value::Noval);
        }
        assert_eq!(record(), data, "{}: a hook changed the data of the caller", op);
        let sent = run.sent.borrow().clone();
        if let [first, second] = &sent[..] {
            assert_eq!(&Value::str("{\\"id\\":\\"item0\\",\\"list\\":[1,{\\"deep\\":2.5}],\\"none\\":null}"), first, "{}", op);
            assert_eq!(&Value::str("{\\"id\\":\\"changed\\",\\"list\\":[1,{\\"deep\\":\\"changed\\"}],\\"none\\":null}"), second, "{}", op);
        }
    }
}

#[test]
fn an_explain_record_holds_data_of_its_own_with_clean_off_too() {
    for clean in [true, false] {
        let explain = Value::empty_map();
        let ctrl = jo(vec![("explain", explain.clone())]);
        let Some((ent, _)) = driven(clean).run("load", Value::empty_map(), ctrl) else {
            continue;
        };
        let held = getp(&explain, "result");
        for data in [getp(&getp(&held, "body"), "items"), getp(&held, "resdata")] {
            assert_eq!(record(), data, "clean {}", clean);
            change(&data);
        }
        assert_eq!(record(), ent.data(None), "clean {}: a change to the record reached the entity", clean);
    }
}
`)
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
