declare function returnsEntity(model: any, name: string): boolean;
declare function hasDirect(model: any, name: string): boolean;
declare function hasEntityOp(model: any): boolean;
declare function titles(targets: any[]): string;
declare function setupItems(model: any, targets: any[], tags: string): {
    title: string;
    install: string;
    client: string;
}[];
declare function agentPrompt(model: any, targets: any[]): string;
declare const ReadmeAgentSetup: import("jostraca").Component<any, never, never>;
export { ReadmeAgentSetup, agentPrompt, hasDirect, hasEntityOp, returnsEntity, setupItems, titles, };
