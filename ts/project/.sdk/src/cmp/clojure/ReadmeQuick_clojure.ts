
import { cmp, each, Content, envName, canonKey, canonScalarKey, opRequestShape, entityIdField, entityDataIdField, entityOps, matchExampleItems, requiredItems, requestExampleItems, sendsId, fact, seriesList } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { cljListMatch, cljString } from './utility_clojure'


const ReadmeQuick = cmp(function ReadmeQuick(props: any) {
  const { target, ctx$: { model } } = props
  let step = 0

  const entity = getModelPath(model, `main.${KIT}.entity`)

  const exampleEntity = Object.values(entity).find((e: any) => e.active !== false) as any

  // Find a nested entity if available: one with a parent chain, an active load
  // op, and a required non-id load param to demonstrate (the parent key).
  const nestedEntity = Object.values(entity).find((e: any) =>
    e.active !== false &&
    e.relations && e.relations.ancestors && 0 < e.relations.ancestors.length &&
    entityOps(e).includes('load') &&
    opRequestShape(e, 'load').items.some((it: any) =>
      !it.optional && it.name !== entityIdField(e))
  ) as any

  const showKey = fact(model.main[KIT], 'quick').readme.key
  const showSecret = showKey && fact(model.main[KIT], 'auth').secret
  // The constructor refuses a templated URL it has no value for, so the quick
  // start passes each variable the URL uses with no default.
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

  // A type-correct Clojure literal for a param.
  const cljLit = (type: any, placeholder: string = 'example'): string => {
    const k = canonScalarKey(type)
    if ('NULL' === k) return 'nil'
    if ('INTEGER' === k || 'NUMBER' === k) return '1'
    if ('BOOLEAN' === k) return 'true'
    if ('ARRAY' === k) return '(vs/jt)'
    if ('OBJECT' === k) return '(vs/jm)'
    return cljString(placeholder)
  }

  // Requires for block 1: the api ns, struct, plus every entity namespace the
  // quickstart references.
  const requireLines = ["(require '[sdk.api :as api]"]
  if (exampleEntity) {
    requireLines.push(`         '[sdk.entity.${exampleEntity.name} :as e-${exampleEntity.name}]`)
  }
  if (nestedEntity && (!exampleEntity || nestedEntity.name !== exampleEntity.name)) {
    requireLines.push(`         '[sdk.entity.${nestedEntity.name} :as e-${nestedEntity.name}]`)
  }
  requireLines.push(`         '[voxgig.struct :as vs])`)

  Content(`### ${++step}. Create a client

\`\`\`clojure
${requireLines.join('\n')}

(def client ${ctor})
\`\`\`

`)

  if (exampleEntity) {
    const eLow = exampleEntity.name
    const article = /^[aeiou]/i.test(eLow) ? 'an' : 'a'
    const opnames = entityOps(exampleEntity)
    // `idF` is the entity's id-like MATCH field; `dataIdF` is the id on the
    // RETURNED record's data type.
    const idF = entityIdField(exampleEntity)
    const dataIdF = entityDataIdField(exampleEntity)

    if (opnames.includes('list')) {
      Content(`### ${++step}. List ${eLow} records

\`list\` returns a vector of entities, one per record, and raises on error.
Read each record with \`((:data-get ${eLow}))\`.

\`\`\`clojure
(try
  (doseq [${eLow} (e-${eLow}/list (api/${eLow} client nil) ${cljListMatch(exampleEntity)} nil)]
    (println ((:data-get ${eLow}))))
  (catch Exception err
    (println "list failed:" (.getMessage err))))
\`\`\`

`)
    }

    if (nestedEntity) {
      const neLow = nestedEntity.name
      const neArticle = /^[aeiou]/i.test(neLow) ? 'an' : 'a'

      // Model-driven match: every REQUIRED load-match key. Parent keys first,
      // the entity's own id last.
      const neIdF = entityIdField(nestedEntity)
      const neRequired = requiredItems(nestedEntity, 'load')
        .sort((a: any, b: any) =>
          (a.name === neIdF ? 1 : 0) - (b.name === neIdF ? 1 : 0))
      const parentItem = neRequired.find((it: any) => it.name !== neIdF) as any
      const parentParam = parentItem && parentItem.name
      const parentName = parentParam ? parentParam.replace(/_id$/, '') : 'its parent'
      const neMatch = neRequired.map((it: any) =>
        `${cljString(it.name)} ${cljLit(it.type,
          it.name === neIdF ? 'example_id' : 'example_' + it.name)}`)

      Content(`### ${++step}. Load ${neArticle} ${neLow}

${nestedEntity.Name} is nested under ${parentName}, so provide the
\`${parentParam}\`. \`load\` returns the entity and raises on error;
\`((:data-get ${neLow}))\` reads its record.

\`\`\`clojure
(try
  (let [${neLow} (e-${neLow}/load (api/${neLow} client nil) (vs/jm ${neMatch.join(' ')}) nil)]
    (println ((:data-get ${neLow}))))
  (catch Exception err
    (println "load failed:" (.getMessage err))))
\`\`\`

`)
    }
    else if (opnames.includes('load')) {
      const loadRequired = matchExampleItems(exampleEntity, 'load', idF)
        .sort((a: any, b: any) =>
          (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
      const loadArg = 0 < loadRequired.length
        ? `(vs/jm ${loadRequired.map((it: any) =>
          `${cljString(it.name)} ${cljLit(it.type,
            it.name === idF ? 'example_id' : 'example_' + it.name)}`).join(' ')})`
        : 'nil'

      Content(`### ${++step}. Load ${article} ${eLow}

\`load\` returns the entity and raises on error; \`((:data-get ${eLow}))\` reads
its record.

\`\`\`clojure
(try
  (let [${eLow} (e-${eLow}/load (api/${eLow} client nil) ${loadArg} nil)]
    (println ((:data-get ${eLow}))))
  (catch Exception err
    (println "load failed:" (.getMessage err))))
\`\`\`

`)
    }

    // Model-driven example fields from the op shape (opRequestShape).
    const examplePairs = (opname: string): string[] => {
      const items = requestExampleItems(exampleEntity, opname)
        .filter((it: any) => (it.name !== idF && (it.name !== 'id' || !it.optional)) ||
          ('create' === opname && !it.optional))
      const required = items.filter((it: any) => !it.optional)
      const optional = items.filter((it: any) => it.optional)
      const chosen = 'create' === opname
        ? (required.length ? required : items.slice(0, 2))
        : required.concat(optional).slice(0, Math.max(2, required.length))
      return chosen.map((it: any) => `${cljString(it.name)} ${cljLit(it.type, 'example_' + it.name)}`)
    }

    const idParamType = (opname: string): any => {
      const it = opRequestShape(exampleEntity, opname).items.find((x: any) => x.name === idF)
      return it && it.type
    }
    const idValueFor = (opname: string): string => (null != dataIdF && opnames.includes('create'))
      ? `(vs/getprop ((:data-get created)) ${cljString(dataIdF)})`
      : cljLit(idParamType(opname), 'example_id')

    if (opnames.includes('create') || opnames.includes('update') || opnames.includes('patch') ||
      opnames.includes('remove')) {
      Content(`### ${++step}. ${seriesList(['create', 'update', 'patch', 'remove']
        .filter((o: string) => opnames.includes(o))).replace(/^./, (c: string) => c.toUpperCase())}

\`\`\`clojure
`)
      if (opnames.includes('create')) {
        Content(`;; Create — returns the created entity
(def created (e-${eLow}/create (api/${eLow} client nil) (vs/jm ${examplePairs('create').join(' ')}) nil))

`)
      }
      if (opnames.includes('update')) {
        const updatePairs = (sendsId(exampleEntity, 'update', idF) ? [`${cljString(idF)} ${idValueFor('update')}`] : []).concat(examplePairs('update'))
        const fromCreated = null != dataIdF && opnames.includes('create')
        Content(`;; Update${fromCreated ? " — the created entity's record holds its id" : ''}
(e-${eLow}/update (api/${eLow} client nil) (vs/jm ${updatePairs.join(' ')}) nil)

`)
      }
      if (opnames.includes('patch')) {
        const patchPairs = (sendsId(exampleEntity, 'patch', idF) ? [`${cljString(idF)} ${idValueFor('patch')}`] : []).concat(examplePairs('patch'))
        Content(`;; Patch — sends only the fields given
(e-${eLow}/patch (api/${eLow} client nil) (vs/jm ${patchPairs.join(' ')}) nil)

`)
      }
      if (opnames.includes('remove')) {
        const removePairs = matchExampleItems(exampleEntity, 'remove', idF)
          .sort((a: any, b: any) =>
            (a.name === idF ? 0 : 1) - (b.name === idF ? 0 : 1))
          .map((it: any) => it.name === idF
            ? `${cljString(it.name)} ${idValueFor('remove')}`
            : `${cljString(it.name)} ${cljLit(it.type, 'example_' + it.name)}`)
        Content(`;; Remove
(e-${eLow}/remove (api/${eLow} client nil) ${removePairs.length ? `(vs/jm ${removePairs.join(' ')})` : 'nil'} nil)
`)
      }
      Content(`\`\`\`

`)
    }
  }
})


export {
  ReadmeQuick
}
