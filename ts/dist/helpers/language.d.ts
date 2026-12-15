import type { ExampleInput, Grammar } from './exampleCall';
type Language = {
    name: string;
    type?: LanguageTypes;
    string?: LanguageStrings;
    reserved?: ReadonlySet<string>;
    globals?: readonly string[];
    words?: 'camel' | 'snake' | 'kebab';
    example?: LanguageExample;
    call?: LanguageCall;
};
type LanguageTypes = {
    canon?: Record<string, string>;
    any?: string;
    union?: string;
    fold?: boolean;
};
type LanguageStrings = {
    dollar?: string;
    literal?: (text: string) => string;
};
type LanguageExample = {
    nul?: string;
    truth?: string;
    array?: string;
    object?: string;
    pair?: (name: string, value: string) => string;
    match?: [string, string];
    noMatch?: string;
    data?: [string, string];
    method?: (op: string) => string;
    factory?: (Name: string) => string;
    sep?: string;
    noArg?: string;
    args?: (arg: string) => string;
};
type LanguageCall = {
    varName: (name: string) => string;
    factory: (x: ExampleInput) => string;
    grammar: Grammar;
};
declare const JSON_LANG: Language;
export type { Language, LanguageCall, LanguageExample, LanguageStrings, LanguageTypes, };
export { JSON_LANG, };
