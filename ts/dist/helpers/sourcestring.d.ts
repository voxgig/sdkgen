import type { Language } from './language';
declare function sourceString(language: Language, text: string): string;
declare function templateSafe(language: Language, text: string): string;
declare function stringLiteral(language: Language, text: string): string;
declare function valueLiteral(language: Language, val: any): string;
export { sourceString, stringLiteral, templateSafe, valueLiteral, };
