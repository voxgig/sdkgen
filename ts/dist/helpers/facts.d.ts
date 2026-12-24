declare function applyFacts(model: any): any;
declare const SET_JOIN = "+";
declare function namedSet(name: string, sets: SetFact[]): string | null;
type SchemeFact = {
    scheme: string;
    primary: boolean;
    kind: 'apikey' | 'bearer' | 'basic' | 'hmac' | 'client' | 'refresh';
    in: string;
    name: string;
    prefix: string;
    slot: Record<string, string>;
    needs: string[];
    credential: string[];
    hmac?: Record<string, any>;
    exchange?: Record<string, any>;
};
type SetFact = {
    name: string;
    scheme: string[];
    option: string[];
    credential: string[];
    feature: string[];
};
declare function warnCredentialNames(model: any, log: any): void;
declare function warnUnusedCredentials(model: any, log: any): void;
declare function fact(node: any, name: string): any;
declare function refuseRootPlan(model: any, external?: string[]): void;
type UnsignedDigest = {
    target: string;
    scheme: string;
    digest: string;
};
declare function unsignedDigests(model: any): UnsignedDigest[];
declare function warnUnsignedDigests(model: any, log: any): UnsignedDigest[];
declare function warnServerSets(model: any, log: any): string[];
declare function warnDroppedSets(model: any, log: any): any[];
declare function warnSetFeatures(model: any, log: any): string[];
export type { SchemeFact, SetFact, };
export { SET_JOIN, applyFacts, fact, namedSet, refuseRootPlan, unsignedDigests, warnCredentialNames, warnDroppedSets, warnSetFeatures, warnUnusedCredentials, warnServerSets, warnUnsignedDigests, };
