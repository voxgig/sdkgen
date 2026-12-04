// Builds apidef's model for one of its own test definitions and writes its entities and flows
// as JSON, for a lane to render as model text.
//   node build-json.js <apidef>/ts <def file name> <out file>
const Path = require('node:path')
const Fs = require('node:fs')
const Os = require('node:os')
const apidefTs = Path.resolve(process.argv[2])
const DEF = process.argv[3]
const out = Path.resolve(process.argv[4])
const { ApiDef } = require(Path.join(apidefTs, 'dist', 'apidef'))
const version = require(Path.join(apidefTs, 'package.json')).version
const HEAD = ['@"' + Path.join(apidefTs, '..', 'model', 'guide.aontu') + '"', '@"./base-guide.aontu"', ''].join('\n')
;(async () => {
  const dir = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'apidef-shape-'))
  const folder = Path.join(dir, 'model')
  Fs.mkdirSync(Path.join(folder, 'guide'), { recursive: true })
  Fs.mkdirSync(Path.join(dir, 'def'))
  Fs.copyFileSync(Path.join(apidefTs, 'test', 'def', DEF), Path.join(dir, 'def', DEF))
  Fs.writeFileSync(Path.join(folder, 'guide', 'guide.aontu'), HEAD)
  const run = await ApiDef.makeBuild({ folder })
  const bres = await run({ name: 'shape', def: DEF }, { spec: { base: folder, buildargs: { apidef: { ctrl: {
    step: { parse: true, guide: true, transformers: true, builders: false, generate: false } } } } } }, {})
  if (true !== bres.ok) throw new Error(String(bres.err && bres.err.message))
  const kit = bres.apimodel.main.kit
  const entity = {}
  for (const name of Object.keys(kit.entity || {}).sort()) {
    const ent = { ...kit.entity[name] }
    delete ent.relations
    entity[name] = ent
  }
  const flow = {}
  for (const name of Object.keys(kit.flow || {}).sort()) flow[name] = kit.flow[name]
  Fs.writeFileSync(out, JSON.stringify({
    from: 'the model @voxgig/apidef ' + version + ' builds from its own ts/test/def/' + DEF +
      ', with no guide entry; each entity\'s relations are left out',
    entity, flow,
  }, null, 2) + '\n')
  Fs.rmSync(dir, { recursive: true, force: true })
})().catch((err) => { console.error(err); process.exit(1) })
