

import { cmp, Content } from '@voxgig/sdkgen'
import { goAccessor } from './Language_go'


const MainEntity = cmp(async function MainEntity(props: any) {
  const { entity, first } = props
  const { model } = props.ctx$
  const accessor = goAccessor(entity.Name)

  // Go keeps the PascalCase accessor: exported identifiers must be PascalCase,
  // so a lowercase facade is not idiomatic (nor exportable) in Go.
  // Idiomatic usage: client.${accessor}(nil).List(nil, nil) / .Load(...).
  Content(`${first ? '' : '\n'}// ${accessor} returns a ${entity.Name} entity bound to this client.
// Idiomatic usage: client.${accessor}(nil).List(nil, nil) or
// client.${accessor}(nil).Load(map[string]any{"id": ...}, nil).
func (sdk *${model.const.Name}SDK) ${accessor}(data map[string]any) ${model.const.Name}EntityBase {
	return New${entity.Name}EntityFunc(sdk, data)
}
`)

})


export {
  MainEntity
}
