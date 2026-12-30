
import * as Path from 'node:path'

import {
  Content,
  File,
  Folder,
  Fragment,
  cmp,
} from '@voxgig/sdkgen'


// core/entity_base.zig: what the entities share, over the fields each one keeps.
const EntityBase = cmp(function EntityBase(props: any) {
  const { target } = props
  const { model, stdrep } = props.ctx$

  Folder({ name: 'core' }, () => {
    File({ name: 'entity_base.' + target.ext }, () => {
      Fragment({
        from: Path.normalize(__dirname + '/../../../src/cmp/zig/fragment/EntityBase.fragment.zig'),
        replace: {
          ...stdrep,
          ProjectName: model.const.Name,

          '#Entity-Hook': ({ name, indent }: any) =>
            Content({ indent }, `utility.feature_hook(ctx, "${name}");`),
        }
      })
    })
  })
})


export {
  EntityBase
}
