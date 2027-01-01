
import * as Path from 'node:path'

import {
  cmp, camelify, names,
  File, Content, Folder, Fragment,
  entityClassName, entityCollection, entitySlots, linkedSlotOptions, entitySession,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath
} from '@voxgig/apidef'

import { javaPackage } from './utility_java'
import { EntityOperation } from './EntityOperation_java'


const Entity = cmp(function Entity(props: any) {
  const { model, stdrep } = props.ctx$
  const { target, entity } = props

  const javapackage = javaPackage(model)

  // Collision-free entity CLASS name (see entityClassName): normally
  // `<Name>Entity`, but disambiguated (e.g. `<Name>EntityClient`) when it
  // would clash with another entity's data-type name.
  const entityColl = entityCollection(model)
  const cls = entityClassName(entity, entityColl)

  const entrep = {
    ...stdrep,
  }

  names(entrep, entity.Name, 'EntityName')

  const ff = Path.normalize(__dirname + '/../../../src/cmp/java/fragment/')

  // The entity's binary slots, by name; '' is its own bytes, reached with no name.
  const slots = entitySlots(entity, linkedSlotOptions(model, target))
  const handle = javapackage + '.utility.codec.HandleCodec'
  const named = slots.filter((slot: any) => '' !== slot.name)
  const str = (v: any) => null == v ? 'null' : JSON.stringify(v)
  const binarySlot = 0 === slots.length ? '' : `  // An entity's bytes never enter its data: they are reached by slot.
${named.map((slot: any) => '  public static final String BINARY_' +
    slot.name.replace(/[^A-Za-z0-9]+/g, '_').toUpperCase() + ' = ' + str(slot.name) + ';\n').join('')}
  private static final Map<String, ${handle}.SlotDef> BINARY_SLOTS = Map.ofEntries(
${slots.map((slot: any) => '      Map.entry(' + str(slot.name) + ', new ' + handle + '.SlotDef(' +
    [slot.action, slot.read, slot.write].map(str).join(', ') + '))').join(',\n')});
${named.length < slots.length ? `
  public ${handle}.BinaryHandle binary() {
    return new ${handle}.BinaryHandle(this, this.entctx, BINARY_SLOTS, "");
  }
` : ''}${0 < named.length ? `
  public ${handle}.BinaryHandle binary(String slot) {
    return new ${handle}.BinaryHandle(this, this.entctx, BINARY_SLOTS, slot);
  }
` : ''}`

  // An upload session's send(), token() and resume(), through the feature.
  const session = entitySession(entity)
  const delegate = javapackage + '.core.BinaryDelegate'
  const sessionDriver = null == session ? '' : `  private static final Map<String, Object> BINARY_SESSION = Map.of(
${Object.entries(session).map(([k, v]: [string, any]) => '      ' + str(k) + ', ' + str(v)).join(',\n')});

  // An upload session: send() moves a whole source through the entity's own
  // operations, from the offset the server holds.
  public ${cls} send(Object source) {
    return send(source, null, null);
  }

  public ${cls} send(Object source, Map<String, Object> opts, Map<String, Object> ctrl) {
    binarySession().send(source, opts, ctrl);
    return this;
  }

  // What resumes this session in another process: plain data, and a capability.
  public Map<String, Object> token() {
    return binarySession().token();
  }

  public ${cls} resume(Object token) {
    return (${cls}) binarySession().resume(token);
  }

  private ${delegate}.Session binarySession() {
    ${delegate} feature = this.client.binaryFeature();
    if (feature == null) {
      throw this.entctx.makeError("binary_feature_inactive", ${str('Entity "' + entity.name +
    '" is an upload session: send(), token() and resume() need the binary feature.')});
    }
    return feature.session(this, this.entctx, BINARY_SESSION);
  }
`

  Folder({ name: 'entity' }, () => {

    File({ name: cls + '.' + target.ext }, () => {

      const opnames = Object.keys(entity.op || {})

      const opfrags =
        (['load', 'list', 'create', 'update', 'patch', 'remove']
          .reduce((a: any, opname: string) =>
          (a['// #' + camelify(opname) + 'Op'] =
            !opnames.includes(opname) ?
              ({ indent }: any) => {
                Content({ indent }, `  @Override
  public Object ${opname}(Map<String, Object> req, Map<String, Object> ctrl) {
    throw Helpers.unsupportedOp("${opname}", this.name);
  }
`)
              } :
              ({ indent }: any) => {
                EntityOperation({ ff, opname, indent, entity, entrep, javapackage, cls })
              }, a), {}))

      Fragment({
        from: ff + 'Entity.fragment.java',
        replace: {
          ...entrep,
          JAVAPACKAGE: javapackage,
          ProjectName: model.const.Name,
          EntityName: entity.Name,
          entityname: entity.name,

          // Class tokens are decoupled from the EntityName data-type token
          // so the class can be renamed independently.
          EntyClass: cls,

          '// #BinarySlot': ({ indent }: any) =>
            '' === binarySlot ? undefined : Content({ indent }, binarySlot),

          '// #SessionDriver': ({ indent }: any) =>
            '' === sessionDriver ? undefined : Content({ indent }, sessionDriver),

          'extends EntityBase {': '' === sessionDriver ? 'extends EntityBase {' :
            'extends EntityBase implements ' + delegate + '.SessionEntity {',

          '#Entity-Hook': ({ name, indent }: any) =>
            Content({ indent }, `utility.featureHook.apply(ctx, "${name}");`),

          ...opfrags,
        }
      })

    })
  })
})



export {
  Entity
}
