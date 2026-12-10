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
declare function optionDocs(model: any, omit?: string[]): OptionDoc[];
type ClientOption = {
    name: string;
    id: string;
    type: string;
    desc: string;
};
declare function clientOptions(model: any, omit?: string[]): ClientOption[];
declare const ReadmeRefOptions: import("jostraca").Component<any, never, never>;
export { ReadmeRefOptions, clientOptions, optionDocs, };
export type { ClientOption, OptionDoc };
