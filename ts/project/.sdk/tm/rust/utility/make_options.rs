use std::cell::RefCell;
use std::collections::HashMap;
use std::rc::Rc;

use crate::core::context::{Context, CtxSpec};
use crate::core::error::ProjectNameError;
use crate::core::helpers::{get_str, getp, setp, to_map};
use crate::core::schema::OPTION;
use crate::utility::clean;
use crate::utility::option::{
    self, allow_set, feature_path, kind_of, lookup, make_option_table, path, refused_option, walk,
    OptionDerived,
};
use crate::utility::voxgigstruct as vs;
use crate::utility::voxgigstruct::Value;

const CLEAN: [&str; 6] = ["active", "keys", "values", "mask", "hint", "min"];

// The auth options a scheme sets, by the key after `auth.` in each option's id.
const SCHEME_AUTH: [&str; 2] = ["prefix", "name"];

pub fn make_options_util(ctx: &Rc<Context>) -> Result<Value, ProjectNameError> {
    let options = match ctx.options.borrow().clone() {
        Value::Map(m) => Value::Map(m),
        _ => Value::empty_map(),
    };

    let mut opts = vs::clone(&options);

    let config = ctx.config.borrow().clone();
    let cfgopts = match to_map(&getp(&config, "options")) {
        Value::Map(m) => Value::Map(m),
        _ => Value::empty_map(),
    };
    let sdkname = match getp(&getp(&config, "main"), "name") {
        Value::Str(s) if !s.is_empty() => s,
        _ => "SDK".to_string(),
    };

    let optspec = crate::core::schema::optspec();

    // Registered BEFORE validation, so refusing a mistyped credential is clean
    // too. Its block is Rc-shared: what is registered here is what the
    // context's `cleancfg` carries out below.
    let cleanopts = clean::clean_defaults();
    for layer in [&cfgopts, &opts] {
        for key in CLEAN {
            let val = read(layer, &format!("clean.{}", key));
            if !val.is_noval() && kind_of(&val) == kind_of(&getp(&cleanopts, key)) {
                setp(&cleanopts, key, vs::clone(&val));
            }
        }
    }
    let cleancfg = clean::make_clean_config(&cleanopts);
    clean::clean_add_sensitive_cfg(&cleancfg, &settings(&opts));
    for src in [&cfgopts, &opts] {
        for value in clean::clean_values(&read(src, "clean.values")) {
            clean::clean_add_cfg(&cleancfg, &value);
        }
    }
    let refuse = |code: &str, msg: String| -> ProjectNameError {
        match clean::clean_cfg(&cleancfg, &Value::str(&msg)) {
            Value::Str(s) => ProjectNameError::new(code, &s),
            _ => ProjectNameError::new(code, &msg),
        }
    };

    let fpath = path("feature");
    let mut feature_order: Vec<String> = Vec::new();
    if let Value::List(fl) = walk(&opts, &fpath) {
        let fmap = Value::empty_map();
        for entry in fl.borrow().iter() {
            if let Value::Map(_) = entry {
                if let Value::Str(nm) = getp(entry, "name") {
                    let fopts = vs::clone(entry);
                    vs::del_prop(fopts.clone(), &Value::str("name"));
                    setp(&fmap, &nm, fopts);
                    feature_order.push(nm);
                }
            }
        }
        place(&opts, &fpath, fmap);
    }
    add_secrets(&cleancfg, &opts);

    // Refused before validation: an option in a former form, at a former path,
    // or retired, naming what to set now.
    if let Some(refused) = refused_option(&opts) {
        return Err(refuse(refused.code,
            format!("{}: the {} option {}", sdkname, refused.at, refused.text)));
    }

    // Either switch puts the client in test mode; the mock transport is on
    // unless the caller switched the feature off itself.
    let testswitch = feature_path("test", "active");
    if Value::Bool(true) == read(&opts, "test.active")
        && !getp(&getp(&config, "feature"), "test").is_nullish()
        && walk(&opts, &testswitch).is_noval()
    {
        place(&opts, &testswitch, Value::Bool(true));
    }

    if let Some(fdefaults) = feature_defaults(&getp(&config, "feature"), &walk(&opts, &fpath)) {
        place(&opts, &fpath, fdefaults);
    }

    // The chosen scheme's auth options sit beneath the caller's, as the primary's do.
    let scheme = auth_scheme(&config, &options, &sdkname).map_err(|(code, msg)| refuse(code, msg))?;
    let cfgopts = match getp(&scheme, "auth") {
        Value::Map(_) => scheme_auth(&cfgopts, &getp(&scheme, "auth")),
        _ => cfgopts,
    };

    // No function the pipeline calls can be passed in options, so the
    // utility map is kept in `custom`, where a test or project reads it.
    if let Value::Map(cm) = to_map(&read(&options, "utility")) {
        if let Some(utility) = ctx.utility.borrow().clone() {
            let custom = utility.custom.borrow().clone();
            for (k, v) in cm.borrow().iter() {
                setp(&custom, k, v.clone());
            }
        }
    }

    // Validation strips a function, so the caller's fetch is put back after it.
    let sys_fetch = read(&opts, "system.fetch");

    // CLONE the config side: `config` is a per-thread singleton
    // (core::config::shared_config), so without this one client's options
    // (headers, server, ...) are written into the shared config and inherited
    // by every client after it.
    opts = overlay(vs::clone(&cfgopts), &opts);
    for entry in OPTION.iter().filter(|entry| entry.active && entry.default.is_some()) {
        if walk(&opts, entry.path).is_noval() {
            place(&opts, entry.path, entry.default_value());
        }
    }
    add_secrets(&cleancfg, &opts);
    match vs::validate(&opts, &given_optspec(&optspec, &opts), None) {
        Ok(validated) => {
            if let Value::Map(_) = validated {
                opts = validated;
            }
        }
        Err(e) => return Err(refuse("options_invalid", e.message.clone())),
    }

    // There is no platform fetch to place as a default.
    if !sys_fetch.is_noval() {
        place(&opts, &path("system.fetch"), sys_fetch);
    }

    let authoff = Value::Bool(false) == read(&opts, "auth.active");

    let testmode = Value::Bool(true) == read(&opts, "test.active")
        || Value::Bool(true) == walk(&opts, &testswitch);

    if !testmode {
        let unset = OPTION.iter().find(|entry| entry.required && match walk(&opts, entry.path) {
            Value::Noval | Value::Null => true,
            Value::Str(s) => s.is_empty(),
            _ => false,
        });
        if let Some(unset) = unset {
            return Err(refuse("option_required", format!("{}: the {} option is required", sdkname, unset.path)));
        }
    }

    // A server named by the caller gives the base URL, unless the caller gave
    // one, and its variables' defaults, beneath the caller's.
    let basepath = path("base");
    let mut variables = read(&opts, "server.variable");
    if let Value::Str(named) = read(&options, "server.name") {
        let servers = match getp(&config, "servers") {
            Value::List(sl) => sl.borrow().clone(),
            _ => Vec::new(),
        };
        let Some(found) = servers.iter().find(|s| text(s, "name") == named) else {
            let declared = if servers.is_empty() {
                "none".to_string()
            } else {
                servers.iter().map(|s| text(s, "name")).collect::<Vec<String>>().join(", ")
            };
            return Err(refuse("server_unknown", format!(
                "{}: no server is named '{}': the API declares {}", sdkname, named, declared)));
        };
        if read_text(&options, "base").is_empty() {
            place(&opts, &basepath, getp(found, "url"));
        }
        let defaults = match getp(found, "variables") {
            vars @ Value::Map(_) => vs::clone(&vars),
            _ => Value::empty_map(),
        };
        variables = overlay(defaults, &read(&options, "server.variable"));
        place(&opts, &path("server.variable"), variables.clone());
    }

    if let Value::Str(base) = walk(&opts, &basepath) {
        if base.contains('{') {
            let mut resolved = String::with_capacity(base.len());
            let bytes: Vec<char> = base.chars().collect();
            let mut i = 0usize;
            while i < bytes.len() {
                if '{' != bytes[i] {
                    resolved.push(bytes[i]);
                    i += 1;
                    continue;
                }
                // A placeholder only when it closes and the name is
                // [A-Za-z0-9_]+; anything else is literal text.
                let mut j = i + 1;
                while j < bytes.len() && (bytes[j].is_ascii_alphanumeric() || '_' == bytes[j]) {
                    j += 1;
                }
                if j >= bytes.len() || '}' != bytes[j] || j == i + 1 {
                    resolved.push(bytes[i]);
                    i += 1;
                    continue;
                }
                let name: String = bytes[i + 1..j].iter().collect();
                let val = match getp(&variables, &name) {
                    Value::Str(s) => s,
                    _ => String::new(),
                };
                if val.is_empty() {
                    if testmode {
                        resolved.push_str(&format!("test-{}", name));
                    } else {
                        return Err(refuse("server_var_required", format!(
                            "{}: the server variable '{}' is required: the API base URL is '{}' \u{2014} \
                             pass {} in the SDK options",
                            sdkname, name, base,
                            passed(&path("server.variable"), &format!("{{ {}: '...' }}", name)))));
                    }
                } else {
                    resolved.push_str(&val);
                }
                i = j + 1;
            }
            place(&opts, &basepath, Value::str(&resolved));
        }
    }

    // An active feature is one this SDK generates. The options are pure data,
    // so no extend instance can carry another.
    let mut generated: Vec<String> = match getp(&config, "feature") {
        Value::Map(cm) => cm.borrow().iter().map(|(k, _)| k.clone()).collect(),
        _ => Vec::new(),
    };
    generated.sort();
    let listed: Vec<String> = match walk(&opts, &fpath) {
        Value::Map(fm) => fm.borrow().iter().map(|(k, _)| k.clone()).collect(),
        _ => Vec::new(),
    };
    {
        let mut names = listed.clone();
        names.sort();
        for fname in names {
            let active = getp(&getp(&walk(&opts, &fpath), &fname), "active");
            if !generated.contains(&fname) && matches!(active, Value::Bool(true)) {
                let declared =
                    if generated.is_empty() { "none".to_string() } else { generated.join(", ") };
                return Err(refuse("feature_unknown", format!(
                    "{}: no feature is named '{}': the SDK generates {}", sdkname, fname, declared)));
            }
        }
    }

    // Refused without the credential the scheme needs, unless auth is off,
    // the client is in test mode, or the secrets or station feature supplies it later.
    let credential = match getp(&scheme, "credential") {
        Value::List(_) => getp(&scheme, "credential"),
        _ => getp(&config, "credential"),
    };
    let mut missing: Vec<String> = Vec::new();
    if let Value::List(cl) = credential {
        for n in cl.borrow().iter() {
            if let Value::Str(name) = n {
                if !matches!(walk(&opts, name), Value::Str(ref v) if !v.is_empty()) {
                    missing.push(name.clone());
                }
            }
        }
    }
    if !missing.is_empty() && !authoff && !testmode && !secrets_active(&opts) {
        return Err(refuse("auth_required", format!(
            "{}: the API requires a credential: set the {} option{}, or, for a client \
             that calls only endpoints needing no credential, set {} to false",
            sdkname, missing.join(" and "), if 1 < missing.len() { "s" } else { "" },
            path("auth.active"))));
    }

    let mut derived_scheme = Value::Noval;
    if let (Value::Map(_), false) = (&scheme, authoff) {
        let name = get_str(&scheme, "name").unwrap_or_default();
        place(&opts, &path("auth.scheme"), Value::str(&name));
        if Some("hmac".to_string()) == get_str(&scheme, "kind") && !testmode {
            if Value::Bool(true) != walk(&opts, &feature_path("hmac", "active")) {
                let inside = matches!(getp(&getp(&config, "feature"), "hmac"), Value::Map(_));
                return Err(refuse("hmac_inactive", format!(
                    "{}: the auth scheme '{}' signs every request, and the hmac feature that signs {} \
                     choose another scheme with {}",
                    sdkname, name,
                    if inside {
                        format!("is not active: set {}, or", feature_path("hmac", "active"))
                    } else {
                        "is not in this SDK:".to_string()
                    },
                    path("auth.scheme"))));
            }
            if let Some(digest) = uncarried_digest(&scheme) {
                return Err(refuse("hmac_digest", digest_refusal(&sdkname, &name, &digest)));
            }
        }
        derived_scheme = vs::clone(&scheme);
    }

    // Resolve the feature add-order: an explicit List order (above) wins, and
    // the names it leaves out follow it test-first, then sorted, so the outcome
    // is deterministic and `test` is the base transport of a map. A feature
    // this SDK generates is placed too where its switch sits outside the map.
    {
        let mut names: Vec<String> = listed
            .iter()
            .cloned()
            .chain(generated.iter().filter(|n| {
                !listed.contains(n) && Value::Bool(true) == walk(&opts, &feature_path(n, "active"))
            }).cloned())
            .filter(|k| !feature_order.contains(k))
            .collect();
        names.sort();
        let mut rest: Vec<String> = Vec::new();
        if names.iter().any(|n| n == "test") {
            rest.push("test".to_string());
            for n in names.into_iter().filter(|n| n != "test") {
                rest.push(n);
            }
        } else {
            rest = names;
        }
        if let Some(si) = rest.iter().position(|n| n == "station") {
            rest.remove(si);
            let at = rest
                .iter()
                .position(|n| n == "test")
                .map(|ti| ti + 1)
                .unwrap_or(0);
            rest.insert(at, "station".to_string());
        }
        feature_order.extend(rest);
    }

    *ctx.cleancfg.borrow_mut() = cleancfg.clone();

    // Again over the merged result: the config's own defaults can carry one.
    clean::clean_add_sensitive_cfg(&cleancfg, &settings(&opts));

    // Last, once the options are final: each is read here, once, by its path.
    let table = make_option_table(&opts, OptionDerived {
        featureorder: feature_order,
        testmode,
        scheme: derived_scheme,
        allowmethod: allow_set(&read(&opts, "allow.method")),
        allowop: allow_set(&read(&opts, "allow.op")),
    });
    *ctx.optable.borrow_mut() = Some(Rc::new(table));

    Ok(opts)
}

/// The secrets and station features supply the credential at the transport,
/// after the construction check and the auth step.
pub fn secrets_active(options: &Value) -> bool {
    let ctx = Context::new(CtxSpec { options: Some(options.clone()), ..Default::default() }, None);
    option::secrets_active(&ctx)
}

// The digests the signer carries: the vendored crypto has SHA-256 alone.
const SIGN_DIGESTS: &[&str] = &["sha256"];

/// The first digest a signing scheme needs that this SDK cannot compute.
pub fn uncarried_digest(scheme: &Value) -> Option<String> {
    [getp(&getp(scheme, "hmac"), "digest"), getp(&getp(&getp(scheme, "hmac"), "body"), "digest")]
        .into_iter()
        .filter_map(|d| match d {
            Value::Str(s) => Some(s),
            _ => None,
        })
        .find(|d| !SIGN_DIGESTS.contains(&d.as_str()))
}

pub fn digest_refusal(sdkname: &str, scheme: &str, digest: &str) -> String {
    format!("{}: the auth scheme '{}' signs with {}, which this SDK's language does not \
        carry yet: choose another scheme with {}", sdkname, scheme, digest, path("auth.scheme"))
}

fn text(val: &Value, key: &str) -> String {
    get_str(val, key).unwrap_or_default()
}

// An option's value at its path in a map, by its id.
fn read(map: &Value, id: &str) -> Value {
    walk(map, &path(id))
}

fn read_text(map: &Value, id: &str) -> String {
    match read(map, id) {
        Value::Str(s) => s,
        _ => String::new(),
    }
}

// Sets a value at a path, making the maps absent on the way. A value on the
// way that is not a map is left for validation to refuse.
fn place(map: &Value, path: &str, value: Value) {
    let keys: Vec<&str> = path.split('.').collect();
    let mut node = map.clone();
    for key in &keys[..keys.len() - 1] {
        let next = match getp(&node, key) {
            next @ Value::Map(_) => next,
            absent if absent.is_nullish() => {
                let next = Value::empty_map();
                setp(&node, key, next.clone());
                next
            }
            _ => return,
        };
        node = next;
    }
    setp(&node, keys[keys.len() - 1], value);
}

// The over values on base, which it changes: maps merge at every depth, and
// anything else, a list among them, replaces what is beneath it.
fn overlay(base: Value, over: &Value) -> Value {
    match (&base, over) {
        (Value::Map(_), Value::Map(om)) => {
            for (k, v) in om.borrow().iter() {
                let merged = overlay(getp(&base, k), v);
                setp(&base, k, merged);
            }
            base
        }
        _ if over.is_noval() => base,
        _ => over.clone(),
    }
}

// A value as a caller passes it at a path: `{ a: { b: value } }`.
fn passed(path: &str, value: &str) -> String {
    path.split('.').rev().fold(value.to_string(), |inner, key| format!("{{ {}: {} }}", key, inner))
}

fn add_secrets(cleancfg: &Value, opts: &Value) {
    for entry in OPTION.iter().filter(|entry| entry.active && entry.secret) {
        clean::clean_add_secret_cfg(cleancfg, &walk(opts, entry.path));
    }
}

// A copy of the config's options with the primary's auth options replaced by
// the scheme's, each at its option's path.
fn scheme_auth(cfgopts: &Value, auth: &Value) -> Value {
    let out = vs::clone(cfgopts);
    for key in SCHEME_AUTH {
        let at = path(&format!("auth.{}", key));
        match lookup(auth, key) {
            Some(val) => place(&out, &at, vs::clone(&val)),
            None => unplace(&out, &at),
        }
    }
    out
}

fn unplace(map: &Value, path: &str) {
    let (parent, key) = match path.rsplit_once('.') {
        Some((parent, key)) => (walk(map, parent), key),
        None => (map.clone(), path),
    };
    if let Value::Map(_) = parent {
        vs::del_prop(parent, &Value::str(key));
    }
}

// The caller's scheme, else the named server's, else the default server's
// where the caller gave no base, else the primary.
fn auth_scheme(config: &Value, given: &Value, sdkname: &str)
    -> Result<Value, (&'static str, String)> {
    let list = |key: &str| match getp(config, key) {
        Value::List(l) => l.borrow().clone(),
        _ => Vec::new(),
    };
    let schemes = list("schemes");
    if Value::Bool(false) == read(given, "auth.active") || schemes.is_empty() {
        return Ok(Value::Noval);
    }

    let servers = list("servers");
    let server = match read(given, "server.name") {
        Value::Str(named) => servers.iter().find(|s| text(s, "name") == named).cloned(),
        _ if read_text(given, "base").is_empty() => servers.first().cloned(),
        _ => None,
    };
    let asked = read_text(given, "auth.scheme");
    let name = if asked.is_empty() { server.map(|s| text(&s, "scheme")).unwrap_or_default() } else { asked };
    if name.is_empty() {
        return Ok(schemes[0].clone());
    }

    // A declared name, else a kind exactly one scheme has.
    let kinded: Vec<&Value> = schemes.iter().filter(|s| text(s, "kind") == name).collect();
    let found = schemes.iter().find(|s| text(s, "name") == name).cloned()
        .or_else(|| if 1 == kinded.len() { Some(kinded[0].clone()) } else { None });
    let found = match found {
        Some(f) => f,
        None if 1 < kinded.len() => {
            let named: Vec<String> = kinded.iter().map(|s| text(s, "name")).collect();
            return Err(("scheme_ambiguous", format!("{}: the API declares {} '{}' schemes: name one of {}",
                sdkname, kinded.len(), name, named.join(", "))));
        }
        None => {
            let names: Vec<String> =
                schemes.iter().map(|s| text(s, "name")).filter(|n| !n.is_empty()).collect();
            return Err(("scheme_unknown", format!("{}: no auth scheme is named '{}': the API declares {}",
                sdkname, name, if names.is_empty() { "none".to_string() } else { names.join(", ") })));
        }
    };

    // prepare_auth places a credential where the primary scheme does, and nowhere else.
    let placed = |s: &Value| match getp(&getp(s, "auth"), "in") {
        Value::Str(s) if !s.is_empty() => s,
        _ => "header".to_string(),
    };
    let own = placed(&found);
    let primary = placed(&schemes[0]);
    if "hmac" != text(&found, "kind") && own != primary {
        return Err(("scheme_placement", format!(
            "{}: the auth scheme '{}' sends its credential in the {}, and this client places one in the {}",
            sdkname, name, own, primary)));
    }

    Ok(found)
}

// The spec less the optional entries the options leave out, one per set:
// validating their alternatives is the bulk of a client's construction.
// Per thread, as the spec is.
thread_local! {
    static GIVEN_OPTSPEC: RefCell<HashMap<(Vec<String>, Vec<String>), Value>> =
        RefCell::new(HashMap::new());
}

fn given_optspec(optspec: &Value, opts: &Value) -> Value {
    let top = unused_optional(optspec, opts);
    let named = unused_optional(&getp(optspec, "feature"), &getp(opts, "feature"));
    if top.is_empty() && named.is_empty() {
        return optspec.clone();
    }
    GIVEN_OPTSPEC.with(|memo| {
        memo.borrow_mut()
            .entry((top, named))
            .or_insert_with_key(|(top, named)| {
                let spec = vs::clone(optspec);
                for name in top {
                    vs::del_prop(spec.clone(), &Value::str(name));
                }
                for name in named {
                    vs::del_prop(getp(&spec, "feature"), &Value::str(name));
                }
                spec
            })
            .clone()
    })
}

// An absent value gives no keys. A map spec left with no named key validates
// as open, unless its `$CHILD` names every given key anyway.
fn unused_optional(spec: &Value, given: &Value) -> Vec<String> {
    let given = if given.is_nullish() { Value::empty_map() } else { given.clone() };
    if !vs::is_map(spec) || !vs::is_map(&given) {
        return Vec::new();
    }
    let names = vs::keysof_vec(&given);
    let keys = vs::keysof_vec(spec);
    let drop: Vec<String> = keys
        .iter()
        .filter(|key| !key.contains('$') && !names.contains(key) && optional_entry(&getp(spec, key)))
        .cloned()
        .collect();
    let named = keys.iter().any(|key| !key.contains('$') && !drop.contains(key));
    if named || vs::has_key(spec, &Value::str("`$CHILD`")) {
        drop
    } else {
        Vec::new()
    }
}

// [`$NOF`, {min: 1}, ..., `$NIL`]: an absent value passes it and stays absent.
fn optional_entry(spec: &Value) -> bool {
    let count = vs::get_elem(spec, &Value::Num(1.0), Value::Noval);
    vs::is_list(spec)
        && matches!(vs::get_elem(spec, &Value::Num(0.0), Value::Noval), Value::Str(s) if "`$NOF`" == s)
        && matches!(vs::get_elem(spec, &Value::Num(-1.0), Value::Noval), Value::Str(s) if "`$NIL`" == s)
        && vs::is_map(&count)
        && 1 == vs::keysof_vec(&count).len()
        && matches!(getp(&count, "min"), Value::Num(least) if 1.0 == least)
}

// The model's options for a feature sit beneath the caller's.
fn feature_defaults(cfgfeature: &Value, feature: &Value) -> Option<Value> {
    if !feature.is_nullish() && !matches!(feature, Value::Map(_)) {
        return None;
    }
    let out = Value::empty_map();
    if let Value::Map(fm) = feature {
        for (k, v) in fm.borrow().iter() {
            setp(&out, k, v.clone());
        }
    }
    if let Value::Map(cm) = cfgfeature {
        for (name, fdef) in cm.borrow().iter() {
            let dflt = getp(fdef, "options");
            let given = getp(&out, name);
            if !matches!(dflt, Value::Map(_))
                || (given.is_nullish() && !matches!(getp(&dflt, "active"), Value::Bool(true)))
                || (!given.is_nullish() && !matches!(given, Value::Map(_)))
            {
                continue;
            }
            setp(&out, name, overlay(vs::clone(&dflt), &given));
        }
    }
    if feature.is_nullish() && vs::keysof_vec(&out).is_empty() {
        return None;
    }
    Some(out)
}

// The options to scan for secrets, less the clean settings wherever the model
// places them.
fn settings(opts: &Value) -> Value {
    let mut out = without(opts, &["clean"]);
    for key in CLEAN {
        out = omit(&out, &path(&format!("clean.{}", key)));
    }
    out
}

// A copy of a map without the value at a path; the map is untouched.
fn omit(map: &Value, path: &str) -> Value {
    let (key, rest) = match path.split_once('.') {
        Some((key, rest)) => (key, Some(rest)),
        None => (path, None),
    };
    let Value::Map(m) = map else {
        return map.clone();
    };
    if !m.borrow().contains_key(key) {
        return map.clone();
    }
    let out = Value::empty_map();
    for (k, v) in m.borrow().iter() {
        if k != key {
            setp(&out, k, v.clone());
        } else if let Some(rest) = rest {
            setp(&out, k, omit(v, rest));
        }
    }
    out
}

// The feature map is keyed by feature names, not field names, so it is
// scanned as a list: `secrets` must not make every setting of that feature a
// secret. The test feature's entity data holds seeded records, never a
// credential, so none is scanned, and nor are rbac's rules, keyed by entity
// and operation names.
fn without(val: &Value, keys: &[&str]) -> Value {
    let out = Value::empty_map();
    if let Value::Map(m) = val {
        for (k, v) in m.borrow().iter() {
            if keys.contains(&k.as_str()) {
                continue;
            }
            let v = match (k.as_str(), v) {
                ("feature", Value::Map(fm)) => {
                    Value::list(fm.borrow().iter().map(|(fk, fv)| plain(fv, fk)).collect())
                }
                ("feature", Value::List(fl)) => Value::list(
                    fl.borrow().iter().map(|fv| plain(fv, &text(fv, "name"))).collect()),
                _ => v.clone(),
            };
            setp(&out, k, v);
        }
    }
    out
}

fn plain(val: &Value, name: &str) -> Value {
    match val {
        Value::Map(m) => {
            let out = Value::empty_map();
            for (k, v) in m.borrow().iter() {
                if "entity" != k.as_str() && !("rbac" == name && "rules" == k.as_str()) {
                    setp(&out, k, v.clone());
                }
            }
            out
        }
        _ => val.clone(),
    }
}

/// Read a string option (helper shared by prepare utilities).
pub fn opt_str(options: &Value, key: &str) -> String {
    get_str(options, key).unwrap_or_default()
}
