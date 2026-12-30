
import { cmp, Content, entityCollection } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { cppAccessor, cppClassName } from './Language_cpp'


// Emits the per-entity accessor on the generated client class (injected at
// the Main fragment SLOT). Idiomatic usage:
//   client->planet()->list();  client->planet()->load(sdk::vmap({{"id", ...}}));
const MainEntity = cmp(async function MainEntity(props: any) {
  const { entity } = props
  const { model } = props.ctx$

  const entityColl = entityCollection(model)
  const cls = cppClassName(entity, entityColl)
  const accessor = cppAccessor(entity.name)

  Content(`
  // ${entity.Name} entity bound to this client.
  std::shared_ptr<${cls}> ${accessor}(Value entopts = Value::undef()) {
    return std::make_shared<${cls}>(this, entopts);
  }
`)

})


export {
  MainEntity
}
