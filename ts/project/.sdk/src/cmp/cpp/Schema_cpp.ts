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


import {
  cppConfigLiterals,
  ownNames,
} from './utility_cpp'


const Schema = cmp(async function Schema(props: any) {
  const ctx$ = props.ctx$
  const target = props.target

  const model: Model = ctx$.model

  const optspec = optionSpec(model, target.name)
  const entityspec = entitySpecMap(model, target.name) || {}
  const option = Object.fromEntries(optionTable(model, target.name)
    .map(({ id, ...entry }: any) => [id, entry]))

  // Beside config.hpp, in core, and for the same reason: core owns the
  // generated data, so nothing in utility or feature has to reach up for it.
  const own = { replace: ownNames(model) }

  File({ name: 'schema.' + target.ext }, () => {

    Content(own, `// ${model.const.Name} SDK: generated schemas. Do not edit.
//
// Built from the model: \`main.kit.optspec\` and each feature's
// \`config.options\` for the option spec; the option records for the option
// table; entity \`fields{}.type\` for the entity specs.

#ifndef SDK_CORE_SCHEMA_HPP
#define SDK_CORE_SCHEMA_HPP

#include "../core/struct.hpp"

namespace sdk {
`)

    Content(`
inline const char* optspec_json() {
  return
${cppConfigLiterals(optspec)};
}

inline const char* entityspec_json() {
  return
${cppConfigLiterals(entityspec)};
}

// Each option by id: its slot in the table make-options builds, the path a
// caller sets it at, the earlier paths a caller is refused at, and its flags.
inline const char* option_json() {
  return
${cppConfigLiterals(option)};
}

// SHARED SPECS, the shape sharedConfig uses and for the same reasons: the
// spec is read on every client construction and never mutated, so a per-call
// parse would be pure waste. A function-local static in an inline function is
// one object across every translation unit, and its initialisation is
// thread-safe by the standard.
//
// The results are SHARED: treat them as read-only. makeOptions validates
// AGAINST the spec and writes into the options, never into the spec.
inline const Value& sharedOptspec() {
  static const Value shared = vs::parse_json(optspec_json());
  return shared;
}

inline const Value& sharedEntityspec() {
  static const Value shared = vs::parse_json(entityspec_json());
  return shared;
}

inline const Value& sharedOption() {
  static const Value shared = vs::parse_json(option_json());
  return shared;
}
`)

    Content(own, `
}  // namespace sdk

#endif  // SDK_CORE_SCHEMA_HPP
`)
  })
})


export {
  Schema
}
