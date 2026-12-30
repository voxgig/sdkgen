import { stringLiteral, flowSteps, leftWrites, opReachable, invalidRequest, flowLoadRoute, flowLoadReadsRecord, fact, fileContentDigest, hasLiveScenarios, entityClassName, entityCollection, routeCall, routeParams, routeDirectPath } from '@voxgig/sdkgen'
import { flowOwnIdParams, flowRemoveChecked, optionPath } from '@voxgig/sdkgen'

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
  getMatchEntries,
  isAuthActive, entityRecordIdField,
  liveFlowNeeds, liveStrict, liveStrictNote,
  liveGates, liveExcludedLines, liveExcludedSummary, LIVE_GETONLY_ENV,
  liveRouteExamples, liveStepExamples,
  liveEntity, liveIdentity, liveRepeatsId, liveLoadComparesId, liveUnrouted,
} from '@voxgig/sdkgen'


import { kotlinString } from './utility_kotlin'

import { LANG, kotlinAccessor } from './Language_kotlin'


const lit = (text: any): string => stringLiteral(LANG, String(text))


// Convert snake_case to camelCase for Kotlin variable names.
function kvar(name: string): string {
  return name.replace(/_([a-z0-9])/g, (_: any, c: string) => c.toUpperCase())
}


type GenCtx = {
  model: Model
  entity: ModelEntity
  kotlinpackage: string
  flow: ModelEntityFlow
  PROJUPPER: string
  accessor: string
}

type OpGen = (ctx: GenCtx, step: ModelEntityFlowStep, index: number) => void


// The live prologue of a flow built from offline fixtures: blocked without
// the ids it binds, a create-less load reading the first listed record, and
// a lenient run observing its checks rather than failing on them.
function liveFlowGate(entity: any, needs: any, identity: any, entidEnv: string, accessor: string,
  strict: boolean, hasSteps: boolean): string {
  let out = ''
  for (const [k, ex] of needs.examples || []) {
    out += `    if (setup.live && (setup.syntheticOnly || setup.idmap?.get(${lit(k)}) == null)) {
      setup.idmap?.put(${lit(k)}, ${kotlinIdLit(ex)})
    }
`
  }
  if (0 < needs.keys.length) {
    out += `    if (setup.live) {
      for (liveKey in arrayOf<String>(${needs.keys.map((k: string) => lit(k)).join(', ')})) {
        if (setup.syntheticOnly || setup.idmap?.get(liveKey) == null) {
          RunnerSupport.liveMiss(LIVE_STRICT, "Live entity test blocked: needs " + liveKey + " via ${entidEnv}")
        }
      }
    }
`
  }
  if (null != needs.blocked) {
    out += `    if (setup.live) {
      RunnerSupport.liveMiss(LIVE_STRICT, "Live entity test blocked: " + ${lit(needs.blocked)})
    }
`
  }
  if (!hasSteps) {
    return out
  }
  out += '    val client = setup.client\n'
  if (null != needs.record) {
    const id = `setup.idmap?.get(${lit(needs.record)})`
    out += `    if (setup.live) {
      RunnerSupport.liveExisting(setup.data!!, LIVE_STRICT, ${lit(entity.name)},
        ${lit(identity.field)}, ${id}) {
        listOf(linkedMapOf<String, Any?>("id" to ${id}))
      }
    }
`
  }
  if (null != needs.discover) {
    const match = 'linkedMapOf<String, Any?>(' + Object.entries(needs.discover)
      .map(([k, v]: any) => `${lit(k)} to setup.idmap?.get(${lit(v)})`)
      .concat(liveRouteExamples(entity, 'list', Object.keys(needs.discover))
        .map(([k, ex]) => `${lit(k)} to ${kotlinLit(ex)}`)).join(', ') + ')'
    const omit = needs.unrouted || []
    const given = `if (setup.syntheticOnly) null else setup.idmap?.get(${lit(identity.key)})`
    out += `    if (setup.live) {
      val liveId: Any? = ${undefined === identity.ex ? given : `(${given}) ?: ${kotlinIdLit(identity.ex)}`}
${0 === omit.length ? '' : `      val liveMatch = ${match}
${liveOmit(omit, 'liveMatch', '      ')}`}      RunnerSupport.livePace()
      RunnerSupport.liveExisting(setup.data!!, LIVE_STRICT, ${lit(entity.name)},
        ${lit(identity.field)}, liveId) {
        client.${accessor}(null).list(${0 === omit.length ? match : 'liveMatch'}, null)
      }
    }
`
  }
  if (!strict) {
    out += '    try {\n'
  }
  return out + '\n'
}


const TestEntity = cmp(function TestEntity(props: any) {
  const ctx$ = props.ctx$
  const model: Model = ctx$.model

  const target = props.target
  const entity: ModelEntity = liveEntity(ctx$, props.entity)
  const kotlinpackage: string = props.kotlinpackage

  const basicflow: ModelEntityFlow | undefined =
    getModelPath(model, `main.${KIT}.flow.Basic${nom(entity, 'Name')}Flow`, { required: false })
  const fileflow: any =
    getModelPath(model, `main.${KIT}.flow.File${nom(entity, 'Name')}Flow`, { required: false })
  const dobasic = null != basicflow && true === basicflow.active
  const dofile = null != fileflow && true === fileflow.active && 'file' === fileflow.kind &&
    (null == (entity as any).session || false === (entity as any).session.active)
  if (!dobasic && !dofile) {
    return
  }
  const setupflow: ModelEntityFlow = dobasic ? basicflow as ModelEntityFlow : fileflow

  const ENVVAR = fact(model.main[KIT], 'env')
  const PROJUPPER = ENVVAR.prefix
  const entidEnvVar = ENVVAR.entid[entity.name]

  const SDK = model.const.Name + 'SDK'
  const accessor = kotlinAccessor(entity.name)

  const authActive = isAuthActive(model)
  const authSecret = authActive && fact(model.main[KIT], 'auth').secret
  const svars = fact(model.main[KIT], 'server')
  const serverEnvEntry = svars.map((v: any) =>
    `      envm[${kotlinLit(ENVVAR.server[v.name])}] = ${kotlinLit(v.dflt)}\n`).join('')
  const serverLiveField = 0 === svars.length ? '' :
    '        RunnerSupport.place(liveOpts, ' +
      kotlinLit(optionPath(model, 'server.variable') ?? 'server.variable') + ', linkedMapOf<String, Any?>(' +
      svars.map((v: any) => kotlinLit(v.name) + ' to env[' + kotlinLit(ENVVAR.server[v.name]) + ']')
        .join(', ') + '))\n'

  const idnames = [...new Set([...buildIdNames(entity, setupflow),
    ...(dofile ? buildIdNames(entity, fileflow) : [])])]

  const allSteps = Object.values(flowSteps(setupflow)) as any[]
  const updateData = Object.entries(Object.assign({}, ...allSteps
    .filter((s: any) => 'update' === s.o || 'patch' === s.o).map((s: any) => s.d || {})))
    .filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
  const aliases = updateData.map(([k, v]: any) => [k, v])

  const genCtx: GenCtx = { model, entity, kotlinpackage, flow: setupflow, PROJUPPER, accessor }

  const strict = liveStrict(model, target.name)

  const stepOps = Array.from(new Set(
    (allSteps as any[]).map((s: any) => s.o).filter(Boolean)))

  File({ name: entity.Name + 'EntityTest.' + target.ext }, () => {

    Content(`package ${kotlinpackage}.sdktest

import java.nio.file.Files
import java.nio.file.Paths

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Assumptions
import org.junit.jupiter.api.Test

import ${kotlinpackage}.core.Config
import ${kotlinpackage}.core.Context
import ${kotlinpackage}.core.Helpers
import ${kotlinpackage}.core.SdkEntity
import ${kotlinpackage}.core.SdkError
import ${kotlinpackage}.core.${SDK}
import ${kotlinpackage}.feature.BaseFeature
import ${kotlinpackage}.utility.Json
import ${kotlinpackage}.utility.struct.Struct

@Suppress("UNCHECKED_CAST", "UNUSED_VARIABLE", "UNUSED_VALUE")
class ${entity.Name}EntityTest {

${liveStrictNote(strict, '//', '  ')}
  private val LIVE_STRICT = ${strict}

  @Test
  fun instance() {
    val testsdk = ${SDK}.testSDK()
    val ent = testsdk.${accessor}(null)
    assertNotNull(ent, "expected non-null ${entity.name} entity")
  }
${dofile ? fileFlowTest(model, entity, fileflow, kotlinpackage, accessor, ENVVAR) : ''}`)

    if (dobasic) {
    Content(`
  @Test
  fun basic() {
    val setup = ${accessor}BasicSetup(null)
    // Per-op sdk-test-control.json skip.
    val mode = if (setup.live) "live" else "unit"
    for (op in arrayOf<String>(${stepOps.map(o => `${lit(o)}`).join(', ')})) {
      val reason = RunnerSupport.skipReason("entityOp", "${entity.name}.\$op", mode)
      Assumptions.assumeTrue(
        reason == null,
        if (reason == null || "" == reason) "skipped via sdk-test-control.json" else reason,
      )
    }
`)

    const flowBody = (flow: any) => {
      const steps = flowSteps(flow) as any[]
      Content(liveFlowGate(entity, liveFlowNeeds(entity, flow), liveIdentity(entity, flow), entidEnvVar,
        accessor, strict, steps.length > 0))

      const flowHasCreate = steps.some((s: any) => s.o === 'create')
      if (!flowHasCreate) {
        const preambleRef = entity.name + '_ref01'
        const preambleVar = kvar(preambleRef)
        Content(`    // Bootstrap entity data from existing test data (no create step in flow).
    val ${preambleVar}DataRaw = Struct.items(Helpers.toMapAny(
        Struct.getpath(setup.data, "existing.${entity.name}")))
    val ${preambleVar}Data: MutableMap<String, Any?> = if (${preambleVar}DataRaw.isEmpty())
        linkedMapOf() else (Helpers.toMapAny(${preambleVar}DataRaw[0][1]) ?: linkedMapOf())

`)
      }

      each(steps, (step: any, index: any) => {
        const opgen: OpGen = GENERATE_OP[step.o]
        if (opgen) {
          Content(LIVE_PACE)
          opgen({ ...genCtx, flow }, step, index)
          Content('\n')
        }
      })

      Content(strict || 0 === steps.length ? '' : `    } catch (err: Throwable) {
      RunnerSupport.liveObserve(err, setup.live, LIVE_STRICT)
    }
`)
    }

    for (const { getOnly, plan, runs } of liveGates(entity, basicflow as ModelEntityFlow)) {
      Content(`    if (setup.live${getOnly ? ` && "TRUE" == System.getenv(${kotlinLit(LIVE_GETONLY_ENV)})` : ''}) {
${liveExcludedLines(plan).map((line) => '      println(' + kotlinLit(line) + ')\n').join('')}`)
      if (!runs) {
        Content(`      Assumptions.assumeTrue(false, ${kotlinLit(liveExcludedSummary(plan))})
      return
    }

`)
      }
      else {
        flowBody(plan.flow)
        Content(`      return
    }

`)
      }
    }

    flowBody(basicflow as ModelEntityFlow)

    Content(`  }

`)
    }

    // The stream test lists with no match, so a bare call must reach a route.
    const flowHasList = dobasic && allSteps.some((s: any) => s.o === 'list') &&
      opReachable((entity.op as any)?.list, [])
    if (flowHasList) {
      Content(`  @Test
  fun stream() {
    val streamingActive = linkedMapOf<String, Any?>(
      "feature" to linkedMapOf<String, Any?>(
        "streaming" to linkedMapOf<String, Any?>("active" to true),
      ),
    )
    val setup = ${accessor}BasicSetup(if (hasFeature("streaming")) streamingActive else null)
    Assumptions.assumeFalse(
      setup.live,
      "stream test streams the seeded fixture data (unit mode only)",
    )

    val ent = setup.client.${accessor}(null)
    val match = linkedMapOf<String, Any?>()

    // Materialised list result for the same op.
    val listedResult = ent.list(match, null)
    val listed = (listedResult as? List<Any?>) ?: emptyList<Any?>()

    // stream("list") yields items via the streaming feature's iterator.
    val streamed = ent.stream("list", match, null).toList()
    assertTrue(streamed.size > 0, "expected stream to yield items")
    assertEquals(listed.size, streamed.size, "expected stream to match list count")

    // Fallback: with streaming inactive, stream still yields the materialised
    // items.
    val setup2 = ${accessor}BasicSetup(null)
    val ent2 = setup2.client.${accessor}(null)
    val streamed2 = ent2.stream("list", match, null).toList()
    assertEquals(listed.size, streamed2.size, "expected fallback stream to match list")
  }

`)
    }

    if (dobasic) {
      Content(failureTests(SDK, props.entity, accessor))
    }
    Content(routeTest(SDK, entity, accessor))
    Content(directRouteTest(SDK, model, entity))

    // Setup function (companion object).
    Content(`  companion object {
    fun ${accessor}BasicSetup(extra: MutableMap<String, Any?>?): RunnerSupport.EntityTestSetup {
      RunnerSupport.loadEnvLocal()
      // Where the project starts rbac or validate: this caller holds every permission, and its new record names no id.
      val held = extra ?: linkedMapOf<String, Any?>("feature" to linkedMapOf<String, Any?>(
        "rbac" to linkedMapOf<String, Any?>("permissions" to mutableListOf<Any?>("*")),
        "validate" to linkedMapOf<String, Any?>("active" to false)))

      val entityData: MutableMap<String, Any?>
      try {
        val entityDataSource = Files.readString(Paths.get(
            ${lit(ctx$.stdrep.SDKREL)}, ".sdk", "test", "entity", ${lit(entity.name)}, "${entity.Name}TestData.json"))
        entityData = Helpers.toMapAny(Json.parse(entityDataSource)) ?: linkedMapOf()
      } catch (e: Exception) {
        throw AssertionError("failed to read ${entity.name} test data: " + e.message, e)
      }
${fixtureIdentity(entity)}
      val options = linkedMapOf<String, Any?>()
      options["entity"] = entityData["existing"]

      var client = ${SDK}.testSDK(options, RunnerSupport.atPath(held))

      // Generate idmap via transform, matching TS pattern.
      val idnames = mutableListOf<Any?>()
`)

    for (const n of idnames) {
      Content(`      idnames.add(${lit(n)})
`)
    }

    Content(`      val idmap = Struct.transform(idnames, Json.parse(
          "{\\"\`\\$PACK\`\\": [\\"\\", {" +
          "\\"\`\\$KEY\`\\": \\"\`\\$COPY\`\\"," +
          "\\"\`\\$VAL\`\\": [\\"\`\\$FORMAT\`\\", \\"upper\\", \\"\`\\$COPY\`\\"]" +
          "}]}"))

      // Whether *_ENTID supplied the idmap, read before envOverride consumes it.
      val entidEnvRaw = RunnerSupport.getenv(${lit(entidEnvVar)})
      val idmapOverridden = entidEnvRaw != null && entidEnvRaw.trim().startsWith("{")

      val envm = linkedMapOf<String, Any?>()
      envm[${lit(entidEnvVar)}] = idmap
      envm[${lit(ENVVAR.live)}] = "FALSE"
      envm["${PROJUPPER}_TEST_EXPLAIN"] = "FALSE"
${authActive ? `      envm[${lit(ENVVAR.apikey)}] = ""\n` : ''}${authSecret ? `      envm[${lit(ENVVAR.secret)}] = ""\n` : ''}${serverEnvEntry}      val env = RunnerSupport.envOverride(envm)

      var idmapResolved = Helpers.toMapAny(env[${lit(entidEnvVar)}])
      if (idmapResolved == null) {
        idmapResolved = Helpers.toMapAny(idmap) ?: linkedMapOf()
      }
`)

    for (const [key, val] of aliases) {
      Content(`      // Add ${key} alias for update test.
      if (idmapResolved[${lit(key)}] == null) {
        idmapResolved[${lit(key)}] = idmapResolved[${lit(val)}]
      }
`)
    }

    Content(`
      val live = "TRUE" == env[${lit(ENVVAR.live)}]
      if (live) {
        // sdk-test-control.json's test.client.options seeds the live
        // client; the generated fields below overwrite anything they name.
        val liveOpts = RunnerSupport.liveClientOptions()
${authActive ? `        liveOpts.putAll(RunnerSupport.credential(env[${lit(ENVVAR.apikey)}]${authSecret ? `, env[${lit(ENVVAR.secret)}]` : ''}))\n` : ''}${serverLiveField}        // An empty map, not null: merge answers null when its last entry is null.
        val mergedOpts = Struct.merge(Struct.jt(liveOpts, held))
        client = ${SDK}(Helpers.toMapAny(mergedOpts)?.let { RunnerSupport.atPath(it) })
      }

      val setup = RunnerSupport.EntityTestSetup()
      setup.client = client
      setup.data = entityData
      setup.idmap = idmapResolved
      setup.env = env
      setup.explain = "TRUE" == env["${PROJUPPER}_TEST_EXPLAIN"]
      setup.live = live
      setup.syntheticOnly = live && !idmapOverridden
      setup.now = System.currentTimeMillis()
      return setup
    }
  }
}
`)
  })
})


const generateCreate: OpGen = (ctx, step, index) => {
  const { entity, flow, accessor } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = kvar(step.i.entvar ?? ref + '_ent')
  const datavar = kvar(step.i.datavar ?? (ref + '_data' + (step.i.suffix ?? '')))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  const hasDatvar = priorSteps.some((s: any) => {
    if ('create' === s.o) {
      const priorRef = s.i.ref ?? entity.name + '_ref01'
      const priorDatvar = kvar(s.i.datavar ?? (priorRef + '_data' + (s.i.suffix ?? '')))
      return priorDatvar === datavar
    }
    return false
  })

  Content(`    // CREATE
`)
  if (needsEnt) {
    Content(`    val ${entvar} = client.${accessor}(null)
`)
  }

  const decl = hasDatvar ? '' : 'var '
  Content(`    ${decl}${datavar}: MutableMap<String, Any?> = (Helpers.toMapAny(Struct.getprop(
        Struct.getpath(setup.data, "new.${entity.name}"), ${lit(ref)})) ?: linkedMapOf())
`)

  const matchEntries = getMatchEntries(step)
  for (const [key, val] of matchEntries) {
    Content(`    ${datavar}[${lit(key)}] = setup.idmap!![${lit(val)}]
`)
  }

  Content(`
    val ${datavar}Result = ${entvar}.create(${datavar}, null)
    ${datavar} = Helpers.toMapAny(if (${datavar}Result is SdkEntity) ${datavar}Result.data() else ${datavar}Result) ?: linkedMapOf()
    assertNotNull(${datavar}, "expected create result to be a map")
`)
  if (null != ctx.entity.id) {
    Content(`    assertNotNull(${datavar}[${rid(ctx.entity)}], "expected created entity to have an id")
`)
  }
}


const generateList: OpGen = (ctx, step, index) => {
  const { entity, flow, accessor } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = kvar(step.i.entvar ?? ref + '_ent')
  const matchvar = kvar(step.i.matchvar ?? (ref + '_match' + (step.i.suffix ?? '')))
  const listvar = kvar(step.i.listvar ?? (ref + '_list' + (step.i.suffix ?? '')))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  Content(`    // LIST
`)
  if (needsEnt) {
    Content(`    val ${entvar} = client.${accessor}(null)
`)
  }

  const matchEntries = getMatchEntries(step)
  Content(`    val ${matchvar} = linkedMapOf<String, Any?>()
`)
  for (const [key, val] of matchEntries) {
    Content(`    ${matchvar}[${lit(key)}] = setup.idmap!![${lit(val)}]
`)
  }
  Content(liveFill(entity, step, matchvar, flow))

  const allSteps = Object.values(flowSteps(flow)) as any[]
  const listvarUsed = !!step.v?.some((v: any) => {
    if ('ItemExists' !== v.apply && 'ItemNotExists' !== v.apply) return false
    const validRef = v.def?.ref
    return validRef && allSteps.some((s: any) => 'create' === s.o &&
      ((s.i.ref ?? entity.name + '_ref01') === validRef))
  })

  Content(`
    val ${listvar}Result = ${entvar}.list(${matchvar}, null)
    assertTrue(${listvar}Result is List<*>,
        "expected list result to be an array, got " + ${listvar}Result)
`)
  if (listvarUsed) {
    Content(`    val ${listvar} = ${listvar}Result as List<Any?>
`)
  }

  if (step.v) {
    for (const validator of step.v) {
      const validRef = validator.def?.ref
      const hasRefData = validRef && allSteps.some((s: any) => 'create' === s.o &&
        ((s.i.ref ?? entity.name + '_ref01') === validRef))

      if ('ItemExists' === validator.apply && hasRefData) {
        const refDataVar = kvar(validRef + '_data')
        Content(`
    val foundItem = Struct.select(
        RunnerSupport.entityListToData(${listvar}),
        Struct.jm(${rid(entity)}, ${refDataVar}[${rid(entity)}]))
    assertFalse(Struct.isempty(foundItem), "expected to find created entity in list")
`)
      } else if ('ItemNotExists' === validator.apply && hasRefData) {
        const refDataVar = kvar(validRef + '_data')
        Content(`
    val notFoundItem = Struct.select(
        RunnerSupport.entityListToData(${listvar}),
        Struct.jm(${rid(entity)}, ${refDataVar}[${rid(entity)}]))
    assertTrue(Struct.isempty(notFoundItem), "expected removed entity to not be in list")
`)
      }
    }
  }
}


const generateUpdate: OpGen = (ctx, step, index) => {
  const { entity, flow, accessor } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = kvar(step.i.entvar ?? ref + '_ent')
  const datavar = kvar(step.i.datavar ?? (ref + '_data' + (step.i.suffix ?? '')))
  const resdatavar = kvar(step.i.resdatavar ?? (ref + '_resdata' + (step.i.suffix ?? '')))
  const markdefvar = kvar(step.i.markdefvar ?? (ref + '_markdef' + (step.i.suffix ?? '')))
  const srcdatavar = kvar(step.i.srcdatavar ?? (ref + '_data' + (step.i.suffix ?? '')))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  const hasEntIdU = null != entity.id

  Content(`    // ${step.o.toUpperCase()}
`)
  if (needsEnt) {
    Content(`    val ${entvar} = client.${accessor}(null)
`)
  }
  Content(`    val ${datavar}Up = linkedMapOf<String, Any?>()
`)
  if (hasEntIdU) {
    Content(`    ${datavar}Up["id"] = ${srcdatavar}[${rid(entity)}]
`)
  }

  if (step.d) {
    const dataEntries = Object.entries(step.d).filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
    for (const [key] of dataEntries) {
      Content(`    ${datavar}Up[${lit(key)}] = setup.idmap!![${lit(key)}]
`)
    }
  }
  Content(parentMatch(step, `${datavar}Up`, entity, hasEntIdU ? srcdatavar : undefined))

  if (step.s) {
    for (const spec of step.s) {
      if ('TextFieldMark' === spec.apply && null != step.i.textfield) {
        const fieldname = step.i.textfield
        const fieldvalue = spec.def?.mark ?? `Mark01-${ref}`
        Content(`
    val ${markdefvar}Name = ${lit(fieldname)}
    val ${markdefvar}Value = "${fieldvalue}_" + setup.now
    ${datavar}Up[${markdefvar}Name] = ${markdefvar}Value
`)
      }
    }
  }

  Content(`
    val ${resdatavar}Result = ${entvar}.${step.o}(${datavar}Up, null)
    val ${resdatavar} = Helpers.toMapAny(if (${resdatavar}Result is SdkEntity) ${resdatavar}Result.data() else ${resdatavar}Result) ?: linkedMapOf()
    assertNotNull(${resdatavar}, "expected ${step.o} result to be a map")
`)
  if (hasEntIdU) {
    Content(sameId(liveRepeatsId(entity), `${resdatavar}[${rid(entity)}]`, `${datavar}Up["id"]`,
      'expected ' + step.o + ' result id to match'))
  }

  if (step.s) {
    for (const spec of step.s) {
      if ('TextFieldMark' === spec.apply && null != step.i.textfield) {
        Content(`    assertEquals(${markdefvar}Value, ${resdatavar}[${markdefvar}Name],
        "expected " + ${markdefvar}Name + " to be updated")
`)
      }
    }
  }
}


const generateLoad: OpGen = (ctx, step, index) => {
  const { entity, flow, accessor } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = kvar(step.i.entvar ?? ref + '_ent')
  const matchvar = kvar(step.i.matchvar ?? (ref + '_match' + (step.i.suffix ?? '')))
  const datavar = kvar(step.i.datavar ?? (ref + '_data' + (step.i.suffix ?? '')))
  const srcdatavar = kvar(step.i.srcdatavar ?? (ref + '_data' + (step.i.suffix ?? '')))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const hasEntVar = priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  const flowHasCreate = Object.values(flowSteps(flow)).some((s: any) => (s as any).o === 'create')
  const preambleRef = entity.name + '_ref01'
  const hasSrcData = (!flowHasCreate && srcdatavar === kvar(preambleRef + '_data')) ||
    priorSteps.some((s: any) => {
      if ('create' === s.o) {
        const priorRef = s.i.ref ?? entity.name + '_ref01'
        const priorDatvar = kvar(s.i.datavar ?? (priorRef + '_data' + (s.i.suffix ?? '')))
        return priorDatvar === srcdatavar
      }
      return false
    })

  const hasEntId = null != entity.id

  Content(`    // LOAD
`)
  if (!hasEntVar) {
    Content(`    val ${entvar} = client.${accessor}(null)
`)
  }
  if (!hasSrcData && (hasEntId || flowLoadReadsRecord(entity, step))) {
    Content(`    val ${srcdatavar}Raw = Struct.items(Helpers.toMapAny(
        Struct.getpath(setup.data, "existing.${entity.name}")))
    val ${srcdatavar}: MutableMap<String, Any?> = if (${srcdatavar}Raw.isEmpty())
        linkedMapOf() else (Helpers.toMapAny(${srcdatavar}Raw[0][1]) ?: linkedMapOf())
`)
  }
  Content(`    val ${matchvar} = linkedMapOf<String, Any?>()
`)
  if (hasEntId) {
    Content(`    ${matchvar}["id"] = ${srcdatavar}[${rid(entity)}]
${loadMatch(entity, step, matchvar, srcdatavar)}${liveFill(entity, step, matchvar, flow)}    val ${datavar}Loaded = ${entvar}.load(${matchvar}, null)
    val ${datavar}LoadResult = Helpers.toMapAny(if (${datavar}Loaded is SdkEntity) ${datavar}Loaded.data() else ${datavar}Loaded) ?: linkedMapOf()
    assertNotNull(${datavar}LoadResult, "expected load result to be a map")
${sameId(liveLoadComparesId(entity, flow), `${datavar}LoadResult[${rid(entity)}]`, `${srcdatavar}[${rid(entity)}]`,
  'expected load result id to match')}`)
  } else {
    Content(`${loadMatch(entity, step, matchvar, srcdatavar)}${liveFill(entity, step, matchvar, flow)}    val ${datavar}Loaded = ${entvar}.load(${matchvar}, null)
    assertNotNull(${datavar}Loaded, "expected load result to be non-null")
`)
  }
}


const generateRemove: OpGen = (ctx, step, index) => {
  const { entity, flow, accessor } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = kvar(step.i.entvar ?? ref + '_ent')
  const matchvar = kvar(step.i.matchvar ?? (ref + '_match' + (step.i.suffix ?? '')))
  const srcdatavar = kvar(step.i.srcdatavar ?? (ref + '_data'))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  Content(`    // REMOVE
`)
  if (needsEnt) {
    Content(`    val ${entvar} = client.${accessor}(null)
`)
  }
  Content(`    val ${matchvar} = linkedMapOf<String, Any?>()
    ${matchvar}["id"] = ${srcdatavar}[${rid(entity)}]
${parentMatch(step, matchvar, entity, srcdatavar)}`)
  const checked = flowRemoveChecked(entity, step)
  if (checked) {
    Content(`    if (!setup.live) {
      assertTrue(RunnerSupport.liveSameId(Helpers.toMapAny((${entvar}.load(${matchvar}, null) as SdkEntity).data())?.get(${rid(entity)}), ${srcdatavar}[${rid(entity)}]), "the record loads before remove")
    }
`)
  }
  Content(`    ${entvar}.remove(${matchvar}, null)
`)
  if (checked) {
    Content(`    if (!setup.live) {
      val ${matchvar}Gone = try {
        ${entvar}.load(${matchvar}, null)
        false
      } catch (err: RuntimeException) {
        err is SdkError && err.notFound
      }
      assertTrue(${matchvar}Gone, "the removed record must not load")
    }
`)
  }
}


// The record field the entity's identity is read from, as a Kotlin string.
function rid(entity: any): string {
  return lit(entityRecordIdField(entity))
}


const LIVE_PACE = `    if (setup.live) {
      RunnerSupport.livePace()
    }
`


// A result's identity matches the one asked for, live only as the live
// entity harness compares it.
function sameId(compares: boolean, result: string, expected: string, message: string): string {
  const check = `assertTrue(RunnerSupport.liveSameId(${result}, ${expected}), ${lit(message)})`
  return !compares ? `    if (!setup.live) {
      ${check}
    }
` : `    ${check}
`
}


// The fixture keeps each record's key in `id`; an entity keeping its identity
// in another field reads the key from there too.
function fixtureIdentity(entity: any): string {
  const field = entityRecordIdField(entity)
  return 'id' === field ? '' : `
      ((entityData["existing"] as? Map<*, *>)?.get(${lit(entity.name)}) as? Map<*, *>)?.values?.forEach { fixtureRec ->
        @Suppress("UNCHECKED_CAST")
        val fixtureRecMap = fixtureRec as? MutableMap<String, Any?>
        if (fixtureRecMap != null && fixtureRecMap["id"] != null) {
          fixtureRecMap[${lit(field)}] = fixtureRecMap["id"]
        }
      }
`
}


// A child's route names its parents, and an entity no earlier step has
// filled knows none of them, so the call itself gives each parent id. A live
// ENTID may key a parent by its field name, the fixture by its own name.
function kotlinLit(value: any): string {
  if ('string' === typeof value) return JSON.stringify(value).replace(/\$/g, '\\$')
  return Number.isInteger(value) && Math.abs(value) > 2147483647 ? value + 'L' : String(value)
}


// A whole number as Json.parse decodes one, so an example equals a record's id.
function kotlinIdLit(value: any): string {
  return Number.isSafeInteger(value) ? value + 'L' : kotlinLit(value)
}


// A live step sends each example its route requires and the step leaves unbound.
function liveFill(entity: any, step: any, matchvar: string, flow: any): string {
  const fills = liveStepExamples(entity, step, flow)
  const omit = liveUnrouted(entity, step, flow)
  return 0 === fills.length + omit.length ? '' : `    if (setup.live) {
${fills.map(([k, ex]) => `      ${matchvar}[${lit(k)}] = ${kotlinLit(ex)}\n`).join('')}${liveOmit(omit, matchvar, '      ')}    }
`
}


// A binding the live route does not take is sent only as *_ENTID gives it.
function liveOmit(omit: [string, string][], matchvar: string, indent: string): string {
  return omit.map(([name, key]) => `${indent}if (setup.syntheticOnly || setup.idmap?.get(${lit(key)}) == null) {
${indent}  ${matchvar}.remove(${lit(name)})
${indent}}
`).join('')
}


function parentMatch(step: any, matchvar: string, entity?: any, srcdatavar?: string): string {
  const own = null == srcdatavar ? [] : flowOwnIdParams(entity, step)
  return Object.entries(step.m || {})
    .filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
    .map(([key, val]: any) => own.includes(key) ?
      `    ${matchvar}[${lit(key)}] = ${srcdatavar}[${lit(key)}] ?: ${srcdatavar}[${rid(entity)}]
` : `    ${matchvar}[${lit(key)}] = setup.idmap?.get(${lit(key)}) ?: setup.idmap?.get(${lit(val)})
`).join('')
}


// A load of a known record fills its route from that record, and from the
// step's binding where the record holds no scalar for it. A record only the
// fixture holds replaces the step's binding offline.
function loadMatch(entity: any, step: any, matchvar: string, srcdatavar: string): string {
  const route = flowLoadRoute(entity, step)
  if (null == route) {
    return parentMatch(step, matchvar, entity, null == entity.id ? undefined : srcdatavar)
  }
  if (route.offline) {
    const own = route.args.filter((arg) => null != arg.field)
    return parentMatch(step, matchvar) + (0 === own.length ? '' : `    if (!setup.live) {
${own.map((arg, i) => `      val own${i} = ${srcdatavar}[${lit(arg.field)}]
      if (own${i} is String || own${i} is Number || own${i} is Boolean) {
        ${matchvar}[${lit(arg.name)}] = own${i}
      }
`).join('')}    }
`)
  }
  return route.args.map((arg) => {
    const bound = arg.idmap.map((key) => `setup.idmap?.get(${lit(key)})`).join(' ?: ')
    return `    ${matchvar}[${lit(arg.name)}] = ${null == arg.field ? bound :
      `${srcdatavar}[${lit(arg.field)}].let { if (it is String || it is Number || it is Boolean) it else ${bound} }`}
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


// The entity's file flow: each step moves content the model describes by
// size and seed, through the slot's handle, a binary field, or the raw body,
// and a read compares with what the flow wrote. Steps switched off are left
// out, as in a basic flow, and a write among them is named.
function fileFlowTest(model: any, entity: any, flow: any, pkg: string, accessor: string,
  ENVVAR: any): string {
  const cls = pkg + '.entity.' + entityClassName(entity, entityCollection(model))
  const steps: any[] = (flowSteps(flow) as any[]).filter((step: any) => false !== step.a)
  const writes = steps.some((step: any) => 'create' === step.o ||
    (step.f || []).some((file: any) => 'put' === file.dir))
  const ops = [...new Set(steps.map((step: any) => step.o))]
  const created = steps.some((step: any) => 'create' === step.o)
  const idfield = entityRecordIdField(entity)
  const lit = (v: any) => JSON.stringify(v).replace(/\$/g, '\\$')
  const content = (file: any) =>
    `RunnerSupport.fileContent(${lit(file.content)}, ${Number(file.size)}, ${Number(file.seed)})`
  const source = (file: any) => 'bytes' === file.content ?
    `client.binary.bytes(${content(file)} as ByteArray)` : `${content(file)} as String`
  const handle = (file: any) => '' === (file.action ?? '') ? 'binary()' :
    `binary(${lit(file.action)})`
  const action = (file: any) => '' === (file.action ?? '') ? '' : `, "\\$action" to ${lit(file.action)}`

  const lines: string[] = []
  for (const step of steps) {
    const files: any[] = step.f || []
    const suffix = kvar('x' + (step.i?.suffix ?? '')).slice(1)
    const match = 'linkedMapOf<String, Any?>(' + Object.entries(step.m || {})
      .filter(([k]) => !k.endsWith('$'))
      .map(([k, v]) => lit(k) + ' to ' + ('id' === k && created ? `record[${lit(idfield)}]` :
        '*' === v ? lit(v) : `(setup.idmap?.get(${lit(v)}) ?: setup.idmap?.get(${lit(k)}))`))
      .join(', ') + ')'
    const merged = (extra: string) => `(${match} + linkedMapOf<String, Any?>(${extra})).toMutableMap()`

    lines.push(`
    // ${step.o.toUpperCase()}${0 < files.length ? ': ' + files.map((f) =>
      f.via + ' ' + (f.field ?? (f.action || '(own)')) + ' ' + f.dir).join(', ') : ''}`)

    if ('create' === step.o) {
      const create = 'create' + suffix
      lines.push(`    val ${create} = LinkedHashMap(Helpers.toMapAny(Struct.getprop(
      Struct.getpath(setup.data, ${lit('new.' + entity.name)}), ${lit(step.i?.ref ?? entity.name + '_ref01')}))
      ?: linkedMapOf<String, Any?>())`)
      for (const [k, v] of Object.entries(step.m || {})) {
        if (!k.endsWith('$')) lines.push(`    ${create}[${lit(k)}] = setup.idmap?.get(${lit(v)})`)
      }
      for (const file of files) {
        const key = 'field' === file.via ? file.field : '$body'
        lines.push(`    ${create}[${lit(key)}] = ${source(file)}`)
        if ('' !== (file.action ?? '')) lines.push(`    ${create}["\\$action"] = ${lit(file.action)}`)
      }
      lines.push(`    record.clear()
    record.putAll(Helpers.toMapAny((client.${accessor}(null).create(${create}, null) as SdkEntity).data())
      ?: linkedMapOf())
    assertNotNull(record[${lit(idfield)}], "expected the created record to have its identity")
    own.add(record["id"])
    moved += ${files.length}`)
      continue
    }

    if ('remove' === step.o) {
      lines.push(`    at(${match}).remove(${match}, null)`)
      continue
    }

    for (const file of files) {
      const got = 'got' + suffix
      if ('put' === file.dir && 'slot' === file.via) {
        lines.push(`    at(${match}).${handle(file)}.put(${source(file)})`)
      }
      else if ('put' === file.dir && 'text' === file.content) {
        lines.push(`    if (setup.live) {
      at(${match}).${step.o}(${merged(`"\\$body" to ${source(file)}${action(file)}`)}, null)
    }`)
      }
      else if ('put' === file.dir) {
        const key = 'field' === file.via ? file.field : '$body'
        lines.push(`    at(${match}).${step.o}(${merged(`${lit(key)} to ${source(file)}${action(file)}`)}, null)`)
      }
      else if ('slot' === file.via) {
        if (null == file.size) {
          lines.push(`    if (!setup.live) {
      fileSeed(client, setup.data, ${lit(entity.name)}, ${true === file.first ? 'null' : match + '["id"]'}, own,
        ${lit(file.action ?? '')})
    }`)
        }
        lines.push(`    val ${got} = at(${match}).${handle(file)}.bytes()`)
        lines.push(null == file.size ? `    assertTrue(0 < ${got}.size, "the read moved no byte")` :
          `    org.junit.jupiter.api.Assertions.assertArrayEquals(${content(file)} as ByteArray, ${got})
    assertEquals(${lit(fileContentDigest(file.content, file.size, file.seed))}, fileSha256(${got}))`)
      }
      else {
        lines.push(`    if (setup.live) {
      val ${got} = Helpers.toMapAny((at(${match}).load(${merged(action(file).replace(/^, /, ''))}, null) as SdkEntity).data())?.get("\\$body") as String?
      ${null == file.size ? `assertTrue(!${got}.isNullOrEmpty(), "the read moved no text")` :
          `assertEquals(${content(file)} as String, ${got})
      assertEquals(${lit(fileContentDigest(file.content, file.size, file.seed))},
        fileSha256((${got} ?: "").toByteArray(Charsets.ISO_8859_1)))`}
    }`)
      }
      // The mock keeps no text body: a text step runs live only.
      lines.push('text' === file.content ? `    if (setup.live) {
      moved++
    } else {
      offline++
    }` : '    moved++')
    }
  }

  return `
  // The ${flow.name}: each step moves content by the model's rule; a read
  // compares with what was written and with the model's own digest of it.
  @Test
  fun file() {
    val setup = ${accessor}BasicSetup(null)
    val fmode = if (setup.live) "live" else "unit"
    for (op in arrayOf<String>(${ops.map(lit).join(', ')})) {
      val reason = RunnerSupport.skipReason("entityOp", "${entity.name}.\$op", fmode)
      Assumptions.assumeTrue(
        reason == null,
        if (reason == null || "" == reason) "skipped via sdk-test-control.json" else reason,
      )
    }
${writes ? `    Assumptions.assumeFalse(setup.live && "TRUE" == System.getenv(${lit(LIVE_GETONLY_ENV)}),
      ${lit('GET-only live run: the ' + flow.name + ' flow writes')})
` : ''}${hasLiveScenarios(model) ? `    Assumptions.assumeFalse(setup.live, "Covered by live operation scenarios")
` : ''}    val client = setup.client
    val record = linkedMapOf<String, Any?>()
    val own = mutableListOf<Any?>()
    var moved = 0
    var offline = 0

    // Each step addresses its record afresh: a read of text replaces an entity's data.
    fun at(m: MutableMap<String, Any?>): ${cls} {
      val ent = client.${accessor}(null) as ${cls}
      ent.data((record + m).toMutableMap())
      ent.match(m)
      return ent
    }

    // The model's digest of what a read must return, independent of fileContent.
    fun fileSha256(data: ByteArray): String =
      java.util.HexFormat.of().formatHex(java.security.MessageDigest.getInstance("SHA-256").digest(data))
${lines.join('\n')}

${leftWrites(flow).map((text) => `    println(${lit('file: ' + flow.name + ' ' + text)})\n`).join('')}    println("file: ${flow.name} moved " + moved + " transfer(s), " + offline + " left to a live run")
  }

  // Offline, a read of content the flow did not write reads what the mock is seeded
  // with: under the record it names, or the first by key, and under each the flow made.
  private fun fileSeed(client: ${pkg}.core.${model.const.Name}SDK, data: Any?, entity: String, id: Any?,
      own: List<Any?>, slot: String) {
    val first = id ?: Struct.keysof(Struct.getpath(data, "existing." + entity)).firstOrNull()
    val held = linkedMapOf<String, Any?>()
    for (key in (own + first).filterNotNull()) {
      held[key.toString()] = linkedMapOf<String, Any?>((if ("" == slot) "\\$body" else slot) to
        RunnerSupport.fileContent("bytes", 64, 0))
    }
    for (feature in client.features) {
      if ("test" == feature.name) {
        feature.javaClass.getMethod("seedSlots", Any::class.java).invoke(feature,
          linkedMapOf<String, Any?>(entity to held))
      }
    }
  }
`
}


// A failed operation throws from a stream as it does from the operation: a
// transport failure, and a hook that rejects the call. A throwing hook fires
// PreUnexpected, under throw false too. The caller's ctrl stays its own. An
// invalid request fails with validate's own error, before it is sent.
function failureTests(SDK: string, entity: ModelEntity, accessor: string): string {
  const hasList = opReachable((entity.op as any)?.list, [])
  const bad = invalidRequest(entity)
  if (!hasList && null == bad) {
    return ''
  }

  let out = `  private fun hasFeature(name: String): Boolean {
    val fm = Helpers.toMapAny(Config.sharedConfig()["feature"])
    return fm != null && fm[name] != null
  }

`

  if (hasList) {
    out += `  class FailHook : BaseFeature("failhook", "0.0.1", true) {
    var unexpected = 0
    override fun preSpec(ctx: Context) { throw RuntimeException("${entity.name} hook failed") }
    override fun preUnexpected(ctx: Context) { unexpected++ }
  }

  @Test
  fun streamError() {
    val offline = linkedMapOf<String, Any?>("net" to linkedMapOf<String, Any?>("offline" to true))
    val err = assertThrows(RuntimeException::class.java) {
      ${SDK}.testSDK(offline, null).${accessor}(null).stream("list", null, null).toList()
    }
    assertTrue(err.message.orEmpty().contains("offline"), err.message)

    ${SDK}.testSDK(offline, null).${accessor}(null).stream("list", null,
      linkedMapOf<String, Any?>("ctrl" to linkedMapOf<String, Any?>("throw" to false))).toList()

    if (hasFeature("rbac")) {
      val denied = ${SDK}.testSDK(null, RunnerSupport.atPath(linkedMapOf<String, Any?>(
        "feature" to linkedMapOf<String, Any?>(
          "rbac" to linkedMapOf<String, Any?>("active" to true,
            "rules" to linkedMapOf<String, Any?>("${entity.name}.list" to "nobody"))))))
      val denyerr = assertThrows(SdkError::class.java) {
        denied.${accessor}(null).stream("list", null, null).toList()
      }
      assertEquals("rbac_denied", denyerr.code)
    }
  }

  @Test
  fun streamCtrl() {
    val explain = linkedMapOf<String, Any?>()
    val ctrl = linkedMapOf<String, Any?>("explain" to explain)
    ${SDK}.testSDK().${accessor}(null).stream("list", null,
      linkedMapOf<String, Any?>("ctrl" to ctrl)).toList()
    assertEquals(listOf("explain"), ctrl.keys.toList())
    assertTrue(explain === ctrl["explain"] && explain.isNotEmpty())
  }

  @Test
  fun unexpected() {
    val hook = FailHook()
    val client = RunnerSupport.extendedClient(linkedMapOf<String, Any?>(
      "feature" to linkedMapOf<String, Any?>("test" to linkedMapOf<String, Any?>("active" to true)),
      "extend" to mutableListOf<Any?>(hook)))

    val err = assertThrows(RuntimeException::class.java) {
      client.${accessor}(null).list(null, null)
    }
    assertTrue(err.message.orEmpty().contains("hook failed"), err.message)
    assertTrue(0 < hook.unexpected)

    val fired = hook.unexpected
    client.${accessor}(null).list(null, linkedMapOf<String, Any?>("throw" to false))
    assertTrue(fired < hook.unexpected)
  }

`
  }

  if (null != bad) {
    const args = Object.entries(bad.args)
      .map(([k, v]) => lit(k) + ' to ' + JSON.stringify(v)).join(', ')
    out += `  @Test
  fun validate() {
    Assumptions.assumeTrue(hasFeature("validate"), "feature not present in this SDK: validate")
    val client = ${SDK}.testSDK(null, RunnerSupport.atPath(linkedMapOf<String, Any?>(
      "feature" to linkedMapOf<String, Any?>(
        "validate" to linkedMapOf<String, Any?>("active" to true)))))
    val err = assertThrows(SdkError::class.java) {
      client.${accessor}(null).${bad.op}(linkedMapOf<String, Any?>(${args}), null)
    }
    assertEquals("validate_failed", err.code)
  }

`
  }

  return out
}


// A create's path parameters are given on the entity, in the data or by the client's
// params option; in the data alone where the rest of the call names another route's. A
// parameter may have a secret's name, so the URL is read with cleaning off.
function routeTest(SDK: string, entity: ModelEntity, accessor: string): string {
  const params = routeParams((entity.op as any)?.create)
  if (0 === params.length) {
    return ''
  }
  const { rest, rivals } = routeCall((entity.op as any)?.create)
  const literal = (args: { name: string, value: string | number }[]) => 'linkedMapOf<String, Any?>(' +
    args.map((p) => lit(p.name) + ' to ' + JSON.stringify(p.value)).join(', ') + ')'
  const open = 0 === rivals.length
  const alone = `create-route: ${entity.name}.create takes its route parameters from the data alone, ` +
    `as another route takes ${rivals.join(' and ')}`
  return `  @Test
  fun createRoute() {
    val clean = linkedMapOf<String, Any?>("active" to false)
    val client = ${SDK}.testSDK(null, RunnerSupport.atPath(linkedMapOf<String, Any?>("clean" to clean)))
${open ? `    val byOption = ${SDK}.testSDK(null, RunnerSupport.atPath(linkedMapOf<String, Any?>("clean" to clean,
      "params" to ${literal(params)}))).${accessor}(null)` :
      `    println(${lit(alone)})`}
    for ((ent, data) in listOf(client.${accessor}(null) to ${literal([...params, ...rest])}${open ? `,
        client.${accessor}(${literal(params)}) to ${literal(rest)}, byOption to ${literal(rest)}` : ''})) {
      val explain = linkedMapOf<String, Any?>()
      assertTrue(ent === ent.create(data, linkedMapOf<String, Any?>("explain" to explain)))
      val url = ((explain["fetchdef"] as Map<*, *>)["url"]).toString()
      for (v in ${literal(params)}.values) assertTrue(url.contains(v.toString()), url)
    }
  }

`
}


// A direct() call of the create's route, written as the API names its
// placeholders, takes them from the params option under the model's names.
function directRouteTest(SDK: string, model: Model, entity: ModelEntity): string {
  const path = routeDirectPath(model, (entity.op as any)?.create)
  if ('' === path) {
    return ''
  }
  const given = 'linkedMapOf<String, Any?>(' + routeParams((entity.op as any)?.create)
    .map((p) => kotlinString(p.name) + ' to ' + JSON.stringify(p.value)).join(', ') + ')'
  return `  @Test
  fun directRoute() {
    val given = ${given}
    val fetchdef = ${SDK}.testSDK(null, RunnerSupport.atPath(linkedMapOf<String, Any?>("params" to given)))
      .prepare(linkedMapOf<String, Any?>("path" to ${kotlinString(path)}, "method" to "GET"))
    val url = fetchdef["url"].toString()
    for (v in given.values) {
      assertTrue(url.contains(v.toString()), url)
    }
  }

`
}


export {
  TestEntity
}
