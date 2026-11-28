type DocFinding = {
    point: 'doc-link-dangling' | 'doc-table-broken';
    file: string;
    line: number;
    note: string;
};
declare function slug(heading: string): string;
declare function anchors(text: string): Set<string>;
type DocInputs = {
    written: Set<string>;
    copied: string[];
    docs: Map<string, string>;
};
declare function docInputs(root: any, folder: string, into?: DocInputs): DocInputs;
declare function docFindings(root: any, folder: string, onDisk: (path: string) => boolean, dryrun?: boolean): DocFinding[];
declare function inputFindings(inputs: DocInputs, folder: string, onDisk: (path: string) => boolean, dryrun?: boolean): DocFinding[];
export { anchors, docFindings, docInputs, inputFindings, slug, };
export type { DocFinding, DocInputs };
