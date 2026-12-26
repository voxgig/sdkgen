type Term = {
    word: string;
    noun: string;
};
declare function legacyConsumer(origin: string): {
    surface: string;
    consumes: string;
};
declare function legacyTerm(origin: string, surface: string): Term | undefined;
export { legacyConsumer, legacyTerm, };
