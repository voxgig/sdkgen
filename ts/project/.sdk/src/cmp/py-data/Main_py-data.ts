
import {
  cmp, each,
  File, Content, Copy, Folder,
  entityCollection, entityOps, entityIdField, matchArg, dataArg, idLiteral,
  collectDeps, pkgDescription, tomlString, keywords, repoInfo, apiName,
  packageName, registryState, consumedTarget, fact, targetFeatures, entitySlots, slotMedia, fileMethods,
  packageVersion, clientPairs, credentialIds, optionPath, requiredOptions, litFor, mockExample, requiredItems,
  slotMatchItems, slotArgsItems, activeArgs, opRequestShape,
  TargetLicense,
  LICENSE_EXCLUDE,
} from '@voxgig/sdkgen'

import type { Consumed, OptionPairs } from '@voxgig/sdkgen'

import {
  KIT,
} from '@voxgig/apidef'

import { LANG, canonToDtype, pyAccessor } from './Language_py-data'




const FRAME_OP = 'list'
const SERIES_OP = 'load'


const Main = cmp(function Main(props: any) {
  const { target, ctx$ } = props
  const { model, log } = ctx$

  const sdk = consumedTarget(model, target, ctx$.stdrep.SDKREL)

  const kit = model.main[KIT]
  const name = model.const.Name
  const lower = String(name).toLowerCase()
  const ENV = fact(kit, 'env').prefix
  const sdkModule = `${lower}_sdk`
  const sdkClass = `${name}SDK`
  const dataModule = `${lower}_data`

  // What the SDK needs from the caller: a key, a secret beside it for HTTP
  // Basic, and, where the server URL has a variable with no default, a base
  // URL, since guessing a host produces confusing 404s.
  const keyed = fact(kit, 'auth').apikey
  const secret = fact(kit, 'auth').secret
  // The options the SDK refuses to construct without, none unless the project
  // requires its credential: the SDK decides, and data() says where to set one.
  const refused: string[] = fact(kit, 'auth').credential
  // Whether the notebook and README set the key, and what they say of it, by
  // what the first table's call needs.
  const quick = fact(kit, 'quick').data
  const needsBase = (fact(kit, 'server') as any[]).some((v: any) => v.required)
  // With the SDK's paging feature, data() switches it on and an accessor
  // fetches every page; without it there is one page to fetch.
  const paging = null != targetFeatures(model, sdk.name).paging
  // Station, like secrets, places the credential after the SDK's construction check.
  const stationed = null != targetFeatures(model, sdk.name).station
  // The options the text names, as a caller sets them where the model puts them.
  const authPath = optionPath(model, 'auth.active')
  const authOff = null == authPath ? null : pyKeyword(authPath, 'False')
  const featureOption = optionPath(model, 'feature') ?? 'feature'
  // The options the project requires of a live client, as arguments of data(),
  // which switches paging on only for a caller who sets no option of it.
  const on = paging ? ['paging'] : []
  const paged = requiredOptions(model, sdk.name, on).some(([id]) => id.startsWith('feature.paging.'))
  const asked = clientPairs(model, sdk.name, LANG, paged ? [['feature.paging.active', 'True']] : [], on)
    .map(([key, value]) => key + '=' + pyValue(value))

  const ents = each(entityCollection(model))
    .filter((e: any) => e && null != e.name && false !== e.active)

  const frameEnts = ents.filter((e: any) => entityOps(e).includes(FRAME_OP))
  const first = kit.entity[quick.entity]
  const seriesEnts = ents.filter((e: any) =>
    entityOps(e).includes(SERIES_OP) && null != entityIdField(e))

  const write = writeCall(ents)
  const files = fileSlots(model, sdk.name, ents)
  const accessor = accessorNames(frameEnts, seriesEnts, 0 < files.slotted.length ? ['slots'] : [])

  log.info({
    point: 'py-data-entities', target: target.name,
    note: `frames:${frameEnts.length} series:${seriesEnts.length} of ${ents.length}`,
  })

  Copy({
    from: 'tm/' + target.name,
    exclude: [LICENSE_EXCLUDE, /src\//, /pkg\//],
    replace: { ...ctx$.stdrep, CONSUMEDREL: sdk.path },
  })

  Folder({ name: dataModule }, () => {
    Copy({
      from: 'tm/' + target.name + '/pkg',
      exclude: 0 < files.slotted.length ? [] : [/files\.py$/],
      replace: { ...ctx$.stdrep },
    })
    DataClient({ model, name, lower, ENV, sdkModule, sdkClass, dataModule, needsBase, keyed, secret, refused, write,
      paging, authOff, featureOption, stationed })
    EntityFrames({ model, frameEnts, seriesEnts, accessor, lower, dataModule, paging, files, sdkModule })
  })

  Gitignore({})
  TargetLicense({ target })
  Package({ target, model, lower, dataModule, sdk })
  EntityFramesTest({ frameEnts, seriesEnts, first, accessor, lower, sdkModule, sdkClass, dataModule, keyed, secret,
    needsBase, paging })
  if (0 < files.slotted.length) {
    FilesTest({ files, dataModule, keyed, secret, asked })
  }
  Readme({ target, model, name, lower, ENV, dataModule, frameEnts, seriesEnts, first, accessor, needsBase, keyed, secret,
    refused, sdk, write, paging, files, quick, authOff, featureOption, stationed, asked })
  AgentGuide({ model, name, lower, ENV, dataModule, frameEnts, seriesEnts, accessor, needsBase, keyed, secret, refused, sdk,
    write, paging, authOff, stationed, asked })
  Quickstart({ target, model, name, lower, ENV, dataModule, first, accessor, needsBase, keyed, secret, refused, sdk, write,
    paging, quick, asked })
})


// Whether a call can read a slot's bytes: not where only a record that was answered
// before holds the link.
function reads(slot: any): boolean {
  const link = slot.link?.read
  return null != slot.read || (null != link && ('' !== link.action || 'load' === link.op))
}


// What the operation that hands out the link of a slot with no read of its own takes in
// its body.
function linkArgs(ent: any, slot: any): string[] {
  if (null != slot.read) {
    return []
  }
  const { op, action } = slot.link.read
  const points = each(ent.op[op].points).filter((pt: any) => action === String(pt?.q?.['$action'] ?? ''))
  const placed = points.flatMap((pt: any) => Object.values(activeArgs(pt?.g)).flat()).map((arg: any) => arg?.n)
  return opRequestShape({ ...ent, op: { ...ent.op, [op]: { ...ent.op[op], points } } }, op).items
    .filter((it: any) => !it.assumed && null == it.in && !placed.includes(it.name)).map((it: any) => it.name)
}


// The slots this package saves: each active entity's slots the API reads,
// where the SDK it wraps ships the binary feature with its fs plugin on.
// needsFs: the model has such a slot and the fs plugin is off.
function fileSlots(model: any, sdkName: string, ents: any[]) {
  const binary = targetFeatures(model, sdkName).binary
  const shipped = null != binary && false !== binary.active
  const { links, sessions } = fileMethods(model, model.main[KIT].target[sdkName])
  const read = ents.filter((ent: any) => null != entityIdField(ent))
    .map((ent: any) => ({ ent, slots: entitySlots(ent, { links, sessions }).filter(reads) }))
    .filter((item: any) => 0 < item.slots.length)
  const fsOn = shipped && true === binary.plugin?.fs?.active
  return { slotted: fsOn ? read : [], needsFs: shipped && !fsOn && 0 < read.length }
}


function saveMethod(ent: any): string {
  return 'save_' + String(ent.name).toLowerCase().replace(/[^A-Za-z0-9_]/g, '_') + '_slot'
}


// The pip arguments that install this package and the Python SDK it wraps
// before either is on PyPI: from this repository, where it holds both.
function gitInstall(model: any, target: any, sdk: Consumed): [string, string] {
  const { repoUrl } = repoInfo(model)
  const sub = (dir: string) => '.' === dir ? '' : '#subdirectory=' + dir
  const own = 'external' === fact(target, 'place') ? '.' : fact(target, 'dir')
  return [
    '' === sdk.dir ? `"${packageName(model, sdk.name)}"` : `"git+${repoUrl}${sub(sdk.dir)}"`,
    `"git+${repoUrl}${sub(own)}"`,
  ]
}


// A write the API has, on the first entity with one, as a call on the wrapped
// client; null when it has none.
function writeCall(ents: any[]): string | null {
  for (const ent of ents) {
    const op = ['create', 'update', 'remove'].find((name) => entityOps(ent).includes(name))
    if (null != op) {
      const idF = entityIdField(ent)
      return `ad.sdk.${pyAccessor(ent.Name)}().${op}(${'remove' === op ?
        matchArg(LANG, ent, op, idF, idLiteral(ent, op, idF)) : dataArg(LANG, ent, op, idF)})`
    }
  }
  return null
}


// The Python SDK as a document names it, and where it is.
function pySdk(sdk: Consumed, link: boolean): string {
  return '' !== sdk.dir ? (link ? `the sibling [Python SDK](${sdk.path}) in this repo` :
    `the sibling Python SDK at \`${sdk.path}\``) :
    sdk.away ? 'the Python SDK in ' + ('' === sdk.url ? 'its own repository' :
      `[its own repository](${sdk.url})`) : `the Python SDK at \`${sdk.path}\``
}


const Gitignore = cmp(function Gitignore(_props: any) {
  File({ name: '.gitignore' }, () => Content(`__pycache__/
*.py[cod]
/dist/
/build/
*.egg-info/
.pytest_cache/
.ipynb_checkpoints/
`))
})


const Package = cmp(function Package(props: any) {
  const { target, model, lower, dataModule, sdk } = props
  const ctx$ = props.ctx$

  const distName = packageName(model, target.name)
  // The Python SDK this package WRAPS, under its own installed name.
  const sdkDist = packageName(model, sdk.name)
  // An older SDK lacks the option table this package imports.
  const sdkFloor = packageVersion(model, sdk.name)
  const { repoUrl, issuesUrl } = repoInfo(model)
  const kw = keywords(model).concat(['pandas', 'dataframe', 'notebook', 'colab'])
    .map((k) => `"${k}"`).join(', ')

  File({ name: 'pyproject.toml' }, () => {
    Content(`[build-system]
requires = ["setuptools>=77.0.3"]
build-backend = "setuptools.build_meta"

[project]
name = "${distName}"
version = "${packageVersion(model, target.name)}"
description = ${tomlString(pkgDescription(model, target.name))}
readme = "README.md"
license = "MIT"
requires-python = ">=3.10"
keywords = [${kw}]
dependencies = [
    "${sdkDist}>=${sdkFloor}",
`)

    // pandas (and anything a feature adds) from the target model. The sibling
    // SDK dep is emitted above rather than declared in the aontu, because its
    // distribution name is derived from the model, not fixed.
    const seen = new Set<string>([sdkDist])
    for (const d of collectDeps(model, target.name, target.deps, ctx$.log)) {
      if (seen.has(d.name)) continue
      seen.add(d.name)
      const v = d.source === 'target' ? (d.version || '0.0') : d.version
      Content(`    "${d.name}>=${v}",
`)
    }

    Content(`]

[project.urls]
Homepage = "${repoUrl}"
Repository = "${repoUrl}"
Issues = "${issuesUrl}"

# A single package, deliberately. Emitting auth/fetch/frames as top-level
# modules would put names that are both real PyPI distributions and common
# notebook scratch files onto sys.path, where Colab's working directory wins.
[tool.setuptools.packages.find]
include = ["${dataModule}*"]
`)
  })
})


// The DataClient module: `data()` plus the wrapper that owns credential
// discovery and exposes the raw SDK as an escape hatch.
const DataClient = cmp(function DataClient(props: any) {
  const { model, name, ENV, sdkModule, sdkClass, dataModule, needsBase, keyed, secret, refused, write, paging,
    authOff, featureOption, stationed } = props

  const baseCheck = needsBase
    ? `
    if not base_url:
        raise ValueError(auth.missing_base_message("${ENV}"))
`
    : ''

  // What data() finds for itself, and where it looks.
  const args = [...(keyed ? ['token'] : []), ...(secret ? ['secret'] : []), 'base_url']
  const found = [...(keyed ? [ENV + '_APIKEY'] : []), ...(secret ? [ENV + '_SECRET'] : []),
    ...(needsBase ? [ENV + '_BASE'] : [])]
  const discovery = 0 === found.length ? '' : `
    Discovery order (first hit wins):
      1. the ${args.map((arg) => '\`' + arg + '\`').join(' / ')} arguments
      2. Colab secrets  — ${found.join(' / ')}
      3. environment    — ${found.join(' / ')}
${!keyed ? '' : 0 < refused.length ? `
    Where the SDK refuses a client without its credential, data() raises
    ValueError, which says where to set it. ${null == authOff ? 'Test mode' : authOff + ', test mode'} and an
    active ${stationed ? 'secrets or station' : 'secrets'} feature build the client without one, as the SDK does.
` : `
    A credential found nowhere is left out, and the client sends none.
`}`
  const params = args.map((arg) => `    ${arg}: str | None = None,\n`).join('')
  const resolve = keyed ? `    token, base_url, _source = auth.resolve("${ENV}", token, base_url)
` : `    base_url = auth.resolve("${ENV}", None, base_url)[1]
`
  const resolveSecret = secret ? `    secret = auth.resolve("${ENV}", secret, None, token_key="${ENV}_SECRET")[0]
` : ''
  const [credId, secretId] = credentialIds(model)
  const given = [...(keyed && null != credId ? [[credId, 'token']] : []),
    ...(secret && null != secretId ? [[secretId, 'secret']] : [])]
  const whereFound = given.map(([id, arg]) =>
    `    if ${arg}:\n        opts = with_default(opts, OPTION["${id}"]["path"], ${arg})\n`).join('')
  // Whether a client without its credential is refused is the SDK's rule, with
  // its exemptions; data() only turns the refusal into where to set the key.
  const build = keyed ? `    try:
        sdk = ${sdkClass}(opts)
    except Exception as err:
        if "auth_required" != getattr(err, "code", None):
            raise
${secret ? `        if token:
            raise ValueError(
                auth.missing_token_message("${ENV}", "${ENV}_SECRET", "secret")) from err
` : ''}        raise ValueError(auth.missing_token_message("${ENV}")) from err
    return ${name}Data(sdk, base_url, opts)
` : `    return ${name}Data(${sdkClass}(opts), base_url, opts)
`

  File({ name: '__init__.py' }, () => Content(`# ${name} Data — notebook-friendly access to the ${name} API.
#
# GENERATED by @voxgig/sdkgen (py-data target). Edits are overwritten.

from __future__ import annotations

from typing import Any

import pandas as pd

from . import auth
from .entity_frames import EntityFrames
from .frames import records_df
from .options import OPTION, ${paging ? 'feature_path, option_at, ' : ''}with_default

# The sibling SDK is a separate distribution, so this import stays absolute.
from ${sdkModule} import ${sdkClass}


class ${name}Data(EntityFrames):
    """${name} API as pandas DataFrames.

    Wraps — never subclasses — the ${sdkClass} client. The wrapped client is
    available as \`.sdk\` for the cases this package deliberately does not
    cover (writes, non-entity endpoints, per-call control).
    """

    def __init__(self, sdk: ${sdkClass}, base_url: str | None = None, options: dict | None = None):
        self.sdk = sdk
        self.base_url = base_url
        self._options = None if options is None else dict(options)

    # ---- escape hatches ---------------------------------------------------

    def frame(self, result: Any, **kwargs) -> pd.DataFrame:
        """Shape ANY op result into a DataFrame.${null == write ? '' : `

        For endpoints without a generated accessor:

            result = ${write}
            df = ad.frame(result)`}
        """
        return records_df(result, **kwargs)

    def entities(self) -> list:
        """The entity accessors available on this object."""
        return sorted(self._ACCESSORS)

    def _repr_html_(self) -> str:
        accessors = "".join(
            f"<li><code>{a}()</code></li>" for a in sorted(self._ACCESSORS))
        base = self.base_url or "(default)"
        return (
            f"<b>${name}Data</b><br>"
            f"<small>base: <code>{base}</code></small>"
            f"<ul>{accessors}</ul>"
        )

    def __repr__(self) -> str:
        return (f"<${name}Data base={self.base_url or '(default)'} "
                f"accessors={len(self._ACCESSORS)}>")


def data(
${params}    **options,
) -> ${name}Data:
    """Build a ${name}Data client${keyed ? ', finding credentials automatically' : ''}.
${discovery}
    Extra keyword arguments are passed straight through to the SDK client, so
    anything the SDK accepts (feature options, headers, timeouts) works here.${paging ? `
    The SDK's paging feature is switched on, so accessors fetch every page,
    unless \`${featureOption}\` sets it.` : ''}
    """
${resolve}${resolveSecret}${baseCheck}
    opts: dict = dict(options)
${whereFound}    if base_url:
        opts = with_default(opts, OPTION["base"]["path"], base_url)
${paging ? `    feature = option_at(opts, OPTION["feature"]["path"])
    if feature is None or (isinstance(feature, dict) and "paging" not in feature):
        opts = with_default(opts, feature_path("paging", "active"), True)
` : ''}
${build}`))
})


// The generated per-entity surface. One DataFrame accessor per entity with a
// `list` op; one Series accessor per entity with a keyed `load`.
const EntityFrames = cmp(function EntityFrames(props: any) {
  const { frameEnts, seriesEnts, accessor, lower, paging, files, sdkModule } = props

  const accessors = frameEnts.map((e: any) => accessor(e, FRAME_OP))
    .concat(seriesEnts.map((e: any) => accessor(e, SERIES_OP)))

  File({ name: 'entity_frames.py' }, () => {
    Content(`# ${lower} data — generated entity accessors.
#
# GENERATED by @voxgig/sdkgen (py-data target). Edits are overwritten.
#
# One accessor per entity. Column names and dtypes come from the API model,
# so \`ad.<tab>\` and \`ad.thing?\` replace a trip to the reference docs.

from __future__ import annotations

import pandas as pd

from .fetch import drain, MAX_PAGES_DEFAULT
from .frames import build_frame, to_series, FLATTEN_DEFAULT
${0 < files.slotted.length ? `from .files import save_slots, slot_frame

from ${sdkModule}.feature.binary.BinaryFeature import safe_name
` : ''}

class EntityFrames:
    """Mixin carrying the generated accessors. Mixed into <Name>Data."""

    _ACCESSORS = ${pyList(accessors, '    ')}
`)

    for (const ent of frameEnts) {
      Content(frameAccessor(ent, accessor(ent, FRAME_OP), paging))
    }
    for (const ent of seriesEnts) {
      Content(seriesAccessor(ent, accessor(ent, SERIES_OP)))
    }
    if (0 < files.slotted.length) {
      Content(slotsMethod(files.slotted))
      for (const item of files.slotted) {
        Content(saveSlotMethod(item.ent, item.slots))
      }
    }

    // An SDK whose entities expose no list/load ops still needs a valid,
    // importable module — better an honest empty mixin than a syntax error.
    if (0 === accessors.length && 0 === files.slotted.length) {
      Content(`
    # This API exposes no list or load operations, so there are no frame
    # accessors. Use ad.sdk for its write operations and ad.frame(result)
    # to shape anything they return.
    pass
`)
    }
  })
})


// ---------------------------------------------------------------------------
// Accessor emission
// ---------------------------------------------------------------------------

// Field metadata for an entity, as the (name, dtype) pairs the runtime needs
// and the doc table the docstring shows.
function entFields(ent: any): { name: string, dtype: string, req: boolean }[] {
  return each(ent.fields)
    .filter((f: any) => f && null != f.n && false !== f.a)
    .map((f: any) => ({
      name: String(f.n),
      dtype: canonToDtype(f.t),
      req: true === f.r,
    }))
}


function pluralAccessor(ent: any): string {
  const n = pySafe(String(ent.name).toLowerCase())
  // A frame of many rows is plural by nature. Only pluralise when it does not
  // already look plural — 'addresses' must not become 'addresseses'.
  if (/s$/.test(n)) return n
  if (/(x|ch|sh|ss)$/.test(n)) return n + 'es'
  if (/[^aeiou]y$/.test(n)) return n.slice(0, -1) + 'ies'
  return n + 's'
}


function singularAccessor(ent: any): string {
  return pySafe(String(ent.name).toLowerCase())
}


type AccessorName = (ent: any, op: string) => string

// Each accessor's name. Python keeps the later method where a name is given again, as for the
// table and the record of an entity whose name ends in `s`. The later keeps it here too, and
// the earlier says what it is, as `all_series` does.
function accessorNames(frameEnts: any[], seriesEnts: any[], taken: string[]): AccessorName {
  const written = [
    ...frameEnts.map((ent) => ({ ent, op: FRAME_OP, own: pluralAccessor(ent), other: 'all_' })),
    ...seriesEnts.map((ent) => ({ ent, op: SERIES_OP, own: singularAccessor(ent), other: 'one_' })),
  ]
  const used = new Set(taken)
  const names = new Map<string, string>()
  for (const { ent, op, own, other } of written.reverse()) {
    let name = own
    for (let i = 1; used.has(name); i++) {
      name = other + singularAccessor(ent) + (1 === i ? '' : '_' + i)
    }
    used.add(name)
    names.set(op + ' ' + ent.name, name)
  }
  return (ent, op) => names.get(op + ' ' + ent.name)!
}


const PY_KEYWORDS = [
  'False', 'None', 'True', 'and', 'as', 'assert', 'async', 'await', 'break',
  'class', 'continue', 'def', 'del', 'elif', 'else', 'except', 'finally',
  'for', 'from', 'global', 'if', 'import', 'in', 'is', 'lambda', 'nonlocal',
  'not', 'or', 'pass', 'raise', 'return', 'try', 'while', 'with', 'yield',
]

// Names an accessor must not take: the keywords, and those that would shadow
// the surface EntityFrames/<Name>Data already provide.
const PY_RESERVED = new Set([...PY_KEYWORDS, 'sdk', 'frame', 'entities', 'data'])

// The arguments an accessor keeps for itself.
const SERIES_ARGS = ['self', 'flatten', 'dtype', 'parse_dates', 'params']
const FRAME_ARGS = [...SERIES_ARGS, 'limit', 'max_pages', 'quiet']
const SAVE_ARGS = ['self', 'ids', 'directory', 'slot', 'overwrite', 'errors', 'params']

function pySafe(n: string): string {
  const clean = n.replace(/[^A-Za-z0-9_]/g, '_')
  const safe = /^[0-9]/.test(clean) ? '_' + clean : clean
  return PY_RESERVED.has(safe) ? safe + '_' : safe
}


// The argument a Series accessor takes first, and by position. A frame's takes none.
function idArg(ent: any, op: string): string | null {
  return SERIES_OP === op ? entityIdField(ent) : null
}


// The arguments of an accessor's call, for the API's own by name.
function callArgs(ent: any, op: string, pairs: OptionPairs): string[] {
  const idF = idArg(ent, op)
  return [
    ...pairs.filter(([name]) => name === idF).map(([, value]) => String(value)),
    ...namedArgs(null == idF ? FRAME_ARGS : [...SERIES_ARGS, pySafe(idF)], pairs.filter(([name]) => name !== idF)),
  ]
}


// The API's own arguments of a call, by name. One that the method keeps the
// name of, or Python takes no keyword of, goes in `params`.
function namedArgs(kept: string[], pairs: OptionPairs): string[] {
  const byName = (name: string) => /^[A-Za-z_][A-Za-z0-9_]*$/.test(name) &&
    ![...PY_KEYWORDS, ...kept].includes(name)
  const rest = pairs.filter(([name]) => !byName(name))
  return [
    ...pairs.filter(([name]) => byName(name)).map(([name, value]) => name + '=' + value),
    ...(0 === rest.length ? [] :
      ['params={' + rest.map(([name, value]) => JSON.stringify(name) + ': ' + value).join(', ') + '}']),
  ]
}


// What a slot's read requires beside the id, with a value for an example.
function slotNeeds(ent: any, slot: any): OptionPairs {
  const idF = entityIdField(ent)
  return [...slotMatchItems(ent, slot, 'read'), ...slotArgsItems(ent, slot, 'read')]
    .filter((it: any) => idF !== it.name)
    .map((it: any): [string, string] => [it.name, litFor(LANG, it.type)])
}


// What the API requires of an accessor's call beside the id.
function neededArgs(ent: any, op: string): string[] {
  const idF = idArg(ent, op)
  return requiredItems(ent, op).map((it: any) => it.name).filter((name: string) => name !== idF)
}


// An accessor's call as the documents list it: `...` stands for a value the API requires.
function shownCall(accessor: AccessorName, ent: any, op: string): string {
  const idF = idArg(ent, op)
  const pairs: OptionPairs = neededArgs(ent, op).map((name) => [name, '...'])
  return accessor(ent, op) +
    '(' + callArgs(ent, op, null == idF ? pairs : [[idF, pySafe(idF)], ...pairs]).join(', ') + ')'
}


// An example's call, and the record a test-mode client finds by it, under its key.
function calledWith(ent: any, op: string): { call: string[], key: string, record: OptionPairs } {
  const { call, key, record } = mockExample(ent, op, (it) => litFor(LANG, it.type, it.text))
  return { call: callArgs(ent, op, call ?? []), key, record: record ?? [] }
}


// A value of each dtype a plain column has, in Python.
const PLAIN: Record<string, string> = { string: '"example"', Int64: '1', Float64: '1.5', boolean: 'True' }


// What an accessor's docstring says of the API's own arguments.
function argsDoc(ent: any, op: string): string {
  const needed = neededArgs(ent, op)
  return `        Keyword arguments not named above are passed to the API${SERIES_OP === op ? '' : ' as filters'}.
        An API argument with the name of one above, or with a name Python takes
        no keyword of, goes in params: params={"${SERIES_OP === op ? 'dtype' : 'limit'}": ...}.
` + (0 === needed.length ? '' : `
        The API requires ${needed.join(', ')}.
`)
}


// Python literal emitters. `close` is the indent of the CLOSING bracket (the
// indent of the line the literal is an argument on); members sit one level
// deeper. Passing it explicitly keeps generated Python correctly nested
// instead of needing a re-indent pass over the rendered string.
function pyList(items: string[], close = ''): string {
  if (0 === items.length) return '[]'
  const member = close + '    '
  return '[\n' + items.map((i) => `${member}"${i}",`).join('\n') + `\n${close}]`
}


// The keyword argument a caller passes to set a value at an option's path.
function pyKeyword(path: string, value: string): string {
  const keys = path.split('.')
  return keys[0] + '=' + keys.slice(1).reduceRight((shown, key) => '{"' + key + '": ' + shown + '}', value)
}


// Code, or a dict of the pairs nested under a key.
function pyValue(value: any): string {
  return Array.isArray(value) ? LANG.value!.map!(value.map(([key, val]) => [key, pyValue(val)])) : value
}


// A call of data(), each argument on a line of its own where there are several.
function dataCall(args: string[], note = ''): string {
  return 1 < args.length ? `data(${note}\n${args.map((arg) => `    ${arg},\n`).join('')})` : `data(${args.join('')})${note}`
}


function pyDict(pairs: [string, string][], close = ''): string {
  if (0 === pairs.length) return '{}'
  const member = close + '    '
  return '{\n' +
    pairs.map(([k, v]) => `${member}"${k}": "${v}",`).join('\n') +
    `\n${close}}`
}


// The column table an analyst reads via `ad.things?`. Truncated because a
// 200-field entity's docstring is not a reference doc — the README has the
// full table, and `df.dtypes` always tells the truth.
const DOC_FIELD_MAX = 24

function fieldDoc(fields: any[], indent: string): string {
  if (0 === fields.length) {
    return `${indent}No fields are declared for this entity in the API model;\n` +
      `${indent}the frame's columns come from whatever the API returns.`
  }
  const shown = fields.slice(0, DOC_FIELD_MAX)
  const lines = shown.map((f) =>
    `${indent}  ${f.name} (${f.dtype}${f.req ? ', required' : ''})`)
  if (fields.length > shown.length) {
    lines.push(`${indent}  … and ${fields.length - shown.length} more ` +
      `(see README.md, or df.dtypes)`)
  }
  return `${indent}Columns:\n` + lines.join('\n')
}


function frameAccessor(ent: any, acc: string, paging: boolean): string {
  const entMethod = ent.Name
  const fields = entFields(ent)
  const dtypes = pyDict(fields.map((f) => [f.name, f.dtype] as [string, string]), '            ')
  const order = pyList(fields.map((f) => f.name), '            ')

  return `
    def ${acc}(
        self,
        *,
        limit: int | None = None,
        flatten=FLATTEN_DEFAULT,
        dtype: bool = True,
        parse_dates=None,
        max_pages: int = MAX_PAGES_DEFAULT,
        quiet: bool = False,
        params: dict | None = None,
        **match,
    ) -> pd.DataFrame:
        """All ${ent.name} records as a DataFrame.

${fieldDoc(fields, '        ')}

        ${paging ? 'Every page is fetched by default.' : 'One page is fetched: the SDK has no paging feature.'} Pass limit= for a slice.
${argsDoc(ent, FRAME_OP)}        """
        ent = self.sdk.${pyAccessor(entMethod)}()
        asked = {**(params or {}), **match}
        rows = drain(
            lambda ctrl: ent.list(asked or None, ctrl or None),
            self.sdk,
            limit=limit,
            max_pages=max_pages,
            quiet=quiet,
        )
        return build_frame(
            rows,
            dtypes=${dtypes},
            order=${order},
            flatten=flatten,
            dtype=dtype,
            parse_dates=parse_dates,
        )
`
}


function seriesAccessor(ent: any, acc: string): string {
  const entMethod = ent.Name
  const idField = entityIdField(ent) || 'id'
  const fields = entFields(ent)
  const dtypes = pyDict(fields.map((f) => [f.name, f.dtype] as [string, string]), '            ')

  return `
    def ${acc}(
        self,
        ${pySafe(idField)},
        *,
        flatten=FLATTEN_DEFAULT,
        dtype: bool = True,
        parse_dates=None,
        params: dict | None = None,
        **match,
    ) -> pd.Series:
        """One ${ent.name} record, by ${idField}, as a Series.

${fieldDoc(fields, '        ')}

${argsDoc(ent, SERIES_OP)}        """
        rec = self.sdk.${pyAccessor(entMethod)}().load({**(params or {}), **match, "${idField}": ${pySafe(idField)}})
        return to_series(
            rec,
            dtypes=${dtypes},
            flatten=flatten,
            dtype=dtype,
            parse_dates=parse_dates,
        )
`
}


// The slots this package can save, as a frame: entity, slot, media type and
// the method that saves it.
function slotsMethod(slotted: any[]): string {
  const rows = slotted.flatMap((item: any) => item.slots.map((slot: any) => {
    const media = slotMedia(item.ent, slot).read
    return `            {"entity": ${JSON.stringify(item.ent.name)}, "slot": ${JSON.stringify(slot.name)}, ` +
      `"type": ${null == media ? 'None' : JSON.stringify(media)}, "method": "${saveMethod(item.ent)}"},`
  }))
  return `
    def slots(self) -> pd.DataFrame:
        """The file slots each entity has, described: never their bytes.
        A slot of "" is the entity's own."""
        return slot_frame([
${rows.join('\n')}
        ])
`
}


function saveSlotMethod(ent: any, slots: any[]): string {
  const idField = entityIdField(ent)
  const names = slots.map((slot: any) => slot.name)
  const own = names.every((name: string) => '' === name)
  const shown = names.map((name: string) => '' === name ? 'its own ("")' : `"${name}"`).join(', ')
  const needs = slots.map((slot: any) => [slot.name, slotNeeds(ent, slot).map(([name]) => name)])
    .filter(([, needed]) => 0 < needed.length)
    .map(([name, needed]) => `        The API requires ${needed.join(', ')}` +
      (slots.length < 2 ? '' : ` for slot "${name}"`) + '.\n').join('')
  const args = slots.map((slot: any) => [slot.name, linkArgs(ent, slot)]).filter(([, taken]) => 0 < taken.length)
    .map(([name, taken]) => `${JSON.stringify(name)}: ${JSON.stringify(taken)}`).join(', ')
  return `
    def ${saveMethod(ent)}(
        self,
        ids,
        directory: str,
        *,
        slot: str | None = None,
        overwrite: bool = False,
        errors: str = "record",
        params: dict | None = None,
        **match,
    ) -> pd.DataFrame:
        """Save one slot of each ${ent.name} named into \`directory\`, one file per ${idField}.

        Slots: ${shown}; \`slot=\` may be left out when there is one.
        \`ids\` is an iterable of ${idField} values, a Series of them, or a
        DataFrame with a "${idField}" column. Each file takes the name the
        server gives, made safe, else the ${idField}. A name the server gives
        never replaces a file; \`overwrite=True\` replaces only a file named by
        the ${idField}. Returns one row per ${idField}: its path, size, type,
        etag and verified digest, or with \`errors="record"\` the SDK's error
        code; \`errors="raise"\` raises the first failure instead.

        Keyword arguments not named above are passed to the API. An API argument
        with the name of one above, or with a name Python takes no keyword of,
        goes in params: params={"slot": ...}.
${'' === needs ? '' : '\n' + needs}        """
        def handle(client, value, slot, asked):
            ent = client.${pyAccessor(ent.Name)}({"${idField}": value})
            ent.match_set({**asked, "${idField}": value})
            return ent.binary(${own ? '' : 'slot'})

        return save_slots(self, "${ent.name}", handle, safe_name, "${idField}", ${JSON.stringify(names)},
                          ids, directory, slot, overwrite, errors, {**(params or {}), **match}, {${args}})
`
}


// ---------------------------------------------------------------------------
// Generated tests for the generated accessors
// ---------------------------------------------------------------------------

const EntityFramesTest = cmp(function EntityFramesTest(props: any) {
  const dataClass = props.sdkClass.replace(/SDK$/, '') + 'Data'
  const { frameEnts, seriesEnts, first, accessor, sdkClass, sdkModule, dataModule, keyed, secret, needsBase, paging } = props

  // What data() needs to build a client without looking anywhere.
  const given = [...(keyed ? ['token="k"'] : []), ...(secret ? ['secret="s"'] : []),
    ...(needsBase ? ['base_url="https://example.test"'] : []), '**options'].join(', ')
  const ENV = fact(props.ctx$.model.main[KIT], 'env').prefix
  const keys = [...(keyed ? [ENV + '_APIKEY'] : []), ...(secret ? [ENV + '_SECRET'] : [])]

  const accessors = frameEnts.map((e: any) => accessor(e, FRAME_OP))
  const singles = seriesEnts.map((e: any) => accessor(e, SERIES_OP))

  // The table the documents show holds each of its plain columns, since they group by one.
  const plain = (first ? entFields(first) : []).filter((f) => null != PLAIN[f.dtype])
  const called = (ent: any, op: string, columns: OptionPairs = []): string => {
    const { call, key, record } = calledWith(ent, op)
    const held = [...columns.filter(([name]) => !record.some(([own]) => own === name)), ...record]
    return `("${accessor(ent, op)}", lambda ask: ask(${call.join(', ')}),
     {"${ent.name}": {${JSON.stringify(key)}: {` +
      held.map(([name, value]) => JSON.stringify(name) + ': ' + value).join(', ') + '}}})'
  }
  const calls = [...frameEnts.map((e: any) => called(e, FRAME_OP)),
    ...seriesEnts.map((e: any) => called(e, SERIES_OP))].map((call) => '    ' + call + ',\n').join('')

  File({ name: 'test/test_entity_frames.py' }, () => Content(
    `# Generated accessor tests.
#
# Runs against the SDK's own test mode (the \`test\` feature's mock transport),
# so no network and no credentials are needed — the same harness the sibling
# py SDK's entity tests use.

from __future__ import annotations

import functools
import json
import re
from pathlib import Path

import pandas as pd
import pytest

from ${sdkModule} import ${sdkClass}
from ${dataModule} import ${dataClass}
from ${dataModule}.entity_frames import EntityFrames
from ${dataModule}.options import feature_path, option_at, with_option

FRAME_ACCESSORS = ${pyList(accessors)}
SERIES_ACCESSORS = ${pyList(singles)}

# Each accessor, its call with the arguments the API requires, and the record
# that call finds.
CALLS = [
${calls}]

# The table the documents show, and its declared columns.
FIRST = ${first ? called(first, FRAME_OP, plain.map((f) => [f.name, PLAIN[f.dtype]])) : 'None'}
DTYPES = ${pyDict(plain.map((f): [string, string] => [f.name, f.dtype]))}

ROOT = Path(__file__).resolve().parent.parent


def client(seed):
    return ${dataClass}(${sdkClass}.test({"entity": seed}, None))


class TestAccessorSurface:

    def test_every_frame_accessor_exists(self):
        for a in FRAME_ACCESSORS:
            assert hasattr(EntityFrames, a), f"missing accessor: {a}"

    def test_every_series_accessor_exists(self):
        for a in SERIES_ACCESSORS:
            assert hasattr(EntityFrames, a), f"missing accessor: {a}"

    def test_accessor_registry_matches_the_methods(self):
        assert sorted(EntityFrames._ACCESSORS) == sorted(
            FRAME_ACCESSORS + SERIES_ACCESSORS)

    def test_no_accessor_replaces_another(self):
        assert len(EntityFrames._ACCESSORS) == len(set(EntityFrames._ACCESSORS))

    def test_accessors_are_documented(self):
        # The docstring IS the reference doc for a notebook user.
        for a in FRAME_ACCESSORS + SERIES_ACCESSORS:
            doc = getattr(EntityFrames, a).__doc__
            assert doc and len(doc.strip()) > 0, f"undocumented accessor: {a}"

    def test_no_accessor_shadows_the_client_surface(self):
        for a in EntityFrames._ACCESSORS:
            assert a not in ("sdk", "frame", "entities"), \\
                f"accessor {a} would shadow the client surface"


@pytest.mark.parametrize("accessor,call,seed", CALLS, ids=[call[0] for call in CALLS])
def test_an_accessor_finds_a_record_by_what_the_api_requires(accessor, call, seed):
    got = call(getattr(client(seed), accessor))
    assert 1 == len(got if isinstance(got, pd.DataFrame) else pd.DataFrame([got]))


@pytest.mark.skipif(FIRST is None, reason="this API exposes no list operation")
class TestFirstFrame:

    def test_declared_columns_have_their_model_dtypes_with_a_row_or_without(self):
        accessor, call, seed = FIRST
        for limit in (0, 1):
            df = call(functools.partial(getattr(client(seed), accessor), limit=limit))
            assert DTYPES == {name: str(df[name].dtype) for name in DTYPES}

    def test_limit_is_respected(self):
        accessor, call, seed = FIRST
        for limit, rows in ((0, 0), (1, 1), (2, 1)):
            df = call(functools.partial(getattr(client(seed), accessor), limit=limit))
            assert rows == len(df)


def documents():
    readme = (ROOT / "README.md").read_text(encoding="utf-8")
    notebook = json.loads((ROOT / "notebooks" / "quickstart.ipynb").read_text(encoding="utf-8"))
    return {
        "README.md": re.search(r"^\`\`\`python\\n(.*?)^\`\`\`", readme, re.S | re.M).group(1),
        "quickstart.ipynb": "\\n".join(
            "".join(cell["source"]) for cell in notebook["cells"] if "code" == cell["cell_type"]),
    }


# Without the installs, which only a notebook can run.
@pytest.mark.parametrize("name", ["README.md", "quickstart.ipynb"])
def test_a_document_runs_as_printed(monkeypatch, name):
    import ${dataModule}
    seed = {} if FIRST is None else FIRST[2]
    for key in ${JSON.stringify(keys)}:
        monkeypatch.setenv(key, "k")
    monkeypatch.setattr(${dataModule}, "${sdkClass}", lambda opts: ${sdkClass}.test({"entity": seed}, opts))
    shown = {}
    exec(re.sub(r"^!(?:.*\\\\\\n)*.*$", "", documents()[name], flags=re.M), shown)
    assert "ad" in shown
    assert FIRST is None or 1 == len(shown["df"])


# data() switches the SDK's paging feature on when the SDK has one, so that an
# accessor drains every page, and leaves one the caller sets alone.
PAGING = ${paging ? 'True' : 'False'}
ACTIVE = feature_path("paging", "active")


class TestPagingOption:

    def _options(self, monkeypatch, **options):
        import ${dataModule}
        seen = []
        monkeypatch.setattr(${dataModule}, "${sdkClass}", lambda opts: seen.append(opts) or object())
        ${dataModule}.data(${given})
        return seen[0]

    def test_paging_is_on_exactly_when_the_sdk_has_it(self, monkeypatch):
        assert option_at(self._options(monkeypatch), ACTIVE) is (True if PAGING else None)

    def test_a_paging_option_given_is_kept(self, monkeypatch):
        opts = self._options(monkeypatch, **with_option({}, ACTIVE, False))
        assert option_at(opts, ACTIVE) is False
`))
})


// ---------------------------------------------------------------------------
// README, agent guide, quickstart notebook
// ---------------------------------------------------------------------------

// Drives the first slot this package saves against a local server whose
// file name tries to leave the directory. The server hands out no link, so a
// package whose every slot needs one is tested without a transfer.
const FilesTest = cmp(function FilesTest(props: any) {
  const { files, dataModule, keyed, secret, asked } = props
  const direct = files.slotted.find((one: any) => one.slots.some((slot: any) => null != slot.read))
  const item = direct ?? files.slotted[0]
  const ent = item.ent
  const idField = entityIdField(ent)
  const driven = item.slots.find((one: any) => null != one.read) ?? item.slots[0]
  const slot = driven.name
  const method = saveMethod(ent)
  const media = slotMedia(ent, driven).read ?? 'application/octet-stream'
  const more = namedArgs(SAVE_ARGS, slotNeeds(ent, driven)).map((arg) => ', ' + arg).join('')
  const given = [...(keyed ? ['token="k"'] : []), ...(secret ? ['secret="s"'] : []), 'base_url=base',
    ...asked].join(', ')
  const moved = (text: string) => null == direct ? '' : text

  File({ name: 'test/test_files.py' }, () => Content(`# Generated file-saving tests, against a local server: a slot is saved
# whole, under a safe name, never over a file, and never into a cell.

from __future__ import annotations

${moved('import os\n')}import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

${moved('import pandas as pd\n')}import pytest

from ${dataModule} import data

SLOT = ${JSON.stringify(slot)}
MEDIA = ${JSON.stringify(media)}


class FileApi(BaseHTTPRequestHandler):
    seen: list = []

    def do_GET(self):
        FileApi.seen.append(self.path)
        body = ("FILE " + self.path).encode("utf-8")
        self.send_response(200)
        self.send_header("content-type", MEDIA)
        self.send_header("content-length", str(len(body)))
        self.send_header("content-disposition", 'attachment; filename="../../escape.bin"')
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


@pytest.fixture
def base():
    server = ThreadingHTTPServer(("127.0.0.1", 0), FileApi)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    FileApi.seen = []
    yield "http://127.0.0.1:%d" % server.server_address[1]
    server.shutdown()
    server.server_close()


${moved(`def test_a_slot_is_saved_under_a_safe_name_and_described(base, tmp_path):
    ad = data(${given})
    into = tmp_path / "into"
    into.mkdir()
    df = ad.${method}(["r01"], str(into), slot=SLOT${more})
    assert df["error"].isna().all(), df.to_dict("records")
    path = df.loc[0, "path"]
    assert path == os.path.join(str(into), "escape.bin")
    content = open(path, "rb").read()
    assert content.startswith(b"FILE /")
    assert int(df.loc[0, "size"]) == len(content)
    assert not (tmp_path / "escape.bin").exists()
    assert all(not isinstance(v, (bytes, bytearray)) for v in df.to_numpy().ravel())


def test_a_name_the_server_gives_never_replaces_a_file(base, tmp_path):
    ad = data(${given})
    (tmp_path / "escape.bin").write_bytes(b"MINE")
    df = ad.${method}(["r01"], str(tmp_path), slot=SLOT, overwrite=True${more})
    assert df.loc[0, "error"] == "binary_exists"
    assert (tmp_path / "escape.bin").read_bytes() == b"MINE"


`)}def test_a_slot_it_does_not_have_is_refused_before_any_request(base, tmp_path):
    ad = data(${given})
    with pytest.raises(ValueError, match="no slot"):
        ad.${method}(["r01"], str(tmp_path), slot="no-such-slot")
    assert FileApi.seen == []


${moved(`def test_errors_raise_raises_the_first_failure(base, tmp_path):
    ad = data(${given})
    (tmp_path / "escape.bin").write_bytes(b"MINE")
    with pytest.raises(Exception) as caught:
        ad.${method}(["r01"], str(tmp_path), slot=SLOT, errors="raise"${more})
    assert "binary_exists" == getattr(caught.value, "code", None)


def test_ids_come_from_a_frame_column(base, tmp_path):
    ad = data(${given})
    frame = pd.DataFrame({"${idField}": ["r01"]})
    df = ad.${method}(frame, str(tmp_path), slot=SLOT${more})
    assert list(df["id"]) == ["r01"]


`)}def test_the_slots_are_described(base):
    ad = data(${given})
    slots = ad.slots()
    assert list(slots.columns) == ["entity", "slot", "type", "method"]
    assert ${JSON.stringify(method)} in list(slots["method"])
`))
})


const Readme = cmp(function Readme(props: any) {
  const { target, model, name, ENV, dataModule, frameEnts, seriesEnts, first, accessor, needsBase, keyed, secret, refused, sdk,
    write, paging, files, quick, authOff, featureOption, stationed, asked } = props
  const ctx$ = props.ctx$

  const distName = packageName(model, target.name)
  const sdkDist = packageName(model, sdk.name)
  const pending = 'active' !== registryState(model, target.name)
  const { releasesUrl } = repoInfo(model)
  const [sdkPip, ownPip] = gitInstall(model, target, sdk)

  const install = pending
    ? `# Not yet on PyPI — install both packages from this repo:
!pip install ${sdkPip} \\
             ${ownPip}`
    : `!pip install ${distName}`

  const firstAcc = first ? accessor(first, FRAME_OP) : null
  const firstArgs = first ? calledWith(first, FRAME_OP).call.join(', ') : ''
  const groupCol = first ? exampleGroupField(entFields(first)) : null
  const said = quickSaid(quick, firstAcc)

  const live = dataCall([...(needsBase ? [`base_url="https://your-instance.example.com"`] : []), ...asked])

  const accessorTable = frameEnts.map((e: any) => {
    const fs = entFields(e)
    return `| \`${shownCall(accessor, e, FRAME_OP)}\` | \`${e.name}\` | DataFrame | ${fs.length} |`
  }).concat(seriesEnts.map((e: any) => {
    const fs = entFields(e)
    return `| \`${shownCall(accessor, e, SERIES_OP)}\` | \`${e.name}\` | Series | ${fs.length} |`
  })).join('\n')
  const asks = [...frameEnts.map((e: any) => neededArgs(e, FRAME_OP)),
    ...seriesEnts.map((e: any) => neededArgs(e, SERIES_OP))].some((names) => 0 < names.length)

  // Where data() finds what the SDK needs: the arguments, then Colab secrets,
  // then the environment.
  const keys = [...(keyed ? [ENV + '_APIKEY'] : []), ...(secret ? [ENV + '_SECRET'] : [])]
  const named = (names: string[]) => names.map((key) => '\`' + key + '\`')
    .reduce((list: string, key: string, i: number, all: string[]) =>
      0 === i ? key : list + (i === all.length - 1 ? ' and ' : ', ') + key, '')
  const args = [...(keyed ? ['token='] : []), ...(secret ? ['secret='] : []), 'base_url=']
  const credentials = 0 === keys.length ? '' : `## Credentials

\`data()\` looks in three places, in order, and stops at the first hit:

1. the ${args.map((arg) => '\`' + arg + '\`').join(' / ')} arguments
2. **Colab secrets** — ${named([...keys, ...(needsBase ? [ENV + '_BASE'] : [])])}
3. **environment variables** — the same names

${0 < refused.length ? `This project requires the credential, so where \`data()\` finds none it raises
an error that says where to set it, unless ${null == authOff ? '' : '\`' + authOff + '\`, '}test mode or an active
${stationed ? '\`secrets\` or \`station\`' : '\`secrets\`'} feature lets the SDK build the client without one.` : `Where \`data()\` finds no credential it still builds the client, which then
sends none: set one for the calls that need it.`}${'' === said ? '' : `
${said}`} In Colab, open the key panel in
the left sidebar, add ${named(keys)}, and switch on notebook access for
${1 < keys.length ? 'them' : 'it'}. ${quick.key ? `Elsewhere:

\`\`\`python
import os
${keys.map((key) => `os.environ["${key}"] = "your-api-${key === ENV + '_SECRET' ? 'secret' : 'key'}"`).join('\n')}
\`\`\`
` : `Elsewhere, set the environment variable${1 < keys.length ? 's' : ''} of the same
name${1 < keys.length ? 's' : ''}.
`}`
  const tenant = !needsBase ? '' : `${0 === keys.length ? `## Base URL

\`data()\` takes the base URL from its \`base_url=\` argument, then the Colab
secret \`${ENV}_BASE\`, then the environment variable of that name.
` : ''}
**${name} is multi-tenant** — there is no single API host, so the base URL for
your instance is required:

\`\`\`python
ad = ${live}
\`\`\`
`
  const found = 0 < keys.length ? ' Credentials are found automatically (see below).' :
    needsBase ? ' The base URL is found automatically (see below).' : ''

  const columnSections = frameEnts.concat(
    seriesEnts.filter((s: any) => !frameEnts.includes(s))
  ).map((e: any) => {
    const fs = entFields(e)
    if (0 === fs.length) {
      return `### ${e.name}\n\nNo fields are declared for this entity in the API model.\n`
    }
    return `### ${e.name}\n\n| Column | dtype | Required |\n|---|---|---|\n` +
      fs.map((f) => `| \`${f.name}\` | \`${f.dtype}\` | ${f.req ? 'yes' : ''} |`).join('\n') +
      '\n'
  }).join('\n')

  File({ name: 'README.md' }, () => Content(`# ${name} Data

${apiName(model)} as **pandas DataFrames**, for data analysts working in
notebooks. Built on ${pySdk(sdk, true)}.

${ctx$.stdrep ? '' : ''}\`\`\`python
${install}

from ${dataModule} import data

ad = ${live}${firstAcc ? `
df = ad.${firstAcc}(${firstArgs})          # ${paging ? 'every page' : 'one page'}, flattened, typed -> DataFrame${null == groupCol ? '' : `
df.groupby("${groupCol}").size()`}` : ''}
\`\`\`

${paging ? 'No client to construct, no pagination loop to write, no \`json_normalize\`\nboilerplate.' :
    'No client to construct and no \`json_normalize\` boilerplate.'}${found}

## Install

${pending
      ? `This package is not on PyPI yet. Install it and the SDK it wraps straight
from the repo — in a notebook, prefix with \`!\`:

\`\`\`sh
pip install ${sdkPip} \\
            ${ownPip}
\`\`\`

Released versions are tagged at ${releasesUrl}.`
      : `\`\`\`sh
pip install ${distName}
\`\`\`

It depends on \`${sdkDist}\` and \`pandas\`, both installed automatically.`}

${credentials}${tenant}${'' === credentials + tenant ? '' : '\n'}## Accessors

| Call | Entity | Returns | Columns |
|---|---|---|---|
${accessorTable || '| _(none — this API exposes no list or load operations)_ | | | |'}
${asks ? `
An argument shown as \`...\` is one the API requires.
` : ''}
Every frame accessor takes the same keyword arguments:

| Argument | Default | Meaning |
|---|---|---|
| \`limit\` | \`None\` (all rows) | Stop after this many rows |
| \`flatten\` | \`1\` | Nesting depth to expand into dotted columns; \`"none"\` or \`"full"\` |
| \`dtype\` | \`True\` | Apply the model's dtypes; \`False\` leaves pandas to infer |
| \`parse_dates\` | \`None\` | Column names to parse as UTC datetimes |
| \`max_pages\` | \`1000\` | Safety backstop for a server that always reports more |
| \`quiet\` | \`False\` | Suppress the progress line |
| \`**match\` | — | Anything else is passed to the API as a filter |
| \`params\` | \`None\` | API filters by name, for one that no keyword can pass: \`params={"limit": 50}\` is the API's own \`limit\`, where it has one, and \`params={"page[size]": 50}\` a name that is not Python's |

A Series accessor takes \`flatten\`, \`dtype\`, \`parse_dates\`, \`**match\` and \`params\`.

## Columns

${columnSections || '_No entities with declared fields._'}

${filesSection(files)}## How it works

${paging ? `- **Every page, eagerly.** Analysts want the whole table, not an iterator. The
  SDK's paging feature already normalises \`Link: rel="next"\`, \`X-Next-Page\`
  and body-level \`cursor\`/\`hasMore\` signals; \`data()\` switches it on unless
  its \`${featureOption}\` option sets it, and this package drives them to exhaustion.
  \`limit=\` stops early; \`max_pages\` is a backstop against a server that
  never stops offering more. Where the server holds more rows and its answer
  gives nothing that can ask for them, the accessor warns.` : `- **One page.** Each accessor fetches one page: the SDK has no paging feature.
  \`limit=\` takes a slice of it.`}
- **Nullable dtypes.** Columns use pandas' nullable types (\`Int64\`, not
  \`int64\`). Optional fields are omitted freely by APIs, and NumPy's \`int64\`
  cannot hold a null — it would silently upcast to \`float64\` partway through a
  fetch, making a column's type depend on which rows came back.
- **One level of flattening.** \`{"a": {"b": 1}}\` becomes column \`a.b\`. Full
  recursive flattening turns a deep payload into an unusable 400-column frame,
  so deeper structures stay boxed in object columns.
- **Dates are never guessed.** The API model carries no date formats, so a
  date-looking string stays a string until you ask: \`parse_dates=["created"]\`.
- **Your data wins.** If a column will not convert to its declared dtype it is
  left as-is rather than raising. A usable frame with one object column beats
  an exception.

## What this package does not do

${null == write ? `- **Writes.** The API has no create, update or remove operations.
- **Endpoints without a list or load op.** Use \`ad.sdk\` and shape the result
  with \`ad.frame(result)\`.
` : `- **Writes.** Create, update and delete are not exposed. Use \`ad.sdk\` for
  those — a generated bulk-write path against a live API is a liability, not a
  convenience.
- **Endpoints without a list or load op.** Use \`ad.sdk\` and shape the result
  with \`ad.frame(result)\`.

\`\`\`python
${[[`result = ${write}`, 'full SDK, unchanged'], ['df = ad.frame(result)', 'shape anything']]
    .map(([line, note], _i, all) => line.padEnd(Math.max(...all.map(([l]) => l.length)) + 3) + '# ' + note).join('\n')}
\`\`\`
`}
## Generated code

This package is generated from the API model by
[@voxgig/sdkgen](https://github.com/voxgig/sdkgen). Edits to these files are
overwritten on the next regeneration — change the model, not the output.

MIT licensed. Unofficial: not
affiliated with or endorsed by the upstream API provider.
`))
})


// Bytes are never a cell: a slot is saved to a directory, and the frame that
// comes back describes each file.
function filesSection(files: any): string {
  if (files.needsFs) {
    return `## Files

The API model has file slots, but the SDK's binary feature has its \`fs\`
plugin off, so this package saves none. Turn it on with
\`main: kit: feature: binary: plugin: fs: active: true\` and regenerate.

`
  }
  if (0 === files.slotted.length) {
    return ''
  }
  const first = files.slotted[0]
  const idField = entityIdField(first.ent)
  const slot = [...(first.slots.length < 2 ? [] : ['slot=' + JSON.stringify(first.slots[0].name)]),
    ...namedArgs(SAVE_ARGS, slotNeeds(first.ent, first.slots[0]))].map((arg) => ', ' + arg).join('')
  const rows = files.slotted.flatMap((item: any) => item.slots.map((one: any) =>
    `| \`${saveMethod(item.ent)}\` | \`${item.ent.name}\` | ${'' === one.name ? 'its own' : '`' + one.name + '`'} |`))
  return `## Files

A file never becomes a cell. Each method saves one slot of many records into
a directory that must exist, one file per record, and returns a frame that
describes them: \`id\`, \`slot\`, \`path\`, \`size\`, \`type\`, \`etag\`,
\`digest\` and \`error\`.

\`\`\`python
saved = ad.${saveMethod(first.ent)}([${idLiteral(first.ent, 'load', idField)}], "downloads"${slot})
ad.slots()      # every slot this package can save
\`\`\`

| Method | Entity | Slot |
|---|---|---|
${rows.join('\n')}

- **Safe names.** A file takes the name the server gives, made safe, else the
  record's \`${idField}\`; it always lands inside the directory.
- **No replacing.** A name the server gives never replaces a file, and
  \`overwrite=True\` replaces only a file named by the \`${idField}\`.
- **Whole or nothing.** A transfer that fails leaves no partial file, and a
  digest the server offers is verified.
- **Failures are rows.** With \`errors="record"\` (the default) a failed
  record keeps its SDK error code in \`error\`; \`errors="raise"\` raises
  the first failure.
- **Other arguments.** Give what else the file's endpoint takes as keywords, or
  in \`params\` where the method keeps the name for itself or Python takes no
  keyword of it: \`params={"slot": 2}\`.${files.slotted.every((item: any) => item.slots.every((one: any) =>
    null != one.read)) ? '' : `
- **Links.** Where the API hands out a link to a file, the method asks for one
  itself, with what that operation takes among the other arguments.`}
- **No uploads.** Send a file with the SDK: \`ad.sdk\`.

`
}


const AgentGuide = cmp(function AgentGuide(props: any) {
  const { name, ENV, dataModule, frameEnts, seriesEnts, accessor, needsBase, keyed, secret, refused, sdk, write, paging,
    authOff, stationed, asked } = props

  const credentials = keyed ? `Credentials resolve from, in order: the \`token=\` argument, the Colab secret
\`${ENV}_APIKEY\`, then the environment variable \`${ENV}_APIKEY\`.${secret ? `
The secret resolves the same way, from \`secret=\` and \`${ENV}_SECRET\`.` : ''}
${0 < refused.length ? 'This project requires the credential: without it, `data()` raises, as the SDK\n' +
    'refuses, unless ' + (null == authOff ? '' : '`' + authOff + '`, ') +
    'test mode or an active ' + (stationed ? '`secrets` or `station`' : '`secrets`') +
    ' feature exempts the client.' :
    'Without a credential, `data()` still builds the client, and it sends none.'}` : ''
  const tenant = needsBase ? `This API is multi-tenant: \`base_url\` (or \`${ENV}_BASE\`) is REQUIRED.` : ''

  const accessorLines = frameEnts.map((e: any) => {
    const fs = entFields(e)
    const cols = fs.slice(0, 12).map((f) => `${f.name}:${f.dtype}`).join(', ')
    return `- \`ad.${shownCall(accessor, e, FRAME_OP)}\` -> DataFrame of \`${e.name}\`` +
      (cols ? `. Columns: ${cols}${fs.length > 12 ? ', …' : ''}` : '')
  }).concat(seriesEnts.map((e: any) =>
    `- \`ad.${shownCall(accessor, e, SERIES_OP)}\` -> Series for one \`${e.name}\``)).join('\n')

  const guide = `# ${name} Data — agent guide

Notebook-oriented pandas access to the ${name} API. If you are writing an
analysis cell, use THIS package; if you are writing an application, use
${pySdk(sdk, false)} instead.

## Getting a client

\`\`\`python
from ${dataModule} import data
ad = ${dataCall([...(needsBase ? ['base_url="https://<instance>.example.com"'] : []), ...asked])}
\`\`\`

${[credentials, tenant].filter((text) => '' !== text).join('\n')}${'' === credentials + tenant ?
    'Do not construct the SDK client directly — \`data()\` already does.' : `
Do not construct the SDK client directly and do not read env vars yourself —
\`data()\` already does both.`}

## Accessors

${accessorLines || '_This API exposes no list or load operations._'}

## Semantics you must not get wrong

${paging ? `- Accessors fetch **every page** by default. For a preview, pass \`limit=N\` —
  do not write a pagination loop, and do not call the accessor repeatedly.` :
    `- Accessors fetch **one page**: the SDK has no paging feature. For a preview,
  pass \`limit=N\`.`}
- Filters go in as **keyword arguments**: \`ad.things(status="open")\`. There is
  no \`match=\` parameter. An API filter that no keyword can pass goes in
  \`params\`: \`params={"limit": 50}\` is the API's own \`limit\`, where it has one.
- An argument shown above as \`...\` is one the API requires.
- Columns use **nullable pandas dtypes** (\`Int64\`, \`boolean\`, \`string\`).
  Comparisons against \`None\` should use \`.isna()\`, not \`== None\`.
- Nested objects are flattened **one level** into dotted columns (\`a.b\`).
  Deeper values remain Python objects inside the column.
- Date columns are **strings** unless you pass \`parse_dates=["col"]\`.
- The frame returned for an empty result still has the right columns and
  dtypes, so \`.empty\` and column access are always safe.

## When there is no accessor

${null == write ? `Non-entity endpoints are deliberately absent, and the API has no writes. Use
the wrapped client, \`ad.sdk\`, and shape what it returns with \`ad.frame(result)\`.
` : `Writes and non-entity endpoints are deliberately absent. Use the wrapped
client and shape the result:

\`\`\`python
result = ${write}
df = ad.frame(result)
\`\`\`
`}
## Generated

Generated by @voxgig/sdkgen from the API model. Do not edit files here — they
are overwritten. Change the model and regenerate.
`

  File({ name: 'AGENTS.md' }, () => Content(guide))
  File({ name: 'CLAUDE.md' }, () => Content(
    `# ${name} Data\n\nSee [AGENTS.md](./AGENTS.md) — it is the full guide for this package.\n`))
})


// A runnable Colab notebook. .ipynb is just JSON; keeping outputs empty means
// the file is diffable and CI can execute it as a smoke test.
const Quickstart = cmp(function Quickstart(props: any) {
  const { target, model, name, ENV, dataModule, first, accessor, needsBase, keyed, secret, refused, sdk, write,
    paging, quick, asked } = props

  const pending = 'active' !== registryState(model, target.name)
  const distName = packageName(model, target.name)
  const [sdkPip, ownPip] = gitInstall(model, target, sdk)

  const installCode = pending
    ? [`!pip install -q ${sdkPip} \\`,
    `                ${ownPip}`]
    : [`!pip install -q ${distName}`]

  const firstAcc = first ? accessor(first, FRAME_OP) : null
  const firstArgs = first ? calledWith(first, FRAME_OP).call : []
  const fields = first ? entFields(first) : []
  const groupCol = exampleGroupField(fields)
  const said = quickSaid(quick, firstAcc)

  const cells: any[] = []
  let step = 0

  cells.push(md([
    `# ${name} Data — quickstart`,
    ``,
    `${apiName(model)} as pandas DataFrames.`,
    ``,
    `Generated by [@voxgig/sdkgen](https://github.com/voxgig/sdkgen). MIT.`,
  ]))

  cells.push(md([`## ${++step}. Install`]))
  cells.push(code(installCode))

  if (keyed) {
    const keys = [ENV + '_APIKEY', ...(secret ? [ENV + '_SECRET'] : [])]
    cells.push(md([
      `## ${++step}. Credentials`,
      '',
      ...(0 < refused.length ? [
        'This project requires the credential: without it, `data()` raises.',
      ] : [
        'Without a credential, `data()` still builds the client, and it sends none;',
        'the API decides which calls need one.',
      ]),
      ...('' === said ? [] : ['', said]),
      '',
      ...(secret ? [
        `In Colab, add secrets named \`${keys[0]}\` and \`${keys[1]}\` in the key panel`,
        '(left sidebar) and enable notebook access for them. Outside Colab, set the',
        'same names as environment variables' + (quick.key ? ' — the cell below covers both.' : '.'),
      ] : [
        `In Colab, add a secret named \`${keys[0]}\` in the key panel (left`,
        'sidebar) and enable notebook access for it. Outside Colab, set the same',
        'name as an environment variable' + (quick.key ? ' — the cell below covers both.' : '.'),
      ]),
    ]))
    // A placeholder only where the table's call needs the key: elsewhere the
    // client would send a key the API never issued.
    if (quick.key) {
      cells.push(code([
        `import os`,
        ``,
        `# Colab: prefer the secrets panel. This is the non-Colab fallback.`,
        ...keys.flatMap((key) => [
          `if not os.environ.get("${key}"):`,
          `    os.environ["${key}"] = "your-api-${key === keys[1] ? 'secret' : 'key'}"  # <- replace`,
        ]),
      ]))
    }
  }

  const live = needsBase ? dataCall(['base_url="https://your-instance.example.com"', ...asked], '  # <- replace') :
    dataCall(asked)
  cells.push(md([`## ${++step}. Connect`]))
  cells.push(code([
    `from ${dataModule} import data`,
    ``,
    ...`ad = ${live}`.split('\n'),
    `ad`,
  ]))

  if (firstAcc) {
    cells.push(md([
      `## ${++step}. Load a table`,
      '',
      (paging ? 'Every page is fetched.' : 'One page is fetched: the SDK has no paging feature.') +
        ' `limit=` takes a slice while you explore.',
    ]))
    cells.push(code([
      `df = ad.${firstAcc}(${[...firstArgs, 'limit=100'].join(', ')})` +
        (0 === firstArgs.length ? '' : '  # <- replace the example values'),
      `df.head()`,
    ]))

    cells.push(md([`## ${++step}. Inspect the schema`]))
    cells.push(code([`df.dtypes`]))

    if (null != groupCol) {
      cells.push(md([`## ${++step}. Analyse`]))
      cells.push(code([
        `df.groupby("${groupCol}").size().sort_values(ascending=False).head(10)`,
      ]))
    }
  }

  cells.push(md([
    `## ${++step}. Anything else`,
    '',
    ...(null == write ? [
      'Non-entity endpoints are not wrapped. Use the SDK directly and shape the',
      'result; these are the entities that are:',
    ] : [
      'Writes and non-entity endpoints are not wrapped. Use the SDK directly',
      'and shape the result:',
    ]),
  ]))
  cells.push(code([
    ...(null == write ? [] : [`# result = ${write}`, `# ad.frame(result)`]),
    `ad.entities()`,
  ]))

  const nb = {
    cells,
    metadata: {
      colab: { name: `${name} Data quickstart`, provenance: [] },
      kernelspec: { name: 'python3', display_name: 'Python 3' },
      language_info: { name: 'python' },
    },
    nbformat: 4,
    nbformat_minor: 0,
  }

  File({ name: 'notebooks/quickstart.ipynb' }, () =>
    Content(JSON.stringify(nb, null, 1) + '\n'))
})


// The `optional` sentence speaks of the calls shown, so a package with no
// table, which shows none, leaves it out.
function quickSaid(quick: any, firstAcc: string | null): string {
  return null == firstAcc && 'optional' === quick.note ? '' : quick.text.env.text
}


// nbformat source arrays keep the trailing newline on every line but the last,
// which is how Jupyter itself writes them — it keeps diffs line-oriented.
function nbSource(lines: string[]): string[] {
  return lines.map((l, i) => i === lines.length - 1 ? l : l + '\n')
}

function md(lines: string[]) {
  return { cell_type: 'markdown', metadata: {}, source: nbSource(lines) }
}

function code(lines: string[]) {
  return {
    cell_type: 'code',
    execution_count: null,
    metadata: {},
    outputs: [],
    source: nbSource(lines),
  }
}


// The column a groupby example groups by: a required text or boolean one, else any
// text or boolean one, else a number. An object column holds dicts and lists,
// which pandas can't group by, so a table with no other has no such example.
function exampleGroupField(fields: { name: string, dtype: string, req: boolean }[]): string | null {
  const groupable = fields.filter((f) => 'string' === f.dtype || 'boolean' === f.dtype)
  return (groupable.find((f) => f.req) ?? groupable[0] ?? fields.find((f) => null != PLAIN[f.dtype]))?.name ?? null
}


export {
  Main,
}
