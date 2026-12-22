
import { test, describe } from 'node:test'
import assert from 'node:assert/strict'

import Fs from 'node:fs'
import Path from 'node:path'

import { shippedProvides } from '../dist/helpers/applicability.js'


// D37's first check, ahead of the moved-options lane: in a target that reads
// its options through the table, no source reads one from the options map.
// Only the files that build the table and read it may walk that map.

const SDK = Path.resolve(__dirname, '..', 'project', '.sdk')

// Sources that emit tests or documents are outside the scan.
const SKIP = /(^|[\\/])(Test|Readme|fileexample)[^\\/]*$|\.test\.fragment\./

const JS_FORMS: [string, RegExp][] = [
  ['a derived value in the options map', /__derived__/],
  ['the options map on a context', /\b_?(ctx|rootctx)\??\.options\b(?!\s*=[^=])/],
  ['the copy options() hands a caller', /\b_?client\??\.options\(\)/],
  ['the client\'s own options map', /\b_client\??\._options\b/],
  ['an option by a literal key in a map', /\bget(prop|path)\(\s*(ctx\.)?options\b/],
  ['a config default by its id', /\bconfig\??\.options\??\.\w/],
  ['a credential key constant', /\bOPTION_(apikey|secret)\b/],
  ['a spec default by a literal key', /\bOPTSPEC(\s+as\s+any\))?\??\.\??(\w|\[)/],
]

const JAVA_FORMS: [string, RegExp][] = [
  ['a derived value in the options map', /__derived__/],
  ['the options map on a context', /\b(ctx|rootctx)\.options\b(?!\s*=[^=])/],
  ['the copy optionsMap() hands a caller', /\bclient\.optionsMap\(\)/],
  ['an option by a literal key in a map', /\bget(prop|path)\(\s*(ctx\.)?options\b/],
  ['a config default by its id', /\bconfig\.get\("options"\)/],
  ['a credential key constant', /\bOPTION_(APIKEY|SECRET)\b/],
  ['a spec default by a literal key', /\bSchema\.optspec\(\)\.get\(/],
]

// scala reads its spec as a value, where java calls a method.
const SCALA_FORMS: [string, RegExp][] = [
  ['a derived value in the options map', /__derived__/],
  ['the options map on a context', /\b(ctx|rootctx)\.options\b(?!\s*=[^=])/],
  ['the copy options() hands a caller', /\bclient\.options\(\)/],
  ['an option by a literal key in a map', /\bget(prop|path)\(\s*(ctx\.)?options\b/],
  ['a config default by its id', /\bconfig\.get\("options"\)/],
  ['a credential key constant', /\bOPTION_(APIKEY|SECRET)\b/],
  ['a spec default by a literal key', /\bSchema\.optspec\.get\(/],
]

// A kotlin assignment builds the context; a nullable read is the same read.
const KOTLIN_FORMS: [string, RegExp][] = [
  ['a derived value in the options map', /__derived__/],
  ['the options map on a context', /\b(ctx|rootctx)\??\.options\b(?!\s*=[^=])/],
  ['the copy options() hands a caller', /\bclient(!!|\?)?\.options\(\)/],
  ['an option by a literal key in a map', /\bget(prop|path)\(\s*(ctx\??\.)?options\b/],
  ['a config default by its id', /\bconfig\??\.get\(\s*"options"\s*\)|\bconfig\??\[\s*"options"\s*\]/],
  ['a credential key constant', /\bOPTION_(APIKEY|SECRET)\b/],
  ['a spec default by a literal key', /\bSchema\.optspec\s*(\[|\??\.get\()/],
]

const KOTLIN_CLIENT_MAP =
  /\bget(prop|path)\(\s*this\.options\b|\bthis\.options\s*(\[|\??\.get\()|=\s*this\.options\s*$/

const PY_FORMS: [string, RegExp][] = [
  ['a derived value in the options map', /__derived__/],
  ['the options map on a context', /\b_?(ctx|rootctx)\.options\b(?!\s*=[^=])/],
  ['the copy options_map() hands a caller', /\b_?client\.options_map\(\)/],
  ['the client\'s own options map', /\b_client\._options\b/],
  ['an option by a literal key in a map', /\bget(prop|path)\(\s*(ctx\.)?options\b/],
  ['a config default by its id', /\bconfig(\.get\(\s*["']options["']|\[\s*["']options["']\s*\])/],
  ['a credential key constant', /\bOPTION_(APIKEY|SECRET)\b/],
  ['a spec default by a literal key', /\bOPTSPEC(\.get\(|\[)/],
]

const RB_FORMS: [string, RegExp][] = [
  ['a derived value in the options map', /__derived__/],
  ['the options map on a context', /\b_?(ctx|rootctx)&?\.options\b(?!\s*=[^=])/],
  ['the copy options_map hands a caller', /\bclient&?\.options_map\b/],
  ['an option by a literal key in a map', /\bget(prop|path)\(\s*(ctx&?\.)?options\b/],
  ['a config default by its id', /\bconfig\[\s*["']options["']\s*\]/],
  ['a credential key constant', /\bOPTION_(APIKEY|SECRET)\b/],
  ['a spec default by a literal key', /\bOPTSPEC\s*\[/],
]

const PHP_FORMS: [string, RegExp][] = [
  ['a derived value in the options map', /__derived__/],
  ['the options map on a context', /(\$|->)_?(ctx|rootctx)->options\b(?!\s*=[^=])/],
  ['the copy options_map() hands a caller', /->options_map\(\)/],
  ['an option by a literal key in a map', /\bget(prop|path)\(\s*\$(ctx->)?options\b/i],
  ['a config default by its id',
    /\bconfig(\(\))?\s*\[\s*['"]options['"]\s*\]|\bget(prop|path)\(\s*\$(ctx->)?config\s*,\s*['"]options\b/i],
  ['a credential key constant', /\bOPTION_(APIKEY|SECRET)\b/],
  ['a spec default by a literal key', /::optspec\(\)\s*\[/],
]

const PERL_FORMS: [string, RegExp][] = [
  ['a derived value in the options map', /__derived__/],
  ['the options map on a context',
    /\$_?(ctx|rootctx)->\{options\}(?!\s*=[^=~])|\{_?rootctx\}\s*(->)?\s*\{options\}(?!\s*=[^=~])/],
  ['the copy options_map() hands a caller', /->options_map\b/],
  ['an option by a literal key in a map', /\b(gpath|gp|getpath|getprop)\(\s*\$(ctx->\{)?options\b/],
  ['a config default by its id',
    /\{config\}\s*(->)?\s*\{options\}|\$config->\{options\}|\b(gpath|gp|getpath|getprop)\(\s*\$(ctx->\{)?config\}?\s*,\s*'options\b/],
  ['a credential key constant', /\$OPTION_(APIKEY|SECRET)\b/],
  ['a spec default by a literal key', /\boptspec\(\)\s*->\s*\{/],
]

// A rust context holds its options in a RefCell, and a borrow_mut builds it.
// A feature reads its own options by key, so only the client's map is a form.
const RUST_FORMS: [string, RegExp][] = [
  ['a derived value in the options map', /__derived__/],
  ['the options map on a context', /\b(ctx|rootctx)\.options(\.borrow)?\(\)/],
  ['the copy options_map() hands a caller', /\.options_map\(\)/],
  ['an option by a literal key in a map', /\bvs::get_prop\(\s*&?options\b|\bgetpath\(&\[[^\]]*\],\s*&?options\b/],
  ['a config default by its id',
    /\bgetpath\(&\["options"|\bgetp\(\s*&?(ctx\.)?config(\.borrow\(\))?\s*,\s*"options"\s*\)/],
  ['a credential key constant', /\bOPTION_(APIKEY|SECRET)\b/],
  ['a spec default by a literal key', /\boptspec\(\)\s*,\s*"/],
]

// An assignment builds the context or the client; the copy clones the client's own map.
const C_FORMS: [string, RegExp][] = [
  ['a derived value in the options map', /__derived__/],
  ['the options map on a context', /\b(ctx|rootctx)->options\b(?!\s*=[^=])/],
  ['the copy sdk_options_map() hands a caller', /\bsdk_options_map\((?!ProjectNameSDK\*)/],
  ['the client\'s options map', /(?<!voxgig_clone\()\b(sdk|client(\([^)]*\))?)->_?options\b(?!\s*=[^=])/],
  ['a config default by its id', /\bget\w*\(\s*(ctx->)?config\s*,\s*"options"/],
  ['a credential key constant', /\bOPTION_(APIKEY|SECRET)\b/],
  ['a spec default by a literal key', /\bget\w*\(\s*shared_optspec\(\)\s*,\s*"/],
]

// A zig feature reads its own options by key, from a map named as the
// client's was, so a literal key is an option read only where it names a
// client option.
const ZIG_OPTION_KEY = '"(apikey|secret|base|prefix|suffix|server|headers|params|auth|allow|system|tls|maxBuffer|feature|clean|test|utility|extend)"'
const ZIG_FORMS: [string, RegExp][] = [
  ['a derived value in the options map', /__derived__/],
  ['the options map on a context', /\b(ctx|rootctx)\.options\b(?!\s*=[^=])/],
  ['the copy options_map() hands a caller', /\.options_map\(\)/],
  ['an option by a literal key in a map', new RegExp(
    '\\bget(p|_str|_bool)\\(\\s*(options|opts)\\b\\s*,\\s*' + ZIG_OPTION_KEY +
    '|\\bgetpath\\(&\\.\\{\\s*' + ZIG_OPTION_KEY + '[^}]*\\},\\s*(options|opts)\\b')],
  ['a config default by its id', /\bget(p|path)\((&\.\{\s*"options"|\s*(ctx\.)?config\s*,\s*"options")/],
  ['a credential key constant', /\bOPTION_(APIKEY|SECRET)\b/],
  ['a spec default by a literal key', /\bget(p|path)\(\s*(schema\.)?shared_optspec\(\)\s*,\s*"/],
]

// A nil check or an assignment builds the context; it reads no option.
const GO_FORMS: [string, RegExp][] = [
  ['a derived value in the options map', /__derived__/],
  ['the options map on a context', /\b(ctx|rootctx)\.Options\b(?!\s*(=[^=]|[!=]=\s*nil\b))/],
  ['the copy OptionsMap() hands a caller', /\.OptionsMap\(\)/],
  ['an option by a literal key in a map', /\bGet(Prop|Path)\(\s*(ctx\.)?options\b/],
  ['a config default by its id',
    /\b[cC]onfig\s*\[\s*"options"\s*\]|\bGet(Prop|Path)\(\s*(ctx\.)?[cC]onfig\s*,\s*(\[\]any\{\s*)?"options\b/],
  ['a credential key constant', /\boption(Apikey|Secret)\b/],
  ['a spec default by a literal key', /\bOPTSPEC\s*\[|\bGet(Prop|Path)\(\s*(core\.)?OPTSPEC\b/],
]

// A consumer reads no option. It sets those its client takes, from flags and
// the environment, each at the path its record gives, never at a literal key.
const GO_CONSUMER_FORMS: [string, RegExp][] = [
  ...GO_FORMS,
  ['an option set at its default path',
    /\bf?opts\[\s*"(apikey|secret|server|base|feature)"\s*\]\s*=|map\[string\]any\{\s*"(apikey|secret|server|base)"\s*:/],
]

// A cpp feature reads its own options from a map named as the client's is, so
// a literal key is an option read only where it names a client option.
const CPP_FORMS: [string, RegExp][] = [
  ['a derived value in the options map', /__derived__/],
  ['the options map on a context', /\b(ctx|rootctx)->options\b(?!\s*=[^=])/],
  ['the copy the client hands a caller', /\bclient->options\b(?!\s*=[^=])|(->|\.)optionsMap\(\)/],
  ['an option by a literal key in a map',
    /\b(getp|mapget|Struct::getpath|Struct::getprop)\(\s*(ctx->|rootctx->)?(options|opts)\s*,\s*(\{\s*)?"(apikey|secret|base|prefix|suffix|server|headers|params|auth|allow|system|tls|maxBuffer|feature|clean|test|utility|extend)"/],
  ['a config default by its id',
    /\b(getp|mapget|Struct::getpath|Struct::getprop)\(\s*(ctx->)?config\s*,\s*(\{\s*)?"options"/],
  ['a spec default by a literal key',
    /\b(getp|mapget|Struct::getpath|Struct::getprop)\(\s*sharedOptspec\(\)\s*,\s*(\{\s*)?"/],
]

// A clojure context is an atom read with oget, and a feature reads its own
// options from a map named as the client's is, so a literal key is an option
// read only where it names a client option. The accessor itself is no read.
const CLJ_FORMS: [string, RegExp][] = [
  ['a derived value in the options map', /__derived__/],
  ['the options map on a context',
    /\((core\/)?oget\s+\S+\s+:options\)|\(:options\s+@_?(ctx|rootctx)\b|\bctx-options\b/],
  ['the copy client-options-map hands a caller',
    /(?<!\(defn options-map \[client\] )\((core\/)?client-options-map\s/],
  ['an option by a literal key in a map',
    /\(vs\/get(prop|path)\s+(opts|options)\s+"(apikey|secret|base|prefix|suffix|server|headers|params|auth|allow|system|tls|maxBuffer|feature|clean|test|utility|extend)\b/],
  ['a config default by its id', /\(vs\/get(prop|path)\s+(\((core\/)?oget\s+\S+\s+:config\)|config)\s+"options\b/],
  ['a credential key constant', /\bOPTION-(APIKEY|SECRET)\b/],
  ['a spec default by a literal key', /\(vs\/get(prop|path)\s+(\(optspec\)|@optspec-parsed)\s+"/],
]

// A swift feature reads its own options from a map named as the client's is,
// so a literal key is an option read only where it names a client option.
const SWIFT_FORMS: [string, RegExp][] = [
  ['a derived value in the options map', /__derived__/],
  ['the options map on a context', /\b(ctx|rootctx)\??\.options\b(?!\s*=[^=])/],
  ['the copy options() hands a caller', /\bclient\??\.options\(\)/],
  ['an option by a literal key in a map',
    /\b(gp|gpath|getprop|getpath)\(\s*(\.map\()?options\)?\s*,\s*(\.string\()?"(apikey|secret|base|prefix|suffix|server|headers|params|auth|allow|system|tls|maxBuffer|feature|clean|test|utility|extend)"/],
  ['a config default by its id', /\b(gp|gpath|getprop|getpath)\(\s*(ctx\??\.)?config\s*,\s*(\.string\()?"options"/],
  ['a credential key constant', /\boption(Apikey|Secret)\b/],
  ['a spec default by a literal key', /\b(gp|gpath|getprop|getpath)\(\s*SdkSchema\.optspec\s*,/],
]

// A lua feature reads its own options from a table named as the client's is,
// so a literal key is an option read only where it names a client option.
const LUA_FORMS: [string, RegExp][] = [
  ['a derived value in the options map', /__derived__/],
  ['the options map on a context', /\b_?(ctx|rootctx)\.options\b(?!\s*=[^=])/],
  ['the copy options_map() hands a caller', /\b_?client:options_map\(\)/],
  ['an option by a literal key in a map',
    /\bvs\.get(prop|path)\(\s*(ctx\.)?(options|opts)\s*(or\s*\{\}\s*)?,\s*"(apikey|secret|base|prefix|suffix|server|headers|params|auth|allow|system|tls|maxBuffer|feature|clean|test|utility|extend)\b/],
  ['a config default by its id',
    /(?<![\w.])(ctx\.)?config\.options\b|\bget(prop|path)\(\s*(ctx\.)?config\s*,\s*["']options\b/],
  ['a credential key constant', /\bOPTION_(APIKEY|SECRET)\b/],
  ['a spec default by a literal key',
    /\bOPTSPEC\s*(\.\w|\[)|\bget(prop|path)\(\s*(schema\.)?OPTSPEC\s*(or\s*\{\}\s*)?,\s*"/],
]

// A csharp feature reads its own options from a map named as the client's is,
// so a literal key is an option read only where it names a client option.
const CSHARP_FORMS: [string, RegExp][] = [
  ['a derived value in the options map', /__derived__/],
  ['the options map on a context', /\b_?(ctx|rootctx)\??\.Options\b(?!\s*=[^=])/],
  ['the copy Options() hands a caller', /\b_?[cC]lient[?!]*\.Options\(\)/],
  ['an option by a literal key in a map',
    /(\bStructUtils\.Get(Prop|Path)\(\s*(ctx\.)?_?options\s*,\s*(StructUtils\.Jt\(\s*)?|\b_?options\??\.(GetValueOrDefault|TryGetValue|ContainsKey)\(\s*|\b_?options\s*\[\s*)"(apikey|secret|base|prefix|suffix|server|headers|params|auth|allow|system|tls|maxBuffer|feature|clean|test|utility|extend)"/],
  ['a config default by its id',
    /\bStructUtils\.Get(Prop|Path)\(\s*(ctx\.)?[cC]onfig\s*,\s*(StructUtils\.Jt\(\s*)?"options"|\b[cC]onfig\??\s*\[\s*"options"\s*\]|\b[cC]onfig\??\.(GetValueOrDefault|TryGetValue)\(\s*"options"/],
  ['a credential key constant', /\bOption(Apikey|Secret)\b/],
  ['a spec default by a literal key',
    /\bStructUtils\.Get(Prop|Path)\(\s*SdkSchema\.Optspec\b|\bSdkSchema\.Optspec\s*(\.GetValueOrDefault\(|\[)/],
]

// An assignment or a record field builds the context or the client; the copy
// clones the client's held map. A feature reads its own options by key, so a
// literal key is an option read only where it names a client option.
const OCAML_FORMS: [string, RegExp][] = [
  ['a derived value in the options map', /__derived__/],
  ['the options map on a context', /\b(ctx|rootctx)\.c_options\b(?!\s*<-)/],
  ['the copy client_options_map hands a caller', /\bclient_options_map\s+(?!\(\w+\s*:)/],
  ['the client\'s options map', /(?<!\b(clone|setp)\s+\w+)\.cl_(options|held)\b(?!\s*<-)/],
  ['an option by a literal key in a map',
    /\b(getp|getpath_s|getprop|getprop_raw|get_str_d|opt_str)\s+\(?(ctx\.c_)?(options|opts)\)?\s+(\(Str\s+)?"(apikey|secret|base|prefix|suffix|server|headers|params|auth|allow|system|tls|maxBuffer|feature|clean|test|utility|extend)\b/],
  ['a config default by its id',
    /\b(getp|getpath_s|getprop)\s+\(?(ctx\.c_)?config\)?\s+(\(Str\s+)?"options\b/],
  ['a credential key constant', /\boption_(apikey|secret)\b/],
  ['a spec default by a literal key',
    /\b(getp|getpath_s|getprop)\s+(\(\s*Sdk_schema\.opt_spec_value\s*\(\)\s*\)|opt_?spec)\s+(\(Str\s+)?"/],
]

// An elixir feature reads its own options from `opts`, so a literal key is an
// option read only off `options`; the copy clones the client's own map.
const ELIXIR_FORMS: [string, RegExp][] = [
  ['a derived value in the options map', /__derived__/],
  ['the options map on a context', /\bS\.get(prop|path)\(\s*_?(ctx|rootctx)\s*,\s*"options\b/],
  ['the client\'s options map',
    /(?<!S\.clone\()\bS\.get(prop|path)\(\s*(client|S\.getprop\(\s*ctx\s*,\s*"client"\s*\))\s*,\s*"_?options"/],
  ['the copy options_map hands a caller', /\.(options_map|opts_map)\(/],
  ['an option by a literal key in a map',
    /\bS\.get(prop|path)\(\s*options\s*,\s*"(apikey|secret|base|prefix|suffix|server|headers|params|auth|allow|system|tls|maxBuffer|feature|clean|test|utility|extend)\b/],
  ['a config default by its id',
    /\bS\.get(prop|path)\(\s*(config|S\.getprop\(\s*ctx\s*,\s*"config"\s*\))\s*,\s*"options\b/],
  ['a spec default by a literal key', /\boptspec\(\)\s*,\s*"/],
]

// The client's own map, where the client reads it rather than builds it.
const CLIENT_MAP = /\bthis\._options\??\.\w/
const PY_CLIENT_MAP = /\bself\._?options\b\s*(\.get\(|\[)|\bget(prop|path)\(\s*self\._?options\b/
const GO_CLIENT_MAP = /\bGet(Prop|Path)\(\s*sdk\.options\b|\bsdk\.options\s*\[|:=\s*sdk\.options\b/
const RB_CLIENT_MAP = /@options\b\s*\[|\bget(prop|path)\(\s*@options\b/
const PERL_CLIENT_MAP = /\$self->\{options\}\s*(->)?\s*\{|\b(gpath|gp|getpath|getprop)\(\s*\$self->\{options\}/
const CPP_CLIENT_MAP = /\b(getp|mapget|Struct::getpath|Struct::getprop)\(\s*_?options\b/
const CLJ_CLIENT_MAP = /@\(:_?options\s+client\)/
const SWIFT_CLIENT_MAP = /\b(gp|gpath|getprop|getpath)\(\s*(\.map\()?(self\.)?_options\b|=\s*(self\.)?_options\b/
const LUA_CLIENT_MAP = /\bself\._?options\b\s*(\.\w|\[)|\bget(prop|path)\(\s*self\._?options\b/
const CSHARP_CLIENT_MAP =
  /\bStructUtils\.Get(Prop|Path)\(\s*_options\b|\b_options\s*\[|\b_options\??\.(GetValueOrDefault|TryGetValue|ContainsKey)\(/
const ELIXIR_CLIENT_MAP = /\bS\.get(prop|path)\(\s*opts\s*,\s*"/

// py's, rb's, perl's and elixir's templates comment with a hash, their components as ts does.
const PY_COMMENT = /^\s*(#|\/\/|\*|\/\*)/
const LUA_COMMENT = /^\s*(--|\/\/|\*|\/\*)/

// ocaml's templates comment in brackets, their components as ts does.
const OCAML_COMMENT = /^\s*(\(\*|\/\/|\*|\/\*)/

// A target's runtime sits under `src` unless its reader names other roots.
type Reader = {
  forms: [string, RegExp][], boundary: RegExp, main: RegExp,
  roots?: string[], comment?: RegExp, client?: RegExp, skip?: RegExp,
}

const READERS: Record<string, Reader> = {
  ts: {
    forms: JS_FORMS,
    client: CLIENT_MAP,
    boundary: /[\\/]utility[\\/](MakeOptions|Option)Utility\.ts$/,
    main: /[\\/]fragment[\\/]Main\.fragment\.ts$/,
  },
  js: {
    forms: JS_FORMS,
    client: CLIENT_MAP,
    boundary: /[\\/]utility[\\/](MakeOptions|Option)Utility\.js$/,
    main: /[\\/]fragment[\\/]Main\.fragment\.js$/,
  },
  py: {
    forms: PY_FORMS,
    boundary: /[\\/]utility[\\/](make_options|option)\.py$/,
    main: /[\\/]fragment[\\/]Main\.fragment\.py$/,
    roots: ['pkg'], comment: PY_COMMENT, client: PY_CLIENT_MAP,
  },
  'py-data': {
    forms: PY_FORMS,
    boundary: /[\\/]pkg[\\/]options\.py$/,
    main: /[\\/]Main_py-data\.ts$/,
    roots: ['pkg'], comment: PY_COMMENT, client: PY_CLIENT_MAP,
  },
  // An rb template's runtime sits in its own folders, beside its tests.
  rb: {
    forms: RB_FORMS,
    boundary: /[\\/]utility[\\/](make_options|option)\.rb$/,
    main: /[\\/]fragment[\\/]Main\.fragment\.rb$/,
    roots: ['core', 'utility', 'feature'], comment: PY_COMMENT, client: RB_CLIENT_MAP,
  },
  // A java template's runtime sits in its package folders.
  java: {
    forms: JAVA_FORMS,
    boundary: /[\\/]utility[\\/](MakeOptions|Option)\.java$/,
    main: /[\\/]core[\\/]SdkClient\.java$/,
    roots: ['core', 'utility', 'feature'],
    client: /\bthis\.options\.get\(|\bget(prop|path)\(\s*this\.options\b/,
  },
  // A scala template's runtime sits in its package folders, as java's does.
  scala: {
    forms: SCALA_FORMS,
    boundary: /[\\/]utility[\\/](MakeOptions|Option)\.scala$/,
    main: /[\\/]core[\\/]SdkClient\.scala$/,
    roots: ['core', 'utility', 'feature'],
    client: /\bthis\._options\.get\(|\bget(prop|path)\(\s*this\._options\b/,
  },
  // A kotlin template's runtime sits in its package folders, as java's does.
  kotlin: {
    forms: KOTLIN_FORMS,
    boundary: /[\\/]utility[\\/](MakeOptions|Option)\.kt$/,
    main: /[\\/]core[\\/]SdkClient\.kt$/,
    roots: ['core', 'utility', 'feature'],
    client: KOTLIN_CLIENT_MAP,
  },
  // php's runtime sits in its class folders; the vendored libraries are not read.
  php: {
    forms: PHP_FORMS,
    boundary: /[\\/]utility[\\/](MakeOptions|Option)\.php$/,
    main: /[\\/]fragment[\\/]Main\.fragment\.php$/,
    roots: ['core', 'utility', 'feature'],
    client: /\$this->options\s*\[|\bget(prop|path)\(\s*\$this->options\b/i,
    skip: /^tm[\\/]php[\\/](utility[\\/]struct|feature[\\/]secrets[\\/](plugin|sekreto))[\\/]/,
  },
  // A perl template's runtime sits in its package folders, as java's does.
  perl: {
    forms: PERL_FORMS,
    boundary: /[\\/]utility[\\/](make_options|option)\.pm$/,
    main: /[\\/]fragment[\\/]Main\.fragment\.pm$/,
    roots: ['core', 'utility', 'feature'], comment: PY_COMMENT, client: PERL_CLIENT_MAP,
  },
  // A rust template's runtime sits in its module folders; the vendored libraries are not read.
  rust: {
    forms: RUST_FORMS,
    boundary: /[\\/]utility[\\/](make_options|option)\.rs$/,
    main: /[\\/]fragment[\\/]Main\.fragment\.rs$/,
    roots: ['core', 'utility', 'feature'],
    client: /\bget(p|path)\([^;]*\bself\.options\b/,
    skip: /^tm[\\/]rust[\\/](utility[\\/]voxgigstruct|feature[\\/]secrets[\\/](plugins?|sekreto))[\\/]/,
  },
  // A c template's runtime sits in its own folders, beside its tests.
  c: {
    forms: C_FORMS,
    boundary: /[\\/]utility[\\/](make_options|option)\.c$/,
    main: /[\\/]fragment[\\/]Main\.fragment\.c$/,
    roots: ['core', 'utility', 'feature'],
  },
  // A zig template's runtime sits in its own folders, beside its tests; the
  // vendored libraries are not read.
  zig: {
    forms: ZIG_FORMS,
    boundary: /[\\/]utility[\\/](make_options|option)\.zig$/,
    main: /[\\/]fragment[\\/]Main\.fragment\.zig$/,
    roots: ['core', 'utility', 'feature'],
    client: /\bget(p|path)\([^;]*\bself\.(sdkO|o)ptions\b|=\s*self\.(sdkO|o)ptions\s*;/,
    skip: /^tm[\\/]zig[\\/](utility[\\/]voxgigstruct|feature[\\/]secrets[\\/](plugins?|sekreto))[\\/]/,
  },
  // go's sources sit at the top of its tree, beside its tests.
  go: {
    forms: GO_FORMS,
    client: GO_CLIENT_MAP,
    boundary: /[\\/](utility[\\/]make_options|core[\\/]option)\.go$/,
    main: /[\\/]fragment[\\/]Main\.fragment\.go$/,
    roots: [''],
    skip: /^tm[\\/]go[\\/]test[\\/]|_test\.go$/,
  },
  // elixir's runtime sits under lib; the vendored libraries are not read.
  elixir: {
    forms: ELIXIR_FORMS,
    boundary: /[\\/]projectname[\\/](make_options|option)\.ex$/,
    main: /[\\/]fragment[\\/]Main\.fragment\.ex$/,
    roots: ['lib'], comment: PY_COMMENT, client: ELIXIR_CLIENT_MAP,
    skip: /^tm[\\/]elixir[\\/]lib[\\/](utility[\\/]struct|projectname[\\/]feature[\\/]secrets[\\/](plugin|sekreto))[\\/]/,
  },
  // ocaml's sources sit at the top of its tree, beside its tests; the vendored
  // libraries are not read.
  ocaml: {
    forms: OCAML_FORMS,
    boundary: /[\\/]sdk_(make_options|option)\.ml$/,
    main: /[\\/]Main_ocaml\.ts$/,
    roots: [''], comment: OCAML_COMMENT,
    skip: /^tm[\\/]ocaml[\\/](test|utility|feature[\\/](hmac|secrets[\\/](plugins?|sekreto)))[\\/]/,
  },
  // cpp's client sits in its core header; the vendored libraries are not read.
  cpp: {
    forms: CPP_FORMS,
    client: CPP_CLIENT_MAP,
    boundary: /[\\/]utility[\\/](make_options|option)\.(cpp|hpp)$/,
    main: /[\\/]core[\\/]types\.hpp$/,
    roots: ['core', 'utility', 'feature'],
    skip: /^tm[\\/]cpp[\\/](utility[\\/]voxgigstruct|feature[\\/](hmac|secrets[\\/](plugin|sekreto)))[\\/]/,
  },
  // A clojure template's runtime sits under src and its feature folders; the vendored libraries are not read.
  clojure: {
    forms: CLJ_FORMS,
    client: CLJ_CLIENT_MAP,
    boundary: /[\\/]src[\\/]sdk[\\/](make_options|option)\.clj$/,
    main: /[\\/]src[\\/]sdk[\\/]client\.clj$/,
    roots: ['src', 'feature'], comment: /^\s*(;|\/\/|\*|\/\*)/,
    skip: /^tm[\\/]clojure[\\/](src[\\/]voxgig|feature[\\/]secrets[\\/]voxgig)[\\/]/,
  },
  // swift's runtime sits under Sources; the vendored libraries are not read.
  swift: {
    forms: SWIFT_FORMS,
    client: SWIFT_CLIENT_MAP,
    boundary: /[\\/]utility[\\/](MakeOptions|Option)\.swift$/,
    main: /[\\/]fragment[\\/]Main\.fragment\.swift$/,
    roots: ['Sources'],
    skip: /^tm[\\/]swift[\\/]Sources[\\/]ProjectNameSDK[\\/](Struct|feature[\\/]secrets[\\/](plugins?|sekreto))[\\/]/,
  },
  // A lua template's runtime sits in its own folders, beside its tests; the vendored libraries are not read.
  lua: {
    forms: LUA_FORMS,
    boundary: /[\\/]utility[\\/](make_options|option)\.lua$/,
    main: /[\\/]fragment[\\/]Main\.fragment\.lua$/,
    roots: ['core', 'utility', 'feature'], comment: LUA_COMMENT, client: LUA_CLIENT_MAP,
    skip: /^tm[\\/]lua[\\/](utility[\\/]struct|feature[\\/](hmac[\\/]crypto|secrets[\\/](plugin|sekreto|native)))[\\/.]/,
  },
  // csharp's runtime sits in its namespace folders; the vendored libraries are not read.
  csharp: {
    forms: CSHARP_FORMS,
    client: CSHARP_CLIENT_MAP,
    boundary: /[\\/]utility[\\/](MakeOptions|Option)\.cs$/,
    main: /[\\/]fragment[\\/]Main\.fragment\.cs$/,
    roots: ['core', 'utility', 'feature'],
    skip: /^tm[\\/]csharp[\\/](utility[\\/]struct|feature[\\/]secrets[\\/](plugins?|sekreto))[\\/]/,
  },
}

// A consumer builds no table, so none of its files is exempt.
for (const consumer of ['go-cli', 'go-mcp']) {
  READERS[consumer] = {
    forms: GO_CONSUMER_FORMS,
    client: GO_CLIENT_MAP,
    boundary: /^$/,
    main: /[\\/]fragment[\\/]main\.fragment\.go$/,
    roots: [''],
  }
}


function files(dir: string): string[] {
  if (!Fs.existsSync(dir)) {
    return []
  }
  return Fs.readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    const path = Path.join(dir, entry.name)
    return entry.isDirectory() ? files(path) : [path]
  })
}


function targets(): string[] {
  return Fs.readdirSync(Path.join(SDK, 'model', 'target'))
    .filter((name) => name.endsWith('.aontu'))
    .map((name) => name.replace(/\.aontu$/, ''))
    .sort()
}


function sources(target: string): string[] {
  const reader = READERS[target]
  const roots = reader?.roots ?? ['src']
  return [...roots.flatMap((root) => files(Path.join(SDK, 'tm', target, root))),
    ...files(Path.join(SDK, 'src', 'cmp', target))]
    .filter((path) => !SKIP.test(Path.basename(path)) && !SKIP.test(path) &&
      !reader?.skip?.test(Path.relative(SDK, path)))
}


// Each line that reads an option from the options map, with what it reads.
function mapReads(target: string): string[] {
  const reader = READERS[target]
  const found: string[] = []
  for (const path of sources(target)) {
    if (reader.boundary.test(path)) {
      continue
    }
    const lines = Fs.readFileSync(path, 'utf8').split('\n')
    lines.forEach((line, i) => {
      if ((reader.comment ?? /^\s*(\/\/|\*|\/\*)/).test(line)) {
        return
      }
      const where = Path.relative(SDK, path) + ':' + (i + 1)
      for (const [what, form] of reader.forms) {
        if (form.test(line)) {
          found.push(where + ': ' + what + ': ' + line.trim())
        }
      }
      if (reader.main.test(path) && (reader.client ?? CLIENT_MAP).test(line)) {
        found.push(where + ': the client\'s own options map: ' + line.trim())
      }
    })
  }
  return found
}


describe('options are read through the table', () => {

  test('every target that reads options through the table has its read forms here', () => {
    const tabled = targets().filter((target) => shippedProvides(target).includes('option'))
    assert.ok(tabled.includes('ts') && tabled.includes('js'), JSON.stringify(tabled))
    assert.deepEqual(tabled.filter((target) => null == READERS[target]), [],
      'a target provides `option` with no read forms to scan for')
  })


  test('each form finds the read it names', () => {
    const old = [
      "const listed = options.__derived__?.scheme?.needs",
      "const base = null == ctx.spec ? ctx.options?.base : ctx.spec.base",
      "const options = this._client.options()",
      "const auth = this._client._options.auth",
      "const secret = getprop(options, OPTION_secret, NOTFOUND)",
      "const declared = ctx.config?.options?.auth",
      "if (!allowed(this._options.allow.op, 'direct')) {",
      "    numericOption((OPTSPEC as any)?.maxBuffer, 16777216))",
      "    numericOption(OPTSPEC?.maxBuffer, 16777216))",
    ]
    for (const line of old) {
      assert.ok(JS_FORMS.some(([, form]) => form.test(line)) || CLIENT_MAP.test(line), line)
    }
    assert.ok(!JS_FORMS.some(([, form]) => form.test('    this._rootctx.options = this._options')))
    assert.ok(!JS_FORMS.some(([, form]) =>
      form.test("    numericOption(getpath(OPTSPEC, OPTION['limit.buffer'].path), 16777216))")))

    const javaold = [
      'Struct.getpath(this.options, List.of("__derived__", "featureorder"));',
      'Object base = ctx.options == null ? null : ctx.options.get("base");',
      'Map<String, Object> options = ctx.client.optionsMap();',
      'Object secret = Struct.getprop(options, OPTION_SECRET, NOT_FOUND);',
      'Object configopts = ctx.config == null ? null : ctx.config.get("options");',
      'Object dflt = Schema.optspec().get("maxBuffer");',
    ]
    for (const line of javaold) {
      assert.ok(JAVA_FORMS.some(([, form]) => form.test(line)), line)
    }
    assert.ok(!JAVA_FORMS.some(([, form]) => form.test('    this.rootctx.options = this.options;')))
    assert.ok(!JAVA_FORMS.some(([, form]) =>
      form.test('        Option.walk(Schema.optspec(), Option.path("limit.buffer")),')))

    const goOld = [
      'testmode := true == vs.GetPath(options, []any{"__derived__", "testmode"})',
      'base, _ := ctx.Options["base"].(string)',
      'options := ctx.Client.OptionsMap()',
      'if name, ok := vs.GetPath(options, []any{"auth", "name"}).(string); ok && name != "" {',
      'configopts, _ := ctx.Config["options"].(map[string]any)',
      'apikey := vs.GetProp(options, optionApikey, notFound)',
      'return Allowed(vs.GetPath(sdk.options, []any{"allow", "op"}), op)',
      'options := sdk.options',
      '\t\tcore.NumericOption(core.OPTSPEC["maxBuffer"], defaultMaxBuffer, 0), 0)',
    ]
    for (const line of goOld) {
      assert.ok(GO_FORMS.some(([, form]) => form.test(line)) || GO_CLIENT_MAP.test(line), line)
    }
    const goBuilds = [
      '\tsdk.rootctx.Options = sdk.options',
      '\tif ctx.Options == nil && basectx != nil {',
      '\tout := vs.Clone(sdk.options)',
      '\tentity := core.ToMapAny(vs.GetProp(f.options, "entity"))',
      '\t\tspec[key] = core.OptionWalk(core.OPTSPEC, core.OptionPath("clean."+key))',
    ]
    for (const line of goBuilds) {
      assert.ok(!GO_FORMS.some(([, form]) => form.test(line)) && !GO_CLIENT_MAP.test(line), line)
    }

    const consumerOld = [
      '    `\\t\\topts = map[string]any{"apikey": apikey}\\n\\t}\\n` :',
      '\t\topts["base"] = base',
      '\t\t\tfopts["feature"] = map[string]any{"binary": map[string]any{"active": true}}',
    ]
    for (const line of consumerOld) {
      assert.ok(GO_CONSUMER_FORMS.some(([, form]) => form.test(line)), line)
    }
    const consumerCalls = [
      '\t\topts := map[string]any{"overwrite": overwrite}',
      '\t\t\topts["name"] = given',
      '\t\t\topts["ifMatch"] = match',
    ]
    for (const line of consumerCalls) {
      assert.ok(!GO_CONSUMER_FORMS.some(([, form]) => form.test(line)), line)
    }
  })


  test('kotlin: each form finds the read it names', () => {
    const old = [
      '  if ("hmac" == Struct.getpath(options, listOf("__derived__", "scheme", "kind"))) {',
      '    val max = Transfer.numericOption(ctx.options?.get("maxBuffer"),',
      '    val base = ctx.spec?.base ?: (ctx.options?.get("base") as? String) ?: ""',
      '  val options = ctx.client!!.options()',
      '  val options = ctx.client?.options() ?: return null',
      '  val apikey = Struct.getprop(options, OPTION_APIKEY, NOT_FOUND)',
      '    val ap = Struct.getpath(options, listOf("auth", "prefix"))',
      '    val authdecl = (ctx.config?.get("options") as? Map<*, *>)?.get("auth") as? Map<*, *>',
      '      Transfer.numericOption(Schema.optspec["maxBuffer"], 16777216L))',
    ]
    for (const line of old) {
      assert.ok(KOTLIN_FORMS.some(([, form]) => form.test(line)), line)
    }
    for (const line of [
      '    if (Struct.getpath(this.options, listOf("feature", "test", "active")) == true) {',
      '    val featureOpts = Helpers.toMapAny(Struct.getprop(this.options, "feature"))',
      '    val options = this.options',
    ]) {
      assert.ok(KOTLIN_CLIENT_MAP.test(line), line)
    }
    for (const line of [
      '    this.rootctx.options = Struct.clone(this.options) as MutableMap<String, Any?>',
      '    val out = Struct.clone(this.options)',
      '    if (this.options == null && basectx != null) {',
      '      Option.walk(Schema.optspec, Option.path("clean.$it"))',
      '    val entity = options["entity"]',
    ]) {
      assert.ok(!KOTLIN_FORMS.some(([, form]) => form.test(line)) && !KOTLIN_CLIENT_MAP.test(line), line)
    }
  })


  test('py: each form finds the read it names', () => {
    const old = [
      'testmode = vs.getpath(options, "__derived__.testmode") is True',
      'limit = numeric_option((ctx.options or {}).get("maxBuffer"), 16777216)',
      'options = ctx.client.options_map()',
      'b = vs.getprop(options, "base")',
      'co = config.get("options")',
      'secret = vs.getprop(options, OPTION_SECRET, NOT_FOUND)',
      'if vs.getpath(self.options, "feature.test.active") is True:',
      'limit = OPTSPEC.get("maxBuffer")',
    ]
    for (const line of old) {
      assert.ok(PY_FORMS.some(([, form]) => form.test(line)) || PY_CLIENT_MAP.test(line), line)
    }
    assert.ok(!PY_FORMS.some(([, form]) => form.test('        self._rootctx.options = self.options')))
    assert.ok(!PY_FORMS.some(([, form]) =>
      form.test('                vs.getpath(OPTSPEC, OPTION["limit.buffer"]["path"])):')))
  })


  test('rb: each form finds the read it names', () => {
    const old = [
      'featureorder = ProjectNameStruct.getpath(@options, "__derived__.featureorder")',
      'max = Float(ctx.options.is_a?(Hash) ? ctx.options["maxBuffer"].to_s : "", exception: false)',
      'options = ctx.client.options_map',
      'base = ProjectNameStruct.getprop(options, "base") || ""',
      'cfgopts = config["options"].is_a?(Hash) ? config["options"] : {}',
      'secret = ${spec.Name}Struct.getprop(options, OPTION_SECRET, NOT_FOUND)',
      'make_config(ProjectNameSchema::OPTSPEC["clean"])',
      'allow_op = ProjectNameStruct.getpath(@options, "allow.op")',
    ]
    for (const line of old) {
      assert.ok(RB_FORMS.some(([, form]) => form.test(line)) || RB_CLIENT_MAP.test(line), line)
    }
    const builds = [
      '    @_rootctx.options = @options',
      '    out = ProjectNameStruct.clone(@options)',
      '      numeric_option(ProjectNameStruct.getpath(ProjectNameSchema::OPTSPEC, entry["path"]), RAW_DEFAULT_MAX))',
      '    @options = options.is_a?(Hash) ? options : {}',
    ]
    for (const line of builds) {
      assert.ok(!RB_FORMS.some(([, form]) => form.test(line)) && !RB_CLIENT_MAP.test(line), line)
    }
  })


  test('perl: each form finds the read it names', () => {
    const old = [
      "  my $needs = ProjectNameHelpers::gpath($options, '__derived__.scheme.needs');",
      '  my $options = $ctx->{options} || {};',
      '  my $options = $ctx->{client}->options_map;',
      "  my $apikey = Voxgig::Struct::getprop($options, $OPTION_APIKEY, $NOT_FOUND);",
      "  my $declared = ProjectNameHelpers::gpath($ctx->{config}, 'options.auth');",
      "  return origin_of(ProjectNameHelpers::gp($ctx->{options}, 'base'));",
      "  my $limit = ProjectNameSchema::optspec()->{maxBuffer};",
    ]
    for (const line of old) {
      assert.ok(PERL_FORMS.some(([, form]) => form.test(line)), line)
    }
    for (const line of [
      "    ProjectNameHelpers::gpath($self->{options}, 'allow.op'), $op);",
      "  my $extend = $self->{options}{extend};",
    ]) {
      assert.ok(PERL_CLIENT_MAP.test(line), line)
    }
    for (const line of [
      '  $self->{_rootctx}{options} = $self->{options};',
      '  $ctx->{options} = $utility->{make_options}->($ctx);',
      '  my $out = Voxgig::Struct::clone($self->{options});',
      "  ProjectNameOption::walk(ProjectNameSchema::optspec(), $path);",
    ]) {
      assert.ok(!PERL_FORMS.some(([, form]) => form.test(line)) && !PERL_CLIENT_MAP.test(line), line)
    }
  })


  test('rust: each form finds the read it names', () => {
    const old = [
      '        let needs = match getpath(&["__derived__", "scheme", "needs"], options) {',
      '    let base = getp(&ctx.options.borrow(), "base");',
      '    let base = getp(&ctx.options(), "base");',
      '    let options = client.options_map();',
      '    let apikey = vs::get_prop(&options, &Value::str(OPTION_APIKEY), Value::str(NOT_FOUND));',
      '        let declared = getpath(&["options", "auth"], &config);',
      '        &getp(&crate::core::schema::optspec(), "maxBuffer"),',
    ]
    for (const line of old) {
      assert.ok(RUST_FORMS.some(([, form]) => form.test(line)), line)
    }
    assert.ok(READERS.rust.client?.test('        allowed(&getpath(&["allow", "op"], &self.options.borrow()), op)'))
    for (const line of [
      '        *rootctx.options.borrow_mut() = vs::clone(&opts);',
      '        vs::clone(&self.options.borrow())',
      '        &walk(&crate::core::schema::optspec(), &path("limit.buffer")),',
      '    let cb = getp(options, "onInvalid");',
    ]) {
      assert.ok(!RUST_FORMS.some(([, form]) => form.test(line)) && !READERS.rust.client?.test(line), line)
    }
  })


  test('c: each form finds the read it names', () => {
    const old = [
      '  voxgig_value* kind = getpath3(options, "__derived__", "scheme", "kind");',
      '  voxgig_value* options = ctx->client ? sdk_options_map(ctx->client) : ctx->options;',
      '  return allow_list_has(getpath2(sdk->options, "allow", "op"), op);',
      '  const char* base = get_str(e->vt->client(e)->options, "base");',
      '  const char* base = ctx->spec ? ctx->spec->base : get_str(ctx->options, "base");',
      '  voxgig_value* declared = NULL == ctx->config ? NULL : getpath2(ctx->config, "options", "auth");',
      '  voxgig_value* akey_key = voxgig_new_string(OPTION_APIKEY);',
      '  int64_t fallback = transfer_numeric_option(getp(shared_optspec(), "maxBuffer"),',
      '  voxgig_value* options = v_share(sdk->options);',
    ]
    for (const line of old) {
      assert.ok(C_FORMS.some(([, form]) => form.test(line)), line)
    }
    for (const line of [
      '  sdk->_options = opts;',
      '  rootctx->options = v_share(opts);',
      '  ctx->options = cs.options ? cs.options : (basectx ? basectx->options : voxgig_new_undef());',
      'voxgig_value* sdk_options_map(ProjectNameSDK* sdk) { return voxgig_clone(sdk->_options); }',
      '  voxgig_value* sink = getp(af->options, "sink");',
      '    option_walk(shared_optspec(), option_path("limit.buffer")), MAX_BUFFER_DEFAULT, 0);',
    ]) {
      assert.ok(!C_FORMS.some(([, form]) => form.test(line)), line)
    }
  })


  test('scala: each form finds the read it names', () => {
    const old = [
      '    Struct.getpath(this._options, java.util.List.of("__derived__", "featureorder")) match {',
      '    val options = ctx.client.options()',
      '    val max = Struct.getprop(ctx.options, "maxBuffer") match {',
      '    val base = Struct.getprop(options, "base")',
      '    val configopts = if (ctx.config == null) null else ctx.config.get("options")',
      '    val apikey = Struct.getprop(options, OPTION_APIKEY, NOT_FOUND)',
      '      Transfer.numericOption(Schema.optspec.get("maxBuffer"), DefaultMax))',
      '    this.liveopts = ctx.options',
    ]
    for (const line of old) {
      assert.ok(SCALA_FORMS.some(([, form]) => form.test(line)), line)
    }
    assert.ok(READERS.scala.client?.test(
      '    Helpers.allowed(Struct.getpath(this._options, java.util.List.of("allow", "op")), op)'))
    for (const line of [
      '    this.rootctx.options = Struct.clone(this._options).asInstanceOf[JMap[String, Object]]',
      '    Struct.clone(this._options).asInstanceOf[JMap[String, Object]]',
      '        OptionUtility.walk(Schema.optspec, OptionUtility.path("limit.buffer")),',
    ]) {
      assert.ok(!SCALA_FORMS.some(([, form]) => form.test(line)) && !READERS.scala.client?.test(line), line)
    }
  })


  test('php: each form finds the read it names', () => {
    const old = [
      "$testmode = true === Struct::getpath($options, ['__derived__', 'testmode']);",
      "$max = ProjectNameTransfer::numericOption($ctx->options['maxBuffer'] ?? null, self::MAX_BUFFER);",
      '$options = $ctx->client->options_map();',
      "$base = Struct::getprop($options, 'base');",
      "$configopts = $ctx->config['options'] ?? [];",
      "$co = \\Voxgig\\Struct\\Struct::getprop($config, 'options');",
      '$apikey = Struct::getprop($options, self::OPTION_APIKEY, self::NOT_FOUND);',
      "$dflt = ProjectNameSchema::optspec()['maxBuffer'] ?? null;",
      '$opts = $this->_rootctx->options;',
    ]
    for (const line of old) {
      assert.ok(PHP_FORMS.some(([, form]) => form.test(line)), line)
    }
    assert.ok(READERS.php.client?.test('return ProjectNamePrepareMethod::allowed(Struct::getpath($this->options, "allow.op"), $op);'))
    assert.ok(!PHP_FORMS.some(([, form]) => form.test('        $this->_rootctx->options = $this->options;')))
    assert.ok(!PHP_FORMS.some(([, form]) => form.test("        $max = is_numeric($this->options['max'] ?? null) ? (int)$this->options['max'] : 1000;")))
    assert.ok(!PHP_FORMS.some(([, form]) =>
      form.test("            ProjectNameOption::walk(ProjectNameSchema::optspec(), ProjectNameOption::path('limit.buffer')),")))
  })


  test('cpp: each form finds the read it names', () => {
    const old = [
      'Value featureOrder = Struct::getpath(options, {"__derived__", "featureorder"});',
      'Value options = ctx->options.is_map() ? ctx->options',
      'std::string base = ctx->spec ? ctx->spec->base : as_str(getp(ctx->options, "base"));',
      'Value options = ctx->client->optionsMap();',
      'liveopts_ = (nullptr != client && client->options.is_map()) ? client->options : ctx->options;',
      'Value apikey = getp(options, "apikey", Value(NOT_FOUND));',
      'std::string declared = as_str(Struct::getpath(options, {"auth", "name"}));',
      'Value sysFetch = Struct::getpath(opts, {"system", "fetch"});',
      'Value declared = Struct::getpath(ctx->config, {"options", "auth"});',
      'int64_t fallback = numericOption(getp(sharedOptspec(), "maxBuffer"), 16777216);',
    ]
    for (const line of old) {
      assert.ok(CPP_FORMS.some(([, form]) => form.test(line)), line)
    }
    assert.ok(CPP_CLIENT_MAP.test('return util::allowed(Struct::getpath(options, {"allow", "op"}), op);'))
    const builds = [
      '  rootctx->options = _options;',
      '  options = optionsMap();',
      '  Value out = Struct::clone(_options);',
      '  if (options.is_undef() && basectx) options = basectx->options;',
    ]
    for (const line of builds) {
      assert.ok(!CPP_FORMS.some(([, form]) => form.test(line)) && !CPP_CLIENT_MAP.test(line), line)
    }
    // A feature's own map, outside the client's file, where the client's form is not read.
    for (const line of [
      '    Value sink = getp(options, "sink");',
      '    Value entity = Helpers::toMapAny(getp(options, "entity"));',
      '  int64_t fallback = numericOption(optionWalk(sharedOptspec(), optionPath("limit.buffer")),',
    ]) {
      assert.ok(!CPP_FORMS.some(([, form]) => form.test(line)), line)
    }
  })


  test('clojure: each form finds the read it names', () => {
    const old = [
      '          feature-order (let [o (vs/getpath validated "__derived__.featureorder")]',
      '   (let [params (vs/getprop (oget ctx :options) "params")',
      '  (let [l (vs/getpath (ctx-options ctx) "feature.binary.hosts")]',
      '  (core/allowed? (vs/getpath (core/client-options-map client) "allow.op") op))',
      '              options (client-options-map (oget ctx :client))]',
      '        base (or (vs/getprop options "base") "")',
      '                (not (true? (vs/getpath opts "feature.hmac.active"))))',
      '          primary (where (vs/getpath config "options.auth"))]',
      '          cfgopts (let [c (vs/getprop config "options")] (if (vs/ismap c) c (vs/jm)))',
      '                  apikey (vs/getprop options OPTION-APIKEY NOT-FOUND)',
      '    (if (vs/ismap cfg) cfg (make-clean-config (vs/getprop @optspec-parsed "clean")))))',
      '  (numeric-option (vs/getprop (optspec) "maxBuffer") 16777216)))',
    ]
    for (const line of old) {
      assert.ok(CLJ_FORMS.some(([, form]) => form.test(line)), line)
    }
    assert.ok(CLJ_CLIENT_MAP.test('  (core/allowed? (vs/getpath @(:options client) "allow.op") op))'))
    const builds = [
      '    (core/oset! rootctx :options validated)',
      '    (reset! (:options client) (vs/clone validated))',
      '(defn options-map [client] (core/client-options-map client))',
      '  ([fa k] (mget (:options @fa) k))',
      '    (let [entity (let [e (vs/getprop options "entity")] (if (vs/ismap e) e (vs/jm)))]',
      '                  (numeric-option (vs/getpath (optspec) (:path (OPTION "limit.buffer"))) 16777216)))',
    ]
    for (const line of builds) {
      assert.ok(!CLJ_FORMS.some(([, form]) => form.test(line)) && !CLJ_CLIENT_MAP.test(line), line)
    }
  })


  test('swift: each form finds the read it names', () => {
    const old = [
      '  if "hmac" == gpath(options, "__derived__", "scheme", "kind").asString {',
      '    let base = ctx.spec?.base ?? gp(ctx.options, "base").asString ?? ""',
      '  let options = ctx.client?.options() ?? ctx.options ?? VMap()',
      '  let apikey = getprop(.map(options), .string(optionApikey), .string(notFound))',
      '  let auth = getprop(.map(options), .string("auth"))',
      '  let allowOp = gpath(options, "allow", "op").asString ?? ""',
      '    let authdecl = gp(gp(ctx.config, "options"), "auth").asMap',
      '  for val in [gp(ctx.options, "maxBuffer"), gp(SdkSchema.optspec, "maxBuffer")] {',
      '  return makeCleanConfig(gp(SdkSchema.optspec, "clean"))',
    ]
    for (const line of old) {
      assert.ok(SWIFT_FORMS.some(([, form]) => form.test(line)), line)
    }
    for (const line of [
      '    return allowed(gpath(_options, "allow", "op"), op)',
      '    let extend: [BaseFeature] = (gp(_options, "extend").asList?.items ?? [])',
      '    let options = self._options',
    ]) {
      assert.ok(SWIFT_CLIENT_MAP.test(line), line)
    }
    for (const line of [
      '    rootctx.options = clone(.map(_options)).asMap ?? ProjectNameSdk.VMap()',
      '    return clone(.map(_options)).asMap ?? ProjectNameSdk.VMap()',
      '    if options == nil, let b = basectx { options = b.options }',
    ]) {
      assert.ok(!SWIFT_FORMS.some(([, form]) => form.test(line)) && !SWIFT_CLIENT_MAP.test(line), line)
    }
    // A feature's own map, outside the client's file, where the client's form is not read.
    for (const line of [
      '    if let sink = gp(options, "sink").asNative as? (VMap) throws -> Void {',
      '    let entity = gp(options, "entity").asMap ?? VMap()',
      '  for val in [option(ctx, OPTION["limit.buffer"]), optionWalk(SdkSchema.optspec, optionPath("limit.buffer"))] {',
    ]) {
      assert.ok(!SWIFT_FORMS.some(([, form]) => form.test(line)), line)
    }
  })


  test('lua: each form finds the read it names', () => {
    const old = [
      '  local testmode = vs.getpath(options, "__derived__.testmode") == true',
      '  local max = xfer.numeric_option(vs.getprop(ctx.options, "maxBuffer"), MAX_BUFFER)',
      '  local base = ctx.spec ~= nil and ctx.spec.base or (ctx.options or {})["base"]',
      '  local options = ctx.client:options_map()',
      '  local options = self.client:options_map()',
      '  local b = vs.getprop(options, "base")',
      '  local declared = vs.getpath(ctx.config, "options.auth")',
      '  local apikey = vs.getprop(options, OPTION_APIKEY, NOT_FOUND)',
      '    spec = schema.OPTSPEC.clean',
      '    xfer.numeric_option(vs.getprop(schema.OPTSPEC or {}, "maxBuffer"), DEFAULT_MAX))',
    ]
    for (const line of old) {
      assert.ok(LUA_FORMS.some(([, form]) => form.test(line)), line)
    }
    for (const line of [
      '  local featureorder = vs.getpath(self.options, "__derived__.featureorder")',
      '  return helpers.allowed(vs.getpath(self.options, "allow.op"), op)',
      '    self.options["extend"] = nil',
    ]) {
      assert.ok(LUA_CLIENT_MAP.test(line), line)
    }
    for (const line of [
      '  rootctx.options = self._options',
      '  local out = vs.clone(self._options)',
      '  self.options = vs.clone(self._options)',
      '  drop(self._options, OPTION.extend.path)',
      '    xfer.numeric_option(optionmod.walk(schema.OPTSPEC, BUFFER.path), DEFAULT_MAX))',
      '  local known = type(ssl.config) == "table" and ssl.config.options or nil',
    ]) {
      assert.ok(!LUA_FORMS.some(([, form]) => form.test(line)) && !LUA_CLIENT_MAP.test(line), line)
    }
    // A feature's own map, outside the client's file, where the client's form is not read.
    assert.ok(!LUA_FORMS.some(([, form]) => form.test('  local sink = self.options["sink"]')))
  })


  test('csharp: each form finds the read it names', () => {
    const old = [
      'var featureOrder = global::Voxgig.Struct.StructUtils.GetPath(_options, Jt("__derived__", "featureorder"));',
      'var max = Util.SdkUtility.NumericOption(StructUtils.GetProp(ctx.Options, "maxBuffer"), MaxBuffer);',
      'var options = ctx.Client!.Options();',
      'var id = Filled(held) ? held! : StructUtils.GetProp(options, "apikey") as string ?? "";',
      'var name = StructUtils.GetPath(options, StructUtils.Jt("auth", "name")) as string;',
      'var basev = options.GetValueOrDefault("base") as string ?? "";',
      'var declared = StructUtils.GetPath(ctx.Config, StructUtils.Jt("options", "auth"));',
      'var cfgopts = config.TryGetValue("options", out var co) ? co : null;',
      'var apikey = StructUtils.GetProp(options, OptionApikey);',
      'var fallback = NumericOption(SdkSchema.Optspec.GetValueOrDefault("maxBuffer"), RawMaxBuffer);',
      'return MakeCleanConfig(StructUtils.GetProp(SdkSchema.Optspec, "clean"));',
    ]
    for (const line of old) {
      assert.ok(CSHARP_FORMS.some(([, form]) => form.test(line)), line)
    }
    assert.ok(CSHARP_CLIENT_MAP.test(
      'global::Voxgig.Struct.StructUtils.GetPath(_options, global::Voxgig.Struct.StructUtils.Jt("allow", "op")), op);'))
    const builds = [
      '        _rootctx.Options = global::Voxgig.Struct.StructUtils.Clone(_options) as Dictionary<string, object?>;',
      '        _options = _utility.MakeOptions(_rootctx);',
      '            Options = basectx.Options;',
      '        return global::Voxgig.Struct.StructUtils.Clone(_options) as Dictionary<string, object?>',
    ]
    for (const line of builds) {
      assert.ok(!CSHARP_FORMS.some(([, form]) => form.test(line)) && !CSHARP_CLIENT_MAP.test(line), line)
    }
    // A feature's own map, where no client option is named, and its own accessor.
    for (const line of [
      '        var options = _feature.Options().GetValueOrDefault("session") as Dictionary<string, object?>;',
      '        var entity = Helpers.ToMapAny(StructUtils.GetProp(options, "entity"))',
      '        var attempts = SdkUtility.NumericOption(options?.GetValueOrDefault("attempts"), Attempts, 1);',
      '        var fallback = NumericOption(SdkOption.Walk(SdkSchema.Optspec, SdkOption.Path("limit.buffer")), RawMaxBuffer);',
    ]) {
      assert.ok(!CSHARP_FORMS.some(([, form]) => form.test(line)), line)
    }
  })


  test('ocaml: each form finds the read it names', () => {
    const old = [
      '    let needs = match getpath_s options "__derived__.scheme.needs" with',
      '    let options = ctx.c_options in',
      '        (opt_str (getpath_s ctx.c_options "feature.idempotency") "header" ~default:"idempotency-key") in',
      '    let options = client_options_map (cc ctx) in',
      '  allow_list_has (getpath_s client.cl_options "allow.op") op',
      '          | None -> [ (!secretname, text (getp c.cl_options "apikey")) ]',
      '  match getp options "auth", getpath_s options "__derived__.scheme.kind" with',
      '  let declared = getpath_s ctx.c_config "options.auth" in',
      '       let apikey = getprop ~alt:(Str not_found) options (Str option_apikey) in',
      '  | _ -> make_clean_config (getp (Sdk_schema.opt_spec_value ()) "clean")',
    ]
    for (const line of old) {
      assert.ok(OCAML_FORMS.some(([, form]) => form.test(line)), line)
    }
    for (const line of [
      '  let rootctx = { given with c_options = clone opts } in',
      '    | _ -> (match basectx with Some b -> b.c_options | None -> Noval) in',
      '    c_point = point; c_config = config; c_entopts = entopts; c_options = options;',
      '  (match opts with Map o -> List.iter (fun (k, v) -> setp client.cl_held k v) o.entries | _ -> ());',
      '  match clone client.cl_held with Map _ as m -> m | _ -> empty_map ()',
      'let client_options_map (client : sdk_client) : value =',
      '    (Sdk_binary.numeric_option (Sdk_option.walk (Sdk_schema.opt_spec_value ()) limit.oe_keys) default_max)',
      '    if getp opts "offline" = Bool true then begin',
      '      let entity = match getp opts "entity" with Map _ as m -> m | _ -> empty_map () in',
    ]) {
      assert.ok(!OCAML_FORMS.some(([, form]) => form.test(line)), line)
    }
  })


  test('elixir: each form finds the read it names', () => {
    const old = [
      'feature_order = S.getpath(opts, "__derived__.featureorder")',
      'numeric_option(S.getprop(S.getprop(ctx, "options"), "maxBuffer"), dflt)',
      'Utility.allowed?(S.getpath(S.getprop(client, "options"), "allow.op"), op)',
      'opts = if S.ismap(opts), do: opts, else: S.getprop(S.getprop(ctx, "client"), "options")',
      'options = H.opts_map(S.getprop(ctx, "client"))',
      'options = ProjectName.options_map(S.getprop(f, "client"))',
      'id = if filled?(held), do: held, else: str(S.getprop(options, "apikey"))',
      'declared = S.getpath(S.getprop(ctx, "config"), "options.auth")',
      'dflt = numeric_option(S.getprop(ProjectName.Schema.optspec(), "maxBuffer"), @default_max)',
    ]
    for (const line of old) {
      assert.ok(ELIXIR_FORMS.some(([, form]) => form.test(line)), line)
    }
    assert.ok(ELIXIR_CLIENT_MAP.test('given = S.getprop(opts, "extend")'))
    const builds = [
      '    S.setprop(rootctx, "options", opts)',
      '    out = S.clone(S.getprop(client, "_options"))',
      '    S.setprop(ctx, "options", inh_map.("options"))',
      '  defdelegate opts_map(client), to: ProjectName, as: :options_map',
      '  def options_map(client) do',
    ]
    for (const line of builds) {
      assert.ok(!ELIXIR_FORMS.some(([, form]) => form.test(line)) && !ELIXIR_CLIENT_MAP.test(line), line)
    }
    // A feature's own map, which a feature reads by its own keys.
    for (const line of [
      '        headers = S.getprop(opts, "headers")',
      '    path = S.getprop(opts, "path")',
      '    dflt = numeric_option(O.walk(ProjectName.Schema.optspec(), O.path("limit.buffer")), @default_max)',
    ]) {
      assert.ok(!ELIXIR_FORMS.some(([, form]) => form.test(line)), line)
    }
  })


  test('zig: each form finds the read it names', () => {
    const old = [
      '    const kind = h.getpath(&.{ "__derived__", "scheme", "kind" }, options);',
      '    return @intCast(transfer.numericOption(h.getp(ctx.options, "maxBuffer"), spec, 0));',
      '    const options: Value = if (ctx.client) |client| client.options_map() else ctx.options;',
      '    const apikey = vs.getprop(h.A(), options, h.vstr(OPTION_APIKEY), h.vstr(NOT_FOUND)) catch h.vstr(NOT_FOUND);',
      '    const primary = scheme_where(h.getpath(&.{ "options", "auth" }, config));',
      '    var cfgopts: Value = switch (h.to_map(h.getp(config, "options"))) {',
      '    const spec = transfer.numericOption(h.getp(schema.shared_optspec(), "maxBuffer"), DEFAULT_MAX_BUFFER, 0);',
      '            .{ "base", h.getp(options, "base") },',
      '    const opts = h.getpath(&.{ "feature", "binary" }, options(ctx));',
      '    return switch (getpath(&.{ "feature", "secrets", "active" }, options)) {',
    ]
    for (const line of old) {
      assert.ok(ZIG_FORMS.some(([, form]) => form.test(line)), line)
    }
    for (const line of [
      '        return h.allow_list_has(h.getpath(&.{ "allow", "op" }, self.options), op);',
      '        const options = self.options;',
    ]) {
      assert.ok(READERS.zig.client?.test(line), line)
    }
    for (const line of [
      '        rootctx.options = h.clone(opts);',
      '        return h.clone(self.sdkOptions);',
      '        const options: Value = ctxspec.options orelse (if (basectx) |b| b.options else h.vnull());',
      '    const spec = transfer.numericOption(option.walk(schema.shared_optspec(), option.path("limit.buffer")), DEFAULT_MAX_BUFFER, 0);',
      '        const entity: Value = switch (h.to_map(h.getp(options, "entity"))) {',
      '    const f = h.getp(options, "sleep");',
    ]) {
      assert.ok(!ZIG_FORMS.some(([, form]) => form.test(line)) && !READERS.zig.client?.test(line), line)
    }
  })


  for (const target of Object.keys(READERS)) {
    test(target + ': no template or component reads an option the old way', () => {
      assert.ok(0 < sources(target).length, target + ': no sources to scan')
      assert.deepEqual(mapReads(target), [])
    })
  }
})
