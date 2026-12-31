use std::cell::RefCell;
use std::collections::HashMap;
use std::rc::Rc;

use crate::core::context::{Context, CtxSpec};
use crate::core::error::ProjectNameError;
use crate::core::helpers::{get_str, getp, jo, setp, to_map};
use crate::core::schema::OPTION;
use crate::utility::clean;
use crate::utility::option::{
    self, allow_set, feature_path, kind_of, lookup, make_option_table, path, refused_option, walk,
    OptionDerived,
};
use crate::utility::prepare_headers::drop_headers;
use crate::utility::ring::ring_at;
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

    let config = ctx.config.borrow().clone();
    let cfgopts = match to_map(&getp(&config, "options")) {
        Value::Map(m) => Value::Map(m),
        _ => Value::empty_map(),
    };
    let sdkname = match getp(&getp(&config, "main"), "name") {
        Value::Str(s) if !s.is_empty() => s,
        _ => "SDK".to_string(),
    };

    if let Some(at) = ring_at(&options) {
        return Err(ctx.make_error("options_invalid",
            &format!("{}: the {} option is a circular reference", sdkname, at)));
    }
    let mut opts = vs::clone(&options);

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

    // The chosen set's auth options and exchange sit beneath the caller's, as
    // the primary's do. A set of several schemes places each where the API
    // declares it.
    let chosen = auth_set(&config, &options, &opts, &cfgopts, &sdkname).map_err(|(code, msg)| refuse(code, msg))?;
    let (config, cfgopts) = match &chosen {
        Some((set, _)) => {
            let schemes = list(set, "scheme");
            let lone = if 1 == schemes.len() { Some(schemes[0].clone()) } else { None };
            let placed = SCHEME_AUTH.iter().find(|key| {
                lone.is_none() && !matches!(read(&options, &format!("auth.{}", key)), Value::Noval | Value::Null)
                    && Value::str("") != read(&options, &format!("auth.{}", key))
            });
            if let Some(key) = placed {
                return Err(refuse("set_placement", format!(
                    "{}: the auth set '{}' places each of its schemes where the API declares it, so it takes no {} option",
                    sdkname, text(set, "name"), path(&format!("auth.{}", key)))));
            }
            let secretname = walk(&opts, &feature_path("secrets", "name"));
            if lone.is_none() && !getp(&getp(&config, "feature"), "secrets").is_nullish()
                && matches!(&secretname, Value::Str(name) if !name.is_empty())
            {
                return Err(refuse("secrets_name", format!(
                    "{}: the auth set '{}' asks the secrets feature for each of its credentials by its option's id, \
                     so it takes no {} option",
                    sdkname, text(set, "name"), feature_path("secrets", "name"))));
            }
            let cfgopts = match &lone {
                None => scheme_auth(&cfgopts, &Value::empty_map()),
                Some(lone) if matches!(getp(lone, "auth"), Value::Map(_)) => scheme_auth(&cfgopts, &getp(lone, "auth")),
                Some(_) => cfgopts,
            };
            set_exchange(&config, cfgopts, set)
        }
        None => (config, cfgopts),
    };

    if let Some(fdefaults) = feature_defaults(&getp(&config, "feature"), &walk(&opts, &fpath), &[&opts, &cfgopts]) {
        place(&opts, &fpath, fdefaults);
    }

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
    let beneath = vs::clone(&cfgopts);
    // A header of the caller's replaces the default of its name in any case.
    if let Value::Map(own) = read(&opts, "headers") {
        let names: Vec<String> =
            own.borrow().iter().filter(|(_, v)| !v.is_noval()).map(|(k, _)| k.clone()).collect();
        drop_headers(&read(&beneath, "headers"), &names);
    }
    opts = overlay(beneath, &opts);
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
        // A feature's option is required only where that feature is active.
        let unset = OPTION.iter().find(|entry| entry.required && match walk(&opts, entry.path) {
            Value::Noval | Value::Null => true,
            Value::Str(s) => s.is_empty(),
            _ => false,
        } && entry.feature.map_or(true, |name| feature_active(&opts, name)));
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

    // Where the project requires its credential, a client is refused without
    // the chosen set's, unless auth is off, the client is in test mode, or the
    // secrets or station feature supplies it later. With none chosen, every set
    // is named.
    let required: Vec<Value> =
        list(&config, "sets").into_iter().filter(|s| !strings(&getp(s, "credential")).is_empty()).collect();
    let credential: Vec<String> = match &chosen {
        Some((set, _)) => strings(&getp(set, "credential")).iter().map(|id| path(id)).collect(),
        None => strings(&getp(&config, "credential")),
    };
    let missing: Vec<String> = credential
        .into_iter()
        .filter(|name| !matches!(walk(&opts, name), Value::Str(ref v) if !v.is_empty()))
        .collect();
    if !missing.is_empty() && !authoff && !testmode && !secrets_active(&opts) {
        let words = if matches!(&chosen, Some((_, "first"))) && 1 < required.len() {
            format!("set {}", required.iter().map(|s| strings(&getp(s, "credential")).iter()
                .map(|id| format!("`{}`", path(id))).collect::<Vec<String>>().join(" and "))
                .collect::<Vec<String>>().join(", or "))
        } else {
            format!("set the {} option{}", missing.join(" and "), if 1 < missing.len() { "s" } else { "" })
        };
        return Err(refuse("auth_required", format!(
            "{}: the API requires a credential: {}, or, for a client that calls only endpoints \
             needing no credential, set {} to false",
            sdkname, words, path("auth.active"))));
    }

    let mut derived_set = Value::Noval;
    if let (Some((set, _)), false) = (&chosen, authoff) {
        place(&opts, &path("auth.scheme"), Value::str(text(set, "name")));
        let signs = list(set, "scheme").into_iter().find(|s| "hmac" == text(s, "kind"));
        if let (Some(signs), false) = (&signs, testmode) {
            let name = text(signs, "name");
            let hmacon = Value::Bool(true) == walk(&opts, &feature_path("hmac", "active"));
            if !hmacon && !strings(&getp(set, "credential")).is_empty() {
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
            // Only a signer that signs needs the digest: the vendored crypto has SHA-256 alone.
            if let (true, Some(digest)) = (hmacon, uncarried_digest(signs)) {
                return Err(refuse("hmac_digest", digest_refusal(&sdkname, &name, &digest)));
            }
        }
        derived_set = vs::clone(set);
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
        set: derived_set,
        allowmethod: allow_set(&read(&opts, "allow.method")),
        allowop: allow_set(&read(&opts, "allow.op")),
        server: jo(vec![
            ("base", Value::Bool(!read_text(&options, "base").is_empty())),
            ("variable", vs::clone(&own_variables(&options))),
        ]),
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

// Whether the constructor turns a feature on, asked before there is a table.
fn feature_active(options: &Value, name: &str) -> bool {
    let ctx = Context::new(CtxSpec { options: Some(options.clone()), ..Default::default() }, None);
    Value::Bool(true) == option::feature_option(&ctx, name, "active")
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

// The caller's own variables, else the option's own default; never the base URL's.
fn own_variables(options: &Value) -> Value {
    match (read(options, "server.variable"), option::entry("server.variable")) {
        (Value::Noval, Some(entry)) if entry.active => entry.default_value(),
        (own, _) => own,
    }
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

// The set the caller names, else the server in use's, else the first whose
// every credential has a value, else the first.
fn auth_set(config: &Value, given: &Value, opts: &Value, cfgopts: &Value, sdkname: &str)
    -> Result<Option<(Value, &'static str)>, (&'static str, String)> {
    let sets = list(config, "sets");
    if Value::Bool(false) == read(given, "auth.active") || sets.is_empty() {
        return Ok(None);
    }

    let servers = list(config, "servers");
    let server = match read(given, "server.name") {
        Value::Str(named) => servers.iter().find(|s| text(s, "name") == named).cloned(),
        _ if read_text(given, "base").is_empty() => servers.first().cloned(),
        _ => None,
    };
    let asked = read_text(given, "auth.scheme");
    let name = if asked.is_empty() {
        server.map(|s| match getp(&s, "set") {
            Value::Str(set) => set,
            _ => text(&s, "scheme"),
        }).unwrap_or_default()
    } else {
        asked
    };
    if !name.is_empty() {
        return named_set(&sets, &name, sdkname).map(|set| Some((set, "name")));
    }

    let value = |id: &Value| match id {
        Value::Str(id) => {
            let at = path(id);
            let val = match walk(opts, &at) {
                Value::Noval | Value::Null => walk(cfgopts, &at),
                val => val,
            };
            matches!(val, Value::Str(s) if !s.is_empty())
        }
        _ => false,
    };
    let met = sets.iter().find(|set| list(set, "scheme").iter().all(|s| scheme_met(s, &value)));
    Ok(Some(match met {
        Some(set) => (set.clone(), "met"),
        None => (sets[0].clone(), "first"),
    }))
}

// A scheme has what it sends with: every slot's credential, or for a kind
// that refreshes its token, the token or what refreshes it.
fn scheme_met(scheme: &Value, value: &dyn Fn(&Value) -> bool) -> bool {
    let slot = getp(scheme, "slot");
    match text(scheme, "kind").as_str() {
        "client" => value(&getp(&slot, "token")) || (value(&getp(&slot, "id")) && value(&getp(&slot, "secret"))),
        "refresh" => value(&getp(&slot, "token")) || value(&getp(&slot, "refresh")),
        _ => match &slot {
            Value::Map(ids) => ids.borrow().values().all(|id| value(id)),
            _ => true,
        },
    }
}

// A set by its name, its schemes' names joined by + in any order, else the
// set a declared scheme, or a kind only one scheme has, is sent alone in.
fn named_set(sets: &[Value], name: &str, sdkname: &str) -> Result<Value, (&'static str, String)> {
    let key = |n: &str| {
        let mut parts: Vec<&str> = n.split('+').collect();
        parts.sort();
        parts.join("+")
    };
    if let Some(found) = sets.iter().find(|set| key(name) == key(&text(set, "name"))) {
        return Ok(found.clone());
    }

    let schemes: Vec<Value> = sets.iter().flat_map(|set| list(set, "scheme")).collect();
    let mut kinded: Vec<String> = Vec::new();
    for s in schemes.iter().filter(|s| text(s, "kind") == name) {
        if !kinded.contains(&text(s, "name")) {
            kinded.push(text(s, "name"));
        }
    }
    let scheme = if schemes.iter().any(|s| text(s, "name") == name) {
        Some(name.to_string())
    } else if 1 == kinded.len() {
        Some(kinded[0].clone())
    } else {
        None
    };
    let holding = |names: &[String]| -> Vec<String> {
        sets.iter()
            .filter(|set| list(set, "scheme").iter().any(|s| names.contains(&text(s, "name"))))
            .map(|set| text(set, "name"))
            .collect()
    };

    if let Some(scheme) = scheme {
        let alone = sets.iter().find(|set| {
            let held = list(set, "scheme");
            1 == held.len() && text(&held[0], "name") == scheme
        });
        if let Some(alone) = alone {
            return Ok(alone.clone());
        }
        let sending = holding(&[scheme.clone()]);
        return Err(("scheme_unknown", format!("{}: no set sends the auth scheme '{}' alone: name {}{}",
            sdkname, scheme, if 1 == sending.len() { "the set " } else { "one of the sets " },
            sending.iter().map(|n| format!("'{}'", n)).collect::<Vec<String>>().join(", "))));
    }

    if 1 < kinded.len() {
        return Err(("scheme_ambiguous", format!("{}: the API declares {} '{}' schemes: name one of {}",
            sdkname, kinded.len(), name, holding(&kinded).join(", "))));
    }

    let names: Vec<String> = sets.iter().map(|set| text(set, "name")).filter(|n| !n.is_empty()).collect();
    Err(("scheme_unknown", format!("{}: no auth scheme is named '{}': the API declares {}",
        sdkname, name, if names.is_empty() { "none".to_string() } else { names.join(", ") })))
}

// The chosen set's exchange in the feature's options, where the model's hold
// the primary's. A key bound to an option of its own goes to that option.
fn set_exchange(config: &Value, cfgopts: Value, set: &Value) -> (Value, Value) {
    let scheme = list(set, "scheme").into_iter().find(|s| matches!(getp(s, "exchange"), Value::Map(_)));
    let exchange = scheme.as_ref().map(|s| getp(s, "exchange"));
    let fopts = getp(&getp(&getp(config, "feature"), "secrets"), "options");
    let (Some(Value::Map(exchange)), Value::Map(_)) = (exchange, &fopts) else {
        return (config.clone(), cfgopts);
    };
    let slot = scheme.as_ref().map_or(Value::Noval, |s| getp(s, "slot"));
    let block = feature_path("secrets", "exchange");
    let own = Value::empty_map();
    let mut placed: Option<Value> = None;
    for (key, val) in exchange.borrow().iter() {
        let bound = if "scope" == key { get_str(&slot, "scope") } else { None };
        let at = match bound {
            Some(bound) => path(&bound),
            None => feature_path("secrets", &format!("exchange.{}", key)),
        };
        if format!("{}.{}", block, key) == at {
            setp(&own, key, vs::clone(val));
        } else {
            place(placed.get_or_insert_with(|| vs::clone(&cfgopts)), &at, vs::clone(val));
        }
    }
    let options = shallow(&fopts);
    let beneath = match getp(&fopts, "exchange") {
        given @ Value::Map(_) => vs::clone(&given),
        _ => Value::empty_map(),
    };
    setp(&options, "exchange", overlay(beneath, &own));
    let secrets = shallow(&getp(&getp(config, "feature"), "secrets"));
    setp(&secrets, "options", options);
    let feature = shallow(&getp(config, "feature"));
    setp(&feature, "secrets", secrets);
    let out = shallow(config);
    setp(&out, "feature", feature);
    (out, placed.unwrap_or(cfgopts))
}

// A new map holding the same values; the map is untouched.
fn shallow(map: &Value) -> Value {
    let out = Value::empty_map();
    if let Value::Map(m) = map {
        for (k, v) in m.borrow().iter() {
            setp(&out, k, v.clone());
        }
    }
    out
}

fn list(val: &Value, key: &str) -> Vec<Value> {
    match getp(val, key) {
        Value::List(items) => items.borrow().clone(),
        _ => Vec::new(),
    }
}

fn strings(val: &Value) -> Vec<String> {
    match val {
        Value::List(items) => items.borrow().iter().filter_map(|v| v.as_str().map(String::from)).collect(),
        _ => Vec::new(),
    }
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

// Whether a feature starts: its switch may sit outside the feature map.
fn starts(name: &str, dflt: &Value, layers: &[&Value]) -> bool {
    let at = feature_path(name, "active");
    let given = layers.iter().map(|layer| walk(layer, &at)).find(|v| !v.is_nullish());
    matches!(given.unwrap_or_else(|| getp(dflt, "active")), Value::Bool(true))
}

// The model's options for a feature sit beneath the caller's.
fn feature_defaults(cfgfeature: &Value, feature: &Value, layers: &[&Value]) -> Option<Value> {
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
                || (given.is_nullish() && !starts(name, &dflt, layers))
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
