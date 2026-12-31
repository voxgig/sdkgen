type Unreachable = {
    flow: string;
    step: number;
    op: string;
};
declare function guardFlowSteps(model: any, log?: any, dropped?: Set<string>): Unreachable[];
declare function fillFileSteps(kit: any): void;
declare function warnUntaggedWrites(model: any, log: any): string[];
export type { Unreachable, };
export { fillFileSteps, guardFlowSteps, warnUntaggedWrites, };
