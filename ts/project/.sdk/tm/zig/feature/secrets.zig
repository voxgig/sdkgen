// Secret access via a vendored @voxgig/sekreto provider chain, and the
// access-token exchange some APIs require on top of it. The zig port of
// tm/ts/src/feature/secrets/SecretsFeature.ts, following the GO port's
// structure (feature/secrets_feature.go) - same contract, zig idiom.
//
// The credential option the scheme binds keeps its old meaning: an explicit
// credential given in code. This feature makes it ONE SOURCE among several
// rather than the only one: when active, the credential is resolved through a
// sekreto chain in which the explicit option (when set) is the FIRST
// provider - a store named `options` - so an explicit value always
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
// the chain resolves is then a REFRESH token, which refreshes a short-lived
// ACCESS token from a token endpoint (`exchange.path`, relative to
// options.base); the access token is what every request carries, and when
// a response status in `exchange.statuses` (401) says it is spent the
// wrapper refreshes it and retries the same request once. Test mode refreshes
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
// mutex/channel machinery for shared in-flight resolutions and refreshes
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
const transfer = @import("../core/transfer.zig");
const option = @import("../utility/option.zig");
const origin = @import("../utility/origin.zig");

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
const HEADER_AUTH = "authorization";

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

/// A record the chain is asked for: the option's id, the name asked, whether
/// a scheme sends it, and what the chain resolved (null on a miss).
const Named = struct {
    id: []const u8,
    name: []const u8,
    sends: bool,
    value: ?[]const u8 = null,
};

/// Everything the transport wrapper needs, heap-allocated once per feature
/// so the wrapper's closure context and the feature share it.
pub const State = struct {
    /// The root context this feature was initialised against: its `client`
    /// carries the mode (test mode refreshes nothing) and its option table holds
    /// the resolved options, READ-ONLY here - see the header note.
    rootctx: ?*Context = null,

    /// What prepare_auth places: the config declares auth only where it
    /// places a credential, and the client's set gives each scheme's kind and
    /// placement, with auth on or off. A refreshed token goes to the scheme that
    /// refreshes its token, else to the set's first that sends a credential.
    declared: bool = false,
    set: Value = .{ .null = {} },
    target: Value = .{ .null = {} },
    lone: bool = true,
    credname: []const u8 = "Authorization",

    /// The option the target's credential slot binds.
    tokenid: ?[]const u8 = null,

    /// Each record the chain is asked for, by its option's id, and what it
    /// resolved.
    names: std.ArrayList(Named) = .empty,

    secretname: []const u8 = "",
    refreshname: []const u8 = "",
    clientnames: [2][]const u8 = .{ CLIENT_ID, CLIENT_SECRET },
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
    /// The refresh token the chain gave last, and the one the next refresh
    /// sends.
    stored: []const u8 = "",
    refresh: []const u8 = "",
    /// The client's own id and secret, under the client-credentials grant.
    clientid: []const u8 = "",
    clientsecret: []const u8 = "",
    /// When the token refreshed is to be renewed, in milliseconds.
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

    /// What the chain resolved for a record, or the token held for the
    /// target's credential; empty when none.
    pub fn held(self: *SecretsFeature, id: []const u8) []const u8 {
        return held_of(self.state, id) orelse "";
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
        st.set = option.declared_set(ctx);
        const schemes = utility.set_schemes(st.set);
        var target: ?usize = null;
        for (schemes, 0..) |each, i| {
            if (null == target and std.mem.eql(u8, h.get_str(each, "feature") orelse "", self.name)) target = i;
        }
        for (schemes, 0..) |each, i| {
            if (null == target and !std.mem.eql(u8, h.get_str(each, "kind") orelse "", "hmac")) target = i;
        }
        st.target = if (target) |i| schemes[i] else h.vnull();
        st.lone = 1 == schemes.len;
        const credname = h.get_str(h.getp(st.target, "auth"), "name") orelse "";
        if (0 != credname.len) st.credname = credname;
        st.tokenid = option.slot_id(st.target, null);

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

        // The chain is asked for each credential by its option's id, or for
        // the one of a set of one scheme by the name the caller gives. An API
        // with none names none.
        const named = sup.fopt_str(options, "name", "");
        st.secretname = if (st.tokenid) |id| name_of(st, named, st.target, id) else named;
        // A refresh token is asked for by its record's id, else the credential's name.
        const refreshid: ?[]const u8 = if (std.mem.eql(u8, h.get_str(st.target, "feature") orelse "", self.name))
            h.get_str(h.getp(st.target, "slot"), "refresh")
        else
            null;
        st.refreshname = if (refreshid) |id| (if (st.lone and 0 < named.len) named else id) else st.secretname;
        st.cache = sup.fopt_bool(options, "cache", true);

        // A set with no scheme to place a refreshed token refreshes none.
        const xopts = sup.fopt_map(options, "exchange");
        if (target != null and sup.fopt_bool(xopts, "active", false)) {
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

        // What the caller set, when set, is the first store in the chain.
        // A scheme that refreshes its token is asked for that token alone, and
        // with the exchange on, the chain holds what refreshes it instead: the
        // client's own id and secret, or a refresh token. The token option
        // then means an access token the caller already holds, spent first
        // (see hold).
        var specs: std.ArrayList(sekreto.ProviderSpec) = .empty;
        var seated: std.ArrayList(sekreto.KeyValue) = .empty;
        const seats = Seats{ .st = st, .ctx = ctx, .seated = &seated };

        for (schemes, 0..) |each, i| {
            if (st.exchange != null and target == i) continue;
            const own = option.slot_id(each, null);
            if (std.mem.eql(u8, h.get_str(each, "feature") orelse "", self.name)) {
                if (own) |id| seat_record(st, seats, named, each, id, true);
                continue;
            }
            const slots = h.getp(each, "slot");
            if (slots != .object) continue;
            var it = slots.object.iterator();
            while (it.next()) |kv| {
                if (kv.value_ptr.* != .string) continue;
                const id = kv.value_ptr.*.string;
                seat_record(st, seats, named, each, id, if (own) |o| std.mem.eql(u8, o, id) else false);
            }
        }

        // The exchange reads the records of the scheme it refreshes for, where the
        // set has one, else the feature's own options.
        const slot = refresher_slot(st);
        if (st.exchange) |*x| {
            if (x.client) {
                const id = h.get_str(slot, "id");
                const secret = h.get_str(slot, "secret");
                st.clientnames = .{ id orelse CLIENT_ID, secret orelse CLIENT_SECRET };
                seats.give(st.clientnames[0], if (id) |one| str_of(client_option(st, one)) else sup.fopt_str(xopts, "clientid", ""));
                seats.give(st.clientnames[1], if (secret) |one| str_of(client_option(st, one)) else sup.fopt_str(xopts, "clientsecret", ""));
                if (h.get_str(slot, "scope")) |scope| x.scope = str_of(client_option(st, scope));
            } else {
                const refresh = h.get_str(slot, "refresh");
                seats.give(st.refreshname, if (refresh) |one| str_of(client_option(st, one)) else sup.fopt_str(xopts, "refresh", ""));
            }
        }

        if (0 != seated.items.len) {
            specs.append(alloc, .{ .kind = GIVEN_KIND, .name = "options", .values = seated.items }) catch {};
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
        defs.append(alloc, GIVEN_DEFINITION) catch {};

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

// ---- the set's records ---------------------------------------------------

// The name the chain is asked for a record by: the caller's, for the
// credential of a set of one scheme, else the record's id.
fn name_of(st: *State, named: []const u8, scheme: Value, id: []const u8) []const u8 {
    const own = option.slot_id(scheme, null) orelse return id;
    return if (st.lone and 0 < named.len and std.mem.eql(u8, own, id)) named else id;
}

// The slots of the scheme the exchange refreshes for, where the set has one.
fn refresher_slot(st: *State) Value {
    if (!std.mem.eql(u8, h.get_str(st.target, "feature") orelse "", "secrets")) return h.vnull();
    return h.getp(st.target, "slot");
}

fn held_of(st: *State, id: []const u8) ?[]const u8 {
    if (st.tokenid) |token| {
        if (std.mem.eql(u8, token, id)) return if (0 < st.cred.len) st.cred else null;
    }
    for (st.names.items) |n| {
        if (std.mem.eql(u8, n.id, id)) return n.value;
    }
    return null;
}

// The values the caller set, seated in the chain's first store under the
// name each is asked for. A value is a secret the SDK handles whatever its
// name, and an empty name seats nothing.
const Seats = struct {
    st: *State,
    ctx: *Context,
    seated: *std.ArrayList(sekreto.KeyValue),

    fn give(self: Seats, name: []const u8, value: []const u8) void {
        if (0 == value.len) return;
        self.ctx.util().clean_add(self.ctx, value);
        if (0 == name.len) return;
        const checked = sekreto.checkname(h.A(), name) catch
            sekreto.Answer(sekreto.Name){ .err = "secrets: out of memory" };
        switch (checked) {
            .ok => {
                for (self.seated.items) |*kv| {
                    if (std.mem.eql(u8, kv.key, name)) {
                        kv.value = value;
                        return;
                    }
                }
                self.seated.append(h.A(), .{ .key = name, .value = value }) catch {};
            },
            .err => |message| {
                if (self.st.initerr == null) self.st.initerr = message;
            },
        }
    }
};

fn seat_record(st: *State, seats: Seats, named: []const u8, scheme: Value, id: []const u8, sends: bool) void {
    for (st.names.items) |n| {
        if (std.mem.eql(u8, n.id, id)) return;
    }
    const name = name_of(st, named, scheme, id);
    st.names.append(h.A(), .{ .id = id, .name = name, .sends = sends }) catch {};
    seats.give(name, str_of(client_option(st, id)));
}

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

// ---- the values given in code --------------------------------------------

/// The kind of the store holding what the caller set, under each record's
/// own name: a `memory` store keys it as an environment variable, where
/// records can meet.
const GIVEN_KIND = "sdkgiven";

const GivenProvider = struct {
    values: []const sekreto.KeyValue,

    pub fn lookup(self: *GivenProvider, _: Allocator, name: []const u8) Allocator.Error!sekreto.Found {
        for (self.values) |kv| {
            if (std.mem.eql(u8, kv.key, name)) return .{ .ok = kv.value };
        }
        return .{ .ok = null };
    }

    pub fn describe(_: *GivenProvider, alloc: Allocator) Allocator.Error![]const u8 {
        return alloc.dupe(u8, "options");
    }

    pub fn deinit(_: *GivenProvider, _: Allocator) void {}
};

fn makegiven(alloc: Allocator, config: sekreto.Config, spec: sekreto.ProviderSpec) Allocator.Error!sekreto.Answer(sekreto.Provider) {
    _ = config;
    return .{ .ok = try sekreto.provide(alloc, GivenProvider, .{ .values = spec.values }) };
}

const GIVEN_DEFINITION = sekreto.providerplugin(GIVEN_KIND, makegiven);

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
    if (null != origin.bare_of(ctx, url, fetchdef)) return inner.invoke(ctx, url, fetchdef);

    // Fail-closed, at the ONE seam every wire path crosses. Entity ops,
    // direct(), graphql() and the exchange retries all come through here,
    // so resolving HERE is what gives the raw paths - which run no feature
    // hooks at all - the same credential the entity pipeline gets. A
    // provider ERROR refuses the request with the provider's own message;
    // never an unauthenticated send.
    if (st.initerr) |message| return ctx.fail(ERRCODE, message);

    const own = utility.own_names(ctx);
    const owned = owns(st, st.target, own);
    // A call that passes the client's one credential itself needs nothing
    // resolved or refreshed for it.
    if (st.lone and owned) {
        utility.register_query(st.rootctx orelse ctx, url, h.vnull());
        return inner.invoke(ctx, url, fetchdef);
    }

    try resolve(st, ctx);
    renew(st, ctx);

    const sent = place(st, own, url, fetchdef);
    utility.register_query(st.rootctx orelse ctx, sent, h.vnull());

    // A refusal of the call's own credential is not one of an expired token.
    if (st.exchange == null or owned) return inner.invoke(ctx, sent, fetchdef);

    return with_refresh(st, ctx, sent, fetchdef, inner);
}

// Place each resolved credential of the set on THIS request, over what the
// caller set under a scheme's name and beside what the call passes. What
// prepare_auth placed came from the options; the chain-resolved values
// live in feature state instead, so the wrapper places them here - same
// construction, same suppression rules - and the shared options map
// stays untouched. A MISS leaves whatever prepare_auth built.
fn place(st: *State, own: []const []const u8, url: []const u8, fetchdef: Value) []const u8 {
    const ctx = st.rootctx orelse return url;
    const signing = h.veq(option.feature_option(ctx, "hmac", "active"), h.vbool(true));
    const Token = struct { scheme: Value, value: []const u8 };
    var tokens: std.ArrayList(Token) = .empty;
    var lacking: std.ArrayList(Value) = .empty;
    for (utility.set_schemes(st.set)) |scheme| {
        const signs = std.mem.eql(u8, h.get_str(scheme, "kind") orelse "", "hmac");
        if ((signs and signing) or owns(st, scheme, own)) continue;
        const id = if (signs) null else option.slot_id(scheme, null);
        const value: []const u8 = if (id) |one| held_of(st, one) orelse "" else "";
        if (0 < value.len) {
            tokens.append(h.A(), .{ .scheme = scheme, .value = value }) catch {};
        } else {
            lacking.append(h.A(), scheme) catch {};
        }
    }

    if (0 == tokens.items.len or !auth_on(st)) return url;
    var sent = url;
    for (utility.drop_caller(ctx, h.getp(fetchdef, "headers"), own, lacking.items)) |name| {
        sent = requery(sent, name, null);
    }
    for (tokens.items) |token| sent = reauth(st, token.scheme, sent, fetchdef, token.value);
    return sent;
}

// Whether a call passes a scheme's credential itself.
fn owns(st: *State, scheme: Value, own: []const []const u8) bool {
    const ctx = st.rootctx orelse return false;
    return scheme == .object and utility.carries(ctx, scheme, st.lone, own);
}

// sekreto's Refuse: the guard's message for a provider's request, kept on
// the state for the gate as well.
fn refuse(p: ?*anyopaque, alloc: Allocator, method: []const u8, url: []const u8) Allocator.Error!?[]const u8 {
    const st: *State = @ptrCast(@alignCast(p orelse return null));
    const msg = utility.getonly_refusal(url, h.jo(&.{.{ "method", h.vstr(method) }})) orelse return null;
    st.guarded = msg;
    return try alloc.dupe(u8, msg);
}

// One resolution, shared by every request. A settled HIT is kept only when
// caching is on; a miss and a FAILURE are never kept, so a transient vault
// outage never poisons the client permanently - the next operation asks
// again.
fn resolve(st: *State, ctx: *Context) E!void {
    if (st.initerr) |message| return ctx.fail(ERRCODE, message);
    if (st.resolved) return;

    const hit = resolve_once(st, ctx) catch |e| {
        st.resolved = false;
        return e;
    };

    if (st.cache and hit) st.resolved = true;
}

// Resolve once, reporting whether a credential came out of it: a credential
// each scheme sends decides the hit.
fn resolve_once(st: *State, ctx: *Context) E!bool {
    const s = st.sek orelse return false;
    if (!auth_on(st)) return false;

    var hit = true;
    for (st.names.items) |*n| {
        n.value = try lookup(st, ctx, s, n.name);
        if (n.sends and n.value == null) hit = false;
    }

    if (st.exchange) |x| {
        if (x.client) {
            st.clientid = (try lookup(st, ctx, s, st.clientnames[0])) orelse "";
            st.clientsecret = (try lookup(st, ctx, s, st.clientnames[1])) orelse "";
            try hold(st, ctx);
            return hit;
        }
    }

    if (st.exchange == null) {
        // An UNCACHED miss after an earlier hit is a revocation: the chain
        // now says no provider has the secret, so the resolved value must
        // not keep going out on the wire. (An explicit credential OPTION is
        // never lost here - it seats FIRST in the chain, so the chain HITS
        // while one is set and the miss branch is unreachable.)
        st.cred = "";
        if (st.tokenid) |token| {
            for (st.names.items) |n| {
                if (std.mem.eql(u8, n.id, token)) st.cred = n.value orelse "";
            }
        }
        return hit;
    }

    // Exchanging: the chain resolves the REFRESH token. A miss is not fatal:
    // an explicit credential may hold a usable access token. A chain that
    // answers as before leaves the token an exchange gave in place of it.
    var found = try lookup(st, ctx, s, st.refreshname);
    if (found == null and 0 < st.secretname.len and !std.mem.eql(u8, st.secretname, st.refreshname)) {
        found = try lookup(st, ctx, s, st.secretname);
    }
    const stored = found orelse "";
    if (!std.mem.eql(u8, stored, st.stored)) {
        st.stored = stored;
        st.refresh = stored;
    }

    try hold(st, ctx);
    return hit;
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
        if (st.tokenid) |token| st.cred = str_of(client_option(st, token));
    }
    if (0 != st.cred.len) {
        // A starting access token was supplied. Spend it: if it is stale
        // the API answers with an expiry status and the wrapper refreshes
        // it, which is the same path expiry takes anyway.
        return;
    }

    _ = try refreshNow(st, ctx);
}

// Replaces a token past the life its refresh stated. A failed refresh
// leaves the token held for the API to judge, as a failed refresh on a
// refusal does.
fn renew(st: *State, ctx: *Context) void {
    const at = st.renewat orelse return;
    if (h.now_ms() < at) return;
    if (refreshNow(st, ctx)) |_| {} else |_| {
        _ = ctx.take_err();
    }
}

// Refresh the token and try the request again when the API says the current one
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
    var def = fetchdef;

    while (true) {
        // The credential THIS attempt goes out with, captured before it
        // leaves: it is what tells a stale refusal apart from a fresh one.
        const used = st.cred;

        const res = try inner.invoke(ctx, sent, def);

        if (attempt >= max or !spent(st, res)) return res;

        // A token another request already refreshed is used before refreshing: a
        // second exchange for a token that is already fresh is wasted, and
        // on a provider that invalidates the previous credential on
        // issuance it breaks the first request's own retry.
        const current = st.cred;
        const token: []const u8 = if (0 != current.len and !std.mem.eql(u8, current, used))
            current
        else
            refreshNow(st, ctx) catch {
                // The refresh failed: answer with the API's own refusal
                // rather than this one. The caller asked for data, and the
                // refusal is the more useful of the two - the exchange error
                // is a symptom. The parked error must not outlive this
                // decision, or a SUCCESSFUL return would carry a pending
                // failure into the next pipeline stage.
                _ = ctx.take_err();
                return res;
            };

        transfer.cancelBody(res);
        def = transfer.resend(def) orelse return ctx.fail_err(transfer.bodySpent(res, null, "repeated with the new token"));
        sent = reauth(st, st.target, sent, def, token);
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

// Under Basic the token is the user half: prepare_auth's pair, with the
// password as the chain resolved it, else as the caller set it.
fn pair(st: *State, scheme: Value, token: []const u8) []const u8 {
    const passid = option.slot_id(scheme, "pass");
    const resolved = if (passid) |id| held_of(st, id) orelse "" else "";
    const secret = if (0 < resolved.len) resolved else if (passid) |id| str_of(client_option(st, id)) else "";
    const text = std.fmt.allocPrint(h.A(), "{s}:{s}", .{ token, secret }) catch return token;
    const enc = std.base64.standard.Encoder;
    const buf = h.A().alloc(u8, enc.calcSize(text.len)) catch return token;
    const out = enc.encode(buf, text);
    if (st.rootctx) |ctx| ctx.util().clean_add(ctx, out);
    return out;
}

// Place a scheme's credential where prepare_auth places it: a header, the
// query of the URL sent, or the cookie. The caller's auth.name and
// auth.prefix apply to a set of one scheme alone. Answers the URL to send.
fn reauth(st: *State, scheme: Value, url: []const u8, fetchdef: Value, token: []const u8) []const u8 {
    const auth = h.getp(scheme, "auth");
    const in = h.get_str(auth, "in") orelse "";
    const where: []const u8 = if (std.mem.eql(u8, in, "query") or std.mem.eql(u8, in, "cookie")) in else "header";
    const declared: []const u8 = switch (h.getp(auth, "name")) {
        .string => |n| if (0 < n.len) n else st.credname,
        else => st.credname,
    };
    const asked: []const u8 = if (st.lone) str_of(client_option(st, "auth.name")) else "";
    const name = if (0 < asked.len) asked else declared;

    if (std.mem.eql(u8, where, "query")) return requery(url, name, token);

    const headers = h.getp(fetchdef, "headers");
    if (headers != .object) return url;
    if (std.mem.eql(u8, where, "cookie")) {
        var cookies: std.ArrayList([]const u8) = .empty;
        cookies.appendSlice(h.A(), utility.sent_cookies(headers, &.{name})) catch return url;
        cookies.append(h.A(), std.fmt.allocPrint(h.A(), "{s}={s}", .{ name, token }) catch return url) catch return url;
        utility.set_cookies(headers, cookies.items);
        return url;
    }
    reheader(st, scheme, headers, name, token);
    return url;
}

// The URL with the credential's pair in its query, as make_url writes one:
// the token in place of the first pair of that name, any repeat dropped, and
// appended when absent. No token leaves no pair of that name, and no `?`
// before nothing.
fn requery(url: []const u8, name: []const u8, token: ?[]const u8) []const u8 {
    const key = h.esc_url(name);
    const parts = utility.part_url(url);
    var fresh: ?[]const u8 = null;
    if (token) |t| fresh = std.fmt.allocPrint(h.A(), "{s}={s}", .{ key, h.esc_url(t) }) catch return url;
    var kept: std.ArrayList([]const u8) = .empty;
    if (1 < parts.query.len) {
        var pairs = std.mem.splitScalar(u8, parts.query[1..], '&');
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
    const query = std.mem.join(h.A(), "&", kept.items) catch return url;
    const sep: []const u8 = if (0 == kept.items.len) "" else "?";
    return std.fmt.allocPrint(h.A(), "{s}{s}{s}{s}", .{ parts.route, sep, query, parts.fragment }) catch url;
}

fn reheader(st: *State, scheme: Value, headers: Value, given: []const u8, token: []const u8) void {
    // The header prepare_auth writes, lower-cased.
    const name = std.ascii.allocLowerString(h.A(), given) catch HEADER_AUTH;
    utility.drop_headers(headers, &.{name});

    const value = if (std.mem.eql(u8, h.get_str(scheme, "kind") orelse "", "basic")) pair(st, scheme, token) else token;

    const prefix: []const u8 = if (st.lone)
        str_of(client_option(st, "auth.prefix"))
    else
        h.get_str(h.getp(scheme, "auth"), "prefix") orelse "";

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

// Refresh an access token with the refresh token. The slot is a plain field
// (single-threaded SDK): the next expiry refreshes the token rather than
// replaying this result.
fn refreshNow(st: *State, ctx: *Context) E![]const u8 {
    const x = st.exchange orelse return ctx.fail(ERRCODE, "secrets: no exchange configured");

    // TEST MODE REFRESHES NOTHING. The test feature replaces the transport so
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

    const refresh = st.refresh;

    // Each named by the option the caller sets it with.
    const slot = refresher_slot(st);
    if (x.client) {
        const held = [_][3][]const u8{
            .{ st.clientid, st.clientnames[0], record_path(h.get_str(slot, "id"), "exchange.clientid") },
            .{ st.clientsecret, st.clientnames[1], record_path(h.get_str(slot, "secret"), "exchange.clientsecret") },
        };
        for (held) |one| {
            if (0 == one[0].len) {
                return ctx.fail(ERRCODE, std.fmt.allocPrint(
                    h.A(),
                    "secrets: no client credentials: the provider chain has no '{s}', and {s} is unset",
                    .{ one[1], one[2] },
                ) catch "secrets: no client credentials");
            }
        }
    } else if (0 == refresh.len) {
        const also = 0 < st.secretname.len and !std.mem.eql(u8, st.secretname, st.refreshname);
        return ctx.fail(ERRCODE, std.fmt.allocPrint(
            h.A(),
            "secrets: no refresh token: the provider chain has no '{s}{s}{s}', and {s} is unset",
            .{
                st.refreshname,
                if (also) "' or '" else "",
                if (also) st.secretname else "",
                record_path(h.get_str(slot, "refresh"), "exchange.refresh"),
            },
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
    const body = if (x.client) grantbody(x) else h.jsonify_compact(h.jo(&.{.{ x.request, h.vstr(refresh) }}));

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
        transfer.cancelBody(res);
        res = try send(ctx, sysfetch, at, x.method, headers, body);
    }

    const status = h.to_int(h.getp(res, "status"));
    if (200 > status or 300 <= status) {
        transfer.cancelBody(res);
        return ctx.fail(ERRCODE, std.fmt.allocPrint(
            h.A(),
            "secrets: token exchange failed: {d} from {s}",
            .{ status, url },
        ) catch "secrets: token exchange failed");
    }

    const jf = h.getp(res, "json");
    const read = jf == .function;
    const payload: Value = if (read) h.call_json(jf) else h.getp(res, "body");

    const token = h.get_str(payload, x.response) orelse "";

    if (!read) transfer.cancelBody(res);

    if (0 == token.len) {
        return ctx.fail(ERRCODE, std.fmt.allocPrint(
            h.A(),
            "secrets: token exchange returned no '{s}' field from {s}",
            .{ x.response, url },
        ) catch "secrets: token exchange returned no token");
    }

    ctx.util().clean_add(ctx, token);

    // The endpoint may refuse the token sent from now on, or revoke both.
    const next = if (x.client) null else reissued(x, payload);
    if (next) |one| {
        ctx.util().clean_add(ctx, one);
        if (std.mem.eql(u8, refresh, st.refresh)) st.refresh = one;
    }

    st.renewat = expiry(h.getp(payload, "expires_in"));

    st.cred = token;
    return token;
}

// Where the caller sets a record: its option's path, else the feature's own.
fn record_path(id: ?[]const u8, key: []const u8) []const u8 {
    if (id) |one| {
        if (option.entry(one)) |e| return e.path;
    }
    return option.feature_path("secrets", key);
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
// a second of the refresh. A response without expires_in sets no expiry.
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
                // Its own bound, in milliseconds: the timeout feature's wrapper is above it.
                .{ "timeout", h.vnum(30000) },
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

// The refresh token an answer gives in place of the one sent, by the name that
// one had, else `refresh_token`. An exchange can also send a key or a password,
// which it is asked with again whatever the answer holds. A copy, since the
// answer is the transport's.
fn reissued(x: Exchange, payload: Value) ?[]const u8 {
    if (std.ascii.indexOfIgnoreCase(x.request, "refresh") == null) return null;
    for ([_][]const u8{ x.request, "refresh_token" }) |name| {
        if (std.mem.eql(u8, name, x.response)) continue;
        const value = h.get_str(payload, name) orelse continue;
        if (0 < value.len) return h.A().dupe(u8, value) catch value;
    }
    return null;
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
// COMMON case would reject every live token refresh before a request was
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
