import type { ExampleInput, Grammar } from '../helpers/exampleCall';
type CallLang = 'c' | 'clojure' | 'cpp' | 'csharp' | 'elixir' | 'java' | 'kotlin' | 'ocaml' | 'perl' | 'rust' | 'scala' | 'swift' | 'zig';
declare const VAR_NAME: Record<CallLang, (name: string) => string>;
declare const FACTORY: Record<CallLang, (x: ExampleInput) => string>;
declare const GRAMMAR: Record<CallLang, Grammar>;
export { VAR_NAME, FACTORY, GRAMMAR, };
