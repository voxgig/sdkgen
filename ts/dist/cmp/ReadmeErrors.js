"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.ReadmeErrors = void 0;
const jostraca_1 = require("jostraca");
const component_1 = require("../helpers/component");
const types_1 = require("../types");
const opShape_1 = require("../helpers/opShape");
const opExample_1 = require("../helpers/opExample");
const naming_1 = require("../helpers/naming");
const exampleCall_1 = require("../helpers/exampleCall");
const packageMeta_1 = require("../helpers/packageMeta");
const sourcestring_1 = require("../helpers/sourcestring");
const optional_1 = require("../helpers/optional");
const ReadmeAgentSetup_1 = require("./ReadmeAgentSetup");
const facts_1 = require("../helpers/facts");
const applicability_1 = require("../helpers/applicability");
const TS_ENTITY = (fence) => ({ call, op }) => `Entity operations reject on failure, so wrap them in \`try\` / \`catch\`:

\`\`\`${fence}
try {
  const ${call.resultVar} = await ${call.expr}
  console.log(${'list' === op ? call.resultVar + '.map((item) => item.data())' : call.resultVar + '.data()'})
} catch (err) {
  console.error('${op} failed:', err)
}
\`\`\`

`;
const TS_DIRECT = (fence) => (r) => `The low-level \`direct()\` method does **not** throw — it returns the
result envelope. Branch on \`ok\`; on failure \`status\` holds the HTTP status
(for error responses) and \`err\` holds the error:

\`\`\`${fence}
const result = await client.direct({
  path: ${(0, sourcestring_1.stringLiteral)(fence, r.path)},
  method: '${r.method}',
  params: { ${(0, naming_1.jsKey)(r.param)}: 'example_id' },
})

if (!result.ok) {
  console.error('request failed:', result.status, result.err)
}
\`\`\`

`;
// The direct() paragraph every row shares, with its own name for the call and for not failing.
function directLead(call, fails, returns) {
    return `\`${call}\` does **not** ${fails} — it
returns ${returns}. Branch on \`ok\`; on failure \`status\` holds the HTTP
status (for error responses) and \`err\` holds a transport error:

`;
}
// A language with no row writes neutral prose and no code.
const DEFAULT_LANG = {
    direct: `The low-level \`direct\` method does not fail on an error response — it
returns the result envelope. Branch on \`ok\`; on failure \`status\` holds the
HTTP status (for error responses) and \`err\` holds the error.

`,
};
const LANGS = {
    py: {
        entity: ({ call, op }) => `Entity operations raise on failure, so wrap them in \`try\` / \`except\`:

\`\`\`python
try:
    ${call.resultVar} = ${call.expr}
    print(${'list' === op ? '[item.data_get() for item in ' + call.resultVar + ']' : call.resultVar + '.data_get()'})
except Exception as err:
    print(f"${op} failed: {err}")
\`\`\`

`,
        direct: (r) => `\`direct()\` does **not** raise — it returns the result envelope. Branch
on \`ok\`; on failure \`status\` holds the HTTP status (for error responses)
and \`err\` holds a transport error, so read both defensively:

\`\`\`python
result = client.direct({
    "path": ${(0, sourcestring_1.stringLiteral)('py', r.path)},
    "method": "${r.method}",
    "params": {${(0, sourcestring_1.stringLiteral)('py', r.param)}: "example_id"},
})

if not result["ok"]:
    print("request failed:", result.get("status"), result.get("err"))
\`\`\`

`,
    },
    php: {
        entity: ({ call, op }) => `Entity operations throw a \`\\Throwable\` on failure, so wrap them in
\`try\` / \`catch\`:

\`\`\`php
try {
    $${call.resultVar} = ${call.expr};
} catch (\\Throwable $err) {
    echo "Error: " . $err->getMessage();
}
\`\`\`

`,
        direct: (r) => `\`direct()\` does **not** throw — it returns the result array. Branch on
\`ok\`; on failure \`status\` holds the HTTP status (for error responses) and
\`err\` holds a transport error, so read both defensively:

\`\`\`php
$result = $client->direct([
    "path" => ${(0, sourcestring_1.stringLiteral)('php', r.path)},
    "method" => "${r.method}",
    "params" => [${(0, sourcestring_1.stringLiteral)('php', r.param)} => "example_id"],
]);

if (! $result["ok"]) {
    $err = $result["err"] ?? null;
    echo "request failed: " . ($err ? $err->getMessage() : "HTTP " . $result["status"]);
}
\`\`\`

`,
    },
    rb: {
        entity: ({ call, op }) => `Entity operations raise on failure, so rescue them:

\`\`\`ruby
begin
  ${call.resultVar} = ${call.expr}
rescue => err
  warn "${op} failed: #{err}"
end
\`\`\`

`,
        direct: (r) => `\`direct\` does **not** raise — it returns the result hash. Branch on
\`ok\`; on failure \`status\` holds the HTTP status (for error responses) and
\`err\` holds a transport error, so read both defensively:

\`\`\`ruby
result = client.direct({
  "path" => ${(0, sourcestring_1.stringLiteral)('rb', r.path)},
  "method" => "${r.method}",
  "params" => { ${(0, sourcestring_1.stringLiteral)('rb', r.param)} => "example_id" },
})

warn "request failed: #{result["err"] || "HTTP #{result["status"]}"}" unless result["ok"]
\`\`\`

`,
    },
    lua: {
        entity: ({ call, op }) => `Entity operations return \`(value, err)\`. Check \`err\` before using
the value:

\`\`\`lua
local ${call.resultVar}, err = ${call.expr}
if err then error(err) end
\`\`\`

`,
        direct: (r) => `\`direct\` follows the same \`(value, err)\` convention:

\`\`\`lua
local result, err = client:direct({
  path = ${(0, sourcestring_1.stringLiteral)('lua', r.path)},
  method = "${r.method}",
  params = { ${(0, naming_1.luaKey)(r.param)} = "example_id" },
})
if err then error(err) end
\`\`\`

`,
    },
    go: {
        entity: ({ call, op }) => `Every entity operation returns \`(value, error)\`. Check \`err\` before
using the value — there is no exception to catch:

\`\`\`go
${call.resultVar}, err := ${call.expr}
if err != nil {
    // handle err
    return
}
_ = ${call.resultVar}
\`\`\`

`,
        direct: (r) => `\`Direct\` follows the same \`(value, error)\` convention:

\`\`\`go
result, err := client.Direct(map[string]any{
    "path":   ${(0, sourcestring_1.stringLiteral)('go', r.path)},
    "method": "${r.method}",
    "params": map[string]any{${(0, sourcestring_1.stringLiteral)('go', r.param)}: "example_id"},
})
if err != nil {
    // handle err
}
_ = result
\`\`\`

`,
    },
    ts: {
        entity: TS_ENTITY('ts'),
        direct: TS_DIRECT('ts'),
    },
    js: {
        entity: TS_ENTITY('js'),
        direct: TS_DIRECT('js'),
    },
    c: {
        entity: (x) => {
            const { v, factory, arg } = (0, exampleCall_1.exampleParts)('c', x);
            const vs = (0, naming_1.entityListVar)(v, 'c');
            const call = `${v}->vt->${x.op}(${v}, ${arg}, NULL, &err)`;
            const ok = 'list' === x.op ? `    for (size_t i = 0; ${vs}[i]; i++) {
        printf("%s\\n", voxgig_to_json(${vs}[i]->vt->data(${vs}[i], NULL)));
    }` : `    printf("%s\\n", voxgig_to_json(${v}->vt->data(${v}, NULL)));`;
            return `Entity operations set \`*err\` on failure, so check \`err\` after each call:

\`\`\`c
Entity* ${v} = ${factory};
PNError* err = NULL;
${'list' === x.op ? `Entity** ${vs} = ${call};` : `${call};`}
if (err) {
    fprintf(stderr, "${x.op} failed: %s\\n", err->msg);
} else {
${ok}
}
\`\`\`

`;
        },
        direct: (r) => directLead('sdk_direct()', 'set `*err` for an error response', 'the result map') +
            `\`\`\`c
PNError* err = NULL;
voxgig_value* result = sdk_direct(client, cmap(3,
    "path", v_str(${(0, sourcestring_1.stringLiteral)('c', r.path)}),
    "method", v_str("${r.method}"),
    "params", cmap(1, ${(0, sourcestring_1.stringLiteral)('c', r.param)}, v_str("example_id"))), &err);

if (!voxgig_as_bool(getp(result, "ok"))) {
    fprintf(stderr, "request failed: %lld %s\\n",
        (long long)to_int(getp(result, "status")), voxgig_to_json(getp(result, "err")));
}
\`\`\`

`,
    },
    cpp: {
        entity: (x) => {
            const { v, factory, arg } = (0, exampleCall_1.exampleParts)('cpp', x);
            const vs = (0, naming_1.entityListVar)(v, 'cpp');
            const call = `${factory}->${x.op}(${arg}, Value::undef())`;
            const body = 'list' === x.op ? `  std::vector<SdkEntityPtr> ${vs} = ${call};
  for (const auto& ${v} : ${vs}) {
    std::cout << Struct::jsonify(${v}->data()) << std::endl;
  }` : `  SdkEntityPtr ${v} = ${call};
  std::cout << Struct::jsonify(${v}->data()) << std::endl;`;
            return `Entity operations throw \`SdkErrorPtr\` on failure, so wrap them in \`try\` / \`catch\`:

\`\`\`cpp
try {
${body}
} catch (const SdkErrorPtr& err) {
  std::cerr << "${x.op} failed: " << err->msg << std::endl;
}
\`\`\`

`;
        },
        direct: (r) => directLead('direct()', 'throw', 'the result `Value`') +
            `\`\`\`cpp
Value result = client->direct(vmap({
    {"path", Value(${(0, sourcestring_1.stringLiteral)('cpp', r.path)})},
    {"method", Value("${r.method}")},
    {"params", vmap({{${(0, sourcestring_1.stringLiteral)('cpp', r.param)}, Value("example_id")}})},
}));

if (!(getp(result, "ok") == Value(true))) {
  std::cerr << "request failed: " << Helpers::toInt(getp(result, "status")) << " "
            << Struct::jsonify(getp(result, "err")) << std::endl;
}
\`\`\`

`,
    },
    rust: {
        entity: (x) => {
            const { v, factory, arg } = (0, exampleCall_1.exampleParts)('rust', x);
            const vs = (0, naming_1.entityListVar)(v, 'rust');
            const ok = 'list' === x.op ? `    Ok(${vs}) => {
        for ${v} in &${vs} {
            println!("{:?}", ${v}.data(None));
        }
    }` : `    Ok(${v}) => println!("{:?}", ${v}.data(None)),`;
            return `Entity operations return a \`Result\`, so match on \`Ok\` and \`Err\`:

\`\`\`rust
match ${factory}.${x.op}(${arg}, Value::Noval) {
${ok}
    Err(err) => eprintln!("${x.op} failed: {}", err),
}
\`\`\`

`;
        },
        direct: (r) => directLead('direct()', 'return `Err` for an error response', '`Ok` with the result map') +
            `\`\`\`rust
match client.direct(jo(vec![
    ("path", Value::str(${(0, sourcestring_1.stringLiteral)('rust', r.path)})),
    ("method", Value::str("${r.method}")),
    ("params", jo(vec![(${(0, sourcestring_1.stringLiteral)('rust', r.param)}, Value::str("example_id"))])),
])) {
    Ok(result) => {
        if getp(&result, "ok") != Value::Bool(true) {
            eprintln!("request failed: {:?} {:?}", getp(&result, "status"), getp(&result, "err"));
        }
    }
    Err(err) => eprintln!("request failed: {}", err),
}
\`\`\`

`,
    },
    zig: {
        entity: (x) => {
            const { v, factory, arg } = (0, exampleCall_1.exampleParts)('zig', x);
            const vs = (0, naming_1.entityListVar)(v, 'zig');
            const ok = 'list' === x.op ? `    .ok => |${vs}| {
        for (${vs}) |${v}| {
            std.debug.print("{s}\\n", .{h.stringify(${v}.asEntity().data(null))});
        }
    },` : ('remove' === x.op ? `    .ok => std.debug.print("removed\\n", .{}),` :
                `    .ok => |${v}| std.debug.print("{s}\\n", .{h.stringify(${v}.asEntity().data(null))}),`);
            return `Entity operations return a union of \`.ok\` and \`.err\`, so \`switch\` on the result:

\`\`\`zig
switch (${factory}.${x.op}(${arg}, h.vnull())) {
${ok}
    .err => |e| std.debug.print("${x.op} failed: {s}\\n", .{e.msg}),
}
\`\`\`

`;
        },
        direct: (r) => directLead('direct()', 'fail on an error response', 'the result map') +
            `\`\`\`zig
const result = client.direct(h.jo(&.{
    .{ "path", h.vstr(${(0, sourcestring_1.stringLiteral)('zig', r.path)}) },
    .{ "method", h.vstr("${r.method}") },
    .{ "params", h.jo(&.{.{ ${(0, sourcestring_1.stringLiteral)('zig', r.param)}, h.vstr("example_id") }}) },
}));

if (!(h.get_bool(result, "ok") orelse false)) {
    std.debug.print("request failed: {d} {s}\\n", .{
        h.to_int(h.getp(result, "status")), h.stringify(h.getp(result, "err")),
    });
}
\`\`\`

`,
    },
    ocaml: {
        entity: (x) => {
            const { v, factory, arg } = (0, exampleCall_1.exampleParts)('ocaml', x);
            const vs = (0, naming_1.entityListVar)(v, 'ocaml');
            const body = 'list' === x.op ? `   let ${vs} = ${factory}.e_list ${arg} Noval in
   List.iter (fun e -> print_endline (stringify (e.e_data_get ()))) ${vs}` :
                `   let ${v} = ${factory}.e_${x.op} ${arg} Noval in
   print_endline (stringify (${v}.e_data_get ()))`;
            return `Entity operations raise \`Sdk_error.E\` on failure, so wrap them in \`try\` ... \`with\`:

\`\`\`ocaml
(try
${body}
 with Sdk_error.E err -> Printf.eprintf "${x.op} failed: %s\\n" (Sdk_error.message err))
\`\`\`

`;
        },
        direct: (r) => directLead('Sdk_client.direct', 'raise', 'the result map') +
            `\`\`\`ocaml
let result = Sdk_client.direct client (jo [
    ("path", Str ${(0, sourcestring_1.stringLiteral)('ocaml', r.path)});
    ("method", Str "${r.method}");
    ("params", jo [(${(0, sourcestring_1.stringLiteral)('ocaml', r.param)}, Str "example_id")]);
]) in
(match getp result "ok" with
 | Bool true -> ()
 | _ ->
   Printf.eprintf "request failed: %s %s\\n"
     (stringify (getp result "status")) (stringify (getp result "err")))
\`\`\`

`,
    },
    perl: {
        entity: (x) => {
            const { v, factory, arg } = (0, exampleCall_1.exampleParts)('perl', x);
            const vs = (0, naming_1.entityListVar)(v, 'perl');
            return `Entity operations die on failure, so wrap them in \`eval\` and check \`$@\`:

\`\`\`perl
my $${'list' === x.op ? vs : v} = eval { ${factory}->${x.op}(${arg}) };
if (my $err = $@) {
    warn "${x.op} failed: $err";
}
\`\`\`

`;
        },
        direct: (r) => directLead('direct', 'die', 'the result hashref') +
            `\`\`\`perl
my $result = $client->direct({
    'path' => ${(0, sourcestring_1.stringLiteral)('perl', r.path)},
    'method' => '${r.method}',
    'params' => { ${(0, sourcestring_1.stringLiteral)('perl', r.param)} => 'example_id' },
});

unless ($result->{ok}) {
    warn 'request failed: ', ($result->{status} // ''), ' ', ($result->{err} // ''), "\\n";
}
\`\`\`

`,
    },
    java: {
        entity: (x) => {
            const { v, factory, arg } = (0, exampleCall_1.exampleParts)('java', x);
            const vs = (0, naming_1.entityListVar)(v, 'java');
            const body = 'list' === x.op ? `    List<?> ${vs} = (List<?>) ${factory}.list(${arg}, null);
    for (Object item : ${vs}) {
        System.out.println(((SdkEntity) item).data());
    }` : `    SdkEntity ${v} = (SdkEntity) ${factory}.${x.op}(${arg}, null);
    System.out.println(${v}.data());`;
            return `Entity operations throw a \`RuntimeException\` on failure, so wrap them in
\`try\` / \`catch\`:

\`\`\`java
try {
${body}
}
catch (RuntimeException err) {
    System.out.println("${x.op} failed: " + err.getMessage());
}
\`\`\`

`;
        },
        direct: (r) => directLead('direct()', 'throw', 'the result map') +
            `\`\`\`java
Map<String, Object> result = client.direct(Map.of(
    "path", ${(0, sourcestring_1.stringLiteral)('java', r.path)},
    "method", "${r.method}",
    "params", Map.of(${(0, sourcestring_1.stringLiteral)('java', r.param)}, "example_id")));

if (!Boolean.TRUE.equals(result.get("ok"))) {
    System.out.println("request failed: " + result.get("status") + " " + result.get("err"));
}
\`\`\`

`,
    },
    kotlin: {
        entity: (x) => {
            const { v, factory, arg } = (0, exampleCall_1.exampleParts)('kotlin', x);
            const vs = (0, naming_1.entityListVar)(v, 'kotlin');
            const body = 'list' === x.op ? `    val ${vs} = ${factory}.list(${arg}, null) as List<*>
    for (item in ${vs}) {
        println((item as SdkEntity).data())
    }` : `    val ${v} = ${factory}.${x.op}(${arg}, null) as SdkEntity
    println(${v}.data())`;
            return `Entity operations throw a \`RuntimeException\` on failure, so wrap them in
\`try\` / \`catch\`:

\`\`\`kotlin
try {
${body}
}
catch (err: RuntimeException) {
    println("${x.op} failed: " + err.message)
}
\`\`\`

`;
        },
        direct: (r) => directLead('direct()', 'throw', 'the result map') +
            `\`\`\`kotlin
val result = client.direct(mutableMapOf<String, Any?>(
    "path" to ${(0, sourcestring_1.stringLiteral)('kotlin', r.path)},
    "method" to "${r.method}",
    "params" to mapOf(${(0, sourcestring_1.stringLiteral)('kotlin', r.param)} to "example_id")))

if (result["ok"] != true) {
    println("request failed: " + result["status"] + " " + result["err"])
}
\`\`\`

`,
    },
    scala: {
        entity: (x) => {
            const { v, factory, arg } = (0, exampleCall_1.exampleParts)('scala', x);
            const vs = (0, naming_1.entityListVar)(v, 'scala');
            const body = 'list' === x.op ? `    val ${vs} = ${factory}.list(${arg}, null).asInstanceOf[java.util.List[SdkEntity]]
    ${vs}.forEach(item => println(item.data()))` :
                `    val ${v} = ${factory}.${x.op}(${arg}, null).asInstanceOf[SdkEntity]
    println(${v}.data())`;
            return `Entity operations throw a \`RuntimeException\` on failure, so wrap them in
\`try\` / \`catch\`:

\`\`\`scala
try {
${body}
}
catch {
    case err: RuntimeException => println("${x.op} failed: " + err.getMessage)
}
\`\`\`

`;
        },
        direct: (r) => directLead('direct()', 'throw', 'the result map') +
            `\`\`\`scala
val result = client.direct(java.util.Map.of(
    "path", ${(0, sourcestring_1.stringLiteral)('scala', r.path)},
    "method", "${r.method}",
    "params", java.util.Map.of(${(0, sourcestring_1.stringLiteral)('scala', r.param)}, "example_id")))

if (java.lang.Boolean.TRUE != result.get("ok")) {
    println("request failed: " + result.get("status") + " " + result.get("err"))
}
\`\`\`

`,
    },
    csharp: {
        entity: (x) => {
            const { v, factory, arg } = (0, exampleCall_1.exampleParts)('csharp', x);
            const method = x.op.charAt(0).toUpperCase() + x.op.slice(1);
            const body = 'list' === x.op ? `    var ${v}List = (List<object?>)${factory}.List(${arg})!;
    foreach (var ${v}Item in ${v}List)
    {
        Console.WriteLine(StructUtils.Jsonify(((IEntity)${v}Item!).Data()));
    }` : `    var ${v} = (IEntity)${factory}.${method}(${arg})!;
    Console.WriteLine(StructUtils.Jsonify(${v}.Data()));`;
            return `Entity operations throw on failure, so wrap them in \`try\` / \`catch\`:

\`\`\`csharp
try
{
${body}
}
catch (Exception err)
{
    Console.WriteLine($"${x.op} failed: {err.Message}");
}
\`\`\`

`;
        },
        direct: (r) => directLead('Direct()', 'throw', 'the result dictionary') +
            `\`\`\`csharp
var result = client.Direct(new Dictionary<string, object?>
{
    ["path"] = ${(0, sourcestring_1.stringLiteral)('csharp', r.path)},
    ["method"] = "${r.method}",
    ["params"] = new Dictionary<string, object?> { [${(0, sourcestring_1.stringLiteral)('csharp', r.param)}] = "example_id" },
});

if (!Equals(result["ok"], true))
{
    result.TryGetValue("status", out var status);
    result.TryGetValue("err", out var err);
    Console.WriteLine($"request failed: {status} {err}");
}
\`\`\`

`,
    },
    swift: {
        entity: (x) => {
            const { v, factory, arg } = (0, exampleCall_1.exampleParts)('swift', x);
            const body = 'list' === x.op ? `    let ${v}List = try ${factory}.list(${arg}, nil)
    for ${v}Item in ${v}List.asList?.items ?? [] {
        if let ${v}Entity = ${v}Item.asNative as? Entity {
            print(${v}Entity.data())
        }
    }` : `    let ${v} = try ${factory}.${x.op}(${arg}, nil)
    if let ${v}Entity = ${v}.asNative as? Entity {
        print(${v}Entity.data())
    }`;
            return `Entity operations throw on failure, so call them with \`try\` inside \`do\` / \`catch\`:

\`\`\`swift
do {
${body}
}
catch {
    print("${x.op} failed: \\(error)")
}
\`\`\`

`;
        },
        direct: (r) => directLead('direct()', 'throw', 'the result map') +
            `\`\`\`swift
let result = client.direct(VMap([
    ("path", .string(${(0, sourcestring_1.stringLiteral)('swift', r.path)})),
    ("method", .string("${r.method}")),
    ("params", .map([(${(0, sourcestring_1.stringLiteral)('swift', r.param)}, .string("example_id"))])),
]))

if result.entries["ok"] != .bool(true) {
    print("request failed:", result.entries["status"] ?? .noval, result.entries["err"] ?? .noval)
}
\`\`\`

`,
    },
    elixir: {
        entity: (x) => {
            const { v, factory, arg } = (0, exampleCall_1.exampleParts)('elixir', x);
            const vs = (0, naming_1.entityListVar)(v, 'elixir');
            const mod = `${x.model.const.Name}.Entity.${(0, exampleCall_1.entityName)(x.ent)}`;
            const args = '' === arg ? v : `${v}, ${arg}`;
            const body = 'list' === x.op ? `  ${vs} = ${mod}.list(${args})
  for i <- 0..(Voxgig.Struct.size(${vs}) - 1)//1 do
    IO.puts(Voxgig.Struct.jsonify(${mod}.data_get(Voxgig.Struct.getelem(${vs}, i))))
  end` : `  ${v} = ${mod}.${x.op}(${args})
  IO.puts(Voxgig.Struct.jsonify(${mod}.data_get(${v})))`;
            return `Entity operations raise on failure, so wrap them in \`try\` / \`rescue\`:

\`\`\`elixir
try do
  ${v} = ${factory}
${body}
rescue
  err -> IO.puts("${x.op} failed: " <> inspect(err))
end
\`\`\`

`;
        },
        direct: (r, model) => directLead('direct/2', 'raise', 'a result node') +
            `\`\`\`elixir
result = ${model.const.Name}.direct(sdk, ${model.const.Name}.Helpers.deep(%{
  "path" => ${(0, sourcestring_1.stringLiteral)('elixir', r.path)},
  "method" => "${r.method}",
  "params" => %{${(0, sourcestring_1.stringLiteral)('elixir', r.param)} => "example_id"}
}))

unless Voxgig.Struct.getprop(result, "ok") do
  IO.puts("request failed: " <> inspect(Voxgig.Struct.getprop(result, "status")) <>
    " " <> inspect(Voxgig.Struct.getprop(result, "err")))
end
\`\`\`

`,
    },
    clojure: {
        entity: (x) => {
            const { v, factory, arg } = (0, exampleCall_1.exampleParts)('clojure', x);
            const ns = 'e-' + x.ent.name;
            const body = 'list' === x.op ? `  (doseq [${v} (${ns}/list ${factory} ${arg} nil)]
    (println ((:data-get ${v}))))` : `  (let [${v} (${ns}/${x.op} ${factory} ${arg} nil)]
    (println ((:data-get ${v}))))`;
            return `Entity operations throw on failure, so wrap them in \`try\` / \`catch\`:

\`\`\`clojure
(require '[sdk.api :as api]
         '[sdk.entity.${x.ent.name} :as ${ns}]
         '[voxgig.struct :as vs])

(try
${body}
  (catch Exception err
    (println "${x.op} failed:" (.getMessage err))))
\`\`\`

`;
        },
        direct: (r) => directLead('api/direct', 'throw', 'the result map') +
            `\`\`\`clojure
(def result
  (api/direct client
    (vs/jm "path" ${(0, sourcestring_1.stringLiteral)('clojure', r.path)}
           "method" "${r.method}"
           "params" (vs/jm ${(0, sourcestring_1.stringLiteral)('clojure', r.param)} "example_id"))))

(when-not (vs/getprop result "ok")
  (println "request failed:" (vs/getprop result "status") (vs/getprop result "err")))
\`\`\`

`,
    },
};
// The paragraph on a 401 or 403 to a request sent without a credential. A
// scheme that takes none from the caller gets none, and so does a primary
// scheme that signs: the hmac feature writes the signature after the auth
// step, which then places nothing and decides nothing.
function unauthenticated(kit, secrets) {
    const needs = (0, facts_1.fact)(kit, 'auth').needs;
    const schemes = (0, facts_1.fact)(kit, 'schemes');
    if (0 === needs.length || schemes.some((s) => s.primary && 'hmac' === s.kind)) {
        return '';
    }
    const named = needs.map((need) => '`' + need + '`').join(' and ');
    const all = 'the ' + needs.join(' and ') + (1 < needs.length ? ' options are' : ' option is') + ' not set';
    const signs = schemes.some((s) => 'hmac' === s.kind);
    const secretsLine = secrets ? `
Nor does a client whose \`secrets\` feature is active, since the feature
places its credential after the step that decides the ending.` : '';
    // Construction refuses a client without its credential, outside test mode
    // and the secrets feature, so no request goes out with an option unset.
    if (0 < (0, facts_1.fact)(kit, 'auth').credential.length) {
        return `An operation answered \`401\` or \`403\` fails with the code
\`request_status\` and that status. A client made with its
${needs.map((need) => '`' + need + '`').join(' or ')} option unset is refused${secrets
            ? ' unless its `secrets` feature\nis active' : ''}, so outside test mode the one ending the message can gain
is for a client with auth switched off:
\`request: 401: Unauthorized: auth is switched off for this client\`.
The ending states a fact about the client's options, not about what
reached the server, so a credential added another way, such as another
header, a cookie, a hook or the caller's own transport, does not change
it. A request gets no ending where it carries a header the caller set in
the \`headers\` option under the scheme's own header name.${signs ? `
A request under a scheme that signs gets no ending.` : ''}${secretsLine}

`;
    }
    return `An operation answered \`401\` or \`403\` fails with the code
\`request_status\` and that status. Where the client put no credential on
the request${1 < needs.length
        ? `, the message ends by naming whichever of its ${named} options
are not set. With ${2 === needs.length ? 'neither' : 'none of them'} set, it reads:`
        : ` and its ${named} option is not set, the message ends by saying
so:`}
\`request: 401: Unauthorized: ${all}\`.
With auth switched off, it ends \`auth is switched off for this client\`
instead. The ending states a fact about the client's options, not about
what reached the server, so a credential added another way, such as
another header, a cookie, a hook or the caller's own transport, does not
change it. A request gets neither ending where the client put a credential
on it, from its options or from a header the call passed, or where it
carries a header the caller set in the \`headers\` option under the
scheme's own header name.${signs ? `
A request under a scheme that signs gets neither ending.` : ''}${secretsLine}

`;
}
const ReadmeErrors = (0, component_1.cmp)(function ReadmeErrors(props) {
    const { target, ctx$ } = props;
    const { model } = ctx$;
    // An alias writes its origin's row.
    const origin = (0, packageMeta_1.originName)(model, target.name);
    const lang = LANGS[origin] || DEFAULT_LANG;
    // Pick a real example entity WITH a real op (prefer a read op) so the
    // error-handling snippet never references a phantom entity or fabricates a
    // `.load()` on an op-less one (e.g. Cloudsmith's `Abort`). primaryOp is null
    // only when NO entity exposes any op — then the entity example is skipped
    // and only the direct() error handling is shown.
    const entity = (0, types_1.getModelPath)(model, `main.${types_1.KIT}.entity`, { only_active: false, required: false });
    const { entity: ex, primaryOp } = (0, opShape_1.pickExampleEntity)(entity || {});
    (0, jostraca_1.Content)(`
## Error handling

`);
    // A target's own section, which a target from a package supplies.
    const own = (0, optional_1.optionalComponent)(ctx$, target, 'ReadmeErrors');
    if (own) {
        own['ReadmeErrors']({
            target, entity: ex && primaryOp ? ex : null, op: primaryOp,
            idF: ex && primaryOp ? (0, opShape_1.entityIdField)(ex) : null, route: (0, opShape_1.directRoute)(model),
        });
        return;
    }
    if (ex && primaryOp && lang.entity) {
        const eName = (0, exampleCall_1.entityName)(ex);
        const eLower = (0, naming_1.exampleVarName)(eName.toLowerCase(), origin);
        const idF = (0, opShape_1.entityIdField)(ex);
        const call = (0, opExample_1.primaryOpCall)((0, opExample_1.helperLang)(origin), eName, eLower, primaryOp, idF, ex);
        (0, jostraca_1.Content)(lang.entity({ model, ent: ex, op: primaryOp, idF, call }));
        const secrets = Object.values((0, applicability_1.targetFeatures)(model, target))
            .some((f) => 'secrets' === f?.name && false !== f.active);
        (0, jostraca_1.Content)(unauthenticated(model.main[types_1.KIT], secrets));
    }
    if (!(0, ReadmeAgentSetup_1.hasDirect)(model, target.name)) {
        (0, jostraca_1.Content)(`This SDK has no low-level \`direct\` method, so every failure comes from
an entity operation.

`);
        return;
    }
    (0, jostraca_1.Content)('function' === typeof lang.direct ? lang.direct((0, opShape_1.directRoute)(model), model) : lang.direct);
});
exports.ReadmeErrors = ReadmeErrors;
//# sourceMappingURL=ReadmeErrors.js.map