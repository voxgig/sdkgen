


import {
  cmp, each, names,
  File, Content,
} from '@voxgig/sdkgen'

import { canonToType, opTypeName, opTypeShape, warnEntityTypeCollisions , deriveEntityNames, entityCollection, entityMatchItems, entityMatchOpen } from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'

import { LANG, pyMatchTypeName, pyTypeName } from './Language_py'


// Python keywords, which cannot be class-syntax TypedDict field names.
const PY_KEYWORDS = new Set([
  'False', 'None', 'True', 'and', 'as', 'assert', 'async', 'await', 'break',
  'class', 'continue', 'def', 'del', 'elif', 'else', 'except', 'finally',
  'for', 'from', 'global', 'if', 'import', 'in', 'is', 'lambda', 'nonlocal',
  'not', 'or', 'pass', 'raise', 'return', 'try', 'while', 'with', 'yield',
])


function pyIdent(name: string): boolean {
  return /^[A-Za-z_][A-Za-z0-9_]*$/.test(name) && !PY_KEYWORDS.has(name)
}


const SOURCE = 'BinarySourceBase'

const FILE = 'IO[bytes]'


// A raw body may be a file object as well, which a part of a multipart body may not.
function pyType(it: any): string {
  return it.pytype ?? ('$body' !== it.name ? canonToType(it.type, LANG) :
    canonToType('`$BINARY`', LANG) + ' | ' + FILE)
}


// What match_get returns: a record field, a path parameter or what else a binary
// handle's endpoint takes, each optional. A name of differing types is Any.
function matchItems(ent: any): any[] {
  return entityMatchItems(ent).map((it: any) => {
    const types = [...new Set(it.types.map((type: any) => pyType({ name: it.name, type })))]
    return { name: it.name, optional: true, pytype: 1 === types.length ? types[0] : 'Any' }
  })
}


function inTypes(ent: any, type: string): boolean {
  return [...matchItems(ent), ...['create', 'update', 'patch'].flatMap((opname: string) =>
    opTypeShape(ent, opname).items)].some((it: any) => pyType(it).includes(type))
}


function emitTypedDict(typeName: string, items: any[], log?: any): void {
  const named = items.filter((it: any) => it && null != it.name)

  const required = named.filter((it: any) => !it.optional)
  const optional = named.filter((it: any) => it.optional)

  const field = (it: any) => `    ${it.name}: ${pyType(it)}
`

  if (0 === named.length) {
    Content(`class ${typeName}(TypedDict):
    pass
`)
    return
  }

  // A keyword, or a name that is not an identifier, has no class-syntax
  // form. The functional form takes any string as a key, so the whole type
  // takes that form; a mixed one inherits a required and an optional half.
  if (named.some((it: any) => !pyIdent(it.name))) {
    const entry = (it: any) => `    ${JSON.stringify(it.name)}: ${pyType(it)},
`
    const dict = (name: string, its: any[], total: boolean) =>
      `${name} = TypedDict('${name}', {
` + its.map(entry).join('') + `}${total ? '' : ', total=False'})
`

    if (0 === required.length || 0 === optional.length) {
      Content(dict(typeName, named, 0 === optional.length))
      return
    }

    Content(dict(typeName + 'Required', required, true))
    Content(`
`)
    Content(dict(typeName + 'Optional', optional, false))
    Content(`

class ${typeName}(${typeName}Required, ${typeName}Optional):
    pass
`)
    return
  }

  if (0 === required.length) {
    Content(`class ${typeName}(TypedDict, total=False):
`)
    optional.forEach((it: any) => Content(field(it)))
    return
  }

  if (0 === optional.length) {
    Content(`class ${typeName}(TypedDict):
`)
    required.forEach((it: any) => Content(field(it)))
    return
  }

  Content(`class ${typeName}Required(TypedDict):
`)
  required.forEach((it: any) => Content(field(it)))
  Content(`

class ${typeName}(${typeName}Required, total=False):
`)
  optional.forEach((it: any) => Content(field(it)))
}


function openType(typeName: string, body: string): string {
  return `# The API's definition names no field of ${body}, so a call may give any.
${typeName} = dict[str, Any]
`
}


const EntityTypes = cmp(function EntityTypes(props: any) {
  const { model, log } = props.ctx$
  const target = props.target || {}
  const ext = target.ext || LANG.name

  const entity = getModelPath(model, `main.${KIT}.entity`, { only_active: false, required: false })
  // Every entity, active or not: a Root scaffolded before create-sdkgen
  // filtered on `active` still generates class files for inactive entities,
  // and a project keeps its Root until it re-scaffolds. Filter on `name`
  // (always present), not `active`.
  const entityList = deriveEntityNames(entity)
  // Derive the PascalCase Name up-front — it is set LAZILY by names(), so an
  // entity not yet named (e.g. a fieldless placeholder) would otherwise read
  // `Name = undefined` below. Parity with the go emitter's fix.

  warnEntityTypeCollisions(entity, log, LANG)

  File({ name: model.const.Name.toLowerCase() + '_types.' + ext }, () => {

    Content(`# Typed models for the ${model.const.Name} SDK.
#
# GENERATED from the API model: main.${KIT}.entity.<e>.fields{} and per-op
# params (op.<name>.points[].g.params[]). Field/param types come from the
# canonical type sentinels via @voxgig/sdkgen canonToType (source of truth:
# @voxgig/apidef VALID_CANON). Do not edit by hand.
#
# These are TypedDicts, not dataclasses: the SDK ops return/accept plain dicts
# at runtime, and a TypedDict IS a dict shape, so the types match the runtime.
# Optional (req:false) keys are modelled as TypedDict key-optionality
# (total=False), split into a required base + total=False subclass when a type
# has both required and optional keys.

from __future__ import annotations

from typing import TypedDict, Any${entityList.some((ent: any) => inTypes(ent, FILE)) ? ', IO' : ''}
${entityList.some((ent: any) => inTypes(ent, SOURCE)) ? `
from ${model.const.Name.toLowerCase()}_sdk.core.binary_source import ${SOURCE}
` : ''}`)

    entityList.forEach((ent: any) => {
      const Name = ent.Name
      const fields = (ent.fields ? each(ent.fields) : [])
        .filter((f: any) => f.a !== false)

      Content(`

`)
      emitTypedDict(pyTypeName(ent, entityCollection(model)), fields.map((f: any) => ({
        name: f.n, type: f.t, optional: false === f.r,
      })), log)

      const ops = ent.op || {}
      ;['load', 'list', 'create', 'update', 'patch', 'remove'].forEach((opname: string) => {
        if (null == ops[opname]) {
          return
        }

        const typeName = opTypeName(Name, opname)
        const { items, open } = opTypeShape(ent, opname)

        Content(`

`)
        if (open) {
          Content(openType(typeName, 'the body'))
          return
        }
        emitTypedDict(typeName, items, log)
      })

      Content(`

`)
      const matchName = pyMatchTypeName(ent, entityCollection(model))
      if (entityMatchOpen(ent)) {
        Content(openType(matchName, 'a body that a binary handle sends'))
        return
      }
      emitTypedDict(matchName, matchItems(ent), log)
    })
  })
})


export {
  EntityTypes,
}
