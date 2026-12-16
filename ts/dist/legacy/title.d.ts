declare const LANG_LABEL: Record<string, string>;
declare function langLabel(target: string): string;
declare function legacyTitle(origin: string): string | undefined;
export { LANG_LABEL, langLabel, legacyTitle, };
