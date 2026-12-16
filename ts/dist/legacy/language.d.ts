import type { Language } from '../helpers/language';
declare function legacyLanguage(name: string): Language;
declare function languageOf(language: Language | string): Language;
declare function legacyUses(): string[];
export { legacyLanguage, legacyUses, languageOf, };
