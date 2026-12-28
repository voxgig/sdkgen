
import { cmp, Content, entityClassName, entityCollection } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath
} from '@voxgig/apidef'
import { swiftAccessor } from './Language_swift'


const MainEntity = cmp(async function MainEntity(props: any) {
  const { entity } = props
  const { model } = props.ctx$

  // Collision-free entity CLASS name (see entityClassName).
  const entityColl = entityCollection(model)
  const cls = entityClassName(entity, entityColl)

  const Name = model.const.Name

  // Idiomatic usage: try client.${swiftAccessor(entity.Name)}().list(nil) / .load(...).
  Content(`
  // ${entity.Name} returns a ${entity.Name} entity bound to this client.
  // Idiomatic usage: try client.${swiftAccessor(entity.Name)}().list(nil) or
  // try client.${swiftAccessor(entity.Name)}().load(vm(("id", .string("..."))), nil).
  public func ${swiftAccessor(entity.Name)}(_ entopts: VMap? = nil) -> ${Name}EntityBase {
    return ${Name}Sdk.${cls}(self, entopts)
  }
`)

})


export {
  MainEntity
}
