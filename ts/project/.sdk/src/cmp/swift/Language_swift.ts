
import type { Grammar, Language, LanguageCall } from '@voxgig/sdkgen'

import { camelify, entityName, names, typeNames } from '@voxgig/sdkgen'


const SWIFT_SDK_TYPES = new Set<string>([
  'Context', 'Control', 'Entity', 'Operation', 'ParamDef', 'Point', 'Response',
  'Result', 'SdkConfig', 'SdkSchema', 'Spec', 'Utility',
  'OptionDerived', 'OptionEarlier', 'OptionEntry', 'OptionSlot',
  'AuthPlacement',
  'CondenseView', 'Injection', 'Injector', 'JSON', 'JSONParseError', 'Modify',
  'OrderedDictionary', 'Sentinel', 'StructError', 'Value', 'VList', 'VMap',
  'WalkApply',
  'FetcherFunc', 'Formatter', 'NativeCall0', 'NativeRef', 'SystemFetch',
  'BareRecord', 'SharedDelegate', 'TlsTrust', 'TrustDelegate',
  'BinaryAnswer', 'BinaryAsked', 'BinaryCall', 'BinaryFar', 'BinaryHandle',
  'BinaryHeld', 'BinaryIndirect', 'BinaryLink', 'BinaryLinkDialect',
  'BinaryLinks',
  'BinaryMock', 'BinaryParts', 'BinaryPlugin', 'BinaryReadStream',
  'BinarySending', 'BinarySessionWay', 'BinarySource', 'BinarySourceBase',
  'BinaryTold', 'BinaryTransfers', 'BodyPlan',
  'FarAnswer', 'FarAsked', 'FarFile', 'FarHeld', 'FarTold', 'PartsFar',
  'SessionFar', 'LinkCall', 'LinkRequest', 'LinkSession',
  'CorpusCase', 'CorpusSupport', 'CorpusWire', 'LinkCorpusTest', 'LinkHandle', 'LinkSlot',
  'LinkSupport', 'LinkWorld',
  'Attended', 'FedBody', 'Filed', 'HeaderInteger', 'Heard', 'HeardOf',
  'HeldBody', 'Lapse', 'PulledBody', 'ReadOut', 'TimedReader',
  'TransferWatch', 'WireUrl',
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


// The types of the standard library, of Foundation and of the package's other
// modules that the SDK's sources and tests name. An entity's type of that name
// takes its place in the whole module.
const SWIFT_STD_TYPES = new Set<string>([
  'Any', 'AnyIterator', 'AnyObject', 'Array', 'AsyncStream',
  'BinaryFloatingPoint', 'BinaryInteger', 'Bool',
  'Character', 'CharacterSet', 'CustomDebugStringConvertible',
  'CustomReflectable', 'CustomStringConvertible', 'Data', 'Date', 'Decimal',
  'Definition', 'DispatchGroup', 'DispatchQueue', 'DispatchSemaphore',
  'DispatchTime', 'Double', 'Equatable', 'Error',
  'ExpressibleByDictionaryLiteral', 'FileHandle', 'FileManager', 'Hashable',
  'InputStream', 'Int', 'Int32', 'Int64', 'MemoryLayout', 'Mirror',
  'ObjectIdentifier', 'OutputStream', 'ProcessInfo', 'Provider',
  'ProviderSpec', 'Range', 'Sekreto', 'SekretoError', 'Self', 'Sendable',
  'Sequence', 'Set', 'StaticString', 'Stream', 'String', 'Substring', 'Swift',
  'SystemRandomNumberGenerator', 'Thread', 'TimeInterval', 'TimeZone', 'UInt',
  'Unicode', 'UnicodeScalar', 'UnsafeMutablePointer', 'UnsafeRawPointer',
  'Void',
])


function isSwiftSdkType(Name: string): boolean {
  return SWIFT_SDK_TYPES.has(Name) || SWIFT_STD_TYPES.has(Name)
}


function swiftSafeTypeName(Name: string): string {
  return isSwiftSdkType(Name) ? Name + 'Type' : Name
}


function swiftTypeName(ent: any, entityColl: any): string {
  return typeNames(entityColl, 'swift', isSwiftSdkType)[ent?.Name] ?? swiftSafeTypeName(ent?.Name)
}


const hex = (c: string, width: number) => c.codePointAt(0)!.toString(16).padStart(width, '0')


function literal(s: string): string {
  return '"' + String(s).replace(/[\\"\x00-\x1f\x7f]/g, (c: string) =>
    '\\' === c || '"' === c ? '\\' + c
      : '\n' === c ? '\\n' : '\r' === c ? '\\r' : '\t' === c ? '\\t'
        : '\\u{' + hex(c, 1) + '}') + '"'
}


const RESERVED = new Set([
  'associatedtype', 'class', 'deinit', 'enum', 'extension', 'fileprivate',
  'func', 'import', 'init', 'inout', 'internal', 'let', 'open', 'operator',
  'private', 'precedencegroup', 'protocol', 'public', 'rethrows', 'static',
  'struct', 'subscript', 'typealias', 'var', 'break', 'case', 'catch',
  'continue', 'default', 'defer', 'do', 'else', 'fallthrough', 'for', 'guard',
  'if', 'in', 'repeat', 'return', 'switch', 'where', 'while', 'as', 'false',
  'is', 'nil', 'self', 'super', 'throw', 'throws', 'true', 'try', 'any',
  'some', 'await', 'actor',
])


function lowerCamel(name: string): string {
  const pascal = camelify(name)
  return pascal.charAt(0).toLowerCase() + pascal.slice(1)
}


function swiftVarName(name: string): string {
  const lower = lowerCamel(String(name).replace(/[^\p{L}\p{N}_]/gu, '_'))
  if (RESERVED.has(lower)) {
    return lower + '_'
  }
  return /^[0-9]/.test(lower) ? '_' + lower : lower
}


// The project's Name as the Root names its classes and modules.
function projectName(slug: string): string {
  const named: any = {}
  names(named, String(slug))
  return named.Name
}


const varName: LanguageCall['varName'] = swiftVarName


// Keywords, and the module the client's class qualifies a standard type with.
const SDK_NAMES = new Set<string>(['Any', 'Self', 'Swift'])


function swiftAccessor(Name: any): string {
  return SDK_NAMES.has(Name) ? Name + '_' : Name
}


const factory: LanguageCall['factory'] = (x) => `client.${swiftAccessor(entityName(x.ent))}()`


const vmap = (pairs: [string, string][]): string => 0 === pairs.length ? 'VMap()' :
  `VMap([${pairs.map(([k, v]) => `(${literal(k)}, ${v})`).join(', ')}])`


const grammar: Grammar = {
  str: (s) => `.string(${literal(s)})`, int: '.int(1)', float: '.double(1.0)', bool: '.bool(true)',
  nul: '.null', arr: '.list([])', obj: '.map(VMap())',
  map: vmap,
  none: () => 'nil',
}


const LANG: Language = {
  name: 'swift',

  type: {
    canon: {
      STRING: 'String',
      INTEGER: 'Int',
      NUMBER: 'Double',
      BOOLEAN: 'Bool',
      NULL: 'Value',
      ARRAY: '[Value]',
      OBJECT: 'VMap',
      ANY: 'Value',
      BINARY: 'Data',
    },
    any: 'Value',
  },

  string: {
    dollar: '\\u{24}',
    literal,
  },

  value: {
    str: grammar.str,
    num: (n) => `.${Number.isInteger(n) ? 'int' : 'double'}(${n})`,
    truth: (b) => `.bool(${b})`,
    nul: grammar.nul,
    list: (items) => `.list([${items.join(', ')}])`,
    map: (pairs) => `.map(${vmap(pairs)})`,
  },

  call: { varName, factory, grammar },

  fence: 'swift',

  package: {
    name: (x) => projectName(x.slug) + 'Sdk',
    registries: { swiftpm: 'Swift Package Manager' },
  },

  sdk: {
    testClient: (Name) => 'try ' + Name + 'SDK.testSDK(nil, nil)',
  },
}


export {
  swiftAccessor,
  LANG,
  isSwiftSdkType,
  swiftSafeTypeName,
  swiftTypeName,
}
