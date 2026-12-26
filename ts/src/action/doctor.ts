import { kindCollection } from '../helpers/kindCollection'

import Fs from 'node:fs'
import Path from 'node:path'

import { template } from 'jostraca'

import {
  KIT
} from '../types'

import type {
  ActionContext,
  ActionResult,
} from '../types'

import { SdkGenError } from '../utility'

import { templateReplacements, provenanceReplace } from '../helpers/stdrep'

import {
  trimFeatures,
  aliasCmpText,
  aliasCmpName,
} from './target'

import {
  recordedRef, KINDS, kindDef, kindTrees, installedModelText,
} from './kind'
import type { TreeDef } from './kind'

import { resolveSource } from './resolve'
import type { Source } from './resolve'

import {
  definitionPath, definitionNames, indexName, migrateIncludes,
  includePaths,
} from '../helpers/definition'

import { compileModel, slashComments } from '../helpers/modelcheck'

import { packageRoot } from '../helpers/shipped'

import { findFeatureSources, featureExcludes } from '../helpers/featureSource'

import { isJunk } from '../helpers/junk'

import {
  readCopies, untouched, itemKey, ignoredLog, IGNORED_LOG, projectCopyMode,
} from './copies'
import type { CopyRecord } from './copies'

import { MERGE } from '../helpers/copymerge'

import { compareVersions } from '../helpers/semver'

import { isTypeScript, missingExports } from '../helpers/exportnames'

import { untestedTargets } from '../helpers/targetguard'
import type { BrokenTarget } from '../helpers/targetguard'

import { entityCollection } from '../helpers/opShape'


const IGNORED_RE = /(~|-jostraca-off)$/

function ignoredEntry(name: string): boolean {
  return IGNORED_RE.test(name) || isJunk(name)
}

// Components and fragments the scaffold has stopped shipping. Nothing loads a
// copy, so it is stale whoever wrote it, an add from before the copy record too.
const RETIRED_RE =
  /^(ReadmeOptions_[^/]+\.ts|fragment\/SdkError\.fragment\.(go|lua|pm|php|py|rb))$/

// Extensions jostraca copies byte-for-byte. Comparing them as text would
// report spurious differences, so they are compared by raw bytes.
const BINARY_RE = /\.(png|jpg|jpeg|gif|ico|pdf|zip|gz|woff2?|ttf|eot|wasm)$/i


const ROOT_COMPONENTS: [string, string][] = [
  ['ReadmeTop', 'the assembled root README (quickstart, howto, test, package table)'],
  ['AgentGuideTop', 'the root AGENTS.md / CLAUDE.md agent guides'],
  ['License', 'the root LICENSE'],
  ['Security', 'the root SECURITY.md'],
  ['Changelog', 'the root CHANGELOG.md'],
  ['Deploy', 'the release/publish recipes'],
]


// What the check found, by category. Categories 1-3 are drift; `additive` is
// the project's own work and is reported separately, never as a problem.
type DoctorReport = {
  // `.sdk/src/cmp/**`, or a target's own `.sdk/model/target/<t>.aontu`, that
  // differs from the scaffold. `target add` will silently revert every one of
  // these.
  forked: string[]

  // `.sdk/tm/**` that differs from the scaffold AFTER the same substitution
  // `target add` applies.
  edited: string[]

  stale: string[]

  missing: string[]

  additive: string[]

  superseded: string[]

  // Root-level components this sdkgen provides that the project's root
  // wiring never calls. Informational: opting out is legitimate.
  unwired: string[]

  orphanModel: string[]

  // A copy that differs from the scaffold ONLY in its provenance lines —
  // written before `base`/`origname` were stamped, so the project changed
  // nothing and `target add` will bring it up to date. Informational: this
  // exists so the provenance rollout does not read as a fork in every
  // project at once.
  resyncPending: string[]

  // An ALIASED target's model file differs from what its origin would
  // produce. Informational: that file is project-owned, and differentiating
  // it is what an alias is FOR.
  aliasedDiff: string[]

  // Of those, a file lacking slots its origin's file declares. An add keeps
  // the file, so a slot added since never reaches it. Informational.
  aliasedBehind: { file: string, slots: string[] }[]

  // Differs from its source, but the copy record shows it untouched since an
  // add wrote it: the source moved on, so refreshing it discards nothing.
  outdated: string[]

  // As outdated, but copied from a newer release of the package than the one
  // installed: a refresh would put older copies back.
  ahead: string[]

  // The forked and edited findings the copy record has no entry for, so
  // nothing shows whether the project changed them.
  unrecorded: string[]

  // In merge mode, the forked and edited copies the record shows the project
  // changed after an add wrote them. An add merges into these, so they are
  // the project's own, not drift.
  customized: string[]

  // Customized TypeScript copies that lack a name their source exports, so a
  // copy importing it does not compile.
  unfolded: Unfolded[]

  // Items whose copies this generator's record dates from before COPY_FLOOR.
  belowFloor: string[]

  // Item model files that do not compile, so the model leaves the item out.
  unreadable: Unreadable[]

  // Declared items whose source is not installed; their copies are kept.
  unresolved: string[]

  // Per item with findings, keyed `<kind>/<name>`.
  byItem: Record<string, ItemDrift>

  // `.sdk/.gitignore` hides the copy record from git. Informational.
  ignoredLog: boolean

  // Active SDK targets the model gives no active `test` feature, which
  // generate refuses.
  untested: string[]

  ok: boolean

  // The closing line: each kind of drift counted, with the step that clears it.
  summary: string
}


type ItemDrift = {
  // The package the item resolves to now, which is what refreshes it.
  package?: string

  // The version its copies came from, and the version installed now.
  from?: string
  to?: string

  outdated: number

  ahead: number

  // Forked, edited, missing and stale files.
  changed: number

  customized: number

  belowFloor?: boolean

  unresolved?: string
}


type Unreadable = {
  file: string
  item: string
  error: string
  oldSyntax: boolean
}


// The oldest release of this generator whose component copies build with it.
const COPY_FLOOR = '4.23.0'

// The oldest release whose copied model files this generator reads.
const MODEL_FLOOR = '1.3.18'

const SHIPPED_PACKAGE: string =
  JSON.parse(Fs.readFileSync(Path.join(packageRoot(), 'package.json'), 'utf8')).name


type Unfolded = {
  file: string
  item: string
  names: string[]
}

type Category = 'forked' | 'edited' | 'missing' | 'stale'

type Found = (category: Category, label: string, lacking?: () => string[]) => void


const CMD_MAP: any = {
  check: cmd_doctor_check,
  prune: cmd_doctor_prune,
}


async function action_doctor(args: string[], actx: ActionContext): Promise<ActionResult> {
  // `doctor` with no subcommand is the check — the command exists to be run
  // in CI without anyone remembering a verb.
  const cmdname = args[1]
  const cmd = null == cmdname ? cmd_doctor_check : CMD_MAP[cmdname]

  if (null == cmd) {
    throw new SdkGenError('Unknown doctor cmd: ' + cmdname)
  }

  return await cmd(args, actx)
}


async function cmd_doctor_check(_args: string[], actx: ActionContext): Promise<ActionResult> {
  return doctor(actx)
}


async function cmd_doctor_prune(_args: string[], actx: ActionContext): Promise<ActionResult> {
  const log = actx.log
  const fs = actx.fs()
  const dryrun = true === actx.opts?.dryrun
  const select = selection(actx.flags?.select)

  if (true === actx.flags?.orphans) {
    return pruneOrphans(actx, select, dryrun)
  }

  if (null != select) {
    throw new SdkGenError('--select names orphan model files to delete, ' +
      'and needs --orphans: `voxgig-sdkgen doctor prune --orphans --select <file>,...`')
  }

  const found = supersededFiles(actx)
  const pruned: string[] = []

  for (const abs of found) {
    if (!dryrun) {
      fs.unlinkSync(abs)
      pruned.push(abs)
    }
    log.info({
      point: 'doctor-prune', file: abs, dryrun,
      note: (dryrun ? 'would prune superseded: ' : 'pruned superseded: ') + abs
    })
  }

  log.info({
    point: 'doctor-prune-end', pruned: pruned.length, dryrun,
    note: 0 === found.length ? 'nothing superseded to prune' :
      ((dryrun ? '** DRY RUN ** would prune ' : 'pruned ') + found.length + ' superseded file(s)')
  })

  return { report: { superseded: found, pruned, dryrun, ok: true } }
}


function selection(select: any): string[] | undefined {
  if (null == select) {
    return undefined
  }
  return String(select).split(',').map((s: string) => s.trim()).filter((s: string) => '' !== s)
}


// Deletes only what the caller names, and only files doctor's own reachability
// walk reports: unreachable is not disposable (a lost include strands real
// configuration), so the preview is the default.
function pruneOrphans(
  actx: ActionContext, select: string[] | undefined, dryrun: boolean,
): ActionResult {
  const log = actx.log
  const fs = actx.fs()
  const modeldir = Path.join(actx.folder, 'model')
  const candidates = orphanModelFiles(actx)

  const selected = (select ?? []).map((ref: string) =>
    orphanSelected(fs, modeldir, candidates, ref))

  for (const rel of candidates) {
    const item = orphanItem(actx, rel)
    const chosen = selected.includes(rel)
    log.info({
      point: 'doctor-prune-orphan', file: rel, selected: chosen, dryrun,
      note: (chosen ? (dryrun ? 'would delete' : 'deleting') : 'ORPHAN MODEL FILE') +
        ': model/' + rel +
        (null == item ? '' : ' (the definition of ' + item.kind + ' `' + item.name +
          '`; to remove the item use `voxgig-sdkgen ' + item.kind + ' remove ' +
          item.name + '`, to keep it restore its line in ' +
          indexName(item.kind) + ')')
    })
  }

  const removed: string[] = []
  for (const rel of selected) {
    if (!dryrun) {
      fs.unlinkSync(Path.join(modeldir, rel))
      removed.push(rel)
    }
  }

  const remaining = dryrun ? candidates : orphanModelFiles(actx)

  log.info({
    point: 'doctor-prune-orphans-end', removed: removed.length, dryrun,
    note: 0 === candidates.length ? 'no orphan model files' :
      0 === selected.length ?
        candidates.length + ' orphan model file(s), none deleted. Restore the ' +
        'include of any that is configuration; delete the rest with ' +
        '`voxgig-sdkgen doctor prune --orphans --select <file>,...`' :
        (dryrun ? '** DRY RUN ** would delete ' + selected.length :
          'deleted ' + removed.length) + ' orphan model file(s)'
  })

  return {
    report: { orphanModel: candidates, selected, removed, remaining, dryrun, ok: true },
  } as any
}


// A selection is a path relative to `.sdk/model`, matched to one of doctor's
// orphans, whose directory resolves inside the model tree through any symlink.
function orphanSelected(
  fs: any, modeldir: string, candidates: string[], ref: string,
): string {
  const abs = Path.resolve(modeldir, ref)
  const rel = Path.relative(Path.resolve(modeldir), abs).split(Path.sep).join('/')

  // By relation rather than prefix: a real path may carry either separator.
  const inside = (dir: string, root: string) => {
    const under = Path.relative(root, dir)
    return '' === under ||
      ('..' !== under && !under.startsWith('../') && !under.startsWith('..' + Path.sep) &&
        !Path.isAbsolute(under))
  }

  if ('' === rel || rel.startsWith('../') || '..' === rel || Path.isAbsolute(rel)) {
    throw new SdkGenError('Refusing to delete ' + ref + ': it is outside .sdk/model.')
  }

  if (!candidates.includes(rel)) {
    throw new SdkGenError('Refusing to delete ' + ref + ': it is not an orphan model file. ' +
      (0 === candidates.length ? 'Doctor finds none.' :
        'Doctor finds: ' + candidates.join(', ') + ' (paths relative to .sdk/model).'))
  }

  let real = ''
  let root = ''
  try {
    real = fs.realpathSync(Path.dirname(abs))
    root = fs.realpathSync(modeldir)
  }
  catch (err: any) {
    throw new SdkGenError('Refusing to delete ' + ref + ': ' + err.message)
  }

  if (!inside(real, root)) {
    throw new SdkGenError('Refusing to delete ' + ref + ': its directory resolves to ' +
      real + ', outside .sdk/model.')
  }

  return rel
}


function orphanItem(
  actx: ActionContext, rel: string,
): { kind: string, name: string } | undefined {
  const fs = actx.fs()
  const abs = Path.join(actx.folder, 'model', rel).replace(/\.aon$/, '.aontu')
  for (const kind of Object.keys(KINDS).sort()) {
    for (const name of definitionNames(fs, actx.folder, kind)) {
      if (abs === definitionPath(actx.folder, kind, name)) {
        return { kind, name }
      }
    }
  }
  return undefined
}


// `{entity}` in a superseded path stands for each entity of the model,
// inactive ones too: an entity switched off can leave its old file behind.
const ENTITY_SLOT = '{entity}'


// The paths a target's model names as superseded, relative to its output.
function supersededPaths(model: any, target: any): string[] {
  const named = Object.values(entityCollection(model))
    .map((entity: any) => entity?.name)
    .filter((name: any) => 'string' === typeof name && '' !== name)
    .sort()

  const paths: string[] = []
  for (const rel of (target?.superseded || []).map(String)) {
    if (rel.includes(ENTITY_SLOT)) {
      named.forEach((name: string) => paths.push(rel.split(ENTITY_SLOT).join(name)))
    }
    else {
      paths.push(rel)
    }
  }
  return paths
}


function supersededFiles(actx: ActionContext): string[] {
  const fs = actx.fs()
  const model = actx.model
  const root = actx.folder

  const targets = (model as any)?.main?.[KIT]?.target ?? {}

  const found: string[] = []
  for (const tname of Object.keys(targets).sort()) {
    for (const rel of supersededPaths(model, targets[tname])) {
      const abs = Path.join(root, '..', tname, rel)
      if (fs.existsSync(abs)) {
        found.push(abs)
      }
    }
  }
  return found
}


// Narrows the check to particular items — `package update` runs doctor as
// its pre-check and needs the verdict for ONE package's items, not the
// project's. Reusing the real comparison rather than writing a second one is
// the point: a gate that decides whether to overwrite a project's files must
// not have its own idea of what counts as a difference.
type DoctorScope = (kind: string, name: string) => boolean


function orphanModelFiles(actx: ActionContext): string[] {
  const fs = actx.fs()
  const modeldir = Path.join(actx.folder, 'model')

  if (!fs.existsSync(modeldir)) {
    return []
  }

  const all = walk(fs, modeldir)
    .filter((rel) => rel.endsWith('.aontu') || rel.endsWith('.aon'))
    .filter((rel) => !rel.includes('.jostraca/') && !rel.startsWith('guide/'))

  // Walked, never an entry: aontu reads no `.aon`, so a leftover is an orphan.
  const ENTRY = [
    'sdk.aontu',
    'test/test.aontu',
    '.model-config/model-config.aontu',
  ]

  const seen = new Set<string>()
  const queue = ENTRY.filter((rel) => all.includes(rel))

  while (0 < queue.length) {
    const rel = queue.shift() as string
    if (seen.has(rel)) {
      continue
    }
    seen.add(rel)

    let src = ''
    try {
      src = fs.readFileSync(Path.join(modeldir, rel), 'utf8')
    }
    catch (e) {
      continue
    }

    for (const ref of includePaths(src)) {
      if (ref.startsWith('@')) {
        continue
      }
      const from = Path.posix.dirname(rel)
      const next = Path.posix.normalize(
        Path.posix.join('.' === from ? '' : from, ref.replace(/^\.\//, '')))
      if (all.includes(next) && !seen.has(next)) {
        queue.push(next)
      }
    }
  }

  // A path that resolves, through a symlink, to a file an entry reaches is
  // that file under another name, not an orphan.
  const real = (rel: string) => {
    try {
      return fs.realpathSync(Path.join(modeldir, rel))
    }
    catch (e) {
      return Path.join(modeldir, rel)
    }
  }
  const reached = new Set([...seen].map(real))

  return all.filter((rel) => !seen.has(rel) && !reached.has(real(rel))).sort()
}


async function doctor(
  actx: ActionContext, scope?: DoctorScope, selected?: string[],
): Promise<ActionResult> {
  const log = actx.log
  const fs = actx.fs()
  const model = actx.model
  const root = actx.folder

  const report: DoctorReport = {
    forked: [], edited: [], stale: [], missing: [], additive: [],
    superseded: [], unwired: [], orphanModel: [],
    resyncPending: [], aliasedDiff: [], aliasedBehind: [],
    outdated: [], ahead: [], unrecorded: [], customized: [], unfolded: [],
    belowFloor: [], unreadable: [], unresolved: [], byItem: {},
    ignoredLog: false, untested: [], ok: true, summary: '',
  }

  const copies = readCopies(fs, root)
  const untested: BrokenTarget[] = []

  report.ignoredLog = ignoredLog(fs, root)
  if (report.ignoredLog) {
    log.warn({ point: 'doctor-copies-ignored', note: IGNORED_LOG })
  }

  report.superseded = supersededFiles(actx)

  report.orphanModel = orphanModelFiles(actx)

  report.unreadable = unreadableModels(actx, report.orphanModel)

  const kinds = Object.keys(KINDS).sort()

  const counts: Record<string, number> = {}
  for (const kind of kinds) {
    counts[kind] = Object.keys(kindCollection(model, kind) ?? {}).length
  }

  log.info({ point: 'doctor-start', targets: counts.target ?? 0, ...counts })

  const resolved = new Map<string, Source | undefined>()
  const resolve: Resolve = (kind: string, name: string) => {
    const key = itemKey(kind, name)
    if (!resolved.has(key)) {
      resolved.set(key, resolveDeclared(kind, name, actx))
    }
    return resolved.get(key)
  }

  const targets = new Map<string, Source>()

  for (const tname of
    Object.keys((model as any)?.main?.[KIT]?.target ?? {}).sort()) {
    const source = resolve('target', tname)

    if (null != source) {
      targets.set(tname, source)
    }
  }

  for (const kind of kinds) {
    const items = Object.keys(kindCollection(model, kind) ?? {}).sort()

    for (const name of items) {
      if (null != scope && !scope(kind, name)) {
        continue
      }

      const source = resolve(kind, name)

      if (null == source) {
        noteUnresolved(actx, report, kind, name)
        continue
      }

      const found = noteDrift(actx, report, copies, kind, source)

      if ('target' === kind) {
        checkTarget(actx, source, report, found, resolve, selected)
      }

      if ('edition' === kind) {
        checkEdition(actx, source, report, found)
      }

      // Only an ACTIVE feature has source copied out; an inactive one's
      // leftovers are stale. `selected` overrides that for the caller's own.
      if ('feature' === kind &&
        (false !== (model as any)?.main?.[KIT]?.feature?.[name]?.active ||
          true === selected?.includes(name))) {
        checkFeatureSource(actx, source, targets, found)
      }

      checkItemModel(actx, kind, source, report, found)
    }
  }

  if (null == scope) {
    checkWiring(actx, report)

    // Only a prepared model has the facts to judge by; resolveModel prepares
    // every action's.
    if (null != (model as any)?.main?.[KIT]?.fact) {
      untested.push(...untestedTargets(model))
      report.untested = untested.map((b: BrokenTarget) => b.target)
    }
  }

  // orphanModel counts, and `unwired` does not. Not skipping a root
  // component is a legitimate project choice that doctor only mentions; a
  // model file nothing reads is never a choice - it is either a file that
  // should be included, or one that should be deleted, and it reads as
  // authoritative either way.
  report.ok = 0 === report.forked.length + report.edited.length -
    report.customized.length + report.stale.length + report.missing.length + report.superseded.length +
    report.orphanModel.length + report.outdated.length + report.ahead.length +
    report.unfolded.length + report.belowFloor.length +
    report.unreadable.length + report.unresolved.length + report.untested.length
  report.summary = driftSummary(report)

  const customized = new Set(report.customized)
  const unmergeable = MERGE === projectCopyMode(actx) ? new Set(report.unrecorded) : new Set()

  for (const [kind, note] of [
    ['customized', 'CUSTOMIZED (an add merges its updates into it)'],
    ['forked', 'FORKED (will be reverted by `target add`)'],
    ['edited', 'EDITED template master'],
    ['stale', 'STALE (no longer written by `target add`)'],
    ['missing', 'MISSING (would be written by `target add`)'],
    ['additive', 'additive (project-owned, not drift)'],
    ['superseded', 'SUPERSEDED generated output (run `doctor prune` to delete)'],
    ['unwired', 'NOT WIRED IN (root capability this project is missing)'],
    ['orphanModel', 'ORPHAN MODEL FILE (on disk, included by nothing, read by nobody; restore its include, or review it with `doctor prune --orphans`)'],
    ['resyncPending', 'RESYNC PENDING (predates provenance; `target add` updates it)'],
    ['aliasedDiff', 'aliased model differs from its origin (project-owned, not drift)'],
    ['outdated', 'OUTDATED (unchanged since it was copied, but its source has moved on)'],
    ['ahead', 'AHEAD (unchanged since it was copied from a newer release than the one installed)'],
    ['unresolved', 'UNRESOLVED (declared, but its source is not installed; install it)'],
  ] as [keyof DoctorReport, string][]) {
    for (const file of (report[kind] as string[])) {
      if (('forked' === kind || 'edited' === kind) && customized.has(file)) {
        continue
      }
      const said = unmergeable.has(file) ?
        kind.toUpperCase() + ' (no copy record, so an add stops on it; --force takes the source copy)' :
        note
      log.info({ point: 'doctor-finding', kind, file, note: said + ': ' + file })
    }
  }

  for (const b of untested) {
    log.info({ point: 'doctor-finding', kind: 'untested', target: b.target, note: 'UNTESTED: ' + b.note })
  }

  for (const { file, item, error, oldSyntax } of report.unreadable) {
    log.info({
      point: 'doctor-finding', kind: 'unreadable', file, error,
      note: 'UNREADABLE: ' + file + ' does not compile (' + error + '), so the ' +
        'model leaves ' + item.replace('/', ' ') + ' out. ' + unreadableRemedy(item, oldSyntax)
    })
  }

  for (const { file, slots } of report.aliasedBehind) {
    log.info({
      point: 'doctor-finding', kind: 'aliasedBehind', file, slots,
      note: 'ALIASED BEHIND (lacks ' + slots.join(', ') + ', which its origin declares; ' +
        'an add keeps this file, so copy them in by hand): ' + file
    })
  }

  for (const { file, names } of report.unfolded) {
    log.info({
      point: 'doctor-finding', kind: 'unfolded', file, names,
      note: 'UNFOLDED (customized, but lacks ' + names.join(', ') +
        ', which its source exports): ' + file
    })
  }

  for (const item of Object.keys(report.byItem).sort()) {
    const drift = report.byItem[item]

    if (true === drift.belowFloor) {
      log.info({ point: 'doctor-below-floor', item, ...drift, note: belowFloorNote(item, drift) })
      continue
    }

    if (null == copies.items[item] && null == drift.unresolved && 0 < drift.changed) {
      log.info({
        point: 'doctor-unrecorded-item', item, ...drift,
        note: item.replace('/', ' ') + ': nothing records which release wrote ' +
          'its copies, and ' + drift.changed + ' differ from the installed ' +
          'source. Copies from before ' + COPY_FLOOR + ' do not build with this ' +
          'generator: if the .sdk build fails in them, commit, then run ' +
          '`voxgig-sdkgen ' + refreshCommand(item) + ' --force`.'
      })
    }

    if (0 < drift.outdated) {
      log.info({
        point: 'doctor-outdated', item, ...drift,
        note: outdatedNote(item, drift) + ' - `voxgig-sdkgen ' +
          refreshCommand(item, drift.package) + '` refreshes them'
      })
    }
    if (0 < drift.ahead) {
      log.info({
        point: 'doctor-ahead', item, ...drift,
        note: aheadNote(item, drift) + ' - `voxgig-sdkgen ' +
          forwardCommand(drift.package as string) + '` moves it up to them'
      })
    }
  }

  log.info({
    point: 'doctor-end',
    ok: report.ok,
    forked: report.forked.length,
    edited: report.edited.length,
    stale: report.stale.length,
    missing: report.missing.length,
    additive: report.additive.length,
    superseded: report.superseded.length,
    unwired: report.unwired.length,
    orphanModel: report.orphanModel.length,
    resyncPending: report.resyncPending.length,
    aliasedDiff: report.aliasedDiff.length,
    aliasedBehind: report.aliasedBehind.length,
    outdated: report.outdated.length,
    ahead: report.ahead.length,
    unfolded: report.unfolded.length,
    belowFloor: report.belowFloor.length,
    unreadable: report.unreadable.length,
    unresolved: report.unresolved.length,
    untested: report.untested.length,
    customized: report.customized.length,
    note: report.summary,
  })

  return { report }
}


function driftSummary(report: DoctorReport): string {
  if (report.ok) {
    return '.sdk matches the scaffold (' + report.additive.length + ' additive, ' +
      report.customized.length + ' customized)'
  }

  const customized = new Set(report.customized)
  const own = (files: string[]) => files.filter((file) => !customized.has(file)).length
  const orphans = report.orphanModel.length

  const resync = own(report.forked) + own(report.edited) + report.missing.length

  // Each of these has its step in its own finding line.
  const rest: [number, string][] = [
    [report.outdated.length, 'outdated'],
    [report.ahead.length, 'ahead'],
    [report.unfolded.length, 'unfolded'],
    [report.belowFloor.length, 'below the floor'],
    [report.unreadable.length, 'unreadable'],
    [report.unresolved.length, 'unresolved'],
    [report.untested.length, 'untested'],
  ]
  const counts: [number, string][] = [
    [own(report.forked), 'forked'],
    [own(report.edited), 'edited'],
    [report.missing.length, 'missing'],
    [report.stale.length, 'stale'],
    [report.superseded.length, 'superseded'],
    [orphans, 1 === orphans ? 'orphan model file' : 'orphan model files'],
    ...rest,
  ]
  const others = rest.filter(([n]) => 0 < n).map(([, name]) => name)

  return [
    '.sdk has drifted from the scaffold: ' +
      counts.filter(([n]) => 0 < n).map(([n, name]) => n + ' ' + name).join(', ') + '.',
    0 < resync ?
      'Run `voxgig-sdkgen target add <lang>` to resync, and move any project decision ' +
      'into .sdk/model/.' : '',
    0 < report.stale.length ?
      'An add removes a stale template, and a stale component the copy record shows ' +
      'unchanged since an add wrote it; delete any other stale file by hand.' : '',
    0 < report.superseded.length ?
      '`voxgig-sdkgen doctor prune` deletes the superseded output.' : '',
    0 < orphans ?
      '`voxgig-sdkgen doctor prune --orphans` lists the orphan model files: restore the ' +
      'include of one that holds configuration, and delete the rest with ' +
      '`voxgig-sdkgen doctor prune --orphans --select <files>`.' : '',
    0 < others.length ?
      'The findings above name the step for the ' + listed(others) + ' ones.' : '',
  ].filter((line) => '' !== line).join(' ')
}


function listed(names: string[]): string {
  return 1 === names.length ? names[0] :
    names.slice(0, -1).join(', ') + ' and ' + names[names.length - 1]
}


// Which root-level components the project's own wiring calls. The wiring is
// hand-written TypeScript (Root.ts / Top.ts / BuildSDK.ts), so this is a
// reference check, not a diff: sdkgen has no reference copy of a file it does
// not ship.
function checkWiring(actx: ActionContext, report: DoctorReport) {
  const fs = actx.fs()
  const src = Path.join(actx.folder, 'src')

  if (!fs.existsSync(src)) {
    return
  }

  // Everything except cmp/, which is the per-target layer target add owns.
  const wiring = walk(fs, src)
    .filter((rel) => !rel.startsWith('cmp/') && rel.endsWith('.ts'))
    .map((rel) => fs.readFileSync(Path.join(src, rel), 'utf8'))
    .join('\n')

  if ('' === wiring) {
    return
  }

  for (const [name, what] of ROOT_COMPONENTS) {
    // A bare identifier reference: imported and called, or at least named.
    if (!new RegExp('\\b' + name + '\\b').test(wiring)) {
      report.unwired.push(name + ' — ' + what)
    }
  }
}


function resolveDeclared(
  kind: string, name: string, actx: ActionContext,
): Source | undefined {
  const declared: any = kindCollection(actx.model, kind)?.[name]
  const ref = recordedRef(declared, name) || name

  try {
    return resolveSource(
      ref, kind, { folder: actx.folder, fs: actx.fs, log: actx.log, model: actx.model })
  }
  catch (err: any) {
    actx.log.warn({
      point: 'doctor-source-unresolved', kind, [kind]: name, err: err.message,
      note: name + ': cannot find its ' + kind + ' source (' +
        err.message + ')'
    })
    return undefined
  }
}


// Not drift: nothing on disk says what its copies should be.
function noteUnresolved(
  actx: ActionContext, report: DoctorReport, kind: string, name: string,
) {
  const item = itemKey(kind, name)
  const declared: any = kindCollection(actx.model, kind)?.[name] ?? {}
  const from = declaredFrom(declared)

  report.unresolved.push(item)
  report.byItem[item] = {
    ...pkgOf(declared.package),
    outdated: 0,
    ahead: 0,
    changed: 0,
    customized: 0,
    unresolved: from,
  }

  actx.log.warn({
    point: 'doctor-unresolved', kind, [kind]: name, from,
    note: kind + ' ' + name + ': declared from ' + from + ', which is not ' +
      'installed, so its files in .sdk cannot be checked or refreshed. ' +
      'Install it and re-run doctor.'
  })
}


function declaredFrom(declared: any): string {
  return [declared.package, declared.base]
    .filter((s: any) => 'string' === typeof s && '' !== s).join(' at ') ||
    'a source the model does not record'
}


type Resolve = (kind: string, name: string) => Source | undefined


function checkTarget(
  actx: ActionContext, resolved: Source, report: DoctorReport, found: Found,
  resolve: Resolve, selected?: string[],
) {
  const tname = resolved.name
  const tfolder = resolved.folder
  const torigname = resolved.origname
  const fs = actx.fs()
  const model = actx.model
  const root = actx.folder

  const aliased = tname !== torigname

  const renameCmp = aliased ?
    (rel: string) => aliasCmpName(rel, torigname, tname) : undefined

  const rewriteCmp = aliased ?
    (src: string) => aliasCmpText(src, torigname, tname) : undefined

  const trees: TreeCompare[] = [
      {
        project: Path.join(root, 'src', 'cmp', tname),
        scaffold: Path.join(tfolder, 'src', 'cmp', torigname),
        replace: {},
        kind: 'forked',
        rename: renameCmp,
        rewrite: rewriteCmp,
      },
      {
        project: Path.join(root, 'tm', tname),
        scaffold: Path.join(tfolder, 'tm', torigname),
        replace: templateReplacements(model, tname),
        kind: 'edited',
      },
    ]

  // The feature set `target add` would select right now, plus any the CALLER
  // is acting on (`selected`, see COMMENT-NOTES.md). A project that added its
  // targets before feature trimming existed carries source for features its
  // model never declared — expected here as STALE, which is what it is.
  const featuremodel: any = model?.main?.[KIT]?.feature ?? {}
  const features = Array.from(new Set([
    'test',
    ...Object.keys(featuremodel).filter((n: string) => false !== featuremodel[n]?.active),
    ...(selected ?? []),
  ]))

  // `folder` and `model` matter: the trim catalogue is resolved consumer-side
  // (see featureCatalogue), so a doctor that withheld them would compute a
  // different trim from the one `target add` applied and report correctly
  // trimmed files as missing.
  const excludes: RegExp[] = trimFeatures(
    { log: quietLog(actx.log), fs: () => fs, folder: root, model },
    tfolder, torigname, tname, features)

  // An active feature whose source is not installed still owns its copies
  // here: `feature add` skips it and `target add` keeps them.
  const keep = featureExcludes(findFeatureSources(fs, Path.join(root, 'tm', tname),
    features.filter((f: string) => null != featuremodel[f] &&
      !fs.existsSync(resolve('feature', f)?.model ?? ''))))

  compareTrees(actx, report, found, trees, {
    excludes,
    keep: (kind: string) => 'edited' === kind ? keep : [],
    foreign: (kind: string) => 'edited' === kind ?
      foreignFeatureSource(actx, resolved, resolve) : [],
  })
}


function compareTrees(
  actx: ActionContext,
  report: DoctorReport,
  found: Found,
  trees: TreeCompare[],
  opts?: {
    excludes?: RegExp[],
    keep?: (kind: string) => RegExp[],
    foreign?: (kind: string) => Iterable<[string, string]>,
  },
) {
  const fs = actx.fs()
  const model = actx.model
  const root = actx.folder
  const excludes = opts?.excludes ?? []
  const copied = readCopies(fs, root).files

  for (const tree of trees) {
    // Findings are reported at project-relative paths, the way a maintainer
    // would type them.
    const label = Path.relative(root, tree.project).split(Path.sep).join('/') + '/'

    const scaffoldFiles = 'edited' === tree.kind ?
      walk(fs, tree.scaffold).filter((rel) => !excluded(rel, excludes)) :
      walk(fs, tree.scaffold)

    const landed = new Map<string, string>(scaffoldFiles.map(
      (rel: string) => [
        null == tree.rename ? rel : tree.rename(rel),
        Path.join(tree.scaffold, rel),
      ]))

    const foreign = new Set<string>()

    for (const [rel, from] of (opts?.foreign?.(tree.kind) ?? [])) {
      landed.set(rel, from)
      foreign.add(rel)
    }

    const expected = Array.from(landed.keys()).sort()
    const actual = walk(fs, tree.project)

    const expectedSet = new Set(expected)
    const actualSet = new Set(actual)
    const keep = opts?.keep?.(tree.kind) ?? []

    for (const rel of expected) {
      if (!actualSet.has(rel)) {
        found('missing', label + rel)
        continue
      }

      // A foreign feature's file is EXPECTED here (so it is not stale) but
      // compared by `checkFeatureSource`, from the feature's side. Comparing
      // it here too would report it twice on a full run — and, worse, would
      // leave it uncompared on a run scoped to the feature alone, which is
      // exactly when `feature add` is about to rewrite it.
      if (foreign.has(rel)) {
        continue
      }

      const from = landed.get(rel) as string

      const at = Path.join(tree.project, rel)

      if (differs(fs, from, at, model, tree.replace, undefined, tree.rewrite)) {
        found(tree.kind, label + rel, isTypeScript(rel) ? () => {
          const { expected, actual } = renderPair(fs, from, at, model, tree.replace, tree.rewrite)
          return missingExports(expected, actual)
        } : undefined)
      }
    }

    for (const rel of actual) {
      if (expectedSet.has(rel) || excluded(rel, keep)) {
        continue
      }

      // A component or template the scaffold has NEVER shipped and no add
      // wrote is the project's own. Anything else under a tree `target add`
      // owns, an add's own copy included, is stale output.
      const known = fs.existsSync(Path.join(tree.scaffold, rel)) ||
        landed.has(rel)
      if (!known && null == copied[label + rel] &&
        !RETIRED_RE.test(rel)) {
        report.additive.push(label + rel)
      }
      else {
        found('stale', label + rel)
      }
    }
  }
}


function checkEdition(
  actx: ActionContext, resolved: Source, report: DoctorReport, found: Found,
) {
  const fs = actx.fs()
  const root = actx.folder
  const name = resolved.name
  const origname = resolved.origname
  const aliased = name !== origname

  const dest = kindTrees('edition', name)
  const from = kindTrees('edition', origname)

  const trees: TreeCompare[] = dest.flatMap((tree: TreeDef, i: number) => {
    const scaffold = Path.join(resolved.folder, ...from[i].path.split('/'))

    if (!fs.existsSync(scaffold)) {
      return []
    }

    const templated = 'template' === tree.replace

    return [{
      project: Path.join(root, ...tree.path.split('/')),
      scaffold,
      replace: templated ? templateReplacements(actx.model, name) : {},
      kind: templated ? 'edited' : 'forked',
      rename: aliased && !templated ?
        (rel: string) => aliasCmpName(rel, origname, name) : undefined,
      rewrite: aliased && !templated ?
        (src: string) => aliasCmpText(src, origname, name) : undefined,
    } as TreeCompare]
  })

  compareTrees(actx, report, found, trees)
}


// One tree to compare: where it landed, where it came from, what the copy
// substituted, and how a finding about it is categorised.
//
//   forked — a verbatim copy, so any difference is a fork of the source
//   edited — a templated copy, so a difference is an edit to the master
type TreeCompare = {
  project: string
  scaffold: string
  replace: any
  kind: 'forked' | 'edited'
  rename?: (rel: string) => string
  rewrite?: (src: string) => string
}


function foreignFeatureSource(
  actx: ActionContext, target: Source, resolve: Resolve,
): Map<string, string> {
  const out = new Map<string, string>()

  const features: any = (actx.model as any)?.main?.[KIT]?.feature ?? {}

  for (const fname of Object.keys(features).sort()) {
    if (false === features[fname]?.active) {
      continue
    }

    const source = resolve('feature', fname)

    if (null == source) {
      continue
    }

    for (const [rel, from] of overlayFiles(actx, source, target)) {
      out.set(rel, from)
    }
  }

  return out
}


function overlayFiles(
  actx: ActionContext, feature: Source, target: Source,
): Map<string, string> {
  const fs = actx.fs()
  const out = new Map<string, string>()

  if (feature.folder === target.folder) {
    return out
  }

  // The feature package's overlay for THIS target, under the name the target
  // has in its own source — an aliased target's templates live at
  // `tm/<origname>`.
  const overlay = Path.join(feature.folder, 'tm', target.origname)

  for (const found of findFeatureSources(fs, overlay, [feature.name])) {
    const from = Path.join(overlay, found.path)

    // A folder source is the whole feature directory; expand it, because the
    // comparison is per file.
    if (found.folder) {
      for (const rel of walk(fs, from)) {
        out.set(found.path + '/' + rel, Path.join(from, rel))
      }
    }
    else {
      out.set(found.path, from)
    }
  }

  return out
}


function checkFeatureSource(
  actx: ActionContext,
  feature: Source,
  targets: Map<string, Source>,
  found: Found,
) {
  const fs = actx.fs()
  const root = actx.folder
  const model = actx.model

  for (const [tname, target] of targets) {
    for (const [rel, from] of overlayFiles(actx, feature, target)) {
      const project = Path.join(root, 'tm', tname, rel)
      const label = 'tm/' + tname + '/' + rel

      if (!fs.existsSync(project)) {
        found('missing', label)
        continue
      }

      // The same map `feature add` copies with — see helpers/stdrep. A
      // different one here would report every substituted file as edited.
      if (differs(fs, from, project, model, templateReplacements(model, tname))) {
        found('edited', label)
      }
    }
  }
}


function checkItemModel(
  actx: ActionContext, kind: string, source: Source, report: DoctorReport,
  found: Found,
) {
  const name = source.name
  const origname = source.origname
  const base = source.base
  const fs = actx.fs()

  const scaffold = source.model

  if (!fs.existsSync(scaffold)) {
    return
  }

  const aliased = kindDef(kind).alias && name !== origname

  const project = definitionPath(actx.folder, kind, name)
  const label = 'model/' + kind + '/' + Path.basename(project)

  if (!fs.existsSync(project)) {
    found('missing', label)
    return
  }

  const provenance = provenanceReplace(
    { base, origname, name, package: source.package })

  const rewrite = (src: string) => installedModelText(kind, source, src)

  if (!differs(fs, scaffold, project, actx.model, provenance, undefined, rewrite)) {
    return
  }

  if (aliased) {
    report.aliasedDiff.push(label)
    const slots = slotsBehind(fs, kind, scaffold, origname, project, name)
    if (0 < slots.length) {
      report.aliasedBehind.push({ file: label, slots })
    }
    return
  }

  if (stampOnly(fs, scaffold, project, actx.model, provenance, rewrite)) {
    report.resyncPending.push(label)
    return
  }

  found('forked', label)
}


const PROVENANCE_SLOTS = ['base', 'origname', 'package']

// The slots the origin's model file declares that the alias's own file lacks.
function slotsBehind(
  fs: any, kind: string, scaffold: string, origname: string, project: string, name: string,
): string[] {
  const block = (path: string, key: string): Record<string, any> | undefined => {
    const text = migrateIncludes(String(fs.readFileSync(path, 'utf8')))
    const compiled = compileModel(text, path, { strict: false })
    return 0 === compiled.errors.length ? kindCollection(compiled.model, kind)[key] : undefined
  }
  const origin = block(scaffold, origname)
  const alias = block(project, name)
  if (null == origin || null == alias) {
    return []
  }
  return Object.keys(origin)
    .filter((slot: string) => !PROVENANCE_SLOTS.includes(slot) && !(slot in alias)).sort()
}


// Files every finding through one place: a forked or edited copy the record
// shows untouched is outdated instead, and every item keeps a tally.
function noteDrift(
  actx: ActionContext, report: DoctorReport, copies: CopyRecord,
  kind: string, source: Source,
): Found {
  const fs = actx.fs()
  const item = itemKey(kind, source.name)
  const copied = copies.items[item]
  const merging = MERGE === projectCopyMode(actx)
  const ahead = null != source.package && copied?.package === source.package &&
    0 < (compareVersions(copied?.version ?? '', source.version ?? '') ?? 0)

  return (category: Category, label: string, lacking?: () => string[]) => {
    let into: Category | 'outdated' | 'ahead' = category
    let custom = false

    if ('forked' === category || 'edited' === category) {
      const same = untouched(fs, actx.folder, copies, label)

      if (true === same) {
        into = ahead ? 'ahead' : 'outdated'
      }
      else if (undefined === same) {
        report.unrecorded.push(label)
      }
      else if (merging) {
        custom = true
        report.customized.push(label)

        const names = lacking?.() ?? []
        if (0 < names.length) {
          report.unfolded.push({ file: label, item, names })
        }
      }
    }

    report[into].push(label)

    if (null == report.byItem[item] && belowFloor(copied)) {
      report.belowFloor.push(item)
    }

    const drift = report.byItem[item] = report.byItem[item] ?? {
      ...pkgOf(source.package ?? copied?.package),
      ...(null == copied?.version ? {} : { from: copied.version }),
      ...(null == source.version ? {} : { to: source.version }),
      outdated: 0,
      ahead: 0,
      changed: 0,
      customized: 0,
      ...(belowFloor(copied) ? { belowFloor: true } : {}),
    }

    if ('outdated' === into) {
      drift.outdated++
    }
    else if ('ahead' === into) {
      drift.ahead++
    }
    else {
      drift.changed++
    }

    if (custom) {
      drift.customized++
    }
  }
}


// The floor holds for this generator's own copies; another package keeps its own.
function belowFloor(copied?: { package?: string, version?: string }): boolean {
  return SHIPPED_PACKAGE === copied?.package &&
    0 > (compareVersions(copied?.version ?? '', COPY_FLOOR) ?? 0)
}


function belowFloorNote(item: string, drift: ItemDrift): string {
  return item.replace('/', ' ') + ': ' + (drift.outdated + drift.changed) +
    ' file(s) were copied from ' + drift.package + ' ' + drift.from +
    ', older than ' + COPY_FLOOR + ', the oldest release whose copies this ' +
    'generator builds. Commit, then run `voxgig-sdkgen ' + refreshCommand(item) +
    ' --force` to replace them.'
}


function unreadableRemedy(item: string, oldSyntax: boolean): string {
  return (oldSyntax ? 'It uses `//` comments, as model files copied before ' +
    MODEL_FLOOR + ' do, and this generator does not read them. ' : '') +
    'Commit, then run `voxgig-sdkgen ' + refreshCommand(item) + ' --force` to ' +
    'replace it.'
}


// An included item model file that fails to compile leaves no error behind:
// the model simply lacks the item. Compiled alone, the failure shows.
function unreadableModels(actx: ActionContext, orphans: string[]): Unreadable[] {
  const fs = actx.fs()
  const root = actx.folder
  const found: Unreadable[] = []

  for (const kind of Object.keys(KINDS).sort()) {
    const declared = kindCollection(actx.model, kind) ?? {}

    for (const name of definitionNames(fs, root, kind)) {
      const path = definitionPath(root, kind, name)
      const file = Path.relative(root, path).split(Path.sep).join('/')

      if (null != declared[name] || !fs.existsSync(path) || orphans.includes(file)) {
        continue
      }

      const text = String(fs.readFileSync(path, 'utf8'))
      const compiled = compileModel(migrateIncludes(text), path, { strict: false })

      if (0 < compiled.errors.length) {
        found.push({
          file, item: itemKey(kind, name), error: compiled.errors[0],
          oldSyntax: 0 < slashComments(text).length,
        })
      }
    }
  }

  return found
}


function pkgOf(name?: string): { package?: string } {
  return null == name ? {} : { package: name }
}


// The command that brings an item's copies up to the installed source. The
// package form checks first and refuses to overwrite a local edit.
function refreshCommand(item: string, pkg?: string): string {
  if (null != pkg) {
    return 'package update ' + pkg + ' --no-fetch'
  }

  const [kind, ...name] = item.split('/')
  return kind + ' add ' + name.join('/')
}


// Fetches the latest release, which a re-add from the installed one is not.
function forwardCommand(pkg: string): string {
  return 'package update ' + pkg
}


function aheadNote(item: string, drift: ItemDrift): string {
  return item.replace('/', ' ') + ': ' + drift.ahead + ' file(s) are ' +
    'unchanged copies from ' + drift.package + ' ' + drift.from +
    ', newer than the installed ' + drift.to
}


function outdatedNote(item: string, drift: ItemDrift): string {
  return item.replace('/', ' ') + ': ' + drift.outdated +
    ' file(s) are unchanged copies' + sinceCopied(drift.package, [drift])
}


// Names both versions only when they differ: a source that changed under the
// same version (a linked checkout, say) is still a source that moved on.
function sinceCopied(pkg: string | undefined, drift: ItemDrift[]): string {
  const froms = Array.from(new Set(drift.map((d: ItemDrift) => d.from)))
  const to = drift[0].to
  const from = 1 === froms.length ? froms[0] : undefined
  const name = pkg ?? 'their source'

  if (null != from && null != to && from !== to) {
    return ' from ' + name + ' ' + from + ', but ' + name + ' ' + to +
      ' is installed'
  }

  return ', but ' + name + (null == to ? '' : ' ' + to) +
    ' has changed since they were copied'
}


function stampOnly(
  fs: any, scaffoldPath: string, projectPath: string, model: any,
  provenance: Record<string, string>,
  rewrite?: (src: string) => string,
): boolean {
  const { expected, actual } = renderPair(
    fs, scaffoldPath, projectPath, model, provenance, rewrite)

  // The rendered block, as lines: `base: '...'` plus whichever of
  // `origname:` / `package:` applied. Trimmed on both sides of the
  // comparison, because the anchor's own indentation belongs to the scaffold.
  const stamp = new Set(
    Object.values(provenance).join('\n').split('\n')
      .map((s: string) => s.trim()))

  const onlyExpected = lineDiff(expected, actual)
  const onlyActual = lineDiff(actual, expected)

  return 0 === onlyActual.length &&
    0 < onlyExpected.length &&
    onlyExpected.every((line: string) => stamp.has(line.trim()))
}


function lineDiff(a: string, b: string): string[] {
  const pool = new Map<string, number>()

  for (const line of b.split('\n')) {
    pool.set(line, (pool.get(line) ?? 0) + 1)
  }

  const out: string[] = []

  for (const line of a.split('\n')) {
    const n = pool.get(line) ?? 0
    if (0 < n) {
      pool.set(line, n - 1)
    }
    else {
      out.push(line)
    }
  }

  return out
}


// Every file under `dir`, as forward-slash paths relative to it, sorted.
// Missing directory -> no files (a target that was never added).
function walk(fs: any, dir: string): string[] {
  const out: string[] = []

  if (!fs.existsSync(dir)) {
    return out
  }

  const descend = (rel: string) => {
    const abs = '' === rel ? dir : Path.join(dir, rel)
    for (const entry of fs.readdirSync(abs).sort()) {
      if (ignoredEntry(entry)) {
        continue
      }
      const entryrel = '' === rel ? entry : rel + '/' + entry
      if (fs.statSync(Path.join(dir, entryrel)).isDirectory()) {
        descend(entryrel)
      }
      else {
        out.push(entryrel)
      }
    }
  }

  descend('')

  return out.sort()
}


function excluded(rel: string, excludes: RegExp[]): boolean {
  for (const re of excludes) {
    if (re.test(rel)) {
      return true
    }
  }
  return false
}


function differs(
  fs: any, scaffoldPath: string, projectPath: string, model: any, replace: any,
  ignore?: (line: string) => boolean,
  rewrite?: (src: string) => string,
): boolean {
  if (BINARY_RE.test(scaffoldPath)) {
    return !fs.readFileSync(scaffoldPath).equals(fs.readFileSync(projectPath))
  }

  const { expected, actual } = renderPair(
    fs, scaffoldPath, projectPath, model, replace, rewrite)

  if (null == ignore) {
    return expected !== actual
  }

  const strip = (s: string) =>
    s.split('\n').filter((line: string) => !ignore(line)).join('\n')

  return strip(expected) !== strip(actual)
}


function renderPair(
  fs: any, scaffoldPath: string, projectPath: string, model: any, replace: any,
  rewrite?: (src: string) => string,
): { expected: string, actual: string } {
  const rawsrc = fs.readFileSync(scaffoldPath, 'utf8')
  const src = null == rewrite ? rawsrc : rewrite(rawsrc)

  // git may rewrite line endings on checkout (core.autocrlf).
  return {
    expected: lfEndings(template(src, model, { replace })),
    actual: lfEndings(fs.readFileSync(projectPath, 'utf8')),
  }
}


function lfEndings(text: string): string {
  return text.replace(/\r\n/g, '\n')
}


function quietLog(log: any): any {
  const noop = () => { }
  const quiet: any = { info: noop, debug: noop, warn: log.warn.bind(log), error: noop, trace: noop, fatal: noop }
  quiet.child = () => quiet
  return quiet
}


function silentLog(): any {
  const noop = () => { }
  const silent: any = { info: noop, debug: noop, warn: noop, error: noop, trace: noop, fatal: noop }
  silent.child = () => silent
  return silent
}


// What `generate` checks before it reads the copies: the active items only,
// and a warning per refresh command rather than a failure, since a
// difference may be a deliberate edit.
async function copyCheck(actx: ActionContext): Promise<string[]> {
  const active = (kind: string, name: string) =>
    false !== kindCollection(actx.model, kind)?.[name]?.active

  const res: any = await doctor({ ...actx, log: silentLog() }, active)

  return copyWarnings(res.report)
}


function copyWarnings(report: DoctorReport): string[] {
  const groups = new Map<string, { items: string[], files: number, drift: ItemDrift[] }>()

  const add = (key: string, item: string, files: number, drift: ItemDrift) => {
    const group = groups.get(key) ?? { items: [], files: 0, drift: [] }
    group.items.push(item.replace('/', ' '))
    group.files += files
    group.drift.push(drift)
    groups.set(key, group)
  }

  const lines: string[] = report.ignoredLog ? [IGNORED_LOG] : []

  for (const { file, item, oldSyntax } of report.unreadable) {
    lines.push(file + ' does not compile, so this run leaves ' +
      item.replace('/', ' ') + ' out. ' + unreadableRemedy(item, oldSyntax)
        .replace('`voxgig-sdkgen', '`npx voxgig-sdkgen'))
  }

  for (const item of Object.keys(report.byItem).sort()) {
    const drift = report.byItem[item]
    const command = refreshCommand(item, drift.package)

    if (true === drift.belowFloor) {
      lines.push(belowFloorNote(item, drift).replace('`voxgig-sdkgen', '`npx voxgig-sdkgen'))
      continue
    }

    if (0 < drift.outdated) {
      add('outdated\n' + command, item, drift.outdated, drift)
    }

    if (0 < drift.ahead) {
      add('ahead\n' + forwardCommand(drift.package as string), item, drift.ahead, drift)
    }

    if (0 < drift.changed - drift.customized) {
      add('changed\n' + command, item, drift.changed - drift.customized, drift)
    }
  }

  for (const { file, item, names } of report.unfolded) {
    lines.push(file + ': lacks ' + names.join(', ') + ', which the installed ' +
      'copy exports, so a copy that imports ' + (1 === names.length ? 'it' : 'them') +
      ' does not compile. Fold the incoming change into it, or commit, then run ' +
      '`npx voxgig-sdkgen ' + refreshCommand(item) + ' --force` to take the incoming copy.')
  }

  for (const item of report.unresolved) {
    lines.push(item.replace('/', ' ') + ': declared from ' +
      report.byItem[item]?.unresolved + ', which is not installed, so this ' +
      'run generates from the copies already in .sdk. Install it before ' +
      'running `voxgig-sdkgen package update`, which cannot refresh them.')
  }

  for (const [key, group] of groups) {
    const [what, command] = key.split('\n')
    const pkg = group.drift[0].package
    const to = group.drift[0].to
    const installed = null == pkg ? 'their source' :
      (pkg + (null == to ? '' : ' ' + to))
    const refresh = '`npx voxgig-sdkgen ' + command + '`'

    if ('outdated' === what) {
      lines.push(group.items.join(', ') + ': ' + group.files +
        ' file(s) in .sdk are unchanged copies' +
        sinceCopied(pkg, group.drift) + ', so this run generates from ' +
        'older templates. Run ' + refresh + ' to refresh them.')
    }
    else if ('ahead' === what) {
      lines.push(group.items.join(', ') + ': ' + group.files +
        ' file(s) in .sdk were copied from a newer ' + pkg + ' than the ' +
        'installed ' + installed + ', so this run generates from templates ' +
        'written for a generator this is not. Run ' + refresh + ' to move ' +
        'the installed package up to them; refreshing from ' + installed +
        ' would put older copies back.')
    }
    else {
      lines.push(group.items.join(', ') + ': ' + group.files +
        ' file(s) in .sdk differ from what ' + installed + ' installs: ' +
        'changed in this project, or copied before sdkgen recorded its ' +
        'copies. `npx voxgig-sdkgen doctor` lists them; ' + refresh +
        ' refreshes them' +
        (null == pkg ? ', discarding any local edit.' :
          ', and refuses before it overwrites a local edit.'))
    }
  }

  return lines
}


export type {
  DoctorReport,
  DoctorScope,
  ItemDrift,
  Unfolded,
  Unreadable,
}

export {
  COPY_FLOOR,
  MODEL_FLOOR,
  action_doctor,
  doctor,
  copyCheck,
  copyWarnings,
  refreshCommand,
  supersededPaths,
}
