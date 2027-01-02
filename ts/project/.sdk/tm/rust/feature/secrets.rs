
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
use crate::utility::make_url::part_url;
use crate::utility::option::{
    config_option, declared_set, entry, feature_option, feature_path, held_option, option, path,
    slot_id,
};
use crate::utility::origin::bare_of;
use crate::utility::prepare_headers::{
    drop_caller, drop_headers, own_names, register_query, scheme_names, sent_cookies, set_cookies,
};
use crate::utility::transfer::{body_spent, transfer_of};
use crate::utility::voxgigstruct as vs;
use crate::utility::voxgigstruct::{JsonFlags, Value};

use self::plugin::value::Value as PluginValue;
use self::sekreto::{
    specof, Answer, Options, Provider, ProviderSpec, Refuse, Sekreto, SekretoError,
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

    /// The scheme a refreshed token goes to, by its index in the set.
    target: Option<usize>,
    schemes: Vec<Value>,
    lone: bool,
    tokenid: Option<String>,

    /// Each record's id and the name the chain is asked for it by, and the
    /// ids a scheme sends, which decide a hit.
    names: Vec<(String, String)>,
    sends: Vec<String>,
    held: BTreeMap<String, String>,

    secretname: String,
    refreshname: String,
    clientnames: (String, String),
    cache: bool,
    exchange: Option<SecretsExchange>,

    /// The client's clean registry, which a resolved value joins.
    cleancfg: Value,
    mode: String,
    rootctx: Weak<Context>,

    /// What prepare_auth was generated from: the config declares auth only
    /// where it places a credential.
    declared: bool,

    cred: String,
    /// The refresh token the chain last gave, and the one held: an answer can
    /// give another in its place.
    stored: String,
    refresh: String,
    clientid: String,
    clientsecret: String,

    /// When a token that stated its life is refreshed again; None when it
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
            target: None,
            schemes: Vec::new(),
            lone: true,
            tokenid: None,
            names: Vec::new(),
            sends: Vec::new(),
            held: BTreeMap::new(),
            secretname: String::new(),
            refreshname: String::new(),
            clientnames: (CLIENT_ID.to_string(), CLIENT_SECRET.to_string()),
            cache: true,
            exchange: None,
            cleancfg: Value::Noval,
            mode: "live".to_string(),
            rootctx: Weak::new(),
            declared: false,
            cred: String::new(),
            stored: String::new(),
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

struct GivenProvider {
    values: BTreeMap<String, String>,
}

impl Provider for GivenProvider {
    fn lookup(&self, name: &str) -> Answer<Option<String>> {
        Ok(self.values.get(name).cloned())
    }

    fn describe(&self) -> String {
        "options".to_string()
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

        // What prepare_auth places: the config declares auth only where it places
        // a credential, and the client's set gives each scheme's kind and
        // placement, with auth on or off. A refreshed token goes to the scheme that
        // refreshes its token, else to the set's first that sends a credential.
        let schemes = list(&declared_set(ctx), "scheme");
        let target = schemes
            .iter()
            .position(|s| self.name == text(s, "feature"))
            .or_else(|| schemes.iter().position(|s| "hmac" != text(s, "kind")));
        let tscheme = target.map_or(Value::Noval, |i| schemes[i].clone());
        state.lone = 1 == schemes.len();
        state.declared = matches!(config_option(ctx, entry("auth")), Value::Map(_));
        state.tokenid = slot_id(&tscheme, None);

        // The provider chain is asked for each credential by its option's id, or
        // for the one of a set of one scheme by the name the caller gives.
        let named = match fopt_str(options, "name", "") {
            name if !name.is_empty() => Some(name),
            _ => None,
        };
        let lone = state.lone;
        let name_of = |scheme: &Value, id: &str| -> String {
            match &named {
                Some(named) if lone && Some(id) == slot_id(scheme, None).as_deref() => named.clone(),
                _ => id.to_string(),
            }
        };
        state.secretname = match (&target, &state.tokenid) {
            (Some(_), Some(id)) => name_of(&tscheme, id),
            _ => named.clone().unwrap_or_default(),
        };
        // A refresh token is asked for by its record's id, else the credential's name.
        let refreshid = if self.name == text(&tscheme, "feature") {
            get_str(&getp(&tscheme, "slot"), "refresh")
        } else {
            None
        };
        state.refreshname = match (refreshid, &named) {
            (None, _) => state.secretname.clone(),
            (Some(_), Some(named)) if lone => named.clone(),
            (Some(id), _) => id,
        };
        state.cache = fopt_bool(options, "cache", true);

        // A set with no scheme to place a refreshed token refreshes none.
        let xopts = fopt_map(options, "exchange");
        if target.is_some() && fopt_bool(&xopts, "active", false) {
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

        let mut specs: Vec<ProviderSpec> = Vec::new();

        let mut values: BTreeMap<String, String> = BTreeMap::new();
        let mut give = |state: &mut SecretsState, name: &str, value: Value| {
            let Value::Str(value) = value else {
                return;
            };
            if value.is_empty() {
                return;
            }
            register(&state.cleancfg, &value);
            if !name.is_empty() {
                values.insert(name.to_string(), value);
            }
        };
        let value = |id: Option<String>| match id {
            Some(id) => option(ctx, entry(&id)),
            None => Value::Noval,
        };

        // A scheme that refreshes its token is asked for that token alone, and with
        // the exchange on, the chain holds what refreshes it instead.
        for (i, scheme) in schemes.iter().enumerate() {
            if state.exchange.is_some() && Some(i) == target {
                continue;
            }
            let ids: Vec<String> = if self.name == text(scheme, "feature") {
                slot_id(scheme, None).into_iter().collect()
            } else {
                match getp(scheme, "slot") {
                    Value::Map(slot) => slot.borrow().values().filter_map(|id| id.as_str().map(String::from)).collect(),
                    _ => Vec::new(),
                }
            };
            for id in ids {
                if state.names.iter().any(|(held, _)| *held == id) {
                    continue;
                }
                let name = name_of(scheme, &id);
                state.names.push((id.clone(), name.clone()));
                give(&mut state, &name, value(Some(id.clone())));
                if Some(&id) == slot_id(scheme, None).as_ref() {
                    state.sends.push(id);
                }
            }
        }

        // The exchange reads the records of the scheme it refreshes for, where the
        // set has one, else the feature's own options.
        let slot = if self.name == text(&tscheme, "feature") { getp(&tscheme, "slot") } else { Value::Noval };
        let client = state.exchange.as_ref().map(|x| GRANT_CLIENT == x.grant);
        if Some(true) == client {
            let (id, secret) = (get_str(&slot, "id"), get_str(&slot, "secret"));
            state.clientnames = (
                id.clone().unwrap_or_else(|| CLIENT_ID.to_string()),
                secret.clone().unwrap_or_else(|| CLIENT_SECRET.to_string()),
            );
            let names = state.clientnames.clone();
            let given = if id.is_some() { value(id) } else { Value::str(fopt_str(&xopts, "clientid", "")) };
            give(&mut state, &names.0, given);
            let given = if secret.is_some() { value(secret) } else { Value::str(fopt_str(&xopts, "clientsecret", "")) };
            give(&mut state, &names.1, given);
            if let Some(scope) = get_str(&slot, "scope") {
                let scope = match value(Some(scope)) {
                    Value::Str(s) => s,
                    _ => String::new(),
                };
                if let Some(x) = state.exchange.as_mut() {
                    x.scope = scope;
                }
            }
        } else if Some(false) == client {
            let refresh = get_str(&slot, "refresh");
            let given = if refresh.is_some() { value(refresh) } else { Value::str(fopt_str(&xopts, "refresh", "")) };
            let name = state.refreshname.clone();
            give(&mut state, &name, given);
        }
        state.schemes = schemes;
        state.target = target;

        if !values.is_empty() {
            specs.push(ProviderSpec {
                provider: Some(Rc::new(GivenProvider { values })),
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
        // What the chain resolved for a record, or the token the exchange holds.
        "credential" => {
            let s = state.borrow();
            if a1.is_empty() || Some(&a1) == s.tokenid.as_ref() {
                Value::str(s.cred.clone())
            } else {
                s.held.get(&a1).map_or(Value::Noval, |v| Value::str(v.clone()))
            }
        }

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
    let (names, client, exchanging) = {
        let s = state.borrow();
        if s.sek.is_none() || !authon(&s) {
            return Ok(false);
        }
        let client = s.exchange.as_ref().map_or(false, |x| GRANT_CLIENT == x.grant);
        (s.names.clone(), client, s.exchange.is_some())
    };

    // A miss after a hit, with caching off, withdraws the credential. A
    // credential each scheme sends decides the hit.
    let mut hit = true;
    for (id, name) in names {
        let found = secret(state, &name)?;
        let mut s = state.borrow_mut();
        if found.is_none() && s.sends.contains(&id) {
            hit = false;
        }
        match found {
            Some(value) => s.held.insert(id, value),
            None => s.held.remove(&id),
        };
    }

    // The client-credentials grant asks the chain for the client's pair.
    if client {
        let (idname, secretname) = state.borrow().clientnames.clone();
        let id = secret(state, &idname)?.unwrap_or_default();
        let clientsecret = secret(state, &secretname)?.unwrap_or_default();
        {
            let mut s = state.borrow_mut();
            s.clientid = id;
            s.clientsecret = clientsecret;
        }
        return Ok(hold(state)? && hit);
    }

    if !exchanging {
        let mut s = state.borrow_mut();
        s.cred = s.tokenid.as_ref().and_then(|id| s.held.get(id).cloned()).unwrap_or_default();
        return Ok(hit);
    }

    let (refreshname, secretname) = {
        let s = state.borrow();
        (s.refreshname.clone(), s.secretname.clone())
    };
    let mut found = secret(state, &refreshname)?;
    if found.is_none() && !secretname.is_empty() && secretname != refreshname {
        found = secret(state, &secretname)?;
    }

    // Exchanging: the chain resolves the REFRESH token. A miss is not fatal:
    // the credential the caller set may be a usable access token. A chain that
    // answers as before leaves the token an exchange gave in place of it.
    let found = found.unwrap_or_default();
    {
        let mut s = state.borrow_mut();
        if found != s.stored {
            s.stored = found.clone();
            s.refresh = found;
        }
    }

    Ok(hold(state)? && hit)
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
            s.cred = match (s.rootctx.upgrade(), &s.tokenid) {
                (Some(ctx), Some(id)) => match option(&ctx, entry(id)) {
                    Value::Str(v) => v,
                    _ => String::new(),
                },
                _ => String::new(),
            };
        }

        if !s.cred.is_empty() {
            // A starting access token was supplied. Spend it: if it is
            // stale the API answers with an expiry status and the wrapper
            // refreshes it, which is the same path expiry takes anyway.
            return Ok(true);
        }
    }

    refresh_now(state).map(|_| true)
}

// A token past the life its refresh stated is replaced before it is sent.
// A failed refresh leaves it held for the API to judge, as a failed
// refresh on a refusal does.
fn renew(state: &Rc<RefCell<SecretsState>>) {
    let due = state.borrow().renewat.map_or(false, |at| Instant::now() >= at);
    if due {
        let _ = refresh_now(state);
    }
}


fn transport(
    state: &Rc<RefCell<SecretsState>>,
    ctx: &Rc<Context>,
    url: &str,
    fetchdef: &Value,
    inner: &FetcherFn,
) -> Result<Value, ProjectNameError> {
    if bare_of(ctx, url, fetchdef).is_some() {
        return inner(ctx, url, fetchdef);
    }
    let given = transfer_of(ctx).and_then(|transfer| transfer.borrow().names.clone());
    let own = given.unwrap_or_else(|| own_names(ctx));
    let (owned, alone, exchanging) = {
        let s = state.borrow();
        let owned = s.target.map_or(false, |i| owns(&s, &own, &s.schemes[i]));
        (owned, owned && s.lone && s.initerr.is_none(), s.exchange.is_some())
    };
    let register = |url: &str| {
        if let Some(rootctx) = state.borrow().rootctx.upgrade() {
            register_query(&rootctx, url, &Value::Noval);
        }
    };
    // A call that passes the client's one credential itself needs nothing
    // resolved or refreshed for it.
    if alone {
        register(url);
        return inner(ctx, url, fetchdef);
    }
    resolve(state)?;
    renew(state);

    let sent = place(state, &own, url, fetchdef);
    register(&sent);

    // A refusal of the call's own credential is not one of an expired token.
    if !exchanging || owned {
        return inner(ctx, &sent, fetchdef);
    }

    with_refresh(state, ctx, &sent, fetchdef, inner)
}

// prepare_auth runs before the chain is asked here, at the transport, so each
// scheme of the set whose credential the chain resolved, or the exchange holds,
// is placed again where prepare_auth places it, over what the caller set under
// a scheme's name and beside what the call passes. A signing scheme is the hmac
// feature's, which reads the resolved key itself.
fn place(state: &Rc<RefCell<SecretsState>>, own: &[String], url: &str, fetchdef: &Value) -> String {
    let (schemes, target, exchanging, cred, held, rootctx, on) = {
        let s = state.borrow();
        (s.schemes.clone(), s.target, s.exchange.is_some(), s.cred.clone(), s.held.clone(),
            s.rootctx.clone(), authon(&s))
    };
    if !on {
        return url.to_string();
    }

    let signing = rootctx
        .upgrade()
        .map_or(false, |ctx| Value::Bool(true) == feature_option(&ctx, "hmac", "active"));
    let mut tokens: Vec<(&Value, String)> = Vec::new();
    let mut lacking: Vec<Value> = Vec::new();
    for (i, scheme) in schemes.iter().enumerate() {
        let signs = "hmac" == text(scheme, "kind");
        if (signs && signing) || owns(&state.borrow(), own, scheme) {
            continue;
        }
        let token = if signs {
            String::new()
        } else if exchanging && Some(i) == target {
            cred.clone()
        } else if "basic" == text(scheme, "kind") {
            let slot = getp(scheme, "slot");
            let chained = ["user", "pass"].iter().any(|key| get_str(&slot, key).map_or(false, |id| held.contains_key(&id)));
            match (chained, rootctx.upgrade()) {
                (true, Some(ctx)) => match held_option(&ctx, get_str(&slot, "user").as_deref()) {
                    Value::Str(user) => user,
                    _ => String::new(),
                },
                _ => String::new(),
            }
        } else {
            slot_id(scheme, None).and_then(|id| held.get(&id).cloned()).unwrap_or_default()
        };
        if token.is_empty() {
            lacking.push(scheme.clone());
        } else {
            tokens.push((scheme, token));
        }
    }

    let mut sent = url.to_string();
    if let (false, Some(ctx)) = (tokens.is_empty(), rootctx.upgrade()) {
        for name in drop_caller(&ctx, &getp(fetchdef, "headers"), own, &lacking) {
            sent = requery(&sent, &name, None);
        }
    }
    for (scheme, token) in &tokens {
        sent = replace(state, &sent, fetchdef, scheme, token);
    }
    sent
}

// Whether a call passes a scheme's credential itself.
fn owns(s: &SecretsState, own: &[String], scheme: &Value) -> bool {
    s.rootctx.upgrade().map_or(false, |ctx| {
        scheme_names(&ctx, std::slice::from_ref(scheme), s.lone).iter().any(|name| own.contains(name))
    })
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

        // Another request may have refreshed a token while this one was in
        // flight: spend what is current rather than refresh again, which a
        // provider invalidating on issuance would break this retry with.
        let current = state.borrow().cred.clone();

        let token = if !current.is_empty() && current != used {
            current
        } else {
            match refresh_now(state) {
                Ok(token) => token,
                // The refresh failed: answer with the API's own refusal,
                // the more useful of the two.
                Err(_) => return out,
            }
        };

        *ctx.stream_in.borrow_mut() = None;
        // The transport opens a streamed body's plan afresh for each attempt.
        if ctx.plan.borrow().as_ref().is_some_and(|plan| !plan.replayable()) {
            return Err(body_spent(ctx, &out, "repeated with the new token"));
        }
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

// Where prepare_auth placed the credential the API refused, the target
// scheme's: a header, the query of the URL sent again, or the cookie.
fn reauth(state: &Rc<RefCell<SecretsState>>, url: &str, fetchdef: &Value, token: &str) -> String {
    let target = {
        let s = state.borrow();
        s.target.map(|i| s.schemes[i].clone())
    };
    match target {
        Some(scheme) => replace(state, url, fetchdef, &scheme, token),
        None => url.to_string(),
    }
}

// A scheme's credential where prepare_auth places it: a set of one scheme
// takes the client's auth.name and auth.prefix options. Answers the URL to send.
fn replace(state: &Rc<RefCell<SecretsState>>, url: &str, fetchdef: &Value, scheme: &Value, token: &str) -> String {
    let (lone, rootctx, cleancfg) = {
        let s = state.borrow();
        (s.lone, s.rootctx.clone(), s.cleancfg.clone())
    };

    let auth = getp(scheme, "auth");
    let credin = match get_str(&auth, "in") {
        Some(s) if "query" == s || "cookie" == s => s,
        _ => "header".to_string(),
    };
    let declared = match get_str(&auth, "name") {
        Some(s) if !s.is_empty() => s,
        _ => "Authorization".to_string(),
    };
    let name = match (lone, client_option(&rootctx, "auth.name")) {
        (true, Value::Str(s)) if !s.is_empty() => s,
        _ => declared,
    };

    if "query" == credin {
        return requery(url, &name, Some(token));
    }

    let headers = getp(fetchdef, "headers");
    if !matches!(headers, Value::Map(_)) {
        return url.to_string();
    }

    if "cookie" == credin {
        let mut cookies = sent_cookies(&headers, &[name.clone()]);
        cookies.push(format!("{}={}", name, token));
        set_cookies(&headers, &cookies);
        return url.to_string();
    }

    let name = name.to_ascii_lowercase();
    drop_headers(&headers, &[name.clone()]);

    let value = if "basic" == text(scheme, "kind") {
        pair(&rootctx, &cleancfg, scheme, token)
    } else {
        token.to_string()
    };

    let prefix = if lone { client_option(&rootctx, "auth.prefix") } else { getp(&auth, "prefix") };
    let prefix = match prefix {
        Value::Str(s) => s,
        _ => String::new(),
    };

    // Empty prefix (a raw apiKey credential) must not add a leading space.
    if prefix.is_empty() {
        setp(&headers, &name, Value::str(value));
    } else {
        setp(&headers, &name, Value::str(format!("{} {}", prefix, value)));
    }
    url.to_string()
}

// The URL with the credential's pair in its query, as make_url writes one:
// the token in place of the first pair of that name, any repeat dropped, and
// appended when absent. No token leaves no pair of that name, and no `?`
// before nothing.
fn requery(url: &str, name: &str, token: Option<&str>) -> String {
    let key = vs::esc_url(&Value::str(name));
    let (base, query, fragment) = part_url(url);
    let mut fresh = token.map(|t| format!("{}={}", key, vs::esc_url(&Value::str(t))));
    let mut kept: Vec<String> = Vec::new();
    for pair in query.strip_prefix('?').filter(|q| !q.is_empty()).into_iter().flat_map(|q| q.split('&')) {
        if key != pair.split('=').next().unwrap_or("") {
            kept.push(pair.to_string());
        } else if let Some(fresh) = fresh.take() {
            kept.push(fresh);
        }
    }
    kept.extend(fresh);
    format!("{}{}{}{}", base, if kept.is_empty() { "" } else { "?" }, kept.join("&"), fragment)
}

// Under Basic the token is the user half: prepare_auth's pair.
fn pair(rootctx: &Weak<Context>, cleancfg: &Value, scheme: &Value, token: &str) -> String {
    let pass = match rootctx.upgrade().map(|ctx| held_option(&ctx, get_str(&getp(scheme, "slot"), "pass").as_deref())) {
        Some(Value::Str(s)) => s,
        _ => String::new(),
    };
    let pair = crate::utility::clean::base64_encode(format!("{}:{}", token, pass).as_bytes());
    register(cleancfg, &pair);
    pair
}


fn refresh_now(state: &Rc<RefCell<SecretsState>>) -> Result<String, ProjectNameError> {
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

    let token = refresh_once(state)?;
    state.borrow_mut().cred = token.clone();
    register(&state.borrow().cleancfg, &token);

    Ok(token)
}

// A resolved or refreshed value arrives under no option key the intake
// registration saw; the registry is the client's own, Rc-shared.
fn register(cleancfg: &Value, value: &str) {
    crate::utility::clean::clean_add_cfg(cleancfg, value);
}

fn refresh_once(state: &Rc<RefCell<SecretsState>>) -> Result<String, ProjectNameError> {
    let (refresh, exchange, secretname, refreshname, clientnames, rootctx, clientid, clientsecret, cleancfg, slot) = {
        let s = state.borrow();
        let target = s.target.map_or(Value::Noval, |i| s.schemes[i].clone());
        (
            s.refresh.clone(),
            s.exchange.clone(),
            s.secretname.clone(),
            s.refreshname.clone(),
            s.clientnames.clone(),
            s.rootctx.upgrade(),
            s.clientid.clone(),
            s.clientsecret.clone(),
            s.cleancfg.clone(),
            if "secrets" == text(&target, "feature") { getp(&target, "slot") } else { Value::Noval },
        )
    };

    let x = match exchange {
        Some(x) => x,
        None => return Err(fail("secrets: no exchange configured")),
    };

    let client = GRANT_CLIENT == x.grant;

    // Each named by the option the caller sets it with.
    let at = |key: &str, slotkey: &str| match get_str(&slot, slotkey) {
        Some(id) if entry(&id).is_some() => path(&id),
        _ => feature_path("secrets", key),
    };
    if client {
        for (held, name, at) in [
            (&clientid, &clientnames.0, at("exchange.clientid", "id")),
            (&clientsecret, &clientnames.1, at("exchange.clientsecret", "secret")),
        ] {
            if held.is_empty() {
                return Err(fail(&format!(
                    "secrets: no client credentials: the provider chain has no '{}', \
                     and {} is unset",
                    name, at
                )));
            }
        }
    } else if refresh.is_empty() {
        let or = if !secretname.is_empty() && secretname != refreshname {
            format!("' or '{}", secretname)
        } else {
            String::new()
        };
        return Err(fail(&format!(
            "secrets: no refresh token: the provider chain has no '{}{}', \
             and {} is unset",
            refreshname, or, at("exchange.refresh", "refresh")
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
                &jo(vec![(x.request.as_str(), Value::str(refresh.as_str()))]),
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

    // The endpoint may refuse the token sent from now on, or revoke both.
    let next = if client { None } else { reissued(&x, &body) };
    if let Some(next) = next {
        register(&cleancfg, &next);
        let mut s = state.borrow_mut();
        if refresh == s.refresh {
            s.refresh = next;
        }
    }
    state.borrow_mut().renewat = expiry(&getp(&body, "expires_in"));

    Ok(token)
}

// The refresh token an answer gives in place of the one sent, by the name that
// one had, else `refresh_token`. An exchange can also send a key or a password,
// which it is asked with again whatever the answer holds.
fn reissued(x: &SecretsExchange, body: &Value) -> Option<String> {
    if !x.request.to_ascii_lowercase().contains("refresh") {
        return None;
    }
    [x.request.as_str(), "refresh_token"]
        .into_iter()
        .filter(|name| x.response != *name)
        .filter_map(|name| get_str(body, name))
        .find(|value| !value.is_empty())
}

// Renewed a minute early, as sekreto renews its own tokens, and never within
// a second of the refresh. No expires_in sets no expiry.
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


fn text(val: &Value, key: &str) -> String {
    get_str(val, key).unwrap_or_default()
}

fn list(val: &Value, key: &str) -> Vec<Value> {
    match getp(val, key) {
        Value::List(items) => items.borrow().clone(),
        _ => Vec::new(),
    }
}
