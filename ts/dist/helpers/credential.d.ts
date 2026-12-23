import type { OptionRecord } from './option';
declare const KIND_SLOTS: Record<string, [string, string][]>;
declare const ROLE_IDS: string[];
declare const EXCHANGE_IDS: string[];
declare const EXCHANGE_FEATURE = "secrets";
type Binding = {
    kind: string[];
    slot: Record<string, string>[];
    implicit: string;
    renamed: {
        scheme: string;
        from: string;
        to: string;
    }[];
};
declare function primaryBasic(kit: any): boolean;
declare function schemeKind(s: any, basic: boolean): string;
declare function everyScheme(info: any): any[];
declare function bindCredentials(kit: any, listed: any[], records: OptionRecord[]): Binding;
declare function primaryBinding(binding: Binding): {
    kind: string;
    slot: Record<string, string>;
};
declare function applyBinding(records: OptionRecord[], listed: any[], binding: Binding, features: Record<string, any>, suppressed?: boolean): OptionRecord[];
declare function refuseRequiredCredentials(records: OptionRecord[], binding: Binding, listed: any[]): void;
declare function slotPaths(records: OptionRecord[], kind: string, slots: Record<string, string>, takes: number, sent?: boolean): string[];
declare function optionRead(id: string, exchange: boolean, bound: Set<string>): boolean;
export type { Binding, };
export { EXCHANGE_FEATURE, EXCHANGE_IDS, KIND_SLOTS, ROLE_IDS, applyBinding, bindCredentials, everyScheme, optionRead, primaryBasic, primaryBinding, refuseRequiredCredentials, schemeKind, slotPaths, };
