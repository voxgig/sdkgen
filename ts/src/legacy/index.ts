/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */

// The package's exports that take a target's name where the generator now
// takes its language, and those named for one language.

export type {
  LanguageRef,
} from './keyed'

export type {
  ExampleLang,
  LiteralLang,
} from './example'

export {
  canonToType,
  dataArg,
  packageName,
  entityListVar,
  exampleParts,
  exampleVarName,
  fileExampleVarName,
  isReservedName,
  listMatchArg,
  litFor,
  litPair,
  litString,
  matchArg,
  primaryOpCall,
  safeVarName,
  seededList,
  sourceString,
  stringLiteral,
  templateSafe,
  warnEntityTypeCollisions,
} from './keyed'

export {
  javaMap,
  javaMapItems,
  javaMapOf,
} from './example'

export {
  canonToDtype,
} from './canon'

export {
  elixirAccessor,
  elixirAccessorNames,
  elixirSafeTypeName,
  elixirTypeName,
  elixirTypeNames,
  goConstructorName as entityConstructorName,
  goMatchTypeName,
  isElixirReservedType,
  isPhpReservedType,
  isPhpSdkClass,
  isRbCoreConstant,
  isRbSdkConstant,
  isSwiftSdkType,
  isTsReservedType,
  isTsSdkType,
  jsKey,
  jsObject,
  jsOptProp,
  jsProp,
  jsQuote,
  luaKey,
  luaString,
  phpEntityAccessor,
  phpSafeTypeName,
  phpTypeName,
  pyMatchTypeName,
  rbSafeTypeName,
  rbTypeName,
  swiftSafeTypeName,
  swiftTypeName,
  tsMatchTypeName,
  tsSafeTypeName,
  tsTypeName,
} from './names'

export {
  goModule,
  goPackageIdent,
  goVersion,
} from './package'

export {
  langLabel,
} from './title'
