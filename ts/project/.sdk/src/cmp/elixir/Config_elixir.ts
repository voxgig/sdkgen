
import {
  Content,
  File,
  Folder,
  cmp,
  configDefinition,
  configReprSetting,
  each,
  isConfigData,
  targetFeatures,
  templateSafe,
  JSON_LANG,
} from '@voxgig/sdkgen'


import {
  KIT,
  Model,
  getModelPath,
} from '@voxgig/apidef'


import {
  formatElixir,
  elixirString,
} from './utility_elixir'

import { LANG } from './Language_elixir'


const Config = cmp(async function Config(props: any) {
  const ctx$ = props.ctx$
  const target = props.target
  const model: Model = ctx$.model

  const Name = model.const.Name

  const entity = getModelPath(model, `main.${KIT}.entity`)
  const feature = targetFeatures(model, target)

  const headers = getModelPath(model, `main.${KIT}.config.headers`) || {}

  const featurePlugins: Record<string, string[]> = {}

  let declared = false

  each(feature, (f: any) => {
    const all = getModelPath(model, `main.${KIT}.feature.${f.name}.plugin`,
      { required: false, only_active: false }) || {}
    if (0 < Object.keys(all).length) {
      declared = true
    }

    const syms: string[] = []
    each(f.plugin, (plugin: any) => {
      if (false === plugin.active || null == plugin.active) return
      for (const sym of Object.keys(plugin.def?.elixir || {})) {
        syms.push(sym.replace(/^ProjectName\./, Name + '.'))
      }
    })
    if (0 < syms.length) {
      featurePlugins[f.name] = syms.sort()
    }
  })

  const featurePluginNames = Object.keys(featurePlugins).sort()

  const featurePluginsBlock = !declared ? '' :
    `
  # The plugin definitions the model selected per feature. Empty when no
  # active feature declares active plugin groups for this target.
  def feature_plugins(name) do
    case name do
` +
    featurePluginNames.map((fname: string) =>
      `      ${elixirString(fname)} -> [${featurePlugins[fname]
        .map((s: string) => s + '()').join(', ')}]\n`).join('') +
    `      _ -> []
    end
  end
`

  Folder({ name: 'lib' }, () => {
    const { def: configDef, json } = configDefinition(model, target.name)
    const configJson = templateSafe(JSON_LANG, json)
    const asData = isConfigData(configJson, configReprSetting(model))

    const entityClean = configDef.entity

    File({ name: 'config.ex' }, () => {

      if (asData) {
        Content(`# ${Name} SDK configuration
#
# THE API MODEL, EMBEDDED AS DATA (sdkgen rung L1).
#
# Emitted only above a size threshold, or when \`main.kit.config.repr\` pins
# it: for a small model the literal is smaller and far easier to read when
# debugging. Do not edit by hand.

defmodule ${Name}.Config do
  @config_data ${elixirString(configJson)}

  def make_config do
    ${Name}.Json.parse(@config_data)
  end

  # SHARED CONFIG (sdkgen rung L2).
  #
  # The SDK reads the config on every request and never writes to it, so one
  # instance is shared by every client rather than rebuilt per client. Above the
  # size threshold make_config re-parses the whole embedded JSON, so this is the
  # difference between parsing the model once and once per client.
  #
  # :persistent_term because struct nodes are ETS-backed handles: the stored
  # value is the handle, so every caller gets the same nodes. A concurrent first
  # call may build twice and the last write wins - both results are valid
  # configs, so the race is benign.
  @shared_key {__MODULE__, :shared_config}

  # The process-wide config, built once on first use.
  #
  # The returned node is SHARED: treat it as read-only. Callers that need to
  # mutate should use make_config, which always returns a fresh copy.
  #
  # VALIDATED ON READ, and this is not belt-and-braces. The struct heap is a
  # named ETS table created with no heir, so it is owned by whichever process
  # first touched struct. If that was a short-lived one - a Task, a request, an
  # ExUnit case - the table dies with it and every handle allocated in it goes
  # stale. Caching a handle in :persistent_term makes that permanent: without
  # this check the SDK hands out the dead handle for the life of the VM and
  # every getprop raises ArgumentError. Reproduced:
  #
  #     cached inside a task: {:vmap, 144}
  #     heap alive after task exit: :undefined
  #     getprop RAISED: ArgumentError
  #
  # Rebuilding on a dead handle costs one parse and restores exactly the
  # pre-L2 behaviour, so the failure degrades to "no sharing" rather than to a
  # broken SDK. The real fix is a durable owner for the heap, which belongs in
  # the struct port rather than here.
  def shared_config do
    cached = :persistent_term.get(@shared_key, nil)

    if cached != nil and usable?(cached) do
      cached
    else
      # Kept: built inside a caller's struct scope, it would be freed with it.
      cfg = Voxgig.Struct.keep(make_config())
      :persistent_term.put(@shared_key, cfg)
      cfg
    end
  end

  # Is this handle still backed by a live heap? Asked through the public API
  # rather than by inspecting the table, so it stays correct if struct changes
  # how nodes are stored.
  defp usable?(cfg) do
    Voxgig.Struct.getprop(cfg, "main")
    true
  rescue
    ArgumentError -> false
  end
${featurePluginsBlock}end
`)
        return
      }

      Content(`# ${Name} SDK configuration
#
# Returns the resolved SDK config as vendored-struct nodes (via
# ${Name}.Helpers.deep/1). Do not edit by hand.

defmodule ${Name}.Config do
  def make_config do
    ${Name}.Helpers.deep(%{
      "main" => %{
        "name" => ${elixirString(Name)},
        "slug" => ${elixirString(String(configDef.main.slug))},
        "version" => ${elixirString(String(configDef.main.version))},
        "target" => ${elixirString(String(configDef.main.target))}
      },
      "feature" => %{
`)

      each(feature, (f: any) => {
        // From configDefinition's def, not f.config, so the literal carries
        // the feature's `transport` role (station design §8.4) beside its
        // options and cannot drift from the data rep.
        Content(`        ${elixirString(f.name)} => ${formatElixir(configDef.feature[f.name] || {}, 4)},
`)
      })

      // `options` rendered WHOLE from the canonical definition rather than
      // assembled slot by slot. Assembling it meant `options.server` - the
      // OpenAPI server-variable defaults - was simply absent from this branch,
      // so a templated server URL described a different config either side of
      // the threshold. Same fix as dart, rust and zig.
      Content(`      },
      "options" => ${templateSafe(LANG, formatElixir(configDef.options, 3))},
      "entity" => ${templateSafe(LANG, formatElixir(entityClean, 3))}${constructEntries(configDef)}
    })
  end

  # SHARED CONFIG (sdkgen rung L2). See the data branch for the rationale, and
  # for why the cached handle is validated on read.
  @shared_key {__MODULE__, :shared_config}

  # The process-wide config, built once on first use. The returned node is
  # SHARED: treat it as read-only. Callers that need to mutate should use
  # make_config, which always returns a fresh copy.
  def shared_config do
    cached = :persistent_term.get(@shared_key, nil)

    if cached != nil and usable?(cached) do
      cached
    else
      # Kept: built inside a caller's struct scope, it would be freed with it.
      cfg = Voxgig.Struct.keep(make_config())
      :persistent_term.put(@shared_key, cfg)
      cfg
    end
  end

  defp usable?(cfg) do
    Voxgig.Struct.getprop(cfg, "main")
    true
  rescue
    ArgumentError -> false
  end
${featurePluginsBlock}end
`)
    })
  })
})



// The servers a caller names, the options a client is refused without, the
// options that set its credential, and the security schemes and sets of them
// it can choose between.
function constructEntries(configDef: any): string {
  return (null == configDef.servers ? '' :
    `,\n      "servers" => ${templateSafe(LANG, formatElixir(configDef.servers, 3))}`) +
    (null == configDef.credential ? '' :
      `,\n      "credential" => ${formatElixir(configDef.credential, 3)}`) +
    (null == configDef.needs ? '' :
      `,\n      "needs" => ${formatElixir(configDef.needs, 3)}`) +
    (null == configDef.schemes ? '' :
      `,\n      "schemes" => ${templateSafe(LANG, formatElixir(configDef.schemes, 3))}`) +
    (null == configDef.sets ? '' :
      `,\n      "sets" => ${templateSafe(LANG, formatElixir(configDef.sets, 3))}`)
}


export {
  Config
}
