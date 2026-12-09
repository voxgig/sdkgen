use std::cell::RefCell;
use std::collections::HashMap;
use std::rc::Rc;

use crate::core::context::Context;
use crate::core::error::ProjectNameError;
use crate::core::helpers::{get_str, getp, getpath, ja, jo, setp, to_map};
use crate::utility::clean;
use crate::utility::voxgigstruct as vs;
use crate::utility::voxgigstruct::Value;

pub fn make_options_util(ctx: &Rc<Context>) -> Result<Value, ProjectNameError> {
    let options = match ctx.options.borrow().clone() {
        Value::Map(m) => Value::Map(m),
        _ => Value::empty_map(),
    };

    // Merge custom utility overrides onto the utility object. Read from the
    // original options (function values are shared by reference).
    let custom_utils = to_map(&getp(&options, "utility"));
    if let Value::Map(cm) = &custom_utils {
        if let Some(utility) = ctx.utility.borrow().clone() {
            let custom = utility.custom.borrow().clone();
            for (k, v) in cm.borrow().iter() {
                setp(&custom, k, v.clone());
            }
        }
    }

    let auth_suppressed = match &options {
        Value::Map(m) => matches!(m.borrow().get("auth"), Some(Value::Null)),
        _ => false,
    };

    let mut opts = vs::clone(&options);

    if auth_suppressed {
        opts = vs::del_prop(opts, &Value::str("auth"));
    }

    let mut feature_order: Vec<String> = Vec::new();
    if let Value::List(fl) = getp(&opts, "feature") {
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
        setp(&opts, "feature", fmap);
    }

    let config = ctx.config.borrow().clone();

    if let Some(fdefaults) = feature_defaults(&getp(&config, "feature"), &getp(&opts, "feature")) {
        setp(&opts, "feature", fdefaults);
    }
    let cfgopts = match to_map(&getp(&config, "options")) {
        Value::Map(m) => Value::Map(m),
        _ => Value::empty_map(),
    };

    let optspec = crate::core::schema::optspec();

    // The secret registry exists BEFORE validation, fed from the raw input.
    // Its block is Rc-shared: what is registered here is what the context's
    // `cleancfg` carries out below.
    let cleancfg = clean::make_clean_config(&vs::merge(
        &ja(vec![
            Value::empty_map(),
            vs::clone(&getp(&optspec, "clean")),
            clean_block(&cfgopts),
            clean_block(&opts),
        ]),
        None,
    ));
    clean::clean_add_sensitive_cfg(&cleancfg, &without(&opts, &["clean"]));
    for src in [&cfgopts, &opts] {
        for value in clean::splitvalues(&getpath(&["clean", "values"], src)) {
            clean::clean_add_cfg(&cleancfg, &value);
        }
    }

    let sdkname = match getpath(&["main", "name"], &config) {
        Value::Str(s) if !s.is_empty() => s,
        _ => "SDK".to_string(),
    };
    let refuse = |code: &str, msg: String| -> ProjectNameError {
        match clean::clean_cfg(&cleancfg, &Value::str(&msg)) {
            Value::Str(s) => ProjectNameError::new(code, &s),
            _ => ProjectNameError::new(code, &msg),
        }
    };

    // The chosen scheme's auth options sit beneath the caller's, as the primary's do.
    let scheme = auth_scheme(&config, &options, &sdkname).map_err(|(code, msg)| refuse(code, msg))?;
    let cfgopts = match getp(&scheme, "auth") {
        Value::Map(_) => {
            let own = vs::clone(&cfgopts);
            setp(&own, "auth", vs::clone(&getp(&scheme, "auth")));
            own
        }
        _ => cfgopts,
    };

    // Preserve system.fetch before merge/validate (validation strips it).
    let sys_fetch = getpath(&["system", "fetch"], &opts);

    // CLONE the config side: `config` is a per-thread singleton
    // (core::config::shared_config) and merge uses its nested maps as merge
    // TARGETS, so without this one client's options (headers, server, ...) are
    // written into the shared config and inherited by every client after it.
    let merged = vs::merge(
        &ja(vec![Value::empty_map(), vs::clone(&cfgopts), opts.clone()]), None);
    match vs::validate(&merged, &given_optspec(&optspec, &merged), None) {
        Ok(validated) => {
            if let Value::Map(_) = validated {
                opts = validated;
            }
        }
        Err(e) => {
            let msg = match clean::clean_cfg(&cleancfg, &Value::str(&e.message)) {
                Value::Str(s) => s,
                _ => e.message.clone(),
            };
            return Err(ProjectNameError::new("options_invalid", &msg));
        }
    }

    // Restore the suppression the optspec default would otherwise erase.
    if auth_suppressed {
        setp(&opts, "auth", Value::Null);
    }

    let testmode = matches!(getpath(&["test", "active"], &opts), Value::Bool(true))
        || matches!(getpath(&["feature", "test", "active"], &opts), Value::Bool(true));

    // A server named by the caller gives the base URL, unless the caller gave
    // one, and its own variables' defaults.
    let mut server = getp(&opts, "server");
    if let Value::Str(given) = getp(&options, "server") {
        let mut named = Value::Noval;
        let mut names: Vec<String> = Vec::new();
        if let Value::List(sl) = getp(&config, "servers") {
            for s in sl.borrow().iter() {
                if let Value::Str(sn) = getp(s, "name") {
                    if named.is_noval() && sn == given {
                        named = s.clone();
                    }
                    names.push(sn);
                }
            }
        }
        if named.is_noval() {
            let declared = if names.is_empty() { "none".to_string() } else { names.join(", ") };
            return Err(refuse("server_unknown", format!(
                "{}: no server is named '{}': the API declares {}", sdkname, given, declared)));
        }
        if !matches!(getp(&options, "base"), Value::Str(ref b) if !b.is_empty()) {
            setp(&opts, "base", getp(&named, "url"));
        }
        server = getp(&named, "variables");
    }

    if let Value::Str(base) = getp(&opts, "base") {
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
                let val = match getp(&server, &name) {
                    Value::Str(s) => s,
                    _ => String::new(),
                };
                if val.is_empty() {
                    if testmode {
                        resolved.push_str(&format!("test-{}", name));
                    } else {
                        return Err(ProjectNameError::new(
                            "server_var_required",
                            &format!(
                                "{}: the server variable '{}' is required: the API base \
                                 URL is '{}' - pass server: {{ \"{}\": \"...\" }} in the \
                                 SDK options",
                                sdkname, name, base, name
                            ),
                        ));
                    }
                } else {
                    resolved.push_str(&val);
                }
                i = j + 1;
            }
            setp(&opts, "base", Value::str(&resolved));
        }
    }

    // An active feature is one this SDK generates. The options are pure data,
    // so no extend instance can carry another.
    let mut generated: Vec<String> = match getp(&config, "feature") {
        Value::Map(cm) => cm.borrow().iter().map(|(k, _)| k.clone()).collect(),
        _ => Vec::new(),
    };
    generated.sort();
    if let Value::Map(fm) = getp(&opts, "feature") {
        let mut names: Vec<String> = fm.borrow().iter().map(|(k, _)| k.clone()).collect();
        names.sort();
        for fname in names {
            let active = getpath(&["feature", fname.as_str(), "active"], &opts);
            if !generated.contains(&fname) && matches!(active, Value::Bool(true)) {
                let declared =
                    if generated.is_empty() { "none".to_string() } else { generated.join(", ") };
                return Err(refuse("feature_unknown", format!(
                    "{}: no feature is named '{}': the SDK generates {}", sdkname, fname, declared)));
            }
        }
    }

    // Refused without the credential the scheme needs, unless auth is off,
    // the client is in test mode, or the secrets feature supplies it later.
    let credential = match getp(&scheme, "credential") {
        Value::List(_) => getp(&scheme, "credential"),
        _ => getp(&config, "credential"),
    };
    let mut missing: Vec<String> = Vec::new();
    if let Value::List(cl) = credential {
        for n in cl.borrow().iter() {
            if let Value::Str(name) = n {
                if !matches!(getp(&opts, name), Value::Str(ref v) if !v.is_empty()) {
                    missing.push(name.clone());
                }
            }
        }
    }
    if !missing.is_empty() && !auth_suppressed && !testmode && !secrets_active(&opts) {
        return Err(refuse("auth_required", format!(
            "{}: the API requires a credential: set the {} option{}, or, for a client \
             that calls only endpoints needing no credential, pass \"auth\": Value::Null",
            sdkname, missing.join(" and "), if 1 < missing.len() { "s" } else { "" })));
    }

    let mut derived_scheme = Value::Noval;
    if let (Value::Map(_), false) = (&scheme, auth_suppressed) {
        let name = get_str(&scheme, "name").unwrap_or_default();
        if let Value::Map(_) = getp(&opts, "auth") {
            setp(&getp(&opts, "auth"), "scheme", Value::str(&name));
        }
        if Some("hmac".to_string()) == get_str(&scheme, "kind") && !testmode {
            if !matches!(getpath(&["feature", "hmac", "active"], &opts), Value::Bool(true)) {
                let inside = matches!(getpath(&["feature", "hmac"], &config), Value::Map(_));
                return Err(refuse("hmac_inactive", format!(
                    "{}: the auth scheme '{}' signs every request, and the hmac feature that signs {} \
                     choose another scheme with auth.scheme",
                    sdkname, name,
                    if inside { "is not active: set feature.hmac.active, or" } else { "is not in this SDK:" })));
            }
            if let Some(digest) = uncarried_digest(&scheme) {
                return Err(refuse("hmac_digest", digest_refusal(&sdkname, &name, &digest)));
            }
        }
        derived_scheme = vs::clone(&scheme);
    }

    if !sys_fetch.is_noval() {
        let sys = getp(&opts, "system");
        if let Value::Map(_) = sys {
            setp(&sys, "fetch", sys_fetch);
        } else {
            setp(&opts, "system", jo(vec![("fetch", sys_fetch)]));
        }
    }

    // Resolve the feature add-order: an explicit List order (above) wins, and
    // the names it leaves out follow it test-first, then sorted, so the outcome
    // is deterministic and `test` is the base transport of a map.
    if let Value::Map(fm) = getp(&opts, "feature") {
        let mut names: Vec<String> = fm
            .borrow()
            .iter()
            .map(|(k, _)| k.clone())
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
    let order_list =
        Value::list(feature_order.into_iter().map(|n| Value::str(n)).collect());

    let derived = jo(vec![("featureorder", order_list), ("testmode", Value::Bool(testmode))]);
    if !derived_scheme.is_noval() {
        setp(&derived, "scheme", derived_scheme);
    }
    setp(&opts, "__derived__", derived);

    *ctx.cleancfg.borrow_mut() = cleancfg.clone();

    // Again over the merged result: the config's own defaults can carry one.
    clean::clean_add_sensitive_cfg(&cleancfg, &without(&opts, &["clean", "__derived__"]));

    Ok(opts)
}

/// The secrets feature supplies the credential at the transport, after the
/// construction check and the auth step.
pub fn secrets_active(options: &Value) -> bool {
    matches!(getpath(&["feature", "secrets", "active"], options), Value::Bool(true))
}

// The digests the signer carries: the vendored crypto has SHA-256 alone.
const SIGN_DIGESTS: &[&str] = &["sha256"];

/// The first digest a signing scheme needs that this SDK cannot compute.
pub fn uncarried_digest(scheme: &Value) -> Option<String> {
    [getpath(&["hmac", "digest"], scheme), getpath(&["hmac", "body", "digest"], scheme)]
        .into_iter()
        .filter_map(|d| match d {
            Value::Str(s) => Some(s),
            _ => None,
        })
        .find(|d| !SIGN_DIGESTS.contains(&d.as_str()))
}

pub fn digest_refusal(sdkname: &str, scheme: &str, digest: &str) -> String {
    format!("{}: the auth scheme '{}' signs with {}, which this SDK's language does not \
        carry yet: choose another scheme with auth.scheme", sdkname, scheme, digest)
}

fn text(val: &Value, key: &str) -> String {
    get_str(val, key).unwrap_or_default()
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
    if matches!(getp(given, "auth"), Value::Null) || schemes.is_empty() {
        return Ok(Value::Noval);
    }

    let servers = list("servers");
    let server = match getp(given, "server") {
        Value::Str(named) => servers.iter().find(|s| text(s, "name") == named).cloned(),
        _ if text(given, "base").is_empty() => servers.first().cloned(),
        _ => None,
    };
    let asked = match getpath(&["auth", "scheme"], given) {
        Value::Str(s) => s,
        _ => String::new(),
    };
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
    let place = |auth: &Value| match getp(auth, "in") {
        Value::Str(s) if !s.is_empty() => s,
        _ => "header".to_string(),
    };
    let (own, primary) = (place(&getp(&found, "auth")), place(&getpath(&["options", "auth"], config)));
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

// The model's options for a feature sit beneath the caller's, key by key: a
// key the caller sets replaces the default whole, so a list is never merged.
fn feature_defaults(cfgfeature: &Value, feature: &Value) -> Option<Value> {
    if !feature.is_noval() && !matches!(feature, Value::Null | Value::Map(_)) {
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
            let named = matches!(given, Value::Map(_));
            if !matches!(dflt, Value::Map(_))
                || (!named && !given.is_noval() && !matches!(given, Value::Null))
                || (!named && !matches!(getp(&dflt, "active"), Value::Bool(true)))
            {
                continue;
            }
            let merged = vs::clone(&dflt);
            if let Value::Map(gm) = &given {
                for (k, v) in gm.borrow().iter() {
                    setp(&merged, k, v.clone());
                }
            }
            setp(&out, name, merged);
        }
    }
    Some(out)
}

// A copy of the clean block, or an empty one: merge lets a missing value
// replace everything merged before it, schema defaults included.
fn clean_block(opts: &Value) -> Value {
    match getp(opts, "clean") {
        Value::Map(_) => vs::clone(&getp(opts, "clean")),
        _ => Value::empty_map(),
    }
}

// The options to scan for secrets. The feature map is keyed by feature
// names, not field names, so it is scanned as a list: `secrets` must not
// make every setting of that feature a secret. Entity blocks hold entity
// settings and seeded records, never a credential, so none is scanned, and
// nor are rbac's rules, keyed by entity and operation names.
fn without(val: &Value, keys: &[&str]) -> Value {
    let out = Value::empty_map();
    if let Value::Map(m) = val {
        for (k, v) in m.borrow().iter() {
            if "entity" == k.as_str() || keys.contains(&k.as_str()) {
                continue;
            }
            let v = match (k.as_str(), v) {
                ("feature", Value::Map(fm)) => {
                    Value::list(fm.borrow().iter().map(|(fk, fv)| plain(fv, fk)).collect())
                }
                ("test", _) => plain(v, ""),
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
