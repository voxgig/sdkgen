type CanonLang = 'ts' | 'js' | 'py' | 'php' | 'rb' | 'lua' | 'go' | 'csharp' | 'java' | 'kotlin' | 'scala' | 'swift' | 'dart' | 'rust' | 'c' | 'cpp' | 'elixir';
declare const CANON_TYPE: Record<string, Record<CanonLang, string>>;
declare const CANON_ANY: Record<CanonLang, string>;
declare const CANON_UNION_JOIN: Partial<Record<CanonLang, string>>;
declare const PANDAS_DTYPE: Record<string, string>;
declare function canonToDtype(sentinel: unknown): string;
export { CANON_TYPE, CANON_ANY, CANON_UNION_JOIN, PANDAS_DTYPE, canonToDtype, };
export type { CanonLang, };
