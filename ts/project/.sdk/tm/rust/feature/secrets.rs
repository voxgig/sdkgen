
pub mod plugin;
pub mod plugins;
pub mod sekreto;

use std::cell::RefCell;
use std::collections::BTreeMap;
use std::rc::{Rc, Weak};
use std::time::{Duration, Instant};

use crate::core::context::Context;
use crate::core::error::ProjectNameError;
use crate::core::helpers::{
    call_json, call_vfn, get_str, getp, jo, setp, to_int, vfn,
};
use crate::core::types::{Feature, FetcherFn};
use crate::feature::support::{fopt_bool, fopt_int, fopt_list, fopt_map, fopt_str, fres_status};
use crate::utility::fetcher::getonly_refusal;
use crate::utility::option::{auth_scheme, config_option, entry, feature_path, option, slot_id, slot_option};
use crate::utility::param::call_args;
use crate::utility::prepare_headers::cookie_keep;
use crate::utility::voxgigstruct as vs;
use crate::utility::voxgigstruct::{JsonFlags, Value};

use self::plugin::value::Value as PluginValue;
use self::sekreto::{
    envkey, specof, Answer, Options, Provider, ProviderSpec, Refuse, Sekreto, SekretoError,
};

// Every refusal this feature raises carries the same error code, so a
// caller can tell a secrets failure from a transport failure.
const ERRCODE: &str = "secrets";

fn fail(msg: &str) -> ProjectNameError {
    ProjectNameError::new(ERRCODE, msg)
}

// The failure shape the Value seams already speak (system.fetch signals a
// transport failure the same way), so a provider written as a plain
// callable can report an ERROR rather than only a miss.
fn errval(msg: &str) -> Value {
    jo(vec![("__err__", Value::str(msg))])
}

/// The access-token exchange, normalised once at init. None when off, so
/// every later decision is an Option check.
#[derive(Clone)]
struct SecretsExchange {
    grant: String,
    path: String,
    url: String,
    method: String,
    request: String,
    response: String,
    scope: String,
    statuses: Vec<i64>,
    retries: i64,
    redirect: String,
}

const GRANT_CLIENT: &str = "client_credentials";

// An env store holds these as CLIENT_ID and CLIENT_SECRET.
const CLIENT_ID: &str = "client.id";
const CLIENT_SECRET: &str = "client.secret";

/// Everything the transport closure needs, behind one RefCell.
///
/// Held as `Rc<RefCell<SecretsState>>` rather than as the feature's own
/// `Rc<RefCell<dyn Feature>>`: the latter is a cycle, and it is already
/// mutably borrowed while `init` runs.
pub struct SecretsState {
    sek: Option<Sekreto>,

    secretname: String,
    cache: bool,
    exchange: Option<SecretsExchange>,

    /// The client's clean registry, which a resolved value joins.
    cleancfg: Value,
    mode: String,
    rootctx: Weak<Context>,

    /// What prepare_auth was generated from: the config declares auth only
    /// where it places a credential, and composes Basic where the primary or a
    /// scheme the caller may choose is Basic.
    declared: bool,
    basic: bool,
    credin: String,
    credname: String,

    cred: String,
    refresh: String,
    clientid: String,
    clientsecret: String,

    /// When a token that stated its life is bought again; None when it
    /// stated none.
    renewat: Option<Instant>,

    /// A settled SUCCESSFUL resolution, kept only while caching is on and
    /// never set by a FAILURE, so a vault outage cannot poison the client.
    resolved: bool,

    /// A chain that could not be built. The transport gate refuses to send
    /// while this stands, which keeps a misconfigured chain fail-closed
    /// rather than silently unauthenticated.
    initerr: Option<String>,

    /// The guard's refusal of a provider's request, outside the lookup's borrow.
    refused: Rc<RefCell<Option<ProjectNameError>>>,
}

impl SecretsState {
    fn empty() -> SecretsState {
        SecretsState {
            sek: None,
            secretname: String::new(),
            cache: true,
            exchange: None,
            cleancfg: Value::Noval,
            mode: "live".to_string(),
            rootctx: Weak::new(),
            declared: false,
            basic: false,
            credin: "header".to_string(),
            credname: "Authorization".to_string(),
            cred: String::new(),
            refresh: String::new(),
            clientid: String::new(),
            clientsecret: String::new(),
            renewat: None,
            resolved: false,
            initerr: None,
            refused: Rc::new(RefCell::new(None)),
        }
    }
}

struct FuncProvider {
    f: Value,
}

impl Provider for FuncProvider {
    fn lookup(&self, name: &str) -> Answer<Option<String>> {
        let out = call_vfn(&self.f, &Value::str(name));
        match &out {
            Value::Str(s) => Ok(Some(s.clone())),
            Value::Map(_) => match get_str(&out, "__err__") {
                Some(msg) => Err(SekretoError::new(msg)),
                None => Ok(None),
            },
            _ => Ok(None),
        }
    }

    fn describe(&self) -> String {
        "custom".to_string()
    }
}

fn to_plugin_value(v: &Value) -> PluginValue {
    match v {
        Value::Bool(b) => PluginValue::Bool(*b),
        Value::Num(n) => PluginValue::Num(*n),
        Value::Str(s) => PluginValue::Str(s.clone()),
        Value::List(l) => PluginValue::List(l.borrow().iter().map(to_plugin_value).collect()),
        Value::Map(m) => {
            let mut out: BTreeMap<String, PluginValue> = BTreeMap::new();
            for (k, val) in m.borrow().iter() {
                out.insert(k.to_string(), to_plugin_value(val));
            }
            PluginValue::Map(out)
        }
        _ => PluginValue::Null,
    }
}

pub struct SecretsFeature {
    pub version: String,
    pub name: String,
    pub active: bool,
    pub add_opts: Option<Value>,

    /// Providers handed in as rust objects before construction - the typed
    /// half of the custom-provider seam.
    pending: Vec<(String, Rc<dyn Provider>)>,

    pub state: Rc<RefCell<SecretsState>>,
}

impl SecretsFeature {
    pub fn new() -> SecretsFeature {
        SecretsFeature {
            version: "0.1.0".to_string(),
            name: "secrets".to_string(),
            active: true,
            add_opts: None,
            pending: Vec::new(),
            state: Rc::new(RefCell::new(SecretsState::empty())),
        }
    }

    /// Add a provider written in rust, before the client is constructed.
    /// The Value seam (`providers: [<callable>]`) covers the data path;
    /// this covers the code path, where a caller already holds an object.
    pub fn add_provider(&mut self, name: &str, provider: Rc<dyn Provider>) {
        self.pending.push((name.to_string(), provider));
    }

    /// The resolved credential (empty when none) - the state the transport
    /// injects. Read here rather than from the options map, which this
    /// feature never mutates.
    pub fn credential(&self) -> String {
        self.state.borrow().cred.clone()
    }

    pub fn resolve(&self) -> Result<(), ProjectNameError> {
        resolve(&self.state)
    }
}

impl Default for SecretsFeature {
    fn default() -> SecretsFeature {
        SecretsFeature::new()
    }
}

impl Feature for SecretsFeature {
    fn version(&self) -> String {
        self.version.clone()
    }
    fn name(&self) -> String {
        self.name.clone()
    }
    fn active(&self) -> bool {
        self.active
    }
    fn add_options(&self) -> Option<Value> {
        self.add_opts.clone()
    }

    fn init(&mut self, ctx: &Rc<Context>, options: &Value) {
        self.active = fopt_bool(options, "active", false);

        if !self.active {
            return;
        }

        let mut state = SecretsState::empty();
        state.rootctx = Rc::downgrade(ctx);

        state.mode = ctx
            .client()
            .map(|c| c.mode.borrow().clone())
            .unwrap_or_else(|| "live".to_string());
        state.cleancfg = ctx.cleancfg.borrow().clone();

        // What prepare_auth places: the config declares auth only where it
        // places a credential, and the client's scheme gives its kind and placement.
        let scheme = auth_scheme(ctx);
        state.declared = matches!(config_option(ctx, entry("auth")), Value::Map(_));
        state.basic = Value::str("basic") == getp(&scheme, "kind");
        state.credin = match getp(&getp(&scheme, "auth"), "in") {
            Value::Str(s) if "query" == s || "cookie" == s => s,
            _ => "header".to_string(),
        };
        state.credname = match config_option(ctx, entry("auth.name")) {
            Value::Str(s) if !s.is_empty() => s,
            _ => "Authorization".to_string(),
        };

        // The provider chain is asked for the credential by its option's id.
        state.secretname = match fopt_str(options, "name", "") {
            name if !name.is_empty() => name,
            _ => slot_id(&scheme, None).unwrap_or_default(),
        };
        state.cache = fopt_bool(options, "cache", true);

        let xopts = fopt_map(options, "exchange");
        if fopt_bool(&xopts, "active", false) {
            let mut statuses: Vec<i64> = Vec::new();
            if let Value::List(l) = fopt_list(&xopts, "statuses") {
                for v in l.borrow().iter() {
                    statuses.push(to_int(v));
                }
            }
            if statuses.is_empty() {
                statuses.push(401);
            }
            state.exchange = Some(SecretsExchange {
                grant: if GRANT_CLIENT == fopt_str(&xopts, "grant", "") {
                    GRANT_CLIENT.to_string()
                } else {
                    "refresh_token".to_string()
                },
                path: fopt_str(&xopts, "path", "auth/token"),
                url: fopt_str(&xopts, "url", ""),
                method: fopt_str(&xopts, "method", "POST"),
                request: fopt_str(&xopts, "request", "refresh_token"),
                response: fopt_str(&xopts, "response", "access_token"),
                scope: fopt_str(&xopts, "scope", ""),
                statuses,
                retries: fopt_int(&xopts, "retries", 1),
                redirect: if "same-origin" == fopt_str(&xopts, "redirect", "refuse") {
                    "same-origin".to_string()
                } else {
                    "refuse".to_string()
                },
            });
        }

        // The client grant seats its client id and secret where the
        // refresh grant seats `exchange.refresh`.
        let seated: Vec<(String, String)> = match &state.exchange {
            None => vec![(
                state.secretname.clone(),
                match slot_option(ctx, &scheme, None) {
                    Value::Str(s) => s,
                    _ => String::new(),
                },
            )],
            Some(x) if GRANT_CLIENT == x.grant => vec![
                (CLIENT_ID.to_string(), fopt_str(&xopts, "clientid", "")),
                (CLIENT_SECRET.to_string(), fopt_str(&xopts, "clientsecret", "")),
            ],
            Some(_) => vec![(state.secretname.clone(), fopt_str(&xopts, "refresh", ""))],
        };

        let mut specs: Vec<ProviderSpec> = Vec::new();

        let mut values: BTreeMap<String, String> = BTreeMap::new();
        for (name, explicit) in seated {
            if explicit.is_empty() {
                continue;
            }
            register(&state.cleancfg, &explicit);
            match envkey(&name, "") {
                Ok(key) => {
                    values.insert(key, explicit);
                }
                Err(err) => state.initerr = Some(format!("{}", err)),
            }
        }
        if !values.is_empty() {
            specs.push(ProviderSpec {
                kind: "memory".to_string(),
                name: "options".to_string(),
                values,
                ..Default::default()
            });
        }

        if let Value::List(l) = fopt_list(options, "providers") {
            for p in l.borrow().iter() {
                match p {
                    Value::Func(_) => specs.push(ProviderSpec {
                        provider: Some(Rc::new(FuncProvider { f: p.clone() })),
                        ..Default::default()
                    }),
                    Value::Map(_) => specs.push(specof(&to_plugin_value(p))),
                    _ => {
                        if state.initerr.is_none() {
                            state.initerr = Some(format!(
                                "sekreto: not a provider or a provider spec: {}",
                                vs::stringify(p, None, false)
                            ));
                        }
                    }
                }
            }
        }

        for (name, provider) in self.pending.drain(..) {
            specs.push(ProviderSpec {
                name,
                provider: Some(provider),
                ..Default::default()
            });
        }

        if state.initerr.is_none() {
            // The plugin DEFINITIONS the model selected, from the
            // GENERATED module index beside this file. Upstream sekreto's
            // contract since the registry was retired: a kind not passed
            // in is unknown to this Sekreto, so the model's choice of
            // plugin groups IS the SDK's provider vocabulary.
            let refused = state.refused.clone();
            let refuse: Refuse = Rc::new(move |method: &str, url: &str| -> Answer<()> {
                match getonly_refusal(url, method) {
                    Some(err) => {
                        let msg = err.msg.clone();
                        *refused.borrow_mut() = Some(err);
                        Err(SekretoError::new(msg))
                    }
                    None => Ok(()),
                }
            });
            match Sekreto::new(Options {
                plugins: plugins::definitions(),
                providers: specs,
                nocache: !state.cache,
                refuse: Some(refuse),
            }) {
                Ok(sek) => state.sek = Some(sek),
                // Init cannot fail construction the way ts's throwing init
                // does; the transport gate refuses to send instead.
                Err(err) => state.initerr = Some(format!("{}", err)),
            }
        }

        self.state = Rc::new(RefCell::new(state));

        let shared = ctx.shared.borrow().clone();
        if let Value::Map(_) = shared {
            let h = self.state.clone();
            setp(&shared, "secrets", vfn(move |arg| secrets_call(&h, arg)));
        }

        let util = ctx.util();
        let inner: FetcherFn = util.fetcher.borrow().clone();
        let state = self.state.clone();

        *util.fetcher.borrow_mut() =
            Rc::new(move |ctx2, url, fetchdef| transport(&state, ctx2, url, fetchdef, &inner));
    }
}


fn secrets_call(state: &Rc<RefCell<SecretsState>>, arg: &Value) -> Value {
    let args: Vec<Value> = match arg {
        Value::List(l) => l.borrow().clone(),
        other => vec![other.clone()],
    };

    let text = |v: Option<&Value>| match v {
        Some(Value::Str(s)) => s.clone(),
        _ => String::new(),
    };

    let op = text(args.first());
    let a1 = text(args.get(1));
    let a2 = text(args.get(2));

    match op.as_str() {
        "credential" => Value::str(state.borrow().cred.clone()),

        "resolve" => match resolve(state) {
            Ok(()) => Value::Null,
            Err(err) => errval(&err.msg),
        },

        "get" | "getfrom" => {
            let mut s = state.borrow_mut();
            let sek = match s.sek.as_mut() {
                Some(sek) => sek,
                None => return errval("secrets: no provider chain"),
            };
            let out = if "get" == op {
                sek.get(&a1)
            } else {
                sek.getfrom(&a1, &a2)
            };
            match out {
                Ok(found) => Value::str(found),
                Err(err) => errval(&format!("{}", err)),
            }
        }

        "redact" => {
            let s = state.borrow();
            match s.sek.as_ref() {
                Some(sek) => Value::str(sek.redact(&a1)),
                None => Value::str(a1),
            }
        }

        "sources" => {
            let s = state.borrow();
            match s.sek.as_ref() {
                Some(sek) => Value::list(sek.sources().into_iter().map(Value::str).collect()),
                None => Value::empty_list(),
            }
        }

        _ => Value::Noval,
    }
}


fn resolve(state: &Rc<RefCell<SecretsState>>) -> Result<(), ProjectNameError> {
    {
        let s = state.borrow();
        if let Some(msg) = &s.initerr {
            return Err(fail(msg));
        }
        if s.resolved {
            return Ok(());
        }
    }

    match resolve_once(state) {
        Ok(hit) => {
            let cache = state.borrow().cache;
            if cache && hit {
                state.borrow_mut().resolved = true;
            }
            Ok(())
        }
        Err(err) => {
            state.borrow_mut().resolved = false;
            Err(err)
        }
    }
}

// Resolve once, answering whether a credential came out of it. That bool is
// the whole of what resolve needs to tell a cacheable HIT from a miss it
// must not keep.
fn resolve_once(state: &Rc<RefCell<SecretsState>>) -> Result<bool, ProjectNameError> {
    let (name, client) = {
        let s = state.borrow();
        if s.sek.is_none() || !authon(&s) {
            return Ok(false);
        }
        let client = s.exchange.as_ref().map_or(false, |x| GRANT_CLIENT == x.grant);
        (s.secretname.clone(), client)
    };

    // The client-credentials grant asks the chain for the client's pair, not
    // for `name`.
    if client {
        let id = secret(state, CLIENT_ID)?.unwrap_or_default();
        let clientsecret = secret(state, CLIENT_SECRET)?.unwrap_or_default();
        {
            let mut s = state.borrow_mut();
            s.clientid = id;
            s.clientsecret = clientsecret;
        }
        return hold(state);
    }

    let found = secret(state, &name)?;

    {
        let mut s = state.borrow_mut();

        if s.exchange.is_none() {
            let hit = found.is_some();
            s.cred = found.unwrap_or_default();
            return Ok(hit);
        }

        // Exchanging: what the chain resolved is the REFRESH token, kept
        // for every later purchase. A miss is not fatal here - the credential
        // the caller set may already be a usable access token, and the API is
        // what gets to say whether it does.
        s.refresh = found.unwrap_or_default();
    }

    hold(state)
}

// The chain lookup runs under a mutable borrow (Sekreto::trysecret takes
// &mut self for its cache), so nothing here may re-enter the feature. The
// borrow ends before anything else is touched.
fn secret(state: &Rc<RefCell<SecretsState>>, name: &str) -> Result<Option<String>, ProjectNameError> {
    let refused = state.borrow().refused.clone();
    refused.borrow_mut().take();
    let found = {
        let mut s = state.borrow_mut();
        let sek = s.sek.as_mut().expect("chain checked above");
        sek.trysecret(name)
    };

    // A provider ERROR fails the op (via the transport gate); only a MISS
    // falls through.
    let found = found.map_err(|err| {
        refused.borrow_mut().take().unwrap_or_else(|| fail(&format!("{}", err)))
    })?;

    if let Some(value) = &found {
        register(&state.borrow().cleancfg, value);
    }

    Ok(found)
}

fn hold(state: &Rc<RefCell<SecretsState>>) -> Result<bool, ProjectNameError> {
    {
        let mut s = state.borrow_mut();

        if s.cred.is_empty() {
            s.cred = match s.rootctx.upgrade().map(|ctx| slot_option(&ctx, &auth_scheme(&ctx), None)) {
                Some(Value::Str(v)) => v,
                _ => String::new(),
            };
        }

        if !s.cred.is_empty() {
            // A starting access token was supplied. Spend it: if it is
            // stale the API answers with an expiry status and the wrapper
            // buys another, which is the same path expiry takes anyway.
            return Ok(true);
        }
    }

    buy(state).map(|_| true)
}

// A token past the life its purchase stated is replaced before it is sent.
// A failed purchase leaves it held for the API to judge, as a failed
// purchase on a refusal does.
fn renew(state: &Rc<RefCell<SecretsState>>) {
    let due = state.borrow().renewat.map_or(false, |at| Instant::now() >= at);
    if due {
        let _ = buy(state);
    }
}


fn transport(
    state: &Rc<RefCell<SecretsState>>,
    ctx: &Rc<Context>,
    url: &str,
    fetchdef: &Value,
    inner: &FetcherFn,
) -> Result<Value, ProjectNameError> {
    resolve(state)?;
    renew(state);

    let (token, exchanging) = {
        let s = state.borrow();
        (s.cred.clone(), s.exchange.is_some())
    };

    // A call that passes its own credential header sends that, as
    // prepare_auth leaves it, and buys nothing on its refusal.
    let own = owns(state, ctx);
    let sent = if token.is_empty() || own {
        url.to_string()
    } else {
        reauth(state, url, fetchdef, &token)
    };

    if !exchanging || own {
        return inner(ctx, &sent, fetchdef);
    }

    with_refresh(state, ctx, &sent, fetchdef, inner)
}

fn with_refresh(
    state: &Rc<RefCell<SecretsState>>,
    ctx: &Rc<Context>,
    url: &str,
    fetchdef: &Value,
    inner: &FetcherFn,
) -> Result<Value, ProjectNameError> {
    let (suppressed, max) = {
        let s = state.borrow();
        (
            !authon(&s),
            s.exchange.as_ref().map(|x| x.retries).unwrap_or(0),
        )
    };

    if suppressed {
        return inner(ctx, url, fetchdef);
    }

    let mut attempt: i64 = 0;
    let mut sent = url.to_string();

    loop {
        // The credential THIS attempt goes out with, captured before it
        // leaves: it is what tells a stale refusal apart from a fresh one.
        let used = state.borrow().cred.clone();

        let out = inner(ctx, &sent, fetchdef);

        let res = match &out {
            Ok(res) => res.clone(),
            Err(_) => return out,
        };

        if attempt >= max || !spent(state, &res) {
            return out;
        }

        // Another request may have bought a token while this one was in
        // flight: spend what is current rather than buy a second, which a
        // provider invalidating on issuance would break this retry with.
        let current = state.borrow().cred.clone();

        let token = if !current.is_empty() && current != used {
            current
        } else {
            match buy(state) {
                Ok(token) => token,
                // The purchase failed: answer with the API's own refusal,
                // the more useful of the two.
                Err(_) => return out,
            }
        };

        sent = reauth(state, &sent, fetchdef, &token);

        attempt += 1;
    }
}

fn spent(state: &Rc<RefCell<SecretsState>>, res: &Value) -> bool {
    let status = match fres_status(res) {
        Some(status) => status,
        None => return false,
    };

    let s = state.borrow();
    s.exchange
        .as_ref()
        .map(|x| x.statuses.contains(&status))
        .unwrap_or(false)
}

// An option of the client, as its table holds it.
fn client_option(rootctx: &Weak<Context>, id: &str) -> Value {
    match rootctx.upgrade() {
        Some(ctx) => option(&ctx, entry(id)),
        None => Value::Noval,
    }
}

// prepare_auth's decision: auth the config declares, not switched off by the caller.
fn authon(s: &SecretsState) -> bool {
    s.declared && Value::Bool(false) != client_option(&s.rootctx, "auth.active")
}

// The header prepare_auth writes: auth.name, or the declared name, lower-cased.
fn headername(s: &SecretsState) -> String {
    match client_option(&s.rootctx, "auth.name") {
        Value::Str(name) if !name.is_empty() => name.to_lowercase(),
        _ => s.credname.to_lowercase(),
    }
}

// Whether a header name is the declared one or the run-time one, in any case.
fn credheader(s: &SecretsState, key: &str) -> bool {
    let key = key.to_lowercase();
    key == s.credname.to_lowercase() || key == headername(s)
}

// prepare_auth's first exit: the call passes the credential header itself,
// under the declared or the run-time name, in any case.
fn owns(state: &Rc<RefCell<SecretsState>>, ctx: &Rc<Context>) -> bool {
    let s = state.borrow();
    if "header" != s.credin {
        return false;
    }
    let given = |val: &Value| !(val.is_noval() || val.is_null());
    if call_args(ctx, "header").iter().any(|(_, wire, val)| given(val) && credheader(&s, wire)) {
        return true;
    }
    let call = ctx.ctrl.borrow().borrow().headers.clone();
    match call {
        Value::Map(call) => call.borrow().iter().any(|(key, val)| given(val) && credheader(&s, key)),
        _ => false,
    }
}

// prepare_auth's other exit: a signing scheme's credential is the signature
// the hmac feature writes on each attempt.
fn signs(rootctx: &Weak<Context>) -> bool {
    match rootctx.upgrade() {
        Some(ctx) => Some("hmac") == get_str(&auth_scheme(&ctx), "kind").as_deref(),
        None => false,
    }
}

// Place the credential where prepare_auth places it for the declared scheme:
// a header, the query of the URL sent, or the cookie. Answers the URL to send.
fn reauth(state: &Rc<RefCell<SecretsState>>, url: &str, fetchdef: &Value, token: &str) -> String {
    let (credin, credname, rootctx, on) = {
        let s = state.borrow();
        (s.credin.clone(), s.credname.clone(), s.rootctx.clone(), authon(&s))
    };

    if signs(&rootctx) {
        return url.to_string();
    }

    if "header" == credin {
        reheader(state, fetchdef, token);
        return url.to_string();
    }

    let name = match client_option(&rootctx, "auth.name") {
        Value::Str(s) if !s.is_empty() => s,
        _ => credname,
    };

    // Suppressed auth removes it, as prepare_auth does.
    let token = if on { Some(token) } else { None };

    if "query" == credin {
        return requery(url, &name, token);
    }

    let headers = getp(fetchdef, "headers");
    if matches!(headers, Value::Map(_)) {
        recookie(&headers, &name, token);
    }
    url.to_string()
}

// The URL with the credential's pair in its query, as make_url writes one:
// the token in place of the first pair of that name, any repeat dropped, and
// appended when absent. No token leaves no pair of that name, and no `?`
// before nothing.
fn requery(url: &str, name: &str, token: Option<&str>) -> String {
    let key = vs::esc_url(&Value::str(name));
    let (base, query) = match url.split_once('?') {
        Some((base, query)) => (base, Some(query)),
        None => (url, None),
    };
    let mut fresh = token.map(|t| format!("{}={}", key, vs::esc_url(&Value::str(t))));
    let mut kept: Vec<String> = Vec::new();
    for pair in query.into_iter().flat_map(|q| q.split('&')) {
        if key != pair.split('=').next().unwrap_or("") {
            kept.push(pair.to_string());
        } else if let Some(fresh) = fresh.take() {
            kept.push(fresh);
        }
    }
    kept.extend(fresh);
    if kept.is_empty() {
        base.to_string()
    } else {
        format!("{}?{}", base, kept.join("&"))
    }
}

// The cookie header with the credential's cookie holding the token, every
// other cookie kept. No token leaves no cookie of that name, and no header
// when no cookie is left.
fn recookie(headers: &Value, name: &str, token: Option<&str>) {
    let existing = match getp(headers, "cookie") {
        Value::Str(s) => s,
        _ => String::new(),
    };
    let mut kept = cookie_keep(&existing, &[name.to_string()]);
    if let Some(token) = token {
        kept.push(format!("{}={}", name, token));
    }
    if kept.is_empty() {
        vs::del_prop(headers.clone(), &Value::str("cookie"));
    } else {
        setp(headers, "cookie", Value::str(kept.join("; ")));
    }
}

fn reheader(state: &Rc<RefCell<SecretsState>>, fetchdef: &Value, token: &str) {
    let headers = getp(fetchdef, "headers");
    if !matches!(headers, Value::Map(_)) {
        return;
    }

    let (rootctx, cleancfg, on, basic, name) = {
        let s = state.borrow();
        (s.rootctx.clone(), s.cleancfg.clone(), authon(&s), s.basic, headername(&s))
    };

    // As prepare_auth: with auth off the headers go as they are.
    if !on {
        return;
    }

    let value = if basic {
        pair(&rootctx, &cleancfg, token)
    } else {
        token.to_string()
    };

    let prefix = match client_option(&rootctx, "auth.prefix") {
        Value::Str(s) => s,
        _ => String::new(),
    };

    // The credential replaces a header of either name, whatever its case, as
    // prepare_auth's does.
    let keys: Vec<String> = match &headers {
        Value::Map(m) => m.borrow().keys().cloned().collect(),
        _ => Vec::new(),
    };
    for key in keys {
        if key != name && credheader(&state.borrow(), &key) {
            vs::del_prop(headers.clone(), &Value::str(key));
        }
    }

    // Empty prefix (a raw apiKey credential) must not add a leading space.
    if prefix.is_empty() {
        setp(&headers, &name, Value::str(value));
    } else {
        setp(&headers, &name, Value::str(format!("{} {}", prefix, value)));
    }
}

// Under Basic the token is the user half: prepare_auth's pair.
fn pair(rootctx: &Weak<Context>, cleancfg: &Value, token: &str) -> String {
    let pass = match rootctx.upgrade().map(|ctx| slot_option(&ctx, &auth_scheme(&ctx), Some("pass"))) {
        Some(Value::Str(s)) => s,
        _ => String::new(),
    };
    let pair = crate::utility::clean::base64_encode(format!("{}:{}", token, pass).as_bytes());
    register(cleancfg, &pair);
    pair
}


fn buy(state: &Rc<RefCell<SecretsState>>) -> Result<String, ProjectNameError> {
    let (testmode, response) = {
        let s = state.borrow();
        (
            "live" != s.mode,
            s.exchange
                .as_ref()
                .map(|x| x.response.clone())
                .unwrap_or_default(),
        )
    };

    if testmode {
        let token = format!("test-{}", response);
        state.borrow_mut().cred = token.clone();
        return Ok(token);
    }

    let token = buy_once(state)?;
    state.borrow_mut().cred = token.clone();
    register(&state.borrow().cleancfg, &token);

    Ok(token)
}

// A resolved or bought value arrives under no option key the intake
// registration saw; the registry is the client's own, Rc-shared.
fn register(cleancfg: &Value, value: &str) {
    crate::utility::clean::clean_add_cfg(cleancfg, value);
}

fn buy_once(state: &Rc<RefCell<SecretsState>>) -> Result<String, ProjectNameError> {
    let (refresh, exchange, secretname, rootctx, clientid, clientsecret, cleancfg) = {
        let s = state.borrow();
        (
            s.refresh.clone(),
            s.exchange.clone(),
            s.secretname.clone(),
            s.rootctx.upgrade(),
            s.clientid.clone(),
            s.clientsecret.clone(),
            s.cleancfg.clone(),
        )
    };

    let x = match exchange {
        Some(x) => x,
        None => return Err(fail("secrets: no exchange configured")),
    };

    let client = GRANT_CLIENT == x.grant;

    if client {
        for (held, name, key) in [
            (&clientid, CLIENT_ID, "exchange.clientid"),
            (&clientsecret, CLIENT_SECRET, "exchange.clientsecret"),
        ] {
            if held.is_empty() {
                return Err(fail(&format!(
                    "secrets: no client credentials: the provider chain has no '{}', \
                     and {} is unset",
                    name, feature_path("secrets", key)
                )));
            }
        }
    } else if refresh.is_empty() {
        return Err(fail(&format!(
            "secrets: no refresh token: the provider chain has no '{}', \
             and {} is unset",
            secretname, feature_path("secrets", "exchange.refresh")
        )));
    }

    let base = match rootctx.as_ref().map(|ctx| option(ctx, entry("base"))) {
        Some(Value::Str(s)) => s,
        _ => String::new(),
    };
    let url = if x.url.is_empty() {
        format!(
            "{}/{}",
            base.trim_end_matches('/'),
            x.path.trim_start_matches('/')
        )
    } else {
        x.url.clone()
    };

    let (headers, body) = if client {
        // RFC 6749 section 2.3.1: each half form-encoded before the pair is joined.
        let basic = crate::utility::clean::base64_encode(
            format!("{}:{}", form_part(&clientid), form_part(&clientsecret)).as_bytes(),
        );
        register(&cleancfg, &basic);
        let mut body = format!("grant_type={}", GRANT_CLIENT);
        if !x.scope.is_empty() {
            body.push_str(&format!("&scope={}", form_part(&x.scope)));
        }
        (
            jo(vec![
                ("content-type", Value::str("application/x-www-form-urlencoded")),
                ("authorization", Value::str(format!("Basic {}", basic))),
            ]),
            body,
        )
    } else {
        (
            jo(vec![("content-type", Value::str("application/json"))]),
            vs::jsonify(
                &jo(vec![(x.request.as_str(), Value::str(refresh))]),
                Some(&JsonFlags {
                    indent: 0,
                    offset: 0,
                }),
            ),
        )
    };

    let fetchdef = jo(vec![
        ("method", Value::str(x.method.clone())),
        ("headers", headers),
        ("body", Value::str(body)),
        ("redirect", Value::str("manual")),
        // Its own bound, in milliseconds: the timeout feature's wrapper is above it.
        ("timeout", Value::Num(30000.0)),
    ]);

    // The SDK's own transport beneath every wrapper: the test block and GET-only guard.
    let rootctx = rootctx.ok_or_else(|| fail("secrets: the client is gone"))?;
    let fetch = |at: &str| crate::utility::fetcher::fetcher_util(&rootctx, at, &fetchdef);

    let mut res = fetch(&url)?;

    // By option alone, and only while the exchange stays on its own origin.
    let mut at = url.clone();
    let mut hops = 0;
    while "same-origin" == x.redirect && hops < REDIRECT_MAX {
        match moved(&url, &at, &res) {
            Some(next) => at = next,
            None => break,
        }
        res = fetch(&at)?;
        hops += 1;
    }

    let status = to_int(&getp(&res, "status"));
    if !(200..300).contains(&status) {
        return Err(fail(&format!(
            "secrets: token exchange failed: {} from {}",
            status, url
        )));
    }

    let jsonfn = getp(&res, "json");
    let body = if let Value::Func(_) = jsonfn {
        call_json(&jsonfn)
    } else {
        getp(&res, "body")
    };

    let token = match getp(&body, &x.response) {
        Value::Str(s) => s,
        _ => String::new(),
    };

    if token.is_empty() {
        return Err(fail(&format!(
            "secrets: token exchange returned no '{}' field from {}",
            x.response, url
        )));
    }

    state.borrow_mut().renewat = expiry(&getp(&body, "expires_in"));

    Ok(token)
}

// Renewed a minute early, as sekreto renews its own tokens, and never within
// a second of the purchase. No expires_in sets no expiry.
fn expiry(expires: &Value) -> Option<Instant> {
    let seconds = match expires {
        Value::Num(n) => *n,
        Value::Str(s) => s.trim().parse::<f64>().unwrap_or(0.0),
        _ => 0.0,
    };
    if !(0.0 < seconds) {
        return None;
    }
    Some(Instant::now() + Duration::from_secs_f64((seconds - 60.0).max(1.0)))
}

// The form codec's serialisation, repeated: that codec ships only with a
// model whose points send a form body, and the grant is chosen at run time.
fn form_part(value: &str) -> String {
    let mut out = String::new();
    for b in value.bytes() {
        match b {
            b'0'..=b'9' | b'A'..=b'Z' | b'a'..=b'z' | b'*' | b'-' | b'.' | b'_' => {
                out.push(b as char)
            }
            b' ' => out.push('+'),
            _ => out.push_str(&format!("%{:02X}", b)),
        }
    }
    out
}

const REDIRECT_MAX: usize = 5;

// An agent that follows nothing, for reading URLs the way ureq sends them.
fn exchange_agent() -> ureq::Agent {
    static AGENT: std::sync::OnceLock<ureq::Agent> = std::sync::OnceLock::new();
    AGENT
        .get_or_init(|| ureq::AgentBuilder::new().redirects(0).build())
        .clone()
}

// The URL a body-keeping redirect names, while it stays on the exchange's own
// origin. Any other redirect would drop the body or leave the origin.
fn moved(url: &str, at: &str, res: &Value) -> Option<String> {
    let status = to_int(&getp(res, "status"));
    if 307 != status && 308 != status {
        return None;
    }
    let location = get_str(&getp(res, "headers"), "location").filter(|l| !l.is_empty())?;
    let agent = exchange_agent();
    let from = agent.request("GET", at).request_url().ok()?;
    let next = from.as_url().join(&location).ok()?;
    let own = agent.request("GET", url).request_url().ok()?;
    if next.origin() == own.as_url().origin() {
        Some(next.to_string())
    } else {
        None
    }
}
