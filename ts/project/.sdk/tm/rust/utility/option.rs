// ProjectName SDK utility: option

use std::rc::Rc;

use crate::core::context::Context;
use crate::core::helpers::{call_vfn, getp, ja, jo, setp};
use crate::core::schema::OPTION;
use crate::utility::jsonparse::json_parse;
use crate::utility::voxgigstruct as vs;
use crate::utility::voxgigstruct::Value;

/// A former form of an option, refused before validation: where it was set,
/// the kind of value it took there, and the code and words of the refusal.
pub struct OptionEarlier {
    pub at: &'static str,
    pub from: &'static str,
    pub code: &'static str,
    pub text: &'static str,
}

/// An option record as the schema carries it, or a value make_options derives.
pub struct OptionEntry {
    pub id: &'static str,
    pub slot: usize,
    pub path: &'static str,
    pub home: Option<&'static str>,
    pub was: &'static [&'static str],
    pub active: bool,
    pub required: bool,
    pub secret: bool,
    pub retired: Option<&'static str>,
    /// Why no scheme of the SDK reads a value set here.
    pub unused: Option<&'static str>,
    pub earlier: Option<OptionEarlier>,
    /// The value of an option that is off, or a list or integer an active
    /// option holds where the caller gives none, as JSON.
    pub default: Option<&'static str>,
    /// What a test gives the option where the model requires it, as JSON.
    pub example: Option<&'static str>,
    pub feature: Option<&'static str>,
    pub key: Option<&'static str>,
    pub(crate) derive: Option<fn(&Value) -> Value>,
}

impl OptionEntry {
    pub const BLANK: OptionEntry = OptionEntry {
        id: "",
        slot: 0,
        path: "",
        home: None,
        was: &[],
        active: false,
        required: false,
        secret: false,
        retired: None,
        unused: None,
        earlier: None,
        default: None,
        example: None,
        feature: None,
        key: None,
        derive: None,
    };

    pub fn default_value(&self) -> Value {
        match self.default {
            Some(text) => json_parse(text).expect("an option default is JSON"),
            None => Value::Noval,
        }
    }
}

const SIZE: usize = OPTION.len();

/// What make_options derives, in the slots after the options.
pub struct DerivedEntries {
    pub featureorder: OptionEntry,
    pub testmode: OptionEntry,
    pub set: OptionEntry,
    pub allowmethod: OptionEntry,
    pub allowop: OptionEntry,
    pub server: OptionEntry,
}

pub static DERIVED: DerivedEntries = DerivedEntries {
    featureorder: OptionEntry { slot: SIZE, ..OptionEntry::BLANK },
    testmode: OptionEntry { slot: SIZE + 1, ..OptionEntry::BLANK },
    set: OptionEntry { slot: SIZE + 2, ..OptionEntry::BLANK },
    allowmethod: OptionEntry { slot: SIZE + 3, derive: Some(derive_allowmethod), ..OptionEntry::BLANK },
    allowop: OptionEntry { slot: SIZE + 4, derive: Some(derive_allowop), ..OptionEntry::BLANK },
    // A base the caller gave wins over a point's servers; its variables fill theirs.
    server: OptionEntry { slot: SIZE + 5, derive: Some(derive_server), ..OptionEntry::BLANK },
};

fn derive_allowmethod(options: &Value) -> Value {
    allow_set(&entry("allow.method").map_or(Value::Noval, |entry| given(options, entry)))
}

fn derive_allowop(options: &Value) -> Value {
    allow_set(&entry("allow.op").map_or(Value::Noval, |entry| given(options, entry)))
}

fn derive_server(options: &Value) -> Value {
    let variable = entry("server.variable").map_or(Value::Noval, |entry| given(options, entry));
    jo(vec![("base", Value::Bool(true)), ("variable", variable)])
}

/// The derived values, as make_options gives them to the table.
pub struct OptionDerived {
    pub featureorder: Vec<String>,
    pub testmode: bool,
    pub set: Value,
    pub allowmethod: Value,
    pub allowop: Value,
    pub server: Value,
}

pub fn entry(id: &str) -> Option<&'static OptionEntry> {
    OPTION.iter().find(|entry| id == entry.id)
}

/// Where a caller sets an option, by its id.
pub fn path(id: &str) -> String {
    entry(id).map_or_else(|| id.to_string(), |entry| entry.path.to_string())
}

// Each feature's options by the key its source reads.
fn feature_entry(name: &str, key: &str) -> Option<&'static OptionEntry> {
    OPTION.iter().find(|entry| Some(name) == entry.feature && Some(key) == entry.key)
}

/// An option's value, from the table the client's context carries. A copy,
/// since what the table holds is what every request reads.
pub fn option<'a>(ctx: &Context, entry: impl Into<Option<&'a OptionEntry>>) -> Value {
    vs::clone(&held(ctx, entry))
}

// The table's own value, for a reader that keeps it as set up at construction.
pub(crate) fn held<'a>(ctx: &Context, entry: impl Into<Option<&'a OptionEntry>>) -> Value {
    let Some(entry) = entry.into() else {
        return Value::Noval;
    };
    let table = ctx.optable.borrow().clone();
    match table {
        Some(table) => slot(&table, entry.slot),
        None => untabled(ctx, entry),
    }
}

// A context built by hand has no table: its options map is read as
// make_options would read it, else its client's table, else its client's options.
fn untabled(ctx: &Context, entry: &OptionEntry) -> Value {
    let client = ctx.client();
    let mut options = ctx.options.borrow().clone();
    if options.is_nullish() {
        if let Some(client) = &client {
            if let Some(table) = client.optable() {
                return slot(&table, entry.slot);
            }
            options = client.options();
        }
    }
    if let Some(derive) = entry.derive {
        return derive(&options);
    }
    if !entry.active {
        return entry.default_value();
    }
    given(&options, entry)
}

// The value at an option's path, else the default make_options fills there.
fn given(options: &Value, entry: &OptionEntry) -> Value {
    match walk(options, entry.path) {
        Value::Noval if entry.active => entry.default_value(),
        val => val,
    }
}

fn slot(table: &Rc<Vec<Value>>, slot: usize) -> Value {
    table.get(slot).cloned().unwrap_or(Value::Noval)
}

pub fn config_option(ctx: &Context, entry: Option<&OptionEntry>) -> Value {
    match entry {
        Some(entry) => walk(&child(&ctx.config.borrow(), "options"), entry.path),
        None => Value::Noval,
    }
}

/// The option a caller sets at a path, as the config's `needs` names it.
pub fn option_at(ctx: &Context, path: &str) -> Value {
    option(ctx, OPTION.iter().find(|entry| entry.active && path == entry.path))
}

/// A feature's option by the key its source reads.
pub fn feature_option(ctx: &Context, name: &str, key: &str) -> Value {
    match feature_entry(name, key) {
        Some(entry) => option(ctx, entry),
        None => child(&child(&option(ctx, entry("feature")), name), key),
    }
}

pub fn feature_path(name: &str, key: &str) -> String {
    match feature_entry(name, key) {
        Some(entry) => entry.path.to_string(),
        None => format!("{}.{}.{}", path("feature"), name, key),
    }
}

/// One predicate for the constructor's credential check and the mark a call carries.
pub fn secrets_active(ctx: &Context) -> bool {
    Value::Bool(true) == feature_option(ctx, "secrets", "active")
        || Value::Bool(true) == feature_option(ctx, "station", "active")
}

/// A feature's options by the keys its source reads, a dotted key as a member.
pub fn feature_options(ctx: &Context, name: &str) -> Value {
    let mut out = match child(&option(ctx, entry("feature")), name) {
        given @ Value::Map(_) => given,
        _ => Value::empty_map(),
    };
    let own: Vec<&OptionEntry> = OPTION.iter().filter(|entry| Some(name) == entry.feature).collect();
    let prefix = format!("{}.{}.", path("feature"), name);
    // Every path a key replaces goes before any key is placed: a key may be another's path.
    for entry in &own {
        let key = entry.key.unwrap_or_default();
        if entry.path.starts_with(&prefix) && entry.path != prefix.clone() + key {
            let keys: Vec<&str> = entry.path[prefix.len()..].split('.').collect();
            out = without(&out, &keys);
        }
    }
    for entry in &own {
        let val = option(ctx, *entry);
        if !val.is_noval() {
            let keys: Vec<&str> = entry.key.unwrap_or_default().split('.').collect();
            out = within(&out, &keys, val);
        }
    }
    out
}

// A copy of a map without the value at a path, and without a map that held only it.
fn without(map: &Value, keys: &[&str]) -> Value {
    let Value::Map(m) = map else {
        return map.clone();
    };
    if !m.borrow().contains_key(keys[0]) {
        return map.clone();
    }
    let inner = if 1 == keys.len() { Value::Noval } else { without(&child(map, keys[0]), &keys[1..]) };
    let out = Value::empty_map();
    for (k, v) in m.borrow().iter() {
        if k != keys[0] {
            setp(&out, k, v.clone());
        } else if !(inner.is_noval() || matches!(&inner, Value::Map(im) if im.borrow().is_empty())) {
            setp(&out, k, inner.clone());
        }
    }
    out
}

// A copy of a map with a value at a path, making the maps on the way.
fn within(map: &Value, keys: &[&str], val: Value) -> Value {
    let out = Value::empty_map();
    if let Value::Map(m) = map {
        for (k, v) in m.borrow().iter() {
            setp(&out, k, v.clone());
        }
    }
    let placed = if 1 == keys.len() { val } else { within(&child(&out, keys[0]), &keys[1..], val) };
    setp(&out, keys[0], placed);
    out
}

/// Each option read once at its path, or its default where it is off, then the derived values.
pub fn make_option_table(opts: &Value, derived: OptionDerived) -> Vec<Value> {
    let mut table: Vec<Value> = OPTION
        .iter()
        .map(|entry| if entry.active { walk(opts, entry.path) } else { entry.default_value() })
        .collect();
    table.push(Value::list(derived.featureorder.into_iter().map(Value::str).collect()));
    table.push(Value::Bool(derived.testmode));
    table.push(derived.set);
    table.push(derived.allowmethod);
    table.push(derived.allowop);
    table.push(derived.server);
    table
}

/// A refusal of an option set in a former form or path, retired or unused: its code,
/// the path a caller set, and the words that follow it.
pub struct Refusal {
    pub code: &'static str,
    pub at: String,
    pub text: String,
}

/// The refusal for the deepest path a caller set in a former form or path, or at
/// all where retired or unused, the first by slot of paths as deep.
pub fn refused_option(opts: &Value) -> Option<Refusal> {
    let mut refused: Option<Refusal> = None;
    let deeper = |refused: &Option<Refusal>, at: &str| match refused {
        None => true,
        Some(prior) => depth(&prior.at) < depth(at),
    };
    for entry in OPTION.iter() {
        if let Some(earlier) = &entry.earlier {
            if deeper(&refused, earlier.at)
                && former(lookup(opts, earlier.at).as_ref(), earlier.at, earlier.from)
            {
                refused = Some(Refusal {
                    code: earlier.code,
                    at: earlier.at.to_string(),
                    text: earlier.text.to_string(),
                });
            }
        }
        for at in entry.was.iter().filter(|_| entry.active) {
            if deeper(&refused, at) && lookup(opts, at).is_some() {
                refused = Some(Refusal {
                    code: "option_moved",
                    at: at.to_string(),
                    text: format!("has moved: set {} instead", moved_to(at)),
                });
            }
        }
        if let Some(reason) = entry.retired {
            if deeper(&refused, entry.path) && lookup(opts, entry.path).is_some() {
                refused = Some(Refusal {
                    code: "option_retired",
                    at: entry.path.to_string(),
                    text: format!("is retired: {}", reason),
                });
            }
        }
        if let Some(reason) = entry.unused {
            for at in std::iter::once(&entry.path).chain(entry.was.iter()) {
                if deeper(&refused, at) && lookup(opts, at).is_some() && moved_to(at).is_empty() {
                    refused = Some(Refusal {
                        code: "option_unused",
                        at: at.to_string(),
                        text: format!("is not used: {}", reason),
                    });
                }
            }
        }
    }
    refused
}

fn depth(path: &str) -> usize {
    path.split('.').count()
}

// A value of the kind an option's former form took. A map where the options
// now sit beneath the same path is the former form only with a key of its own.
fn former(val: Option<&Value>, at: &str, from: &str) -> bool {
    let Some(val) = val else {
        return false;
    };
    if kind_of(val) != from {
        return false;
    }
    if "map" != from {
        return true;
    }
    let under = format!("{}.", at);
    let keys: Vec<&str> = OPTION
        .iter()
        .filter(|entry| entry.active && entry.path.starts_with(&under))
        .map(|entry| entry.path[under.len()..].split('.').next().unwrap_or_default())
        .collect();
    match val {
        Value::Map(m) => keys.is_empty() || m.borrow().keys().any(|key| !keys.contains(&key.as_str())),
        _ => false,
    }
}

// Where an option set at a former path is set now: each option that names it.
fn moved_to(at: &str) -> String {
    let mut paths: Vec<&str> =
        OPTION.iter().filter(|entry| entry.active && entry.was.contains(&at)).map(|entry| entry.path).collect();
    paths.sort();
    paths.join(" or ")
}

/// A value's kind as the table's former forms name it.
pub fn kind_of(val: &Value) -> &'static str {
    match val {
        Value::Null => "null",
        Value::List(_) => "list",
        Value::Map(_) => "map",
        Value::Str(_) => "string",
        Value::Num(_) => "number",
        Value::Bool(_) => "boolean",
        _ => "other",
    }
}

// The slot carrying a kind's credential: Basic's `user`, a signing key's `id`.
fn credential_slot(kind: &str) -> Option<&'static str> {
    match kind {
        "apikey" => Some("key"),
        "bearer" | "client" | "refresh" => Some("token"),
        "basic" => Some("user"),
        "hmac" => Some("id"),
        _ => None,
    }
}

/// The client's set of schemes, none where auth is off; `declared_set` either way.
pub fn auth_set(ctx: &Context) -> Value {
    if Value::Bool(false) == option(ctx, entry("auth.active")) {
        return Value::Noval;
    }
    declared_set(ctx)
}

// The table's own set, which the signer holds its format in.
pub fn declared_set(ctx: &Context) -> Value {
    match held(ctx, &DERIVED.set) {
        set @ Value::Map(_) => set,
        _ => match child(&ctx.config.borrow(), "sets") {
            Value::List(sets) => sets.borrow().first().cloned().unwrap_or(Value::Noval),
            _ => Value::Noval,
        },
    }
}

/// A credential's value: what the secrets feature resolved, else the option's.
pub fn held_option(ctx: &Context, id: Option<&str>) -> Value {
    let Some(id) = id else {
        return Value::Noval;
    };
    let secrets = getp(&ctx.shared.borrow(), "secrets");
    let held = match secrets {
        Value::Func(_) => call_vfn(&secrets, &ja(vec![Value::str("credential"), Value::str(id)])),
        _ => Value::Noval,
    };
    match held {
        Value::Str(s) if !s.is_empty() => Value::Str(s),
        _ => option(ctx, entry(id)),
    }
}

/// Unused here, kept for a project's own code: the set's first scheme, a slot's option.
pub fn auth_scheme(ctx: &Context) -> Value {
    if Value::Bool(false) == option(ctx, entry("auth.active")) {
        return Value::Noval;
    }
    declared_scheme(ctx)
}

pub fn declared_scheme(ctx: &Context) -> Value {
    let first = match child(&declared_set(ctx), "scheme") {
        Value::List(schemes) => schemes.borrow().first().cloned().unwrap_or(Value::Noval),
        _ => Value::Noval,
    };
    let name = child(&first, "name");
    match child(&ctx.config.borrow(), "schemes") {
        Value::List(schemes) => {
            schemes.borrow().iter().find(|s| name == child(s, "name")).cloned().unwrap_or(first)
        }
        _ => first,
    }
}

/// The id of the option a slot of a scheme reads; the credential's slot by default.
pub fn slot_id(scheme: &Value, slot: Option<&str>) -> Option<String> {
    let kind = match child(scheme, "kind") {
        Value::Str(kind) => kind,
        _ => String::new(),
    };
    let slot = slot.or_else(|| credential_slot(&kind))?;
    match child(&child(scheme, "slot"), slot) {
        Value::Str(id) => Some(id),
        _ => None,
    }
}

pub fn slot_option(ctx: &Context, scheme: &Value, slot: Option<&str>) -> Value {
    match slot_id(scheme, slot) {
        Some(id) => option(ctx, entry(&id)),
        None => Value::Noval,
    }
}

/// An allow option as a refusal quotes it: its names joined by commas.
pub fn allow_text(list: &Value) -> String {
    match list {
        Value::List(names) => names
            .borrow()
            .iter()
            .map(|name| match name {
                Value::Str(s) => s.clone(),
                _ => String::new(),
            })
            .collect::<Vec<_>>()
            .join(","),
        _ => String::new(),
    }
}

/// The names an allow option lists, upper-cased.
pub fn allow_set(list: &Value) -> Value {
    let set = Value::empty_map();
    if let Value::List(names) = list {
        for name in names.borrow().iter() {
            if let Value::Str(name) = name {
                let name = name.trim().to_ascii_uppercase();
                if !name.is_empty() {
                    setp(&set, &name, Value::Bool(true));
                }
            }
        }
    }
    set
}

pub fn allows(set: &Value, item: &str) -> bool {
    match set {
        Value::Map(names) => !item.is_empty() && names.borrow().contains_key(&item.to_ascii_uppercase()),
        _ => false,
    }
}

/// The value at a dotted path through nested maps; a stored null stays null.
pub fn walk(node: &Value, path: &str) -> Value {
    lookup(node, path).unwrap_or(Value::Noval)
}

/// The value at a dotted path, where it is set, null included.
pub fn lookup(node: &Value, path: &str) -> Option<Value> {
    let mut node = node.clone();
    for key in path.split('.') {
        let next = match &node {
            Value::Map(map) => map.borrow().get(key).cloned(),
            _ => None,
        };
        node = next?;
    }
    Some(node)
}

fn child(node: &Value, key: &str) -> Value {
    match node {
        Value::Map(map) => map.borrow().get(key).cloned().unwrap_or(Value::Noval),
        _ => Value::Noval,
    }
}
