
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
  formatLuaTable,
  luaLongString,
  luaPackage,
} from './utility_lua'

import { LANG } from './Language_lua'


function pluginRequires(feature: any, own: string): { locals: string[], defs: Record<string, string[]> } {
  const bypath: Record<string, { local: string, syms: string[] }> = {}
  const defs: Record<string, string[]> = {}

  each(feature, (f: any) => {
    const syms: string[] = []

    each(f.plugin, (plugin: any) => {
      // Filter on `active` HERE rather than trusting the feature object to
      // arrive filtered: getting it wrong in this direction emits a
      // require for a module the plugin trim just deleted - an SDK that
      // does not load, rather than one that merely carries too much.
      if (false === plugin.active || null == plugin.active) return

      for (const [sym, one] of Object.entries(plugin.def?.lua || {})) {
        const path = String(one)
        const local = path.replace(/^.*\//, '').replace(/\.lua$/, '')
        const entry = (bypath[path] = bypath[path] || { local: 'plugin_' + local, syms: [] })
        entry.syms.push(sym)
        syms.push(entry.local + '.' + sym)
      }
    })

    if (0 < syms.length) {
      defs[f.name] = syms.sort()
    }
  })

  const locals = Object.keys(bypath).sort().map((path: string) => {
    const mod = own + '.' + path.replace(/\.lua$/, '').replace(/\//g, '.')
    return `local ${bypath[path].local} = require("${mod}")`
  })

  return { locals, defs }
}


const Config = cmp(async function Config(props: any) {
  const ctx$ = props.ctx$
  const target = props.target

  const model: Model = ctx$.model

  const own = luaPackage(model)

  const feature = targetFeatures(model, target)

  const headers = getModelPath(model, `main.${KIT}.config.headers`) || {}

  const { def: configDef, json } = configDefinition(model, target.name)
  const configJson = templateSafe(JSON_LANG, json)
  const asData = isConfigData(configJson, configReprSetting(model)) ||
    configPlaced(model, target.name)

  const auth = configDef.options.auth
  const variables = configDef.options.server?.variable
  const baseUrl = configDef.options.base

  const serverBlock = null == variables ? '' :
    '      server = {\n        variable = {\n' +
    Object.entries(variables).map(([name, dflt]: [string, any]) => `          [${JSON.stringify(name)}] = ${JSON.stringify(dflt)},\n`).join('') +
    '        },\n      },\n'

  const authBlock = null != auth
    ? `      auth = {
        prefix = "${auth.prefix}",${null == auth.name ? '' : `
        name = "${auth.name}",`}
      },\n`
    : ''

  File({ name: 'config.' + target.ext }, () => {

    Content(`-- ${model.const.Name} SDK configuration

`)

    if (asData) {
      Content(`local json = require("dkjson")


-- THE API MODEL, EMBEDDED AS DATA (sdkgen rung L1).
--
-- Emitted only above a size threshold, or when \`main.kit.config.repr\` pins
-- it: for a small model the table literal is smaller and far easier to read
-- when debugging.
local CONFIG_DATA = ${luaLongString(configJson)}


-- Parse a fresh, fully materialised config table. Every call re-parses, so
-- prefer require("${own}.config_shared") unless you need a private copy you intend
-- to mutate.
local function make_config()
  return json.decode(CONFIG_DATA)
end
`)
    }
    else {

    // Identity values from configDefinition's def, not re-derived here, so
    // the literal rep and the data rep cannot disagree (the ts #MainMeta
    // discipline).
    Content(`-- Build a fresh, fully materialised config table. Every call rebuilds the
-- whole structure, so prefer require("${own}.config_shared") unless you
-- need a private copy you intend to mutate.
local function make_config()
  return {
    main = {
      name = "${model.const.Name}",
      slug = ${JSON.stringify(configDef.main.slug)},
      version = ${JSON.stringify(configDef.main.version)},
      target = ${JSON.stringify(configDef.main.target)},
    },
    feature = {
`)

    each(feature, (f: any) => {
      // From configDefinition's def, not f.config, so the literal carries
      // the feature's `transport` role (station design §8.4) beside its
      // options and cannot drift from the data rep.
      const fconfig = configDef.feature[f.name] || {}
      Content(`      ["${f.name}"] = ${formatLuaTable(fconfig, 3)},
`)
    })

    Content(`    },
    options = {
      base = "${baseUrl}",
${serverBlock}${authBlock}      headers = ${formatLuaTable(headers, 3)},
    },
    entity = ${templateSafe(LANG, formatLuaTable(
configDef.entity, 2))},
${constructEntries(configDef)}  }
end
`)
    }

    Content(`

local function make_feature(name)
  local features = require("${own}.features")
  local factory = features[name]
  if factory ~= nil then
    return factory()
  end
  return features.base()
end


-- Attach make_feature to the SDK class
local function setup_sdk(SDK)
  SDK._make_feature = make_feature
end


return make_config
`)
  })

  const plugins = pluginRequires(feature, own)

  File({ name: 'config_plugins.' + target.ext }, () => {
    Content(`-- ${model.const.Name} SDK feature plugin definitions
--
-- The sekreto plugin DEFINITIONS the model selected per feature, required
-- below from the modules the catalogue's active \`plugin.def\` entries
-- declare. Handed to each feature (secrets builds its Sekreto with them):
-- a provider kind not listed here is unknown to this SDK - the four
-- built-in kinds (env, memory, dotenv, file) come with the core and never
-- appear here.
-- The binary feature reads its plugins (stream, fs, digest) from the same
-- table.
${0 < plugins.locals.length ? '\n' + plugins.locals.join('\n') + '\n' : ''}

local FEATURE_PLUGINS = {
${Object.keys(plugins.defs).sort().map((fname: string) =>
  `  ["${fname}"] = {\n` +
  plugins.defs[fname].map((sym: string) => `    ${sym},\n`).join('') +
  `  },\n`).join('')}}


-- The definitions list for one feature's chain; empty when the model
-- selected no plugin group for it.
return function(name)
  return FEATURE_PLUGINS[name] or {}
end
`)
  })

  // A sibling module rather than a member of `config`: `config` returns a
  // bare function (`require("config")()`), and turning it into a table would
  // change its observable type for any consumer holding it as a factory.
  File({ name: 'config_shared.' + target.ext }, () => {
    Content(`-- ${model.const.Name} SDK shared configuration

local make_config = require("${own}.config")

local value = nil


-- Return the config for this Lua state, built once on first use. The SDK
-- reads the config on every request and never writes to it, so one instance
-- is shared by every client rather than rebuilt per client.
--
-- The returned table is shared: treat it as read-only. Callers that need to
-- mutate should use require("${own}.config")(), which always returns a
-- fresh copy.
return function()
  if value == nil then
    value = make_config()
  end
  return value
end
`)
  })
})



// The servers a caller names, the options a client is refused without, the
// options that set its credential, the schemes it may choose among, and the
// sets of them a request sends together.
function constructEntries(configDef: any): string {
  return (null == configDef.servers ? '' :
    `    servers = ${templateSafe(LANG, formatLuaTable(configDef.servers, 2))},\n`) +
    (null == configDef.credential ? '' :
      `    credential = ${formatLuaTable(configDef.credential, 2)},\n`) +
    (null == configDef.needs ? '' :
      `    needs = ${formatLuaTable(configDef.needs, 2)},\n`) +
    (null == configDef.schemes ? '' :
      `    schemes = ${templateSafe(LANG, formatLuaTable(configDef.schemes, 2))},\n`) +
    (null == configDef.sets ? '' :
      `    sets = ${templateSafe(LANG, formatLuaTable(configDef.sets, 2))},\n`)
}


export {
  Config
}
