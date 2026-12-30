
import {
  Content,
  File,
  Folder,
  cmp,
  each,
} from '@voxgig/sdkgen'


import {
  KIT,
  getModelPath
} from '@voxgig/apidef'


import { ownNames } from './utility_cpp'
import { cppHeaderName } from './Language_cpp'


// entity/entities.hpp — the entity umbrella header: includes every generated
// entity client header (the client accessors need them complete).
const EntityBase = cmp(async function EntityBase(props: any) {
  const { target } = props
  const { model } = props.ctx$

  const entity = getModelPath(model, `main.${KIT}.entity`)
  const own = { replace: ownNames(model) }

  Folder({ name: 'entity' }, () => {
    File({ name: 'entities.' + target.ext }, () => {
      Content(own, `// ${model.const.Name} SDK entities (generated).

#ifndef SDK_ENTITY_ENTITIES_HPP
#define SDK_ENTITY_ENTITIES_HPP

`)
      each(entity, (ent: any) => {
        Content(`#include "${cppHeaderName(ent.name)}.${target.ext}"
`)
      })

      Content(own, `
#endif // SDK_ENTITY_ENTITIES_HPP
`)
    })
  })
})


export {
  EntityBase
}
