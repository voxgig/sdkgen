
import * as Path from 'node:path'


import {
  Content,
  File,
  Fragment,
  Line,
  cmp,
  configDefinition,
  configPlaced,
  configReprSetting,
  each,
  isConfigData,
  rawStringLiteral,
  targetFeatures,
  templateSafe,
  JSON_LANG,
} from '@voxgig/sdkgen'


import {
  KIT,
  Model,
  getModelPath,
  nom,
} from '@voxgig/apidef'


import {
  formatRubyHash,
} from './utility_rb'

import { LANG } from './Language_rb'


function rbPlugins(model: any, feature: any) {
  const bypath: Record<string, string[]> = {}
  const defs: Record<string, string[]> = {}
  let declared = false

  each(feature, (f: any) => {
    // `only_active: false`, and this is the whole subtlety: the feature
    // object a component is handed has ALREADY been filtered, so asking it
    // whether a catalogue EXISTS answers no as soon as every group is off.
    // (Same trap helpers/featureSource documents one level down.)
    const all = getModelPath(model, `main.${KIT}.feature.${f.name}.plugin`,
      { required: false, only_active: false }) || {}

    if (0 < Object.keys(all).length) {
      declared = true
    }

    const syms: string[] = []

    each(f.plugin, (plugin: any) => {
      // Filter on `active` HERE rather than trusting the feature object to
      // arrive filtered: getting it wrong in this direction emits a require
      // for a module the plugin trim just deleted - an SDK that does not
      // load, rather than one that merely carries too much.
      if (false === plugin.active || null == plugin.active) return

      for (const [given, one] of Object.entries(plugin.def?.rb || {})) {
        // A plugin of the SDK's own is named for the project, as its templates are.
        const sym = given.replace(/^ProjectName/, model.const.Name)
        const path = String(one)
        ; (bypath[path] = bypath[path] || []).push(sym)
        syms.push(sym)
      }
    })

    if (0 < syms.length) {
      defs[f.name] = syms.sort()
    }
  })

  const requires = Object.keys(bypath).sort().map(
    (path: string) => `require_relative '${path.replace(/\.rb$/, '')}'`)

  return { requires, defs, declared }
}


const Config = cmp(async function Config(props: any) {
  const ctx$ = props.ctx$
  const target = props.target

  const model: Model = ctx$.model

  const entity = getModelPath(model, `main.${KIT}.entity`)
  const feature = targetFeatures(model, target)

  const headers = getModelPath(model, `main.${KIT}.config.headers`) || {}

  const { def: configDef, json } = configDefinition(model, target.name)
  const configJson = templateSafe(JSON_LANG, json)
  const asData = isConfigData(configJson, configReprSetting(model)) ||
    configPlaced(model, target.name)

  const auth = configDef.options.auth
  const server = configDef.options.server
  const baseUrl = configDef.options.base

  // Templated server URL: emit the spec's server-variable defaults so the
  // runtime can substitute {name} placeholders in base (see make_options).
  // `#` is escaped so a default can never open a Ruby interpolation.
  const rbs = (s: string) => JSON.stringify(s).replace(/#/g, '\\#')
  const serverBlock = null == server ? '' :
    '        "server" => {\n' +
    Object.entries(server).map(([name, dflt]: [string, any]) => `          ${rbs(name)} => ${rbs(dflt)},\n`).join('') +
    '        },\n'

  const authBlock = null != auth
    ? `        "auth" => {
          "prefix" => "${auth.prefix}",${auth.basic ? `
          "basic" => true,` : ''}${null == auth.in ? '' : `
          "in" => "${auth.in}",`}${null == auth.name ? '' : `
          "name" => "${auth.name}",`}
        },\n`
    : ''

  const { requires, defs, declared } = rbPlugins(model, feature)

  const pluginRequireBlock = 0 === requires.length ? '' :
    '\n' + requires.join('\n') + '\n'

  const featurePluginsBlock = !declared ? '' :
    `  # The sekreto plugin DEFINITIONS the model selected per feature,
  # required above from the modules the catalogue's active \`plugin.def\`
  # entries declare. Handed to each feature (secrets builds its Sekreto
  # with them): a provider kind not listed here is unknown to this SDK.
  FEATURE_PLUGINS = {
` +
    Object.keys(defs).sort().map((fname: string) =>
      `    "${fname}" => [${defs[fname].join(', ')}],\n`).join('') +
    `  }.freeze


`

  File({ name: 'config.' + target.ext }, () => {

    Content(`# ${model.const.Name} SDK configuration
${asData ? "\nrequire 'json'\n" : ''}${pluginRequireBlock}
module ${model.const.Name}Config
${featurePluginsBlock}  # Return the process-wide config, built once on first use. The SDK reads
  # the config on every request and never writes to it, so one instance is
  # shared by every client rather than rebuilt per client.
  #
  # The returned hash is shared: treat it as read-only. Callers that need to
  # mutate should use make_config, which always returns a fresh copy.
  def self.shared_config
    @shared_config ||= make_config
  end


`)

    if (asData) {
      Content(`  # THE API MODEL, EMBEDDED AS DATA (sdkgen rung L1).
  #
  # Emitted only above a size threshold, or when \`main.kit.config.repr\` pins
  # it: for a small model the hash literal is smaller and far easier to read
  # when debugging.
  CONFIG_DATA = ${rawStringLiteral(configJson)}.freeze

  # Parse a fresh, fully materialised config hash. Every call re-parses, so
  # prefer shared_config unless you need a private copy you intend to mutate.
  def self.make_config
    JSON.parse(CONFIG_DATA)
  end
`)
    }
    else {

    Content(`  # Build a fresh, fully materialised config hash. Every call rebuilds the
  # whole structure, so prefer shared_config unless you need a private copy
  # you intend to mutate.
  def self.make_config
    {
      "main" => {
        "name" => "${model.const.Name}",
        "slug" => ${rbs(String(configDef.main.slug))},
        "version" => ${rbs(String(configDef.main.version))},
        "target" => ${rbs(String(configDef.main.target))},
      },
      "feature" => {
`)

    each(feature, (f: any) => {
      // From configDefinition's def, not f.config, so the literal carries
      // the feature's `transport` role (station design §8.4) beside its
      // options and cannot drift from the data rep.
      const fconfig = configDef.feature[f.name] || {}
      Content(`        "${f.name}" => ${formatRubyHash(fconfig, 4)},
`)
    })

    Content(`      },
      "options" => {
        "base" => "${baseUrl}",
${serverBlock}${authBlock}        "headers" => ${formatRubyHash(headers, 4)},
        "entity" => {
`)

    each(entity, (entity: any) => {
      Content(`          "${entity.name}" => {},
`)
    })

    Content(`        },
      },
      "entity" => ${templateSafe(LANG, formatRubyHash(
configDef.entity, 3))},
${constructEntries(configDef)}    }
  end
`)
    }

    Content(`

  def self.make_feature(name)
    require_relative 'features'
    ${model.const.Name}Features.make_feature(name)
  end
end
`)
  })
})



// The servers a caller names, the options it needs and sets, and its schemes.
function constructEntries(configDef: any): string {
  return (null == configDef.servers ? '' :
    `      "servers" => ${templateSafe(LANG, formatRubyHash(configDef.servers, 3))},\n`) +
    (null == configDef.credential ? '' :
      `      "credential" => ${formatRubyHash(configDef.credential, 3)},\n`) +
    (null == configDef.needs ? '' :
      `      "needs" => ${formatRubyHash(configDef.needs, 3)},\n`) +
    (null == configDef.schemes ? '' :
      `      "schemes" => ${templateSafe(LANG, formatRubyHash(configDef.schemes, 3))},\n`)
}


export {
  Config
}
