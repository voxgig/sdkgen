import type { OptionRecord } from './option';
declare const KIND_SLOTS: Record<string, [string, string][]>;
declare const STATIC_KINDS: string[];
declare const EXCHANGE_KINDS: string[];
declare const ROLE_IDS: string[];
declare const EXCHANGE_IDS: string[];
declare const EXCHANGE_FEATURE = "secrets";
declare const SIGN_FEATURE = "hmac";
type Binding = {
    kind: string[];
    slot: Record<string, string>[];
    legacy: string[];
    implicit: string;
    renamed: {
        scheme: string;
        from: string;
        to: string;
    }[];
};
declare function primaryBasic(kit: any): boolean;
declare function legacyKind(s: any, basic: boolean): string;
declare function exchangeKind(s: any): string;
declare function schemeKind(s: any, basic: boolean): string;
declare function setDrop(names: string[], scheme: (name: string) => any): string;
declare function kindFeature(kind: string): string;
declare function bindCredentials(kit: any, listed: any[], records: OptionRecord[], every?: any[]): Binding;
declare function primaryBinding(binding: Binding): {
    kind: string;
    slot: Record<string, string>;
};
declare function applyBinding(records: OptionRecord[], listed: any[], binding: Binding, features: Record<string, any>, suppressed?: boolean): OptionRecord[];
declare function refuseRequiredCredentials(records: OptionRecord[], binding: Binding, listed: any[]): void;
declare function slotPaths(records: OptionRecord[], kind: string, slots: Record<string, string>, takes: number, sent?: boolean): string[];
declare function optionRead(id: string, exchange: boolean, bound: Set<string>): boolean;
export type { Binding, };
export { EXCHANGE_FEATURE, EXCHANGE_IDS, EXCHANGE_KINDS, KIND_SLOTS, ROLE_IDS, SIGN_FEATURE, STATIC_KINDS, applyBinding, bindCredentials, exchangeKind, kindFeature, legacyKind, optionRead, primaryBasic, primaryBinding, refuseRequiredCredentials, schemeKind, setDrop, slotPaths, };
