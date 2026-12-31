/* Copyright (c) 2024-2025 Richard Rodger, MIT License */

import Fs from 'node:fs'
import Path from 'node:path'

import { prettyPino, Pino } from '@voxgig/util'

import * as JostracaModule from 'jostraca'
import { Aontu } from 'aontu'

import {
  showChanges,
} from '@voxgig/util'

import type {
  ActionContext,
  ActionResult,
} from './types'

import { SdkGenError, requirePath, isAuthActive, resolveAuthPrefix, resolveAuthIn, resolveAuthName, credentialPlacement, isAuthSuppressed, isHttpBasicAuth,
  CONFIG_DATA_THRESHOLD, CONFIG_REPR_VALUES, isConfigData, configRepr,
  configReprSetting, configDefinition, configOptions, configPlaced, clean, rawStringLiteral } from './utility'

import { Main } from './cmp/Main'
import { featureApplies, targetFeatures, featureTags, unknownTags, TAGS } from './helpers/applicability'
import { ExternalTarget } from './cmp/ExternalTarget'
import { readOverride, runOutput } from './helpers/placement'
import { refuseBrokenTargets } from './helpers/targetguard'
import type { ExternalOverride } from './helpers/placement'

import { KIT, resolvedSpec } from '@voxgig/apidef'
import { Deploy } from './cmp/Deploy'
import { Entity } from './cmp/Entity'
import { Feature } from './cmp/Feature'
import { Readme } from './cmp/Readme'
import { ReadmeTop } from './cmp/ReadmeTop'
import { AgentGuideTop } from './cmp/AgentGuideTop'
import { AgentGuide } from './cmp/AgentGuide'
import { AgentGuideFeature } from './cmp/AgentGuideFeature'
import { License, TargetLicense, TargetVersion, LICENSE_EXCLUDE, VERSION_EXCLUDE } from './cmp/License'
import { Security } from './cmp/Security'
import { PublishWorkflow } from './cmp/PublishWorkflow'
import { npmTrustScript } from './admin/npm-trust'
import { Changelog } from './cmp/Changelog'
import { Test } from './cmp/Test'
import { TestControl, TEST_CONTROL_EXCLUDE } from './cmp/TestControl'
import { ReadmeInstall } from './cmp/ReadmeInstall'
import { ReadmeQuick } from './cmp/ReadmeQuick'
import {
  ReadmeErrors, ReadmeErrorsGraphql, ReadmeErrorsValues, errorsDirectLead,
} from './cmp/ReadmeErrors'
import { ReadmeIntro } from './cmp/ReadmeIntro'
import { ReadmeModel } from './cmp/ReadmeModel'
import { ReadmeOptions } from './cmp/ReadmeOptions'
import { ReadmeEntity } from './cmp/ReadmeEntity'
import { ReadmeHowto } from './cmp/ReadmeHowto'
import { ReadmeExplanation, explainDirect, explainFeatureClass, explainState } from './cmp/ReadmeExplanation'
import { ReadmeRef } from './cmp/ReadmeRef'
import { ReadmeRefActions, ReadmeEntityActions } from './cmp/ReadmeRefActions'
import { ReadmeRefEvents } from './cmp/ReadmeRefEvents'
import {
  ReadmeHowtoGraphql, ReadmeRefGraphql, graphqlApi, graphqlRow, pathLabel,
} from './cmp/ReadmeGraphql'
import { ReadmeRefFeatures } from './cmp/ReadmeRefFeatures'
import { ReadmeRefFieldUse } from './cmp/ReadmeRefFieldUse'
import { ReadmeRefServers } from './cmp/ReadmeRefServers'
import { ReadmeRefValues } from './cmp/ReadmeRefValues'
import { ReadmeRefOptions, optionDocs } from './cmp/ReadmeRefOptions'
import type { OptionDoc } from './cmp/ReadmeRefOptions'
import { ReadmeRefFiles, ReadmeEntityFiles, fileEntities, fileMethods } from './cmp/ReadmeFiles'
import { activationNote, featureDocs } from './cmp/FeatureDocs'
import type { FeatureDoc } from './cmp/FeatureDocs'
import { FeatureHook } from './cmp/FeatureHook'
import { registerComponent } from './cmp/Registered'

import { resolvedFor, liveHint, pointFacts, boundedFacts, hasLiveScenarios } from './helpers/resolved'
import { definitionPlan, pointCredentials } from './helpers/definitionPlan'
import { RAW_BODY, bodyNote, fieldsComment, opRawBody, opRequestBody } from './helpers/media'
import { CODECS, CODEC_DIR, CODEC_TIERS, atTier, codecExcludes, codecSuite, codecTier, codecsUsed } from './helpers/codec'
import { copiedFiles } from './helpers/copied'
import type { RegisterOptions } from './cmp/Registered'

import { buildIdNames, entityRelationName, flowSteps } from './helpers/buildIdNames'
import { paramAncestors, hasParamAncestors } from './helpers/ancestors'
import { getMatchEntries } from './helpers/getMatchEntries'
import { collectDeps, optionalDeps } from './helpers/collectDeps'
import { guardModelNames } from './helpers/modelNames'
import { deriveSecurity, infoSecurity } from './helpers/security'
import { guardFlowSteps, leftWrites, warnLeftWrites } from './helpers/flowGuard'
import { guardModel } from './helpers/guardModel'
import { cdTarget, envLocalAt, readerDir } from './helpers/readerdir'
import {
  applyFacts, fact, refuseRootPlan, unsignedDigests, warnCredentialNames,
  warnDroppedSets,
  warnServerSets,
  warnSetFeatures,
  warnUnsignedDigests,
  warnUnusedCredentials,
} from './helpers/facts'
import { docFindings, inputFindings } from './helpers/doccheck'
import { generateByTarget } from './helpers/targetrun'
import { claimedFiles, pruneGenerated } from './helpers/generated'
import { cmp as labelledCmp } from './helpers/component'
import type { DepEntry } from './helpers/collectDeps'
import { canonKey, canonScalarKey } from './helpers/canonType'
import { JSON_LANG } from './helpers/language'
import { bindTargets, targetLanguage, targetWording } from './helpers/targetLanguage'
import type {
  Language, LanguageCall, LanguageCommands, LanguageExample, LanguagePackage, LanguageSdk,
  LanguageStrings, LanguageTypes, LanguageValues, PackageInput,
} from './helpers/language'
import type {
  EntityExample, ErrorMembers, ErrorsWording, ExplanationWording, GraphqlExample, GraphqlWording,
  IntroExample, IntroWording, StateExample, StationWording, Wording,
} from './helpers/wording'
import { canonToSpec, entityDataSpec, entityOpSpec, entitySpecs, validateSeeds } from './helpers/canonSpec'
import {
  optionSpec, optionTable, featureOptionSpec, entitySpecMap, requiredOptions, warnFeatureDefaults,
  warnIdleRequired,
} from './helpers/optspec'
import { fileContentDigest } from './helpers/fileFlow'
import { OP_SUFFIX, opTypeName, opParams, opTypeParams, activeArgs, entitySession, opReachable, opReachableAt, opReadsRecord, opNeedsAction, opNeedsHandle, ownPoint, opActions, actionUses, entityActions, entitySlots, sendsData, slotMedia, modelCodecs, cleanSkips, entityPath, directRoute, opRequestShape, opTypeShape, entityIdField, entityDataIdField, entityRecordIdField, entityOps, introOps, invalidRequest, entityPrimaryOp, pickExampleEntity, entityClassName, entityMatchItems, entityMatchFiles, entityMatchOpen, entityTypeCollisions, ungeneratedOps, warnUngeneratedOps, deriveEntityNames, entityCollection, routeParams, routeCall, routeDirectPath } from './helpers/opShape'
import { constructorNames, entityItemsPhrase, entityOpPhrase, entityCacheField, entityNames, matchTypeNames, memberNames, prefixLeadingDigit, safeNames, typeNames } from './helpers/naming'
import type { MatchTypeRule } from './helpers/naming'
import { omittedMembers } from './helpers/omitted'
import type { OmittedMembers } from './helpers/omitted'
import { serverVariables, hasServerVariables, serverVarEnv } from './helpers/serverVars'
import { clientOptions } from './helpers/clientOptions'
import {
  clientPairs, credentialIds, optionLines, optionMap, optionPairs, optionPath, optionVariables, serverVariableOption,
} from './helpers/optionkey'
import type { OptionPairs, OptionVariable } from './helpers/optionkey'
import { mcpTools, MCP_READ_OPS, MCP_WRITE_OPS } from './helpers/mcpTools'
import type { McpTool } from './helpers/mcpTools'
import { consumedTarget } from './helpers/consumer'
import type { Consumed } from './helpers/consumer'
import {
  idLiteral, introCall, mockExample, requiredItems, requestExampleItems, sendsId, matchExampleItems, fileCallItems,
  slotMatchItems, slotArgsItems, sessionMatchItems, fileExampleText,
} from './helpers/opExample'
import type { PrimaryCall, ArgItem, MockExample, MockItem } from './helpers/opExample'
import type { ExampleInput, ExampleParts, Grammar, OwnFetchLoad } from './helpers/exampleCall'
import { entityName, exampleValue, ownFetchLoad } from './helpers/exampleCall'
import {
  liveStrict, liveStrictNote, liveFlowNeeds, liveIdentity,
  liveRepeatsId, liveLoadComparesId, liveUnrouted,
  liveIdKey, liveExampleIds, liveArgs, liveQueryExamples, liveRouteExamples, liveStepExamples, directPoint,
  flowLoadRoute, flowLoadReadsRecord, flowOwnIdParams, flowRemoveChecked, liveFlowRoutes,
  liveEntity, LIVE_GETONLY_ENV, liveFlowSteps, liveStepId, liveGetOnly, liveGetOnlyReason,
  liveFlowPlan, liveGates,
  liveDirectGetOnly, liveExcludedLines, liveExcludedSummary,
} from './helpers/testPolicy'
import { pointSelect } from './helpers/sentArg'
import type { LiveFlowNeeds, LiveIdentity, LiveExcluded, LiveGetOnly, LiveGate, LiveKeyExcluded, FlowRouteArg, FlowLoadRoute } from './helpers/testPolicy'
import { pointSegments, pointParts, pointSlash, pointPlaceholders, pointTerminalParam, pointPathKey }
  from './helpers/pointPath'
import { pointIsGraphql, ownPointFirst, primaryPoint, graphqlDirectSkip } from './helpers/graphqlPoint'
import type { PathSegment } from './helpers/pointPath'
import { liveDirectDiscovery } from './helpers/liveDiscovery'
import type { LiveDiscovery } from './helpers/liveDiscovery'
import {
  featureOf,
  availableFeatures,
  findFeatureSources,
  featureExcludes,
  fullsetExcludes,
  srcFeatureExcludes,
  inactiveFeatureExcludes,
  pluginExcludes,
  pluginExcludesFor,
} from './helpers/featureSource'
import type { FeatureSource } from './helpers/featureSource'
import { stationLibrary } from './helpers/station'
import {
  assertMigrated,
  definitionPath,
  definitionFolder,
  definitionNames,
  indexPath,
} from './helpers/definition'
import { isNoise, copyOpts } from './helpers/junk'
import {
  MANIFEST,
  manifestPath,
  readManifest,
  validateManifest,
} from './helpers/manifest'
import type { Manifest, ManifestRead } from './helpers/manifest'
import {
  hasPackageName,
  sdkName,
  installCommand,
  registryState,
  registryNote,
  isPublished,
  registryName,
  vendorCommand,
  pkgDescription,
  tomlString,
  nonAffiliation,
  keywords,
  publisherInfo,
  isDefaultPublisher,
  securityContact,
  authorInfo,
  contributorList,
  envName,
  envToken,
  packageVersion,
  repoInfo,
  apiName,
  originName,
  PUBLISHER,
  PUBLISHER_URL,
  SECURITY_EMAIL,
  GENERATOR_URL,
} from './helpers/packageMeta'
import { modelText, seriesList } from './helpers/text'
import { alongsideNote } from './helpers/alongside'
import {
  npmScriptRm,
  npmScriptEnv,
  npmScriptTestSome,
} from './helpers/npmScripts'


import {
  action_target,
  target_add,
} from './action/target'

import {
  action_feature,
  feature_add,
} from './action/feature'

import {
  action_doctor,
  doctor,
  copyCheck,
} from './action/doctor'
import type { DoctorReport } from './action/doctor'

import {
  action_package,
  package_add,
  package_update,
} from './action/package'

import { cmd_package_check } from './action/check'

import { edition_add } from './action/edition'

// The verbs, built from the kind registry — see action/dispatch.
import { ACTION_MAP, actionNames, needsModel } from './action/dispatch'
import { KINDS } from './action/kind'
import { targetOrigins } from './action/resolve'



type SdkGenOptions = {
  folder: string
  fs: any
  root?: string
  def?: string
  model?: {
    folder: string
    entity: any
  }
  meta?: {
    name: string
  }
  debug?: boolean | string
  pino?: any, // ReturnType<typeof Pino>
  now?: () => number

  existing?: {
    txt?: any
    bin?: any
  }

  dryrun?: boolean

  external?: Record<string, ExternalOverride>
}


const { Jostraca } = JostracaModule


// Keeps the define phase's tree, whose File nodes name what a run claims.
const TreeRoot = JostracaModule.cmp(function TreeRoot(props: any) {
  props.holder.root = props.ctx$.root
})

function keepingTree(define: () => any, holder: { root?: any }) {
  return async () => {
    await define()
    TreeRoot({ holder })
  }
}


// The `const` block every action's model carries, and so what an add
// substitutes into the copies it writes.
function projectConst(model: any): any {
  const projectconst: any = { name: model.name }
  names(projectconst, model.name)
  projectconst.year = new Date().getFullYear()
  return projectconst
}


function modelError(path: string, cause: any, rooterrs: any[]): any {
  const detail = String(cause?.msg ?? cause?.message ?? cause ?? '').trim()

  const err: any = new SdkGenError(
    'Model Error: ' + path + '\n' + detail)

  err.cause$ = [cause]
  err.rooterrs$ = rooterrs

  // A syntax error is the user's typo, and there is nothing for them to do
  // with a stack. `why` lives on the structured entries rather than the
  // thrown wrapper, so it is read from the first of them.
  if ('syntax' === (cause?.why ?? rooterrs?.[0]?.why)) {
    err.uxmsg$ = true
  }

  return err
}


function SdkGen(opts: SdkGenOptions) {
  const fs = opts.fs || Fs
  const folder = opts.folder || '../'
  const now = opts.now || (() => Date.now())

  let aontu: any = null

  const jopts = {
    now,
    control: {
      dryrun: opts.dryrun
    },
    existing: {
      txt: {
        write: true,
        merge: false
      }
    },
    // No copied tree carries a maintainer's `.DS_Store` or `__pycache__` into
    // an SDK. Set here AND per call (see helpers/junk) — the actions run on
    // whatever instance their caller supplies, so neither placement covers
    // every path on its own.
    cmp: copyOpts()
  }

  const jostraca = Jostraca(jopts)

  const pino = prettyPino('sdkgen', opts)
  const log = pino.child({ cmp: 'sdkgen' })


  async function generate(spec: any) {
    const start = Date.now()
    const { model, config } = spec


    log.info({ point: 'generate-start', start, note: opts.dryrun ? '** DRY RUN **' : '' })
    log.debug({ point: 'generate-spec', spec })

    // BEFORE ANYTHING READS A NAME: the consumer's own Root.ts re-derives the
    // names per target, so only a correction made to the model itself
    // survives. A flow step whose call the runtime would refuse is switched
    // off too. See helpers/modelNames and helpers/flowGuard.
    deriveSecurity(model)

    guardModel(model, log)

    // Reloaded before the targets are bound, so the binding holds the language
    // modules the reloaded components import.
    let Root = spec.root

    if (null == Root && null != config?.root) {
      clear(config.root)
      const rootModule: any = require(config.root)
      Root = rootModule.Root
    }

    bindTargets(model, folder)
    applyFacts(model)

    // A target that would generate an SDK broken at build or run time is a
    // named error, so no document is gated on its state; see helpers/targetguard.
    refuseBrokenTargets(model)

    warnUngeneratedOps(model, log, targetOrigins(model))
    warnUnsignedDigests(model, log)
    warnServerSets(model, log)
    warnDroppedSets(model, log)
    warnSetFeatures(model, log)
    warnCredentialNames(model, log)
    warnUnusedCredentials(model, log)
    warnFeatureDefaults(model, log)
    warnIdleRequired(model, log)
    warnLeftWrites(model, log)

    const jopts = {
      fs: () => fs,
      folder,
      log: log.child({ cmp: 'jostraca' }),
      // apidef publishes the resolved definition on the model build's
      // context; jostraca merges `meta` into every component's ctx$, and
      // docgen is handed these same options.
      meta: { spec, apidef: resolvedSpec(spec.buildctx) },
      debug: opts.debug,
      existing: opts.existing,
      // Per-call, for the same reason the actions pass it: jostraca applies
      // OptionsShape to `generate`'s own options first, so its
      // `control.dryrun: false` default wins over the instance-level flag.
      control: {
        dryrun: !!opts.dryrun
      },
      // Per-call for the same reason as `control` above: an option the
      // instance carries is not reliably the one a generate sees.
      cmp: copyOpts(),
    }

    const root = Path.resolve(folder)

    // Generation renders from the copies in `.sdk`, not from the installed
    // generator, so an outdated copy would otherwise be used without a word.
    await warnCopies(root, model)

    const externalOverride = resolveExternalOverride(
      opts, log, Object.keys(model?.main?.[KIT]?.target || {}))
    // Snapshot the decision before preflight. In particular, do not check a
    // missing optional destination once for safety and AGAIN before writing:
    // if it appeared between those checks, the pass could write into content
    // that was never ownership-validated.
    const external: ExternalPlan[] =
      externalItems(model, root, ['target'], externalOverride)
        .map((ext) => ({ ...ext, skip: externalSkipReason(ext, fs) }))

    checkExternalFolders(external, root, fs)
    refuseRootPlan(model, external.map((ext) => ext.name))

    // A run override moves a target for this run only, so the committed files
    // keep describing the declared layout: the Root keeps the target, and the
    // components that write the target's own files skip it.
    const declaredOut = external.filter((ext) =>
      '' !== String(model.main[KIT][ext.kind]?.[ext.name]?.output?.path ?? ''))
    const relocated = external.filter((ext) => !declaredOut.includes(ext)).map((ext) => ext.name)
    warnStale(fs, log, root, external.filter((ext) => relocated.includes(ext.name)))

    const rootModel = 0 === declaredOut.length ? model : withoutExternal(model, declaredOut)
    const merged = await generateByTarget({
      jostraca, jopts: { ...jopts, meta: { ...jopts.meta, relocated } },
      define: () => Root({ model: rootModel }),
      targets: Object.keys(rootModel.main?.[KIT]?.target ?? {}).sort()
        .filter((name: string) => false !== rootModel.main[KIT].target[name]?.active),
      folder, fs, dryrun: !!opts.dryrun,
      callsites: [true, 'debug', 'trace'].includes(opts.debug as any),
      each: (jres: any) => showChanges(jopts.log, 'generate-result', jres, Path.dirname(process.cwd())),
    })

    for (const f of inputFindings(merged.docs, folder, (path: string) => fs.existsSync(path), !!opts.dryrun)) {
      log.warn({ point: f.point, file: f.file, line: f.line, note: f.note })
    }
    pruneGenerated({
      fs, log, project: root, out: root, jres: merged.jres, claims: merged.claims,
      dryrun: !!opts.dryrun, keep: relocated.map((name: string) => name + '/'),
    })

    // Docgen owns editions, destinations, templates, text QA and deployment.
    if (model?.main?.[KIT]?.doc?.active !== false && Object.values(model?.main?.[KIT]?.doc?.edition ?? {})
      .some((item: any) => item.active !== false)) {
      const docgenPath = require.resolve('@voxgig/docgen', {
        paths: [Path.join(root, '.sdk')],
      })
      await require(docgenPath).generate({ ...jopts, folder: root, model })
    }

    for (const ext of external) {
      const gone = false === ext.target.output?.create && !fs.existsSync(ext.folder)

      if (null != ext.skip || gone) {
        log[ext.active ? 'warn' : 'info']({
          point: 'generate-external-skip', target: ext.name, folder: ext.folder,
          note: ext.skip ?? (ext.name + ' output folder disappeared after ' +
            'preflight and output.create=false, not generated')
        })
        continue
      }

      log.info({
        point: 'generate-external', target: ext.name, folder: ext.folder,
        note: ext.name + ' -> ' + ext.folder
      })

      const sdkrelpath = externalSdkRel(ext, root, log)

      const etree: { root?: any } = {}
      const eres =
        await jostraca.generate(
        { ...jopts, folder: ext.folder },
        keepingTree(() => ExternalTarget({
          model, target: ext.target, cmpfolder: folder,
          // How to walk BACK to the SDK project from the destination. An
          // item generating out of tree usually sits beside the SDK in a
          // known layout, and its own docs, scripts and live tests need to
          // name that path.
          sdkrelpath,
        }), etree))

      showChanges(jopts.log, 'generate-result', eres, Path.dirname(process.cwd()))
      checkDocs(etree.root, ext.folder)
      pruneGenerated({
        fs, log, project: root, out: ext.folder, jres: eres,
        claims: claimedFiles(etree.root, ext.folder),
        dryrun: !!opts.dryrun,
      })
    }

    log.info({ point: 'generate-end' })

    return { ok: true, name: 'sdkgen' }
  }


  // A warning, never a failure: the text that breaks a link or a table may be
  // the spec's, which the project cannot edit.
  function checkDocs(tree: any, out: string) {
    for (const f of docFindings(tree, out, (path: string) => fs.existsSync(path), !!opts.dryrun)) {
      log.warn({ point: f.point, file: f.file, line: f.line, note: f.note })
    }
  }


  // A warning, never a failure: a difference may be a deliberate edit, and a
  // check that cannot run must not stop a build.
  async function warnCopies(root: string, model: any) {
    const sdk = Path.join(root, '.sdk')

    try {
      if (!fs.existsSync(Path.join(sdk, 'model'))) {
        return
      }

      // Compared with the values an add substituted. Generation derives its
      // own `const` later, in the project's Root.
      const lines = await copyCheck({
        fs: () => fs, log, folder: sdk,
        model: { ...model, const: projectConst(model) },
        url: '', jostraca, opts: { dryrun: !!opts.dryrun }, flags: {},
      } as ActionContext)

      for (const note of lines) {
        log.warn({ point: 'generate-copies', note })
      }
    }
    catch (err: any) {
      log.debug({ point: 'generate-copies-unchecked', err: err?.message })
    }
  }


  async function action(
    args: string[], flags?: Record<string, any>,
  ): Promise<any> {
    const actname = args[0]
    const actionFunc = ACTION_MAP[actname]

    if (null == actionFunc) {
      throw new SdkGenError(
        'Unknown action: ' + actname +
        ' (expected: ' + actionNames().join(', ') + ')')
    }

    const ctx = resolveActionContext(flags, needsModel(args))

    return await actionFunc(args, ctx)
  }


  function resolveActionContext(
    flags?: Record<string, any>, wantmodel?: boolean,
  ): ActionContext {

    const { model, url } = resolveModel(false !== wantmodel)

    const ctx: ActionContext = {
      fs: () => fs,
      log,
      folder: '.', // The `generate` folder,
      model,
      url,
      jostraca,
      opts,
      flags: flags ?? {},
    }

    return ctx
  }


  function resolveModel(wanted: boolean) {
    const path = './model/sdk.aontu'
    const errs: any[] = []

    // A verb that does not act on a project (see `needsModel`) is run where
    // there is no project model, so its absence is not an error there. Its
    // PRESENCE still is compiled — an author checking a package from inside a
    // project should get the same model every other verb gets.
    if (!wanted && !fs.existsSync(path)) {
      return { model: { main: {} } as any, url: path }
    }

    assertMigrated(fs, [
      path, ...Object.keys(KINDS).map((kind: string) => indexPath('.', kind))])

    if (null == aontu) {
      aontu = new Aontu()
    }

    const aopts = { path, errs }
    const src = fs.readFileSync(path, 'utf8')

    let model: any

    try {
      model = aontu.generate(src, aopts)
    }
    catch (aerr: any) {
      if (true !== aerr?.aontu) {
        throw aerr
      }

      // The structured errors are reachable after all — the thrown error
      // carries the accessor the empty array was standing in for.
      throw modelError(path, aerr,
        'function' === typeof aerr.errs ? aerr.errs() : [])
    }

    if (0 < errs.length) {
      throw modelError(path, errs[0], errs)
    }

    model.const = projectConst(model)

    // The model a generate prepares, without the notices, which belong to it.
    guardModel(model)
    applyFacts(model)

    return {
      model,
      url: path,
    }
  }


  const target = {
    add: async (targets: string[]): Promise<ActionResult> => {
      const ctx = resolveActionContext()
      return target_add(targets, ctx)
    }
  }

  const feature = {
    add: async (features: string[]): Promise<ActionResult> => {
      const ctx = resolveActionContext()
      return feature_add(features, ctx)
    }
  }

  // The third kind. sdkgen ships no docs items, so every ref here is a path
  // into a package — see action/docs.
  const edition = {
    add: async (items: string[]): Promise<ActionResult> => {
      const ctx = resolveActionContext()
      return edition_add(items, ctx)
    }
  }

  // The whole-package verbs. `flags` mirrors the CLI's `--only` / `--alias`,
  // for the same reason they are `action`'s second parameter rather than
  // constructor options: they are arguments to one call.
  const packages = {
    add: async (
      refs: string[], flags?: Record<string, any>,
    ): Promise<ActionResult> => {
      const ctx = resolveActionContext(flags)
      return package_add(refs, ctx)
    },

    list: async (): Promise<ActionResult> => {
      const ctx = resolveActionContext()
      return action_package(['package', 'list'], ctx)
    },

    update: async (
      names: string[], flags?: Record<string, any>,
    ): Promise<ActionResult> => {
      const ctx = resolveActionContext(flags)
      return package_update(names, ctx)
    },

    // Validate a package being AUTHORED — see action/check. The only verb
    // here that does not need a project model, because it does not act on a
    // project; `false` says so to `resolveActionContext`.
    check: async (refs?: string[]): Promise<ActionResult> => {
      const ctx = resolveActionContext(undefined, false)
      return cmd_package_check(['package', 'check', ...(refs ?? [])], ctx)
    },
  }

  // Has this project's `.sdk/` drifted from the scaffold? See action/doctor.
  const check = async (): Promise<ActionResult> => {
    const ctx = resolveActionContext()
    return doctor(ctx)
  }



  return {
    pino: pino as any,
    generate,
    action,
    check,
    edition,
    target,
    feature,

    // `package` is a reserved word in a strict-mode object shorthand, so the
    // local binding is `packages` and the PUBLIC name matches the CLI verb.
    package: packages,
  }

}


SdkGen.makeBuild = async function(opts: SdkGenOptions) {
  let sdkgen: any = undefined

  const config = {
    root: opts.root,
    def: opts.def || 'no-def',
    kind: 'openapi-3',
    model: opts.model ? (opts.model.folder + '/api.aontu') : 'no-model',
    meta: opts.meta || {},
  }

  let made: { fs: any, dryrun: boolean } | undefined = undefined

  return async function build(model: any, build: any, ctx: any) {
    // The model build's fs and dry-run flag, so a dry run writes nothing,
    // unless makeBuild was given its own: an explicit false stays false.
    const fs = opts.fs ?? build.fs
    const dryrun = !!(opts.dryrun ?? (build.dryrun || build.spec?.dryrun))

    if (null == sdkgen || made?.fs !== fs || made?.dryrun !== dryrun) {
      made = { fs, dryrun }
      sdkgen = SdkGen({
        ...opts,
        fs,
        dryrun,
        pino: build.log,
        debug: build.spec?.debug,
      })
    }

    return await sdkgen.generate({ model, build, config, buildctx: ctx })
  }
}



type ExternalSpec = {
  // Which kind's collection this item came from — `target` or `docs`. The
  // out-of-tree rules are the same for both; only the dispatch differs.
  kind: string
  name: string
  target: any
  folder: string
  active: boolean

  // The caller asked, at generate time, to write into a folder that CONTAINS
  // the SDK project. Never read from the model — see SdkGenOptions.external
  // and checkExternalFolders.
  enclosing: boolean
}


type ExternalPlan = ExternalSpec & {
  // Snapshotted before destination validation and consumed unchanged by the
  // generation loop, so a filesystem race cannot bypass the safety guard.
  skip: string | null
}


function resolveExternalOverride(
  opts: SdkGenOptions, log: any, targets: string[],
): Record<string, ExternalOverride> {
  const { override, named } = readOverride(opts.external, process.env.SDKGEN_EXTERNAL, targets)

  // LOUDLY. Generation writing somewhere other than the model says is
  // exactly the thing whose only previous trace was one INFO line naming a
  // resolved folder, and that cost a silent green run that emitted nothing.
  if (0 < named.length) {
    log.info({
      point: 'external-override',
      items: named.join(','),
      note: 'SDKGEN_EXTERNAL overrides the output of: ' + named.join(', '),
    })
  }

  return override
}


// SDK targets can generate into separately owned repositories. Documentation
// editions are confined to this SDK repository and are handled by docgen.
function externalItems(
  model: any, folder: string, kinds: string[],
  override: Record<string, ExternalOverride>,
): ExternalSpec[] {
  return kinds.flatMap((kind: string) => {
    const items = model?.main?.[KIT]?.[kind] || {}

    return Object.keys(items).sort()
      .map((name: string) => {
        // Overrides are keyed by installed target name.
        const ov = override[name] || {}

        // A copy, so the override never writes back into the model: the
        // in-tree pass still reads it, and `target add` round-trips it to disk.
        const output = runOutput(items[name]?.output, ov)

        return { kind, name, target: { ...items[name], output }, ov }
      })
      // AFTER the override, so it can send an item out of tree that the
      // model generates in tree. The machinery needs nothing else for that:
      // withoutExternal takes it out of the in-tree pass by kind:name, and
      // every destination guard below runs on it either way.
      .filter((t: any) => {
        const path = t.target.output.path
        return null != path && '' !== path
      })
      .map((t: any) => ({
        kind: t.kind,
        name: t.name,
        target: t.target,
        folder: Path.resolve(folder, String(t.target.output.path)),
        enclosing: true === t.ov.enclosing,
        active: false !== t.target.active,
      }))
  })
}


// A target this run writes elsewhere leaves its earlier in-tree output as it was.
function warnStale(fs: any, log: any, root: string, moved: ExternalSpec[]): void {
  for (const ext of moved) {
    const folder = Path.join(root, ext.name)
    if (fs.existsSync(folder)) {
      log.warn({
        point: 'generate-external-stale', target: ext.name, folder,
        note: ext.name + '/ holds an earlier in-tree generation, and this run writes ' +
          ext.name + ' to ' + ext.folder + ': the in-tree copy is left as it was, and is stale'
      })
    }
  }
}


function externalSkipReason(ext: ExternalSpec, fs: any): string | null {
  if (!ext.active) {
    return ext.name + ' inactive, not generated'
  }

  if (false === ext.target.output?.create && !fs.existsSync(ext.folder)) {
    return ext.name + ' output folder does not exist and ' +
      'output.create=false, not generated'
  }

  return null
}


// The `.jostraca` bookkeeping tree (meta log + a duplicate of the last
// generated output) that jostraca leaves at an output root. It is the only
// on-disk evidence that this toolchain has generated into a directory
// before, so it doubles as the OWNERSHIP MARKER: a destination carrying one
// has been generated into already, whoever set it up.
const EXTERNAL_MARKER = '.jostraca'



function checkExternalFolders(external: ExternalPlan[], root: string, fs: any) {
  const claimed: Record<string, string> = {}

  for (const ext of external) {
    if (!ext.active) continue

    const label = ext.kind.charAt(0).toUpperCase() + ext.kind.slice(1)

    const where = label + ' "' + ext.name + '" has output path "' +
      ext.target.output.path + '", which resolves to: ' + ext.folder +
      '\n  (SDK project: ' + root + ')'

    if (true === ext.target.output.root) {
      throw new SdkGenError(
        label + ' "' + ext.name + '" declares both `output: path` and ' +
        '`output: root: true`.\n  ' + where +
        '\n  `path` generates it into another repository and `root` at the ' +
        'root of this one. Keep one.')
    }

    if (ext.folder === root || folderContains(root, ext.folder)) {
      throw new SdkGenError(
        'External output path is inside the SDK project.\n  ' + where +
        '\n  An item generating into the SDK project must leave `output: ' +
        'path` unset — it is then generated in-tree, as <sdk-project>/' +
        ext.name + '/.')
    }

    if (folderContains(ext.folder, root) && !ext.enclosing) {
      throw new SdkGenError(
        'External output path contains the SDK project.\n  ' + where +
        '\n  Generation would write this package over the directory holding ' +
        'the SDK project itself.' +
        '\n  If that is deliberate — the SDK is checked out INSIDE its own ' +
        'output folder, and regenerates it — say so at generate time with ' +
        '`enclosing: true` in the ' + ext.name + ' entry of SDKGEN_EXTERNAL ' +
        'or the `external` build option. It cannot be set in the model.')
    }

    // ACROSS KINDS, not within one: `docs` and `target` are separate
    // namespaces, so an item of each may legitimately be called `api` — and
    // pointing both at one folder is the mistake this catches.
    if (null != claimed[ext.folder]) {
      throw new SdkGenError(
        'External output path is already claimed by ' +
        claimed[ext.folder] + '.\n  ' + where +
        '\n  Two items generating into the same folder overwrite each ' +
        'other, in whatever order the passes run.')
    }
    claimed[ext.folder] = ext.kind + ' "' + ext.name + '"'

    if (!fs.existsSync(ext.folder)) continue

    if (!fs.statSync(ext.folder).isDirectory()) {
      throw new SdkGenError(
        'External output path is not a folder.\n  ' + where)
    }

    if (true === ext.target.output.adopt) continue

    if (ext.enclosing) continue

    const entries: string[] = fs.readdirSync(ext.folder)
      .map((entry: any) => String(entry))

    if (entries.includes(EXTERNAL_MARKER)) continue

    const content = entries.filter((entry) => !isNoise(entry))

    if (0 < content.length) {
      throw new SdkGenError(
        'External target output folder already holds content this generator ' +
        'did not write.\n  ' + where +
        '\n  Found: ' + content.slice(0, 8).join(', ') +
        (8 < content.length ? ', ...' : '') +
        '\n  Generation OVERWRITES, so this would replace that content. ' +
        'Check the path;\n  if the folder is right, declare it: `main: kit: ' +
        'target: \'' + ext.name + '\': output: adopt: true`.')
    }
  }
}


// Is `path` inside `folder`? Both must already be resolved. Path.relative
// rather than a string prefix, so that a sibling whose name merely STARTS
// with the folder's ('/x/sdk' vs '/x/sdk-provider') is not read as nested.
function folderContains(folder: string, path: string): boolean {
  const rel = Path.relative(folder, path)
  return '' !== rel && !rel.startsWith('..' + Path.sep) && '..' !== rel &&
    !Path.isAbsolute(rel)
}


function externalSdkRel(ext: ExternalSpec, root: string, log: any): string {
  const declared = String(ext.target.output?.sdkrel || '')
  if ('' !== declared) return declared

  const derived = Path.relative(ext.folder, root).split(Path.sep).join('/')

  // Every segment that is not '..' is a real directory name on the way back
  // down to the SDK project. The LAST is the project's own folder; any
  // earlier one is a directory ABOVE it, which nothing in the model declares.
  const named = derived.split('/').filter((seg) => '..' !== seg)

  if (ext.enclosing) {
    return derived
  }

  if (1 < named.length) {
    log.warn({
      point: 'external-sdkrel-derived', target: ext.name, sdkrel: derived,
      note: ext.name + ': path back to the SDK project derived as \'' +
        derived + '\', which names ' + (named.length - 1) +
        ' directory(s) above the SDK project that the model does not ' +
        'declare — this machine\'s layout will be committed to the ' +
        'generated files. Declare `output: sdkrel` instead.'
    })
  }

  return derived
}


function withoutExternal(
  model: any, external: { kind: string, name: string }[],
): any {
  const drop = new Set(external.map((e) => e.kind + ':' + e.name))

  const kit: any = { ...model.main[KIT] }

  for (const kind of new Set(external.map((e) => e.kind))) {
    const items = model?.main?.[KIT]?.[kind] || {}
    const kept: any = {}

    for (const name of Object.keys(items)) {
      if (!drop.has(kind + ':' + name)) {
        kept[name] = items[name]
      }
    }

    kit[kind] = kept
  }

  if (Array.isArray(kit.fact?.active)) {
    kit.fact = { ...kit.fact, active: kit.fact.active.filter((name: string) => !drop.has('target:' + name)) }
  }

  return {
    ...model,
    main: { ...model.main, [KIT]: kit },
  }
}


// Adapted from https://github.com/sindresorhus/import-fresh - Thanks!
function clear(path: string) {
  if (null == path) {
    return
  }

  let filePath = require.resolve(path)

  if (require.cache[filePath]) {
    const children = require.cache[filePath].children.map(child => child.id)

    // Delete module from cache
    delete require.cache[filePath]

    for (const id of children) {
      clear(id)
    }
  }


  if (require.cache[filePath] && require.cache[filePath].parent) {
    let i = require.cache[filePath].parent.children.length

    while (i--) {
      if (require.cache[filePath].parent.children[i].id === filePath) {
        require.cache[filePath].parent.children.splice(i, 1)
      }
    }
  }

}




export type {
  ArgItem,
  ExampleInput,
  ExampleParts,
  Grammar,
  OwnFetchLoad,
  MockExample,
  MockItem,
  PrimaryCall,
  Language,
  LanguageCall,
  LanguageCommands,
  LanguageExample,
  LanguagePackage,
  LanguageSdk,
  LanguageStrings,
  LanguageTypes,
  LanguageValues,
  PackageInput,
  EntityExample,
  ErrorMembers,
  ErrorsWording,
  ExplanationWording,
  GraphqlExample,
  GraphqlWording,
  IntroExample,
  IntroWording,
  StateExample,
  StationWording,
  Wording,
  MatchTypeRule,
  SdkGenOptions,
  McpTool,
  Consumed,
  DepEntry,
  LiveFlowNeeds,
  LiveIdentity,
  LiveExcluded,
  LiveGetOnly,
  LiveGate,
  LiveKeyExcluded,
  FlowRouteArg,
  FlowLoadRoute,
  PathSegment,
  LiveDiscovery,
  FeatureSource,
  DoctorReport,
  RegisterOptions,
  Manifest,
  ManifestRead,
  FeatureDoc,
  OptionDoc,
  OmittedMembers,
  OptionPairs,
  OptionVariable,
}

export * from './legacy'

export type {
  SdkModel,
  ModelKit,
  ModelTarget,
  ModelFeature,
  ModelEntity,
  ModelDep,
  ModelHook,
} from './types'

export type {
  FileLang,
  FileMethod,
  FileMethodDoc,
} from './cmp/ReadmeFiles'



type Component = (props: any, children?: any) => void


export const cmp: typeof JostracaModule.cmp = labelledCmp
export const names: (base: any, name: string, prop?: string) => any = JostracaModule.names
export const each: (subject?: any, apply?: any) => any = JostracaModule.each
export const snakify: (input: any[] | string) => string = JostracaModule.snakify
export const camelify: (input: any[] | string) => string = JostracaModule.camelify
export const kebabify: (input: any[] | string) => string = JostracaModule.kebabify
export const cmap: (o: any, p: any) => any = JostracaModule.cmap
export const vmap: (o: any, p: any) => any = JostracaModule.vmap
export const get: (root: any, path: string | string[]) => any = JostracaModule.get
export const getx: (root: any, path: string | string[]) => any = JostracaModule.getx
export const template: (root: any, path: string | string[]) => any = JostracaModule.template
export const indent: (src: string, indent: string | number | undefined) => any = JostracaModule.indent

export const deep: (...args: any[]) => any = JostracaModule.deep
export const omap: (...args: any[]) => any = JostracaModule.omap


export const Project: Component = JostracaModule.Project
export const Folder: Component = JostracaModule.Folder
export const File: Component = JostracaModule.File
export const Content: Component = JostracaModule.Content
export const Copy: Component = JostracaModule.Copy
export const Fragment: Component = JostracaModule.Fragment
export const Inject: Component = JostracaModule.Inject
export const Line: Component = JostracaModule.Line
export const Slot: Component = JostracaModule.Slot
export const List: Component = JostracaModule.List


export {
  Main,
  Deploy,
  License,
  TargetLicense,
  TargetVersion,
  LICENSE_EXCLUDE,
  VERSION_EXCLUDE,
  Security,
  PublishWorkflow,
  npmTrustScript,
  Changelog,
  Entity,
  Feature,
  Test,
  TestControl,
  TEST_CONTROL_EXCLUDE,
  Readme,
  ReadmeTop,
  AgentGuideTop,
  AgentGuide,
  AgentGuideFeature,
  ReadmeInstall,
  ReadmeQuick,
  ReadmeErrors,
  ReadmeErrorsGraphql,
  ReadmeErrorsValues,
  errorsDirectLead,
  ReadmeIntro,
  ReadmeModel,
  ReadmeOptions,
  ReadmeEntity,
  ReadmeHowto,
  ReadmeExplanation,
  explainDirect,
  explainFeatureClass,
  explainState,
  ReadmeRef,
  ReadmeRefActions,
  ReadmeEntityActions,
  ReadmeHowtoGraphql,
  ReadmeRefEvents,
  ReadmeRefFeatures,
  ReadmeRefGraphql,
  graphqlApi,
  graphqlRow,
  pathLabel,
  ReadmeRefFieldUse,
  ReadmeRefServers,
  ReadmeRefValues,
  ReadmeRefOptions,
  ReadmeRefFiles,
  ReadmeEntityFiles,
  fileEntities,
  fileMethods,
  FeatureHook,
  registerComponent,
  resolvedFor,
  liveHint,
  pointFacts,
  boundedFacts,
  hasLiveScenarios,
  definitionPlan,
  pointCredentials,
  RAW_BODY,
  bodyNote,
  fieldsComment,
  CODECS,
  CODEC_DIR,
  CODEC_TIERS,
  atTier,
  codecExcludes,
  codecSuite,
  codecTier,
  codecsUsed,
  opRawBody,
  opRequestBody,

  Jostraca,
  SdkGen,

  requirePath,
  isAuthActive,
  resolveAuthPrefix,
  resolveAuthIn,
  resolveAuthName,
  credentialPlacement,
  isAuthSuppressed,
  isHttpBasicAuth,
  CONFIG_DATA_THRESHOLD,
  CONFIG_REPR_VALUES,
  isConfigData,
  configRepr,
  configReprSetting,
  configDefinition,
  configOptions,
  configPlaced,
  clean,
  rawStringLiteral,

  // Scaffold components need this to fail a generation with an actionable
  // message rather than a bare Error (a consumer guards on the target it wraps).
  SdkGenError,

  buildIdNames,
  entityRelationName,
  paramAncestors,
  hasParamAncestors,
  flowSteps,
  getMatchEntries,
  collectDeps,
  optionalDeps,

  pointSegments,
  pointParts,
  pointSlash,
  pointPlaceholders,
  pointTerminalParam,
  pointPathKey,
  pointIsGraphql,
  ownPointFirst,
  primaryPoint,
  graphqlDirectSkip,
  liveDirectDiscovery,
  canonToSpec,
  entityDataSpec,
  entityOpSpec,
  entitySpecs,
  validateSeeds,
  optionSpec,
  optionTable,
  featureOptionSpec,
  entitySpecMap,
  requiredOptions,
  canonKey,
  JSON_LANG,
  targetLanguage,
  targetWording,
  canonScalarKey,

  OP_SUFFIX,
  opTypeName,
  opParams,
  opTypeParams,
  opReachable,
  opReachableAt,
  opReadsRecord,
  pointSelect,
  activeArgs,
  entitySession,
  fileContentDigest,
  routeParams,
  routeCall,
  routeDirectPath,
  invalidRequest,
  opNeedsAction,
  opNeedsHandle,
  ownPoint,
  opActions,
  entityActions,
  actionUses,
  entitySlots,
  sendsData,
  slotMedia,
  modelCodecs,
  cleanSkips,
  entityPath,
  directRoute,
  opRequestShape,
  opTypeShape,
  entityIdField,
  entityDataIdField,
  entityRecordIdField,
  entityOps,
  introOps,
  entityPrimaryOp,
  pickExampleEntity,
  entityClassName,
  entityMatchItems,
  entityMatchFiles,
  entityMatchOpen,
  entityTypeCollisions,
  ungeneratedOps,
  warnUngeneratedOps,
  unsignedDigests,
  warnUnsignedDigests,
  deriveEntityNames,
  entityCollection,
  guardModelNames,
  guardFlowSteps,
  leftWrites,
  guardModel,
  envLocalAt,
  readerDir,
  cdTarget,
  applyFacts,
  deriveSecurity,
  infoSecurity,
  fact,
  projectConst,
  entityItemsPhrase,
  entityOpPhrase,
  entityNames,
  constructorNames,
  matchTypeNames,
  memberNames,
  omittedMembers,
  safeNames,
  typeNames,
  entityCacheField,
  mcpTools,
  MCP_READ_OPS,
  MCP_WRITE_OPS,
  serverVariables,
  clientOptions,
  hasServerVariables,
  serverVarEnv,
  liveStrict,
  liveStrictNote,
  liveFlowNeeds,
  liveIdentity,
  liveRepeatsId,
  liveLoadComparesId,
  liveUnrouted,
  liveIdKey,
  liveExampleIds,
  liveArgs,
  liveQueryExamples,
  directPoint,
  liveRouteExamples,
  liveStepExamples,
  flowLoadRoute,
  flowLoadReadsRecord,
  flowOwnIdParams,
  flowRemoveChecked,
  liveFlowRoutes,
  liveEntity,
  LIVE_GETONLY_ENV,
  liveFlowSteps,
  liveStepId,
  liveGetOnly,
  liveGetOnlyReason,
  liveFlowPlan,
  liveGates,
  liveDirectGetOnly,
  liveExcludedLines,
  liveExcludedSummary,
  idLiteral,
  introCall,
  mockExample,
  entityName,
  exampleValue,
  ownFetchLoad,
  requiredItems,
  requestExampleItems,
  sendsId,
  matchExampleItems,
  fileCallItems,
  fileExampleText,
  slotMatchItems,
  slotArgsItems,
  sessionMatchItems,
  featureOf,
  availableFeatures,
  findFeatureSources,
  featureExcludes,
  fullsetExcludes,
  srcFeatureExcludes,
  inactiveFeatureExcludes,
  pluginExcludes,
  pluginExcludesFor,
  copiedFiles,
  stationLibrary,

  featureApplies,
  targetFeatures,
  activationNote,
  featureDocs,
  optionDocs,
  optionLines,
  optionPath,
  optionPairs,
  clientPairs,
  optionMap,
  optionVariables,
  credentialIds,
  serverVariableOption,
  featureTags,
  unknownTags,
  TAGS,

  definitionPath,
  definitionFolder,
  definitionNames,

  MANIFEST,
  manifestPath,
  readManifest,
  validateManifest,

  prefixLeadingDigit,

  hasPackageName,
  sdkName,
  installCommand,
  registryState,
  registryNote,
  isPublished,
  registryName,
  vendorCommand,
  pkgDescription,
  tomlString,
  nonAffiliation,
  keywords,
  publisherInfo,
  isDefaultPublisher,
  securityContact,
  authorInfo,
  contributorList,
  envName,
  envToken,
  packageVersion,
  repoInfo,
  apiName,
  originName,
  PUBLISHER,
  PUBLISHER_URL,
  SECURITY_EMAIL,
  GENERATOR_URL,
  modelText,
  seriesList,
  alongsideNote,
  consumedTarget,
  npmScriptRm,
  npmScriptEnv,
  npmScriptTestSome,
}
