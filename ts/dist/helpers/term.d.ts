declare const SURFACE_TERM: Map<string, {
    since: string;
    word: string;
    noun: string;
}>;
declare const TERM_SINCE = "4.80.0";
declare function ownTerm(decl: any): {
    word: string;
    noun: string;
} | null;
declare function termFacts(target: any): void;
export { SURFACE_TERM, TERM_SINCE, ownTerm, termFacts, };
