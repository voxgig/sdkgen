import type { BinarySlot, OpShapeItem, SlotOptions, SlotWay } from './opShape';
import type { Language } from './language';
import type { OptionPairs } from './optionkey';
import type { IntroExample } from './wording';
declare function litFor(language: Language, type: any, text?: string): string;
declare function idLiteral(ent: any, op: string, idF: string | null): string;
declare function litString(language: Language, s: string): string;
declare function litPair(language: Language, name: string, value: string): string;
declare function requiredItems(ent: any, op: string): any[];
declare function requestExampleItems(ent: any, op: string): OpShapeItem[];
declare function sendsId(ent: any, op: string, idF: string | null): idF is string;
declare function matchExampleItems(ent: any, op: string, idF: string | null): any[];
declare function fileCallItems(ent: any, op: string, idF?: string | null): OpShapeItem[];
declare function slotMatchItems(ent: any, slot: BinarySlot, way: SlotWay): OpShapeItem[];
declare function slotArgsItems(ent: any, slot: BinarySlot, way: SlotWay): OpShapeItem[];
declare function sessionMatchItems(ent: any, opts?: SlotOptions): OpShapeItem[];
declare function isIfMatch(it: OpShapeItem): boolean;
declare function fileExampleText(ent: any, it: OpShapeItem): string;
declare function matchArg(language: Language, ent: any, op: string, idF: string | null, idLit: string): string;
declare function heldMatch(language: Language, ent: any, op: string, idF: string | null, idLit: string): string | null;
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
type MockItem = ArgItem & {
    text: string;
};
type MockExample = {
    key: string;
    record: OptionPairs | null;
    call: OptionPairs | null;
};
declare function mockExample(ent: any, op: string | null | undefined, lit: (it: MockItem) => string | null, more?: number): MockExample;
type PrimaryCall = {
    expr: string;
    resultVar: string;
    isVoid: boolean;
};
declare function primaryOpCall(language: Language, eName: string, eLower: string, op: string, idF: string | null, ent: any): PrimaryCall;
declare function introCall(language: Language, x: IntroExample): PrimaryCall | null;
export { primaryOpCall, introCall, idLiteral, requiredItems, requestExampleItems, sendsId, matchExampleItems, fileCallItems, slotMatchItems, slotArgsItems, sessionMatchItems, fileExampleText, isIfMatch, matchArg, heldMatch, listMatchArg, seededList, dataArg, dataItems, exampleArgItems, mockExample, litFor, litPair, litString, };
export type { ArgItem, MockExample, MockItem, PrimaryCall, };
