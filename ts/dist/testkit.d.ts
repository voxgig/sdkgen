import type { ExternalOverride } from './helpers/placement';
import type { TextFinding, TextGuardOptions } from './helpers/textguard';
declare const SDKGEN_ROOT: string;
declare const PLACEHOLDERS: string[];
type StageOptions = {
    dir?: string;
    name?: string;
    extra?: string;
    recordLog?: boolean;
};
type Consumer = {
    root: string;
    sdk: string;
    actx: any;
    log: any;
    addPackage: (ref: string, flags?: any) => Promise<any>;
    add: (kind: string, ref: string, flags?: any) => Promise<any>;
    bundledRef: (kind: string, name: string) => string;
    setModel: (model: any) => void;
    inSdk: (<T>(fn: () => Promise<T>) => Promise<T>) & (<T>(fn: () => T) => T);
    compile: (opts?: {
        transform?: (src: string, file: string) => string;
    }) => number;
    files: () => string[];
    cleanup: () => void;
};
declare function stageConsumer(opts?: StageOptions): Consumer;
declare function volumeKey(p: string): string;
type GenerateOptions = {
    model: any;
    root?: any;
    top?: boolean;
    allowPlaceholder?: (path: string, token: string) => boolean;
    outside?: string[];
    external?: Record<string, ExternalOverride>;
};
type GenerateResult = {
    files: Record<string, string>;
    outside: Record<string, Record<string, string>>;
    leaks: string[];
};
declare function generateInto(consumer: Consumer, opts: GenerateOptions): Promise<GenerateResult>;
declare function manifestParity(pkgRoot: string): Record<string, string>;
export type { Consumer, StageOptions, GenerateOptions, GenerateResult, TextFinding, TextGuardOptions, };
declare function textGuard(files: Record<string, string>, opts?: TextGuardOptions): TextFinding[];
export { PLACEHOLDERS, SDKGEN_ROOT, volumeKey, stageConsumer, generateInto, manifestParity, textGuard, };
