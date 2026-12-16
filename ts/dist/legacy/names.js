"use strict";
/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */
Object.defineProperty(exports, "__esModule", { value: true });
exports.SNAKE_VARS = exports.KEBAB_VARS = exports.EXAMPLE_GLOBALS = exports.RESERVED = void 0;
exports.phpEntityAccessor = phpEntityAccessor;
exports.isRbCoreConstant = isRbCoreConstant;
exports.isRbSdkConstant = isRbSdkConstant;
exports.rbSafeTypeName = rbSafeTypeName;
exports.isSwiftSdkType = isSwiftSdkType;
exports.swiftSafeTypeName = swiftSafeTypeName;
exports.isPhpReservedType = isPhpReservedType;
exports.isPhpSdkClass = isPhpSdkClass;
exports.phpSafeTypeName = phpSafeTypeName;
exports.isTsReservedType = isTsReservedType;
exports.isTsSdkType = isTsSdkType;
exports.tsSafeTypeName = tsSafeTypeName;
exports.isElixirReservedType = isElixirReservedType;
exports.elixirSafeTypeName = elixirSafeTypeName;
exports.elixirTypeNames = elixirTypeNames;
exports.elixirTypeName = elixirTypeName;
exports.elixirAccessorNames = elixirAccessorNames;
exports.elixirAccessor = elixirAccessor;
exports.tsTypeName = tsTypeName;
exports.tsMatchTypeName = tsMatchTypeName;
exports.goConstructorName = goConstructorName;
exports.goMatchTypeName = goMatchTypeName;
exports.pyMatchTypeName = pyMatchTypeName;
exports.rbTypeName = rbTypeName;
exports.phpTypeName = phpTypeName;
exports.swiftTypeName = swiftTypeName;
exports.jsProp = jsProp;
exports.jsOptProp = jsOptProp;
exports.jsKey = jsKey;
exports.jsObject = jsObject;
exports.jsQuote = jsQuote;
exports.luaKey = luaKey;
exports.luaString = luaString;
const naming_1 = require("../helpers/naming");
const opShape_1 = require("../helpers/opShape");
const JS_RESERVED = new Set([
    'break', 'case', 'catch', 'class', 'const', 'continue', 'debugger',
    'default', 'delete', 'do', 'else', 'enum', 'export', 'extends', 'false',
    'finally', 'for', 'function', 'if', 'import', 'in', 'instanceof', 'new',
    'null', 'return', 'super', 'switch', 'this', 'throw', 'true', 'try',
    'typeof', 'var', 'void', 'while', 'with', 'yield',
    'await', 'implements', 'interface', 'let', 'package', 'private',
    'protected', 'public', 'static',
    // Not keywords, but strict mode forbids binding them.
    'arguments', 'eval',
]);
const GO_RESERVED = new Set([
    'break', 'case', 'chan', 'const', 'continue', 'default', 'defer', 'else',
    'fallthrough', 'for', 'func', 'go', 'goto', 'if', 'import', 'interface',
    'map', 'package', 'range', 'return', 'select', 'struct', 'switch', 'type',
    'var',
]);
const RB_RESERVED = new Set([
    'alias', 'and', 'begin', 'break', 'case', 'class', 'def', 'defined?',
    'do', 'else', 'elsif', 'end', 'ensure', 'false', 'for', 'if', 'in',
    'module', 'next', 'nil', 'not', 'or', 'redo', 'rescue', 'retry', 'return',
    'self', 'super', 'then', 'true', 'undef', 'unless', 'until', 'when',
    'while', 'yield', '__FILE__', '__LINE__', '__ENCODING__', 'BEGIN', 'END',
]);
const PY_RESERVED = new Set([
    'False', 'None', 'True', 'and', 'as', 'assert', 'async', 'await', 'break',
    'class', 'continue', 'def', 'del', 'elif', 'else', 'except', 'finally',
    'for', 'from', 'global', 'if', 'import', 'in', 'is', 'lambda', 'nonlocal',
    'not', 'or', 'pass', 'raise', 'return', 'try', 'while', 'with', 'yield',
]);
// Lua keywords — illegal as a variable name. (`self` is NOT reserved in Lua.)
const LUA_RESERVED = new Set([
    'and', 'break', 'do', 'else', 'elseif', 'end', 'false', 'for', 'function',
    'goto', 'if', 'in', 'local', 'nil', 'not', 'or', 'repeat', 'return',
    'then', 'true', 'until', 'while',
]);
const ELIXIR_RESERVED = new Set([
    'after', 'and', 'catch', 'do', 'else', 'end', 'false', 'fn', 'in', 'nil',
    'not', 'or', 'rescue', 'true', 'when',
]);
const RESERVED = {
    ts: JS_RESERVED,
    js: JS_RESERVED,
    go: GO_RESERVED,
    rb: RB_RESERVED,
    py: PY_RESERVED,
    lua: LUA_RESERVED,
    elixir: ELIXIR_RESERVED,
};
exports.RESERVED = RESERVED;
const RB_CORE_CONSTANTS = new Set([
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
]);
function isRbCoreConstant(Name) {
    return RB_CORE_CONSTANTS.has(Name);
}
const RB_SDK_CONSTANTS = new Set([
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
]);
// Does `Name` collide with a constant the generated Ruby SDK already declares?
function isRbSdkConstant(Name) {
    return RB_SDK_CONSTANTS.has(Name);
}
function rbSafeTypeName(Name) {
    return isRbCoreConstant(Name) || isRbSdkConstant(Name) ? Name + 'Type' : Name;
}
const SWIFT_SDK_TYPES = new Set([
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
]);
function isSwiftSdkType(Name) {
    return SWIFT_SDK_TYPES.has(Name);
}
function swiftSafeTypeName(Name) {
    return isSwiftSdkType(Name) ? Name + 'Type' : Name;
}
const PHP_RESERVED_TYPES = new Set([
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
]);
function isPhpReservedType(Name) {
    return PHP_RESERVED_TYPES.has(String(Name).toLowerCase());
}
const PHP_SDK_CLASSES = new Set([
    'cleantest', 'constructiontest', 'existstest', 'featurecorpustest', 'featuretest',
    'filecontenttest',
    'netsimtest',
    'omnismoketest', 'pipelinetest', 'primaryutilitytest',
    'readmeexamplestest', 'structutilitytest',
    'ftclient', 'ftclock', 'ftctrl', 'ftentity', 'ftharness', 'ftrecorder',
    'plclient', 'plentity', 'plentityitem',
]);
function isPhpSdkClass(Name) {
    return PHP_SDK_CLASSES.has(String(Name).toLowerCase());
}
function phpSafeTypeName(Name) {
    return isPhpReservedType(Name) || isPhpSdkClass(Name) ? Name + 'Type' : Name;
}
const TS_RESERVED_TYPES = new Set([
    'Record', 'Partial', 'Required', 'Readonly', 'Pick', 'Omit', 'Exclude',
    'Extract', 'NonNullable', 'Parameters', 'ReturnType', 'InstanceType',
    'Awaited', 'ConstructorParameters',
    'Array', 'Object', 'Map', 'Set', 'WeakMap', 'WeakSet', 'Date', 'Error',
    'Function', 'Promise', 'RegExp', 'String', 'Number', 'Boolean', 'Symbol',
    'ArrayBuffer', 'Proxy', 'Reflect', 'JSON', 'Math',
]);
function isTsReservedType(Name) {
    return TS_RESERVED_TYPES.has(Name);
}
const TS_SDK_TYPES = new Set([
    'Context', 'Control', 'Operation',
]);
function isTsSdkType(Name) {
    return TS_SDK_TYPES.has(Name);
}
// A collision-free TS type name for a generated type: unchanged, unless it
// shadows a TS/JS global or an SDK type the entity file imports, in which case
// `Type` is appended (`Record` -> `RecordType`). Mirrors swiftSafeTypeName and,
// like it, applies ONLY to the bare entity data type.
function tsSafeTypeName(Name) {
    return isTsReservedType(Name) || isTsSdkType(Name) ? Name + 'Type' : Name;
}
// Erlang's zero-arity built-ins (`erl_internal:is_type/2`), Elixir's own, and
// `record`, which compiles only with a warning that it overrides the built-in.
const ELIXIR_BUILTIN_TYPES = new Set([
    'any', 'arity', 'atom', 'binary', 'bitstring', 'bool', 'boolean', 'byte',
    'char', 'charlist', 'dynamic', 'float', 'function', 'identifier', 'integer',
    'iodata', 'iolist', 'keyword', 'list', 'map', 'maybe_improper_list', 'mfa',
    'module', 'neg_integer', 'nil', 'no_return', 'node', 'non_neg_integer',
    'none', 'nonempty_binary', 'nonempty_bitstring', 'nonempty_charlist',
    'nonempty_list', 'nonempty_maybe_improper_list', 'nonempty_string',
    'number', 'pid', 'port', 'pos_integer', 'record', 'reference', 'string',
    'struct', 'term', 'timeout', 'tuple', 'var',
]);
function isElixirReservedType(name) {
    return ELIXIR_BUILTIN_TYPES.has(name) || ELIXIR_RESERVED.has(name);
}
// As tsSafeTypeName, for the bare entity type alone.
function elixirSafeTypeName(name) {
    return isElixirReservedType(name) ? name + '_type' : name;
}
const _elixirTypeNames = new WeakMap();
// The bare type each entity declares in the one types module: a safe name
// another entity already holds (`mfa` beside `mfa_type`) takes the lowest
// free number from 2.
function elixirTypeNames(entityColl) {
    const cached = _elixirTypeNames.get(entityColl);
    if (null != cached) {
        return cached;
    }
    const all = (0, naming_1.entityNames)(entityColl);
    const out = (0, naming_1.safeNames)(all, all.filter((n) => !isElixirReservedType(n)), isElixirReservedType, '_type');
    if (null != entityColl && 'object' === typeof entityColl) {
        _elixirTypeNames.set(entityColl, out);
    }
    return out;
}
function elixirTypeName(ent, entityColl) {
    return elixirTypeNames(entityColl)[ent?.name] ?? elixirSafeTypeName(ent?.name);
}
const _elixirAccessors = new WeakMap();
// The function the main module gives an entity (`Demo.widget(client)`). A
// reserved word does not parse as one, so it takes `_entity`, numbered when
// another entity already has that name.
function elixirAccessorNames(entityColl) {
    const cached = _elixirAccessors.get(entityColl);
    if (null != cached) {
        return cached;
    }
    const all = (0, naming_1.entityNames)(entityColl);
    const reserved = (name) => ELIXIR_RESERVED.has(name);
    const out = (0, naming_1.safeNames)(all, all.filter((n) => !reserved(n)), reserved, '_entity');
    if (null != entityColl && 'object' === typeof entityColl) {
        _elixirAccessors.set(entityColl, out);
    }
    return out;
}
function elixirAccessor(ent, entityColl) {
    return elixirAccessorNames(entityColl)[ent?.name] ?? ent?.name;
}
function tsTypeName(ent, entityColl) {
    return (0, naming_1.typeNames)(entityColl, 'ts', (N) => isTsReservedType(N) || isTsSdkType(N))[ent?.Name] ??
        tsSafeTypeName(ent?.Name);
}
function rbTypeName(ent, entityColl) {
    return (0, naming_1.typeNames)(entityColl, 'rb', (N) => isRbCoreConstant(N) || isRbSdkConstant(N))[ent?.Name] ??
        rbSafeTypeName(ent?.Name);
}
// PHP compares class names ignoring case.
function phpTypeName(ent, entityColl) {
    return (0, naming_1.typeNames)(entityColl, 'php', (N) => isPhpReservedType(N) || isPhpSdkClass(N), true)[ent?.Name] ??
        phpSafeTypeName(ent?.Name);
}
function swiftTypeName(ent, entityColl) {
    return (0, naming_1.typeNames)(entityColl, 'swift', isSwiftSdkType)[ent?.Name] ?? swiftSafeTypeName(ent?.Name);
}
const PHP_SDK_METHODS = new Set([
    'binary', 'construct', '__construct', 'direct', 'get_root_ctx',
    'get_utility', 'graphql', 'op_allowed', 'op_denied', 'options_map',
    'prepare', 'raw_request', 'test',
]);
function phpEntityAccessor(Name) {
    return PHP_SDK_METHODS.has(String(Name).toLowerCase()) ? Name + '_' : Name;
}
const EXAMPLE_GLOBALS = {
    ts: ['console', 'process', 'globalThis'],
    js: ['console', 'process', 'globalThis'],
    py: ['print'],
    rb: ['puts'],
    lua: ['print'],
    go: ['fmt'],
};
exports.EXAMPLE_GLOBALS = EXAMPLE_GLOBALS;
const KEBAB_VARS = new Set(['clojure']);
exports.KEBAB_VARS = KEBAB_VARS;
const SNAKE_VARS = new Set(['py', 'rb', 'php', 'perl', 'lua', 'elixir', 'rust', 'c', 'cpp', 'zig', 'ocaml']);
exports.SNAKE_VARS = SNAKE_VARS;
const JS_IDENT = /^[A-Za-z_$][A-Za-z0-9_$]*$/;
function jsProp(obj, name) {
    return JS_IDENT.test(name) ? `${obj}.${name}` : `${obj}[${JSON.stringify(name)}]`;
}
// A safe JS/TS OBJECT-LITERAL key for a spec-derived field name: bare when
// the name is a valid identifier, single-quoted otherwise. `{ 3ds_session_id:
// 1 }` is a syntax error (TS1351) — doc examples must quote such keys. A bare
// or quoted `__proto__` sets the prototype, so it is computed.
function jsKey(name) {
    if ('__proto__' === name)
        return `['__proto__']`;
    return JS_IDENT.test(name) ? name : jsQuote(name);
}
function jsQuote(s) {
    return "'" + JSON.stringify(s).slice(1, -1).replace(/\\"/g, '"').replace(/'/g, "\\'") + "'";
}
const LUA_IDENT = /^[A-Za-z_][A-Za-z0-9_]*$/;
function luaKey(name) {
    return LUA_IDENT.test(name) && !LUA_RESERVED.has(name) ? name : `[${luaString(name)}]`;
}
function luaString(s) {
    return `"${String(s).replace(/[\\"]/g, '\\$&').replace(/\n/g, '\\n').replace(/\r/g, '\\r')}"`;
}
// As `jsProp`, but optional-chained: `obj?.name` / `obj?.["3ds_session_id"]`.
function jsOptProp(obj, name) {
    return JS_IDENT.test(name) ? `${obj}?.${name}` : `${obj}?.[${JSON.stringify(name)}]`;
}
// With an indent, one key per line, each note a comment on the line before it.
function jsObject(pairs, indent, step = '  ') {
    if (null == indent) {
        return 0 === pairs.length ? '{}' : '{ ' + pairs.map(([k, v]) => jsKey(k) + ': ' + (Array.isArray(v) ? jsObject(v) : v)).join(', ') + ' }';
    }
    const inner = indent + step;
    return '{' + pairs.map(([k, v, note]) => (null == note ? '' : '\n' + inner + '// ' + note) +
        '\n' + inner + jsKey(k) + ': ' + (Array.isArray(v) ? jsObject(v, inner, step) : v) + ',')
        .join('') + '\n' + indent + '}';
}
function tsMatchTypeName(ent, entityColl) {
    return (0, naming_1.matchTypeNames)(entityColl, 'ts', { typeName: tsTypeName })[ent?.name] ?? ent?.Name + 'Match';
}
// Go declares each constructor in the entity package beside every type.
function goConstructorNames(entityColl) {
    return (0, naming_1.constructorNames)(entityColl, 'go', (cls) => 'New' + cls);
}
function goConstructorName(ent, entityColl) {
    if (null == ent) {
        return '';
    }
    return goConstructorNames(entityColl)[ent.name] || ('New' + (0, opShape_1.entityClassName)(ent, entityColl));
}
function goMatchTypeName(ent, entityColl) {
    const held = (coll) => Object.values(goConstructorNames(coll));
    return (0, naming_1.matchTypeNames)(entityColl, 'go', { held })[ent?.name] ?? ent?.Name + 'Match';
}
function pyMatchTypeName(ent, entityColl) {
    return (0, naming_1.matchTypeNames)(entityColl, 'py')[ent?.name] ?? ent?.Name + 'Match';
}
//# sourceMappingURL=names.js.map