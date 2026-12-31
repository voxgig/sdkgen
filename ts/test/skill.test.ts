import { test, describe } from 'node:test'
import { ok, strictEqual } from 'node:assert'

import { Jostraca, Project, File } from 'jostraca'
import { memfs } from 'memfs'

import { applyFacts } from '../dist/sdkgen.js'
import { Skill, skillName } from '../dist/cmp/Skill.js'
import { agentPrompt } from '../dist/cmp/ReadmeAgentSetup.js'
import { ReadmeTopDirect } from '../dist/cmp/ReadmeTop.js'
import { wrapText } from '../dist/helpers/text.js'


const noop = () => {}
const log: any = {
  info: noop, debug: noop, warn: noop, error: noop, trace: noop, fatal: noop,
  child() { return log },
}

const OUT = { path: '', root: false }

// lean, from the language pack, has no entity instance to return.
function makeModel(ops = true, list = ops) {
  return applyFacts({
    name: 'demo', Name: 'Demo', const: { Name: 'Demo' },
    main: { kit: {
      target: {
        ts: { active: true, name: 'ts', title: 'TypeScript', ext: 'ts', output: OUT },
        go: { active: true, name: 'go', title: 'Go', ext: 'go', srcfeature: false, output: OUT },
        lean: { active: true, name: 'lean', title: 'Lean', ext: 'lean', output: OUT },
      },
      feature: {},
      entity: {
        planet: {
          active: true, name: 'planet', Name: 'Planet',
          op: { load: { active: ops }, list: { active: list } },
        },
      },
    } },
  })
}

const point = (m: string, o: string, more: any = {}) => ({
  m, o, s: o.split('/').slice(1).map((part) => part.startsWith('{') ? { var: part.slice(1, -1) } : { lit: part }),
  g: { params: [] }, ...more,
})
const action = (name: string, pt: any) => ({ ...pt, q: { ...pt.q, $action: name } })
const FILE = { kind: 'raw', media: 'image/png', binary: true }

// An API of these entities, each given by the points of its operations.
function shop(entities: Record<string, Record<string, any[]>>, more: any = {}): any {
  const { main: { kit: { target } } } = makeModel() as any
  for (const name of ['ts', 'go']) {
    target[name] = { ...target[name], codec: { tier: 'resumable' } }
  }
  return applyFacts({
    name: 'demo', Name: 'Demo', const: { Name: 'Demo' },
    main: { kit: { target, feature: {}, ...more, entity: Object.fromEntries(Object.entries(entities).map(
      ([name, op]) => [name, { active: true, name, Name: name[0].toUpperCase() + name.slice(1),
        op: Object.fromEntries(Object.entries(op).map(([o, points]) => [o, { name: o, points }])) }])) } },
  } as any)
}

const flat = (text: string) => text.replace(/\s+/g, ' ')

async function skill(model: any, props: any): Promise<string> {
  const { fs, vol } = memfs({})
  const targets = model.main.kit.target
  const resolved = null != props.target ? { target: targets[props.target] }
    : { targets: props.targets.map((name: string) => targets[name]) }
  await Jostraca().generate({ fs: () => fs, folder: '/x', model, log }, () => {
    Project({ folder: 'p' }, () => Skill(resolved))
  })
  const files = vol.toJSON() as Record<string, string>
  const key = Object.keys(files).find((k) => k.endsWith('SKILL.md'))
  ok(null != key, 'no SKILL.md generated')
  return flat(files[key!])
}


describe('skillName', () => {
  test('the repository then the target, in the skill name grammar', () => {
    strictEqual(skillName('Voxgig_SolarDemo'), 'voxgig-solardemo')
    strictEqual(skillName('Voxgig_SolarDemo', 'ts'), 'voxgig-solardemo-ts')
  })

  test('a long repository name keeps the target suffix within the limit', () => {
    const repo = 'customer-facing-enterprise-integration-platform-client-library-sdk'
    const names = [skillName(repo), skillName(repo, 'go'), skillName(repo, 'ts')]
    for (const name of names) {
      ok(name.length <= 64 && /^[a-z0-9]+(-[a-z0-9]+)*$/.test(name), name)
    }
    ok(names[1].endsWith('-go') && names[2].endsWith('-ts'), names.join(' '))
    strictEqual(new Set(names).size, names.length, 'two skills share a name: ' + names.join(' '))
  })
})


describe('Skill rules', () => {
  test('a target whose operations return entities states the entity contract', async () => {
    const text = await skill(makeModel(), { target: 'ts' })
    ok(text.includes("read through the entity's data accessor"), text)
    ok(!text.includes('plain value'), text)
  })

  test('list is named only where an entity has it', async () => {
    const text = await skill(makeModel(true, false), { target: 'ts' })
    ok(text.includes("the record is read through the entity's data accessor"), text)
    ok(!/per record/.test(text), text)
  })

  test('lean: operations return a plain value, with no data accessor', async () => {
    const text = await skill(makeModel(), { target: 'lean' })
    ok(text.includes('Every entity operation returns its result as a plain value'), text)
    ok(!text.includes('returns the entity, not plain data'), text)
  })

  test('the root skill qualifies the contract for the targets that return values', async () => {
    const text = await skill(makeModel(), { targets: ['ts', 'go', 'lean'] })
    ok(text.includes("read through the entity's data accessor"), text)
    ok(text.includes('In Lean, an operation returns its result as a plain value'), text)
  })

  test('an SDK with no entity operation is told to use the direct method', async () => {
    const text = await skill(makeModel(false), { targets: ['ts', 'go'] })
    ok(text.includes('No entity carries an operation'), text)
    ok(!text.includes('Every entity operation'), text)
  })
})


describe('what the skill says of an entity', () => {
  test('its table shows the route of a plain call, wherever the model lists it', async () => {
    const text = await skill(shop({ pet: {
      load: [point('GET', '/shelves/{shelfId}/pets/{petId}'), point('GET', '/pets/{petId}')],
      create: [point('POST', '/pets/{petId}'), point('POST', '/pets')],
    } }), { target: 'ts' })
    ok(text.includes('| `load` | GET | `/pets/{petId}` | | `create` | POST | `/pets` |'), text)
    ok(!/Actions|An action|binary|No operation|No entity/.test(text), text)
  })

  test('its actions stand beneath their operation, and a rule says how to call one', async () => {
    const model = shop({
      pet: {
        list: [action('find_by_tag', point('GET', '/pets/findByTag')), action('find_by_status', point('GET', '/pets/findByStatus'))],
        load: [point('GET', '/pets/{petId}')],
        create: [point('POST', '/pets'), action('adopt', point('POST', '/pets/{petId}/adopt')), action('adopt', point('POST', '/adoptions'))],
      },
    })
    const text = await skill(model, { target: 'ts' })
    ok(text.includes('| `create` | POST | `/pets` | Actions, by operation: ' +
      '- `list`: `find_by_status`, `find_by_tag` - `create`: `adopt` '), text)
    ok(text.includes('An action is an endpoint that a call uses only when it asks for it by name: pass the name as `$action` to its operation'), text)
    ok(text.includes('`list` returns one entity per record'), text)
  })

  // Once told that it had no operation, though a call by name reaches each endpoint.
  test('an entity with actions alone is not said to have no operation', async () => {
    const store = { store: { load: [action('inventory', point('GET', '/store/inventory'))] } }
    for (const target of ['ts', 'lean']) {
      const text = await skill(shop(store), { target })
      ok(text.includes('### Store Actions, by operation: - `load`: `inventory` '), text)
      ok(!/No operation|No entity carries|reaches no route/.test(text), text)
    }
    const text = await skill(shop(store), { target: 'ts' })
    ok(text.includes("The client's direct method sends a request to a route no entity covers"), text)
    ok(text.includes('Every entity operation returns the entity'), text)
  })

  test('a file is called through its slot, where an SDK moves files', async () => {
    const model = () => shop({
      photo: { load: [point('GET', '/photos/{id}/file', { rs: FILE })] },
      video: {
        load: [point('GET', '/videos/{id}'), action('poster', point('GET', '/videos/{id}/poster', { rs: FILE }))],
        update: [action('poster', point('PUT', '/videos/{id}/poster', { rb: FILE })), action('trim', point('PUT', '/videos/{id}/trim'))],
      },
    })
    const text = await skill(model(), { target: 'ts' })
    ok(text.includes('### Photo Its binary handle moves its file. ### Video'), text)
    ok(text.includes('Actions, by operation: - `update`: `trim` Slots of its binary handle: `poster`.'), text)
    ok(text.includes("the entity's binary handle reads and writes it, as REFERENCE.md shows under Files"), text)
    ok(!text.includes('the entity\'s match holds'), text)
    const lean = await skill(model(), { target: 'lean' })
    ok(!/binary/.test(lean) && lean.includes('### Photo No operation'), lean)
  })

  test('a file that data makes is told to be asked for with the entity\'s match', async () => {
    const model = shop({
      invoice: { load: [point('GET', '/invoices/{id}')],
        create: [action('render', point('POST', '/invoices/{id}/render', { rs: FILE }))] },
      speech: { create: [point('POST', '/speech', { rs: FILE })] },
    })
    const text = await skill(model, { target: 'ts' })
    ok(text.includes('as REFERENCE.md shows under Files. Where another operation than `load` answers the file, ' +
      'the entity\'s match holds what that operation sends.'), text)
    ok(text.includes('| `load` | GET | `/invoices/{id}` | Slots of its binary handle: `render`.'), text)
    ok(text.includes('### Speech Its binary handle moves its file.') && !text.includes('Actions, by operation'), text)
  })
})


// lean's client has no direct or prepare method; no text may send a reader there.
describe('direct method', () => {
  test('lean: every call is an entity operation', async () => {
    const text = await skill(makeModel(), { target: 'lean' })
    ok(text.includes('The client has no direct or prepare method: every call is an entity operation.'), text)
    ok(!text.includes("The client's direct method"), text)
  })

  test('lean with no operation reaches no route, through direct() or otherwise', async () => {
    const text = await skill(makeModel(false), { target: 'lean' })
    ok(text.includes('the client has no direct method, so this SDK reaches no route'), text)
    ok(text.includes('No operation, and this SDK has no `direct()` to reach its routes.'), text)
    ok(!/reach its routes with `direct\(\)`|through the client's direct method/.test(text), text)
  })

  test('the root skill names the targets without one', async () => {
    const text = await skill(makeModel(), { targets: ['ts', 'go', 'lean'] })
    ok(text.includes("The client's direct method sends a request"), text)
    ok(text.includes('In Lean, the client has neither method: every call is an entity operation.'), text)
    const bare = await skill(makeModel(false), { targets: ['ts', 'go', 'lean'] })
    ok(bare.includes('No operation; reach its routes with `direct()`, which Lean does not have.'), bare)
  })

  test('the agent prompt asks lean for no direct call', () => {
    const model = makeModel(false)
    const t = model.main.kit.target
    const lean = flat(agentPrompt(model, [t.lean]))
    ok(lean.includes('with no entity operation and no direct method'), lean)
    ok(!lean.includes("through the client's direct method"), lean)
    const mixed = flat(agentPrompt(model, [t.ts, t.lean]))
    ok(mixed.includes("calls one route through the client's direct method"), mixed)
    ok(mixed.includes('In Lean, which has no direct method'), mixed)
  })

  test('the root README names the targets without one', async () => {
    const model = makeModel()
    const t = model.main.kit.target
    const render = async (sdkTargets: any[]) => {
      const { fs, vol } = memfs({})
      await Jostraca().generate({ fs: () => fs, folder: '/x', model, log }, () => {
        Project({ folder: 'p' }, () => File({ name: 'README.md' }, () =>
          ReadmeTopDirect({ s: { ctx$: { model }, sdkTargets } })))
      })
      const files = vol.toJSON() as Record<string, string>
      return flat(Object.entries(files).filter(([k]) => !k.includes('/.jostraca/'))
        .map(([, v]) => v).join(''))
    }
    ok((await render([t.ts, t.lean])).includes('The Lean SDK has neither: every call there is an entity operation.'))
    ok(!(await render([t.ts, t.go])).includes('neither'))
  })
})


describe('agent prompt', () => {
  test('the result sentence follows the targets', () => {
    const model = makeModel()
    const t = model.main.kit.target
    ok(flat(agentPrompt(model, [t.ts])).includes('Entity operations return the entity, not plain data.'))
    ok(flat(agentPrompt(model, [t.lean])).includes('as a plain value, not an entity instance.'))
    ok(flat(agentPrompt(model, [t.ts, t.lean])).includes('except in Lean, where they return the result as a plain value.'))
  })

  test('an SDK with no entity operation asks for a direct call', () => {
    const model = makeModel(false)
    const text = flat(agentPrompt(model, [model.main.kit.target.ts]))
    ok(text.includes("calls one route through the client's direct method"), text)
    ok(!text.includes('Entity operations'), text)
  })
})


describe('wrapText', () => {
  test('wraps greedily, counting the line leads', () => {
    strictEqual(wrapText('aa bb cc dd', 5), 'aa bb\ncc dd')
    strictEqual(wrapText('aa bb cc', 7, '- ', '  '), '- aa bb\n  cc')
    strictEqual(wrapText('one', 72), 'one')
  })
})
