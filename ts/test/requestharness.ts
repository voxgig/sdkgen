import { ok } from 'node:assert'

import Fs from 'node:fs'
import Os from 'node:os'
import Path from 'node:path'

import { SCAFFOLD, apiKit, withoutGoColumns, kitSource } from './generateharness'


const SHAPE = { dir: 'requestshape', file: 'requests.json', slug: 'requests' }

// The targets with entity classes, which are the SDKs and not their consumers.
const SDKS = Fs.readdirSync(Path.join(SCAFFOLD, 'src', 'cmp')).filter((target) =>
  Fs.existsSync(Path.join(SCAFFOLD, 'src', 'cmp', target, `Entity_${target}.ts`))).sort()

let source: Promise<string> | null = null


// The source makeModel takes as `api`, for the definition in
// test/fixture/requestshape: apidef reads it once a process.
function requestSource(): Promise<string> {
  return source = source ?? (async () => {
    const guide = Path.resolve(__dirname, '..', 'test', 'fixture', SHAPE.dir, 'guide.aontu')
    const dir = Fs.mkdtempSync(Path.join(Os.tmpdir(), 'sdkgen-requestshape-'))
    try {
      return kitSource(SHAPE.slug, await apiKit(dir, SHAPE, Fs.readFileSync(guide, 'utf8')))
    }
    finally {
      Fs.rmSync(dir, { recursive: true, force: true })
    }
  })()
}


// `decl` is the text that declares the member, which a name in a comment has none of.
type Member = { name: string, optional: boolean, decl?: string }


// The text between `open` and the first `close` after it.
function after(text: string, open: string, close: string): string {
  const at = text.indexOf(open)
  ok(0 <= at, 'no declaration opens with ' + JSON.stringify(open))
  return text.slice(at + open.length).split(close)[0]
}


// The text between `close` and the last `open` before it, for a declaration
// that names its type last.
function before(text: string, open: string, close: string): string {
  const at = text.indexOf(close)
  ok(0 <= at, 'no declaration closes with ' + JSON.stringify(close))
  return text.slice(0, at).split(open).pop()!
}


// A member per line that `name` matches, by its first group that did.
function members(text: string, name: RegExp, optional: RegExp): Member[] {
  return text.split('\n').flatMap((line) => {
    const m = name.exec(line)
    return null == m ? [] : [{ name: m[1] ?? m[2], optional: optional.test(line), decl: line.trim() }]
  })
}


// The same for a language that writes some names in a form of its own, each with
// the name on the wire quoted in the line's comment.
function formed(text: string, name: RegExp, optional: RegExp): Member[] {
  return members(text, new RegExp('^(?=.*?//.*?"(.+)"$).|' + name.source), optional)
}


// The comment on a type.
const lead = (text: string, decl: string) => text.slice(0, text.indexOf(decl)).split('\n\n').pop()!


// The names a language cannot spell, which it writes in a comment on the type.
function noted(text: string, decl: string): Member[] {
  const names = /names are not identifiers: (.*)\.\n/.exec(lead(text, decl))?.[1].split(', ') ?? []
  return names.map((n) => ({ name: JSON.parse(n.replace(' (required)', '')), optional: !n.endsWith(')') }))
}


const NEVER = /$^/
const snake = (type: string) => type.replace(/([a-z])([A-Z])/g, '$1_$2').toLowerCase()

type Typed = {
  file: RegExp
  read: (text: string, type: string) => Member[]
  // How it declares a type without a member, where that is another form.
  bare?: (type: string) => string
  // Its types mark no member optional.
  unmarked?: boolean
}


// Every target that generates request types, and how to read one back.
const TYPED: Record<string, Typed> = {
  c: {
    file: /^entity\/types\.h$/,
    bare: (type) => `{\n  char _unused;  // placeholder: no modelled members\n} ${type};`,
    read: (text, type) => formed(before(text, 'typedef struct {', `} ${type};`), /(\w+);/, /\/\/ optional/),
  },
  cpp: {
    file: /_types\.hpp$/,
    bare: (type) => `struct ${type} {};`,
    read: (text, type) => [...formed(after(text, `struct ${type} {`, '\n};'), /(\w+);/, /\/\/ optional/),
      ...noted(text, `struct ${type} {`)],
  },
  csharp: {
    file: /^core\/\w+Types\.cs$/,
    bare: (type) => `record ${type}();`,
    read: (text, type) => [...members(after(text, `record ${type}\n{`, '\n}'), /(\w+) \{ get/, /\? \w+ \{ get/),
      ...noted(text, `public record ${type}\n`)],
  },
  elixir: {
    file: /_types\.ex$/,
    read: (text, type) => members(before(text, '@typedoc', `@type ${snake(type)} ::`), /\* `"(.+)"`/, /\(optional/),
  },
  go: {
    file: /^entity\/types\.go$/,
    read: (text, type) => members(after(withoutGoColumns(text), `type ${type} struct {`, '\n}'), /json:"([^",]+)/,
      /^\s*\w+ (?:\*|\[\]byte .*,omitempty)/),
  },
  java: {
    file: /^core\/\w+Types\.java$/, unmarked: true,
    read: (text, type) => {
      const decl = `  public record ${type}(`
      const forms = Object.fromEntries([...lead(text, decl).matchAll(/(\w+) is "(.+?)"/g)].map((m) => [m[1], m[2]]))
      return [...members(after(text, decl, ') {}').replace(/ ([\w$]+)(?:, |$)/g, ' $1;\n'), / ([\w$]+);$/, NEVER)
        .map((m) => ({ ...m, name: forms[m.name] ?? m.name })), ...noted(text, decl)]
    },
  },
  js: {
    file: /^src\/\w+Types\.js$/,
    read: (text, type) => text.includes(`{Object} ${type}\n`) ?
      members(after(text, `{Object} ${type}\n`, '*/'), /\} \[?([\w$]+)/, /\} \[/) :
      members(after(text, `@typedef ${type}\n * @type {{\n`, '}}'), /^ +(?:"(.+)"|([\w$]+))\??: /, /^ +\S+\?: /)
        .filter((m) => '$action' !== m.name),
  },
  kotlin: {
    file: /^core\/\w+Types\.kt$/, unmarked: true,
    bare: (type) => `class ${type}\n`,
    read: (text, type) => [...members(after(text, `class ${type}(`, '\n').replace(/, val /g, '\nval '),
      /val `?(\w+)/, NEVER), ...noted(text, `  data class ${type}(`)],
  },
  lua: {
    file: /_types\.lua$/,
    bare: (type) => `---@class ${type}\n\n`,
    read: (text, type) => members(after(text, `---@class ${type}\n`, '\n\n'), /@field (?:\["(.+)"\]|(\w+))/,
      /@field \S+\? /),
  },
  php: {
    file: /^types\/\w+Types\.php$/,
    read: (text, type) => [...members(after(text, `class ${type}\n{`, '\n}'), /\$(\w+)/, / = null;/),
      ...noted(text, `class ${type}\n`)],
  },
  py: {
    file: /_types\.py$/,
    read: (text, type) => ['Required', 'Optional', ''].flatMap((part) => {
      const decl = new RegExp(`^(?:class ${type + part}\\(.*|${type + part} = TypedDict\\(.*)\\n(?: {4}.*\\n)*.*`, 'm')
        .exec(text)?.[0]
      return null == decl ? [] :
        members(decl, /^ {4}(?:"(.+)"|(\w+)): /, /total=False/.test(decl) ? /./ : NEVER)
    }),
  },
  rb: {
    file: /_types\.rb$/,
    bare: (type) => `class ${type}\n  end`,
    read: (text, type) => members(before(text, '\n\n', `  ${type} = Struct.new(`).replace(/\n.*@return/g, ' @return'),
      /@!attribute \[rw\] (\S+)/, /, nil\]/),
  },
  rust: {
    file: /^entity\/types\.rs$/,
    read: (text, type) => formed(after(text, `struct ${type} {`, '\n}'), /pub (?:r#)?(\w+):/, /: Option</),
  },
  scala: {
    file: /^core\/\w+Types\.scala$/, unmarked: true,
    read: (text, type) => [...members(after(text, `class ${type}(`, '\n').replace(/, (?=`?\w+`?: )/g, '\n'),
      /^`?(\w+)`?: /, NEVER), ...noted(text, `  final case class ${type}(`)],
  },
  swift: {
    file: /\/\w+Types\.swift$/,
    read: (text, type) => formed(after(text, `struct ${type} {`, '\n}'), /var `?(\w+)/, /\?(?: {2}\/\/.*)?$/),
  },
  ts: {
    file: /^src\/\w+Types\.ts$/,
    read: (text, type) => members(after(text, `interface ${type} {`, '\n}'), /^ {2}(?:"(.+)"|([\w$]+))\??: /,
      /^ {2}\S+\?: /).filter((m) => '$action' !== m.name),
  },
}


function readType(target: string, files: Record<string, string>, type: string): Member[] {
  const found = Object.entries(files).find(([name]) =>
    name.startsWith(target + '/') && TYPED[target].file.test(name.slice(target.length + 1)))
  ok(null != found, target + ' generated no types file')
  const { bare, read } = TYPED[target]
  return null != bare && found![1].includes(bare(type)) ? [] : read(found![1], type)
}


// What `type` takes in the target's generated types, as `asDeclared` writes it.
function typeMembers(target: string, files: Record<string, string>, type: string): string[] {
  return asDeclared(target, readType(target, files, type).map((m) => m.name + (m.optional ? '?' : '')))
}


// The text that declares one member of `type` in the target's generated types.
function memberDecl(target: string, files: Record<string, string>, type: string, name: string): string {
  const [want] = asDeclared(target, [name])
  const held = readType(target, files, type).find((m) => want === asDeclared(target, [m.name])[0])
  return held?.decl ?? ''
}


// The names on the wire, `?` after an optional one, as far as the target's
// types hold them.
function asDeclared(target: string, names: string[]): string[] {
  return names.map((name) => TYPED[target].unmarked ? name.replace(/\?$/, '') : name).sort()
}


// The first bytes of an image, which no text holds.
const FILE = [0x89, 0x50, 0xff, 0x00]


// The requests a target's typed calls send: the method, the path and the query
// in order, the header and the cookie an argument went out as, the other names
// in the body, and how often the bytes of FILE are in it.
const SENT = [
  'GET /boxes/b1/items?$top=5&class=a&filter.name=n&pageSize=4&page[size]=2&page_size=3 X-Request-Id=r1 Cookie=session-id=s1',
  'POST /boxes/b1/items files,note',
  'POST /transcripts file,granularities[],image[],photo-file with 4 files',
  'POST /posters title',
  'POST /teams/t1/posters art,title',
  'PUT /posters/p1 art with 1 files',
  'POST /snapshots with 1 files',
  'POST /traces/query cursor,project_id',
  'POST /things Idempotency-Key=k1 Cookie=tenant=t1 name',
  'GET /things X-Session-Affinity=s1',
  'DELETE /things/i1 Idempotency-Key=k1',
]


type Program = { files: Record<string, string>, run: string[][] }

const typesFile = (sdk: Record<string, string>, ext: string) =>
  Object.keys(sdk).find((name) => name.endsWith('RequestsTypes' + ext))!
const packageOf = (text: string) => /^package ([\w.]+)/m.exec(text)![1]


// For each target whose toolchain checks its request types, a program that
// holds what requests of the fixture send, and the commands that compile it: a
// member the types lack, or one they still ask for, fails it.
const PROGRAMS: Record<string, (sdk: Record<string, string>) => Program> = {
  c: () => ({
    files: {
      'use.c': `#include "entity/types.h"
static BinarySource held(void) { return binary_bytes("\\x89\\xff", 2, NULL, NULL); }
ItemListMatch items(void) { return (ItemListMatch){ .box_id = "b1", .top = 5, .class = "a", .filter_name = "n",
  .page_size2 = 4, .page_size3 = 2, .page_size = 3, .x_request_id = "r1", .session_id = "s1" }; }
ItemCreateData item(void) { return (ItemCreateData){ .box_id = "b1", .files = NULL, .note = "n" }; }
TranscriptCreateData script(void) { return (TranscriptCreateData){ .photo_file = held(), .granularities = NULL }; }
PosterCreateData poster(void) { return (PosterCreateData){ .title = "t", .art = NULL }; }
PosterUpdateData redone(void) { return (PosterUpdateData){ .id = "p1", .art = held() }; }
SnapshotCreateData snapshot(void) { return (SnapshotCreateData){ .body = held() }; }
TraceListMatch traces(void) { return (TraceListMatch){ .cursor = NULL, .match = NULL, .project_id = NULL }; }
ThingCreateData thing(void) { return (ThingCreateData){ .name = "n", .idempotency_key = "k1", .tenant = "t1" }; }
`,
    },
    run: [
      ['make', 'core/prefix_api.h'],
      ['cc|gcc', '-std=c11', '-fsyntax-only', '-D_GNU_SOURCE', '-iquote', '.', '-I', 'core', '-I', 'utility/struct',
        '-I', 'feature', 'use.c'],
    ],
  }),

  cpp: () => ({
    files: {
      'use.cpp': `#include "requests_types.hpp"
using namespace sdk::types;
ItemListMatch items() { ItemListMatch m; m.box_id = "b1"; m.class_ = "a"; m.pageSize = 4; m.page_size = 3; return m; }
ItemCreateData item() { ItemCreateData d; d.box_id = "b1"; d.files = {}; d.note = "n"; return d; }
TranscriptCreateData script() { TranscriptCreateData d; d.file = std::string("\\x89\\xff", 2); d.text = "t"; return d; }
PosterCreateData poster() { PosterCreateData d; d.title = "t"; d.art = {}; return d; }
PosterUpdateData redone() { PosterUpdateData d; d.id = "p1"; d.art = std::string("\\x89\\xff", 2); return d; }
TraceListMatch traces() { TraceListMatch m; m.cursor = {}; m.match = {}; m.project_id = {}; return m; }
ThingCreateData thing() { ThingCreateData d; d.name = "n"; d.tenant = "t1"; return d; }
`,
    },
    run: [['g++|c++|clang++', '-std=c++17', '-fsyntax-only', '-iquote', '.', 'use.cpp']],
  }),

  csharp: () => ({
    files: {
      'use/Use.cs': `using RequestsSdk.Types;
public static class Use {
  public static object[] All() => new object[] {
    new ItemListMatch { box_id = "b1", @class = "a", pageSize = 4, page_size = 3 },
    new ItemCreateData { box_id = "b1", files = new List<object?> { "a" }, note = "n" },
    new TranscriptCreateData { file = new byte[] { 0x89 }, text = "t" },
    new PosterCreateData { title = "t", art = "https://art" },
    new PosterUpdateData { id = "p1", art = new byte[] { 0x89 } },
    new TraceListMatch { cursor = "c1", match = "m", project_id = "p1" },
    new ThingCreateData { name = "n", tenant = "t1" },
  };
}
`,
      'use/use.csproj': '<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><TargetFramework>net8.0</TargetFramework>' +
        '<Nullable>enable</Nullable><ImplicitUsings>enable</ImplicitUsings></PropertyGroup>' +
        '<ItemGroup><Compile Include="../core/RequestsTypes.cs" /></ItemGroup></Project>\n',
    },
    run: [['dotnet', 'build', 'use/use.csproj', '--nologo', '-v', 'quiet']],
  }),

  go: (sdk) => ({
    files: {
      'test/request_use_test.go': `package sdktest

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"reflect"
	"regexp"
	"sort"
	"strings"
	"testing"

	"${/^module (\S+)/m.exec(sdk['go.mod'])![1]}/entity"
)

func TestRequestUse(t *testing.T) {
	want := []string{
		${SENT.map((line) => JSON.stringify(line)).join(',\n\t\t')},
	}
	part := regexp.MustCompile(\` name="([^"]+)"\`)
	file := []byte{${FILE.join(', ')}}
	for _, validate := range []bool{false, true} {
		sent := []string{}
		server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			line := r.Method + " " + r.URL.Path
			query := []string{}
			for name, values := range r.URL.Query() {
				query = append(query, name+"="+strings.Join(values, ","))
			}
			sort.Strings(query)
			if 0 < len(query) {
				line += "?" + strings.Join(query, "&")
			}
			for _, header := range []string{"Idempotency-Key", "X-Session-Affinity", "X-Request-Id", "Cookie"} {
				if value := r.Header.Get(header); "" != value {
					line += " " + header + "=" + value
				}
			}
			body, _ := io.ReadAll(r.Body)
			data := map[string]any{}
			json.Unmarshal(body, &data)
			for _, found := range part.FindAllStringSubmatch(string(body), -1) {
				data[found[1]] = true
			}
			names := []string{}
			for name := range data {
				if "id" != name && "box_id" != name {
					names = append(names, name)
				}
			}
			sort.Strings(names)
			line = strings.TrimSpace(line + " " + strings.Join(names, ","))
			if held := bytes.Count(body, file); 0 < held {
				line += fmt.Sprintf(" with %d files", held)
			}
			sent = append(sent, line)
			w.Header().Set("Content-Type", "application/json")
			w.Write([]byte(map[bool]string{true: "[]", false: "{}"}["GET" == r.Method]))
		}))
		client := newClient(map[string]any{"apikey": "K", "base": server.URL,
			"feature": map[string]any{"validate": map[string]any{"active": validate}}})
		things := client.Thing(nil).(*entity.ThingEntity)
		note, tenant, session := "n", "t1", "s1"
		var cursor, project any = "c1", "p1"
		errs := []error{}
		try := func(_ any, err error) { errs = append(errs, err) }
		items := client.Item(nil).(*entity.ItemEntity)
		small, large, filter, seen := 3, 4, "n", "s1"
		try(items.ListTyped(entity.ItemListMatch{BoxId: "b1", Top: 5, Class: "a", FilterName: &filter,
			PageSize: &large, PageSize2: 2, PageSize3: &small, XRequestId: "r1", SessionId: &seen}, nil))
		try(items.CreateTyped(entity.ItemCreateData{BoxId: "b1", Files: []any{"a"}, Note: &note}, nil))
		images := []any{client.Binary.Bytes(file, nil), file}
		try(client.Transcript(nil).(*entity.TranscriptEntity).CreateTyped(
			entity.TranscriptCreateData{File: file, PhotoFile: file, Granularities: []any{"word"}, Image: &images}, nil))
		posters := client.Poster(nil).(*entity.PosterEntity)
		team := "t1"
		var link any = "https://art"
		try(posters.CreateTyped(entity.PosterCreateData{Title: "t"}, nil))
		try(posters.CreateTyped(entity.PosterCreateData{Title: "t", Art: &link, TeamId: &team}, nil))
		try(posters.UpdateTyped(entity.PosterUpdateData{Id: "p1", Art: file}, nil))
		try(client.Snapshot(nil).(*entity.SnapshotEntity).CreateTyped(entity.SnapshotCreateData{Body: file}, nil))
		try(client.Trace(nil).(*entity.TraceEntity).ListTyped(
			entity.TraceListMatch{Cursor: &cursor, ProjectId: &project}, nil))
		try(things.CreateTyped(entity.ThingCreateData{Name: "n", IdempotencyKey: "k1", Tenant: &tenant}, nil))
		try(things.ListTyped(entity.ThingListMatch{XSessionAffinity: &session}, nil))
		try(things.RemoveTyped(entity.ThingRemoveMatch{Id: "i1", IdempotencyKey: "k1"}, nil))
		server.Close()
		for _, err := range errs {
			if nil != err {
				t.Fatalf("validate %v: %v", validate, err)
			}
		}
		if !reflect.DeepEqual(want, sent) {
			t.Fatalf("validate %v: sent %q", validate, sent)
		}
	}
}
`,
    },
    run: [['go', 'test', './test/', '-count=1', '-run', '^TestRequestUse$']],
  }),

  java: (sdk) => ({
    files: {
      'core/RequestUse.java': `package ${packageOf(sdk['core/RequestsTypes.java'])};
final class RequestUse {
  static final Object[] ALL = {
    new RequestsTypes.ItemListMatch("b1", 5L, "a", 4L, 3L),
    new RequestsTypes.ItemCreateData("b1", null, java.util.List.of("a"), "n"),
    new RequestsTypes.TranscriptCreateData(new byte[] { 1 }, "t"),
    new RequestsTypes.PosterCreateData("https://art", "t", null),
    new RequestsTypes.PosterUpdateData("p1", new byte[] { 1 }, null),
    new RequestsTypes.SnapshotCreateData(null, null, new byte[] { 1 }),
    new RequestsTypes.TraceListMatch(20, "p1", null, null, null, "c1", "m"),
    new RequestsTypes.ThingCreateData("n", null, "t1"),
  };
}
`,
    },
    run: [['javac', '-d', 'use', 'core/RequestsTypes.java', 'core/RequestUse.java']],
  }),

  kotlin: (sdk) => ({
    files: {
      'core/RequestUse.kt': `package ${packageOf(sdk['core/RequestsTypes.kt'])}
val requestUse = listOf(
  RequestsTypes.ItemListMatch(box_id = "b1", \`class\` = "a", pageSize = 4, page_size = 3),
  RequestsTypes.ItemCreateData(box_id = "b1", extraTag = null, files = listOf("a"), note = "n"),
  RequestsTypes.TranscriptCreateData(file = byteArrayOf(1), text = "t"),
  RequestsTypes.PosterCreateData(art = "https://art", title = "t", team_id = null),
  RequestsTypes.PosterUpdateData(id = "p1", art = byteArrayOf(1), title = null),
  RequestsTypes.TraceListMatch(limit = 20, project_id = "p1", start_time = null, tags = null, trace_id = null,
    cursor = "c1", match = "m"),
  RequestsTypes.ThingCreateData(name = "n", note = null, tenant = "t1"),
)
`,
    },
    run: [['gradle', '--console=plain', 'compileKotlin']],
  }),

  php: () => ({
    files: {
      'use.php': `<?php
declare(strict_types=1);
use RequestsSDK\\{ItemCreateData, ItemListMatch, PosterCreateData, PosterUpdateData, ThingCreateData, TraceListMatch, TranscriptCreateData};
set_error_handler(function (int $level, string $message) { throw new ErrorException($message); });
require __DIR__ . '/types/RequestsTypes.php';
foreach ([
  [ItemListMatch::class, ['box_id' => 'b1', 'class' => 'a', 'pageSize' => 4, 'page_size' => 3]],
  [ItemCreateData::class, ['box_id' => 'b1', 'files' => ['a'], 'note' => 'n']],
  [TranscriptCreateData::class, ['file' => "\\x89\\xff", 'text' => 't']],
  [PosterCreateData::class, ['title' => 't', 'art' => 'https://art']],
  [PosterUpdateData::class, ['id' => 'p1', 'art' => "\\x89\\xff"]],
  [TraceListMatch::class, ['cursor' => 'c1', 'match' => ['kind' => 'none'], 'project_id' => 'p1']],
  [ThingCreateData::class, ['name' => 'n', 'tenant' => 't1']],
] as [$type, $members]) {
  $held = new $type();
  foreach ($members as $name => $value) { $held->$name = $value; }
  foreach ((new ReflectionClass($held))->getProperties() as $member) {
    if (!$member->isInitialized($held)) { throw new Exception($type . ' still asks for ' . $member->getName()); }
  }
}
`,
    },
    run: [['php', 'use.php']],
  }),

  py: () => ({
    files: {
      'use.py': `import io
from requests_sdk.core.binary_source import binary
from requests_sdk.requests_types import (ItemCreateData, ItemListMatch, PosterCreateData, PosterUpdateData,
    SnapshotCreateData, ThingCreateData, TraceListMatch, TranscriptCreateData)
items: ItemListMatch = {"box_id": "b1", "$top": 5, "class": "a", "filter.name": "n", "pageSize": 4, "page[size]": 2,
    "page_size": 3, "X-Request-Id": "r1", "session-id": "s1"}
item: ItemCreateData = {"box_id": "b1", "files": ["a"], "note": "n"}
script: TranscriptCreateData = {"file": b"\\x89", "photo-file": binary.bytes(b"\\x89", {"name": "a.png"}),
    "granularities[]": ["word"], "user.name": "u"}
poster: PosterCreateData = {"title": "t", "team_id": "t1", "art": "https://art"}
redone: PosterUpdateData = {"id": "p1", "art": bytearray(b"\\x89")}
snapshot: SnapshotCreateData = {"$body": io.BytesIO(b"\\x89")}
traces: TraceListMatch = {"cursor": "c1", "match": {"kind": "none"}, "project_id": "p1"}
thing: ThingCreateData = {"name": "n", "Idempotency-Key": "k1", "tenant": "t1"}
`,
    },
    run: [['mypy', '--follow-imports=silent', '--no-error-summary', 'use.py']],
  }),

  rb: () => ({
    files: {
      'use.rb': `require_relative 'Requests_types'
Requests::ItemListMatch.new(box_id: 'b1', '$top': 5, class: 'a', 'filter.name': 'n', pageSize: 4, 'page[size]': 2,
  page_size: 3, 'X-Request-Id': 'r1', 'session-id': 's1')
Requests::ItemCreateData.new(box_id: 'b1', files: ['a'], note: 'n')
Requests::TranscriptCreateData.new(file: "\\xFF".b, 'photo-file': 'p', 'granularities[]': ['word'], 'user.name': 'u')
Requests::PosterCreateData.new(title: 't', team_id: 't1', art: 'https://art')
Requests::PosterUpdateData.new(id: 'p1', art: "\\xFF".b)
Requests::SnapshotCreateData.new('$body': "\\xFF".b)
Requests::TraceListMatch.new(cursor: 'c1', match: { 'kind' => 'none' }, project_id: 'p1')
Requests::ThingCreateData.new(name: 'n', 'Idempotency-Key': 'k1', tenant: 't1')
`,
    },
    run: [['ruby', 'use.rb']],
  }),

  rust: () => ({
    files: {
      'use.rs': `mod utility { pub mod voxgigstruct { #[derive(Debug, Clone, PartialEq)] pub enum Value { Null } } }
#[path = "entity/types.rs"] pub mod types;
use utility::voxgigstruct::Value;
fn text(s: &str) -> Option<String> { Some(s.to_string()) }
pub fn items() -> types::ItemListMatch {
  types::ItemListMatch { box_id: "b1".to_string(), top: 5, class: "a".to_string(), filter_name: text("n"),
    page_size2: Some(4), page_size3: 2, page_size: Some(3), x_request_id: "r1".to_string(), session_id: text("s1") }
}
pub fn item() -> types::ItemCreateData {
  types::ItemCreateData { box_id: "b1".to_string(), extra_tag: None, files: vec![Value::Null], note: text("n") }
}
pub fn script() -> types::TranscriptCreateData {
  types::TranscriptCreateData { file: vec![0x89], granularities: vec![], image: None,
    photo_file: vec![0xff], text: text("t"), user_name: None }
}
pub fn poster() -> types::PosterCreateData {
  types::PosterCreateData { art: Some(Value::Null), title: "t".to_string(), team_id: None }
}
pub fn redone() -> types::PosterUpdateData {
  types::PosterUpdateData { id: "p1".to_string(), art: Some(vec![0x89]), title: None }
}
pub fn snapshot() -> types::SnapshotCreateData {
  types::SnapshotCreateData { id: None, size: None, body: Some(vec![0x89]) }
}
pub fn traces() -> types::TraceListMatch {
  types::TraceListMatch { limit: None, project_id: Some(Value::Null), start_time: None, tags: None, trace_id: None,
    cursor: Some(Value::Null), match_: None }
}
pub fn thing() -> types::ThingCreateData {
  types::ThingCreateData { name: "n".to_string(), note: None, idempotency_key: "k1".to_string(), tenant: text("t1") }
}
`,
    },
    run: [['rustc', '--edition', '2021', '--crate-type', 'lib', '--emit', 'metadata', '-o', 'use.rmeta', 'use.rs']],
  }),

  scala: (sdk) => ({
    files: {
      'use/RequestsTypes.scala': sdk['core/RequestsTypes.scala'],
      'use/RequestUse.scala': `package ${packageOf(sdk['core/RequestsTypes.scala'])}
object RequestUse {
  val all = List(
    RequestsTypes.ItemListMatch(box_id = "b1", \`class\` = "a", pageSize = 4L, page_size = 3L),
    RequestsTypes.ItemCreateData(box_id = "b1", extraTag = null, files = java.util.List.of("a"), note = "n"),
    RequestsTypes.TranscriptCreateData(file = Array[Byte](1), text = "t"),
    RequestsTypes.PosterCreateData(art = "https://art", title = "t", team_id = null),
    RequestsTypes.PosterUpdateData(id = "p1", art = Array[Byte](1), title = null),
    RequestsTypes.TraceListMatch(limit = null, project_id = "p1", start_time = null, tags = null, trace_id = null,
      cursor = "c1", \`match\` = "m"),
    RequestsTypes.ThingCreateData(name = "n", note = null, tenant = "t1"),
  )
}
`,
    },
    run: [['scala-cli', 'compile', 'use']],
  }),

  swift: (sdk) => {
    const module = typesFile(sdk, '.swift').split('/').slice(0, 2).join('/')
    const sources = Object.keys(sdk).filter((name) => name.startsWith(module + '/') && name.endsWith('.swift'))
    return {
      files: {
        [module + '/RequestUse.swift']: `import Foundation
let requestUse: [Any] = [
  ItemListMatch(boxId: "b1", top: 5, class_: "a", filterName: "n", pageSize: 4, pageSize2: 2, pageSize3: 3,
    xRequestId: "r1", sessionId: "s1"),
  ItemCreateData(boxId: "b1", files: [], note: "n"),
  TranscriptCreateData(file: Data([0x89]), granularities: [], photoFile: Data([0xff]), text: "t"),
  PosterCreateData(art: .string("https://art"), title: "t"),
  PosterUpdateData(id: "p1", art: Data([0x89])),
  SnapshotCreateData(body: Data([0x89])),
  TraceListMatch(projectId: .string("p1"), cursor: .string("c1")),
  ThingCreateData(name: "n", idempotencyKey: "k1", tenant: "t1"),
]
`,
      },
      run: [['swiftc', '-typecheck', '-module-name', Path.basename(module), ...sources, module + '/RequestUse.swift']],
    }
  },
}


export {
  FILE,
  PROGRAMS,
  SDKS,
  SENT,
  TYPED,
  asDeclared,
  memberDecl,
  requestSource,
  typeMembers,
}
