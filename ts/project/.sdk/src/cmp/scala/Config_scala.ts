
import {
  Content,
  File,
  cmp,
  each,
  targetFeatures,
  configDefinition,
  templateSafe,
} from '@voxgig/sdkgen'


import {
  Model,
} from '@voxgig/apidef'


import {
  cleanModel,
  scalaPackage,
  jsonAppendLines,
} from './utility_scala'

import { LANG } from './Language_scala'


// Generates core/Config.scala: the SDK configuration (makeConfig) and the
// feature factory (makeFeature), as JSON chunks utility/Json.java parses at
// runtime, which keeps each string constant below the class-file limits.
const Config = cmp(async function Config(props: any) {
  const ctx$ = props.ctx$
  const target = props.target

  const model: Model = ctx$.model
  const scalapackage = scalaPackage(model)

  const { def: configDef } = configDefinition(model, target.name)
  const feature = targetFeatures(model, target)

  const featurePlugins: Record<string, string[]> = {}
  each(feature, (f: any) => {
    const syms: string[] = []
    each(f.plugin, (plugin: any) => {
      // Filter on `active` HERE rather than trusting the feature object to
      // arrive filtered (the trap Config_ts documents): naming a symbol the
      // trim just deleted is a build break, not a warning.
      if (false === plugin.active || null == plugin.active) return
      // A plugin of the SDK's own package names it by the template token.
      for (const sym of Object.keys(plugin.def?.scala || {})) {
        syms.push(sym.replace(/SCALAPACKAGE/g, scalapackage))
      }
    })
    if (0 < syms.length) {
      featurePlugins[f.name] = syms.sort()
    }
  })

  const featurePluginsBlock =
    Object.keys(featurePlugins).sort().map((fname: string) =>
      `    case "${fname}" => List(${featurePlugins[fname].join(', ')})\n`).join('')

  // configDefinition's def, not f.config: it carries each feature's transport role.
  const featureConfig: Record<string, any> = {}
  each(feature, (f: any) => {
    featureConfig[f.name] = cleanModel(configDef.feature[f.name] || {})
  })

  const entityConfig = configDef.entity

  // The servers a caller names, its options, schemes and sets of schemes.
  const config = {
    main: { name: model.const.Name },
    feature: featureConfig,
    options: configDef.options,
    entity: entityConfig,
    ...(null == configDef.servers ? {} : { servers: configDef.servers }),
    ...(null == configDef.credential ? {} : { credential: configDef.credential }),
    ...(null == configDef.needs ? {} : { needs: configDef.needs }),
    ...(null == configDef.schemes ? {} : { schemes: configDef.schemes }),
    ...(null == configDef.sets ? {} : { sets: configDef.sets }),
  }

  File({ name: 'Config.' + target.ext }, () => {

    Content(`package ${scalapackage}.core

import java.util.{Map => JMap}

import ${scalapackage}.utility.Json

// Static SDK configuration and by-name feature construction.
object Config {

  def makeConfig(): JMap[String, Object] =
    Json.parseModel(configJson()).asInstanceOf[JMap[String, Object]]

  // SHARED CONFIG (sdkgen rung L2).
  //
  // The SDK reads the config on every request and never writes to it, so one
  // instance is shared by every client rather than rebuilt per client - the
  // difference between parsing the embedded JSON once and once per client.
  //
  // A lazy val is initialised once, on first use, under a lock, so
  // concurrent first calls build it exactly once.
  //
  // The returned map is SHARED: treat it as read-only. Callers that need to
  // mutate should use makeConfig, which always parses a fresh copy.
  private lazy val sharedConfigVal: JMap[String, Object] = makeConfig()

  def sharedConfig(): JMap[String, Object] = sharedConfigVal

  // The plugin definitions the model selected per feature, as List[Any] so a
  // feature consumes them without core naming a vendored type. Empty when no
  // active feature declares active plugin groups for this target.
  def featurePlugins(name: String): List[Any] = name match {
${featurePluginsBlock}    case _ => Nil
  }

  def makeFeature(name: String): Feature = name match {
`)

    each(feature, (f: any) => {
      const fname = f.name.charAt(0).toUpperCase() + f.name.slice(1)
      if (f.name !== 'base') {
        Content(`    case "${f.name}" => new ${scalapackage}.feature.${fname}Feature()
`)
      }
    })

    Content(`    case _ => new ${scalapackage}.feature.BaseFeature()
  }

  private def configJson(): String = {
    val b = new StringBuilder()
`)

    Content(templateSafe(LANG, jsonAppendLines(config, 'b')))

    Content(`    b.toString
  }
}
`)
  })
})


export {
  Config
}
