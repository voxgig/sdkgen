import type { OpShapeItem } from './opShape';
import type { Language } from './language';
import type { IntroExample } from './wording';
declare function litFor(language: Language, type: any, text?: string): string;
declare function idLiteral(ent: any, op: string, idF: string | null): string;
declare function litString(language: Language, s: string): string;
declare function litPair(language: Language, name: string, value: string): string;
declare function requiredItems(ent: any, op: string): any[];
declare function requestExampleItems(ent: any, op: string): OpShapeItem[];
declare function sendsId(ent: any, op: string, idF: string | null): idF is string;
declare function matchExampleItems(ent: any, op: string, idF: string | null): any[];
declare function matchArg(language: Language, ent: any, op: string, idF: string | null, idLit: string): string;
declare function listMatchArg(language: Language, ent: any): string;
declare function seededList(language: Language, ent: any, idF: string | null, key: string): {
    call: string[];
    record: string[];
};
declare function dataItems(ent: any, op: string, idF: string | null): any[];
declare function dataArg(language: Language, ent: any, op: string, idF: string | null): string;
type ArgItem = {
    name: string;
    type: any;
    id: boolean;
};
declare function exampleArgItems(ent: any, op: string, idF: string | null): ArgItem[];
type PrimaryCall = {
    expr: string;
    resultVar: string;
    isVoid: boolean;
};
declare function primaryOpCall(language: Language, eName: string, eLower: string, op: string, idF: string | null, ent: any): PrimaryCall;
declare function introCall(language: Language, x: IntroExample): PrimaryCall | null;
export { primaryOpCall, introCall, idLiteral, requiredItems, requestExampleItems, sendsId, matchExampleItems, matchArg, listMatchArg, seededList, dataArg, dataItems, exampleArgItems, litFor, litPair, litString, };
export type { ArgItem, PrimaryCall, };
