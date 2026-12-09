
import { cmp, Content, envName, canonKey, canonScalarKey, entityIdField, opRequestShape, matchExampleItems, entityOps, fact, entityItemsPhrase } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
  nom,
} from '@voxgig/apidef'

import { cljListMatch, cljString } from './utility_clojure'


// A type-correct Clojure literal for a param: numeric/boolean/array/object
// params render a typed literal; strings render the quoted placeholder.
function cljLit(type: any, placeholder: string = 'example'): string {
  const k = canonScalarKey(type)
  if ('NULL' === k) return 'nil'
  if ('INTEGER' === k || 'NUMBER' === k) return '1'
  if ('BOOLEAN' === k) return 'true'
  if ('ARRAY' === k) return '(vs/jt)'
  if ('OBJECT' === k) return '(vs/jm)'
  return cljString(placeholder)
}


const ReadmeTopQuick = cmp(function ReadmeTopQuick(props: any) {
  const { target, ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)

  const exampleEntity = Object.values(entity).find((e: any) => e.active !== false) as any

  const showKey = fact(model.main[KIT], 'quick').top.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  const svars = fact(model.main[KIT], 'server').filter((v: any) => v.required)
  const ctorFields = [
    ...(showKey ? [`"apikey" (System/getenv "${envName(model)}_APIKEY")`] : []),
    ...(showSecret ? [`"secret" (System/getenv "${envName(model)}_SECRET")`] : []),
    ...(0 === svars.length ? [] : [`"server" (vs/jm ` +
      svars.map((v: any) => `"${v.name}" "<${v.name}>"`).join(' ') + `)`]),
  ]
  const ctor = 0 === ctorFields.length
    ? `(api/make-sdk nil)`
    : `(api/make-sdk (vs/jm ${ctorFields.join(' ')}))`

  if (exampleEntity) {
    const eName = nom(exampleEntity, 'Name')
    const eLow = exampleEntity.name

    Content(`\`\`\`clojure
(require '[sdk.api :as api]
         '[sdk.entity.${eLow} :as e-${eLow}]
         '[voxgig.struct :as vs])

(def client ${ctor})

`)

    const opnames = entityOps(exampleEntity)
    // Model-driven id key: null when the entity has no id-like field, in which
    // case the load example takes no match argument.
    const idF = entityIdField(exampleEntity)

    if (opnames.includes('list')) {
      Content(`;; List all ${entityItemsPhrase(eName)} (a vector of entities, one per record; raises on error)
(doseq [${eLow} (e-${eLow}/list (api/${eLow} client nil) ${cljListMatch(exampleEntity)} nil)]
  (println ((:data-get ${eLow}))))
`)
    }

    if (opnames.includes('load')) {
      // Every REQUIRED load-match key (id first, then parent path params like
      // page_id) — the same shape the runtime resolves path params from, so
      // the example always works.
      const loadItems = matchExampleItems(exampleEntity, 'load', idF)
        .sort((a: any, b: any) =>
          (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
      const loadArg = 0 < loadItems.length
        ? `(vs/jm ${loadItems.map((it: any) =>
          `${cljString(it.name)} ${cljLit(it.type,
            it.name === idF ? 'example_id' : 'example_' + it.name)}`).join(' ')})`
        : 'nil'
      Content(`
;; Load a specific ${eLow} (returns the entity, raises on error)
(def ${eLow} (e-${eLow}/load (api/${eLow} client nil) ${loadArg} nil))
(println ((:data-get ${eLow})))
`)
    }

    Content(`\`\`\`
`)
  }
  else {
    Content(`\`\`\`clojure
(require '[sdk.api :as api]
         '[voxgig.struct :as vs])

(def client ${ctor})
\`\`\`
`)
  }

})


export {
  ReadmeTopQuick
}
