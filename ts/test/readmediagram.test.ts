import { test, describe } from 'node:test'
import { ok, strictEqual } from 'node:assert'

import Path from 'node:path'

import { memfs } from 'memfs'
import { Project, names } from 'jostraca'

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


async function rootReadme(extra = ''): Promise<string> {
  const { fs, vol } = memfs({})
  const sdkgen = SdkGen({ fs: layeredFs(fs), folder: STAGE, root: '', pino: makeLog([]) })
  await sdkgen.generate({ model: makeModel(['ts', 'go'], undefined, extra), root: TopOnly })
  const files = vol.toJSON() as Record<string, string>
  const path = Object.keys(files).find((file) => 'README.md' === Path.relative(STAGE, file))
  return files[path as string]
}


// A satellite nested under planet; record and utility stay active beside them.
const NESTED = DOC_MODELS.find(([name]: [string, string | undefined]) => 'nested' === name)![1]!

const PAIR_ONLY = NESTED + ['record', 'utility']
  .map((name) => '\nmain: kit: entity: ' + name + ': active: false').join('')

const BLOCK = [
  '```mermaid',
  'flowchart LR',
  '  e_planet["Planet"]',
  '  e_satellite["Satellite"]',
  '  e_planet -- param --> e_satellite',
  '```',
  '',
].join('\n')

function block(readme: string): string {
  const from = readme.indexOf('```mermaid')
  return from < 0 ? '' : readme.slice(from, readme.indexOf('```\n', from + 3) + 4)
}

// The names in the Entities table, in its order.
function listed(readme: string): string[] {
  const from = readme.indexOf('## Entities\n')
  const table = readme.slice(from, readme.indexOf('\n## ', from + 1))
  return [...table.matchAll(/^\| \*\*(\w+)\*\* \|/gm)].map((m) => m[1])
}


describe('the entity diagram of the root README', () => {

  test('a model with no link between entities has no diagram', async () => {
    const readme = await rootReadme()
    ok(!readme.includes('```mermaid'), 'a diagram was written for unlinked entities')
    ok(!/^Also: /m.test(readme))
  })

  test('linked entities are drawn after the introduction, the rest named in a line', async () => {
    const readme = await rootReadme(NESTED)
    strictEqual(block(readme), BLOCK)

    const also = /^Also: (.*)\.$/m.exec(readme)
    ok(null != also, 'no line names the entities left out of the diagram')
    const rest = listed(readme).filter((name) => 'Planet' !== name && 'Satellite' !== name)
    ok(0 < rest.length, 'the fixture has no entity besides the linked pair')
    strictEqual(also![1], rest.join(', '))

    const at = (text: string) => {
      const i = readme.indexOf(text)
      ok(0 <= i, 'the README lacks: ' + text)
      return i
    }
    ok(at('# ') < at('```mermaid'))
    ok(at('```mermaid') < at('Also: '))
    ok(at('Also: ') < at('\n> '), 'the diagram is not above the line that lists the SDKs')
    ok(at('\n> ') < at('## Entities'))
  })

  test('no line follows a diagram that draws every entity', async () => {
    const readme = await rootReadme(PAIR_ONLY)
    strictEqual(block(readme), BLOCK)
    strictEqual(listed(readme).join(), 'Planet,Satellite')
    ok(!/^Also: /m.test(readme))
    ok(!readme.includes('entities drawn'))
  })

  test('a project switches the diagram off in its model', async () => {
    const readme = await rootReadme(NESTED + '\nmain: kit: diagram: active: false')
    ok(!readme.includes('```mermaid'))
    ok(!/^Also: /m.test(readme))
    ok(readme.includes('## Entities'))
  })

  test('a link to an entity the SDK leaves out is not drawn', async () => {
    const readme = await rootReadme(NESTED + '\nmain: kit: entity: planet: active: false')
    ok(!readme.includes('```mermaid'))
    ok(!/^Also: /m.test(readme))
    ok(listed(readme).includes('Satellite'))
  })
})
