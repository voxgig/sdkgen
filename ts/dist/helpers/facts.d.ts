declare function applyFacts(model: any): any;
declare function warnUnreadRenames(model: any, log: any): void;
declare function warnRequiredCredentials(model: any, log: any): void;
declare function variableDefault(decl: any): string;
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
export { applyFacts, fact, refuseRootPlan, unsignedDigests, variableDefault, warnRequiredCredentials, warnUnreadRenames, warnServerSets, warnUnsignedDigests, };
