type FileMethod = 'bytes' | 'put' | 'info' | 'stream' | 'open' | 'pipe' | 'save' | 'saveInto';
type ResumeMethod = 'token';
type SessionMethod = 'send' | 'token' | 'resume';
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
    methods: Record<FileMethod, FileMethodDoc> & Partial<Record<ResumeMethod, FileMethodDoc>>;
    control?: string;
    read?: string;
    made?: string;
    write?: string;
    resumeOption?: {
        keep: string;
        error: string;
        resume?: string;
        call?: string;
    };
    resume?: string;
    session?: Record<SessionMethod, FileMethodDoc>;
    sessionExample?: string;
};
declare function fileMethods(model: any, target: any): {
    feature: boolean;
    plugins: string[];
    methods: (FileMethod | ResumeMethod)[];
};
declare function fileEntities(entities: any[]): any[];
declare const ReadmeRefFiles: import("jostraca").Component<any, never, never>;
declare const ReadmeRefSession: import("jostraca").Component<any, never, never>;
declare const ReadmeEntityFiles: import("jostraca").Component<any, never, never>;
declare const ReadmeFeatureFiles: import("jostraca").Component<any, never, never>;
export type { FileLang, FileMethod, FileMethodDoc, ResumeMethod, SessionMethod, };
export { ReadmeRefFiles, ReadmeRefSession, ReadmeEntityFiles, ReadmeFeatureFiles, fileEntities, fileMethods, };
