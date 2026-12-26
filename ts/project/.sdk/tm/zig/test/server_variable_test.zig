// A templated base URL takes each {name} from the `server.variable` option. A
// missing or empty value refuses construction; test mode fills in test-<name>.

const std = @import("std");
const sdk = @import("sdk");
const fh = @import("fh.zig");
const h = sdk.h;
const testing = std.testing;

// A variable no API declares, so the API's own server defaults cannot fill it.
const BASE = "https://api.example.test/bot{zzvar}";

fn baseOf(client: *sdk.SDK) []const u8 {
    return h.get_str(fh.at_home(client.options()), "base") orelse "";
}

test "server variable: a missing or empty value refuses construction" {
    const pass = sdk.make_options.passed(fh.path_of("server.variable"), ".{ .zzvar = \"...\" }");
    for ([_]sdk.Value{ h.omap(), h.jo(&.{.{ "zzvar", h.vstr("") }}) }) |variable| {
        switch (sdk.SDK.new(fh.at_path(h.jo(&.{
            .{ "base", h.vstr(BASE) },
            .{ "server", h.jo(&.{.{ "variable", variable }}) },
        })))) {
            .ok => return error.ConstructionShouldRefuse,
            .err => |e| {
                try testing.expectEqualStrings("server_var_required", e.code);
                try testing.expect(null != std.mem.indexOf(u8, e.msg, "the server variable 'zzvar' is required"));
                try testing.expect(null != std.mem.indexOf(u8, e.msg, BASE));
                try testing.expect(null != std.mem.indexOf(u8, e.msg, pass));
            },
        }
    }
}

// The refusal is cleaned: a credential the base URL carries is masked.
test "server variable: the refusal masks a credential the base URL carries" {
    const canary = "zzsecret-q7w8e9";
    switch (sdk.SDK.new(fh.at_path(h.jo(&.{
        .{ "base", h.vstr("https://user:" ++ canary ++ "@api.example.test/bot{zzvar}") },
        .{ "clean", h.jo(&.{.{ "values", h.ja(&.{h.vstr(canary)}) }}) },
    })))) {
        .ok => return error.ConstructionShouldRefuse,
        .err => |e| {
            try testing.expectEqualStrings("server_var_required", e.code);
            try testing.expect(null != std.mem.indexOf(u8, e.msg, "the server variable 'zzvar' is required"));
            try testing.expect(null == std.mem.indexOf(u8, e.msg, canary));
            try testing.expect(null != std.mem.indexOf(u8, e.msg, "https://user:[redacted]@api.example.test/bot{zzvar}"));
        },
    }
}

// The variables directly under `server`, as a client passed them before, are
// refused, naming where they are set now.
test "server variable: a map at server is refused" {
    switch (sdk.SDK.new(fh.at_path(h.jo(&.{
        .{ "base", h.vstr(BASE) },
        .{ "server", h.jo(&.{.{ "zzvar", h.vstr("T1") }}) },
    })))) {
        .ok => return error.ConstructionShouldRefuse,
        .err => |e| {
            try testing.expectEqualStrings("option_moved", e.code);
            const said = try std.fmt.allocPrint(h.A(), "the {s} option has moved: set {s} instead", .{
                fh.path_of("server"), fh.path_of("server.variable"),
            });
            try testing.expect(null != std.mem.indexOf(u8, e.msg, said));
        },
    }
}

test "server variable: a value fills the base" {
    const client = sdk.SDK.new(fh.at_path(h.jo(&.{
        .{ "auth", fh.auth_off() },
        .{ "base", h.vstr(BASE) },
        .{ "server", h.jo(&.{.{ "variable", h.jo(&.{.{ "zzvar", h.vstr("T1") }}) }}) },
    }))).ok;
    try testing.expectEqualStrings("https://api.example.test/botT1", baseOf(client));
}

test "server variable: test mode fills test-<name>" {
    const client = sdk.SDK.new(fh.at_path(h.jo(&.{
        .{ "base", h.vstr(BASE) },
        .{ "test", h.jo(&.{.{ "active", h.vbool(true) }}) },
    }))).ok;
    try testing.expectEqualStrings("https://api.example.test/bottest-zzvar", baseOf(client));

    const mock = sdk.test_sdk(h.vnull(), fh.at_path(h.jo(&.{.{ "base", h.vstr(BASE) }})));
    try testing.expectEqualStrings("https://api.example.test/bottest-zzvar", baseOf(mock));
}

// The index of the brace closing a placeholder opened at i: a name of word
// characters in braces, as the SDK reads one; any other brace is text.
fn placeholder_close(url: []const u8, i: usize) ?usize {
    if ('{' != url[i]) return null;
    var j = i + 1;
    while (j < url.len and (std.ascii.isAlphanumeric(url[j]) or '_' == url[j])) j += 1;
    return if (j > i + 1 and j < url.len and '}' == url[j]) j else null;
}

// A URL with each {name} as a client in test mode fills it from these values.
fn filled(url: []const u8, vars: sdk.Value) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < url.len) {
        if (placeholder_close(url, i)) |j| {
            const name = url[i + 1 .. j];
            const val = h.get_str(vars, name) orelse "";
            if (0 < val.len) out.appendSlice(h.A(), val) catch {} else {
                out.appendSlice(h.A(), "test-") catch {};
                out.appendSlice(h.A(), name) catch {};
            }
            i = j + 1;
        } else {
            out.append(h.A(), url[i]) catch {};
            i += 1;
        }
    }
    return out.items;
}

// A server the caller names gives the base and its own variables' defaults,
// beneath the caller's own, and the resolved options hold exactly that map:
// another server's defaults never reach it. A name the API does not declare
// is refused.
test "server variable: a server named by the caller" {
    const servers = h.getp(sdk.make_config(), "servers");
    const declared: []const sdk.Value = if (servers == .array) servers.array.data.items else &.{};
    var named: usize = 0;
    for (declared) |sv| {
        const name = h.get_str(sv, "name") orelse continue;
        const own = h.getp(sv, "variables");
        const client = sdk.SDK.new(fh.at_path(h.jo(&.{
            .{ "test", h.jo(&.{.{ "active", h.vbool(true) }}) },
            .{ "server", h.jo(&.{
                .{ "name", h.vstr(name) },
                .{ "variable", h.jo(&.{.{ "zzown", h.vstr("Z1") }}) },
            }) },
        }))).ok;
        const resolved = fh.at_home(client.options());
        const vars = h.getpath(&.{ "server", "variable" }, resolved);
        try testing.expectEqualStrings("Z1", h.get_str(vars, "zzown") orelse "");
        try testing.expect(vars == .object);
        var it = vars.object.iterator();
        while (it.next()) |kv| {
            if (std.mem.eql(u8, kv.key_ptr.*, "zzown")) continue;
            try testing.expect(own == .object and null != own.object.get(kv.key_ptr.*));
            try testing.expectEqualStrings(h.get_str(own, kv.key_ptr.*) orelse "", h.get_str(vars, kv.key_ptr.*) orelse "");
        }
        if (own == .object) try testing.expect(own.object.count() + 1 == vars.object.count());
        try testing.expectEqualStrings(filled(h.get_str(sv, "url") orelse "", vars), baseOf(client));
        named += 1;
    }

    switch (sdk.SDK.new(fh.at_path(h.jo(&.{
        .{ "test", h.jo(&.{.{ "active", h.vbool(true) }}) },
        .{ "server", h.jo(&.{.{ "name", h.vstr("zznone") }}) },
    })))) {
        .ok => return error.ConstructionShouldRefuse,
        .err => |e| try testing.expectEqualStrings("server_unknown", e.code),
    }
    std.debug.print("\nserver variable: {d} named server(s) gave the base and only their own variables\n", .{named});
}
