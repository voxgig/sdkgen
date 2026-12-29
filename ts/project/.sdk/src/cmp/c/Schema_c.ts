import {
  Content,
  File,
  cmp,
  entitySpecMap,
  optionSpec,
  optionTable,
  stringLiteral,
  templateSafe,
} from '@voxgig/sdkgen'


import {
  Model,
} from '@voxgig/apidef'


import {
  cStringLiteral,
} from './utility_c'

import { LANG } from './Language_c'


const Schema = cmp(async function Schema(props: any) {
  const ctx$ = props.ctx$

  const model: Model = ctx$.model
  const target = props.target

  const optspec = optionSpec(model, target.name)
  const entityspec = entitySpecMap(model, target.name) || {}
  const option = optionTable(model, target.name)
  const text = (s: string) => stringLiteral(LANG, s)

  // A list of paths shares one NULL-terminated array, named once for each, as
  // does a former form.
  const was = option.filter((entry: any) => 0 < entry.was.length)
    .map((entry: any) => `static const char* const WAS_${entry.slot}[] = { ${entry.was.map(text).join(', ')}, NULL };
`).join('') + option.filter((entry: any) => null != entry.earlier)
    .map((entry: any) => `static const OptionEarlier EARLIER_${entry.slot} = { ${[
      entry.earlier.at, entry.earlier.from, entry.earlier.code, entry.earlier.text,
    ].map(text).join(', ')} };
`).join('')

  const entries = option.map((entry: any) => {
    const fields = [
      `.id = ${text(entry.id)}`,
      `.slot = ${entry.slot}`,
      `.path = ${text(entry.path)}`,
      ...(null == entry.home ? [] : [`.home = ${text(entry.home)}`]),
      ...(0 === entry.was.length ? [] : [`.was = WAS_${entry.slot}`]),
      ...(entry.active ? ['.active = true'] : []),
      ...(entry.required ? ['.required = true'] : []),
      ...(entry.secret ? ['.secret = true'] : []),
      ...(null == entry.retired ? [] : [`.retired = ${text(entry.retired)}`]),
      ...(null == entry.unused ? [] : [`.unused = ${text(entry.unused)}`]),
      ...(null == entry.earlier ? [] : [`.earlier = &EARLIER_${entry.slot}`]),
      ...(undefined === entry.default ? [] : [`.dflt = ${text(JSON.stringify(entry.default))}`]),
      ...(undefined === entry.example ? [] : [`.example = ${text(JSON.stringify(entry.example))}`]),
      ...(null == entry.feature ? [] : [`.feature = ${text(entry.feature)}`, `.key = ${text(entry.key)}`]),
    ]
    return '  { ' + fields.join(', ') + ' },\n'
  }).join('')

  // Beside config.c, in core, and for the same reason: core owns the
  // generated data, so nothing in utility or feature has to reach up for it.
  // `core/*.c` is already on the Makefile's LIB_SRCS glob, so this file needs
  // no build wiring.
  File({ name: 'schema.c' }, () => {

    Content(`// ${model.const.Name} SDK: generated schemas. Do not edit.
//
// Built from the model: \`main.kit.optspec\` and each feature's
// \`config.options\` for the option spec; the option records for the option
// table; entity \`fields{}.type\` for the entity specs.

#include "scope.h"
#include "api.h"

static const char OPTSPEC_DATA[] =
${cStringLiteral(JSON.stringify(optspec))};

static const char ENTITYSPEC_DATA[] =
${cStringLiteral(JSON.stringify(entityspec))};

${templateSafe(LANG, was)}
// Each option, in slot order: its slot in the table make_options builds, the
// path a caller sets it at, the earlier paths and form a caller is refused at,
// its flags, and its default, as JSON.
const OptionEntry OPTION_ENTRIES[] = {
${templateSafe(LANG, entries)}};

const size_t OPTION_COUNT = sizeof(OPTION_ENTRIES) / sizeof(OPTION_ENTRIES[0]);

static voxgig_value* parsed(const char* text) {
  v_scope step;
  scope_step(&step);
  return scope_out(&step, json_parse(text), NULL);
}

voxgig_value* make_optspec(void) { return parsed(OPTSPEC_DATA); }

voxgig_value* make_entityspec(void) { return parsed(ENTITYSPEC_DATA); }

// SHARED SPECS, the shape shared_config uses and for the same reasons: the
// spec is read on every client construction and never mutated, so a per-call
// parse would be pure waste. Pinned, so no client frees them: they live for the
// life of the process, like any other program-lifetime singleton.
//
// The returned values are SHARED: treat them as read-only. make_options
// validates AGAINST the spec and writes into the options, never into the spec.
static voxgig_value* _Atomic shared_optspec_val = NULL;
static voxgig_value* _Atomic shared_entityspec_val = NULL;

voxgig_value* shared_optspec(void) {
  if (NULL == shared_optspec_val) {
    shared_optspec_val = v_pin(make_optspec());
  }
  return shared_optspec_val;
}

voxgig_value* shared_entityspec(void) {
  if (NULL == shared_entityspec_val) {
    shared_entityspec_val = v_pin(make_entityspec());
  }
  return shared_entityspec_val;
}
`)
  })
})


export {
  Schema
}
