/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */

import { constructorNames, matchTypeNames, safeNames, entityNames, typeNames } from '../helpers/naming'
import { entityClassName } from '../helpers/opShape'
import type { OptionPairs } from '../helpers/optionkey'


const JS_RESERVED = new Set<string>([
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

const GO_RESERVED = new Set<string>([
  'break', 'case', 'chan', 'const', 'continue', 'default', 'defer', 'else',
  'fallthrough', 'for', 'func', 'go', 'goto', 'if', 'import', 'interface',
  'map', 'package', 'range', 'return', 'select', 'struct', 'switch', 'type',
  'var',
])

const RB_RESERVED = new Set<string>([
  'alias', 'and', 'begin', 'break', 'case', 'class', 'def', 'defined?',
  'do', 'else', 'elsif', 'end', 'ensure', 'false', 'for', 'if', 'in',
  'module', 'next', 'nil', 'not', 'or', 'redo', 'rescue', 'retry', 'return',
  'self', 'super', 'then', 'true', 'undef', 'unless', 'until', 'when',
  'while', 'yield', '__FILE__', '__LINE__', '__ENCODING__', 'BEGIN', 'END',
])

const PY_RESERVED = new Set<string>([
  'False', 'None', 'True', 'and', 'as', 'assert', 'async', 'await', 'break',
  'class', 'continue', 'def', 'del', 'elif', 'else', 'except', 'finally',
  'for', 'from', 'global', 'if', 'import', 'in', 'is', 'lambda', 'nonlocal',
  'not', 'or', 'pass', 'raise', 'return', 'try', 'while', 'with', 'yield',
])

// Lua keywords — illegal as a variable name. (`self` is NOT reserved in Lua.)
const LUA_RESERVED = new Set<string>([
  'and', 'break', 'do', 'else', 'elseif', 'end', 'false', 'for', 'function',
  'goto', 'if', 'in', 'local', 'nil', 'not', 'or', 'repeat', 'return',
  'then', 'true', 'until', 'while',
])

const ELIXIR_RESERVED = new Set<string>([
  'after', 'and', 'catch', 'do', 'else', 'end', 'false', 'fn', 'in', 'nil',
  'not', 'or', 'rescue', 'true', 'when',
])

const RESERVED: Record<string, Set<string>> = {
  ts: JS_RESERVED,
  js: JS_RESERVED,
  go: GO_RESERVED,
  rb: RB_RESERVED,
  py: PY_RESERVED,
  lua: LUA_RESERVED,
  elixir: ELIXIR_RESERVED,
}


const RB_CORE_CONSTANTS = new Set<string>([
  'Array', 'Binding', 'Class', 'Comparable', 'Complex', 'Data', 'Dir',
  'Encoding', 'Enumerator', 'Exception', 'Fiber', 'File', 'Float', 'Hash',
  'IO', 'Integer', 'Method', 'Module', 'Mutex', 'Numeric', 'Object', 'Proc',
  'Queue', 'Random', 'Range', 'Rational', 'Regexp', 'Set', 'Signal', 'String',
  'Struct', 'Symbol', 'Thread', 'Time', 'UnboundMethod',
  'Enumerable', 'GC', 'Kernel', 'Marshal', 'Math', 'ObjectSpace', 'Process',
  'Warning',
  'ArgumentError', 'IndexError', 'IOError', 'KeyError', 'NameError',
  'NotImplementedError', 'RangeError', 'RuntimeError', 'StandardError',
  'StopIteration', 'SystemExit', 'TypeError', 'ZeroDivisionError',
  'FalseClass', 'NilClass', 'TrueClass',
])


function isRbCoreConstant(Name: string): boolean {
  return RB_CORE_CONSTANTS.has(Name)
}


const RB_SDK_CONSTANTS = new Set<string>([
  'Helpers', 'Runner', 'Vs',
  'StructRunner', 'StructTestClient', 'StructUtilityTest', 'VoxgigStruct',
  'STRUCT_TEST_JSON_FILE',
  'VoxgigOmni', 'OmniSmokeTest',
  // vendored sekreto and its plugin host — the `secrets` feature's library,
  // shipped only when that feature is selected, but declared at the top
  // level when it is
  'VoxgigSekreto', 'VoxgigPlugin',
  'ConcurrencyTest', 'ConstructionTest', 'ExistsTest', 'FeatureCorpusTest', 'FeatureTest',
  'FileContentTest', 'NetsimTest', 'PipelineTest', 'PrimaryUtilityTest', 'ReadmeExamplesTest',
  'HmacFeatureTest', 'SecretsFeatureTest',
  'TestHookFeature', 'TestInitFeature',
])


// Does `Name` collide with a constant the generated Ruby SDK already declares?
function isRbSdkConstant(Name: string): boolean {
  return RB_SDK_CONSTANTS.has(Name)
}


function rbSafeTypeName(Name: string): string {
  return isRbCoreConstant(Name) || isRbSdkConstant(Name) ? Name + 'Type' : Name
}


const SWIFT_SDK_TYPES = new Set<string>([
  'Context', 'Control', 'Entity', 'Operation', 'ParamDef', 'Point', 'Response',
  'Result', 'SdkConfig', 'SdkSchema', 'Spec', 'Utility',
  'CondenseView', 'Injection', 'Injector', 'JSON', 'JSONParseError', 'Modify',
  'OrderedDictionary', 'Sentinel', 'StructError', 'Value', 'VList', 'VMap',
  'WalkApply',
  'FetcherFunc', 'Formatter', 'NativeCall0', 'NativeRef', 'SystemFetch',
  'ManualRedirectDelegate', 'TlsTrust', 'TrustDelegate',
  'BinaryCall', 'BinaryHandle', 'BinaryPlugin', 'BinaryReadStream',
  'BinarySource', 'BinarySourceBase', 'BinaryTransfers', 'BodyPlan',
  'FedBody', 'HeaderInteger', 'PulledBody', 'TimedReader', 'TransferWatch',
  'CodecEntities',
  'AuditFeature', 'BaseFeature', 'BinaryFeature', 'CacheFeature',
  'ClienttrackFeature',
  'CostBucket', 'CostBudget', 'CostFeature', 'CostPending', 'CostRecord',
  'CostTotal', 'DebugFeature', 'HmacFeature', 'HmacUnhashable',
  'IdempotencyFeature', 'LogFeature',
  'MetricsBucket', 'MetricsFeature', 'NetsimFeature', 'PagingFeature',
  'ProxyFeature', 'RatelimitFeature', 'RbacFeature', 'RetryFeature',
  'SecretsFeature', 'StreamingFeature', 'TelemetryFeature', 'TestFeature',
  'TimeoutFeature', 'ValidateFeature',
])


function isSwiftSdkType(Name: string): boolean {
  return SWIFT_SDK_TYPES.has(Name)
}


function swiftSafeTypeName(Name: string): string {
  return isSwiftSdkType(Name) ? Name + 'Type' : Name
}


const PHP_RESERVED_TYPES = new Set<string>([
  'abstract', 'and', 'array', 'as', 'break', 'callable', 'case', 'catch',
  'class', 'clone', 'const', 'continue', 'declare', 'default', 'do', 'echo',
  'else', 'elseif', 'empty', 'enddeclare', 'endfor', 'endforeach', 'endif',
  'endswitch', 'endwhile', 'enum', 'eval', 'exit', 'extends', 'final',
  'finally', 'fn', 'for', 'foreach', 'function', 'global', 'goto', 'if',
  'implements', 'include', 'include_once', 'instanceof', 'insteadof',
  'interface', 'isset', 'list', 'match', 'namespace', 'new', 'or', 'print',
  'private', 'protected', 'public', 'readonly', 'require', 'require_once',
  'return', 'static', 'switch', 'throw', 'trait', 'try', 'unset', 'use',
  'var', 'while', 'xor', 'yield',
  '__class__', '__dir__', '__file__', '__function__', '__line__',
  '__method__', '__namespace__', '__trait__',
  // reserved as type names / cannot be declared as a class
  'bool', 'false', 'float', 'int', 'iterable', 'mixed', 'never', 'null',
  'numeric', 'object', 'parent', 'resource', 'self', 'string', 'true', 'void',
])


function isPhpReservedType(Name: string): boolean {
  return PHP_RESERVED_TYPES.has(String(Name).toLowerCase())
}


const PHP_SDK_CLASSES = new Set<string>([
  'cleantest', 'constructiontest', 'existstest', 'featurecorpustest', 'featuretest',
  'filecontenttest',
  'netsimtest',
  'omnismoketest', 'pipelinetest', 'primaryutilitytest',
  'readmeexamplestest', 'structutilitytest',
  'ftclient', 'ftclock', 'ftctrl', 'ftentity', 'ftharness', 'ftrecorder',
  'plclient', 'plentity', 'plentityitem',
])


function isPhpSdkClass(Name: string): boolean {
  return PHP_SDK_CLASSES.has(String(Name).toLowerCase())
}


function phpSafeTypeName(Name: string): string {
  return isPhpReservedType(Name) || isPhpSdkClass(Name) ? Name + 'Type' : Name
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


// A collision-free TS type name for a generated type: unchanged, unless it
// shadows a TS/JS global or an SDK type the entity file imports, in which case
// `Type` is appended (`Record` -> `RecordType`). Mirrors swiftSafeTypeName and,
// like it, applies ONLY to the bare entity data type.
function tsSafeTypeName(Name: string): string {
  return isTsReservedType(Name) || isTsSdkType(Name) ? Name + 'Type' : Name
}


// Erlang's zero-arity built-ins (`erl_internal:is_type/2`), Elixir's own, and
// `record`, which compiles only with a warning that it overrides the built-in.
const ELIXIR_BUILTIN_TYPES = new Set<string>([
  'any', 'arity', 'atom', 'binary', 'bitstring', 'bool', 'boolean', 'byte',
  'char', 'charlist', 'dynamic', 'float', 'function', 'identifier', 'integer',
  'iodata', 'iolist', 'keyword', 'list', 'map', 'maybe_improper_list', 'mfa',
  'module', 'neg_integer', 'nil', 'no_return', 'node', 'non_neg_integer',
  'none', 'nonempty_binary', 'nonempty_bitstring', 'nonempty_charlist',
  'nonempty_list', 'nonempty_maybe_improper_list', 'nonempty_string',
  'number', 'pid', 'port', 'pos_integer', 'record', 'reference', 'string',
  'struct', 'term', 'timeout', 'tuple', 'var',
])


function isElixirReservedType(name: string): boolean {
  return ELIXIR_BUILTIN_TYPES.has(name) || ELIXIR_RESERVED.has(name)
}


// As tsSafeTypeName, for the bare entity type alone.
function elixirSafeTypeName(name: string): string {
  return isElixirReservedType(name) ? name + '_type' : name
}


const _elixirTypeNames = new WeakMap<object, Record<string, string>>()

// The bare type each entity declares in the one types module: a safe name
// another entity already holds (`mfa` beside `mfa_type`) takes the lowest
// free number from 2.
function elixirTypeNames(entityColl: any): Record<string, string> {
  const cached = _elixirTypeNames.get(entityColl)
  if (null != cached) {
    return cached
  }

  const all = entityNames(entityColl)
  const out = safeNames(all, all.filter((n) => !isElixirReservedType(n)),
    isElixirReservedType, '_type')

  if (null != entityColl && 'object' === typeof entityColl) {
    _elixirTypeNames.set(entityColl, out)
  }
  return out
}


function elixirTypeName(ent: any, entityColl: any): string {
  return elixirTypeNames(entityColl)[ent?.name] ?? elixirSafeTypeName(ent?.name)
}


const _elixirAccessors = new WeakMap<object, Record<string, string>>()

// The function the main module gives an entity (`Demo.widget(client)`). A
// reserved word does not parse as one, so it takes `_entity`, numbered when
// another entity already has that name.
function elixirAccessorNames(entityColl: any): Record<string, string> {
  const cached = _elixirAccessors.get(entityColl)
  if (null != cached) {
    return cached
  }

  const all = entityNames(entityColl)
  const reserved = (name: string) => ELIXIR_RESERVED.has(name)
  const out = safeNames(all, all.filter((n) => !reserved(n)), reserved, '_entity')

  if (null != entityColl && 'object' === typeof entityColl) {
    _elixirAccessors.set(entityColl, out)
  }
  return out
}


function elixirAccessor(ent: any, entityColl: any): string {
  return elixirAccessorNames(entityColl)[ent?.name] ?? ent?.name
}


function tsTypeName(ent: any, entityColl: any): string {
  return typeNames(entityColl, 'ts', (N) => isTsReservedType(N) || isTsSdkType(N))[ent?.Name] ??
    tsSafeTypeName(ent?.Name)
}


function rbTypeName(ent: any, entityColl: any): string {
  return typeNames(entityColl, 'rb', (N) => isRbCoreConstant(N) || isRbSdkConstant(N))[ent?.Name] ??
    rbSafeTypeName(ent?.Name)
}


// PHP compares class names ignoring case.
function phpTypeName(ent: any, entityColl: any): string {
  return typeNames(entityColl, 'php', (N) => isPhpReservedType(N) || isPhpSdkClass(N), true)[ent?.Name] ??
    phpSafeTypeName(ent?.Name)
}


function swiftTypeName(ent: any, entityColl: any): string {
  return typeNames(entityColl, 'swift', isSwiftSdkType)[ent?.Name] ?? swiftSafeTypeName(ent?.Name)
}


const PHP_SDK_METHODS = new Set([
  'binary', 'construct', '__construct', 'direct', 'get_root_ctx',
  'get_utility', 'graphql', 'op_allowed', 'op_denied', 'options_map',
  'prepare', 'raw_request', 'test',
])

function phpEntityAccessor(Name: string): string {
  return PHP_SDK_METHODS.has(String(Name).toLowerCase()) ? Name + '_' : Name
}


const EXAMPLE_GLOBALS: Record<string, string[]> = {
  ts: ['console', 'process', 'globalThis'],
  js: ['console', 'process', 'globalThis'],
  py: ['print'],
  rb: ['puts'],
  lua: ['print'],
  go: ['fmt'],
}


const KEBAB_VARS = new Set(['clojure'])
const SNAKE_VARS = new Set(['py', 'rb', 'php', 'perl', 'lua', 'elixir', 'rust', 'c', 'cpp', 'zig', 'ocaml'])

const JS_IDENT = /^[A-Za-z_$][A-Za-z0-9_$]*$/


function jsProp(obj: string, name: string): string {
  return JS_IDENT.test(name) ? `${obj}.${name}` : `${obj}[${JSON.stringify(name)}]`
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


const LUA_IDENT = /^[A-Za-z_][A-Za-z0-9_]*$/


function luaKey(name: string): string {
  return LUA_IDENT.test(name) && !LUA_RESERVED.has(name) ? name : `[${luaString(name)}]`
}


function luaString(s: string): string {
  return `"${String(s).replace(/[\\"]/g, '\\$&').replace(/\n/g, '\\n').replace(/\r/g, '\\r')}"`
}


// As `jsProp`, but optional-chained: `obj?.name` / `obj?.["3ds_session_id"]`.
function jsOptProp(obj: string, name: string): string {
  return JS_IDENT.test(name) ? `${obj}?.${name}` : `${obj}?.[${JSON.stringify(name)}]`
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


function tsMatchTypeName(ent: any, entityColl: any): string {
  return matchTypeNames(entityColl, 'ts', { typeName: tsTypeName })[ent?.name] ?? ent?.Name + 'Match'
}


// Go declares each constructor in the entity package beside every type.
function goConstructorNames(entityColl: any): Record<string, string> {
  return constructorNames(entityColl, 'go', (cls: string) => 'New' + cls)
}


function goConstructorName(ent: any, entityColl: any): string {
  if (null == ent) {
    return ''
  }
  return goConstructorNames(entityColl)[ent.name] || ('New' + entityClassName(ent, entityColl))
}


function goMatchTypeName(ent: any, entityColl: any): string {
  const held = (coll: any) => Object.values(goConstructorNames(coll))
  return matchTypeNames(entityColl, 'go', { held })[ent?.name] ?? ent?.Name + 'Match'
}


function pyMatchTypeName(ent: any, entityColl: any): string {
  return matchTypeNames(entityColl, 'py')[ent?.name] ?? ent?.Name + 'Match'
}


export {
  RESERVED,
  EXAMPLE_GLOBALS,
  KEBAB_VARS,
  SNAKE_VARS,
  phpEntityAccessor,
  isRbCoreConstant,
  isRbSdkConstant,
  rbSafeTypeName,
  isSwiftSdkType,
  swiftSafeTypeName,
  isPhpReservedType,
  isPhpSdkClass,
  phpSafeTypeName,
  isTsReservedType,
  isTsSdkType,
  tsSafeTypeName,
  isElixirReservedType,
  elixirSafeTypeName,
  elixirTypeNames,
  elixirTypeName,
  elixirAccessorNames,
  elixirAccessor,
  tsTypeName,
  tsMatchTypeName,
  goConstructorName,
  goMatchTypeName,
  pyMatchTypeName,
  rbTypeName,
  phpTypeName,
  swiftTypeName,
  jsProp,
  jsOptProp,
  jsKey,
  jsObject,
  jsQuote,
  luaKey,
  luaString,
}
