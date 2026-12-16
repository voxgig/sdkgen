declare function explainFeatureClass(lang: string, point: string, spec: string, extra?: string): string;
declare function explainState(op: string, fence: string, code: string, make: string): string;
declare function explainDirect(direct: string, prepare: string): string;
declare const ReadmeExplanation: import("jostraca").Component<any, never, never>;
export { ReadmeExplanation };
export { explainFeatureClass, explainState, explainDirect, };
