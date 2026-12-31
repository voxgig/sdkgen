
import { deriveEntityNames, opTypeName, opTypeShape } from '@voxgig/sdkgen'
import type { Language, OptionPairs } from '@voxgig/sdkgen'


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


// What a call that selects an action of `opname` takes: only an entity's own
// type can end as this name does.
function jsActionTypeName(ent: any, opname: string, entityColl: any): string {
  const held = deriveEntityNames(entityColl).map((e: any) => e.Name)
  const name = opTypeName(ent.Name, opname).replace(/(?:Data|Match)$/, 'Action')
  let safe = name
  for (let n = 2; held.includes(safe); n++) {
    safe = name + n
  }
  return safe
}


// The types an operation's argument takes: the plain call's, and its actions'
// where the plain call may ask for more than they do.
function jsRequestTypes(ent: any, opname: string, entityColl: any): string[] {
  return [opTypeName(ent.Name, opname), ...(0 < opTypeShape(ent, opname).actions.length ?
    [jsActionTypeName(ent, opname, entityColl)] : [])]
}


const LANG: Language = {
  name: 'js',

  type: {
    canon: {
      STRING: 'string',
      INTEGER: 'number',
      NUMBER: 'number',
      BOOLEAN: 'boolean',
      NULL: 'null',
      ARRAY: 'Array<*>',
      OBJECT: 'Object',
      ANY: '*',
      BINARY: "Uint8Array|ArrayBuffer|globalThis.Blob|" +
        "InstanceType<typeof import('./utility/BinaryUtility').BinarySourceBase>|string",
    },
    any: '*',
    union: '|',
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

  fence: 'js',

  package: {
    name: (x) => `@${x.origin}/${x.base}-js`,
    install: (name) => `npm install ${name}`,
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
  jsActionTypeName,
  jsRequestTypes,
  jsProp,
  jsOptProp,
  jsKey,
  jsQuote,
  jsObject,
}
