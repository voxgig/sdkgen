import { entitySlots, flowSteps, invalidRequest, opReachable, flowLoadRoute, flowLoadReadsRecord, fact, routeParams, routeDirectPath } from '@voxgig/sdkgen'

import {
  KIT,
  Model,
  ModelEntity,
  ModelEntityFlow,
  ModelEntityFlowStep,
  getModelPath,
  nom,
} from '@voxgig/apidef'


import {
  Content,
  File,
  cmp,
  each,
  buildIdNames,
  getMatchEntries, entityRecordIdField,
  isAuthActive,
} from '@voxgig/sdkgen'


import { cppVarName } from './utility_cpp'


type GenCtx = {
  model: Model
  entity: ModelEntity
  flow: ModelEntityFlow
}

type OpGen = (ctx: GenCtx, step: ModelEntityFlowStep, index: number) => void


// Generates <entity>_entity_test.cpp: the model-driven basic-flow test, in
// unit mode against the in-memory mock transport, or live through a client
// built from the environment. Mirrors the rust/go TestEntity generators.
const TestEntity = cmp(function TestEntity(props: any) {
  const ctx$ = props.ctx$
  const model: Model = ctx$.model

  const target = props.target
  const entity: ModelEntity = props.entity

  const ProjectName = model.const.Name
  const ENVVAR = fact(model.main[KIT], 'env')
  const PROJUPPER = ENVVAR.prefix
  const authActive = isAuthActive(model)
  const authSecret = authActive && fact(model.main[KIT], 'auth').secret
  const svars = fact(model.main[KIT], 'server')
  const credEnvEntry = (authActive ? `,\n    {"${ENVVAR.apikey}", Value("")}` : '') +
    (authSecret ? `,\n    {"${ENVVAR.secret}", Value("")}` : '')
  const serverEnvEntry = svars
    .map((v: any) => `,\n    {"${ENVVAR.server[v.name]}", Value(${JSON.stringify(v.dflt)})}`).join('')
  const liveFields = (authActive ? `    map_put(liveopts, "apikey", getp(env, "${ENVVAR.apikey}"));\n` : '') +
    (authSecret ? `    map_put(liveopts, "secret", getp(env, "${ENVVAR.secret}"));\n` : '') +
    (0 === svars.length ? '' : `    map_put(liveopts, "server", vmap({${svars
      .map((v: any) => `{${JSON.stringify(v.name)}, getp(env, "${ENVVAR.server[v.name]}")}`).join(', ')}}));\n`)

  const basicflow: ModelEntityFlow | undefined =
    getModelPath(model, `main.${KIT}.flow.Basic${nom(entity, 'Name')}Flow`)
  if (null == basicflow || true !== basicflow.active) {
    return
  }

  const idnames = buildIdNames(entity, basicflow)
  const idnamesStr = idnames.map(n => `Value("${n}")`).join(', ')

  const allSteps = Object.values(flowSteps(basicflow)) as any[]
  const updateData = Object.entries(Object.assign({}, ...allSteps
    .filter((s: any) => 'update' === s.o || 'patch' === s.o).map((s: any) => s.d || {})))
    .filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
  const aliases = updateData.map(([k, v]: any) => [k, v])

  const genCtx: GenCtx = { model, entity, flow: basicflow }

  const opsList = Array.from(new Set(allSteps.map((s: any) => s.o).filter(Boolean)))
    .map(o => `"${o}"`).join(', ')

  const method = cppVarName(entity.name)
  const evar = cppVarName(entity.name)

  File({ name: entity.name + '_entity_test.cpp' }, () => {

    Content(`// Generated basic-flow test for the ${entity.name} entity (model-driven,
// unit mode; mirrors the rust/go TestEntity generator).

#include "runner_support.hpp"

using namespace sdk;
using namespace sdk::rs;

struct ${entity.Name}Setup {
  std::shared_ptr<${ProjectName}SDK> client;
  Value data;
  Value idmap;
  Value env;
  bool live = false;
  bool synthetic_only = false;
  long long now = 0;
};

static ${entity.Name}Setup ${evar}_basic_setup(const Value& extra) {
  load_env_local();

  std::string entity_data_file = "${ctx$.stdrep.SDKREL}/.sdk/test/entity/${entity.name}/${entity.Name}TestData.json";
  Value entity_data = vs::parse_json(read_file(entity_data_file));
${fixtureIdentity(entity)}
  Value options = vmap({{"entity", getp(entity_data, "existing")}});
  auto client = ${ProjectName}SDK::testSDK(options, extra);

  // idmap via transform (upper-cased id name synthetics), matching the donors.
  Value idmap = Struct::transform(
      vlist({${idnamesStr}}),
      vmap({{"\`$PACK\`", vlist({
        Value(""),
        vmap({
          {"\`$KEY\`", Value("\`$COPY\`")},
          {"\`$VAL\`", vlist({Value("\`$FORMAT\`"), Value("upper"), Value("\`$COPY\`")})}
        })
      })}}));
  if (!idmap.is_map()) idmap = vmap();

  Value env = env_override(vmap({
    {"${ENVVAR.entid[entity.name]}", idmap},
    {"${ENVVAR.live}", Value("FALSE")},
    {"${PROJUPPER}_TEST_EXPLAIN", Value("FALSE")}${credEnvEntry}${serverEnvEntry}
  }));

  Value idmap_resolved = Helpers::toMapAny(getp(env, "${ENVVAR.entid[entity.name]}"));
  if (!idmap_resolved.is_map()) idmap_resolved = idmap;
`)

    for (const [key, val] of aliases) {
      Content(`
  if (getp(idmap_resolved, "${key}").is_undef()) {
    setp(idmap_resolved, "${key}", getp(idmap_resolved, "${val}"));
  }
`)
    }

    Content(`
  bool live = getp(env, "${ENVVAR.live}") == Value("TRUE");
  if (live) {
    // sdk-test-control.json's test.client.options seeds the live client; the
    // generated fields below overwrite anything they name.
    Value liveopts = live_client_options();
${liveFields}    client = std::make_shared<${ProjectName}SDK>(
        Struct::merge(vlist({liveopts, extra.is_map() ? extra : vmap()})));
  }

  ${entity.Name}Setup s;
  s.client = client;
  s.data = entity_data;
  s.idmap = idmap_resolved;
  s.env = env;
  s.live = live;
  s.synthetic_only = false;
  s.now = now_ms();
  return s;
}

static void ${evar}_entity_instance() {
  auto testsdk = ${ProjectName}SDK::testSDK();
  auto ent = testsdk->${method}();
  ASSERT_EQ(ent->getName(), std::string("${entity.name}"), "entity name");
}

`)

    // The stream test drives the list op with no match; only emit it when a
    // bare call can reach a list route (see helpers/opShape opReachable).
    const flowHasList = allSteps.some((s: any) => 'list' === s.o) &&
      opReachable((entity.op as any)?.list, [])
    if (flowHasList) {
      Content(`
static void ${evar}_entity_stream() {
  // stream() runs the list op through the full pipeline and returns the
  // result items. Seed two entities via test mode; with the streaming feature
  // active it yields the feature's incremental items, else it falls back to
  // the materialised items — either way every item is yielded.
  Value seed = vmap({{"entity", vmap({{"${entity.name}", vmap({
      {"strm01", vmap({{"id", Value("strm01")}})},
      {"strm02", vmap({{"id", Value("strm02")}})}})}})}});
  Value fm = Helpers::toMapAny(getp(sharedConfig(), "feature"));
  if (fm.is_map() && !getp(fm, "streaming").is_undef()) {
    Value sdkopts = vmap({{"feature",
        vmap({{"streaming", vmap({{"active", Value(true)}})}})}});

    auto strsdk = ${ProjectName}SDK::testSDK(seed, sdkopts);
    auto se = strsdk->${method}();
    std::vector<Value> items = se->stream("list", Value::undef(), Value::undef());
    ASSERT_EQ((int)items.size(), 2, "stream yields both seeded items");
  }

  auto plainsdk = ${ProjectName}SDK::testSDK(seed, Value::undef());
  auto pe = plainsdk->${method}();
  std::vector<Value> pitems = pe->stream("list", Value::undef(), Value::undef());
  ASSERT_EQ((int)pitems.size(), 2, "fallback stream yields both items");
}
`)
    }

    const hasList = opReachable((entity.op as any)?.list, [])
    const failure = failureTests(ProjectName, entity, evar, method, hasList)
    Content(failure.code)
    const route = routeTest(ProjectName, entity, evar, method)
    Content(route.code)
    const direct = directRouteTest(ProjectName, model, entity, evar)
    Content(direct.code)

    Content(`
static void ${evar}_entity_basic() {
  auto setup = ${evar}_basic_setup(Value::undef());
  std::string mode = setup.live ? "live" : "unit";
  for (const std::string& op : std::vector<std::string>{${opsList}}) {
    auto sk = is_control_skipped("entityOp", std::string("${entity.name}.") + op, mode);
    if (sk.first) { std::cerr << "skip: " << (sk.second.empty()? "sdk-test-control.json" : sk.second) << "\\n"; return; }
  }
  auto client = setup.client;
`)

    // No create step: bootstrap entity data from existing fixtures.
    const flowHasCreate = allSteps.some((s: any) => s.o === 'create')
    if (!flowHasCreate) {
      const preambleVar = cppVarName(entity.name + '_ref01')
      Content(`
  // Bootstrap entity data from existing test data (no create step in flow).
  // Declare _data at FUNCTION scope (later load/update steps reference it);
  // only _data_raw was declared, so the block-local assignment left _data
  // undeclared ("was not declared in this scope").
  Value ${preambleVar}_data_raw = Helpers::toMapAny(Struct::getpath(setup.data, {"existing", "${entity.name}"}));
  Value ${preambleVar}_data = vmap();
  {
    std::vector<Value> its = Struct::items(${preambleVar}_data_raw);
    ${preambleVar}_data = its.empty() ? vmap() : Helpers::toMapAny(pair_val(its[0]));
    if (!${preambleVar}_data.is_map()) ${preambleVar}_data = vmap();
  }
`)
    }

    // Model-driven step iteration.
    each(flowSteps(basicflow), (step: any, index: any) => {
      const opgen: OpGen = GENERATE_OP[step.o]
      if (opgen) {
        opgen(genCtx, step, index)
        Content('\n')
      }
    })

    Content(`}

int main() {
  T_RUN(${evar}_entity_instance);
${flowHasList ? `  T_RUN(${evar}_entity_stream);\n` : ''}${[...failure.tests, ...route.tests, ...direct.tests].map((t) => `  T_RUN(${t});\n`).join('')}  T_RUN(${evar}_entity_basic);
  return sdktest::summary("${entity.name}_entity_test");
}
`)
  })
})


// Failure paths through the real entity code: a failed or denied operation
// fails its stream, stream() leaves the caller's ctrl alone, a throwing hook
// fires PreUnexpected (throw false too), and validate refuses a bad request.
function failureTests(ProjectName: string, entity: ModelEntity, evar: string,
  method: string, hasList: boolean): { code: string, tests: string[] } {
  const tests: string[] = []
  const found = invalidRequest(entity)
  const loadAnswersBytes = entitySlots(entity).some((slot: any) => '' === slot.name && null != slot.read)
  const bad = null != found && 'load' === found.op && loadAnswersBytes ? null : found
  if (!hasList && null == bad) {
    return { code: '', tests }
  }

  let code = `
static bool ${evar}_has_feature(const std::string& name) {
  Value fm = Helpers::toMapAny(getp(sharedConfig(), "feature"));
  return fm.is_map() && !getp(fm, name).is_undef();
}
`

  if (hasList) {
    tests.push(`${evar}_entity_stream_error`, `${evar}_entity_stream_ctrl`,
      `${evar}_entity_unexpected`)
    code += `
class ${entity.Name}FailHook : public BaseFeature {
public:
  int unexpected = 0;
  ${entity.Name}FailHook() : BaseFeature("failhook", "0.0.1", true) {}
  void preSpec(CtxPtr ctx) override {
    throw std::runtime_error("${entity.name} hook failed");
  }
  void preUnexpected(CtxPtr ctx) override {
    unexpected++;
  }
};

static void ${evar}_entity_stream_error() {
  Value offline = vmap({{"net", vmap({{"offline", Value(true)}})}});
  std::string msg;
  try {
    ${ProjectName}SDK::testSDK(offline, Value::undef())->${method}()
        ->stream("list", Value::undef(), Value::undef());
  } catch (const SdkErrorPtr& err) {
    msg = err->getMessage();
  }
  ASSERT_TRUE(msg.find("offline") != std::string::npos,
      "stream: a failed operation fails the stream");

  bool raised = false;
  try {
    ${ProjectName}SDK::testSDK(offline, Value::undef())->${method}()
        ->stream("list", Value::undef(), vmap({{"ctrl", vmap({{"throw", Value(false)}})}}));
  } catch (const SdkErrorPtr&) {
    raised = true;
  }
  ASSERT_FALSE(raised, "stream: under throw false a failed stream ends");

  if (${evar}_has_feature("rbac")) {
    std::string code;
    try {
      ${ProjectName}SDK::testSDK(Value::undef(), vmap({{"feature", vmap({{"rbac",
          vmap({{"active", Value(true)}, {"deny", Value(true)}})}})}}))->${method}()
          ->stream("list", Value::undef(), Value::undef());
    } catch (const SdkErrorPtr& err) {
      code = err->code;
    }
    ASSERT_EQ(code, std::string("rbac_denied"), "stream: a denied operation fails the stream");
  }
}

static void ${evar}_entity_stream_ctrl() {
  Value explain = vmap();
  Value ctrl = vmap({{"explain", explain}});
  ${ProjectName}SDK::testSDK()->${method}()->stream("list", Value::undef(), vmap({{"ctrl", ctrl}}));
  ASSERT_TRUE(getp(ctrl, "stream").is_undef(), "stream: the caller's ctrl gains no key");
  ASSERT_TRUE(!explain.as_map()->empty(), "stream: the caller's explain record is filled");
}

static void ${evar}_entity_unexpected() {
  auto hook = std::make_shared<${entity.Name}FailHook>();
  auto client = ${ProjectName}SDK::testSDK();
  client->getRootCtx()->utility->featureAdd(client->getRootCtx(), hook);

  std::string msg;
  try {
    client->${method}()->list(Value::undef(), Value::undef());
  } catch (const SdkErrorPtr& err) {
    msg = err->getMessage();
  }
  ASSERT_TRUE(msg.find("hook failed") != std::string::npos, "a throwing hook fails the operation");
  ASSERT_TRUE(0 < hook->unexpected, "a throwing hook fires PreUnexpected");

  int fired = hook->unexpected;
  client->${method}()->list(Value::undef(), vmap({{"throw", Value(false)}}));
  ASSERT_TRUE(fired < hook->unexpected, "under throw false PreUnexpected fires too");
}
`
  }

  if (null != bad) {
    tests.push(`${evar}_entity_validate`)
    const args = Object.entries(bad.args)
      .map(([k, v]) => `{${JSON.stringify(k)}, Value(${JSON.stringify(v)})}`)
      .join(', ')
    code += `
static void ${evar}_entity_validate() {
  if (!${evar}_has_feature("validate")) {
    std::cerr << "skip: feature not present in this SDK: validate\\n";
    return;
  }
  auto vsdk = ${ProjectName}SDK::testSDK(Value::undef(), vmap({{"feature",
      vmap({{"validate", vmap({{"active", Value(true)}})}})}}));
  std::string code;
  try {
    vsdk->${method}()->${bad.op}(vmap({${args}}), Value::undef());
  } catch (const SdkErrorPtr& err) {
    code = err->code;
  }
  ASSERT_EQ(code, std::string("validate_failed"), "an invalid request fails with validate_failed");
}
`
  }

  return { code, tests }
}


// A create's path parameters are given on the entity, in the data, or by the
// client's params option.
function routeTest(ProjectName: string, entity: ModelEntity, evar: string,
  method: string): { code: string, tests: string[] } {
  const params = routeParams((entity.op as any)?.create)
  if (0 === params.length) {
    return { code: '', tests: [] }
  }
  const given = 'vmap({' + params.map((p) => `{${JSON.stringify(p.name)}, Value(${JSON.stringify(p.value)})}`).join(', ') + '})'
  return {
    tests: [`${evar}_entity_create_route`],
    code: `
static void ${evar}_entity_create_route() {
  auto rsdk = ${ProjectName}SDK::testSDK(Value::undef(), Value::undef());
  auto onent = rsdk->${method}(${given});
  ASSERT_TRUE(onent.get() == onent->create(vmap(), Value::undef()).get(),
      "create takes its route parameters from the entity");
  auto indata = rsdk->${method}();
  ASSERT_TRUE(indata.get() == indata->create(${given}, Value::undef()).get(),
      "create takes its route parameters from the data");
  auto dsdk = ${ProjectName}SDK::testSDK(Value::undef(), vmap({{"params", ${given}}}));
  auto byopt = dsdk->${method}();
  ASSERT_TRUE(byopt.get() == byopt->create(vmap(), Value::undef()).get(),
      "create takes its route parameters from the params option");
}
`,
  }
}


// A direct() call of the create's route, written as the API names its
// placeholders, takes them from the params option under the model's names.
function directRouteTest(ProjectName: string, model: Model, entity: ModelEntity,
  evar: string): { code: string, tests: string[] } {
  const path = routeDirectPath(model, (entity.op as any)?.create)
  if ('' === path) {
    return { code: '', tests: [] }
  }
  const params = routeParams((entity.op as any)?.create)
  const given = 'vmap({' + params.map((p) => `{${JSON.stringify(p.name)}, Value(${JSON.stringify(p.value)})}`).join(', ') + '})'
  const shown = params.map((p) => `std::string::npos != url.find(${JSON.stringify(String(p.value))})`).join(' && ')
  return {
    tests: [`${evar}_entity_direct_route`],
    code: `
static void ${evar}_entity_direct_route() {
  auto xsdk = ${ProjectName}SDK::testSDK(Value::undef(), vmap({{"params", ${given}}}));
  std::string url;
  try {
    url = getp(xsdk->prepare(vmap({{"path", Value(${JSON.stringify(path)})}, {"method", Value("GET")}})), "url")
      .as_string();
  } catch (const std::exception& err) {
    url = err.what();
  }
  ASSERT_TRUE(${shown}, "direct takes its route parameters from the params option");
}
`,
  }
}


function decl(varname: string, declared: Set<string>): string {
  if (declared.has(varname)) return ''
  declared.add(varname)
  return 'Value '
}


const declaredVars = new Set<string>()


const generateCreate: OpGen = (ctx, step: any, index) => {
  const { entity } = ctx
  const ref = step.i?.ref ?? entity.name + '_ref01'
  const datavar = cppVarName(step.i?.datavar ?? (ref + '_data' + (step.i?.suffix ?? '')))
  const entvar = cppVarName(step.i?.entvar ?? ref + '_ent')

  Content(`  // CREATE
  auto ${entvar} = client->${cppVarName(entity.name)}();
  Value ${datavar} = Helpers::toMapAny(getp(Struct::getpath(setup.data, {"new", "${entity.name}"}), "${ref}"));
  if (!${datavar}.is_map()) ${datavar} = vmap();
`)
  declaredVars.add(datavar)

  const matchEntries = getMatchEntries(step)
  for (const [key, val] of matchEntries) {
    Content(`  setp(${datavar}, "${key}", getp(setup.idmap, "${val}"));
`)
  }

  Content(`  {
    Value ${datavar}_result = ${entvar}->create(Struct::clone(${datavar}), Value::undef())->data();
    ${datavar} = Helpers::toMapAny(${datavar}_result);
    if (!${datavar}.is_map()) ${datavar} = vmap();
    ASSERT_TRUE(${datavar}.is_map(), "expected create result to be a map");
`)
  if (null != ctx.entity.id) {
    Content(`    ASSERT_TRUE(!getp(${datavar}, ${rid(ctx.entity)}).is_undef(), "expected created entity to have an id");
`)
  }
  Content(`  }
`)
}


const generateList: OpGen = (ctx, step: any, index) => {
  const { entity, flow } = ctx
  const ref = step.i?.ref ?? entity.name + '_ref01'
  const entvar = cppVarName(step.i?.entvar ?? ref + '_ent')
  const matchvar = cppVarName(step.i?.matchvar ?? (ref + '_match' + (step.i?.suffix ?? '')))
  const listvar = cppVarName(step.i?.listvar ?? (ref + '_list' + (step.i?.suffix ?? '')))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  Content(`  // LIST
`)
  if (needsEnt) {
    Content(`  auto ${entvar} = client->${cppVarName(entity.name)}();
`)
  }
  Content(`  Value ${matchvar} = vmap();
`)
  const matchEntries = getMatchEntries(step)
  for (const [key, val] of matchEntries) {
    Content(`  setp(${matchvar}, "${key}", getp(setup.idmap, "${val}"));
`)
  }
  Content(`  auto ${listvar}_ents = ${entvar}->list(Struct::clone(${matchvar}), Value::undef());
  // list resolves to one ENTITY per record; the flow asserts on the records.
  Value ${listvar} = vlist();
  for (const auto& e : ${listvar}_ents) { ${listvar}.as_list()->push_back(e->data()); }
  ASSERT_TRUE(${listvar}.is_list(), "expected list result to be an array");
`)

  const allSteps = Object.values(flowSteps(flow)) as any[]
  if (step.v) {
    for (const validator of (step as any).v) {
      const validRef = validator.def?.ref
      const hasRefData = validRef && allSteps.some((s: any) => 'create' === s.o &&
        ((s.i?.ref ?? entity.name + '_ref01') === validRef))
      if ('ItemExists' === validator.apply && hasRefData) {
        const refDataVar = cppVarName(validRef + '_data')
        Content(`  {
    std::vector<Value> found = Struct::select(entity_list_to_data(${listvar}), vmap({{${rid(entity)}, getp(${refDataVar}, ${rid(entity)})}}));
    ASSERT_TRUE(!found.empty(), "expected to find created entity in list");
  }
`)
      } else if ('ItemNotExists' === validator.apply && hasRefData) {
        const refDataVar = cppVarName(validRef + '_data')
        Content(`  {
    std::vector<Value> found = Struct::select(entity_list_to_data(${listvar}), vmap({{${rid(entity)}, getp(${refDataVar}, ${rid(entity)})}}));
    ASSERT_TRUE(found.empty(), "expected removed entity to not be in list");
  }
`)
      }
    }
  }
}


const generateUpdate: OpGen = (ctx, step: any, index) => {
  const { entity, flow } = ctx
  const ref = step.i?.ref ?? entity.name + '_ref01'
  const entvar = cppVarName(step.i?.entvar ?? ref + '_ent')
  const datavar = cppVarName(step.i?.datavar ?? (ref + '_data' + (step.i?.suffix ?? '')))
  const resdatavar = cppVarName(step.i?.resdatavar ?? (ref + '_resdata' + (step.i?.suffix ?? '')))
  const srcdatavar = cppVarName(step.i?.srcdatavar ?? (ref + '_data' + (step.i?.suffix ?? '')))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))
  const hasEntIdU = null != entity.id

  Content(`  // ${step.o.toUpperCase()}
`)
  if (needsEnt) {
    Content(`  auto ${entvar} = client->${cppVarName(entity.name)}();
`)
  }
  Content(`  Value ${datavar}_up = vmap();
`)
  if (hasEntIdU) {
    Content(`  setp(${datavar}_up, "id", getp(${srcdatavar}, ${rid(entity)}));
`)
  }
  if (step.d) {
    const dataEntries = Object.entries(step.d).filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
    for (const [key] of dataEntries) {
      Content(`  setp(${datavar}_up, "${key}", getp(setup.idmap, "${key}"));
`)
    }
  }
  let markname = ''
  let markval = ''
  if (step.s) {
    for (const spec of (step as any).s) {
      if ('TextFieldMark' === spec.apply && null != step.i?.textfield) {
        markname = step.i.textfield
        const fieldvalue = spec.def?.mark ?? `Mark01-${ref}`
        markval = `${fieldvalue}_`
        Content(`  std::string ${datavar}_markval = std::string("${fieldvalue}_") + std::to_string(setup.now);
  setp(${datavar}_up, "${markname}", Value(${datavar}_markval));
`)
      }
    }
  }
  Content(`  Value ${resdatavar}_result = ${entvar}->${step.o}(Struct::clone(${datavar}_up), Value::undef())->data();
  Value ${resdatavar} = Helpers::toMapAny(${resdatavar}_result);
  if (!${resdatavar}.is_map()) ${resdatavar} = vmap();
  ASSERT_TRUE(${resdatavar}.is_map(), "expected ${step.o} result to be a map");
`)
  if (hasEntIdU) {
    Content(`  ASSERT_EQ_VAL(getp(${resdatavar}, ${rid(entity)}), getp(${datavar}_up, "id"), "expected ${step.o} result id to match");
`)
  }
  if (markname) {
    Content(`  ASSERT_EQ_VAL(getp(${resdatavar}, "${markname}"), Value(${datavar}_markval), "expected ${markname} to be updated");
`)
  }
}


const generateLoad: OpGen = (ctx, step: any, index) => {
  const { entity, flow } = ctx
  const ref = step.i?.ref ?? entity.name + '_ref01'
  const entvar = cppVarName(step.i?.entvar ?? ref + '_ent')
  const matchvar = cppVarName(step.i?.matchvar ?? (ref + '_match' + (step.i?.suffix ?? '')))
  const datavar = cppVarName(step.i?.datavar ?? (ref + '_data' + (step.i?.suffix ?? '')))
  const srcdatavar = cppVarName(step.i?.srcdatavar ?? (ref + '_data' + (step.i?.suffix ?? '')))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const hasEntVar = priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))
  const hasEntId = null != entity.id
  const created = (s: any) => cppVarName(s.i?.datavar ?? ((s.i?.ref ?? entity.name + '_ref01') + '_data' + (s.i?.suffix ?? '')))
  const hasSrcData = priorSteps.some((s: any) => 'create' === s.o && created(s) === srcdatavar) ||
    (!Object.values(flowSteps(flow)).some((s: any) => 'create' === s.o) &&
      srcdatavar === cppVarName(entity.name + '_ref01') + '_data')

  Content(`  // LOAD
`)
  if (!hasEntVar) {
    Content(`  auto ${entvar} = client->${cppVarName(entity.name)}();
`)
  }
  if (!hasEntId && !hasSrcData && flowLoadReadsRecord(entity, step)) {
    Content(`  Value ${srcdatavar} = vmap();
  {
    std::vector<Value> its = Struct::items(Helpers::toMapAny(Struct::getpath(setup.data, {"existing", "${entity.name}"})));
    ${srcdatavar} = its.empty() ? vmap() : Helpers::toMapAny(pair_val(its[0]));
  }
`)
  }
  if (hasEntId) {
    Content(`  Value ${matchvar} = vmap({{"id", getp(${srcdatavar}, ${rid(entity)})}});
${loadMatch(entity, step, matchvar, srcdatavar, '  ')}  Value ${datavar}_loaded = ${entvar}->load(Struct::clone(${matchvar}), Value::undef())->data();
  Value ${datavar}_load_result = Helpers::toMapAny(${datavar}_loaded);
  ASSERT_TRUE(${datavar}_load_result.is_map(), "expected load result to be a map");
  ASSERT_EQ_VAL(getp(${datavar}_load_result, ${rid(entity)}), getp(${srcdatavar}, ${rid(entity)}), "expected load result id to match");
`)
  } else {
    Content(`  Value ${matchvar} = vmap();
${loadMatch(entity, step, matchvar, srcdatavar, '  ')}  Value ${datavar}_loaded = ${entvar}->load(${matchvar}, Value::undef())->data();
  ASSERT_TRUE(!${datavar}_loaded.is_undef(), "expected load result to be non-nil");
`)
  }
}


const generateRemove: OpGen = (ctx, step: any, index) => {
  const { entity, flow } = ctx
  const ref = step.i?.ref ?? entity.name + '_ref01'
  const entvar = cppVarName(step.i?.entvar ?? ref + '_ent')
  const matchvar = cppVarName(step.i?.matchvar ?? (ref + '_match' + (step.i?.suffix ?? '')))
  const srcdatavar = cppVarName(step.i?.srcdatavar ?? (ref + '_data'))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  Content(`  // REMOVE
`)
  if (needsEnt) {
    Content(`  auto ${entvar} = client->${cppVarName(entity.name)}();
`)
  }
  Content(`  {
    Value ${matchvar} = vmap({{"id", getp(${srcdatavar}, ${rid(entity)})}});
${parentMatch(step, matchvar, '    ')}    ${entvar}->remove(Struct::clone(${matchvar}), Value::undef());
  }
`)
}


// The record field the entity's identity is read from, as a C++ string.
function rid(entity: any): string {
  return JSON.stringify(entityRecordIdField(entity))
}


// The fixture keeps each record's key in `id`; an entity keeping its identity
// in another field reads the key from there too.
function fixtureIdentity(entity: any): string {
  return 'id' === entityRecordIdField(entity) ? '' : `
  Value fixture_recs = getp(getp(entity_data, "existing"), "${entity.name}");
  if (fixture_recs.is_map()) {
    for (const auto& fixture_key : Struct::keysof(fixture_recs)) {
      Value fixture_rec = getp(fixture_recs, fixture_key);
      if (fixture_rec.is_map() && !getp(fixture_rec, "id").is_undef()) {
        setp(fixture_rec, ${rid(entity)}, getp(fixture_rec, "id"));
      }
    }
  }
`
}


// A child's route names its parents, and an entity no earlier step has
// filled knows none of them, so the call itself gives each parent id. A live
// ENTID may key a parent by its field name, the fixture by its own name.
function parentMatch(step: any, matchvar: string, indent: string): string {
  return Object.entries(step.m || {})
    .filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
    .map(([key, val]: any) => `${indent}{
${indent}  Value parent_id = getp(setup.idmap, "${key}");
${indent}  if (parent_id.is_undef() || parent_id.is_null()) parent_id = getp(setup.idmap, "${val}");
${indent}  setp(${matchvar}, "${key}", parent_id);
${indent}}
`).join('')
}


// A load of a known record fills its route from that record, and from the
// step's binding where the record holds no scalar for it. A record only the
// fixture holds replaces the step's binding offline.
function loadMatch(entity: any, step: any, matchvar: string, srcdatavar: string, indent: string): string {
  const route = flowLoadRoute(entity, step)
  if (null == route) {
    return parentMatch(step, matchvar, indent)
  }
  if (route.offline) {
    const own = route.args.filter((arg) => null != arg.field)
    return parentMatch(step, matchvar, indent) + (0 === own.length ? '' : `${indent}if (!setup.live) {
${own.map((arg) => `${indent}  {
${indent}    Value own = getp(${srcdatavar}, "${arg.field}");
${indent}    if (own.is_string() || own.is_number() || own.is_bool()) setp(${matchvar}, "${arg.name}", own);
${indent}  }
`).join('')}${indent}}
`)
  }
  return route.args.map((arg) => {
    const [first, then] = arg.idmap
    const fallback = (inner: string) => null == then ? '' :
      `${inner}if (parent_id.is_undef() || parent_id.is_null()) parent_id = getp(setup.idmap, "${then}");
`
    return `${indent}{
${null == arg.field ? `${indent}  Value parent_id = getp(setup.idmap, "${first}");
${fallback(indent + '  ')}` : `${indent}  Value parent_id = getp(${srcdatavar}, "${arg.field}");
${indent}  if (!(parent_id.is_string() || parent_id.is_number() || parent_id.is_bool())) {
${indent}    parent_id = getp(setup.idmap, "${first}");
${fallback(indent + '    ')}${indent}  }
`}${indent}  setp(${matchvar}, "${arg.name}", parent_id);
${indent}}
`
  }).join('')
}


const GENERATE_OP: Record<string, OpGen> = {
  create: generateCreate,
  list: generateList,
  update: generateUpdate,
  patch: generateUpdate,
  load: generateLoad,
  remove: generateRemove,
}


export {
  TestEntity
}
