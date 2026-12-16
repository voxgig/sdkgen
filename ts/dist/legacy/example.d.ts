import type { LanguageExample } from '../helpers/language';
type ExampleLang = 'ts' | 'js' | 'py' | 'php' | 'rb' | 'lua' | 'go';
type LiteralLang = ExampleLang | 'json';
declare const EXAMPLE_LANGS: ExampleLang[];
declare function helperLang(target: string): ExampleLang;
declare const EXAMPLE: Record<string, LanguageExample>;
declare function javaMap(count: number, pkg?: string): {
    open: string;
    pair: (kv: string) => string;
};
declare function javaMapOf(pairs: string[], pkg?: string): string;
declare function javaMapItems(items: any[]): any[];
export type { ExampleLang, LiteralLang, };
export { EXAMPLE, EXAMPLE_LANGS, helperLang, javaMap, javaMapOf, javaMapItems, };
