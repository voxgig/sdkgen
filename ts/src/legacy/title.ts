/* Copyright (c) 2024-2026 Voxgig Ltd, MIT License */


// A target's display name when its model declares no title, by the target's
// origin. A test holds each equal to the title its bundled model declares.
const LANG_LABEL: Record<string, string> = {
  c: 'C',
  clojure: 'Clojure',
  cpp: 'C++',
  csharp: 'C#',
  elixir: 'Elixir',
  go: 'Go',
  'go-cli': 'Go CLI',
  'go-mcp': 'Go MCP server',
  java: 'Java',
  js: 'JavaScript',
  kotlin: 'Kotlin',
  lua: 'Lua',
  ocaml: 'OCaml',
  perl: 'Perl',
  php: 'PHP',
  py: 'Python',
  'py-data': 'Python Data',
  rb: 'Ruby',
  rust: 'Rust',
  scala: 'Scala',
  swift: 'Swift',
  ts: 'TypeScript',
  zig: 'Zig',
}


function langLabel(target: string): string {
  return LANG_LABEL[target] || target
}


function legacyTitle(origin: string): string | undefined {
  return Object.prototype.hasOwnProperty.call(LANG_LABEL, origin) ? LANG_LABEL[origin] : undefined
}


export {
  LANG_LABEL,
  langLabel,
  legacyTitle,
}
