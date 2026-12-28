

import { cmp, Content } from '@voxgig/sdkgen'
import { clojureAccessor } from './Language_clojure'


const MainEntity = cmp(async function MainEntity(props: any) {
  const { entity } = props

  // Public accessor: (<entityname> client data) constructs an entity client.
  // The accessor name is the (lower-case) entity name; the entity namespace is
  // aliased e-<name> in the api ns require.
  Content(`
;; ${entity.Name} accessor: (${clojureAccessor(entity.name)} client data)
(defn ${clojureAccessor(entity.name)} [client data] (e-${entity.name}/make client data))
`)
})


export {
  MainEntity
}
