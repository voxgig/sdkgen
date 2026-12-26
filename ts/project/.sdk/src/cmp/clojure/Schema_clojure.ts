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
  cljStringChunks,
} from './utility_clojure'


const Schema = cmp(async function Schema(props: any) {
  const ctx$ = props.ctx$
  const target = props.target

  const model: Model = ctx$.model

  const optspec = optionSpec(model, target.name)
  const entityspec = entitySpecMap(model, target.name) || {}
  const option = Object.fromEntries(optionTable(model, target.name)
    .map(({ id, ...entry }: any) => [id, entry]))

  const chunks = (json: string) =>
    cljStringChunks(json).map((c: string) => JSON.stringify(c)).join('\n       ')

  File({ name: 'schema.clj' }, () => {
    Content(`;; ${model.const.Name} ${fact(target, 'title')} SDK: generated schemas. Do not edit.
;;
;; Generated from the model: main.kit.optspec and each feature's
;; config.options for the option spec; the option records for the option
;; table; entity fields{}.type for the entity specs. Parsed by sdk.core — see
;; the note in Schema_clojure.ts for why the parse cannot live here.
(ns sdk.schema)

(def optspec-data
  (str ${chunks(JSON.stringify(optspec))}))

(def entityspec-data
  (str ${chunks(JSON.stringify(entityspec))}))

(def option-data
  (str ${chunks(JSON.stringify(option))}))
`)
  })
})


export {
  Schema
}
