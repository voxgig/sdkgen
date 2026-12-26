type OptionDoc = {
    name: string;
    id: string;
    group: string;
    type: string;
    typeCell: string;
    value: string;
    desc: string;
    credential: boolean;
};
declare function optionDocs(model: any, omit?: string[], target?: any): OptionDoc[];
declare const ReadmeRefOptions: import("jostraca").Component<any, never, never>;
export { ReadmeRefOptions, optionDocs, };
export type { OptionDoc };
