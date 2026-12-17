
#![allow(dead_code)]

use std::cell::RefCell;
use std::path::PathBuf;
use std::rc::Rc;

use RUSTCRATE::core::helpers::{
    get_bool, get_str, getp, jo, json_thunk, now_ms, setp, to_int, to_map,
};
use RUSTCRATE::core::schema::OPTION;
use RUSTCRATE::utility::voxgigstruct as vs;
use RUSTCRATE::{
    json_parse, test_sdk, Context, CtxSpec, FeatureRef, FetcherFn, Operation, OutVal,
    ProjectNameError, ProjectNameSDK, Response, SdkResult, Spec, Utility, Value,
};

pub const NULLMARK: &str = "__NULL__";
pub const UNDEFMARK: &str = "__UNDEF__";
pub const EXISTSMARK: &str = "__EXISTS__";

// ---- files ----------------------------------------------------------------

pub fn manifest_dir() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

pub fn read_json(path: &PathBuf) -> Value {
    let txt = std::fs::read_to_string(path)
        .unwrap_or_else(|e| panic!("failed to read {:?}: {}", path, e));
    json_parse(&txt).unwrap_or_else(|e| panic!("failed to parse {:?}: {}", path, e))
}

pub fn load_test_spec() -> Value {
    let mut p = manifest_dir();
    p.push("SDKREL");
    p.push(".sdk");
    p.push("test");
    p.push("test.json");
    read_json(&p)
}

pub fn get_spec(spec: &Value, keys: &[&str]) -> Value {
    let mut cur = spec.clone();
    for key in keys {
        cur = getp(&cur, key);
    }
    match cur {
        Value::Map(m) => Value::Map(m),
        _ => Value::Noval,
    }
}

// ---- sdk-test-control.json --------------------------------------------------

pub fn load_test_control() -> Value {
    let mut p = manifest_dir();
    p.push("tests");
    p.push("sdk-test-control.json");
    match std::fs::read_to_string(&p) {
        Ok(txt) => json_parse(&txt).unwrap_or(Value::empty_map()),
        Err(_) => Value::empty_map(),
    }
}

/// Check sdk-test-control.json for a skip entry: (skip, reason).
pub fn is_control_skipped(kind: &str, name: &str, mode: &str) -> (bool, String) {
    let ctrl = load_test_control();
    let items = match get_spec(&ctrl, &["test", "skip", mode]) {
        Value::Map(_) => getp(&get_spec(&ctrl, &["test", "skip", mode]), kind),
        _ => Value::Noval,
    };
    if let Value::List(l) = items {
        for item in l.borrow().iter() {
            let reason = get_str(item, "reason").unwrap_or_default();
            if kind == "direct" {
                if get_str(item, "test").as_deref() == Some(name) {
                    return (true, reason);
                }
            }
            if kind == "entityOp" {
                let ent = get_str(item, "entity").unwrap_or_default();
                let op = get_str(item, "op").unwrap_or_default();
                if format!("{}.{}", ent, op) == name {
                    return (true, reason);
                }
            }
        }
    }
    (false, String::new())
}

pub const LIVE_RESERVED: [&str; 6] =
    ["base", "prefix", "suffix", "server", "apikey", "secret"];

pub fn live_client_options() -> Value {
    let ctrl = load_test_control();
    let out = Value::empty_map();
    if let Value::Map(m) = get_spec(&ctrl, &["test", "client", "options"]) {
        for (k, v) in m.borrow().iter() {
            if !LIVE_RESERVED.contains(&k.as_str()) {
                setp(&out, k, v.clone());
            }
        }
    }
    out
}

/// Configured per-test live delay in ms; default 500.
pub fn live_delay_ms() -> i64 {
    let ctrl = load_test_control();
    match getp(&get_spec(&ctrl, &["test", "live"]), "delayMs") {
        Value::Num(n) if n >= 0.0 => n as i64,
        _ => 500,
    }
}

// ---- env ---------------------------------------------------------------------

/// Load the project's .env.local (KEY=VALUE lines) into the process env, once per call.
pub fn load_env_local() {
    let mut p = manifest_dir();
    p.push("SDKREL");
    p.push(".env.local");
    let data = match std::fs::read_to_string(&p) {
        Ok(d) => d,
        Err(_) => return,
    };
    for line in data.lines() {
        let line = line.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        if let Some((key, val)) = line.split_once('=') {
            std::env::set_var(key.trim(), val.trim());
        }
    }
}

/// env_override (mirrors go): when PROJECTENV_TEST_LIVE or
/// PROJECTENV_TEST_OVERRIDE is TRUE, environment variables replace the
/// defaults in `m` (JSON-shaped values are parsed).
pub fn env_override(m: Value) -> Value {
    let live = std::env::var("PROJECTENV_TEST_LIVE").unwrap_or_default() == "TRUE";
    let over = std::env::var("PROJECTENV_TEST_OVERRIDE").unwrap_or_default() == "TRUE";

    if live || over {
        if let Value::Map(mm) = &m {
            let keys: Vec<String> = mm.borrow().iter().map(|(k, _)| k.clone()).collect();
            for key in keys {
                if let Ok(envval) = std::env::var(&key) {
                    let envval = envval.trim().to_string();
                    if envval.is_empty() {
                        continue;
                    }
                    if envval.starts_with('{') {
                        if let Ok(parsed) = json_parse(&envval) {
                            setp(&m, &key, parsed);
                            continue;
                        }
                    }
                    setp(&m, &key, Value::str(envval));
                }
            }
        }
    }

    if let Ok(explain) = std::env::var("PROJECTENV_TEST_EXPLAIN") {
        if !explain.is_empty() {
            setp(&m, "PROJECTENV_TEST_EXPLAIN", Value::str(explain));
        }
    }

    m
}

// ---- entity test setup ---------------------------------------------------------

pub struct EntityTestSetup {
    pub client: Rc<ProjectNameSDK>,
    pub data: Value,
    pub idmap: Value,
    pub env: Value,
    pub explain: bool,
    pub live: bool,
    pub synthetic_only: bool,
    pub now: i64,
}

// A live check that did not pass, as main.kit.test.live.strict decides:
// strict panics; lenient prints the reason and the caller returns, which
// is as near a skip as a Rust test comes.
pub fn live_miss(strict: bool, reason: &str) {
    if strict {
        panic!("{}", reason);
    }
    eprintln!("skip: {}", reason);
}

// A live response that succeeded: no error, ok, and a 2xx status.
pub fn live_ok(result: &Value) -> bool {
    let err = getp(result, "err");
    (err.is_noval() || err.is_null())
        && getp(result, "ok") == Value::Bool(true)
        && (200..300).contains(&to_int(&getp(result, "status")))
}

// An account holding no record for the test to read skips either way.
pub fn live_empty(reason: &str) {
    eprintln!("skip: {}", reason);
}

// A live list response's records: the body, or the first list an envelope
// holds.
pub fn live_list(data: &Value) -> Option<Value> {
    if let Value::List(_) = data {
        return Some(data.clone());
    }
    if let Value::Map(_) = data {
        for key in vs::keysof_vec(data) {
            let value = getp(data, &key);
            if let Value::List(_) = value {
                return Some(value);
            }
        }
    }
    None
}

// A live response for a message: the SDK's error, or else its status and
// content type, never its body.
pub fn live_describe(result: &Value) -> String {
    let err = getp(result, "err");
    if !err.is_noval() && !err.is_null() {
        return vs::stringify(&err, None, false);
    }
    let mut out = format!("HTTP {}", vs::stringify(&getp(result, "status"), None, false));
    let headers = getp(result, "headers");
    for key in vs::keysof_vec(&headers) {
        if key.eq_ignore_ascii_case("content-type") {
            let ctype = vs::stringify(&getp(&headers, &key), None, false);
            out.push(' ');
            out.push_str(ctype.split(';').next().unwrap_or("").trim());
        }
    }
    out
}

// The record a create-less flow reads live: the first its list returns, put
// where the flow reads the fixture's existing records, a record with no
// identity taking the fallback. False once the test is settled.
pub fn live_existing(
    data: &Value,
    strict: bool,
    name: &str,
    field: &str,
    fallback: Value,
    list: impl FnOnce() -> Result<Value, ProjectNameError>,
) -> bool {
    let found = match list() {
        Ok(found) => found,
        Err(err) => {
            live_miss(strict, &format!("Live list discovery failed: {}", err));
            return false;
        }
    };
    if !matches!(found, Value::List(_)) {
        live_miss(strict, "Live list discovery returned no list");
        return false;
    }
    let mut record = vs::get_elem(&found, &Value::Num(0.0), Value::Noval);
    if record.is_noval() {
        live_empty(&format!("The account has no {} record to load", name));
        return false;
    }
    let is_map = matches!(record, Value::Map(_));
    let held = if is_map { getp(&record, field) } else { Value::Noval };
    if held.is_noval() || held.is_null() {
        if fallback.is_noval() || fallback.is_null() {
            live_miss(strict, &format!(
                "Live entity test blocked: the listed {} record has no {}, \
                 and neither *_ENTID nor the load route's example gives one",
                name, field
            ));
            return false;
        }
        let filled = Value::empty_map();
        if is_map {
            for key in vs::keysof_vec(&record) {
                setp(&filled, &key, getp(&record, &key));
            }
        }
        setp(&filled, field, fallback);
        record = filled;
    }
    let mut existing = getp(data, "existing");
    if !matches!(existing, Value::Map(_)) {
        existing = Value::empty_map();
        setp(data, "existing", existing.clone());
    }
    setp(&existing, name, jo(vec![("live01", record)]));
    true
}

// Identities compared by their string forms: a route parameter's value
// is a string where the record may hold a number.
pub fn live_same_id(a: &Value, b: &Value) -> bool {
    let absent = |v: &Value| v.is_noval() || v.is_null();
    if absent(a) || absent(b) {
        return absent(a) && absent(b);
    }
    live_id_str(a) == live_id_str(b)
}

fn live_id_str(v: &Value) -> String {
    match v {
        Value::Str(s) => s.clone(),
        Value::Num(n) if n.is_finite() && 0.0 == n.fract() && n.abs() < 9.0e15 => format!("{}", *n as i64),
        _ => vs::stringify(v, None, false),
    }
}

// Sleeps test.live.delayMs before a live request.
pub fn live_pace() {
    let ms = live_delay_ms();
    if ms > 0 {
        std::thread::sleep(std::time::Duration::from_millis(ms as u64));
    }
}

// In a lenient live run a panicking check is reported and the test returns,
// observing the live API rather than failing on it.
pub fn live_observe(err: Box<dyn std::any::Any + Send>, live: bool, strict: bool) {
    if strict || !live {
        std::panic::resume_unwind(err);
    }
    let reason = err
        .downcast_ref::<String>()
        .cloned()
        .or_else(|| err.downcast_ref::<&str>().map(|s| s.to_string()))
        .unwrap_or_default();
    eprintln!("skip: live run, main.kit.test.live.strict is false: {}", reason);
}

/// Extract data maps from a list result (rust list results already carry
/// plain data maps).
pub fn entity_list_to_data(list: &Value) -> Value {
    match list {
        Value::List(_) => list.clone(),
        _ => Value::empty_list(),
    }
}

// ---- normalisation + matching ---------------------------------------------------

/// JSON-normalise a Value: functions become Null (like JSON.stringify).
pub fn json_normalize(v: &Value) -> Value {
    match v {
        Value::Func(_) => Value::Null,
        Value::List(l) => Value::list(l.borrow().iter().map(json_normalize).collect()),
        Value::Map(m) => {
            let out = Value::empty_map();
            for (k, x) in m.borrow().iter() {
                setp(&out, k, json_normalize(x));
            }
            out
        }
        other => other.clone(),
    }
}


// ---- ctx construction from JSON test entries --------------------------------------

/// makeCtxFromMap: create a Context from a JSON test entry's ctx or args map.
pub fn make_ctx_from_map(
    ctxmap: &Value,
    client: &Rc<ProjectNameSDK>,
    utility: &Rc<Utility>,
) -> Rc<Context> {
    make_ctx_with(ctxmap, client, utility, None)
}

/// As make_ctx_from_map, with these options in place of the entry's.
pub fn make_ctx_with(
    ctxmap: &Value,
    client: &Rc<ProjectNameSDK>,
    utility: &Rc<Utility>,
    options: Option<Value>,
) -> Rc<Context> {
    let ctxmap = match ctxmap {
        Value::Map(m) => Value::Map(m.clone()),
        _ => Value::empty_map(),
    };

    let ctrl = match to_map(&getp(&ctxmap, "ctrl")) {
        Value::Map(m) => Some(Value::Map(m)),
        _ => None,
    };

    let ctx = Context::new(
        CtxSpec {
            opname: get_str(&ctxmap, "opname"),
            ctrl,
            data: Some(getp(&ctxmap, "data")),
            reqdata: Some(getp(&ctxmap, "reqdata")),
            mtch: Some(getp(&ctxmap, "match")),
            reqmatch: Some(getp(&ctxmap, "reqmatch")),
            options: options.or_else(|| match getp(&ctxmap, "options") {
                Value::Map(m) => Some(at_path(&Value::Map(m))),
                _ => Some(client.options_map()),
            }),
            config: match getp(&ctxmap, "config") {
                Value::Map(m) => Some(Value::Map(m)),
                _ => None,
            },
            point: match getp(&ctxmap, "point") {
                Value::Map(m) => Some(Value::Map(m)),
                _ => None,
            },
            client: Some(client.clone()),
            utility: Some(utility.clone()),
            ..Default::default()
        },
        None,
    );

    // A context starts with no step output; a case may set some, such as the auth step's mark.
    if let Value::Map(out) = getp(&ctxmap, "out") {
        for (key, val) in out.borrow().iter() {
            ctx.out_set(key, OutVal::Val(val.clone()));
        }
    }

    // Handle spec from JSON map.
    if let Value::Map(_) = getp(&ctxmap, "spec") {
        *ctx.spec.borrow_mut() = Some(Rc::new(RefCell::new(Spec::new(&getp(
            &ctxmap, "spec",
        )))));
    }

    // Handle result from JSON map.
    if let Value::Map(_) = getp(&ctxmap, "result") {
        let res_map = getp(&ctxmap, "result");
        let result = Rc::new(RefCell::new(SdkResult::new(&res_map)));
        if let Value::Map(_) = getp(&res_map, "err") {
            if let Some(msg) = get_str(&getp(&res_map, "err"), "message") {
                result.borrow_mut().err = Some(ProjectNameError::new("", &msg));
            }
        }
        *ctx.result.borrow_mut() = Some(result);
    }

    // Handle response from JSON map.
    if let Value::Map(_) = getp(&ctxmap, "response") {
        let resp_map = getp(&ctxmap, "response");
        let response = Rc::new(RefCell::new(Response::new(&resp_map)));
        let body = getp(&resp_map, "body");
        if !body.is_noval() && !body.is_null() {
            response.borrow_mut().json = json_thunk(body);
        }
        if let Value::Map(hm) = getp(&resp_map, "headers") {
            let lower = Value::empty_map();
            for (k, v) in hm.borrow().iter() {
                setp(&lower, &k.to_lowercase(), v.clone());
            }
            response.borrow_mut().headers = lower;
        }
        *ctx.response.borrow_mut() = Some(response);
    }

    ctx
}

/// An error from a JSON map like {"message": "...", "code": "..."}.
pub fn err_from_map(m: &Value) -> Option<ProjectNameError> {
    let msg = get_str(m, "message").unwrap_or_default();
    if msg.is_empty() {
        return None;
    }
    let code = get_str(m, "code").unwrap_or_default();
    Some(ProjectNameError::new(&code, &msg))
}

// ---- options --------------------------------------------------------------

// Each option the model sets elsewhere than the generator: from where, to
// where, deepest first.
fn moves(to_path: bool) -> Vec<(String, String)> {
    let mut moves: Vec<(String, String)> = OPTION
        .iter()
        .filter_map(|entry| entry.home.map(|home| (home, entry.path)))
        .map(|(home, path)| if to_path { (home, path) } else { (path, home) })
        .map(|(from, to)| (from.to_string(), to.to_string()))
        .collect();
    moves.sort_by_key(|(from, _)| std::cmp::Reverse(from.matches('.').count()));
    moves
}

/// Options a test writes at the generator's paths, at this SDK's model paths.
pub fn at_path(opts: &Value) -> Value {
    moved(opts, &moves(true))
}

/// Options this SDK hands back, where the generator sets them.
pub fn at_home(opts: &Value) -> Value {
    moved(opts, &moves(false))
}

/// Where this SDK's model sets what the generator sets at a path.
pub fn path_of(path: &str) -> String {
    renamed(path, &moves(true))
}

pub fn home_of(path: &str) -> String {
    renamed(path, &moves(false))
}

fn renamed(path: &str, moves: &[(String, String)]) -> String {
    let mut found: Option<&(String, String)> = None;
    for pair in moves {
        let (from, _) = pair;
        if (path == from || path.starts_with(&format!("{}.", from)))
            && found.map_or(true, |(longest, _)| from.len() > longest.len())
        {
            found = Some(pair);
        }
    }
    match found {
        Some((from, to)) => format!("{}{}", to, &path[from.len()..]),
        None => path.to_string(),
    }
}

fn named(item: &Value) -> Option<String> {
    match getp(item, "name") {
        Value::Str(name) => Some(name),
        _ => None,
    }
}

// Deepest first, each value leaves the maps it emptied and merges into a map
// already at its new path. A feature list is moved as the map it names.
fn moved(opts: &Value, moves: &[(String, String)]) -> Value {
    if moves.is_empty() || !matches!(opts, Value::Map(_)) {
        return opts.clone();
    }
    let out = vs::clone(opts);
    let flist = match getp(&out, "feature") {
        Value::List(list) => Some(list.borrow().clone()),
        _ => None,
    };
    if let Some(list) = &flist {
        let fmap = Value::empty_map();
        for item in list {
            if let Some(name) = named(item) {
                let rest = vs::clone(item);
                vs::del_prop(rest.clone(), &Value::str("name"));
                setp(&fmap, &name, rest);
            }
        }
        setp(&out, "feature", fmap);
    }
    for (from, to) in moves {
        if let Some(val) = take(&out, from) {
            put(&out, to, val);
        }
    }
    if let Some(list) = flist {
        let fmap = to_map(&getp(&out, "feature"));
        let held = |name: &str| {
            let item = jo(vec![("name", Value::str(name))]);
            if let Value::Map(given) = getp(&fmap, name) {
                for (key, val) in given.borrow().iter() {
                    setp(&item, key, val.clone());
                }
            }
            item
        };
        let listed: Vec<String> = list.iter().filter_map(named).collect();
        let mut items: Vec<Value> =
            list.iter().map(|item| named(item).map_or_else(|| item.clone(), |name| held(&name))).collect();
        if let Value::Map(rest) = &fmap {
            let mut rest: Vec<String> = rest.borrow().keys().filter(|name| !listed.contains(name)).cloned().collect();
            rest.sort();
            items.extend(rest.iter().map(|name| held(name)));
        }
        setp(&out, "feature", Value::list(items));
    }
    out
}

// The value at a path, removed with every map that held only it; null is a value.
fn take(node: &Value, path: &str) -> Option<Value> {
    let keys: Vec<&str> = path.split('.').collect();
    let mut chain = vec![node.clone()];
    for key in &keys[..keys.len() - 1] {
        match chain.last().and_then(|at| at.as_map().and_then(|map| map.borrow().get(key).cloned())) {
            Some(next @ Value::Map(_)) => chain.push(next),
            _ => return None,
        }
    }
    let last = keys[keys.len() - 1];
    let val = chain.last()?.as_map()?.borrow_mut().shift_remove(last)?;
    for i in (1..chain.len()).rev() {
        if !chain[i].as_map().is_some_and(|map| map.borrow().is_empty()) {
            break;
        }
        if let Some(parent) = chain[i - 1].as_map() {
            parent.borrow_mut().shift_remove(keys[i - 1]);
        }
    }
    Some(val)
}

fn put(node: &Value, path: &str, val: Value) {
    let keys: Vec<&str> = path.split('.').collect();
    let mut node = node.clone();
    for key in &keys[..keys.len() - 1] {
        node = match getp(&node, key) {
            next @ Value::Map(_) => next,
            _ => {
                let next = Value::empty_map();
                setp(&node, key, next.clone());
                next
            }
        };
    }
    let last = keys[keys.len() - 1];
    let val = match (getp(&node, last), &val) {
        (Value::Map(here), Value::Map(given)) => {
            let merged = Value::empty_map();
            for (key, v) in given.borrow().iter().chain(here.borrow().iter()) {
                setp(&merged, key, v.clone());
            }
            merged
        }
        _ => val,
    };
    setp(&node, last, val);
}

// ---- auth -----------------------------------------------------------------

// Whether a client of these options would sign: its scheme is one the hmac
// feature signs with.
pub fn signs(opts: &Value) -> bool {
    let scope = Value::empty_map();
    for key in ["auth", "server", "base"] {
        let val = vs::lookup(opts, &Value::str(key));
        if !val.is_noval() {
            setp(&scope, key, val);
        }
    }
    let held = at_home(&test_sdk(Value::Noval, at_path(&scope)).options_map());
    let name = get_str(&getp(&held, "auth"), "scheme");
    let schemes = match getp(&RUSTCRATE::make_config(), "schemes") {
        Value::List(l) => l.borrow().clone(),
        _ => Vec::new(),
    };
    let chosen = schemes.iter().find(|s| name.is_some() && get_str(s, "name") == name);
    chosen.map_or(false, |s| Some("hmac".to_string()) == get_str(s, "kind"))
}

// A test of where the credential goes needs a scheme that places one. Where a
// client of these options would sign, they are pinned to the first declared
// scheme placing a key where the primary does; None where there is none.
pub const UNKEYED: &str = "a client of these options signs, and this SDK declares no scheme \
    placing a credential where its primary does";

pub fn keyed(opts: Value) -> Option<Value> {
    let given = match opts {
        Value::Map(_) => vs::clone(&opts),
        _ => Value::empty_map(),
    };
    if !signs(&given) {
        return Some(given);
    }
    let config = RUSTCRATE::make_config();
    let schemes = match getp(&config, "schemes") {
        Value::List(l) => l.borrow().clone(),
        _ => Vec::new(),
    };
    let signing = |s: &Value| Some("hmac".to_string()) == get_str(s, "kind");
    let placement = |auth: &Value| {
        get_str(auth, "in").filter(|s| !s.is_empty()).unwrap_or_else(|| "header".to_string())
    };
    let primary = placement(&getp(&at_home(&getp(&config, "options")), "auth"));
    let placing = schemes.iter().find(|s| !signing(s) && placement(&getp(s, "auth")) == primary)?;
    let auth = match getp(&given, "auth") {
        Value::Map(_) => getp(&given, "auth"),
        _ => Value::empty_map(),
    };
    setp(&auth, "scheme", getp(placing, "name"));
    setp(&given, "auth", auth);
    Some(given)
}

// A client that would sign is refused while the signer is off, so where this
// SDK carries the signer these options switch it on, as a caller would.
pub fn signed(opts: Value) -> Value {
    let given = match opts {
        Value::Map(_) => vs::clone(&opts),
        _ => Value::empty_map(),
    };
    if !fh_has_feature("hmac") || !signs(&given) {
        return given;
    }
    let feature = match getp(&given, "feature") {
        Value::Map(_) => getp(&given, "feature"),
        _ => Value::empty_map(),
    };
    let hmac = match getp(&feature, "hmac") {
        Value::Map(_) => getp(&feature, "hmac"),
        _ => Value::empty_map(),
    };
    setp(&hmac, "active", Value::Bool(true));
    setp(&feature, "hmac", hmac);
    setp(&given, "feature", feature);
    given
}

// ---- fh harness (mirrors go feature_test.go) ---------------------------------------

/// fh_has_feature: true when this SDK was generated with the named feature.
pub fn fh_has_feature(name: &str) -> bool {
    let config = RUSTCRATE::make_config();
    let fm = getp(&config, "feature");
    matches!(getp(&fm, name), Value::Map(_))
}

/// fh_present: skip-guard twin of go's fhSkipWithout — returns false (and
/// logs) when any named feature is absent from this SDK.
pub fn fh_present(names: &[&str]) -> bool {
    for name in names {
        if !fh_has_feature(name) {
            eprintln!("skip: feature not present in this SDK: {}", name);
            return false;
        }
    }
    true
}

/// fhClock: a deterministic virtual clock. now() advances only when
/// sleep(ms) is called, so timing-based features can be asserted without
/// real delays. Exposed as Value::Func injectables.
pub struct FhClock {
    pub t: Rc<RefCell<i64>>,
}

impl FhClock {
    pub fn new() -> FhClock {
        FhClock {
            t: Rc::new(RefCell::new(0)),
        }
    }

    pub fn now_fn(&self) -> Value {
        let t = self.t.clone();
        Value::func(move |_i, _v, _r, _s| Value::Num(*t.borrow() as f64))
    }

    pub fn sleep_fn(&self) -> Value {
        let t = self.t.clone();
        Value::func(move |_i, v, _r, _s| {
            if let Value::Num(ms) = v {
                *t.borrow_mut() += *ms as i64;
            }
            Value::Noval
        })
    }

    pub fn t(&self) -> i64 {
        *self.t.borrow()
    }

    pub fn advance(&self, ms: i64) {
        *self.t.borrow_mut() += ms;
    }
}

/// fh_response: a transport-shaped response the pipeline understands.
pub fn fh_response(status: i64, data: Value, headers: Value) -> Value {
    let h = Value::empty_map();
    if let Value::Map(hm) = &headers {
        for (k, v) in hm.borrow().iter() {
            setp(&h, &k.to_lowercase(), v.clone());
        }
    }
    let status_text = if status >= 400 { "ERR" } else { "OK" };
    jo(vec![
        ("status", Value::Num(status as f64)),
        ("statusText", Value::str(status_text)),
        ("body", Value::str("not-used")),
        ("json", json_thunk(data)),
        ("headers", h),
    ])
}

/// A mock transport recording every call, replying via an optional reply
/// closure (default: 200 with a call counter). Returns (fetcher, calls).
pub type FhReply = Rc<dyn Fn(i64, &Value) -> Result<Value, ProjectNameError>>;

pub fn fh_recorder(reply: Option<FhReply>) -> (FetcherFn, Rc<RefCell<Vec<Value>>>) {
    let calls: Rc<RefCell<Vec<Value>>> = Rc::new(RefCell::new(Vec::new()));
    let c = calls.clone();
    let fetch: FetcherFn = Rc::new(move |_ctx, url, fetchdef| {
        c.borrow_mut().push(jo(vec![
            ("url", Value::str(url)),
            ("fetchdef", fetchdef.clone()),
        ]));
        let n = c.borrow().len() as i64;
        match &reply {
            Some(r) => r(n, fetchdef),
            None => Ok(fh_response(
                200,
                jo(vec![
                    ("ok", Value::Bool(true)),
                    ("n", Value::Num(n as f64)),
                ]),
                Value::Noval,
            )),
        }
    });
    (fetch, calls)
}

pub fn rec_call(calls: &Rc<RefCell<Vec<Value>>>, i: usize) -> Value {
    calls.borrow().get(i).cloned().unwrap_or(Value::Noval)
}

pub fn rec_headers(calls: &Rc<RefCell<Vec<Value>>>, i: usize) -> Value {
    getp(&getp(&rec_call(calls, i), "fetchdef"), "headers")
}

pub fn rec_fetchdef(calls: &Rc<RefCell<Vec<Value>>>, i: usize) -> Value {
    getp(&rec_call(calls, i), "fetchdef")
}

pub fn rec_url(calls: &Rc<RefCell<Vec<Value>>>, i: usize) -> String {
    get_str(&rec_call(calls, i), "url").unwrap_or_default()
}

/// fhHarness: features (in init order) wired to a mock transport and a
/// mini operation pipeline.
pub struct FhHarness {
    pub client: Rc<ProjectNameSDK>,
    pub utility: Rc<Utility>,
    pub rootctx: Rc<Context>,
    pub base: String,
}

/// fh_make: a real (test-mode) client, an isolated utility whose fetcher is
/// the mock server, and the requested features initialised against it.
/// Fires PostConstruct once wiring is complete.
pub fn fh_make(server: Option<FetcherFn>, features: Vec<(FeatureRef, Value)>) -> FhHarness {
    let client = test_sdk(Value::Noval, Value::Noval);
    client.features.borrow_mut().clear();

    let utility = client.get_utility();
    let server = match server {
        Some(s) => s,
        None => fh_recorder(None).0,
    };
    *utility.fetcher.borrow_mut() = server;

    let rootctx = utility.make_context(
        CtxSpec {
            client: Some(client.clone()),
            utility: Some(utility.clone()),
            ..Default::default()
        },
        Some(&client.get_root_ctx()),
    );

    for (f, options) in features {
        let fopts = jo(vec![("active", Value::Bool(true))]);
        if let Value::Map(m) = &options {
            for (k, v) in m.borrow().iter() {
                setp(&fopts, k, v.clone());
            }
        }
        f.borrow_mut().init(&rootctx, &fopts);
        client.features.borrow_mut().push(f);
    }

    utility.feature_hook(&rootctx, "PostConstruct");

    FhHarness {
        client,
        utility,
        rootctx,
        base: "http://api.test".to_string(),
    }
}

pub struct FhOpSpec {
    pub entity: String,
    pub op: String,
    pub method: String,
    pub path: String,
    pub query: Value,
    pub headers: Value,
    pub body: Value,
    pub ctrl: Value,
    pub reqmatch: Value,
    pub reqdata: Value,
    // A streamed body, and the values lifted out of the data, as the
    // pipeline would have left them.
    pub plan: Option<Rc<RUSTCRATE::utility::binary::BodyPlan>>,
    pub sources: Option<Vec<(String, RUSTCRATE::utility::binary::Lifted)>>,
}

impl Default for FhOpSpec {
    fn default() -> FhOpSpec {
        FhOpSpec {
            entity: String::new(),
            op: String::new(),
            method: String::new(),
            path: String::new(),
            query: Value::Noval,
            headers: Value::Noval,
            body: Value::Noval,
            ctrl: Value::Noval,
            reqmatch: Value::Noval,
            reqdata: Value::Noval,
            plan: None,
            sources: None,
        }
    }
}

pub struct FhOpResult {
    pub ok: bool,
    pub data: Value,
    pub err: Option<ProjectNameError>,
    pub result: Option<Rc<RefCell<SdkResult>>>,
    pub ctx: Rc<Context>,
}

// Which request argument an operation reads, as the generated Context decides.
pub fn fh_op_input(op: &str) -> &'static str {
    match op {
        "create" | "update" | "patch" => "data",
        _ => "match",
    }
}

pub fn fh_default_method(op: &str) -> &'static str {
    match op {
        "create" => "POST",
        "update" | "patch" => "PATCH",
        "remove" => "DELETE",
        _ => "GET",
    }
}

pub fn fh_build_url(spec: &Rc<RefCell<Spec>>) -> String {
    let (base, path, query) = {
        let s = spec.borrow();
        (s.base.clone(), s.path.clone(), s.query.clone())
    };
    let mut keys: Vec<String> = Vec::new();
    if let Value::Map(qm) = &query {
        for (k, v) in qm.borrow().iter() {
            if !v.is_noval() && !v.is_null() {
                keys.push(k.clone());
            }
        }
    }
    keys.sort();
    let mut qs = String::new();
    for k in keys {
        if !qs.is_empty() {
            qs.push('&');
        }
        let v = getp(&query, &k);
        qs.push_str(&format!(
            "{}={}",
            vs::esc_url(&Value::str(k.clone())),
            vs::esc_url(&Value::str(vs::stringify(&v, None, false)))
        ));
    }
    let mut url = format!("{}{}", base, path);
    if !qs.is_empty() {
        url.push('?');
        url.push_str(&qs);
    }
    url
}

fn fh_populate_result(ctx: &Rc<Context>, fetched: &Result<Value, ProjectNameError>) {
    let result = Rc::new(RefCell::new(SdkResult::new(&Value::empty_map())));
    *ctx.result.borrow_mut() = Some(result.clone());

    let response_map = match fetched {
        Err(fetch_err) => {
            result.borrow_mut().err = Some(fetch_err.clone());
            return;
        }
        Ok(v) => v,
    };

    if !matches!(response_map, Value::Map(_)) {
        result.borrow_mut().err =
            Some(ctx.make_error("request_no_response", "response: undefined"));
        return;
    }

    let resp = Response::new(response_map);
    {
        let mut r = result.borrow_mut();
        r.status = resp.status;
        r.status_text = resp.status_text.clone();
        if let Value::Map(_) = &resp.headers {
            r.headers = resp.headers.clone();
        }
        if let Value::Func(_) = &resp.json {
            r.body = RUSTCRATE::call_json(&resp.json);
        }
        r.resdata = r.body.clone();

        if r.status >= 400 {
            r.err = Some(ctx.make_error(
                "request_status",
                &format!("request: {}: {}", r.status, r.status_text),
            ));
        }
        if r.err.is_none() {
            r.ok = true;
        }
    }
}

impl FhHarness {
    /// op: one operation through the mini pipeline (mirrors the generated
    /// entity op code: hook, short-circuit, make*, hook, ...).
    pub fn op(&self, o: FhOpSpec) -> FhOpResult {
        let entity = if o.entity.is_empty() {
            "widget".to_string()
        } else {
            o.entity
        };
        let opname = if o.op.is_empty() {
            "load".to_string()
        } else {
            o.op
        };
        let method = if o.method.is_empty() {
            fh_default_method(&opname).to_string()
        } else {
            o.method
        };
        let ctrl = match o.ctrl {
            Value::Map(m) => Value::Map(m),
            _ => Value::empty_map(),
        };

        let ctx = self.utility.make_context(
            CtxSpec {
                opname: Some(opname.clone()),
                ctrl: Some(ctrl),
                ..Default::default()
            },
            Some(&self.rootctx),
        );
        *ctx.op.borrow_mut() = Rc::new(Operation::new(&jo(vec![
            ("entity", Value::str(entity.clone())),
            ("name", Value::str(opname.clone())),
            ("input", Value::str(fh_op_input(&opname))),
        ])));
        *ctx.reqmatch.borrow_mut() = match o.reqmatch {
            Value::Map(m) => Value::Map(m),
            _ => Value::empty_map(),
        };
        *ctx.reqdata.borrow_mut() = match o.reqdata {
            Value::Map(m) => Value::Map(m),
            _ => Value::empty_map(),
        };
        *ctx.plan.borrow_mut() = o.plan;
        *ctx.sources.borrow_mut() = o.sources;

        self.utility.feature_hook(&ctx, "PostConstructEntity");

        self.utility.feature_hook(&ctx, "PrePoint");
        if let Some(OutVal::Err(err)) = ctx.out_get("point") {
            return self.fail(ctx, err);
        }

        self.utility.feature_hook(&ctx, "PreSpec");
        let path = if o.path.is_empty() {
            format!("/{}", entity)
        } else {
            o.path
        };
        let headers = Value::empty_map();
        if let Value::Map(hm) = &o.headers {
            for (k, v) in hm.borrow().iter() {
                setp(&headers, k, v.clone());
            }
        }
        let query = Value::empty_map();
        if let Value::Map(qm) = &o.query {
            for (k, v) in qm.borrow().iter() {
                setp(&query, k, v.clone());
            }
        }
        let spec = Rc::new(RefCell::new(Spec::new(&jo(vec![
            ("method", Value::str(method)),
            ("base", Value::str(self.base.clone())),
            ("path", Value::str(path)),
            ("headers", headers),
            ("query", query),
            ("step", Value::str("start")),
        ]))));
        if !o.body.is_noval() {
            spec.borrow_mut().body = o.body.clone();
        }
        *ctx.spec.borrow_mut() = Some(spec.clone());

        self.utility.feature_hook(&ctx, "PreRequest");
        let url = fh_build_url(&spec);
        spec.borrow_mut().url = url.clone();

        let fetchdef = jo(vec![
            ("url", Value::str(url.clone())),
            ("method", Value::str(spec.borrow().method.clone())),
            ("headers", spec.borrow().headers.clone()),
        ]);
        {
            let body = spec.borrow().body.clone();
            if let Value::Map(_) = body {
                // Serialised, as make_fetch_def serialises a structured body.
                let compact = vs::JsonFlags { indent: 0, offset: 0 };
                setp(&fetchdef, "body", Value::str(vs::jsonify(&body, Some(&compact))));
            } else if !body.is_noval() {
                setp(&fetchdef, "body", body);
            }
        }
        {
            let signal = ctx.ctrl.borrow().clone().borrow().signal.clone();
            if let Value::Func(_) = signal {
                setp(&fetchdef, "signal", signal);
            }
        }
        ctx.out_set("fetchdef", OutVal::Val(fetchdef.clone()));

        let fetched: Result<Value, ProjectNameError> = match ctx.out_get("request") {
            Some(OutVal::Val(v)) if !v.is_noval() => Ok(v),
            _ => self.utility.fetch(&ctx, &url, &fetchdef),
        };

        if let Ok(rm) = &fetched {
            if let Value::Map(_) = rm {
                *ctx.response.borrow_mut() =
                    Some(Rc::new(RefCell::new(Response::new(rm))));
            }
        }

        self.utility.feature_hook(&ctx, "PreResponse");
        fh_populate_result(&ctx, &fetched);
        self.utility.feature_hook(&ctx, "PreResult");
        self.utility.feature_hook(&ctx, "PreDone");

        let result = ctx.result.borrow().clone();
        let ok_data = result.as_ref().and_then(|r| {
            let r = r.borrow();
            if r.ok {
                Some(r.resdata.clone())
            } else {
                None
            }
        });
        if let Some(data) = ok_data {
            return FhOpResult {
                ok: true,
                data,
                err: None,
                result,
                ctx,
            };
        }

        let err = result
            .as_ref()
            .and_then(|r| r.borrow().err.clone())
            .unwrap_or_else(|| ctx.make_error("op_failed", "operation failed"));
        self.fail(ctx, err)
    }

    fn fail(&self, ctx: Rc<Context>, err: ProjectNameError) -> FhOpResult {
        {
            let ctrl = ctx.ctrl.borrow().clone();
            ctrl.borrow_mut().err = Some(err.clone());
        }
        self.utility.feature_hook(&ctx, "PreUnexpected");
        let result = ctx.result.borrow().clone();
        FhOpResult {
            ok: false,
            data: Value::Noval,
            err: Some(err),
            result,
            ctx,
        }
    }
}

/// fhErrCode: extract the SDK error code, "" otherwise.
pub fn fh_err_code(err: &Option<ProjectNameError>) -> String {
    err.as_ref().map(|e| e.code.clone()).unwrap_or_default()
}

// keep to_int referenced for binaries that only use part of this module
pub fn _touch() {
    let _ = to_int(&Value::Noval);
    let _ = get_bool(&Value::Noval, "x");
    let _ = now_ms();
    let _ = entity_list_to_data(&Value::Noval);
}

// ---- file content ---------------------------------------------------------

// The content a file flow's steps move, by apidef's content rule.
pub fn file_content_bytes(size: usize, seed: usize) -> Vec<u8> {
    (0..size).map(|i| ((seed + 7 * (i / 2)) % 256) as u8).collect()
}

pub fn file_content_text(size: usize, seed: usize) -> String {
    (0..size)
        .map(|i| match (seed + 7 * (i / 2)) % 96 {
            95 => '\n',
            k => (32 + k as u8) as char,
        })
        .collect()
}

pub fn sha256_hex(data: &[u8]) -> String {
    ring::digest::digest(&ring::digest::SHA256, data)
        .as_ref()
        .iter()
        .map(|b| format!("{:02x}", b))
        .collect()
}
