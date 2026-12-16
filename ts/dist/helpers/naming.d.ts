declare function isRbCoreConstant(Name: string): boolean;
declare function isRbSdkConstant(Name: string): boolean;
declare function rbSafeTypeName(Name: string): string;
declare function isSwiftSdkType(Name: string): boolean;
declare function swiftSafeTypeName(Name: string): string;
declare function isPhpReservedType(Name: string): boolean;
declare function isPhpSdkClass(Name: string): boolean;
declare function phpSafeTypeName(Name: string): string;
declare function isTsReservedType(Name: string): boolean;
declare function isTsSdkType(Name: string): boolean;
declare function tsSafeTypeName(Name: string): string;
declare function isElixirReservedType(name: string): boolean;
declare function elixirSafeTypeName(name: string): string;
declare function elixirTypeNames(entityColl: any): Record<string, string>;
declare function elixirTypeName(ent: any, entityColl: any): string;
declare function elixirAccessorNames(entityColl: any): Record<string, string>;
declare function elixirAccessor(ent: any, entityColl: any): string;
declare function tsTypeName(ent: any, entityColl: any): string;
declare function tsMatchTypeName(ent: any, entityColl: any): string;
declare function goMatchTypeName(ent: any, entityColl: any): string;
declare function pyMatchTypeName(ent: any, entityColl: any): string;
declare function rbTypeName(ent: any, entityColl: any): string;
declare function phpTypeName(ent: any, entityColl: any): string;
declare function swiftTypeName(ent: any, entityColl: any): string;
declare function isReservedName(name: string, lang: string): boolean;
declare function safeVarName(name: string, lang: string): string;
declare function phpEntityAccessor(Name: string): string;
/**
 * The backing field for an entity accessor's cache slot (`$this->_<name>`,
 * `self._<name>`). Target-neutral: the colliding names are the SDK's own
 * fields, which the targets share.
 */
declare function entityCacheField(name: string): string;
declare function exampleVarName(name: string, lang: string): string;
declare function fileExampleVarName(name: string, lang: string, locals: string[]): string;
declare function entityItemsPhrase(name: string): string;
declare function entityListVar(name: string, lang: string): string;
declare function prefixLeadingDigit(s: string): string;
declare function jsProp(obj: string, name: string): string;
declare function jsKey(name: string): string;
declare function jsQuote(s: string): string;
declare function luaKey(name: string): string;
declare function luaString(s: string): string;
declare function jsOptProp(obj: string, name: string): string;
export { isReservedName, safeVarName, exampleVarName, fileExampleVarName, entityItemsPhrase, entityListVar, phpEntityAccessor, entityCacheField, isRbCoreConstant, isRbSdkConstant, rbSafeTypeName, isSwiftSdkType, swiftSafeTypeName, isPhpReservedType, isPhpSdkClass, phpSafeTypeName, isTsReservedType, isTsSdkType, tsSafeTypeName, isElixirReservedType, elixirSafeTypeName, elixirTypeNames, elixirTypeName, elixirAccessorNames, elixirAccessor, tsTypeName, tsMatchTypeName, goMatchTypeName, pyMatchTypeName, rbTypeName, phpTypeName, swiftTypeName, jsProp, jsOptProp, jsKey, jsQuote, luaKey, luaString, prefixLeadingDigit, };
