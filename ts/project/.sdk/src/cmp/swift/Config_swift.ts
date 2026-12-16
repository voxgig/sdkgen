
import {
  Content,
  File,
  cmp,
  configDefinition,
  each,
  targetFeatures,
  templateSafe,
  JSON_LANG,
} from '@voxgig/sdkgen'


import {
  KIT,
  Model,
  getModelPath,
} from '@voxgig/apidef'


// Generates core/Config.swift: the SdkConfig enum holding the generated model
// config (makeConfig, materialised at runtime by parsing an embedded JSON
// literal - pure data, so a JSON round-trip is faithful and avoids emitting
// Value construction by hand) and the by-name feature factory (makeFeature).
// N-feature-safe: makeFeature emits a case per feature entry in the model.
const Config = cmp(async function Config(props: any) {
  const ctx$ = props.ctx$
  const target = props.target

  const model: Model = ctx$.model

  const feature = targetFeatures(model, target)

  const { json } = configDefinition(model, target.name)

  const configJson = templateSafe(JSON_LANG, json).replace(/ProjectName/g, model.const.Name)

  const featurePlugins: Record<string, string[]> = {}
  each(feature, (f: any) => {
    const syms: string[] = []
    each(f.plugin, (plugin: any) => {
      if (false === plugin.active || null == plugin.active) return
      for (const sym of Object.keys(plugin.def?.swift || {})) {
        syms.push(sym)
      }
    })
    if (0 < syms.length) {
      featurePlugins[f.name] = syms.sort()
    }
  })

  // The secrets plugins are a module of their own; the binary feature's are
  // in the SDK's.
  const pluginImport = null == featurePlugins.secrets ? '' :
    '\nimport SekretoPlugins\n'

  const featurePluginsBlock = 0 === Object.keys(featurePlugins).length ?
    '  private static let featurePluginsVal: [String: [Any]] = [:]\n' :
    '  private static let featurePluginsVal: [String: [Any]] = [\n' +
    Object.keys(featurePlugins).sort().map((fname: string) =>
      `    "${fname}": [${featurePlugins[fname].join(', ')}],\n`).join('') +
    '  ]\n'

  File({ name: 'Config.' + target.ext }, () => {

    Content(`// ${model.const.Name} SDK - generated model configuration and feature
// factory. GENERATED from the API model - do not edit by hand.

import Foundation
${pluginImport}
public enum SdkConfig {
  public static func makeConfig() -> VMap {
    let json = #"""
${configJson}
"""#
    // A config that did not parse would build every client without its defaults.
    do {
      return try JSON.parse(json).asMap ?? VMap()
    } catch {
      fatalError("SdkConfig: the generated JSON does not parse: \\(error)")
    }
  }

  // SHARED CONFIG (sdkgen rung L2).
  //
  // The SDK reads the config on every request and never writes to it, so one
  // instance is shared by every client rather than rebuilt per client - the
  // difference between parsing the embedded JSON once and once per client.
  //
  // A static let in an enum is lazy and initialised exactly once, thread-safe
  // via swift_once.
  //
  // The result is SHARED: treat it as read-only. Callers that need to mutate
  // should use makeConfig, which always parses a fresh copy.
  private static let sharedConfigVal: VMap = makeConfig()

  public static func sharedConfig() -> VMap {
    return sharedConfigVal
  }

  public static func makeFeature(_ name: String) -> BaseFeature {
    switch name {
`)

    each(feature, (f: any) => {
      const fname = f.name.charAt(0).toUpperCase() + f.name.slice(1)
      if (f.name !== 'base') {
        Content(`    case "${f.name}": return ${fname}Feature()
`)
      }
    })

    Content(`    default: return BaseFeature()
    }
  }

  // The plugin definitions the model selected per feature, as [Any] so a
  // feature can consume them without core naming the plugin module's
  // types. Empty when no active feature declares active plugin groups for
  // this target.
${featurePluginsBlock}
  // featurePlugins is the definitions list for one feature's chain.
  public static func featurePlugins(_ name: String) -> [Any] {
    return featurePluginsVal[name] ?? []
  }
}
`)
  })
})


export {
  Config
}
