type FileMethod = 'bytes' | 'put' | 'info' | 'stream' | 'open' | 'pipe' | 'save' | 'saveInto';
type FileMethodDoc = {
    name: string;
    sig: string;
    returns: string;
    desc: string;
};
type FileLang = {
    fence: string;
    data: string;
    handle: (slot: string) => string;
    methods: Record<FileMethod, FileMethodDoc>;
    control?: string;
    read?: string;
    write?: string;
};
declare function fileMethods(model: any, target: any): {
    feature: boolean;
    plugins: string[];
    methods: FileMethod[];
};
declare const ReadmeRefFiles: import("jostraca").Component<any, never, never>;
declare const ReadmeEntityFiles: import("jostraca").Component<any, never, never>;
declare const ReadmeFeatureFiles: import("jostraca").Component<any, never, never>;
export type { FileLang, FileMethod, FileMethodDoc, };
export { ReadmeRefFiles, ReadmeEntityFiles, ReadmeFeatureFiles, fileMethods, };
