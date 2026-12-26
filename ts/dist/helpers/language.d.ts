import type { ExampleInput, Grammar } from './exampleCall';
import type { PrimaryCall } from './opExample';
type Language = {
    name: string;
    type?: LanguageTypes;
    string?: LanguageStrings;
    value?: LanguageValues;
    reserved?: ReadonlySet<string>;
    globals?: readonly string[];
    words?: 'camel' | 'snake' | 'kebab';
    example?: LanguageExample;
    call?: LanguageCall;
    fence?: string;
    rank?: number;
    placeholders?: Record<string, string>;
    package?: LanguagePackage;
    sdk?: LanguageSdk;
    commands?: LanguageCommands;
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
type LanguageValues = {
    str?: (text: string) => string;
    num?: (n: number) => string;
    truth?: (b: boolean) => string;
    nul?: string;
    list?: (items: string[]) => string;
    map?: (pairs: [string, string][]) => string;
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
    bind?: (call: PrimaryCall) => string;
};
type LanguageCall = {
    varName: (name: string) => string;
    factory: (x: ExampleInput) => string;
    grammar: Grammar;
};
type PackageInput = {
    model: any;
    target: string;
    slug: string;
    origin: string;
    base: string;
    tagsUrl: string;
};
type LanguagePackage = {
    name?: (x: PackageInput) => string;
    declared?: (name: string, x: PackageInput) => string;
    install?: (name: string, x: PackageInput) => string;
    vendor?: (name: string, x: PackageInput) => string;
    registries?: Record<string, string>;
    tagged?: boolean;
    home?: string;
    named?: boolean;
    requiresTag?: string;
    main?: boolean;
};
type LanguageSdk = {
    testClient?: (Name: string) => string;
    direct?: boolean;
    entity?: boolean;
    ordered?: boolean;
    recipes?: boolean;
};
type LanguageCommands = {
    install?: string;
    build?: string;
    test?: string;
    viaMake?: boolean;
    buildFirst?: boolean;
    note?: string;
};
declare const JSON_LANG: Language;
export type { Language, LanguageCall, LanguageCommands, LanguageExample, LanguagePackage, LanguageSdk, LanguageStrings, LanguageTypes, LanguageValues, PackageInput, };
export { JSON_LANG, };
