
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

  const binarySlot = binarySlotSource(model.const.Name, cls, entitySlots(entity, linkedSlotOptions(model, target)))
  const session = entitySession(entity)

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
            Content({ indent }, sessionDriver(entity, session, cls)),

          ...opfrags,
        }
      })

    })
  })
})



// An upload session: the entity's own Send(), Token() and Resume(), each the
// binary feature's, which a session entity reaches through IBinarySession.
function sessionDriver(entity: any, session: any, cls: string): string {
  const lit = (v: any) => JSON.stringify(String(v))
  const inactive = 'Entity "' + entity.name + '" is an upload session: Send(), Token() and Resume() ' +
    'need the binary feature.'
  return `private static readonly BinarySessionDef BinarySession =
    new(${lit(session.dialect)}, ${lit(session.append)}, ${lit(session.offset)});

// Moves a whole source through the entity's own operations, from the offset
// the server holds; resolves to the entity.
public ${cls} Send(object? source, Dictionary<string, object?>? opts = null,
    Dictionary<string, object?>? ctrl = null)
{
    SessionDriver().Send(source, opts, ctrl);
    return this;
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
  const table = slots.map((slot: any) => `        [${lit(slot.name)}] = new ${Name}BinarySlot(` +
    `${lit(slot.action)}, ${lit(slot.read)}, ${lit(slot.write)}),`).join('\n')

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
