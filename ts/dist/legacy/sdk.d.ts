import type { LanguageCommands, LanguageSdk } from '../helpers/language';
declare const FENCES: Record<string, string>;
declare function legacyRank(name: string): number | undefined;
declare function legacySdk(name: string): LanguageSdk | undefined;
declare function legacyCommands(name: string): LanguageCommands | undefined;
declare function legacyFence(name: string): string | undefined;
declare const REFERENCE_CODE: {
    fences: string[];
    content: RegExp;
    cause: string;
};
declare function legacyPlaceholders(name: string): Record<string, string> | undefined;
export { FENCES, REFERENCE_CODE, legacySdk, legacyCommands, legacyFence, legacyPlaceholders, legacyRank, };
