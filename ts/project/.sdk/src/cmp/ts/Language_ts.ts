
import type { Language, OptionPairs } from '@voxgig/sdkgen'

import { deriveEntityNames, matchTypeNames, opTypeName, opTypeShape, typeNames } from '@voxgig/sdkgen'


const RESERVED = new Set<string>([
  'break', 'case', 'catch', 'class', 'const', 'continue', 'debugger',
  'default', 'delete', 'do', 'else', 'enum', 'export', 'extends', 'false',
  'finally', 'for', 'function', 'if', 'import', 'in', 'instanceof', 'new',
  'null', 'return', 'super', 'switch', 'this', 'throw', 'true', 'try',
  'typeof', 'var', 'void', 'while', 'with', 'yield',
  'await', 'implements', 'interface', 'let', 'package', 'private',
  'protected', 'public', 'static',
  // Not keywords, but strict mode forbids binding them.
  'arguments', 'eval',
])


const JS_IDENT = /^[A-Za-z_$][A-Za-z0-9_$]*$/


function jsProp(obj: string, name: string): string {
  return JS_IDENT.test(name) ? `${obj}.${name}` : `${obj}[${JSON.stringify(name)}]`
}


// As `jsProp`, but optional-chained: `obj?.name` / `obj?.["3ds_session_id"]`.
function jsOptProp(obj: string, name: string): string {
  return JS_IDENT.test(name) ? `${obj}?.${name}` : `${obj}?.[${JSON.stringify(name)}]`
}


// A safe JS/TS OBJECT-LITERAL key for a spec-derived field name: bare when
// the name is a valid identifier, single-quoted otherwise. `{ 3ds_session_id:
// 1 }` is a syntax error (TS1351) — doc examples must quote such keys. A bare
// or quoted `__proto__` sets the prototype, so it is computed.
function jsKey(name: string): string {
  if ('__proto__' === name) return `['__proto__']`
  return JS_IDENT.test(name) ? name : jsQuote(name)
}


function jsQuote(s: string): string {
  return "'" + JSON.stringify(s).slice(1, -1).replace(/\\"/g, '"').replace(/'/g, "\\'") + "'"
}


// With an indent, one key per line, each note a comment on the line before it.
function jsObject(pairs: OptionPairs, indent?: string, step: string = '  '): string {
  if (null == indent) {
    return 0 === pairs.length ? '{}' : '{ ' + pairs.map(([k, v]) =>
      jsKey(k) + ': ' + (Array.isArray(v) ? jsObject(v) : v)).join(', ') + ' }'
  }
  const inner = indent + step
  return '{' + pairs.map(([k, v, note]) => (null == note ? '' : '\n' + inner + '// ' + note) +
    '\n' + inner + jsKey(k) + ': ' + (Array.isArray(v) ? jsObject(v, inner, step) : v) + ',')
    .join('') + '\n' + indent + '}'
}


const TS_RESERVED_TYPES = new Set<string>([
  'Record', 'Partial', 'Required', 'Readonly', 'Pick', 'Omit', 'Exclude',
  'Extract', 'NonNullable', 'Parameters', 'ReturnType', 'InstanceType',
  'Awaited', 'ConstructorParameters',
  'Array', 'Object', 'Map', 'Set', 'WeakMap', 'WeakSet', 'Date', 'Error',
  'Function', 'Promise', 'RegExp', 'String', 'Number', 'Boolean', 'Symbol',
  'ArrayBuffer', 'Proxy', 'Reflect', 'JSON', 'Math',
])


function isTsReservedType(Name: string): boolean {
  return TS_RESERVED_TYPES.has(Name)
}


const TS_SDK_TYPES = new Set<string>([
  'Context', 'Control', 'Operation',
])


function isTsSdkType(Name: string): boolean {
  return TS_SDK_TYPES.has(Name)
}


// Unchanged, unless it shadows a TS/JS global or an SDK type the entity file
// imports, in which case `Type` is appended. Only for the bare entity data type.
function tsSafeTypeName(Name: string): string {
  return isTsReservedType(Name) || isTsSdkType(Name) ? Name + 'Type' : Name
}


function tsTypeName(ent: any, entityColl: any): string {
  return typeNames(entityColl, 'ts', (N) => isTsReservedType(N) || isTsSdkType(N))[ent?.Name] ??
    tsSafeTypeName(ent?.Name)
}


function tsMatchTypeName(ent: any, entityColl: any): string {
  return matchTypeNames(entityColl, 'ts', { typeName: tsTypeName })[ent?.name] ?? ent?.Name + 'Match'
}


// What a call that selects an action of `opname` takes: only an entity's own
// type can end as this name does.
function tsActionTypeName(ent: any, opname: string, entityColl: any): string {
  const held = deriveEntityNames(entityColl).map((e: any) => tsTypeName(e, entityColl))
  const name = opTypeName(ent.Name, opname).replace(/(?:Data|Match)$/, 'Action')
  let safe = name
  for (let n = 2; held.includes(safe); n++) {
    safe = name + n
  }
  return safe
}


// The types an operation's argument takes: the plain call's, and its actions'
// where the plain call may ask for more than they do.
function tsRequestTypes(ent: any, opname: string, entityColl: any): string[] {
  return [opTypeName(ent.Name, opname), ...(0 < opTypeShape(ent, opname).actions.length ?
    [tsActionTypeName(ent, opname, entityColl)] : [])]
}


const LANG: Language = {
  name: 'ts',

  type: {
    canon: {
      STRING: 'string',
      INTEGER: 'number',
      NUMBER: 'number',
      BOOLEAN: 'boolean',
      NULL: 'null',
      ARRAY: 'any[]',
      OBJECT: 'Record<string, any>',
      ANY: 'any',
      BINARY: 'Uint8Array | ArrayBuffer | globalThis.Blob | BinarySourceBase | string',
    },
    any: 'any',
    union: ' | ',
  },

  string: {
    dollar: '\\u0024',
    literal: jsQuote,
  },

  value: {
    map: (pairs) => jsObject(pairs),
  },

  reserved: RESERVED,
  globals: ['console', 'process', 'globalThis'],

  example: {
    nul: 'null',
    pair: (name, value) => `${jsKey(name)}: ${value}`,
    bind: (call) => (call.isVoid ? 'await ' : `const ${call.resultVar} = await `) + call.expr,
  },

  fence: 'ts',
  rank: 10,

  package: {
    name: (x) => `@${x.origin}/${x.base}`,
    install: (name) => `npm install ${name}`,
    main: true,
  },

  sdk: {
    testClient: (Name) => Name + 'SDK.test()',
    recipes: true,
  },

  commands: {
    install: 'npm install',
    viaMake: true,
    buildFirst: false,
  },
}


export {
  LANG,
  jsProp,
  jsOptProp,
  jsKey,
  jsQuote,
  jsObject,
  isTsReservedType,
  isTsSdkType,
  tsSafeTypeName,
  tsTypeName,
  tsMatchTypeName,
  tsActionTypeName,
  tsRequestTypes,
}
