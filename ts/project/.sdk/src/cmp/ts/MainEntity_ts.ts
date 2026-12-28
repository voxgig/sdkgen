

import { cmp, Content, entityClassName, entityCollection } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath
} from '@voxgig/apidef'


const MainEntity = cmp(async function MainEntity(props: any) {
  const { entity } = props
  const { model } = props.ctx$

  // Return the collision-free class TYPE (entityClassName); the accessor METHOD
  // name (entity.Name) is unchanged so callers still write client.<Name>().
  const cls = entityClassName(entity, entityCollection(model))

  // The require runs on the accessor's first call, so a program loads the
  // modules of the entities it uses and no others.
  Content(`
  // Entity access: \`client.${entity.Name}().list()\` / \`client.${entity.Name}().load({ id })\`.
  // The argument holds the entity option \`active\` and, under any other
  // name, the match the entity starts with: a parent path parameter.
  ${entity.Name}(entopts?: Record<string, any>): ${cls} {
    const self = this
    const { ${cls} } = require('./entity/${cls}')
    return new ${cls}(self, entopts)
  }

`)

})


export {
  MainEntity
}
