import type { BinarySlot, SlotOptions, SlotWay } from '../helpers/opShape';
type FileMethod = 'bytes' | 'put' | 'info' | 'stream' | 'open' | 'pipe' | 'save' | 'saveInto';
type ResumeMethod = 'token';
type LinkMethod = 'link';
type PluginMethod = ResumeMethod | LinkMethod;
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
    methods: Record<FileMethod, FileMethodDoc> & Partial<Record<PluginMethod, FileMethodDoc>>;
    control?: string;
    far?: string;
    farOptions?: string;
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
    methods: (FileMethod | PluginMethod)[];
    links?: SlotWay[];
};
declare function byLink(slot: BinarySlot, way: SlotWay): boolean;
declare function fileEntities(entities: any[], opts?: SlotOptions): any[];
declare const ReadmeRefFiles: import("jostraca").Component<any, never, never>;
declare const ReadmeRefSession: import("jostraca").Component<any, never, never>;
declare const ReadmeEntityFiles: import("jostraca").Component<any, never, never>;
declare const ReadmeFeatureFiles: import("jostraca").Component<any, never, never>;
export type { FileLang, FileMethod, FileMethodDoc, LinkMethod, ResumeMethod, SessionMethod, };
export { ReadmeRefFiles, ReadmeRefSession, ReadmeEntityFiles, ReadmeFeatureFiles, byLink, fileEntities, fileMethods, };
