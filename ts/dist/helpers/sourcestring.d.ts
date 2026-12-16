import type { Language } from './language';
declare function sourceString(language: Language, text: string): string;
declare function templateSafe(language: Language, text: string): string;
declare function stringLiteral(language: Language, text: string): string;
export { sourceString, stringLiteral, templateSafe, };
