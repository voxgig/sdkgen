import { test, describe } from 'node:test'
import { deepStrictEqual, ok, strictEqual } from 'node:assert'

import Path from 'node:path'

import { memfs } from 'memfs'
import { Project, names } from 'jostraca'

import { KIT } from '@voxgig/apidef'

import { ReadmeTop, SdkGen, cmp } from '../dist/sdkgen.js'
import { STAGE, DOC_MODELS, makeModel, makeLog, layeredFs } from './generateharness'


// Only the root README, which needs no target's own components.
const TopOnly = cmp(function TopOnly(props: any) {
  const { model, ctx$ } = props
  model.const = { name: model.name }
  names(model.const, model.name)
  names(model, model.name)
  ctx$.model = model
  ctx$.stdrep = {}
  Project({}, () => ReadmeTop({}))
})


async function rootReadme(extra = '', change?: (model: any) => void): Promise<string> {
  const { fs, vol } = memfs({})
  const sdkgen = SdkGen({ fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog([]) })
  const model = makeModel(['ts', 'go'], undefined, extra)
  if (null != change) {
    change(model)
  }
  await sdkgen.generate({ model, root: TopOnly })
  const files = vol.toJSON() as Record<string, string>
  const path = Object.keys(files).find((file) => 'README.md' === Path.relative(STAGE, file))
  return files[path as string]
}


// A satellite nested under planet; record and utility stay active beside them.
const NESTED = DOC_MODELS.find(([name]: [string, string | undefined]) => 'nested' === name)![1]!

const off = (...names: string[]) => names.map((name) => '\nmain: kit: entity: ' + name + ': active: false').join('')

const PAIR_ONLY = NESTED + off('record', 'utility')

const REPO = 'https://github.com/voxgig-sdk/demo-sdk'

const INTRO = 'The semantic entities of the Demo API, and the links between them. ' +
  'An arrow\'s label says where its link appears: `param`, the entity\'s path takes the other\'s id. ' +
  'Select an entity to go to its row in [Entities](#entities).'

const BLOCK = [
  '```mermaid',
  'flowchart LR',
  '  e_planet["Planet"]',
  '  e_satellite["Satellite"]',
  '  e_planet -- param --> e_satellite',
  `  click e_planet href "${REPO}#entity-planet"`,
  `  click e_satellite href "${REPO}#entity-satellite"`,
  '```',
  '',
].join('\n')

function block(readme: string): string {
  const from = readme.indexOf('```mermaid')
  return from < 0 ? '' : readme.slice(from, readme.indexOf('```\n', from + 3) + 4)
}

// The line above the diagram.
function intro(readme: string): string {
  const at = readme.indexOf('\n\n```mermaid')
  return at < 0 ? '' : readme.slice(readme.lastIndexOf('\n\n', at - 1) + 2, at)
}

// The names in the Entities table, in its order, each with the anchor of its row.
function listed(readme: string): string[] {
  const from = readme.indexOf('## Entities\n')
  const table = readme.slice(from, readme.indexOf('\n## ', from + 1))
  return [...table.matchAll(/^\| (?:<a id="([\w-]+)"><\/a>)?\*\*(\w+)\*\* \|/gm)]
    .map((m) => m[2] + (null == m[1] ? '' : '#' + m[1]))
}

const LINK = /^ {2}click (\w+) href "([^"]*)"$/gm


describe('the entity diagram of the root README', () => {

  test('a model with no link between entities draws each of them, without arrows', async () => {
    const readme = await rootReadme()
    const names = listed(readme).map((name) => name.split('#')[0])
    ok(2 < names.length, 'the fixture has too few entities')
    const drawn = block(readme)
    for (const name of names) {
      ok(drawn.includes('["' + name + '"]'), name + ' is not drawn:\n' + drawn)
    }
    ok(!drawn.includes('-->'))
    strictEqual(intro(readme),
      'The semantic entities of the Demo API. Select an entity to go to its row in [Entities](#entities).')
    ok(!/^Also: /m.test(readme))
  })

  test('linked entities are drawn after the introduction, the rest beside them', async () => {
    const readme = await rootReadme(NESTED)
    strictEqual(intro(readme), INTRO)
    const drawn = block(readme)
    ok(drawn.includes('  e_planet -- param --> e_satellite\n'))
    ok(drawn.includes('  e_record ~~~ e_utility\n'), drawn)
    ok(!/^Also: /m.test(readme))

    const at = (text: string) => {
      const i = readme.indexOf(text)
      ok(0 <= i, 'the README lacks: ' + text)
      return i
    }
    ok(at('# ') < at(INTRO))
    ok(at(INTRO) < at('```mermaid'))
    ok(at('```mermaid') < at('\n> '), 'the diagram is not above the line that lists the SDKs')
    ok(at('\n> ') < at('## Entities'))
  })

  test('each box leads to its own row of the Entities table, by an absolute link', async () => {
    const readme = await rootReadme(NESTED)
    const links = [...block(readme).matchAll(LINK)].map((m) => m[1] + ' ' + m[2])
    deepStrictEqual(links, ['planet', 'satellite', 'record', 'utility']
      .map((name) => `e_${name} ${REPO}#entity-${name}`))
    deepStrictEqual(listed(readme), ['Planet', 'Record', 'Satellite', 'Utility']
      .map((name) => name + '#entity-' + name.toLowerCase()))
  })

  test('the legend names each kind the arrows use, in the order they first use them', async () => {
    const PLANET = '$.main.kit.entity.planet'
    const readme = await rootReadme(NESTED, (model: any) => {
      model.main[KIT].entity.satellite.relations = { ancestors: [[{ kind: 'field', via: 'planet_id', entity: PLANET }]] }
      model.main[KIT].entity.record.relations = { ancestors: [[{ kind: 'segment', entity: PLANET }]] }
    })
    strictEqual(intro(readme), 'The semantic entities of the Demo API, and the links between them. ' +
      'An arrow\'s label says where its link appears: `segment`, the entity\'s path sits under the other\'s; ' +
      '`field`, a field holds the other entity\'s id. Select an entity to go to its row in [Entities](#entities).')
  })

  test('entities past what the diagram draws are counted in one box that leads to the table', async () => {
    // Thirteen more beside record and utility: fifteen with no link, past the twelve drawn.
    const readme = await rootReadme(NESTED, (model: any) => {
      for (let i = 0; i < 13; i++) {
        const name = 'extra' + String(i).padStart(2, '0')
        model.main[KIT].entity[name] = { ...model.main[KIT].entity.utility, name }
      }
    })
    const drawn = block(readme)
    ok(drawn.includes('  m_rest("15 more entities")\n'), drawn)
    ok(drawn.includes(`  click m_rest href "${REPO}#entities"\n`), drawn)
    ok(!readme.includes('entities drawn'))
  })

  test('the introduction names the API as its title does', async () => {
    const opening = async (title: string) =>
      intro(await rootReadme(PAIR_ONLY + `\nmain: kit: text: title: '${title}'`)).split('.')[0]
    strictEqual(await opening('SolarAPI'), 'The semantic entities of the SolarAPI, and the links between them')
    strictEqual(await opening('Solar Planets'),
      'The semantic entities of the Solar Planets API, and the links between them')
  })

  test('a model of one entity has no diagram, and its table no anchors', async () => {
    const readme = await rootReadme(NESTED + off('planet', 'record', 'utility'))
    ok(!readme.includes('```mermaid'))
    ok(!readme.includes('The semantic entities'))
    deepStrictEqual(listed(readme), ['Satellite'])
  })

  test('a project switches the diagram off in its model', async () => {
    const readme = await rootReadme(NESTED + '\nmain: kit: diagram: active: false')
    ok(!readme.includes('```mermaid'))
    ok(!readme.includes('The semantic entities'))
    deepStrictEqual(listed(readme), ['Planet', 'Record', 'Satellite', 'Utility'])
  })

  test('a repository on another host has a diagram without links', async () => {
    const readme = await rootReadme(NESTED + "\nmain: kit: repo: host: 'gitlab.com'")
    ok(block(readme).includes('e_planet -- param --> e_satellite'))
    deepStrictEqual([...block(readme).matchAll(LINK)], [])
    ok(!intro(readme).includes('Select'), intro(readme))
    deepStrictEqual(listed(readme), ['Planet', 'Record', 'Satellite', 'Utility'])
  })

  test('a link to an entity the SDK leaves out is not drawn', async () => {
    const readme = await rootReadme(NESTED + off('planet'))
    ok(readme.includes('```mermaid'))
    ok(!block(readme).includes('-->'))
    ok(!block(readme).includes('e_planet'))
    ok(listed(readme).some((name) => name.startsWith('Satellite')))
  })

  test('a diagram that draws every entity is complete with the pair alone', async () => {
    const readme = await rootReadme(PAIR_ONLY)
    strictEqual(block(readme), BLOCK)
    deepStrictEqual(listed(readme).map((name) => name.split('#')[0]), ['Planet', 'Satellite'])
  })
})
