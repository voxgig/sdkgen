import { flowSteps, leftWrites, opReachable, invalidRequest, flowLoadRoute, flowLoadReadsRecord, fileContentDigest, entityClassName, entityCollection } from '@voxgig/sdkgen'
import { flowOwnIdParams, flowRemoveChecked } from '@voxgig/sdkgen'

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
  entityDataIdField,
  entityRecordIdField,
} from '@voxgig/sdkgen'


import { scalaVarName } from './utility_scala'
import { scalaAccessor } from './Language_scala'


type GenCtx = {
  model: Model
  entity: ModelEntity
  flow: ModelEntityFlow
  accessor: string
  ENTLOWER: string
}

type OpGen = (ctx: GenCtx, step: ModelEntityFlowStep, index: number) => void


const TestEntity = cmp(function TestEntity(props: any) {
  const ctx$ = props.ctx$
  const model: Model = ctx$.model

  const target = props.target
  const entity: ModelEntity = props.entity
  const scalapackage: string = props.scalapackage

  const EntityName = nom(entity, 'Name')

  const basicflow: ModelEntityFlow | undefined =
    getModelPath(model, `main.${KIT}.flow.Basic${EntityName}Flow`)
  const fileflow: any = getModelPath(model, `main.${KIT}.flow.File${EntityName}Flow`, { required: false })
  const hasBasic = null != basicflow && true === basicflow.active
  const hasFile = null != fileflow && true === fileflow.active && 'file' === fileflow.kind &&
    (null == (entity as any).session || false === (entity as any).session.active)
  if (!hasBasic && !hasFile) {
    return
  }

  const SDK = model.const.Name + 'SDK'
  const accessor = scalaAccessor(entity.name)
  const ENTLOWER = entity.name

  // Build the placeholder idmap (name -> UPPER(name)), matching the java
  // setup's Struct.transform(idnames, {upper}). Aliases from the update
  // step's data are pre-resolved so update ops fetch ancestor ids by name.
  const idnames = [...new Set([
    ...(hasBasic ? buildIdNames(entity, basicflow as any) : []),
    ...(hasFile ? buildIdNames(entity, fileflow) : []),
  ])]
  const idmapObj: Record<string, string> = {}
  for (const n of idnames) {
    idmapObj[n] = String(n).toUpperCase()
  }
  const allSteps = (hasBasic ? Object.values(flowSteps(basicflow as any)) : []) as any[]
  const updateData = Object.entries(Object.assign({}, ...allSteps
    .filter((s: any) => 'update' === s.o || 'patch' === s.o).map((s: any) => s.d || {})))
    .filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
  for (const [k, v] of updateData as any[]) {
    if (null == idmapObj[k] && null != idmapObj[v as string]) {
      idmapObj[k] = idmapObj[v as string]
    }
  }

  const genCtx: GenCtx = { model, entity, flow: basicflow as any, accessor, ENTLOWER }

  File({ name: EntityName + 'EntityTest.' + target.ext }, () => {

    Content(`// Generated basic-flow test for the ${ENTLOWER} entity (model-driven;
// mirrors the java TestEntity generator). A dependency-free scala-cli test
// object driven by SdkEntityTestMain. Runs against the in-memory test
// transport seeded with the shipped ${EntityName}TestData.json fixtures.

import java.util.{ArrayList, LinkedHashMap, List => JList, Map => JMap}

import ${scalapackage}.core.{Config, Context, Helpers, SdkEntity, SdkError, ${SDK}}
import ${scalapackage}.feature.BaseFeature
import ${scalapackage}.utility.struct.Struct

object ${EntityName}EntityTest {

  import SdkTestSupport.{B, I, jl, om}
${failureTests(SDK, entity, accessor)}
  def run(rep: SdkTestReport): Unit = {
    rep.scope("${ENTLOWER}.instance") {
      val testsdk = ${SDK}.testSDK()
      val ent = testsdk.${accessor}(null)
      rep.check("${ENTLOWER}.instance", ent != null, "expected non-null ${ENTLOWER} entity")
    }
${failureScopes(SDK, entity, accessor)}${hasFile ? `
    runFile(rep)
` : ''}`)

    if (hasBasic) {
    Content(`
    rep.scope("${ENTLOWER}.basic") {
${setupSource(ctx$, SDK, entity, EntityName, idmapObj)}`)

    Content(`      val now = System.currentTimeMillis()
`)
    }

    // Preamble bootstrap: a flow with no `create` step (e.g. a read-only
    // load/list entity) has nothing to declare the standard `<ref>_data` var
    // that a later load/update/remove reads its id from. Seed it from the
    // shipped "existing" fixtures here, mirroring the ts generator. Guarded on a
    // DATA id field — an entity that carries no id has no `.get("id")` to read.
    const flowHasCreate = allSteps.some((s: any) => s.o === 'create')
    const needsPreambleData = !flowHasCreate && (null != entityDataIdField(entity) ?
      allSteps.some((s: any) => ['load', 'update', 'patch', 'remove'].includes(s.o)) :
      allSteps.some((s: any) => flowLoadReadsRecord(entity, s)))
    if (hasBasic && needsPreambleData) {
      const preambleData = scalaVarName(entity.name + '_ref01_data')
      Content(`      val ${preambleData}Raw = Struct.items(Helpers.toMapAny(
          Struct.getpath(entityData, "existing.${ENTLOWER}")))
      val ${preambleData} = Helpers.toMapAny(${preambleData}Raw.get(0).get(1))
`)
    }

    // Model-driven step iteration (sorted-key order for byte-stable output).
    if (hasBasic) {
      each(flowSteps(basicflow as any), (step: any, index: any) => {
        const opgen: OpGen = GENERATE_OP[step.o]
        if (opgen) {
          Content('\n')
          opgen(genCtx, step, index)
        }
      })

      Content(`    }
`)
    }

    Content(`  }
${hasFile ? fileFlowTest(SDK, scalapackage, entity, EntityName, fileflow, accessor,
    setupSource(ctx$, SDK, entity, EntityName, idmapObj), entityClassName(entity, entityCollection(model))) : ''}}
`)
  })
})


// The shared setup of an entity's flow tests: the test client over the
// fixture's records, and the id map of every id the flows name.
function setupSource(ctx$: any, SDK: string, entity: any, EntityName: string,
  idmapObj: Record<string, string>): string {
  return `      val entityData = Helpers.toMapAny(SdkTestSupport.readJson(
          "${ctx$.stdrep.SDKREL}/.sdk/test/entity/${entity.name}/${EntityName}TestData.json"))
${fixtureIdentity(entity)}      val options = new LinkedHashMap[String, Object]()
      options.put("entity", entityData.get("existing"))
      // Where the project starts rbac or validate: this caller holds every permission, and its new record names no id.
      val client = ${SDK}.testSDK(options, SdkTestSupport.atPath(
        om("feature" -> om("rbac" -> om("permissions" -> jl("*")), "validate" -> om("active" -> B(false))))))

      val idmap = new LinkedHashMap[String, Object]()
` + Object.keys(idmapObj).map((key) => `      idmap.put("${key}", "${idmapObj[key]}")
`).join('')
}


// The file flow apidef writes beside the basic flow, as the named case
// `<entity>.file` of this object's report: scala's entity tests are objects
// driven by one main, and run offline only (no live switch), so a text body,
// which the mock does not keep, is left to a live run. A write that is
// switched off is named.
function fileFlowTest(SDK: string, pkg: string, entity: any, EntityName: string, flow: any,
  accessor: string, setup: string, cls: string): string {
  const steps: any[] = (flowSteps(flow) as any[]).filter((step: any) => false !== step.a)
  const created = steps.some((step: any) => 'create' === step.o)
  const recField = JSON.stringify(entityRecordIdField(entity) || 'id')
  const content = (file: any) =>
    `SdkTestSupport.fileContent("${file.content}", ${Number(file.size)}, ${Number(file.seed)})`
  const source = (file: any) => 'bytes' === file.content ?
    `client.binary.bytes(${content(file)}.asInstanceOf[Array[Byte]])` : `${content(file)}`
  const handle = (file: any) => '' === (file.action ?? '') ? 'binary()' :
    `binary(${JSON.stringify(file.action)})`
  const lines: string[] = []

  steps.forEach((step: any, n: number) => {
    const files: any[] = step.f || []
    const entries = Object.entries(step.m || {}).filter(([k]) => !k.endsWith('$'))
    const match = `m${n}`
    lines.push(`
      // ${step.o.toUpperCase()}${0 < files.length ? ': ' + files.map((f) =>
      f.via + ' ' + (f.field ?? (f.action || '(own)')) + ' ' + f.dir).join(', ') : ''}
      val ${match} = om(${entries.map(([k, v]) => `${JSON.stringify(k)} -> ` + ('id' === k && created ?
      `record.get(${recField})` : '*' === v ? JSON.stringify(v) :
        `Option(idmap.get(${JSON.stringify(v)})).getOrElse(idmap.get(${JSON.stringify(k)}))`)).join(', ')})`)

    if ('create' === step.o) {
      lines.push(`      val create${n} = new LinkedHashMap[String, Object](Helpers.toMapAny(Struct.getprop(
        Struct.getpath(entityData, "new.${entity.name}"), ${JSON.stringify(step.i?.ref ?? entity.name + '_ref01')})))`)
      for (const [k, v] of entries) {
        lines.push(`      create${n}.put(${JSON.stringify(k)}, idmap.get(${JSON.stringify(v)}))`)
      }
      for (const file of files) {
        lines.push(`      create${n}.put(${JSON.stringify('field' === file.via ? file.field : '$body')}, ${source(file)})`)
        if ('' !== (file.action ?? '')) lines.push(`      create${n}.put("$action", ${JSON.stringify(file.action)})`)
      }
      lines.push(`      record = Helpers.toMapAny(client.${accessor}(null).create(create${n}, null).asInstanceOf[SdkEntity].data())
      rep.check("${entity.name}.file.create", record != null && record.get(${recField}) != null, "expected the created record to have an id")
      own = own :+ record.get("id")
      moved += ${files.length}`)
      return
    }

    if ('remove' === step.o) {
      lines.push(`      at(${match}).remove(${match}, null)`)
      return
    }

    for (const file of files) {
      const select = '' === (file.action ?? '') ? '' : `, "$action" -> ${JSON.stringify(file.action)}`
      if ('put' === file.dir && 'slot' === file.via) {
        lines.push(`      at(${match}).${handle(file)}.put(${source(file)})`)
      }
      else if ('put' === file.dir && 'text' === file.content) {
        lines.push(`      // A text body runs live only: the mock keeps none.`)
      }
      else if ('put' === file.dir) {
        const key = 'field' === file.via ? file.field : '$body'
        lines.push(`      at(${match}).${step.o}(SdkTestSupport.merge(${match}, om(${JSON.stringify(key)} -> ${source(file)}${select})), null)`)
      }
      else if ('slot' === file.via) {
        if (null == file.size) {
          lines.push(`      seed(${true === file.first ? 'om()' : match}, ${JSON.stringify(file.action ?? '')})`)
        }
        const got = `got${n}`
        lines.push(`      val ${got} = at(${match}).${handle(file)}.bytes()`)
        lines.push(null == file.size ?
          `      rep.check("${entity.name}.file.${n}", 0 < ${got}.length, "expected content to arrive")` :
          `      rep.check("${entity.name}.file.${n}", java.util.Arrays.equals(${got}, ${content(file)}.asInstanceOf[Array[Byte]]), "the content read back differs")
      rep.eq("${entity.name}.file.${n}.digest", ${JSON.stringify(fileContentDigest(file.content, file.size, file.seed))}, SdkTestSupport.sha256(${got}))`)
      }
      else {
        lines.push(`      // A text body runs live only: the mock keeps none.`)
      }
      lines.push('text' === file.content ? '      offline += 1' : '      moved += 1')
    }
  })

  return `
  def runFile(rep: SdkTestReport): Unit = {
    rep.scope("${entity.name}.file") {
${setup}
      var record: JMap[String, Object] = new LinkedHashMap[String, Object]()
      var own = List.empty[Object]
      var moved = 0
      var offline = 0

      // Each step addresses its record afresh: a read of text replaces an entity's data.
      def at(m: JMap[String, Object]): ${pkg}.entity.${cls} = {
        val ent = client.${accessor}(null).asInstanceOf[${pkg}.entity.${cls}]
        ent.data(SdkTestSupport.merge(record, m))
        ent.matchArgs(m)
        ent
      }

      // A read of content the flow did not write reads what the mock is seeded with:
      // under the record it names, or the first by key, and under each the flow made.
      def seed(m: JMap[String, Object], slot: String): Unit = {
        val keys = Struct.keysof(Struct.getpath(entityData, "existing.${entity.name}"))
        val first: Object = if (null != m.get("id") || keys.isEmpty) m.get("id") else keys.get(0)
        val held = om()
        for (id <- first :: own if null != id) {
          held.put(String.valueOf(id),
            om((if ("" == slot) "$body" else slot) -> SdkTestSupport.fileContent("bytes", 64, 0)))
        }
        client.features.toArray.collectFirst { case t: ${pkg}.feature.TestFeature => t }.foreach(
          _.seedSlots(om(${JSON.stringify(entity.name)} -> held)))
      }
${lines.join('\n')}

${leftWrites(flow).map((text) => `      println(${JSON.stringify('file: ' + flow.name + ' ' + text)})\n`).join('')}      println("file: ${flow.name} moved " + moved + " transfer(s), " + offline + " left to a live run")
      rep.check("${entity.name}.file.moved", 0 < moved + offline, "the flow has no content to move")
    }
  }
`
}


const generateCreate: OpGen = (ctx, step, index) => {
  const { entity, flow, accessor, ENTLOWER } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = scalaVarName(step.i.entvar ?? ref + '_ent')
  const datavar = scalaVarName(step.i.datavar ?? (ref + '_data' + (step.i.suffix ?? '')))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  Content(`      // CREATE
`)
  if (needsEnt) {
    Content(`      val ${entvar} = client.${accessor}(null)
`)
  }
  Content(`      var ${datavar} = Helpers.toMapAny(Struct.getprop(
          Struct.getpath(entityData, "new.${ENTLOWER}"), "${ref}"))
`)

  const matchEntries = getMatchEntries(step)
  for (const [key, val] of matchEntries) {
    Content(`      ${datavar}.put("${key}", idmap.get("${val}"))
`)
  }

  Content(`      val ${datavar}Result = ${entvar}.create(${datavar}, null)
      ${datavar} = Helpers.toMapAny(${datavar}Result match { case e: SdkEntity => e.data(); case o => o })
      rep.check("${ENTLOWER}.create.map", ${datavar} != null, "expected create result to be a map")
`)
  if (null != entityDataIdField(entity)) {
    Content(`      rep.check("${ENTLOWER}.create.id", ${datavar} != null && ${datavar}.get(${rid(entity)}) != null, "expected created entity to have an id")
`)
  }
}


const generateList: OpGen = (ctx, step, index) => {
  const { entity, flow, accessor, ENTLOWER } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = scalaVarName(step.i.entvar ?? ref + '_ent')
  const matchvar = scalaVarName(step.i.matchvar ?? (ref + '_match' + (step.i.suffix ?? '')))
  const listvar = scalaVarName(step.i.listvar ?? (ref + '_list' + (step.i.suffix ?? '')))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  Content(`      // LIST
`)
  if (needsEnt) {
    Content(`      val ${entvar} = client.${accessor}(null)
`)
  }

  const matchEntries = getMatchEntries(step)
  Content(`      val ${matchvar} = new LinkedHashMap[String, Object]()
`)
  for (const [key, val] of matchEntries) {
    Content(`      ${matchvar}.put("${key}", idmap.get("${val}"))
`)
  }

  const hasDataId = null != entityDataIdField(entity)
  const allSteps = Object.values(flowSteps(flow)) as any[]
  const listvarUsed = hasDataId && !!step.v?.some((v: any) => {
    if ('ItemExists' !== v.apply && 'ItemNotExists' !== v.apply) return false
    const validRef = v.def?.ref
    return validRef && allSteps.some((s: any) => 'create' === s.o &&
      ((s.i.ref ?? entity.name + '_ref01') === validRef))
  })

  Content(`      val ${listvar}Result = ${entvar}.list(${matchvar}, null)
      rep.check("${ENTLOWER}.list.islist", ${listvar}Result.isInstanceOf[JList[?]], "expected list result to be an array, got " + ${listvar}Result)
`)
  if (listvarUsed) {
    Content(`      val ${listvar} = ${listvar}Result.asInstanceOf[JList[Object]]
`)
  }

  if (step.v) {
    for (const validator of step.v) {
      const validRef = validator.def?.ref
      const hasRefData = validRef && allSteps.some((s: any) => 'create' === s.o &&
        ((s.i.ref ?? entity.name + '_ref01') === validRef))
      const refDataVar = scalaVarName(validRef + '_data')

      if ('ItemExists' === validator.apply && hasRefData && hasDataId) {
        Content(`      val ${listvar}Found = Struct.select(
          SdkTestSupport.entityListToData(${listvar}), SdkTestSupport.om(${rid(entity)} -> ${refDataVar}.get(${rid(entity)})))
      rep.check("${ENTLOWER}.list.exists", !Struct.isempty(${listvar}Found), "expected to find created entity in list")
`)
      } else if ('ItemNotExists' === validator.apply && hasRefData && hasDataId) {
        Content(`      val ${listvar}NotFound = Struct.select(
          SdkTestSupport.entityListToData(${listvar}), SdkTestSupport.om(${rid(entity)} -> ${refDataVar}.get(${rid(entity)})))
      rep.check("${ENTLOWER}.list.notexists", Struct.isempty(${listvar}NotFound), "expected removed entity to not be in list")
`)
      }
    }
  }
}


const generateUpdate: OpGen = (ctx, step, index) => {
  const { entity, flow, accessor, ENTLOWER } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = scalaVarName(step.i.entvar ?? ref + '_ent')
  const datavar = scalaVarName(step.i.datavar ?? (ref + '_data' + (step.i.suffix ?? '')))
  const resdatavar = scalaVarName(step.i.resdatavar ?? (ref + '_resdata' + (step.i.suffix ?? '')))
  const markdefvar = scalaVarName(step.i.markdefvar ?? (ref + '_markdef' + (step.i.suffix ?? '')))
  const srcdatavar = scalaVarName(step.i.srcdatavar ?? (ref + '_data' + (step.i.suffix ?? '')))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  const hasDataId = null != entityDataIdField(entity)

  Content(`      // ${step.o.toUpperCase()}
`)
  if (needsEnt) {
    Content(`      val ${entvar} = client.${accessor}(null)
`)
  }
  Content(`      val ${datavar}Up = new LinkedHashMap[String, Object]()
`)
  if (hasDataId) {
    Content(`      ${datavar}Up.put("id", ${srcdatavar}.get(${rid(entity)}))
`)
  }

  if (step.d) {
    const dataEntries = Object.entries(step.d).filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
    for (const [key] of dataEntries) {
      Content(`      ${datavar}Up.put("${key}", idmap.get("${key}"))
`)
    }
  }
  Content(parentMatch(step, `${datavar}Up`, entity, hasDataId ? srcdatavar : undefined))

  let hasMark = false
  if (step.s) {
    for (const spec of step.s) {
      if ('TextFieldMark' === spec.apply && null != step.i.textfield) {
        const fieldname = step.i.textfield
        const fieldvalue = spec.def?.mark ?? `Mark01-${ref}`
        hasMark = true
        Content(`      val ${markdefvar}Name = "${fieldname}"
      val ${markdefvar}Value = "${fieldvalue}_" + now
      ${datavar}Up.put(${markdefvar}Name, ${markdefvar}Value)
`)
      }
    }
  }

  Content(`      val ${resdatavar}Result = ${entvar}.${step.o}(${datavar}Up, null)
      val ${resdatavar} = Helpers.toMapAny(${resdatavar}Result match { case e: SdkEntity => e.data(); case o => o })
      rep.check("${ENTLOWER}.${step.o}.map", ${resdatavar} != null, "expected ${step.o} result to be a map")
`)
  if (hasDataId) {
    Content(`      rep.eq("${ENTLOWER}.${step.o}.id", ${datavar}Up.get("id"), ${resdatavar}.get(${rid(entity)}))
`)
  }
  if (hasMark) {
    Content(`      rep.eq("${ENTLOWER}.${step.o}.mark", ${markdefvar}Value, ${resdatavar}.get(${markdefvar}Name))
`)
  }
}


const generateLoad: OpGen = (ctx, step, index) => {
  const { entity, flow, accessor, ENTLOWER } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = scalaVarName(step.i.entvar ?? ref + '_ent')
  const matchvar = scalaVarName(step.i.matchvar ?? (ref + '_match' + (step.i.suffix ?? '')))
  const datavar = scalaVarName(step.i.datavar ?? (ref + '_data' + (step.i.suffix ?? '')))
  const srcdatavar = scalaVarName(step.i.srcdatavar ?? (ref + '_data' + (step.i.suffix ?? '')))

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const hasEntVar = priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  const flowHasCreate = Object.values(flowSteps(flow)).some((s: any) => (s as any).o === 'create')
  const preambleRef = entity.name + '_ref01'
  const hasSrcData = (!flowHasCreate && srcdatavar === scalaVarName(preambleRef + '_data')) ||
    priorSteps.some((s: any) => {
      if ('create' === s.o) {
        const priorRef = s.i.ref ?? entity.name + '_ref01'
        const priorDatvar = scalaVarName(s.i.datavar ?? (priorRef + '_data' + (s.i.suffix ?? '')))
        return priorDatvar === srcdatavar
      }
      return false
    })

  const hasDataId = null != entityDataIdField(entity)

  Content(`      // LOAD
`)
  if (!hasEntVar) {
    Content(`      val ${entvar} = client.${accessor}(null)
`)
  }
  if (!hasSrcData && (hasDataId || flowLoadReadsRecord(entity, step))) {
    Content(`      val ${srcdatavar}Raw = Struct.items(Helpers.toMapAny(
          Struct.getpath(entityData, "existing.${ENTLOWER}")))
      val ${srcdatavar} = Helpers.toMapAny(${srcdatavar}Raw.get(0).get(1))
`)
  }
  Content(`      val ${matchvar} = new LinkedHashMap[String, Object]()
`)
  if (hasDataId) {
    Content(`      ${matchvar}.put("id", ${srcdatavar}.get(${rid(entity)}))
${loadMatch(entity, step, matchvar, srcdatavar)}      val ${datavar}Loaded = ${entvar}.load(${matchvar}, null)
      val ${datavar}LoadResult = Helpers.toMapAny(${datavar}Loaded match { case e: SdkEntity => e.data(); case o => o })
      rep.check("${ENTLOWER}.load.map", ${datavar}LoadResult != null, "expected load result to be a map")
      rep.eq("${ENTLOWER}.load.id", ${srcdatavar}.get(${rid(entity)}), ${datavar}LoadResult.get(${rid(entity)}))
`)
  } else {
    Content(`${loadMatch(entity, step, matchvar, srcdatavar)}      val ${datavar}Loaded = ${entvar}.load(${matchvar}, null)
      rep.check("${ENTLOWER}.load.nonnull", ${datavar}Loaded != null, "expected load result to be non-null")
`)
  }
}


const generateRemove: OpGen = (ctx, step, index) => {
  const { entity, flow, accessor, ENTLOWER } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = scalaVarName(step.i.entvar ?? ref + '_ent')
  const matchvar = scalaVarName(step.i.matchvar ?? (ref + '_match' + (step.i.suffix ?? '')))
  const srcdatavar = scalaVarName(step.i.srcdatavar ?? (ref + '_data'))

  // The remove-by-id match reads ${srcdatavar}.get("id"); skip the whole step
  // when the DATA type has no id field (there is no created id to remove by).
  if (null == entityDataIdField(entity)) {
    return
  }

  const priorSteps = Object.values(flowSteps(flow)).slice(0, Number(index)) as any[]
  const needsEnt = !priorSteps.some((s: any) =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  Content(`      // REMOVE
`)
  if (needsEnt) {
    Content(`      val ${entvar} = client.${accessor}(null)
`)
  }
  Content(`      val ${matchvar} = new LinkedHashMap[String, Object]()
      ${matchvar}.put("id", ${srcdatavar}.get(${rid(entity)}))
${parentMatch(step, matchvar, entity, srcdatavar)}`)
  const checked = flowRemoveChecked(entity, step)
  if (checked) {
    Content(`      rep.eq("${entity.name}.remove.before", ${srcdatavar}.get(${rid(entity)}), Helpers.toMapAny(${entvar}.load(${matchvar}, null) match { case e: SdkEntity => e.data(); case o => o }).get(${rid(entity)}))
`)
  }
  Content(`      ${entvar}.remove(${matchvar}, null)
`)
  if (checked) {
    Content(`      val ${matchvar}Gone = try { ${entvar}.load(${matchvar}, null); false } catch { case err: SdkError => err.notFound }
      rep.check("${entity.name}.remove.gone", ${matchvar}Gone, "the removed record must not load")
`)
  }
}


// The record field the entity's identity is read from, as a Scala string.
function rid(entity: any): string {
  return JSON.stringify(entityRecordIdField(entity))
}


// The fixture keeps each record's key in `id`; an entity keeping its identity
// in another field reads the key from there too.
function fixtureIdentity(entity: any): string {
  const field = entityRecordIdField(entity)
  return 'id' === field ? '' : `      entityData.get("existing") match {
        case fixtureEntities: java.util.Map[_, _] => fixtureEntities.get(${JSON.stringify(entity.name)}) match {
          case fixtureRecords: java.util.Map[_, _] => fixtureRecords.values().toArray.foreach {
            case fixtureRec: java.util.Map[_, _] if null != fixtureRec.get("id") =>
              fixtureRec.asInstanceOf[java.util.Map[String, Object]]
                .put(${JSON.stringify(field)}, fixtureRec.get("id").asInstanceOf[Object])
            case _ =>
          }
          case _ =>
        }
        case _ =>
      }
`
}


// A child's route names its parents, and an entity no earlier step has
// filled knows none of them, so the call itself gives each parent id.
function parentMatch(step: any, matchvar: string, entity?: any, srcdatavar?: string): string {
  const own = null == srcdatavar ? [] : flowOwnIdParams(entity, step)
  return Object.entries(step.m || {})
    .filter(([k]: any) => k !== 'id' && !k.endsWith('$'))
    .map(([key, val]: any) => own.includes(key) ?
      `      ${matchvar}.put("${key}", Option(${srcdatavar}.get("${key}")).getOrElse(${srcdatavar}.get(${rid(entity)})))
` : `      ${matchvar}.put("${key}", Option(idmap.get("${key}")).getOrElse(idmap.get("${val}")))
`).join('')
}


// A load of a known record fills its route from that record, and from the
// step's binding where the record holds no scalar for it. A record only the
// fixture holds replaces the step's binding; this suite runs offline only.
function loadMatch(entity: any, step: any, matchvar: string, srcdatavar: string): string {
  const route = flowLoadRoute(entity, step)
  if (null == route) {
    return parentMatch(step, matchvar, entity, null == entity.id ? undefined : srcdatavar)
  }
  if (route.offline) {
    return parentMatch(step, matchvar) + route.args.filter((arg) => null != arg.field)
      .map((arg) => `      ${srcdatavar}.get("${arg.field}") match {
        case v @ (_: String | _: java.lang.Number | _: java.lang.Boolean) => ${matchvar}.put("${arg.name}", v)
        case _ =>
      }
`).join('')
  }
  return route.args.map((arg) => {
    const get = (key: string) => `idmap.get("${key}")`
    const bound = 1 === arg.idmap.length ? get(arg.idmap[0]) :
      `Option(${get(arg.idmap[0])}).getOrElse(${get(arg.idmap[1])})`
    return `      ${matchvar}.put("${arg.name}", ${null == arg.field ? bound : `${srcdatavar}.get("${arg.field}") match {
        case v @ (_: String | _: java.lang.Number | _: java.lang.Boolean) => v
        case _ => ${bound}
      }`})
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


// A failed operation throws from a stream as it does from the operation: a
// transport failure, and a hook that rejects the call. A throwing hook fires
// PreUnexpected, under throw false too. The caller's ctrl stays its own. An
// invalid request fails with validate's own error, before it is sent.
function failureTests(SDK: string, entity: ModelEntity, accessor: string): string {
  const hasList = opReachable((entity.op as any)?.list, [])
  if (!hasList && null == invalidRequest(entity)) {
    return ''
  }
  return `
  private def hasFeature(name: String): Boolean = {
    val fm = Helpers.toMapAny(Config.sharedConfig().get("feature"))
    fm != null && fm.get(name) != null
  }
${hasList ? `
  final class FailHook extends BaseFeature("failhook", "0.0.1", true) {
    var unexpected = 0
    override def preSpec(ctx: Context): Unit = throw new RuntimeException("${entity.name} hook failed")
    override def preUnexpected(ctx: Context): Unit = unexpected += 1
  }
` : ''}`
}


function failureScopes(SDK: string, entity: ModelEntity, accessor: string): string {
  const name = entity.name
  let out = ''

  if (opReachable((entity.op as any)?.list, [])) {
    out += `
    rep.scope("${name}.stream.error") {
      val offline = om("net" -> om("offline" -> B(true)))
      val err = try {
        ${SDK}.testSDK(offline, null).${accessor}(null).stream("list", null, null).toList
        null
      } catch { case e: RuntimeException => e }
      rep.check("${name}.stream.error", err != null && String.valueOf(err.getMessage).contains("offline"),
        "expected the transport failure to raise from the stream, got " + err)

      ${SDK}.testSDK(offline, null).${accessor}(null)
        .stream("list", null, om("ctrl" -> om("throw" -> B(false)))).toList

      if (hasFeature("rbac")) {
        val denied = ${SDK}.testSDK(null, SdkTestSupport.atPath(
          om("feature" -> om("rbac" -> om("active" -> B(true), "rules" -> om("${entity.name}.list" -> "nobody"))))))
        val denyerr = try {
          denied.${accessor}(null).stream("list", null, null).toList
          null
        } catch { case e: SdkError => e }
        rep.check("${name}.stream.denied", denyerr != null && "rbac_denied" == denyerr.code,
          "expected the rbac denial to raise from the stream, got " + denyerr)
      }
    }

    rep.scope("${name}.stream.ctrl") {
      val explain = new LinkedHashMap[String, Object]()
      val ctrl = om("explain" -> explain)
      ${SDK}.testSDK().${accessor}(null).stream("list", null, om("ctrl" -> ctrl)).toList
      rep.check("${name}.stream.ctrl", 1 == ctrl.size() && (explain eq ctrl.get("explain")),
        "the stream changed the caller's ctrl")
      rep.check("${name}.stream.explain", !explain.isEmpty(), "the caller's explain record was not filled")
    }

    rep.scope("${name}.unexpected") {
      val hook = new FailHook()
      val client = SdkTestSupport.extendedClient(
        om("feature" -> om("test" -> om("active" -> B(true))), "extend" -> jl(hook)))
      val err = try {
        client.${accessor}(null).list(null, null)
        null
      } catch { case e: RuntimeException => e }
      rep.check("${name}.unexpected.raise", err != null && String.valueOf(err.getMessage).contains("hook failed"),
        "expected the hook's failure, got " + err)
      rep.check("${name}.unexpected.fired", hook.unexpected > 0, "PreUnexpected did not fire")

      val fired = hook.unexpected
      client.${accessor}(null).list(null, om("throw" -> B(false)))
      rep.check("${name}.unexpected.nothrow", hook.unexpected > fired,
        "PreUnexpected did not fire under throw false")
    }
`
  }

  const bad = invalidRequest(entity)
  if (null != bad) {
    const args = Object.entries(bad.args)
      .map(([k, v]) => JSON.stringify(k) + ' -> ' +
        ('number' === typeof v ? 'I(' + v + ')' : 'boolean' === typeof v ? 'B(' + v + ')' : JSON.stringify(v)))
      .join(', ')
    out += `
    rep.scope("${name}.validate") {
      if (hasFeature("validate")) {
        val client = ${SDK}.testSDK(null, SdkTestSupport.atPath(
          om("feature" -> om("validate" -> om("active" -> B(true))))))
        val err = try {
          client.${accessor}(null).${bad.op}(om(${args}), null)
          null
        } catch { case e: SdkError => e }
        rep.check("${name}.validate", err != null && "validate_failed" == err.code,
          "expected validate_failed, got " + err)
      }
    }
`
  }

  return out
}


export {
  TestEntity
}
