

import { cmp, Content, entityClassName, entityCollection } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath
} from '@voxgig/apidef'

import { phpEntityAccessor } from './Language_php'
import { phpNamespace } from './utility_php'


const MainEntity = cmp(async function MainEntity(props: any) {
  const { entity } = props
  const { model } = props.ctx$

  // Collision-free entity CLASS name (entityClassName); the accessor METHOD name
  // (below) is unchanged so callers still write $client->${entity.Name}().
  const cls = '\\' + phpNamespace(model) + '\\' + entityClassName(entity, entityCollection(model), true)

  const accessor = phpEntityAccessor(entity.Name)

  // A new entity for each call, since one holds what its calls loaded, and that
  // chooses the record a later write goes to.
  Content(`
    // Canonical facade: $client->${accessor}()->list() / ->load(["id" => ...]).${
      accessor === entity.Name
        ? `
    // PHP method names are case-insensitive, so lowercase $client->${entity.name}()
    // resolves here too.`
        : `
    // Renamed from ${entity.Name}: that name is already taken by an SDK class
    // member, and a duplicate declaration is a fatal PHP parse error.`}
    public function ${accessor}($data = null)
    {
        require_once __DIR__ . '/entity/${entity.name}_entity.php';
        return new ${cls}($this, $data);
    }

`)

})


export {
  MainEntity
}
