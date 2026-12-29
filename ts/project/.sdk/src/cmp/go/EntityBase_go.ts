import * as Path from 'node:path'

import {
  cmp,
  Content, File, Folder, Fragment,
} from '@voxgig/sdkgen'

import { goModule } from './Language_go'


// What the entities share, in their own package: an entity embeds it and reads
// its unexported fields.
const EntityBase = cmp(function EntityBase(props: any) {
  const { target } = props
  const { model, stdrep } = props.ctx$

  const gomodule = goModule(model, target.name)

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
        }
      })
    })
  })
})


export {
  EntityBase
}
