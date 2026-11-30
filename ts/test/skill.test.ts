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
