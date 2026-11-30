// Generates a large SDK for several targets into a fresh folder, run under a
// heap limit by heap.test.ts. Argument: entities, targets (comma-separated),
// output folder.
import Fs from 'node:fs'
import Path from 'node:path'

import { Aontu } from 'aontu'

import { SdkGen, applyFacts } from '../dist/sdkgen.js'
import { API_MODEL, STAGE, SCAFFOLD, makeRoot, makeLog } from './generateharness'


function largeModel(count: number, targets: string[]): any {
  const start = API_MODEL.indexOf('main: kit: entity: planet: {')
  const flow = API_MODEL.indexOf('main: kit: flow: BasicPlanetFlow: {')
  const planet = API_MODEL.slice(start, API_MODEL.indexOf('# Singleton')) + '\n' +
    API_MODEL.slice(flow, API_MODEL.indexOf('\n}\n', flow) + 3)

  const entities: string[] = []
  for (let i = 0; i < count; i++) {
    const name = 'thing' + String(i).padStart(4, '0')
    entities.push(planet.replace(/planet/g, name)
      .replace(/Planet/g, name.charAt(0).toUpperCase() + name.slice(1)))
  }

  const src = [
    '@"@voxgig/apidef/model/apidef.aontu"',
    '@"../../../model/sdkgen.aontu"',
    ...targets.map((t) => `@"target/${t}.aontu"`),
    '@"feature/test.aontu"',
    '@"feature/log.aontu"',
    API_MODEL,
    ...entities,
  ].join('\n')

  const path = Path.join(STAGE, '.sdk', 'model', 'heap-test-' + process.pid + '.aontu')
  Fs.writeFileSync(path, src)
  try {
    const errs: any[] = []
    const model = new Aontu().generate(src, { path, errs })
    if (0 < errs.length) {
      throw new Error('fixture model did not compile: ' + errs.map((e: any) => e.msg).join(' | '))
    }
    return applyFacts(model)
  }
  finally {
    Fs.rmSync(path, { force: true })
  }
}


async function main() {
  const [count, targets, out] = process.argv.slice(2)
  const names = targets.split(',')
  const model = largeModel(Number(count), names)

  Fs.mkdirSync(Path.join(out, '.sdk'), { recursive: true })
  Fs.symlinkSync(Path.join(STAGE, '.sdk', 'dist'), Path.join(out, '.sdk', 'dist'), 'junction')

  process.chdir(SCAFFOLD)
  const sdkgen = SdkGen({ fs: Fs, folder: out, root: '', pino: makeLog() } as any)
  await sdkgen.generate({ model, root: makeRoot() })

  const heap = Math.round(process.memoryUsage().heapUsed / 1048576)
  console.log(JSON.stringify({ generated: names.filter((t) => Fs.existsSync(Path.join(out, t))), heap }))
}


main().catch((err: any) => {
  console.error(err)
  process.exit(1)
})
