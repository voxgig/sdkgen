
import {
  cmp, camelify,
  Content, Fragment
} from '@voxgig/sdkgen'


// The op fragments are written at struct-member depth and spliced as they
// are: an indent would pad their blank lines, which zig fmt refuses.
const EntityOperation = cmp(function Operation(props: any) {
  const { model } = props.ctx$
  const { ff, opname, entity, entrep, cls } = props

  Fragment({
    from: ff + '/Entity' + camelify(opname) + 'Op.fragment.zig',
    eject: ['// EJECT-START', '// EJECT-END'],
    replace: {
      ...entrep,
      ProjectName: model.const.Name,
      EntityName: entity.Name,
      entityname: entity.name,
      EntyClass: cls,

      '#Feature-Hook': ({ name, indent }: any) =>
        Content({ indent }, `
self.utility.feature_hook(ctx, "${name}");
`)
    }
  })
})


export {
  EntityOperation
}
