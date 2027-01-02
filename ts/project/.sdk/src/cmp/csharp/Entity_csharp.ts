
import * as Path from 'node:path'

import {
  cmp, camelify, names,
  Content, File, Folder, Fragment,
  entityClassName, entityCollection, entitySlots, linkedSlotOptions, entitySession,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath
} from '@voxgig/apidef'

import { EntityOperation } from './EntityOperation_csharp'


const Entity = cmp(function Entity(props: any) {
  const { model, stdrep } = props.ctx$
  const { target, entity } = props

  // Collision-free entity CLASS name (see entityClassName): normally
  // `<Name>Entity`, but disambiguated when it would clash with another
  // entity's data-type name.
  const entityColl = entityCollection(model)
  const cls = entityClassName(entity, entityColl)

  const entrep = {
    ...stdrep,
  }

  names(entrep, entity.Name, 'EntityName')

  const ff = Path.normalize(__dirname + '/../../../src/cmp/csharp/fragment/')

  const slotOptions = linkedSlotOptions(model, target)
  const binarySlot = binarySlotSource(model.const.Name, cls, entitySlots(entity, slotOptions))
  const session = entitySession(entity, slotOptions)

  Folder({ name: 'entity' }, () => {

    File({ name: cls + '.' + target.ext }, () => {

      const opnames = Object.keys(entity.op || {})

      // For each CRUD op: if the spec defines it, splice in the real
      // implementation (an override). Otherwise leave the base-class
      // virtual, which throws UnsupportedOp at runtime.
      const opfrags =
        (['load', 'list', 'create', 'update', 'patch', 'remove']
          .reduce((a: any, opname: string) =>
          (a['#' + camelify(opname) + 'Op'] =
            !opnames.includes(opname) ?
              ({ indent }: any) => {
                Content({ indent },
                  `// (${opname} not defined by this API - base class throws UnsupportedOp)
`)
              } :
              ({ indent }: any) => {
                EntityOperation({ ff, opname, indent, entity, entrep, cls })
              }, a), {}))

      Fragment({
        from: ff + 'Entity.fragment.cs',
        replace: {
          ...entrep,
          ProjectNameSdk: model.const.Name + 'Sdk',
          ProjectName: model.const.Name,
          EntityName: entity.Name,
          entityname: entity.name,

          // Class/constructor tokens are decoupled from the EntityName
          // data-type token so the class can be renamed independently.
          EntyClass: cls,

          '#BinarySlot': ({ indent }: any) => null == binarySlot ? undefined :
            Content({ indent }, binarySlot),

          '#SessionMarker': ({ indent }: any) => null == session ? undefined :
            Content({ indent }, `, IBinarySession
`),

          '#SessionDriver': ({ indent }: any) => null == session ? undefined :
            Content({ indent }, sessionDriver(model.const.Name, entity, session, cls, entityColl)),

          ...opfrags,
        }
      })

    })
  })
})



// An upload session: the entity's own Send(), Token() and Resume(), each the
// binary feature's, which a session entity reaches through IBinarySession.
function sessionDriver(Name: string, entity: any, session: any, cls: string, entityColl: any): string {
  const lit = (v: any) => JSON.stringify(String(v))
  const inactive = 'Entity "' + entity.name + '" is an upload session: Send(), Token() and Resume() ' +
    'need the binary feature.'
  const parts = 'parts' === session.dialect
  const classOf = (op: any) => entityClassName({ name: op.entity, Name: op.accessor }, entityColl)
  // The class of the record that completes an upload in parts, which Send() answers.
  const sentCls = null == session.complete?.entity ? cls : classOf(session.complete)
  // The other entities whose operations the upload runs.
  const others = Object.fromEntries([session.part, session.complete, session.held]
    .filter((op) => null != op?.entity).map((op: any) => [op.entity, classOf(op)]))
  return `private static readonly BinarySessionDef BinarySession =
    new(${(parts ? [session.dialect] : [session.dialect, session.append, session.offset]).map(lit).join(', ')});

${parts ?
`// An upload in parts: Send() moves a whole source in numbered parts, each by an
// operation of the API, and then completes the upload.` :
`// Moves a whole source through the entity's own operations, from the offset
// the server holds; resolves to the entity.`}
public ${sentCls} Send(object? source, Dictionary<string, object?>? opts = null,
    Dictionary<string, object?>? ctrl = null)
{
    return (${sentCls})SessionDriver().Send(source, opts, ctrl);
}

// What resumes this session in another process: plain data, and a capability.
public Dictionary<string, object?> Token()
{
    return SessionDriver().Token();
}

public ${cls} Resume(object? token)
{
    return (${cls})SessionDriver().Resume(token);
}

IEntity IBinarySession.Send(object? source, Dictionary<string, object?>? opts,
    Dictionary<string, object?>? ctrl) => Send(source, opts, ctrl);

IEntity IBinarySession.Resume(object? token) => Resume(token);
${0 === Object.keys(others).length ? '' : `
${Name}EntityBase? IBinarySession.SessionEntity(string name) => name switch
{
${Object.keys(others).sort().map((name) => '    ' + lit(name) + ' => new ' + others[name] + '(client),\n').join('')}    _ => null,
};
`}
private IBinarySessionDriver SessionDriver()
{
    return client._binary?.Session(this, BinarySession) ??
        throw entctx.MakeError("binary_feature_inactive", ${lit(inactive)});
}
`
}


// A slot name as a constant identifier: its alphanumeric runs, capitalised.
function slotConst(name: string, taken: string[]): string {
  const base = name.split(/[^A-Za-z0-9]+/).filter((p) => '' !== p)
    .map((p) => p.charAt(0).toUpperCase() + p.slice(1)).join('')
  const ident = /^[0-9]/.test(base) ? 'Slot' + base : '' === base ? 'Slot' : base
  let out = ident
  for (let i = 2; taken.includes(out); i++) out = ident + i
  taken.push(out)
  return out
}


// Each named slot's constant in the entity's BinarySlot class.
function slotConsts(slots: any[]): Record<string, string> {
  const taken: string[] = []
  const out: Record<string, string> = {}
  for (const slot of slots) {
    if ('' !== slot.name) {
      out[slot.name] = slotConst(slot.name, taken)
    }
  }
  return out
}


// The entity's binary slots, by name; "" is its own bytes, reached with no name.
function binarySlotSource(Name: string, cls: string, slots: any[]): string | undefined {
  if (0 === slots.length) return undefined

  const lit = (v: any) => null == v ? 'null' : JSON.stringify(String(v))
  const links = (link: any) => `new Dictionary<string, ${Name}BinaryLink>
            {
${Object.keys(link).sort().map((way) => `                [${lit(way)}] = new(` +
    [lit(link[way].op), lit(link[way].action), ...(null == link[way].session ? [] :
      ['new[] { ' + link[way].session.map(lit).join(', ') + ' }'])].join(', ') + '),').join('\n')}
            }`
  const table = slots.map((slot: any) => `        [${lit(slot.name)}] = new ${Name}BinarySlot(` +
    `${lit(slot.action)}, ${lit(slot.read)}, ${lit(slot.write)})` +
    (null == (slot.max ?? slot.link) ? '' : `
        {
${null == slot.max ? '' : `            Max = ${slot.max},\n`}${null == slot.link ? '' : `            Link = ${links(slot.link)},\n`}        }`) +
    ',').join('\n')

  const named = slots.map((slot: any) => slot.name).filter((name: string) => '' !== name)
  const idents = slotConsts(slots)
  const consts = named.map((name: string) =>
    `    public const string ${idents[name]} = ${lit(name)};`).join('\n')

  const param = 0 === named.length ? '' :
    named.length < slots.length ? 'string? slot = null' : 'string slot'

  return `public static class BinarySlot
{
${consts}
}

private static readonly IReadOnlyDictionary<string, ${Name}BinarySlot> BinarySlots =
    new Dictionary<string, ${Name}BinarySlot>
    {
${table}
    };

// An entity's bytes never enter its data: they are reached by slot.
public ${Name}BinaryHandle<${cls}> Binary(${param})
{
    return new ${Name}BinaryHandle<${cls}>(this, entctx, BinarySlots${'' === param ? '' : ', slot'});
}
`.replace(/^public static class BinarySlot\n\{\n\n\}\n\n/, '')
}


export {
  Entity,
  slotConsts,
}
