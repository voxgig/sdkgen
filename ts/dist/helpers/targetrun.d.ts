import type { Claims } from './generated';
import type { DocInputs } from './doccheck';
type Merged = {
    jres: any;
    claims: Claims;
    docs: DocInputs;
    passes: number;
};
declare function ownerTarget(spec: any, targets: Set<string>): string | undefined;
declare function generateByTarget(spec: {
    jostraca: any;
    jopts: any;
    define: () => any;
    targets: string[];
    folder: string;
    fs: any;
    dryrun: boolean;
    callsites: boolean;
    each: (jres: any) => void;
}): Promise<Merged>;
export type { Merged, };
export { generateByTarget, ownerTarget, };
