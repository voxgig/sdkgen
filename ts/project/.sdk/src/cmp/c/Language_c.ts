
import type { Grammar, Language, LanguageCall } from '@voxgig/sdkgen'
import { typeNames } from '@voxgig/sdkgen'


// Octal for a control character, since a hex escape runs on through every
// hex digit after it; `?` so no trigraph forms.
function literal(s: string): string {
  return '"' + String(s).replace(/[\\"?\x00-\x1f\x7f]/g, (c: string) =>
    '\\' === c || '"' === c || '?' === c ? '\\' + c
      : '\\' + c.charCodeAt(0).toString(8).padStart(3, '0')) + '"'
}


const RESERVED = new Set([
  'auto', 'break', 'case', 'char', 'const', 'continue', 'default', 'do',
  'double', 'else', 'enum', 'extern', 'float', 'for', 'goto', 'if', 'inline',
  'int', 'long', 'register', 'restrict', 'return', 'short', 'signed', 'sizeof',
  'static', 'struct', 'switch', 'typedef', 'union', 'unsigned', 'void',
  'volatile', 'while', 'bool', 'true', 'false',
])


// Every type name the SDK's public headers declare: core/sdk.h with what it
// includes, and the feature headers. entity/types.h includes them, so an
// entity type spelled as one declares it twice.
const C_SDK_TYPES = new Set<string>([
  'BinaryApi', 'BinaryCall', 'BinaryExpect', 'BinaryField', 'BinaryHandle',
  'BinaryHasher', 'BinaryHeader', 'BinaryHeaders', 'BinaryInfo', 'BinaryKept',
  'BinaryPlugin', 'BinaryReadFn', 'BinaryReadStream', 'BinaryReader',
  'BinaryResumeEnv', 'BinaryResumeToken', 'BinarySessionDef',
  'BinarySessionHost', 'BinarySessionState', 'BinarySessionToken', 'BinarySink',
  'BinarySinkFn', 'BinarySlotDef', 'BinarySource', 'BinaryTransfer', 'BodyItem',
  'BodyPlan', 'BodyPlanPart', 'BoundaryFn', 'CodecEncodeFn', 'CodecReadFn',
  'CodecTable', 'Context', 'Control', 'CtxSpec', 'Entity', 'EntityVT',
  'Feature', 'FeatureVT', 'FetchFn', 'Fetcher', 'Named', 'OpKeys',
  'Operation', 'OptionDerived', 'OptionDerivedEntries', 'OptionEarlier',
  'OptionEntry', 'OptionRefusal', 'PNError', 'ParamDef', 'Placement', 'Point',
  'Response', 'SdkResult', 'Sha2', 'Spec', 'StreamFn', 'TransferFaults',
  'TransferInt', 'TransferRange', 'TransferSend', 'TransferView', 'Utility',
  'ValidateReportFn',
])


function isCSdkType(Name: string): boolean {
  return C_SDK_TYPES.has(Name)
}


// The data type entity/types.h declares for an entity.
function cTypeName(ent: any, entityColl: any): string {
  return typeNames(entityColl, 'c', isCSdkType)[ent?.Name] ??
    (isCSdkType(ent?.Name) ? ent.Name + 'Type' : ent?.Name)
}


function snake(name: string): string {
  return String(name).replace(/[^a-zA-Z0-9_]/g, '_').toLowerCase()
}


function suffixed(name: string, reserved: Set<string>): string {
  return reserved.has(name) ? name + '_' : name
}


function cVarName(name: string): string {
  const s = snake(name)
  return suffixed(/^[0-9]/.test(s) ? '_' + s : s, RESERVED)
}


const varName: LanguageCall['varName'] = cVarName


// For these entities the SDK's headers, struct's and C's own already hold a
// name of the form <entity>_<operation>.
const SDK_FUNCTION_ENTITIES = new Set<string>([
  'binary', 'binary_handle', 'entity', 'fopt', 'media_is_event', 'sdk',
  'sdk_free', 'sdk_new', 'sha2', 'v', 'v_is', 'va', 'voxgig', 'voxgig_as',
  'voxgig_is', 'voxgig_new',
])


// The name an entity's files, functions and accessor are built from.
function cEntityName(name: string): string {
  return suffixed(cVarName(name), SDK_FUNCTION_ENTITIES)
}


const factory: LanguageCall['factory'] = (x) => String(x.model.name).toLowerCase().replace(/[^a-z0-9]/g, '') + '_' +
  cEntityName(x.ent.name) + '(client, NULL)'


const cmap = (pairs: [string, string][]): string => 0 === pairs.length ? 'v_map()' :
  `cmap(${pairs.length}, ${pairs.map(([k, v]) => `${literal(k)}, ${v}`).join(', ')})`


const grammar: Grammar = {
  str: (s) => `v_str(${literal(s)})`, int: 'v_num(1)', float: 'v_num(1)',
  bool: 'v_bool(true)', nul: 'v_null()', arr: 'v_list()', obj: 'v_map()',
  map: cmap,
  none: () => 'NULL',
}


const LANG: Language = {
  name: 'c',

  type: {
    canon: {
      STRING: 'char*',
      INTEGER: 'int64_t',
      NUMBER: 'double',
      BOOLEAN: 'bool',
      NULL: 'voxgig_value*',
      ARRAY: 'voxgig_value*',
      OBJECT: 'voxgig_value*',
      ANY: 'voxgig_value*',
      BINARY: 'BinarySource',
    },
    any: 'voxgig_value*',
  },

  string: {
    dollar: '\\044',
    literal,
  },

  value: {
    str: grammar.str,
    num: (n) => `v_num(${n})`,
    truth: (b) => `v_bool(${b})`,
    nul: grammar.nul,
    list: (items) => 0 === items.length ? grammar.arr : `clist(${items.length}, ${items.join(', ')})`,
    map: cmap,
  },

  words: 'snake',

  call: { varName, factory, grammar },

  fence: 'c',

  package: {
    install: (_name, x) => `install from the git tag: ${x.tagsUrl}`,
  },

  sdk: {
    testClient: () => 'test_sdk(NULL, NULL)',
  },
}


export {
  cEntityName,
  LANG,
  cTypeName,
  isCSdkType,
}
