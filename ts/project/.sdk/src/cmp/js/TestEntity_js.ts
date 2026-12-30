import { boundedFacts, pointFacts, fact } from '@voxgig/sdkgen'
import { buildIdNames } from '@voxgig/sdkgen'
import { flowOwnIdParams, flowRemoveChecked } from '@voxgig/sdkgen'
import { flowSteps, leftWrites, opReachable, invalidRequest, fileContentDigest, routeCall, routeParams, routeDirectPath } from '@voxgig/sdkgen'

import * as Path from 'node:path'


import {
  flatten,
  items,
  join,
  jsonify,
  slice,
} from '@voxgig/struct'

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
  Folder,
  Fragment,
  Slot,
  cmp,
  each,
  isAuthActive,
  entityDataIdField, entityRecordIdField,
  hasLiveScenarios,
  liveStrict,
  liveStrictNote,
  liveEntity,
  liveGates,
  liveFlowRoutes,
  flowLoadRoute,
  flowLoadReadsRecord,
  LIVE_GETONLY_ENV,
  templateSafe,
} from '@voxgig/sdkgen'
import type { LiveGate } from '@voxgig/sdkgen'


import {
  parsedJson,
  projectPath,
} from './utility_js'

import { LANG, jsKey, jsProp } from './Language_js'


// See TestEntity_ts.ts for the GenCtx/OpGen contract — this file mirrors
// it exactly, the only difference being the language string emitted.
// The steps a live run leaves out, for the live harness: a GET-only run's
// when the guard is set, else those any live run leaves out.
function excludedArg(entity: any, flow: any): string {
  const gates = liveGates(entity, flow)
  const getOnly = gates.find((gate) => gate.getOnly)
  const any = gates.find((gate) => !gate.getOnly)
  const map = (gate?: LiveGate) => JSON.stringify(
    Object.fromEntries((gate?.plan.excluded || []).map(({ id, reason }) => [id, reason])))
  return null != getOnly ? `, 'TRUE' === process.env.${LIVE_GETONLY_ENV} ? ${map(getOnly)} : ${map(any)}` :
    0 < (any?.plan.excluded.length || 0) ? ', ' + map(any) : ''
}


type GenCtx = {
  model: Model
  entity: ModelEntity
  flow: ModelEntityFlow
  PROJUPPER: string
}

type OpGen = (ctx: GenCtx, step: ModelEntityFlowStep, index: number) => void


const TestEntity = cmp(function TestEntity(props: any) {
  const ctx$ = props.ctx$
  const model: Model = ctx$.model
  const stdrep = ctx$.stdrep

  const target = props.target
  const entity: ModelEntity = props.entity

  const ENVVAR = fact(model.main[KIT], 'env')
  const PROJENVNAME = ENVVAR.prefix
  const authActive = isAuthActive(model)
  const authSecret = authActive && fact(model.main[KIT], 'auth').secret
  const apikeyEnvEntry = authActive
    ? `\n    '${ENVVAR.apikey}': '',${authSecret ? `\n    '${ENVVAR.secret}': '',` : ''}`
    : ''
  const apikeyLiveField = authActive
    ? `
        ...credential(env.${ENVVAR.apikey}${authSecret ? `, env.${ENVVAR.secret}` : ''}),`
    : ''

  const svars = fact(model.main[KIT], 'server')
  const serverEnvEntry = svars
    .map((v: any) => `\n    '${ENVVAR.server[v.name]}': ${templateSafe(LANG, JSON.stringify(v.dflt))},`).join('')
  const serverLiveField = 0 === svars.length ? '' : `
        server: { variable: {${svars
      .map((v: any) => `
          ${jsKey(v.name)}: ${jsProp('env', ENVVAR.server[v.name])},`).join('')}
        } },`

  const ff = projectPath('src/cmp/js/fragment/')

  Folder({ name: entity.name }, () => {

    File({ name: nom(entity, 'Name') + 'Entity.test.' + target.ext }, () => {

      Fragment({
        from: ff + 'Entity.test.fragment.js',
        replace: {
          SdkName: nom(model.const, 'Name'),
          EntityName: nom(entity, 'Name'),
          EntityLower: entity.name,
          ...stdrep,
        }
      }, () => {

        const basicflow = getModelPath(model, `main.${KIT}.flow.Basic${nom(entity, 'Name')}Flow`)
        const fileflow = getModelPath(model, `main.${KIT}.flow.File${nom(entity, 'Name')}Flow`, { required: false })

        const dobasic = basicflow && true === basicflow.active
        const dofile = fileflow && true === fileflow.active && 'file' === fileflow.kind &&
          (null == (entity as any).session || false === (entity as any).session.active)
        const liveFacts = Object.fromEntries(Object.values(entity.op || {}).flatMap((op: any) =>
          (op.points || []).map((point: any) => [point.m + ' ' + point.o, boundedFacts(pointFacts(ctx$, point))])))

        if (!dobasic && !dofile) {
          return;
        }

        if (dofile) {
          Slot({ name: 'file' }, () => {
            Content(fileFlowTest(model, entity, fileflow, ENVVAR))
          })
        }

        if (!dobasic) {
          Slot({ name: 'basicSetup' }, () => Content(basicSetupSource(ctx$, model, target, entity,
            fileflow, ENVVAR, PROJENVNAME, apikeyEnvEntry, apikeyLiveField, serverEnvEntry,
            serverLiveField, 2)))
          return
        }

        Slot({ name: 'failure' }, () => {
          if (opReachable((entity.op as any)?.list, [])) {
            Content(failureTests(model, entity))
          }
          Content(validateTest(model, entity))
          Content(routeTest(model, entity))
        })

        const indent = 2

        Slot({ name: 'basicSetup' }, () => Content(basicSetupSource(ctx$, model, target, entity,
          basicflow, ENVVAR, PROJENVNAME, apikeyEnvEntry, apikeyLiveField, serverEnvEntry,
          serverLiveField, indent, dofile ? fileflow : undefined)))


        Slot({ name: 'basic' }, () => {
          const flowHasCreate = Object.values(flowSteps(basicflow)).some(
            (s: any) => s.o === 'create'
          )

          Content(`
    ${hasLiveScenarios(model) ? `if (process.env.${ENVVAR.live} === 'TRUE') { t.skip('Covered by live operation scenarios'); return }` : ''}
    const setup = basicSetup()
    if (setup.live) {
      return runLiveEntity(setup, ${parsedJson(liveEntity(ctx$, entity))}, ${parsedJson(liveFlowRoutes(entity, basicflow))}, '${nom(entity, 'Name')}', ${parsedJson(liveFacts)}, { strict: LIVE_STRICT, t }${excludedArg(entity, basicflow)})
    }
    const client = setup.client
    const struct = setup.struct

    const isempty = struct.isempty
    const select = struct.select

`)

          // When the flow has no create step, bootstrap the entity data variable
          // from existing test data so that subsequent update/load/remove steps
          // can reference it.
          if (!flowHasCreate) {
            const ref01 = entity.name + '_ref01'
            Content(`    let ${ref01}_data = Object.values(setup.data.existing.${entity.name})[0]
`)
          }

          const genCtx: GenCtx = {
            model, entity, flow: basicflow, PROJUPPER: PROJENVNAME,
          }
          each(flowSteps(basicflow), (step: ModelEntityFlowStep, index: number) => {
            const opgen = GENERATE_OP[step.o]
            if (null != opgen) {
              opgen(genCtx, step, index)
              Content('\n')
            }
          })
        })
      })
    })
  })
})


// The entity's file flow: each step moves content the model describes by
// size and seed, through the slot's handle, a binary field, or the raw body,
// and a read compares with what the flow wrote. Steps switched off are left
// out, as in a basic flow, and a write among them is named.
function fileFlowTest(model: any, entity: any, flow: any, ENVVAR: any): string {
  const Name = nom(entity, 'Name')
  const steps: any[] = (flowSteps(flow) as any[]).filter((step: any) => false !== step.a)
  const writes = steps.some((step: any) => 'create' === step.o ||
    (step.f || []).some((file: any) => 'put' === file.dir))
  const created = steps.some((step: any) => 'create' === step.o)
  const recid = (rec: string) => null == entity.id ? rec + '.id' : rid(entity, rec)
  const content = (file: any) =>
    `fileContent('${file.content}', ${Number(file.size)}, ${Number(file.seed)})`
  const source = (file: any) => 'bytes' === file.content ?
    `client.binary.bytes(${content(file)})` : `${content(file)}`
  const select = (file: any) => '' === (file.action ?? '') ? '' :
    ` $action: ${JSON.stringify(file.action)},`
  const handle = (file: any) => '' === (file.action ?? '') ? 'binary()' :
    `binary(${JSON.stringify(file.action)})`

  const lines: string[] = []
  for (const step of steps) {
    const files: any[] = step.f || []
    const match = '{ ' + Object.entries(step.m || {})
      .filter(([k]) => !k.endsWith('$'))
      .map(([k, v]) => `${jsKey(k)}: ` + ('id' === k && created ? recid('record') :
        '*' === v ? JSON.stringify(v) : `setup.idmap[${JSON.stringify(v)}] ?? setup.idmap[${JSON.stringify(k)}]`))
      .join(', ') + ' }'

    lines.push(`
    // ${step.o.toUpperCase()}${0 < files.length ? ': ' + files.map((f) =>
      f.via + ' ' + (f.field ?? (f.action || '(own)')) + ' ' + f.dir).join(', ') : ''}`)

    if ('create' === step.o) {
      lines.push(`    const create${step.i?.suffix ?? ''} = { ...setup.data.new.${entity.name}[${JSON.stringify(step.i?.ref ?? entity.name + '_ref01')}] }`)
      for (const [k, v] of Object.entries(step.m || {})) {
        if (!k.endsWith('$')) lines.push(`    create${step.i?.suffix ?? ''}[${JSON.stringify(k)}] = setup.idmap[${JSON.stringify(v)}]`)
      }
      for (const file of files) {
        const key = 'field' === file.via ? file.field : '$body'
        lines.push(`    create${step.i?.suffix ?? ''}[${JSON.stringify(key)}] = ${source(file)}`)
        if ('' !== (file.action ?? '')) lines.push(`    create${step.i?.suffix ?? ''}.$action = ${JSON.stringify(file.action)}`)
      }
      lines.push(`    record = (await client.${Name}().create(create${step.i?.suffix ?? ''})).data()
    assert(null != ${recid('record')})
    own.push(record.id)
    moved += ${files.length}`)
      continue
    }

    if ('remove' === step.o) {
      lines.push(`    await at(${match}).remove(${match})`)
      continue
    }

    for (const file of files) {
      if ('put' === file.dir && 'slot' === file.via) {
        lines.push(`    await at(${match}).${handle(file)}.put(${source(file)})`)
      }
      else if ('put' === file.dir && 'text' === file.content) {
        lines.push(`    if (setup.live) {
      await at(${match}).${step.o}({ ...${match},${select(file)} $body: ${source(file)} })
    }`)
      }
      else if ('put' === file.dir) {
        const key = 'field' === file.via ? JSON.stringify(file.field) : '$body'
        lines.push(`    await at(${match}).${step.o}({ ...${match},${select(file)} ${key}: ${source(file)} })`)
      }
      else if ('slot' === file.via) {
        if (null == file.size) {
          lines.push(`    if (!setup.live) seed(${true === file.first ? '{}' : match}, ${JSON.stringify(file.action ?? '')})`)
        }
        lines.push(`    const got${step.i?.suffix ?? ''} = await at(${match}).${handle(file)}.bytes()`)
        lines.push(null == file.size ? `    assert(0 < got${step.i?.suffix ?? ''}.length)` :
          `    assert.deepStrictEqual(Buffer.from(got${step.i?.suffix ?? ''}), Buffer.from(${content(file)}))
    assert.strictEqual(sha256(got${step.i?.suffix ?? ''}), ${JSON.stringify(fileContentDigest(file.content, file.size, file.seed))})`)
      }
      else {
        const got = 'got' + (step.i?.suffix ?? '')
        lines.push(`    if (setup.live) {
      const ${got} = (await at(${match}).load({ ...${match},${select(file)} })).data().$body
      ${null == file.size ? `assert('string' === typeof ${got} && 0 < ${got}.length)` :
          `assert.strictEqual(${got}, ${content(file)})
      assert.strictEqual(sha256(Buffer.from(String(${got}), 'latin1')), ${JSON.stringify(fileContentDigest(file.content, file.size, file.seed))})`}
    }`)
      }
      // The mock keeps no text body: a text step runs live only.
      lines.push('text' === file.content ? '    if (setup.live) moved++\n    else offline++' : '    moved++')
    }
  }

  return `
  test('file', async (t) => {
    const live = 'TRUE' === process.env.${ENVVAR.live}
${writes ? `    if (live && 'TRUE' === process.env.${LIVE_GETONLY_ENV}) {
      t.skip('GET-only live run: the ${flow.name} flow writes')
      return
    }
` : ''}${hasLiveScenarios(model) ? `    if (live) { t.skip('Covered by live operation scenarios'); return }
` : ''}    const setup = basicSetup()
    const client = setup.client
    let record = {}
    const own = []
    let moved = 0
    let offline = 0

    // Each step addresses its record afresh: a read of text replaces an entity's data.
    const at = (match) => {
      const ent = client.${Name}()
      ent.data({ ...record, ...match })
      ent.match(match)
      return ent
    }

    // The model's digest of what a read must return, independent of fileContent.
    const sha256 = (data) => createHash('sha256').update(data).digest('hex')

    // Offline, a read of content the flow did not write reads what the mock is seeded
    // with: under the record it names, or the first by key, and under each the flow made.
    const seed = (match, slot) => {
      const first = Object.keys(setup.data.existing.${entity.name} ?? {}).sort()[0]
      const content = { ['' === slot ? '$body' : slot]: fileContent('bytes', 64, 0) }
      client._features.find((f) => 'test' === f.name)?._seedSlots({
        ${JSON.stringify(entity.name)}: Object.fromEntries([match.id ?? first, ...own]
          .filter((id) => null != id).map((id) => [id, content])),
      })
    }
${lines.join('\n')}

${leftWrites(flow).map((text) => `    console.log(${JSON.stringify('file: ' + flow.name + ' ' + text)})\n`).join('')}    console.log('file: ${flow.name} moved ' + moved + ' transfer(s), ' + offline + ' left to a live run')
  })
`
}


// The setup every flow test of the entity shares: the test client over the
// fixture's records, or the live client when the live switch is on.
function basicSetupSource(ctx$: any, model: any, target: any, entity: any, basicflow: any,
  ENVVAR: any, PROJENVNAME: string, apikeyEnvEntry: string, apikeyLiveField: string,
  serverEnvEntry: string, serverLiveField: string, indent: number, fileflow?: any): string {
  const idlist = [...new Set([...buildIdNames(entity, basicflow),
    ...(null == fileflow ? [] : buildIdNames(entity, fileflow))])]
  return `
${liveStrictNote(liveStrict(model, target.name), '//')}
const LIVE_STRICT = ${liveStrict(model, target.name)}

// Where the project starts rbac or validate: this caller holds every permission, and its new record names no id.
function basicSetup(extra = { feature: { rbac: { permissions: ['*'] }, validate: { active: false } } }) {
  // TODO: fix test def options
  const options = {} // ${jsonify(basicflow.test, { offset: indent - 2 })}

  // TODO: needs test utility to resolve path
  const entityDataFile =
    Path.resolve(__dirname,
      '../../../${ctx$.stdrep.SDKREL}/.sdk/test/entity/${entity.name}/${nom(entity, 'Name')}TestData.json')

  // TODO: file ready util needed?
  const entityDataSource = Fs.readFileSync(entityDataFile).toString('utf8')

  // TODO: need a xlang JSON parse utility in voxgig/struct with better error msgs
  const entityData = JSON.parse(entityDataSource)
${fixtureIdentity(entity)}
  options.entity = entityData.existing

  let client = ${model.Name}SDK.test(options, atPath(extra))
  const struct = client.utility().struct
  const merge = struct.merge
  const transform = struct.transform

  let idmap = transform(
    ['${join(idlist, '\',\'')}'],
    {
      '\`$PACK\`': ['', {
        '\`$KEY\`': '\`$COPY\`',
        '\`$VAL\`': ['\`$FORMAT\`', 'upper', '\`$COPY\`']
      }]
    })

  const env = envOverride({
    '${ENVVAR.entid[entity.name]}': idmap,
    '${ENVVAR.live}': 'FALSE',
    '${PROJENVNAME}_TEST_EXPLAIN': 'FALSE',${apikeyEnvEntry}${serverEnvEntry}
  })

  idmap = env['${ENVVAR.entid[entity.name]}']

  const live = 'TRUE' === env.${ENVVAR.live}
  const transport = createLiveTransport()
  if (live) {
    const rawIds = process.env['${ENVVAR.entid[entity.name]}']
    idmap = rawIds && rawIds.trim() ? JSON.parse(rawIds) : {}
    if (!idmap || Array.isArray(idmap) || typeof idmap !== 'object') {
      throw new Error('Live ENTID must be a JSON object')
    }
    client = new ${model.Name}SDK(atPath(merge([
      // FIRST, so the generated fields below win: sdk-test-control.json's
      // test.client.options adds to the live client, it does not redirect it.
      liveClientOptions(),
      {${apikeyLiveField}${serverLiveField}
      },
      // 'extra || {}', not a bare 'extra': struct.merge returns UNDEFINED when
      // the last entry is undefined, and basicSetup is normally called with no
      // argument at all - so a bare 'extra' silently discarded the apikey and
      // server values above and handed the SDK undefined.
      extra || {},
      { system: { fetch: transport.fetch } }
    ])))
  }

  const setup = {
    idmap,
    env,
    options,
    client,
    struct,
    data: entityData,
    explain: 'TRUE' === env.${PROJENVNAME}_TEST_EXPLAIN,
    live,
    transport,
    now: Date.now(),
  }

  return setup
}
  `
}


const generateCreate: OpGen = (ctx, step, index) => {
  const { entity, flow } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = step.i.entvar ?? ref + '_ent'
  const datavar = step.i.datavar ?? (ref + '_data' + (step.i.suffix ?? ''))

  const priorSteps = flowSteps(flow).slice(0, Number(index))
  const needsEnt = !priorSteps.some(s =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  const hasDatvar = priorSteps.some(s => {
    if ('create' === s.o) {
      const priorRef = s.i.ref ?? entity.name + '_ref01'
      const priorDatvar = s.i.datavar ?? (priorRef + '_data' + (s.i.suffix ?? ''))
      return priorDatvar === datavar
    }
    return false
  })

  Content(`
    // CREATE
`)
  if (needsEnt) {
    Content(`    const ${entvar} = client.${nom(entity, 'Name')}()
`)
  }
  if (hasDatvar) {
    Content(`    ${datavar} = setup.data.new.${entity.name}['${ref}']
`)
  } else {
    Content(`    let ${datavar} = setup.data.new.${entity.name}['${ref}']
`)
  }

  each(step.m, (mi: any) => {
    Content(`    ${datavar}['${mi.key$}'] = setup.idmap['${mi.val$}']
`)
  })

  const hasEntIdC = null != entity.id

  Content(`
    ${datavar} = (await ${entvar}.create(${datavar})).data()
`)
  if (hasEntIdC) {
    Content(`    assert(null != ${rid(entity, datavar)})
`)
  }
  else {
    Content(`    assert(null != ${datavar})
`)
  }
}


const generateList: OpGen = (ctx, step, index) => {
  const { entity, flow } = ctx
  const hasDataId = null != entityDataIdField(entity)
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = step.i.entvar ?? ref + '_ent'
  const matchvar = step.i.matchvar ?? (ref + '_match' + (step.i.suffix ?? ''))
  const listvar = step.i.listvar ?? (ref + '_list' + (step.i.suffix ?? ''))

  const priorSteps = flowSteps(flow).slice(0, Number(index))
  const needsEnt = !priorSteps.some(s =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  Content(`
    // LIST
`)
  if (needsEnt) {
    Content(`    const ${entvar} = client.${nom(entity, 'Name')}()
`)
  }
  Content(`    const ${matchvar} = {}
`)

  each(step.m, (mi: any) => {
    Content(`    ${matchvar}['${mi.key$}'] = setup.idmap['${mi.val$}']
`)
  })

  Content(`
    const ${listvar} = (await ${entvar}.list(${matchvar})).map((e) => e.data())
`)
  const allSteps = flowSteps(flow)
  for (let vI = 0; vI < step.v.length; vI++) {
    const validator = step.v[vI]
    const validRef = validator.def?.ref
    const hasRefData = validRef && allSteps.some(s => 'create' === s.o &&
      ((s.i.ref ?? entity.name + '_ref01') === validRef))

    if ('ItemExists' === validator.apply && hasRefData && hasDataId) {
      Content(`
    assert(!isempty(select(${listvar}, { ${jsKey(entityRecordIdField(entity))}: ${rid(entity, validRef + '_data')} })))
`)
    }
    else if ('ItemNotExists' === validator.apply && hasRefData && hasDataId) {
      Content(`
    assert(isempty(select(${listvar}, { ${jsKey(entityRecordIdField(entity))}: ${rid(entity, validRef + '_data')} })))
`)
    }
  }
}


const generateUpdate: OpGen = (ctx, step, index) => {
  const { entity, flow } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = step.i.entvar ?? ref + '_ent'
  const datavar = step.i.datavar ?? (ref + '_data' + (step.i.suffix ?? ''))
  const resdatavar = step.i.resdatavar ?? (ref + '_resdata' + (step.i.suffix ?? ''))
  const markdefvar = step.i.markdefvar ?? (ref + '_markdef' + (step.i.suffix ?? ''))
  const srcdatavar = step.i.srcdatavar ?? (ref + '_data' + (step.i.suffix ?? ''))

  const priorSteps = flowSteps(flow).slice(0, Number(index))
  const needsEnt = !priorSteps.some(s =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  const hasEntIdU = null != entity.id

  Content(`
    // ${step.o.toUpperCase()}
`)
  if (needsEnt) {
    Content(`    const ${entvar} = client.${nom(entity, 'Name')}()
`)
  }
  Content(`    const ${datavar} = {}
`)
  if (hasEntIdU) {
    Content(`    ${datavar}.id = ${rid(entity, srcdatavar)}
`)
  }

  // A parent id is keyed in idmap by its fixture name (step.d's value); a
  // live ENTID may key it by the field name instead.
  each(step.d, (mi: any) => {
    if ('id' !== mi.key$) {
      Content(`    ${datavar}['${mi.key$}'] = setup.idmap['${mi.key$}'] ?? setup.idmap['${mi.val$}']
`)
    }
  })
  parentMatch(step, datavar, entity, hasEntIdU ? srcdatavar : undefined)


  for (let sI = 0; sI < step.s.length; sI++) {
    const spec = step.s[sI]
    if ('TextFieldMark' === spec.apply && null != step.i.textfield) {
      const fieldname = step.i.textfield
      const fieldvalue = spec.def.mark
      Content(`
    const ${markdefvar} = { name: '${fieldname}', value: '${fieldvalue}_' + setup.now }
    ${datavar} [${markdefvar}.name] = ${markdefvar}.value
`)
    }
  }

  Content(`
    const ${resdatavar} = (await ${entvar}.${step.o}(${datavar})).data()
`)
  if (hasEntIdU) {
    Content(`    assert(${rid(entity, resdatavar)} === ${datavar}.id)
`)
  }
  else {
    Content(`    assert(null != ${resdatavar})
`)
  }

  for (let sI = 0; sI < step.s.length; sI++) {
    const spec = step.s[sI]
    if ('TextFieldMark' === spec.apply && null != step.i.textfield) {
      Content(`
    assert(${resdatavar}[${markdefvar}.name] === ${markdefvar}.value)
`)
    }
  }

}


const generateLoad: OpGen = (ctx, step, index) => {
  const { entity, flow } = ctx
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = step.i.entvar ?? ref + '_ent'
  const matchvar = step.i.matchvar ?? (ref + '_match' + (step.i.suffix ?? ''))
  const datavar = step.i.datavar ?? (ref + '_data' + (step.i.suffix ?? ''))
  const srcdatavar = step.i.srcdatavar ?? (ref + '_data' + (step.i.suffix ?? ''))

  const priorSteps = flowSteps(flow).slice(0, Number(index))
  const hasEntVar = priorSteps.some(s =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  // Check if srcdatavar was declared by a prior create step or by the
  // preamble bootstrap (which runs when the flow has no create step)
  const flowHasCreate = flowSteps(flow).some(s => s.o === 'create')
  const preambleRef = entity.name + '_ref01'
  const hasSrcData = (!flowHasCreate && srcdatavar === preambleRef + '_data') ||
    priorSteps.some(s => {
      if ('create' === s.o) {
        const priorRef = s.i.ref ?? entity.name + '_ref01'
        const priorDatvar = s.i.datavar ?? (priorRef + '_data' + (s.i.suffix ?? ''))
        return priorDatvar === srcdatavar
      }
      return false
    })

  const hasEntId = null != entity.id

  Content(`
    // LOAD
`)
  if (!hasEntVar) {
    Content(`    const ${entvar} = client.${nom(entity, 'Name')}()
`)
  }
  if (!hasSrcData && (hasEntId || flowLoadReadsRecord(entity, step))) {
    Content(`    const ${srcdatavar} = Object.values(setup.data.existing.${entity.name})[0]
`)
  }
  if (hasEntId) {
    Content(`    const ${matchvar} = {}
    ${matchvar}.id = ${rid(entity, srcdatavar)}
`)
    loadMatch(entity, step, matchvar, srcdatavar)
    Content(`    const ${datavar} = (await ${entvar}.load(${matchvar})).data()
    assert(${rid(entity, datavar)} === ${rid(entity, srcdatavar)})
`)
  }
  else {
    Content(`    const ${matchvar} = {}
`)
    loadMatch(entity, step, matchvar, srcdatavar)
    Content(`    const ${datavar} = (await ${entvar}.load(${matchvar})).data()
    assert(null != ${datavar})
`)
  }
}


const generateRemove: OpGen = (ctx, step, index) => {
  const { entity, flow } = ctx
  if (null == entityDataIdField(entity)) {
    return
  }
  const ref = step.i.ref ?? entity.name + '_ref01'
  const entvar = step.i.entvar ?? ref + '_ent'
  const matchvar = step.i.matchvar ?? (ref + '_match' + (step.i.suffix ?? ''))
  const srcdatavar = step.i.srcdatavar ?? (ref + '_data')

  const priorSteps = flowSteps(flow).slice(0, Number(index))
  const needsEnt = !priorSteps.some(s =>
    ['create', 'list', 'load', 'update', 'patch', 'remove'].includes(s.o))

  const hasEntIdR = null != entity.id

  Content(`
    // REMOVE
`)
  if (needsEnt) {
    Content(`    const ${entvar} = client.${nom(entity, 'Name')}()
`)
  }
  Content(`    const ${matchvar} = {}
`)
  if (hasEntIdR) {
    Content(`    ${matchvar}.id = ${rid(entity, srcdatavar)}
`)
  }
  parentMatch(step, matchvar, entity, srcdatavar)
  const checked = flowRemoveChecked(entity, step)
  if (checked) {
    Content(`    if (!setup.live) {
      assert.strictEqual(${rid(entity, `(await ${entvar}.load(${matchvar})).data()`)}, ${rid(entity, srcdatavar)})
    }
`)
  }
  Content(`    await ${entvar}.remove(${matchvar})
  `)
  if (checked) {
    Content(`  if (!setup.live) {
      await assert.rejects(${entvar}.load(${matchvar}), (err) => true === err.notFound)
    }
  `)
  }
}


// The record field the entity's identity is read from, on a record.
function rid(entity: any, record: string): string {
  return jsProp(record, entityRecordIdField(entity))
}


// The fixture keeps each record's key in `id`; an entity keeping its identity
// in another field reads the key from there too.
function fixtureIdentity(entity: any): string {
  const field = entityRecordIdField(entity)
  return 'id' === field ? '' : `
  for (const rec of Object.values((entityData.existing || {})[${JSON.stringify(entity.name)}] || {})) {
    if (null != rec && null != rec.id) ${jsProp('rec', field)} = rec.id
  }
`
}


// A child's route names its parents, and an entity no earlier step has
// filled knows none of them, so the call itself gives each parent id.
function parentMatch(step: any, matchvar: string, entity?: any, srcdatavar?: string) {
  const own = null == srcdatavar ? [] : flowOwnIdParams(entity, step)
  each(step.m, (mi: any) => {
    if (own.includes(mi.key$)) {
      Content(`    ${matchvar}['${mi.key$}'] = ${srcdatavar}['${mi.key$}'] ?? ${rid(entity, srcdatavar as string)}
`)
    }
    else if ('id' !== mi.key$ && !mi.key$.endsWith('$')) {
      Content(`    ${matchvar}['${mi.key$}'] = setup.idmap['${mi.key$}'] ?? setup.idmap['${mi.val$}']
`)
    }
  })
}


// A load of a known record fills its route from that record, and from the
// step's binding where the record holds no scalar for it. A record only the
// fixture holds replaces the step's binding, which the live harness keeps.
function loadMatch(entity: any, step: any, matchvar: string, srcdatavar: string) {
  const route = flowLoadRoute(entity, step)
  if (null == route) {
    return parentMatch(step, matchvar, entity, null == entity.id ? undefined : srcdatavar)
  }
  if (route.offline) {
    parentMatch(step, matchvar)
    for (const arg of route.args.filter((arg) => null != arg.field)) {
      const own = `${srcdatavar}['${arg.field}']`
      Content(`    if (['string', 'number', 'boolean'].includes(typeof ${own})) ${matchvar}['${arg.name}'] = ${own}
`)
    }
    return
  }
  for (const arg of route.args) {
    const bound = arg.idmap.map((key) => `setup.idmap['${key}']`).join(' ?? ')
    const own = `${srcdatavar}['${arg.field}']`
    Content(null == arg.field ? `    ${matchvar}['${arg.name}'] = ${bound}
` : `    ${matchvar}['${arg.name}'] = ['string', 'number', 'boolean'].includes(typeof ${own}) ?
      ${own} : ${bound}
`)
  }
}


const GENERATE_OP: Record<string, OpGen> = {
  create: generateCreate,
  list: generateList,
  update: generateUpdate,
  patch: generateUpdate,
  load: generateLoad,
  remove: generateRemove,
}


// A failed operation rejects a stream as it rejects the operation: a
// transport failure, and a hook that rejects the call. A throwing hook fires
// PreUnexpected, and under throw false the call resolves to undefined. The
// caller's ctrl stays its own.
function failureTests(model: Model, entity: ModelEntity): string {
  const SDK = model.Name + 'SDK'
  const Entity = nom(entity, 'Name')
  return `
  class FailHook extends BaseFeature {
    constructor() {
      super()
      this.name = 'failhook'
      this.version = '0.0.1'
      this.active = true
      this.unexpected = 0
    }
    init() { }
    PreSpec() { throw new Error('${entity.name} hook failed') }
    PreUnexpected() { this.unexpected++ }
  }

  test('stream-error', async () => {
    const offline = { net: { offline: true } }
    await assert.rejects(async () => {
      for await (const _item of ${SDK}.test(offline).${Entity}().stream('list')) { }
    }, /offline/)

    for await (const _item of ${SDK}.test(offline).${Entity}()
      .stream('list', undefined, { ctrl: { throw: false } })) { }

    if (null != config.feature?.rbac) {
      const denied = ${SDK}.test(undefined, atPath({
        feature: { rbac: { active: true, rules: { '${entity.name}.list': 'nobody' } } },
      }))
      await assert.rejects(async () => {
        for await (const _item of denied.${Entity}().stream('list')) { }
      }, (err) => 'rbac_denied' === err.code)
    }
  })

  test('stream-ctrl', async () => {
    const explain = {}
    const ctrl = { explain }
    for await (const _item of ${SDK}.test().${Entity}().stream('list', undefined, { ctrl })) { }
    assert.deepStrictEqual(Object.keys(ctrl), ['explain'])
    assert(explain === ctrl.explain && 0 < Object.keys(explain).length)
  })

  test('unexpected', async () => {
    const hook = new FailHook()
    const client = extendedClient({ feature: { test: { active: true } }, extend: [hook] })
    await assert.rejects(client.${Entity}().list(), /hook failed/)
    assert(0 < hook.unexpected)

    const fired = hook.unexpected
    assert.strictEqual(await client.${Entity}().list(undefined, { throw: false }), undefined)
    assert(fired < hook.unexpected)
  })
`
}


// An invalid request fails with validate's own error, before it is sent.
function validateTest(model: Model, entity: ModelEntity): string {
  const bad = invalidRequest(entity)
  if (null == bad) {
    return ''
  }
  const SDK = model.Name + 'SDK'
  return `
  test('validate', async (t) => {
    if (null == config.feature?.validate) {
      t.skip('feature not present in this SDK: validate')
      return
    }
    const client = ${SDK}.test(undefined, atPath({ feature: { validate: { active: true } } }))
    await assert.rejects(client.${nom(entity, 'Name')}().${bad.op}(${templateSafe(LANG, JSON.stringify(bad.args))}),
      (err) => 'validate_failed' === err.code)
  })
`
}


// A create's path parameters are given on the entity, in the data or by the client's
// params option; in the data alone where the rest of the call names another route's. A
// parameter may have a secret's name, so the URL is read with cleaning off.
function routeTest(model: Model, entity: ModelEntity): string {
  const params = routeParams((entity.op as any)?.create)
  if (0 === params.length) {
    return ''
  }
  const { rest, rivals } = routeCall((entity.op as any)?.create)
  const literal = (args: { name: string, value: string | number }[]) => 0 === args.length ? '{}' :
    '{ ' + args.map((p) => `${jsKey(p.name)}: ${JSON.stringify(p.value)}`).join(', ') + ' }'
  const SDK = model.Name + 'SDK'
  const E = nom(entity, 'Name')
  const open = 0 === rivals.length
  return `
  test('create-route', async () => {
    const clean = { active: false }
    const given = ${literal(params)}
    const rest = ${literal(rest)}
    const client = ${SDK}.test(undefined, atPath({ clean }))
${open ? `    const dflt = ${SDK}.test(undefined, atPath({ clean, params: given }))` :
      `    console.log('create-route: ${entity.name}.create takes its route parameters from the data alone, as another route takes ${rivals.join(' and ')}')`}
    for (const [ent, data] of [[client.${E}(), { ...given, ...rest }]${
      open ? `, [client.${E}(given), rest], [dflt.${E}(), rest]` : ''}]) {
      const explain = {}
      await ent.create({ ...data }, { explain })
      for (const val of Object.values(given)) {
        assert(String(explain.fetchdef?.url).includes(String(val)), String(explain.fetchdef?.url))
      }
    }
  })
${directRouteTest(model, entity)}`
}


// A direct() call of the create's route, written as the API names its
// placeholders, takes them from the params option under the model's names.
function directRouteTest(model: Model, entity: ModelEntity): string {
  const path = routeDirectPath(model, (entity.op as any)?.create)
  if ('' === path) {
    return ''
  }
  const given = '{ ' + routeParams((entity.op as any)?.create)
    .map((p) => `${jsKey(p.name)}: ${JSON.stringify(p.value)}`).join(', ') + ' }'
  return `
  test('direct-route', async () => {
    const given = ${given}
    const fetchdef = await ${model.Name}SDK.test(undefined, atPath({ params: given }))
      .prepare({ path: ${JSON.stringify(path)}, method: 'GET' })
    for (const val of Object.values(given)) {
      assert(String(fetchdef?.url).includes(String(val)), String(fetchdef?.url ?? fetchdef))
    }
  })
`
}


export {
  TestEntity
}
