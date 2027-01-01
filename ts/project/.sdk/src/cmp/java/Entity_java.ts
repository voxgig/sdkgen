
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


const str = (v: any) => null == v ? 'null' : JSON.stringify(v)


// The operations that hand out links to a slot's bytes, by direction.
function slotLinks(link: any, handle: string): string {
  const defs = Object.keys(link).sort().map((way) => '          ' + str(way) + ', new ' + handle + '.LinkDef(' +
    [str(link[way].op), str(link[way].action), 'java.util.List.of(' + (link[way].session ?? []).map(str).join(', ') + ')']
      .join(', ') + ')')
  return 'Map.of(\n' + defs.join(',\n') + ')'
}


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
  const slotOptions = linkedSlotOptions(model, target)
  const slots = entitySlots(entity, slotOptions)
  const handle = javapackage + '.utility.codec.HandleCodec'
  const named = slots.filter((slot: any) => '' !== slot.name)
  const binarySlot = 0 === slots.length ? '' : `  // An entity's bytes never enter its data: they are reached by slot.
${named.map((slot: any) => '  public static final String BINARY_' +
    slot.name.replace(/[^A-Za-z0-9]+/g, '_').toUpperCase() + ' = ' + str(slot.name) + ';\n').join('')}
  private static final Map<String, ${handle}.SlotDef> BINARY_SLOTS = Map.ofEntries(
${slots.map((slot: any) => '      Map.entry(' + str(slot.name) + ', new ' + handle + '.SlotDef(' +
    [slot.action, slot.read, slot.write].map(str).join(', ') + (null == (slot.max ?? slot.link) ? '' :
      ', ' + (null == slot.max ? 'null' : slot.max + 'L') + ', ' +
      (null == slot.link ? 'Map.of()' : slotLinks(slot.link, handle))) + '))').join(',\n')});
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
  const session = entitySession(entity, slotOptions)
  const parts = 'parts' === session?.dialect
  const classOf = (op: any) => entityClassName({ name: op.entity, Name: op.accessor }, entityColl)
  // The class of the record that completes an upload in parts, which send() answers.
  const answers = null != session && 'complete' in session ? session.complete : undefined
  const sentCls = null == answers?.entity ? cls : classOf(answers)
  // The other entities whose operations the upload runs.
  const others = Object.fromEntries((null == session || !('part' in session) ? [] :
    [session.part, session.complete, session.held]).filter((op) => null != op?.entity)
    .map((op: any) => [op.entity, classOf(op)]))
  const delegate = javapackage + '.core.BinaryDelegate'
  const sessionDriver = null == session ? '' : `  private static final Map<String, Object> BINARY_SESSION = Map.of(
${Object.entries(parts ? { dialect: session.dialect } : session)
    .map(([k, v]: [string, any]) => '      ' + str(k) + ', ' + str(v)).join(',\n')});

${parts ?
`  // An upload in parts: send() moves a whole source in numbered parts, each by an
  // operation of the API, and then completes the upload.` :
`  // An upload session: send() moves a whole source through the entity's own
  // operations, from the offset the server holds.`}
  public ${sentCls} send(Object source) {
    return send(source, null, null);
  }

  public ${sentCls} send(Object source, Map<String, Object> opts, Map<String, Object> ctrl) {
    return (${sentCls}) binarySession().send(source, opts, ctrl);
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
${0 === Object.keys(others).length ? '' : `
  // A new instance of an entity whose operation the upload runs.
  @Override
  public ${javapackage}.core.SdkEntity sessionEntity(String name) {
    switch (name) {
${Object.keys(others).sort().map((name) => '      case ' + str(name) + ': return new ' + others[name] +
    '(this.client, null);\n').join('')}      default: return null;
    }
  }
`}`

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
