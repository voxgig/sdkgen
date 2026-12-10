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


const Schema = cmp(async function Schema(props: any) {
  const ctx$ = props.ctx$
  const target = props.target

  const model: Model = ctx$.model

  const optspec = optionSpec(model, target.name)
  const entityspec = entitySpecMap(model, target.name) || {}
  const option = optionTable(model, target.name).map(({ id, ...entry }: any) =>
    '  ' + JSON.stringify(id) + ': ' + JSON.stringify(entry) + ',').join('\n')

  File({ name: 'Schema.' + target.ext }, () => {
    Content(`// ${model.const.Name} ${fact(target, 'title')} SDK: generated schemas. Do not edit.
//
// Generated from the model: \`main.kit.optspec\` and each feature's
// \`config.options\` for OPTSPEC; the option records for OPTION; entity
// \`fields{}.type\` for ENTITYSPEC.

const OPTSPEC = ${JSON.stringify(optspec, null, 2)}

const ENTITYSPEC = ${JSON.stringify(entityspec, null, 2)}

// Each option by id: its slot in the table make-options builds, the path a
// caller sets it at, the earlier paths a caller is refused at, and its flags.
/** @type {Record<string, import('./types').OptionEntry>} */
const OPTION = {
${option}
}

module.exports = {
  OPTSPEC,
  ENTITYSPEC,
  OPTION,
}
`)
  })
})


export {
  Schema
}
