// Secret access via a vendored @voxgig/sekreto provider chain, and the
// access-token exchange some APIs require on top of it. The zig port of
// tm/ts/src/feature/secrets/SecretsFeature.ts, following the GO port's
// structure (feature/secrets_feature.go) - same contract, zig idiom.
//
// The credential option the scheme binds keeps its old meaning: an explicit
// credential given in code. This feature makes it ONE SOURCE among several
// rather than the only one: when active, the credential is resolved through a
// sekreto chain in which the explicit option (when set) is the FIRST
// provider - a `memory` store named `options` - so an explicit value always
// wins, by sekreto's own first-hit rule rather than by special-case logic.
// When the option is unset the remaining providers (env, dotenv, a vault)
// are asked in order, and moving a credential from code to a vault becomes
// a configuration change.
//
// MISS vs ERROR (sekreto's invariant, and STRUCTURAL in this port: a lookup
// answers `.ok = null` for a miss and `.err = message` for a failure): a
// provider MISS falls through - the op proceeds, unauthenticated if nothing
// else supplies a credential. A provider ERROR (unreachable vault, bad
// creds) must FAIL the op: a broken vault never degrades into an
// unauthenticated request.
//
// WHERE RESOLUTION HAPPENS, and why it is not the PreSpec hook. zig's
// `Feature.VTable.dispatch` returns void (core/types.zig), so a hook cannot
// fail an operation the way ts's awaited hook rejection can - and `direct()`
// / `graphql()` run no feature hooks at all (Main.fragment.zig raw_request
// calls sdkUtility.fetch directly). So, exactly as in the go and rust ports,
// resolution happens at the TRANSPORT SEAM: the one place every wire path
// crosses. The wrapper refuses to send while the last resolution stands
// failed, which is fail-closed for the entity pipeline and the raw paths
// alike, with one implementation. The wrapper is installed FIRST, before the
// chain is built, so a construction failure of any kind still leaves the
// gate in place.
//
// WHERE THE CREDENTIAL LIVES, and why it is not the options. As in every
// port, this feature never writes the credential option. The option table on
// the root context is what every request reads, so a feature that wrote into
// it would be visible everywhere at once and would defeat the `auth: null`
// suppression pin. The resolved credential is held in FEATURE STATE and
// placed on each request at the transport, where and as prepare_auth places
// it, so the wire is identical and the table stays frozen after
// construction.
//
// EXCHANGE: some APIs will not take a long-lived credential at all. What
// the chain resolves is then a REFRESH token, which buys a short-lived
// ACCESS token from a token endpoint (`exchange.path`, relative to
// options.base); the access token is what every request carries, and when
// a response status in `exchange.statuses` (401) says it is spent the
// wrapper buys another and retries the same request once. Test mode buys
// nothing and answers with a deterministic fake token.
//
// THE EXCHANGE'S TRANSPORT OF LAST RESORT. The SDK's own default_http_fetch
// (core/utility.zig) has no live HTTP client - a real deployment injects
// `system.fetch`. The exchange uses `system.fetch` when there is one; when
// there is not, it uses the vendored sekreto plugins' own HTTP round-trip
// (`sekretoplugins.httpjson.fetchjson`: std.http.Client + std.crypto.tls,
// no external dependency), which the generated feature/secrets/plugins.zig
// always exports. That keeps the HTTP transport INSIDE the gated feature:
// an SDK without secrets links none of it. Deliberately NOT the SDK
// transport, which this feature wraps - sending the token request back
// through it would recurse on the first expiry.
//
// THE ENVIRONMENT. zig 0.16 removed std.os.environ: a library cannot read
// the process environment by itself, and sekreto's Config asks for the map.
// The SDK builds it from the block std's startup code hands to
// `std.Io.Threaded.global_single_threaded` (core/mem.zig's io) - present in
// every build mode and needing no libc - and an application that holds
// `init.environ_map` can hand its own in through `SecretsFeature
// .set_environ` before constructing the client (the test suite does).
//
// THREADING: the zig SDK is single-threaded by construction (one process
// arena, one Utility mutated in place by every wrapping feature), so go's
// mutex/channel machinery for shared in-flight resolutions and purchases
// collapses to plain fields here, as it does in rust.
//
// Every refusal this feature raises carries the error code `secrets`, so a
// caller can tell a secrets failure from a transport failure.

const std = @import("std");
const h = @import("../core/helpers.zig");
const mem = @import("../core/mem.zig");
const err = @import("../core/error.zig");
const types = @import("../core/types.zig");
const utility = @import("../core/utility.zig");
const sup = @import("support.zig");
const option = @import("../utility/option.zig");

// NAMED BUILD MODULES, not paths: the vendored trees under feature/secrets/
// are the roots of the `sekreto` and `sekretoplugins` modules build.zig
// declares (Main_zig FEATURE_MODULES) - only when this feature is active,
// which is also the only time anything analyses this file. A path import
// would put the vendored files in two modules at once ("file exists in
// multiple modules").
const sekreto = @import("sekreto");
const sekplugins = @import("sekretoplugins");

const Value = h.Value;
const Allocator = std.mem.Allocator;
const Context = types.Context;
const Feature = types.Feature;
const Fetcher = types.Fetcher;
const E = err.E;

const pv = sekreto.plugin.value;
const Environ = std.process.Environ;

const ERRCODE = "secrets";

const GRANT_CLIENT = "client_credentials";

// An env store holds these as CLIENT_ID and CLIENT_SECRET.
const CLIENT_ID = "client.id";
const CLIENT_SECRET = "client.secret";

/// The access-token exchange, normalised once at init. Null when off, so
/// every later decision is one optional check.
const Exchange = struct {
    client: bool,
    path: []const u8,
    url: []const u8,
    method: []const u8,
    request: []const u8,
    response: []const u8,
    scope: []const u8,
    statuses: []const i64,
    retries: i64,
    sameorigin: bool,
};

/// Everything the transport wrapper needs, heap-allocated once per feature
/// so the wrapper's closure context and the feature share it.
pub const State = struct {
    /// The root context this feature was initialised against: its `client`
    /// carries the mode (test mode buys nothing) and its option table holds
    /// the resolved options, READ-ONLY here - see the header note.
    rootctx: ?*Context = null,

    /// What prepare_auth was generated from: the config declares auth only
    /// where it places a credential, and the scheme the client sends decides
    /// whether a credential is composed as Basic, and where it goes.
    declared: bool = false,
    basic: bool = false,
    credin: []const u8 = "header",
    credname: []const u8 = "Authorization",

    /// The options the scheme's slots bind: the credential, and Basic's password.
    credid: []const u8 = "",
    passid: []const u8 = "",

    secretname: []const u8 = "",
    cache: bool = true,
    exchange: ?Exchange = null,

    /// The LIVE chain, for callers who want arbitrary secrets or redaction.
    sek: ?*sekreto.Sekreto = null,

    /// The environment map the chain's `env` provider reads. Owned here so
    /// the `Config` pointer into it stays valid for the client's life.
    envmap: Environ.Map = undefined,

    /// The RESOLVED credential, injected into each request at the transport
    /// seam - never written into the shared options map.
    cred: []const u8 = "",
    /// The refresh token the chain resolved, when exchanging.
    refresh: []const u8 = "",
    /// The client's own id and secret, under the client-credentials grant.
    clientid: []const u8 = "",
    clientsecret: []const u8 = "",
    /// When the token bought is to be renewed, in milliseconds.
    renewat: ?i64 = null,

    /// A settled SUCCESSFUL resolution. Kept only while caching is on
    /// (`cache: false` means every request asks the chain again), and never
    /// set by a FAILURE - a transient vault outage must not poison the
    /// client permanently.
    resolved: bool = false,

    /// A chain that could not be built. The transport gate refuses to send
    /// while this stands, which keeps a misconfigured chain fail-closed
    /// rather than silently unauthenticated.
    initerr: ?[]const u8 = null,

    /// The GET-only guard's refusal of a provider's request: sekreto carries
    /// only the message, so the gate reads the refusal from here.
    guarded: ?[]const u8 = null,
};

pub const SecretsFeature = struct {
    name: []const u8 = "secrets",
    active: bool = true,
    add_opts: Value = .{ .null = {} },
    options: Value = .{ .null = {} },
    state: *State,

    pub fn make() Feature {
        const self = h.A().create(SecretsFeature) catch unreachable;
        const state = h.A().create(State) catch unreachable;
        state.* = .{};
        self.* = .{ .state = state };
        return .{ .ptr = @ptrCast(self), .vtable = &vtable };
    }

    /// The process environment the `env` provider reads, handed in by the
    /// application - a zig 0.16 `main(init)` holds it as `init.environ_map`.
    /// Null (the default) means the SDK builds one itself from std's startup
    /// block. Read at the NEXT construction: set it before `new()`.
    pub fn set_environ(map: ?*const Environ.Map) void {
        given_environ = map;
    }

    /// The resolved credential (empty when none) - the state the transport
    /// injects. Read here rather than from the options map, which this
    /// feature never mutates.
    pub fn credential(self: *SecretsFeature) []const u8 {
        return self.state.cred;
    }

    /// The construction failure the gate is refusing on, if any.
    pub fn init_error(self: *SecretsFeature) ?[]const u8 {
        return self.state.initerr;
    }

    /// The LIVE sekreto instance (the zig spelling of ts's public sekreto()
    /// accessor). Never a clone: it holds provider state and the cache.
    pub fn sek(self: *SecretsFeature) ?*sekreto.Sekreto {
        return self.state.sek;
    }

    /// A transparent read through the chain: the value, or sekreto's own
    /// message (a miss is `sekreto: unknown secret: <name>`).
    pub fn get(self: *SecretsFeature, name: []const u8) sekreto.Answer([]const u8) {
        const s = self.state.sek orelse return .{ .err = "secrets: no provider chain" };
        return s.get(name) catch .{ .err = "secrets: out of memory" };
    }

    /// A directed read: only the named store is asked.
    pub fn getfrom(self: *SecretsFeature, store: []const u8, name: []const u8) sekreto.Answer([]const u8) {
        const s = self.state.sek orelse return .{ .err = "secrets: no provider chain" };
        return s.getfrom(store, name) catch .{ .err = "secrets: out of memory" };
    }

    /// Every value the chain has ever resolved, replaced in `text`.
    pub fn redact(self: *SecretsFeature, text: []const u8) []const u8 {
        const s = self.state.sek orelse return text;
        return sekreto.redact(h.A(), text, s.seen.items) catch text;
    }

    /// Resolve now, rather than at the next request. Returns the failure
    /// message when the chain refuses.
    pub fn resolve_now(self: *SecretsFeature) ?[]const u8 {
        const ctx = self.state.rootctx orelse return null;
        resolve(self.state, ctx) catch {
            const e = ctx.take_err();
            return if (e) |pe| pe.msg else "secrets: resolution failed";
        };
        return null;
    }

    fn vname(p: *anyopaque) []const u8 {
        return self_of(p).name;
    }
    fn vactive(p: *anyopaque) bool {
        return self_of(p).active;
    }
    fn vaddopts(p: *anyopaque) Value {
        return self_of(p).add_opts;
    }

    // Sync by feature contract: build the chain, never look anything up
    // here.
    fn vinit(p: *anyopaque, ctx: *Context, options: Value) void {
        const self = self_of(p);
        self.options = options;
        self.active = sup.fopt_bool(options, "active", false);
        if (!self.active) return;

        const st = self.state;
        st.rootctx = ctx;

        st.declared = option.config_option(ctx, option.entry("auth")) == .object;
        const scheme = option.scheme(ctx);
        st.basic = std.mem.eql(u8, h.get_str(scheme, "kind") orelse "", "basic");
        st.credid = option.slot_id(scheme, null) orelse st.credid;
        if (st.basic) st.passid = option.slot_id(scheme, "pass") orelse st.passid;
        const credin = h.get_str(h.getp(scheme, "auth"), "in") orelse "";
        if (std.mem.eql(u8, credin, "query") or std.mem.eql(u8, credin, "cookie")) st.credin = credin;
        const credname = str_of(option.config_option(ctx, option.entry("auth.name")));
        if (0 != credname.len) st.credname = credname;

        // Wrap the transport FIRST. The fail-closed gate needs the seam
        // whenever the feature is active - hooks cannot fail an operation
        // and the raw paths run none - and the exchange additionally needs
        // to SEE responses, since a spent token is only ever discovered from
        // one.
        // Installed before the chain is built so that nothing below can
        // leave an active feature with an unguarded transport.
        const util = ctx.util();
        const w = h.A().create(WrapCtx) catch unreachable;
        w.* = .{ .inner = util.fetcher, .state = st };
        util.fetcher = .{ .ctx = @ptrCast(w), .call = wrapCall };

        const named = sup.fopt_str(options, "name", "");
        st.secretname = if (0 < named.len) named else st.credid;
        st.cache = sup.fopt_bool(options, "cache", true);

        const xopts = sup.fopt_map(options, "exchange");
        if (sup.fopt_bool(xopts, "active", false)) {
            var statuses: std.ArrayList(i64) = .empty;
            const raw = sup.fopt_list(xopts, "statuses");
            if (raw == .array) {
                for (raw.array.data.items) |v| statuses.append(h.A(), h.to_int(v)) catch {};
            }
            if (0 == statuses.items.len) statuses.append(h.A(), 401) catch {};
            st.exchange = .{
                .client = std.mem.eql(u8, sup.fopt_str(xopts, "grant", "refresh_token"), GRANT_CLIENT),
                .path = sup.fopt_str(xopts, "path", "auth/token"),
                .url = sup.fopt_str(xopts, "url", ""),
                .method = sup.fopt_str(xopts, "method", "POST"),
                .request = sup.fopt_str(xopts, "request", "refresh_token"),
                .response = sup.fopt_str(xopts, "response", "access_token"),
                .scope = sup.fopt_str(xopts, "scope", ""),
                .statuses = statuses.items,
                .retries = sup.fopt_int(xopts, "retries", 1),
                .sameorigin = std.mem.eql(u8, sup.fopt_str(xopts, "redirect", "refuse"), "same-origin"),
            };
        }

        const alloc = h.A();

        // The explicit credential, when set, is the first store in the
        // chain.
        //
        // WHICH option that is depends on the exchange. Without one, the
        // secret being resolved IS the credential the transport sends, so
        // the option the scheme binds is it. With one, the secret is a
        // REFRESH token, or the client's own id and secret, and that option
        // means the opposite thing - an access token the caller already
        // holds - so the explicit seats belong to the exchange's options,
        // and it is left alone to serve as the starting access token (see
        // hold).
        var seats: [2]sekreto.KeyValue = undefined;
        var nseats: usize = 1;
        if (st.exchange) |x| {
            if (x.client) {
                seats[0] = .{ .key = CLIENT_ID, .value = sup.fopt_str(xopts, "clientid", "") };
                seats[1] = .{ .key = CLIENT_SECRET, .value = sup.fopt_str(xopts, "clientsecret", "") };
                nseats = 2;
            } else {
                seats[0] = .{ .key = st.secretname, .value = sup.fopt_str(xopts, "refresh", "") };
            }
        } else {
            seats[0] = .{ .key = st.secretname, .value = str_of(client_option(st, st.credid)) };
        }

        var specs: std.ArrayList(sekreto.ProviderSpec) = .empty;
        var seated: std.ArrayList(sekreto.KeyValue) = .empty;

        for (seats[0..nseats]) |seat| {
            if (0 == seat.value.len) continue;
            // Every value this feature resolves or buys is a secret the SDK
            // handles, and none arrives under an option key the intake
            // registration saw.
            util.clean_add(ctx, seat.value);
            const keyed = sekreto.envkey(alloc, seat.key, "") catch
                sekreto.Answer([]const u8){ .err = "secrets: out of memory" };
            switch (keyed) {
                .ok => |key| seated.append(alloc, .{ .key = key, .value = seat.value }) catch {},
                .err => |message| {
                    if (st.initerr == null) st.initerr = message;
                },
            }
        }

        if (0 != seated.items.len) {
            specs.append(alloc, .{ .kind = "memory", .name = "options", .values = seated.items }) catch {};
        }

        const providers = sup.fopt_list(options, "providers");
        if (providers == .array) {
            for (providers.array.data.items) |entry| {
                switch (entry) {
                    // A provider written as a callable (see FuncProvider).
                    .function => {
                        const index = func_providers.items.len;
                        func_providers.append(alloc, entry) catch unreachable;
                        specs.append(alloc, .{
                            .kind = FUNC_KIND,
                            .name = "custom",
                            .path = std.fmt.allocPrint(alloc, "{d}", .{index}) catch "0",
                        }) catch {};
                    },
                    // A spec map: the same keys every port's spec uses,
                    // read back through sekreto's own decoder.
                    .object => specs.append(alloc, sekreto.provider.specof(to_plugin_value(entry))) catch {},
                    // FAIL CLOSED, never drop. An entry that is neither a
                    // callable nor a spec (a bare "hashicorp" where a spec
                    // map was meant) must not leave the chain quietly
                    // shorter than the options say: sekreto's own wording
                    // lands in the init-failure gate, which refuses to send.
                    // The zig ProviderSpec is a typed struct, so the refusal
                    // is raised at this arm, as the go and rust ports do.
                    else => {
                        if (st.initerr == null) {
                            st.initerr = std.fmt.allocPrint(
                                alloc,
                                "sekreto: not a provider or a provider spec: {s}",
                                .{h.stringify(entry)},
                            ) catch "sekreto: not a provider or a provider spec";
                        }
                    },
                }
            }
        }

        if (st.initerr != null) return;

        // The plugin DEFINITIONS the model selected, from the GENERATED
        // module root (feature/secrets/plugins.zig, Config_zig
        // FeaturePlugins). Upstream sekreto's contract since the registry
        // was retired: a kind not passed in is unknown to this Sekreto, so
        // the model's choice of plugin groups IS the SDK's provider
        // vocabulary. Plus this feature's own callable kind.
        var defs: std.ArrayList(sekreto.Definition) = .empty;
        for (sekplugins.SELECTED) |d| defs.append(alloc, d) catch {};
        defs.append(alloc, FUNC_DEFINITION) catch {};

        st.envmap = environ_map(alloc);

        const built = sekreto.Sekreto.init(alloc, .{ .io = h.IO(), .env = &st.envmap }, .{
            .providers = specs.items,
            .plugins = defs.items,
            .cache = st.cache,
            // A vault provider's own requests meet the GET-only guard too.
            .refuse = .{ .ctx = st, .ask = refuse },
        }) catch sekreto.Answer(*sekreto.Sekreto){ .err = "secrets: out of memory" };

        switch (built) {
            .ok => |made| st.sek = made,
            // Init cannot fail construction the way ts's throwing init does;
            // the transport gate refuses to send instead.
            .err => |message| st.initerr = message,
        }
    }

    fn vdispatch(p: *anyopaque, name: []const u8, ctx: *Context) void {
        // The model declares a PreSpec hook (as go's does); resolution
        // happens at the transport instead, for the reasons in the header.
        _ = p;
        _ = name;
        _ = ctx;
    }

    fn self_of(p: *anyopaque) *SecretsFeature {
        return @ptrCast(@alignCast(p));
    }

    const vtable = Feature.VTable{
        .name = vname,
        .active = vactive,
        .add_options = vaddopts,
        .init = vinit,
        .dispatch = vdispatch,
    };
};

// ---- the environment -----------------------------------------------------

/// An application-supplied environment map (SecretsFeature.set_environ).
var given_environ: ?*const Environ.Map = null;

/// The map the chain's `env` provider reads: the application's when it gave
/// one, else the process environment as std's startup code recorded it on
/// the global single-threaded Io (which core/mem.zig uses for everything
/// else). Empty - never a crash - on a target where std records nothing.
fn environ_map(alloc: Allocator) Environ.Map {
    if (given_environ) |given| {
        return given.clone(alloc) catch Environ.Map.init(alloc);
    }
    const process_environ = mem.threaded().environ.process_environ;
    return Environ.createMap(process_environ, alloc) catch Environ.Map.init(alloc);
}

// ---- a provider written as a callable ------------------------------------

/// The kind name of a provider given as a plain callable in `providers`.
const FUNC_KIND = "sdkfunc";

/// The callables handed in through `providers`, in registration order.
///
/// MODULE-GLOBAL, for the reason sekreto's own port keeps its `building`
/// slot global: a definition's `define` is a bare function pointer with no
/// context, and voxgig/plugin option values are strings and numbers, not
/// pointers - so the spec carries the callable's INDEX here (in `path`)
/// and `makefunc` reads it back. Append-only for the life of the process.
var func_providers: std.ArrayList(Value) = .empty;

/// A provider given as a plain callable.
///
/// A live provider cannot travel inside a Value - the SDK union is a CLOSED
/// data union, and widening the vendored struct library to carry SDK
/// objects would be wrong - and a zig provider kind is a comptime
/// definition, so go's `providers: [&customProvider{...}]` has no direct
/// translation. This is the Value-shaped answer (the same one rust gives):
/// the callable is handed the secret NAME and answers
///
///   a string                       -> a HIT
///   null / no value                -> a MISS, the chain continues
///   { "__err__": "..." }           -> an ERROR, which fails the operation
///
/// The miss/error split is the whole point: conflating them turns a broken
/// vault into a silent unauthenticated request. The `__err__` shape is the
/// one the Value seams already speak (system.fetch signals a transport
/// failure the same way).
const FuncProvider = struct {
    f: Value,

    pub fn lookup(self: *FuncProvider, alloc: Allocator, name: []const u8) Allocator.Error!sekreto.Found {
        const out = h.call_vfn(self.f, h.vstr(name));
        return switch (out) {
            .string => |s| .{ .ok = try alloc.dupe(u8, s) },
            .object => if (h.get_str(out, "__err__")) |message|
                .{ .err = try alloc.dupe(u8, message) }
            else
                .{ .ok = null },
            else => .{ .ok = null },
        };
    }

    pub fn describe(_: *FuncProvider, alloc: Allocator) Allocator.Error![]const u8 {
        return alloc.dupe(u8, "custom");
    }

    pub fn deinit(_: *FuncProvider, _: Allocator) void {}
};

fn makefunc(alloc: Allocator, config: sekreto.Config, spec: sekreto.ProviderSpec) Allocator.Error!sekreto.Answer(sekreto.Provider) {
    _ = config;
    const index = std.fmt.parseInt(usize, spec.path, 10) catch func_providers.items.len;
    if (index >= func_providers.items.len) {
        return .{ .err = try sekreto.fail(alloc, "secrets: no callable provider at {s}", .{spec.path}) };
    }
    return .{ .ok = try sekreto.provide(alloc, FuncProvider, .{ .f = func_providers.items[index] }) };
}

const FUNC_DEFINITION = sekreto.providerplugin(FUNC_KIND, makefunc);

// ---- SDK Value -> voxgig/plugin Value ------------------------------------

/// SDK Value -> voxgig/plugin Value, so an option map can be handed to
/// sekreto's `specof`. The two are different types on purpose: the plugin
/// value is an arena-allocated pointer tree the host owns for the life of
/// the process; the SDK's is the vendored struct library's reference-stable
/// union. Callables have no counterpart and become null.
fn to_plugin_value(v: Value) *pv.Value {
    return switch (v) {
        .bool => |b| pv.vbool(b),
        .integer => |n| pv.vnum(@floatFromInt(n)),
        .float => |f| pv.vnum(f),
        .string => |s| pv.vstr(pv.dupe(s)),
        .number_string => |s| pv.vstr(pv.dupe(s)),
        .array => |list| blk: {
            const out = pv.vlist();
            for (list.data.items) |item| pv.push(out, to_plugin_value(item));
            break :blk out;
        },
        .object => |m| blk: {
            const out = pv.vmap();
            var it = m.iterator();
            while (it.next()) |kv| pv.set(out, kv.key_ptr.*, to_plugin_value(kv.value_ptr.*));
            break :blk out;
        },
        else => pv.vnull(),
    };
}

// ---- the transport seam --------------------------------------------------

const WrapCtx = struct {
    inner: Fetcher,
    state: *State,
};

fn wrapCall(p: *anyopaque, ctx: *Context, url: []const u8, fetchdef: Value) E!Value {
    const w: *WrapCtx = @ptrCast(@alignCast(p));
    return transport(w.state, ctx, url, fetchdef, w.inner);
}

fn transport(st: *State, ctx: *Context, url: []const u8, fetchdef: Value, inner: Fetcher) E!Value {
    // Fail-closed, at the ONE seam every wire path crosses. Entity ops,
    // direct(), graphql() and the exchange retries all come through here,
    // so resolving HERE is what gives the raw paths - which run no feature
    // hooks at all - the same credential the entity pipeline gets. A
    // provider ERROR refuses the request with the provider's own message;
    // never an unauthenticated send.
    if (st.initerr) |message| return ctx.fail(ERRCODE, message);

    try resolve(st, ctx);
    renew(st, ctx);

    // Place the resolved credential on THIS request. What prepare_auth
    // placed came from the credential option; the chain-resolved value lives in
    // feature state instead, so the wrapper places it here - same
    // construction, same suppression rules - and the shared options map
    // stays untouched. A MISS leaves whatever prepare_auth built, which is
    // nothing.
    const own = owns(st, ctx);
    const sent = if (0 != st.cred.len and !own) reauth(st, url, fetchdef, st.cred) else url;

    // A call that passes its own credential header sends that, as
    // prepare_auth leaves it, and buys nothing on its refusal.
    if (st.exchange == null or own) return inner.invoke(ctx, sent, fetchdef);

    return with_refresh(st, ctx, sent, fetchdef, inner);
}

// sekreto's Refuse: the guard's message for a provider's request, kept on
// the state for the gate as well.
fn refuse(p: ?*anyopaque, alloc: Allocator, method: []const u8, url: []const u8) Allocator.Error!?[]const u8 {
    const st: *State = @ptrCast(@alignCast(p orelse return null));
    const msg = utility.getonly_refusal(url, h.jo(&.{.{ "method", h.vstr(method) }})) orelse return null;
    st.guarded = msg;
    return try alloc.dupe(u8, msg);
}

// One resolution, shared by every request. A settled SUCCESS is kept only
// when caching is on; a FAILURE is never kept, so a transient vault outage
// never poisons the client permanently - the next operation asks again.
fn resolve(st: *State, ctx: *Context) E!void {
    if (st.initerr) |message| return ctx.fail(ERRCODE, message);
    if (st.resolved) return;

    resolve_once(st, ctx) catch |e| {
        st.resolved = false;
        return e;
    };

    if (st.cache) st.resolved = true;
}

fn resolve_once(st: *State, ctx: *Context) E!void {
    const s = st.sek orelse return;
    if (!auth_on(st)) return;

    if (st.exchange) |x| {
        if (x.client) {
            st.clientid = (try lookup(st, ctx, s, CLIENT_ID)) orelse "";
            st.clientsecret = (try lookup(st, ctx, s, CLIENT_SECRET)) orelse "";
            return hold(st, ctx);
        }
    }

    const value = try lookup(st, ctx, s, st.secretname);

    if (st.exchange == null) {
        // An UNCACHED miss after an earlier hit is a revocation: the chain
        // now says no provider has the secret, so the resolved value must
        // not keep going out on the wire. (An explicit credential OPTION is
        // never lost here - it seats FIRST in the chain as a memory
        // provider, so the chain HITS while one is set and the miss branch
        // is unreachable.)
        st.cred = value orelse "";
        return;
    }

    // Exchanging: what the chain resolved is the REFRESH token, kept for
    // every later purchase. A miss is not fatal here - an explicit credential
    // may already hold a usable access token, and the API is what gets to
    // say whether it does.
    st.refresh = value orelse "";

    return hold(st, ctx);
}

fn lookup(st: *State, ctx: *Context, s: *sekreto.Sekreto, name: []const u8) E!?[]const u8 {
    st.guarded = null;
    const found = s.trysecret(name) catch
        return ctx.fail(ERRCODE, "secrets: out of memory");

    const value: ?[]const u8 = switch (found) {
        // A provider ERROR fails the op (via the transport gate); only a
        // MISS falls through. The message is copied out: sekreto owns and
        // replaces it on the next failure. The guard's refusal is the SDK's
        // own error.
        .err => |message| {
            if (st.guarded) |msg| {
                st.guarded = null;
                return ctx.fail("fetch_getonly_block", msg);
            }
            return ctx.fail(ERRCODE, h.A().dupe(u8, message) catch message);
        },
        .ok => |v| v,
    };
    if (value) |v| ctx.util().clean_add(ctx, v);
    return value;
}

fn hold(st: *State, ctx: *Context) E!void {
    if (0 == st.cred.len) {
        // A starting access token supplied as the OPTION: read from the
        // frozen option table (no feature ever writes it).
        st.cred = str_of(client_option(st, st.credid));
    }
    if (0 != st.cred.len) {
        // A starting access token was supplied. Spend it: if it is stale
        // the API answers with an expiry status and the wrapper buys
        // another, which is the same path expiry takes anyway.
        return;
    }

    _ = try buy(st, ctx);
}

// Replaces a token past the life its purchase stated. A failed purchase
// leaves the token held for the API to judge, as a failed purchase on a
// refusal does.
fn renew(st: *State, ctx: *Context) void {
    const at = st.renewat orelse return;
    if (h.now_ms() < at) return;
    if (buy(st, ctx)) |_| {} else |_| {
        _ = ctx.take_err();
    }
}

// Buy a token and try the request again when the API says the current one
// is spent.
//
// The retry re-places the credential, in the fetchdef's headers or the URL
// sent again, because the synchronous prepare_auth placed it before this
// request left and it carries the token that just failed. Rebuilt the way
// prepare_auth builds it, from the same options.auth name and prefix, so
// the two cannot drift.
fn with_refresh(st: *State, ctx: *Context, url: []const u8, fetchdef: Value, inner: Fetcher) E!Value {
    // A refusal of an unauthenticated request is not an expired token, and
    // retrying would transmit the credential that auth off withholds.
    if (!auth_on(st)) return inner.invoke(ctx, url, fetchdef);

    const max = if (st.exchange) |x| x.retries else 0;
    var attempt: i64 = 0;
    var sent = url;

    while (true) {
        // The credential THIS attempt goes out with, captured before it
        // leaves: it is what tells a stale refusal apart from a fresh one.
        const used = st.cred;

        const res = try inner.invoke(ctx, sent, fetchdef);

        if (attempt >= max or !spent(st, res)) return res;

        // A token another request already bought is spent before buying: a
        // second exchange for a token that is already fresh is wasted, and
        // on a provider that invalidates the previous credential on
        // issuance it breaks the first request's own retry.
        const current = st.cred;
        const token: []const u8 = if (0 != current.len and !std.mem.eql(u8, current, used))
            current
        else
            buy(st, ctx) catch {
                // The purchase failed: answer with the API's own refusal
                // rather than this one. The caller asked for data, and the
                // refusal is the more useful of the two - the exchange error
                // is a symptom. The parked error must not outlive this
                // decision, or a SUCCESSFUL return would carry a pending
                // failure into the next pipeline stage.
                _ = ctx.take_err();
                return res;
            };

        sent = reauth(st, sent, fetchdef, token);
        attempt += 1;
    }
}

fn spent(st: *State, res: Value) bool {
    const status = sup.fres_status(res) orelse return false;
    const x = st.exchange orelse return false;
    for (x.statuses) |s| {
        if (s == status) return true;
    }
    return false;
}

// An option of the client, as its table holds it.
fn client_option(st: *State, id: []const u8) Value {
    const ctx = st.rootctx orelse return h.vnull();
    return option.held(ctx, option.entry(id));
}

fn str_of(v: Value) []const u8 {
    return if (v == .string) v.string else "";
}

// prepare_auth's decision: auth the config declares, not switched off.
fn auth_on(st: *State) bool {
    return st.declared and !h.veq(client_option(st, "auth.active"), h.vbool(false));
}

// The header prepare_auth writes: auth.name, or the declared name, lower-cased.
fn headername(st: *State) []const u8 {
    const name = str_of(client_option(st, "auth.name"));
    return std.ascii.allocLowerString(h.A(), if (0 == name.len) st.credname else name) catch st.credname;
}

// Whether a header name is the declared one or the run-time one, in any case.
fn credheader(st: *State, key: []const u8) bool {
    const name = str_of(client_option(st, "auth.name"));
    return std.ascii.eqlIgnoreCase(key, st.credname) or
        (0 != name.len and std.ascii.eqlIgnoreCase(key, name));
}

// prepare_auth's first exit: the call passes the credential header itself,
// under the declared or the run-time name, in any case.
fn owns(st: *State, ctx: *Context) bool {
    if (!std.mem.eql(u8, st.credin, "header")) return false;
    for (utility.call_args(ctx, "header")) |arg| {
        if (!h.is_noval(arg.val) and credheader(st, arg.wire)) return true;
    }
    const call = ctx.ctrl.headers;
    if (call != .object) return false;
    var it = call.object.iterator();
    while (it.next()) |kv| {
        if (!h.is_noval(kv.value_ptr.*) and credheader(st, kv.key_ptr.*)) return true;
    }
    return false;
}

// prepare_auth's other exit: a signing scheme's credential is the signature
// the hmac feature writes on each attempt.
fn signs(st: *State) bool {
    const ctx = st.rootctx orelse return false;
    return std.mem.eql(u8, h.get_str(option.scheme(ctx), "kind") orelse "", "hmac");
}

// Under Basic the token is the user half: prepare_auth's pair.
fn pair(st: *State, token: []const u8) []const u8 {
    const secret = str_of(client_option(st, st.passid));
    const text = std.fmt.allocPrint(h.A(), "{s}:{s}", .{ token, secret }) catch return token;
    const enc = std.base64.standard.Encoder;
    const buf = h.A().alloc(u8, enc.calcSize(text.len)) catch return token;
    const out = enc.encode(buf, text);
    if (st.rootctx) |ctx| ctx.util().clean_add(ctx, out);
    return out;
}

// Place the credential where prepare_auth places it for the declared scheme:
// a header, the query of the URL sent, or the cookie. Answers the URL to send.
fn reauth(st: *State, url: []const u8, fetchdef: Value, token: []const u8) []const u8 {
    if (signs(st)) return url;
    if (std.mem.eql(u8, st.credin, "header")) {
        reheader(st, fetchdef, token);
        return url;
    }

    const name: []const u8 = switch (client_option(st, "auth.name")) {
        .string => |s| if (0 == s.len) st.credname else s,
        else => st.credname,
    };

    // Suppressed auth removes it, as prepare_auth does.
    const value: ?[]const u8 = if (auth_on(st)) token else null;

    if (std.mem.eql(u8, st.credin, "query")) return requery(url, name, value);

    const headers = h.getp(fetchdef, "headers");
    if (headers == .object) recookie(headers, name, value);
    return url;
}

// The URL with the credential's pair in its query, as make_url writes one:
// the token in place of the first pair of that name, any repeat dropped, and
// appended when absent. No token leaves no pair of that name, and no `?`
// before nothing.
fn requery(url: []const u8, name: []const u8, token: ?[]const u8) []const u8 {
    const key = h.esc_url(name);
    const at = std.mem.indexOfScalar(u8, url, '?');
    const base = url[0 .. at orelse url.len];
    var fresh: ?[]const u8 = null;
    if (token) |t| fresh = std.fmt.allocPrint(h.A(), "{s}={s}", .{ key, h.esc_url(t) }) catch return url;
    var kept: std.ArrayList([]const u8) = .empty;
    if (at) |i| {
        var pairs = std.mem.splitScalar(u8, url[i + 1 ..], '&');
        while (pairs.next()) |piece| {
            const eq = std.mem.indexOfScalar(u8, piece, '=') orelse piece.len;
            if (!std.mem.eql(u8, piece[0..eq], key)) {
                kept.append(h.A(), piece) catch return url;
            } else if (fresh) |f| {
                kept.append(h.A(), f) catch return url;
                fresh = null;
            }
        }
    }
    if (fresh) |f| kept.append(h.A(), f) catch return url;
    if (0 == kept.items.len) return base;
    const query = std.mem.join(h.A(), "&", kept.items) catch return url;
    return std.fmt.allocPrint(h.A(), "{s}?{s}", .{ base, query }) catch url;
}

// The cookie header with the credential's cookie holding the token, every
// other cookie kept. No token leaves no cookie of that name, and no header
// when no cookie is left.
fn recookie(headers: Value, name: []const u8, token: ?[]const u8) void {
    var kept: std.ArrayList([]const u8) = .empty;
    kept.appendSlice(h.A(), h.cookie_keep(h.get_str(headers, "cookie") orelse "", &[_][]const u8{name})) catch return;
    if (token) |t| kept.append(h.A(), std.fmt.allocPrint(h.A(), "{s}={s}", .{ name, t }) catch return) catch return;
    if (0 == kept.items.len) {
        h.del_prop(headers, h.vstr("cookie"));
        return;
    }
    h.setp(headers, "cookie", h.vstr(std.mem.join(h.A(), "; ", kept.items) catch return));
}

fn reheader(st: *State, fetchdef: Value, token: []const u8) void {
    const headers = h.getp(fetchdef, "headers");
    // As prepare_auth: with auth off the headers go as they are.
    if (headers != .object or !auth_on(st)) return;

    const name = headername(st);

    // The credential replaces a header of either name, whatever its case, as
    // prepare_auth's does.
    var left = headers.object.count();
    while (left > 0) : (left -= 1) {
        var spelled: ?[]const u8 = null;
        var it = headers.object.iterator();
        while (it.next()) |e| {
            const key = e.key_ptr.*;
            if (!std.mem.eql(u8, key, name) and credheader(st, key)) {
                spelled = h.A().dupe(u8, key) catch return;
                break;
            }
        }
        h.del_prop(headers, h.vstr(spelled orelse break));
    }

    const value = if (st.basic) pair(st, token) else token;

    const prefix = str_of(client_option(st, "auth.prefix"));

    // Empty prefix (a raw apiKey credential) must not add a leading space.
    if (0 == prefix.len) {
        h.setp(headers, name, h.vstr(value));
    } else {
        h.setp(headers, name, h.vstr(std.fmt.allocPrint(h.A(), "{s} {s}", .{ prefix, value }) catch value));
    }
}

// ---- the exchange --------------------------------------------------------

fn is_live(st: *State) bool {
    const ctx = st.rootctx orelse return true;
    const client = ctx.client orelse return true;
    return std.mem.eql(u8, client.mode, "live");
}

// Buy an access token with the refresh token. The slot is a plain field
// (single-threaded SDK): the next expiry buys a fresh token rather than
// replaying this result.
fn buy(st: *State, ctx: *Context) E![]const u8 {
    const x = st.exchange orelse return ctx.fail(ERRCODE, "secrets: no exchange configured");

    // TEST MODE BUYS NOTHING. The test feature replaces the transport so
    // no request leaves the process; an exchange here would be the one
    // HTTP call it could not stop, and it would need a live token endpoint
    // for a suite whose whole point is not needing one. A deterministic,
    // obviously-fake token instead - the same answer make_options gives a
    // required server variable, for the same reason.
    if (!is_live(st)) {
        const token = std.fmt.allocPrint(h.A(), "test-{s}", .{x.response}) catch "test-token";
        st.cred = token;
        return token;
    }

    if (x.client) {
        const held = [_][3][]const u8{
            .{ st.clientid, CLIENT_ID, "exchange.clientid" },
            .{ st.clientsecret, CLIENT_SECRET, "exchange.clientsecret" },
        };
        for (held) |one| {
            if (0 == one[0].len) {
                return ctx.fail(ERRCODE, std.fmt.allocPrint(
                    h.A(),
                    "secrets: no client credentials: the provider chain has no '{s}', and {s} is unset",
                    .{ one[1], option.feature_path("secrets", one[2]) },
                ) catch "secrets: no client credentials");
            }
        }
    } else if (0 == st.refresh.len) {
        return ctx.fail(ERRCODE, std.fmt.allocPrint(
            h.A(),
            "secrets: no refresh token: the provider chain has no '{s}', and {s} is unset",
            .{ st.secretname, option.feature_path("secrets", "exchange.refresh") },
        ) catch "secrets: no refresh token");
    }

    // Without exchange.url the token endpoint is RELATIVE to the base, which
    // already carries whatever account or tenant segment the server URL declares.
    const base = std.mem.trimEnd(u8, str_of(client_option(st, "base")), "/");
    const path = std.mem.trimStart(u8, x.path, "/");
    const url = if (0 < x.url.len) x.url else std.fmt.allocPrint(h.A(), "{s}/{s}", .{ base, path }) catch x.path;

    // The body is SERIALISED, never concatenated: a refresh token (or a
    // configured request-field name) carrying a quote, backslash or newline
    // must arrive as that literal value, not as malformed JSON.
    const body = if (x.client) grantbody(x) else h.jsonify_compact(h.jo(&.{.{ x.request, h.vstr(st.refresh) }}));

    const headers: []const std.http.Header = if (x.client) h.A().dupe(std.http.Header, &.{
        .{ .name = "content-type", .value = "application/x-www-form-urlencoded" },
        .{ .name = "authorization", .value = std.fmt.allocPrint(h.A(), "Basic {s}", .{clientpair(st, ctx)}) catch "" },
    }) catch return ctx.fail(ERRCODE, "secrets: out of memory") else &.{
        .{ .name = "content-type", .value = "application/json" },
    };

    const sysfetch = client_option(st, "system.fetch");

    var res = try send(ctx, sysfetch, url, x.method, headers, body);

    // By option alone, and only while the exchange stays on its own origin.
    var at = url;
    var hops: usize = 0;
    while (x.sameorigin and hops < REDIRECT_MAX) : (hops += 1) {
        at = moved(url, at, res) orelse break;
        res = try send(ctx, sysfetch, at, x.method, headers, body);
    }

    const status = h.to_int(h.getp(res, "status"));
    if (200 > status or 300 <= status) {
        return ctx.fail(ERRCODE, std.fmt.allocPrint(
            h.A(),
            "secrets: token exchange failed: {d} from {s}",
            .{ status, url },
        ) catch "secrets: token exchange failed");
    }

    const jf = h.getp(res, "json");
    const payload: Value = if (jf == .function) h.call_json(jf) else h.getp(res, "body");

    const token = h.get_str(payload, x.response) orelse "";
    if (0 == token.len) {
        return ctx.fail(ERRCODE, std.fmt.allocPrint(
            h.A(),
            "secrets: token exchange returned no '{s}' field from {s}",
            .{ x.response, url },
        ) catch "secrets: token exchange returned no token");
    }

    ctx.util().clean_add(ctx, token);

    st.renewat = expiry(h.getp(payload, "expires_in"));

    st.cred = token;
    return token;
}

// RFC 6749 §2.3.1: each half form-encoded before the pair is joined.
fn clientpair(st: *State, ctx: *Context) []const u8 {
    const text = std.fmt.allocPrint(h.A(), "{s}:{s}", .{ form_part(st.clientid), form_part(st.clientsecret) }) catch return "";
    const enc = std.base64.standard.Encoder;
    const buf = h.A().alloc(u8, enc.calcSize(text.len)) catch return "";
    const out = enc.encode(buf, text);
    ctx.util().clean_add(ctx, out);
    return out;
}

fn grantbody(x: Exchange) []const u8 {
    if (0 == x.scope.len) return "grant_type=" ++ GRANT_CLIENT;
    return std.fmt.allocPrint(h.A(), "grant_type=" ++ GRANT_CLIENT ++ "&scope={s}", .{form_part(x.scope)}) catch
        "grant_type=" ++ GRANT_CLIENT;
}

// The form codec ships only with a model whose points send a form body, and
// the grant is chosen at run time, so its serialisation is repeated here.
fn form_part(value: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (value) |b| {
        switch (b) {
            '0'...'9', 'A'...'Z', 'a'...'z', '*', '-', '.', '_' => out.append(h.A(), b) catch {},
            ' ' => out.append(h.A(), '+') catch {},
            else => out.print(h.A(), "%{X:0>2}", .{b}) catch {},
        }
    }
    return out.items;
}

// Renewed a minute early, as sekreto renews its own tokens, and never within
// a second of the purchase. A response without expires_in sets no expiry.
fn expiry(expires: Value) ?i64 {
    const seconds: f64 = switch (expires) {
        .integer => |n| @floatFromInt(n),
        .float => |f| f,
        .string => |s| std.fmt.parseFloat(f64, std.mem.trim(u8, s, " ")) catch return null,
        else => return null,
    };
    if (!(0 < seconds)) return null;
    // A float beyond i64 would trap the conversion.
    const ms = @min(@max(seconds - 60, 1), 1e12) * 1000;
    return h.now_ms() + @as(i64, @intFromFloat(ms));
}

const REDIRECT_MAX = 5;

// One request of the exchange.
fn send(ctx: *Context, sysfetch: Value, url: []const u8, method: []const u8, headers: []const std.http.Header, body: []const u8) E!Value {
    if (sysfetch == .function) {
        // The caller's transport, when there is one - the same seam the SDK
        // itself uses for every request. Never followed: a redirect would
        // carry the refresh token on.
        const given = h.omap();
        for (headers) |header| h.setp(given, header.name, h.vstr(header.value));
        const res = h.call_vfn(sysfetch, h.ja(&.{
            h.vstr(url),
            h.jo(&.{
                .{ "method", h.vstr(method) },
                .{ "headers", given },
                .{ "body", h.vstr(body) },
                .{ "redirect", h.vstr("manual") },
            }),
        }));
        if (h.get_str(res, "__err__")) |message| return ctx.fail(ERRCODE, message);
        return res;
    }
    // No custom transport supplied - the ordinary case (make_options leaves
    // system.fetch unset, and the SDK's default transport has no HTTP
    // client). See raw_exchange_fetch. Not the SDK fetcher, as every other
    // target does, for that reason: only its GET-only guard comes first.
    if (utility.getonly_refusal(url, h.jo(&.{.{ "method", h.vstr(method) }}))) |msg| {
        return ctx.fail("fetch_getonly_block", msg);
    }
    return raw_exchange_fetch(ctx, url, method, headers, body);
}

// Where a 307 or 308 points, when that is on the exchange's own origin. Any
// other redirect would drop the body or leave the origin.
fn moved(url: []const u8, at: []const u8, res: Value) ?[]const u8 {
    const status = h.to_int(h.getp(res, "status"));
    if (307 != status and 308 != status) return null;
    const location = h.get_str(h.getp(res, "headers"), "location") orelse return null;
    if (0 == location.len) return null;
    const own = std.Uri.parse(url) catch return null;
    const from = std.Uri.parse(at) catch return null;
    const buf = h.A().alloc(u8, 2 * location.len + at.len) catch return null;
    @memcpy(buf[0..location.len], location);
    var aux = buf;
    const next = from.resolveInPlace(location.len, &aux) catch return null;
    if (!std.ascii.eqlIgnoreCase(own.scheme, next.scheme) or port_of(own) != port_of(next)) return null;
    const ownhost = (own.host orelse return null).toRawMaybeAlloc(h.A()) catch return null;
    const nexthost = (next.host orelse return null).toRawMaybeAlloc(h.A()) catch return null;
    if (!std.ascii.eqlIgnoreCase(ownhost, nexthost)) return null;
    return std.fmt.allocPrint(h.A(), "{f}", .{next}) catch null;
}

fn port_of(uri: std.Uri) ?u16 {
    if (uri.port) |port| return port;
    if (std.ascii.eqlIgnoreCase(uri.scheme, "https")) return 443;
    if (std.ascii.eqlIgnoreCase(uri.scheme, "http")) return 80;
    return null;
}

// The token-exchange transport of last resort: the vendored sekreto
// plugins' own HTTP round-trip (std.http.Client + std TLS, always exported
// by the generated feature/secrets/plugins.zig), answering in the shape the
// system.fetch seam promises ("status" + "json"). It exists so an exchange
// works with ordinary SDK options - requiring a custom transport for the
// COMMON case would reject every live token purchase before a request was
// made. It does NOT go through sekreto's checkaddr: a plaintext loopback
// token endpoint is the caller's business, exactly as it is for go's
// net/http path.
fn raw_exchange_fetch(ctx: *Context, url: []const u8, method_name: []const u8, headers: []const std.http.Header, body: []const u8) E!Value {
    const method = std.meta.stringToEnum(std.http.Method, method_name) orelse .POST;

    const result = sekplugins.httpjson.fetchjson(h.A(), h.IO(), method, url, headers, body, null) catch
        return ctx.fail(ERRCODE, "secrets: out of memory");

    return switch (result) {
        // sekreto's own message ("sekreto: cannot reach <url>: <reason>").
        .err => |message| ctx.fail(ERRCODE, message),
        .ok => |response| h.jo(&.{
            .{ "status", h.vnum(@intCast(response.status)) },
            .{ "statusText", h.vstr("") },
            // sekreto's client answers no headers, so no Location reaches the redirect option.
            .{ "headers", h.omap() },
            .{ "json", h.json_thunk(from_std_json(response.body)) },
        }),
    };
}

// std.json.Value (what fetchjson parses) -> the SDK Value.
fn from_std_json(v: ?std.json.Value) Value {
    const value = v orelse return h.vnull();
    return switch (value) {
        .null => h.vnull(),
        .bool => |b| h.vbool(b),
        .integer => |n| h.vnum(n),
        .float => |f| h.vfloat(f),
        .number_string => |s| h.vstr(h.A().dupe(u8, s) catch s),
        .string => |s| h.vstr(h.A().dupe(u8, s) catch s),
        .array => |items| blk: {
            const out = h.olist();
            for (items.items) |item| out.array.append(from_std_json(item)) catch {};
            break :blk out;
        },
        .object => |m| blk: {
            const out = h.omap();
            var it = m.iterator();
            while (it.next()) |kv| {
                h.setp(out, h.A().dupe(u8, kv.key_ptr.*) catch kv.key_ptr.*, from_std_json(kv.value_ptr.*));
            }
            break :blk out;
        },
    };
}
