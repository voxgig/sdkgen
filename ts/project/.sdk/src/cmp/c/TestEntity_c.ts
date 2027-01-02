
import {
  KIT,
  Model,
  ModelEntity,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import {
  Content,
  File,
  cmp,
  entitySlots, linkedSlotOptions,
  opReachable,
  invalidRequest,
  entityRecordIdField,
  fileContentDigest,
  flowSteps,
  leftWrites,
  routeCall,
  routeParams,
  routeDirectPath,
} from '@voxgig/sdkgen'


import { cIdent, cString } from './utility_c'
import { cEntityName } from './Language_c'


// Generated entity instance test: constructs the SDK in test mode, obtains
// the entity via its accessor, and verifies its name. (End-to-end CRUD
// pipeline coverage is provided by the generated direct test + the static
// sdk_pipeline_test, both driving the full pipeline via a mock transport.)
const TestEntity = cmp(function TestEntity(props: any) {
  const ctx$ = props.ctx$
  const model: Model = ctx$.model
  const target = props.target
  const entity: ModelEntity = props.entity

  const ident = cIdent(model)
  const evar = cEntityName(entity.name)
  const Name = model.const.Name

  const fileflow: any = getModelPath(model, `main.${KIT}.flow.File${nom(entity, 'Name')}Flow`,
    { required: false })
  const dofile = null != fileflow && true === fileflow.active && 'file' === fileflow.kind &&
    (null == (entity as any).session || false === (entity as any).session.active)

  File({ name: entity.name + '_entity_test.c' }, () => {
    Content(`// Generated instance test for the ${entity.name} entity.

#include "ctest.h"
${dofile ? '#include "filecontent.h"\n' : ''}
int main(void) {
  ${Name}SDK* sdk = test_sdk(NULL, NULL);
  CHECK(sdk != NULL, "sdk constructed");

  Entity* e = ${ident}_${evar}(sdk, NULL);
  CHECK(e != NULL, "entity instance");
  CHECK_STR_EQ(e->vt->get_name(e), "${entity.name}", "entity get_name");
`)

    // The stream test drives the list op with no match; only emit it when a
    // bare call can reach a list route (see helpers/opShape opReachable).
    const hasList = opReachable((entity.op as any)?.list, [])
    if (hasList) {
      Content(`
  // stream(): runs the list op through the full pipeline and returns a List
  // of items. Seed two entities via test mode; with the streaming feature
  // active it yields the feature's incremental items, else it falls back to
  // the materialised items — either way every item is yielded.
  {
    voxgig_value* seed = cmap(1, "entity",
      cmap(1, "${entity.name}",
        cmap(2,
          "strm01", cmap(1, "id", v_str("strm01")),
          "strm02", cmap(1, "id", v_str("strm02")))));
    if (!v_is_noval(getp(getp(shared_config(), "feature"), "streaming"))) {
      voxgig_value* sdkopts = cmap(1, "feature",
        cmap(1, "streaming", cmap(1, "active", v_bool(true))));

      ${Name}SDK* strsdk = test_sdk(seed, at_path(sdkopts));
      Entity* se = ${ident}_${evar}(strsdk, NULL);
      PNError* serr = NULL;
      voxgig_value* items = ${evar}_stream(se, "list", NULL, NULL, &serr);
      CHECK(serr == NULL, "stream: no error");
      CHECK(v_is_list(items), "stream: returns a list");
      CHECK_INT_EQ((int64_t)voxgig_as_list(items)->len, 2, "stream: yields both items");
    }

    // Fallback: streaming inactive still yields both materialised items.
    ${Name}SDK* plainsdk = test_sdk(seed, NULL);
    Entity* pe = ${ident}_${evar}(plainsdk, NULL);
    PNError* perr = NULL;
    voxgig_value* pitems = ${evar}_stream(pe, "list", NULL, NULL, &perr);
    CHECK(perr == NULL, "stream fallback: no error");
    CHECK_INT_EQ((int64_t)voxgig_as_list(pitems)->len, 2, "stream fallback: yields both items");
  }
`)
    }

    Content(failureTests(ident, evar, entity, entitySlots(entity, linkedSlotOptions(model, target)), hasList))
    Content(routeTest(Name, ident, evar, entity))
    Content(directRouteTest(Name, model, entity))

    if (dofile) {
      Content(fileFlowCase(Name, ident, evar, entity, fileflow))
    }

    Content(`
  TEST_SUMMARY("${evar}_entity");
}
`)
  })
})


// A failed operation fails a stream as it fails the operation: a transport
// failure, and a hook that rejects the call. The caller's ctrl stays its own,
// and an invalid request fails with validate's own error. A C hook cannot throw.
function failureTests(ident: string, evar: string, entity: ModelEntity, slots: any[], hasList: boolean): string {
  const feature = (name: string) =>
    `!v_is_noval(getp(getp(shared_config(), "feature"), "${name}"))`
  let out = ''

  if (hasList) {
    out += `
  {
    voxgig_value* offline = cmap(1, "net", cmap(1, "offline", v_bool(true)));
    PNError* ferr = NULL;
    Entity* fe = ${ident}_${evar}(test_sdk(offline, NULL), NULL);
    voxgig_value* fitems = ${evar}_stream(fe, "list", NULL, NULL, &ferr);
    CHECK(NULL == fitems && NULL != ferr && NULL != strstr(ferr->msg, "offline"),
      "stream: a failed operation fails the stream");

    PNError* qerr = NULL;
    Entity* qe = ${ident}_${evar}(test_sdk(offline, NULL), NULL);
    ${evar}_stream(qe, "list", NULL, cmap(1, "ctrl", cmap(1, "throw", v_bool(false))), &qerr);
    CHECK(NULL == qerr, "stream: under throw false a failed stream ends");

    if (${feature('rbac')}) {
      PNError* derr = NULL;
      Entity* de = ${ident}_${evar}(test_sdk(NULL, at_path(cmap(1, "feature",
        cmap(1, "rbac", cmap(2, "active", v_bool(true),
          "rules", cmap(1, "${entity.name}.list", v_str("nobody"))))))), NULL);
      ${evar}_stream(de, "list", NULL, NULL, &derr);
      CHECK(NULL != derr && 0 == strcmp(derr->code, "rbac_denied"),
        "stream: a denied operation fails the stream");
    }
  }

  {
    voxgig_value* explain = voxgig_new_map();
    voxgig_value* ctrl = cmap(1, "explain", v_share(explain));
    PNError* cerr = NULL;
    Entity* ce = ${ident}_${evar}(test_sdk(NULL, NULL), NULL);
    ${evar}_stream(ce, "list", NULL, cmap(1, "ctrl", v_share(ctrl)), &cerr);
    CHECK(NULL == cerr && v_is_noval(getp(ctrl, "stream")),
      "stream: the caller's ctrl gains no key");
    CHECK(0 < voxgig_as_map(explain)->len, "stream: the caller's explain record is filled");
  }
`
  }

  const bad = invalidRequest(entity)
  const loadAnswersBytes = slots.some((slot: any) => '' === slot.name && null != slot.read)
  if (null != bad && !('load' === bad.op && loadAnswersBytes)) {
    const pairs = Object.entries(bad.args)
    const args = pairs
      .map(([k, v]) => JSON.stringify(k) + ', ' +
        ('number' === typeof v ? 'v_num(' + v + ')' :
          'boolean' === typeof v ? 'v_bool(' + v + ')' : 'v_str(' + JSON.stringify(v) + ')'))
      .join(', ')
    out += `
  if (${feature('validate')}) {
    PNError* verr = NULL;
    Entity* ve = ${ident}_${evar}(test_sdk(NULL, at_path(cmap(1, "feature",
      cmap(1, "validate", cmap(1, "active", v_bool(true)))))), NULL);
    ve->vt->${bad.op}(ve, cmap(${pairs.length}, ${args}), NULL, &verr);
    CHECK(NULL != verr && 0 == strcmp(verr->code, "validate_failed"),
      "an invalid request fails with validate_failed");
  }
`
  }

  return out
}


// The entity's file flow as the case `file` of this one main: the steps in
// order, offline through the test feature's byte store. C entity tests have
// no live run or fixture, so a record the flow does not create is seeded
// from the step's own binding, a text step, which the mock does not keep, is
// counted as left to a live run, and a write that is switched off is named.
function fileFlowCase(Name: string, ident: string, evar: string, entity: any, flow: any): string {
  const steps: any[] = (flowSteps(flow) as any[]).filter((step: any) => false !== step.a)
  // Test mode keeps a file under a record that is there: a create that sends the entity's own makes none.
  const created = steps.some((step: any) => 'create' === step.o &&
    !(step.f || []).some((file: any) => 'slot' === file.via))
  const idf = entityRecordIdField(entity)
  const q = (v: any) => JSON.stringify(String(v))
  // No fixture fills the record here, so the create gives the fields that its writes require.
  const binding = (step: any) => Object.entries({ ...('create' === step.o ? flow.asked : {}), ...step.m })
    .filter(([k]) => !k.endsWith('$'))

  // A step that names no record addresses the entity's one record: the created one, or `lone`.
  const lone = entity.name + '01'
  const seeds: Record<string, Record<string, any>> = {}
  for (const step of created ? [] : steps) {
    const m: Record<string, any> = { id: lone, ...Object.fromEntries(binding(step)) }
    seeds[String(m.id)] = { ...(seeds[String(m.id)] || {}), ...m, [idf]: m.id }
  }
  const record = (m: Record<string, any>) => {
    const pairs = Object.entries(m)
    return `cmap(${pairs.length}${pairs.map(([k, v]) => ', ' + q(k) + ', v_str(' + q(v) + ')').join('')})`
  }
  const seeded = Object.entries(seeds)
  const testopts = 0 === seeded.length ? 'NULL' : `cmap(1, "entity", cmap(1, ${q(entity.name)}, ` +
    `cmap(${seeded.length}${seeded.map(([id, m]) => ', ' + q(id) + ', ' + record(m)).join('')})))`

  const content = (file: any) => `file_content(${q(file.content)}, ${Number(file.size)}, ${Number(file.seed)})`
  const slot = (file: any) => '' === (file.action ?? '') ? 'NULL' : q(file.action)

  const lines: string[] = []
  for (const step of steps) {
    const files: any[] = step.f || []
    const pairs = binding(step)
    const match = `ff_match(${pairs.length}${pairs.map(([k, v]) => ', ' + q(k) + ', ' +
      ('id' === k && created ? 'getp(record, ' + q(idf) + ')' : 'v_str(' + q(v) + ')')).join('')})`
    lines.push(`
    // ${String(step.o).toUpperCase()}${0 < files.length ? ': ' + files.map((f) =>
      f.via + ' ' + (f.field ?? (f.action || '(own)')) + ' ' + f.dir).join(', ') : ''}`)

    if ('create' === step.o) {
      lines.push(`    {
      voxgig_value* data = ${match};`)
      const fields: string[] = []
      for (const file of files) {
        lines.push(`      uint8_t* c${fields.length} = ${content(file)};`)
        fields.push(`{ ${'field' === file.via ? q(file.field) : '"$body"'}, ` +
          `binary_bytes(c${fields.length}, ${Number(file.size)}, NULL, NULL) }`)
        if ('' !== (file.action ?? '')) lines.push(`      setp(data, "$action", v_str(${q(file.action)}));`)
      }
      lines.push(`      BinaryField made[] = { ${0 < fields.length ? fields.join(', ') : '{ NULL, binary_bytes(NULL, 0, NULL, NULL) }'} };
      Entity* e = ${ident}_${evar}(fsdk, NULL);
      PNError* err = NULL;
      entity_create_with(e, data, made, ${fields.length}, NULL, &err);
      CHECK(NULL == err, "file: create");
      record = e->vt->data(e, NULL);
      CHECK(!v_is_noval(getp(record, ${q(idf)})), "file: the created record has its identity");
      voxgig_list_push(voxgig_as_list(own), getp(record, "id"));
      moved += ${files.length};
${fields.map((_f, i) => `      free(c${i});`).join('\n')}
    }`)
      continue
    }

    if ('remove' === step.o) {
      lines.push(`    {
      PNError* err = NULL;
      voxgig_value* m = ${match};
      Entity* e = ff_at(fsdk, ${q(entity.name)}, record, m);
      e->vt->remove(e, m, NULL, &err);
      CHECK(NULL == err, "file: remove");
    }`)
      continue
    }

    for (const file of files) {
      const put = 'put' === file.dir
      if ('text' === file.content) {
        lines.push(`    offline++;`)
        continue
      }
      if (put && 'slot' === file.via) {
        lines.push(`    {
      uint8_t* c = ${content(file)};
      PNError* err = NULL;
      BinaryHandle h = entity_binary(ff_at(fsdk, ${q(entity.name)}, record, ${match}), ${slot(file)});
      binary_handle_put(&h, binary_bytes(c, ${Number(file.size)}, NULL, NULL), NULL, NULL, &err);
      CHECK(NULL == err, "file: ${step.o} puts into slot ${file.action ?? ''}");
      free(c);
      moved++;
    }`)
      } else if (put) {
        const name = 'field' === file.via ? q(file.field) : '"$body"'
        lines.push(`    {
      uint8_t* c = ${content(file)};
      voxgig_value* m = ${match};
      voxgig_value* data = voxgig_clone(m);
${'' === (file.action ?? '') ? '' : `      setp(data, "$action", v_str(${q(file.action)}));\n`}      BinaryField sent[] = { { ${name}, binary_bytes(c, ${Number(file.size)}, NULL, NULL) } };
      PNError* err = NULL;
      Entity* e = ff_at(fsdk, ${q(entity.name)}, record, m);
      ${'patch' === step.o ? 'entity_patch_with' : 'entity_update_with'}(e, data, sent, 1, NULL, &err);
      CHECK(NULL == err, "file: ${step.o} sends ${file.field ?? file.action ?? ''}");
      free(c);
      moved++;
    }`)
      } else {
        const sized = null != file.size
        lines.push(`    {
      voxgig_value* m = ${match};
${sized ? '' : `      test_seed_slots(fsdk, ff_seed(${q(entity.name)}, ${true === file.first ? 'v_map()' : 'm'}, own, ${q(file.action ?? '')}));\n`}      PNError* err = NULL;
      BinaryHandle h = entity_binary(ff_at(fsdk, ${q(entity.name)}, record, m), ${slot(file)});
      size_t len = 0;
      uint8_t* got = binary_handle_bytes(&h, NULL, NULL, &len, &err);
      CHECK(NULL == err && NULL != got, "file: ${step.o} reads slot ${file.action ?? ''}");
${sized ? `      uint8_t* want = ${content(file)};
      CHECK(${Number(file.size)} == len && NULL != got && 0 == memcmp(got, want, len),
        "file: the content read is what the flow wrote");
      char digest[65] = "";
      if (NULL != got) file_sha256(got, len, digest);
      CHECK_STR_EQ(digest, ${q(fileContentDigest(file.content, file.size, file.seed))},
        "file: the content read has the model's digest");
      free(want);` : `      CHECK(0 < len, "file: content arrives");`}
      free(got);
      moved++;
    }`)
      }
    }
  }

  return `
  // file: the ${flow.name} flow, offline.
  {
    /* Where the project starts rbac or validate: this caller holds every permission, and its new record names no id. */
    ${Name}SDK* fsdk = test_sdk(${testopts}, at_path(cmap(1, "feature",
      cmap(2, "rbac", cmap(1, "permissions", clist(1, v_str("*"))), "validate", cmap(1, "active", v_bool(false))))));
    voxgig_value* record = v_map();
    voxgig_value* own = ${0 === seeded.length ? 'v_list()' :
      `clist(${seeded.length}${seeded.map(([id]) => `, v_str(${q(id)})`).join('')})`};
    int moved = 0;
    int offline = 0;
${lines.join('\n')}
    (void)record;
    (void)own;
${leftWrites(flow).map((text) => `    printf("%s\\n", ${q('file: ' + flow.name + ' ' + text)});\n`).join('')}    printf("file: ${flow.name} moved %d transfer(s), %d left to a live run\\n", moved, offline);
    CHECK(0 < moved + offline, "file: the flow holds a transfer");
  }
`
}


// A create's path parameters are given on the entity, in the data or by the client's
// params option; in the data alone where the rest of the call names another route's. A
// parameter may have a secret's name, so the URL is read with cleaning off.
function routeTest(Name: string, ident: string, evar: string, entity: ModelEntity): string {
  const params = routeParams((entity.op as any)?.create)
  if (0 === params.length) {
    return ''
  }
  const { rest, rivals } = routeCall((entity.op as any)?.create)
  const literal = (args: { name: string, value: string | number }[]) => 0 === args.length ? 'voxgig_new_map()' :
    'cmap(' + args.length + ', ' + args.map((p) => JSON.stringify(p.name) + ', ' +
      ('number' === typeof p.value ? 'v_num(' + p.value + ')' : 'v_str(' + JSON.stringify(p.value) + ')')).join(', ') + ')'
  const shown = params.map((p) => JSON.stringify(String(p.value))).join(', ')
  const open = 0 === rivals.length
  const clean = '"clean", cmap(1, "active", v_bool(false))'
  return `
  {
    ${Name}SDK* rsdk = test_sdk(NULL, at_path(cmap(1, ${clean})));
    voxgig_value* explains[] = { voxgig_new_map()${open ? ', voxgig_new_map(), voxgig_new_map()' : ''} };
    Entity* indata = ${ident}_${evar}(rsdk, NULL);
    PNError* derr = NULL;
    CHECK(indata == indata->vt->create(indata, ${literal([...params, ...rest])}, cmap(1, "explain", explains[0]), &derr) &&
      NULL == derr, "create takes its route parameters from the data");
${open ? `    Entity* onent = ${ident}_${evar}(rsdk, ${literal(params)});
    PNError* oerr = NULL;
    CHECK(onent == onent->vt->create(onent, ${literal(rest)}, cmap(1, "explain", explains[1]), &oerr) &&
      NULL == oerr, "create takes its route parameters from the entity");
    ${Name}SDK* dsdk = test_sdk(NULL, at_path(cmap(2, ${clean}, "params", ${literal(params)})));
    Entity* byopt = ${ident}_${evar}(dsdk, NULL);
    PNError* perr = NULL;
    CHECK(byopt == byopt->vt->create(byopt, ${literal(rest)}, cmap(1, "explain", explains[2]), &perr) &&
      NULL == perr, "create takes its route parameters from the params option");` :
      `    printf("create-route: ${entity.name}.create takes its route parameters from the data alone, as another route takes ${rivals.join(' and ')}\\n");`}
    const char* shown[] = { ${shown} };
    for (size_t i = 0; i < sizeof(explains) / sizeof(explains[0]); i++) {
      voxgig_value* url = getpath2(explains[i], "fetchdef", "url");
      for (size_t j = 0; j < sizeof(shown) / sizeof(shown[0]); j++) {
        CHECK(voxgig_is_string(url) && NULL != strstr(voxgig_as_string(url), shown[j]),
          "create reaches the route its parameters fill");
      }
    }
  }
`
}


// A direct() call of the create's route, written as the API names its
// placeholders, takes them from the params option under the model's names.
function directRouteTest(Name: string, model: Model, entity: ModelEntity): string {
  const path = routeDirectPath(model, (entity.op as any)?.create)
  if ('' === path) {
    return ''
  }
  const params = routeParams((entity.op as any)?.create)
  const given = 'cmap(' + params.length + ', ' + params.map((p) => JSON.stringify(p.name) + ', ' +
    ('number' === typeof p.value ? 'v_num(' + p.value + ')' : 'v_str(' + JSON.stringify(p.value) + ')')).join(', ') + ')'
  const shown = params.map((p) => ' && NULL != strstr(url, ' + cString(String(p.value)) + ')').join('')
  return `
  {
    ${Name}SDK* xsdk = test_sdk(NULL, at_path(cmap(1, "params", ${given})));
    PNError* xerr = NULL;
    voxgig_value* fetchdef = sdk_prepare(xsdk, cmap(2, "path", v_str(${cString(path)}),
      "method", v_str("GET")), &xerr);
    const char* url = NULL == xerr ? get_str(fetchdef, "url") : NULL;
    CHECK(NULL != url${shown}, "direct takes its route parameters from the params option");
  }
`
}


export {
  TestEntity
}
