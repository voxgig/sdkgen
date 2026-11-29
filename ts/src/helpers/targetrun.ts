import Path from 'node:path'

import * as JostracaModule from 'jostraca'

import { claimedFiles } from './generated'
import type { Claims } from './generated'
import { docInputs } from './doccheck'
import type { DocInputs } from './doccheck'


// One pass of the Root's work: '' is everything that belongs to no target.
type Pass = string

type Gate = {
  pass: Pass
  callsites: boolean
  targets: Set<string>
  seen: boolean
  deferred: Set<string>
}

type Merged = {
  jres: any
  claims: Claims
  docs: DocInputs
  passes: number
}


const META = ['.jostraca', 'jostraca.meta.log']


// The target a child of the Root's Project belongs to: its folder, or the
// `target` prop of a component placed at the project root.
function ownerTarget(spec: any, targets: Set<string>): string | undefined {
  const props = spec?.props
  if ('Folder' === spec?.component?.name && targets.has(props?.name)) {
    return props.name
  }
  const name = props?.target?.name
  return 'string' === typeof name && targets.has(name) ? name : undefined
}


// jostraca consults the filter of a node's parent before it defines a child,
// so every node gets a gate that only a project node applies.
const Steer = JostracaModule.cmp(function Steer(props: any) {
  const { ctx$, gate } = props
  if (!gate.callsites) {
    ctx$.debug = undefined
  }
  let current = ctx$.node
  Object.defineProperty(ctx$, 'node', {
    configurable: true,
    enumerable: true,
    get: () => current,
    set: (node: any) => {
      if (null != node && 'object' === typeof node &&
        !Object.prototype.hasOwnProperty.call(node, 'filter')) {
        node.filter = (spec: any) => 'project' !== node.kind || admit(gate, spec)
      }
      current = node
    },
  })
})


function admit(gate: Gate, spec: any): boolean {
  gate.seen = true
  const owner = ownerTarget(spec, gate.targets)
  if ('' === gate.pass && null != owner) {
    gate.deferred.add(owner)
  }
  return (null == owner ? '' : owner) === gate.pass
}


const Keep = JostracaModule.cmp(function Keep(props: any) {
  props.holder.root = props.ctx$.root
})


// Generates the Root one target at a time, so each target's tree is written
// and released before the next is defined: peak memory is the largest
// target's, not the sum. The output, the claims and the jostraca meta log are
// those of a single pass.
async function generateByTarget(spec: {
  jostraca: any
  jopts: any
  define: () => any
  targets: string[]
  folder: string
  fs: any
  dryrun: boolean
  // jostraca keeps a stack trace on every node while its debug is set.
  callsites: boolean
  each: (jres: any) => void
}): Promise<Merged> {
  const { jostraca, jopts, fs, dryrun } = spec
  const targets = new Set(spec.targets)
  const metapath = Path.join(spec.folder, ...META)
  const prior = !dryrun && fs.existsSync(metapath) ? String(fs.readFileSync(metapath, 'utf8')) : null

  const files: Record<string, string[]> = {}
  const audit: any[] = []
  const claims: Claims = { files: {}, once: [], injected: [], copies: [], scopes: [] }
  const docs: DocInputs = { written: new Set(), copied: [], docs: new Map() }
  let meta: any = undefined
  let when: number | undefined = undefined

  const queue: Pass[] = ['']
  let passes = 0

  while (0 < queue.length) {
    const pass = queue.shift() as Pass
    if (0 < passes && !dryrun) {
      restore(fs, metapath, prior)
    }

    const gate: Gate = { pass, callsites: spec.callsites, targets, seen: false, deferred: new Set() }
    await runPass(spec, gate, (jres: any, root: any) => {
      spec.each(jres)
      when = when ?? jres?.when
      for (const [list, paths] of Object.entries(jres?.files ?? {})) {
        if (Array.isArray(paths)) {
          (files[list] = files[list] ?? []).push(...paths)
        }
      }
      audit.push(...savedEntries(jres))
      mergeClaims(claims, claimedFiles(root, spec.folder))
      docInputs(root, spec.folder, docs)
    })
    passes++
    meta = mergeMeta(meta, dryrun ? undefined : readMeta(fs, metapath))

    if ('' === pass && gate.seen) {
      queue.push(...spec.targets.filter((name: string) => gate.deferred.has(name)))
    }
  }

  if (1 < passes && null != meta) {
    fs.writeFileSync(metapath, JSON.stringify(meta, null, 2))
  }

  return { jres: { files, when, audit: () => audit }, claims, docs, passes }
}


// Its own frame, so nothing of the pass's tree outlives it on the caller's.
async function runPass(spec: any, gate: Gate, take: (jres: any, root: any) => void) {
  const holder: { root?: any } = {}
  const jres = await spec.jostraca.generate(spec.jopts, async () => {
    Steer({ gate })
    await spec.define()
    Keep({ holder })
  })
  take(jres, holder.root)
}


function savedEntries(jres: any): any[] {
  const audit = 'function' === typeof jres?.audit ? jres.audit() : []
  return (Array.isArray(audit) ? audit : [])
    .filter((entry: any) => 'string' === typeof entry?.[1]?.action &&
      'string' === typeof entry?.[1]?.path)
    .map((entry: any) => [entry[0], { action: entry[1].action, path: entry[1].path }])
}


function mergeClaims(into: Claims, from: Claims) {
  Object.assign(into.files, from.files)
  into.once.push(...from.once)
  into.injected.push(...from.injected)
  into.copies.push(...from.copies)
  into.scopes.push(...from.scopes)
}


function restore(fs: any, path: string, text: string | null) {
  if (null != text) {
    fs.writeFileSync(path, text)
  }
  else if (fs.existsSync(path)) {
    fs.unlinkSync(path)
  }
}


function readMeta(fs: any, path: string): any {
  try {
    return fs.existsSync(path) ? JSON.parse(String(fs.readFileSync(path, 'utf8'))) : undefined
  }
  catch {
    return undefined
  }
}


function mergeMeta(into: any, next: any): any {
  if (null == next) {
    return into
  }
  return null == into ? next : { ...next, files: { ...into.files, ...next.files } }
}


export type {
  Merged,
}

export {
  generateByTarget,
  ownerTarget,
}
