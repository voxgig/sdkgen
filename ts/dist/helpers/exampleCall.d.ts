import type { Language } from './language';
type ExampleInput = {
    model: any;
    ent: any;
    op: string;
    idF: string | null;
};
type ExampleParts = {
    v: string;
    factory: string;
    arg: string;
};
type OwnFetchLoad = {
    at: string[];
    ent: any;
    idF: string | null;
};
type Grammar = {
    str: (s: string) => string;
    int: string;
    float: string;
    bool: string;
    nul: string;
    arr: string;
    obj: string;
    map: (pairs: [string, string][], x: ExampleInput) => string;
    none: (op: string, x: ExampleInput) => string;
    dropNull?: boolean;
};
declare function entityName(ent: any): string;
declare function exampleValue(g: Grammar, type: any, placeholder?: string): string;
declare function exampleParts(language: Language, x: ExampleInput): ExampleParts;
declare function ownFetchLoad(model: any): OwnFetchLoad | null;
export { exampleParts, exampleValue, entityName, ownFetchLoad, };
export type { ExampleInput, ExampleParts, Grammar, OwnFetchLoad, };
