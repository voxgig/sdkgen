import {
  Content,
  File,
  cmp,
  entitySpecMap,
  optionSpec,
  optionTable,
} from '@voxgig/sdkgen'


import {
  Model,
} from '@voxgig/apidef'


const Schema = cmp(async function Schema(props: any) {
  const ctx$ = props.ctx$
  const target = props.target

  const model: Model = ctx$.model

  const optspec = optionSpec(model, target.name)
  const entityspec = entitySpecMap(model, target.name) || {}

  const option = Object.fromEntries(optionTable(model, target.name)
    .map(({ id, ...entry }: any) => [id, entry]))

  const optspecJson = JSON.stringify(optspec, null, 2)
  const entityspecJson = JSON.stringify(entityspec, null, 2)
  const optionJson = JSON.stringify(option, null, 2)

  // Beside Config.swift, and for the same reason: core owns the generated
  // data, so nothing in the copied runtime has to reach up for it.
  File({ name: 'Schema.' + target.ext }, () => {

    Content(`// ${model.const.Name} SDK - generated schemas. GENERATED from the API model -
// do not edit by hand.
//
// Built from the model: \`main.kit.optspec\` and each feature's
// \`config.options\` for optspec; the option records for option; entity
// \`fields{}.type\` for entityspec.

import Foundation

public enum SdkSchema {

  // Parsed ONCE, on first use. The spec is read on every client construction
  // and never mutated, so a per-call parse would be pure waste - and a shared
  // VMap is safe for the same reason the spec is a constant: makeOptions
  // validates AGAINST it and writes into the options, never into the spec.
  //
  // A static let in an enum is lazy and initialised exactly once, thread-safe
  // via swift_once, as SdkConfig.sharedConfigVal is.
  //
  // The results are SHARED: treat them as read-only.

  /// The option spec makeOptions validates client options against.
  public static let optspec: Value = parsed(#"""
${optspecJson}
"""#)

  /// Per-entity data and request specs, keyed by entity name.
  public static let entityspec: Value = parsed(#"""
${entityspecJson}
"""#)

  /// Each option by id: its slot in the table make-options builds, the path a
  /// caller sets it at, the earlier paths a caller is refused at, and its flags.
  public static let option: [String: OptionEntry] = {
    var out: [String: OptionEntry] = [:]
    for (id, entry) in parsed(#"""
${optionJson}
"""#).asMap?.entries ?? [:] {
      out[id] = OptionEntry(id, entry)
    }
    return out
  }()

  // A spec that did not parse would let validation pass anything.
  private static func parsed(_ json: String) -> Value {
    do {
      return try JSON.parse(json)
    } catch {
      fatalError("SdkSchema: the generated JSON does not parse: \\(error)")
    }
  }
}
`)
  })
})


export {
  Schema
}
