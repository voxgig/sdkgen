

import { cmp, Content } from '@voxgig/sdkgen'

import { luaPackage } from './utility_lua'


const MainEntity = cmp(async function MainEntity(props: any) {
  const { entity } = props
  const { model } = props.ctx$

  // A new entity for each call, since one holds what its calls loaded, and that
  // chooses the record a later write goes to.
  Content(`
-- Idiomatic facade: client:${entity.Name}():list() / client:${entity.Name}():load({ id = ... })
-- Entity access is capitalised (PascalCase) for parity with the other SDKs.
function ${model.const.Name}SDK:${entity.Name}(data)
  local EntityMod = require("${luaPackage(model)}.entity.${entity.name}_entity")
  return EntityMod.new(self, data)
end

`)

})


export {
  MainEntity
}
