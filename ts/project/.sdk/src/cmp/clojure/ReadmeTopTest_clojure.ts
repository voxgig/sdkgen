
import { cmp, Content, pickExampleEntity, entityListVar } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { testExample } from './utility_clojure'

import { LANG, clojureAccessor } from './Language_clojure'


const ReadmeTopTest = cmp(function ReadmeTopTest(props: any) {
  const { ctx$: { model } } = props

  const entity = getModelPath(model, `main.${KIT}.entity`)
  // Pick an entity with a real op (prefer a read op) — never fabricate a
  // `load` on an op-less entity.
  const { entity: exampleEntity, primaryOp } = pickExampleEntity(entity)
  const { client, arg, seeded } = testExample(model, exampleEntity, primaryOp)

  Content(`\`\`\`clojure
(require '[sdk.api :as api]
`)
  if (exampleEntity && primaryOp) {
    Content(`         '[sdk.entity.${exampleEntity.name} :as e-${exampleEntity.name}]
`)
  }
  Content(`         '[voxgig.struct :as vs])

${seeded ? ';; Seed fixture data so offline calls resolve without a live server.\n' : ''}(def client
  ${client})
`)

  if (exampleEntity && primaryOp) {
    const eLow = exampleEntity.name
    Content('list' === primaryOp
      ? `(def ${entityListVar(eLow, LANG)} (e-${eLow}/list (api/${clojureAccessor(eLow)} client nil) ${arg} nil))
(doseq [item ${entityListVar(eLow, LANG)}]
  (println ((:data-get item))))
`
      : `(def ${eLow} (e-${eLow}/${primaryOp} (api/${clojureAccessor(eLow)} client nil) ${arg} nil))
(println ((:data-get ${eLow})))
`)
  }

  Content(`\`\`\`
`)

})


export {
  ReadmeTopTest
}
