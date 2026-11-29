declare function setupItems(model: any, targets: any[], tags: string): {
    title: string;
    install: string;
    client: string;
}[];
declare function agentPrompt(model: any, targets: any[]): string;
declare const ReadmeAgentSetup: import("jostraca").Component<any, never, never>;
export { ReadmeAgentSetup, agentPrompt, setupItems, };
