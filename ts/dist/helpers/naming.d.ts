import type { Language } from './language';
declare function safeNames(all: string[], taken: string[], reserved: (name: string) => boolean, suffix: string, fold?: boolean): Record<string, string>;
declare function entityNames(entityColl: any): string[];
declare function typeNames(entityColl: any, key: string, reserved: (Name: string) => boolean, fold?: boolean): Record<string, string>;
type MatchTypeRule = {
    constructors?: boolean;
    typeName?: (ent: any, entityColl: any) => string;
};
declare function matchTypeNames(entityColl: any, key: string, rule?: MatchTypeRule): Record<string, string>;
declare function isReservedName(name: string, language: Language): boolean;
declare function safeVarName(name: string, language: Language): string;
/**
 * The backing field for an entity accessor's cache slot (`$this->_<name>`,
 * `self._<name>`). Target-neutral: the colliding names are the SDK's own
 * fields, which the targets share.
 */
declare function entityCacheField(name: string): string;
declare function exampleVarName(name: string, language: Language): string;
declare function fileExampleVarName(name: string, language: Language, locals: string[]): string;
declare function entityItemsPhrase(name: string): string;
declare function entityListVar(name: string, language: Language): string;
declare function prefixLeadingDigit(s: string): string;
export type { MatchTypeRule, };
export { isReservedName, safeVarName, exampleVarName, fileExampleVarName, entityItemsPhrase, entityListVar, entityCacheField, entityNames, matchTypeNames, prefixLeadingDigit, safeNames, typeNames, };
