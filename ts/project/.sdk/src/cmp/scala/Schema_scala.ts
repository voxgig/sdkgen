import {
  Content,
  File,
  cmp,
  fact,
  entitySpecMap,
  optionSpec,
  optionTable,
} from '@voxgig/sdkgen'


import {
  Model,
} from '@voxgig/apidef'


import {
  scalaPackage,
  jsonAppendLines,
} from './utility_scala'


const Schema = cmp(async function Schema(props: any) {
  const ctx$ = props.ctx$
  const target = props.target

  const model: Model = ctx$.model
  const scalapackage = scalaPackage(model)

  const optspec = optionSpec(model, target.name)
  const entityspec = entitySpecMap(model, target.name) || {}
  const option = Object.fromEntries(optionTable(model, target.name)
    .map(({ id, ...entry }: any) => [id, entry]))

  // Beside Config.scala, and for the same reason: core owns the generated
  // data, so nothing in utility or feature has to reach up for it.
  File({ name: 'Schema.' + target.ext }, () => {

    Content(`package ${scalapackage}.core

import java.util.{Map => JMap}

import ${scalapackage}.utility.Json

// ${model.const.Name} ${fact(target, 'title')} SDK: generated schemas. Do not edit.
//
// Generated from the model: \`main.kit.optspec\` and each feature's
// \`config.options\` for the option spec; the option records for the option
// table; entity \`fields{}.type\` for the entity specs.
object Schema {

  // Parsed ONCE, on first use. The spec is read on every client construction
  // and never mutated, so a per-call parse would be pure waste - and a shared
  // map is safe for the same reason the spec is a constant: makeOptions
  // validates AGAINST it and writes into the options, never into the spec.
  //
  // A lazy val is initialised once, on first use, under a lock, as
  // Config.sharedConfig is, so concurrent first calls parse it exactly once.

  // The option spec makeOptions validates client options against.
  lazy val optspec: JMap[String, Object] =
    Json.parseModel(optspecJson()).asInstanceOf[JMap[String, Object]]

  // Per-entity data and request specs, keyed by entity name.
  lazy val entityspec: JMap[String, Object] =
    Json.parseModel(entityspecJson()).asInstanceOf[JMap[String, Object]]

  // Each option by id: its slot in the table makeOptions builds, the path a
  // caller sets it at, the earlier paths a caller is refused at, and its flags.
  lazy val option: JMap[String, OptionEntry] = {
    val out = new java.util.LinkedHashMap[String, OptionEntry]()
    Json.parseModel(optionJson()).asInstanceOf[JMap[String, Object]]
      .forEach((id, raw) => out.put(id, OptionEntry.of(raw)))
    java.util.Collections.unmodifiableMap(out)
  }

  private def optspecJson(): String = {
    val b = new StringBuilder()
`)

    Content(jsonAppendLines(optspec, 'b'))

    Content(`    b.toString
  }

  private def entityspecJson(): String = {
    val b = new StringBuilder()
`)

    Content(jsonAppendLines(entityspec, 'b'))

    Content(`    b.toString
  }

  private def optionJson(): String = {
    val b = new StringBuilder()
`)

    Content(jsonAppendLines(option, 'b'))

    Content(`    b.toString
  }
}
`)
  })
})


export {
  Schema
}
