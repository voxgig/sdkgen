import * as Path from 'node:path'

import {
  cmp, each,
  Content, File, Folder, Fragment, entitySlots, sendsData,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath
} from '@voxgig/apidef'

import { goModule } from './Language_go'


// What the entities share, in their own package: an entity embeds it and reads
// its unexported fields.
const EntityBase = cmp(function EntityBase(props: any) {
  const { target } = props
  const { model, stdrep } = props.ctx$

  const gomodule = goModule(model, target.name)
  const sends = each(getModelPath(model, `main.${KIT}.entity`))
    .some((ent: any) => entitySlots(ent).some(sendsData))

  Folder({ name: 'entity' }, () => {

    File({ name: 'entity_base.' + target.ext }, () => {

      Fragment({
        from: Path.normalize(__dirname + '/../../../src/cmp/go/fragment/EntityBase.fragment.go'),
        replace: {
          ...stdrep,
          GOMODULE: gomodule,
          '"github.com/voxgig/struct"': `"${gomodule}/utility/struct"`,
          ProjectName: model.const.Name,

          '#Entity-Hook': ({ name, indent }: any) =>
            Content({ indent }, `utility.FeatureHook(ctx, "${name}")`),

          '#KeptMatch': ({ indent }: any) => !sends ? undefined :
            Content({ indent }, `if _, sends := entity.(interface{ BinaryMatch() map[string]any }); sends {
	e.match = core.KeptMatch(match)
}
`),
        }
      })
    })
  })
})


export {
  EntityBase
}
