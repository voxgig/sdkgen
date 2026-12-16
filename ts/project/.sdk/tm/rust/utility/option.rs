// ProjectName SDK utility: option

use std::rc::Rc;

use crate::core::context::Context;
use crate::core::helpers::setp;
use crate::core::schema::OPTION;
use crate::utility::jsonparse::json_parse;
use crate::utility::voxgigstruct as vs;
use crate::utility::voxgigstruct::Value;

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
    /// The value of an option that is off, as JSON.
    pub default: Option<&'static str>,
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
        default: None,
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
    pub scheme: OptionEntry,
    pub allowmethod: OptionEntry,
    pub allowop: OptionEntry,
}

pub static DERIVED: DerivedEntries = DerivedEntries {
    featureorder: OptionEntry { slot: SIZE, ..OptionEntry::BLANK },
    testmode: OptionEntry { slot: SIZE + 1, ..OptionEntry::BLANK },
    scheme: OptionEntry { slot: SIZE + 2, ..OptionEntry::BLANK },
    allowmethod: OptionEntry { slot: SIZE + 3, derive: Some(derive_allowmethod), ..OptionEntry::BLANK },
    allowop: OptionEntry { slot: SIZE + 4, derive: Some(derive_allowop), ..OptionEntry::BLANK },
};

fn derive_allowmethod(options: &Value) -> Value {
    allow_set(&walk(options, &path("allow.method")))
}

fn derive_allowop(options: &Value) -> Value {
    allow_set(&walk(options, &path("allow.op")))
}

/// The derived values, as make_options gives them to the table.
pub struct OptionDerived {
    pub featureorder: Vec<String>,
    pub testmode: bool,
    pub scheme: Value,
    pub allowmethod: Value,
    pub allowop: Value,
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
            options = client.options_map();
        }
    }
    if let Some(derive) = entry.derive {
        return derive(&options);
    }
    if !entry.active {
        return entry.default_value();
    }
    walk(&options, entry.path)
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
}

/// A feature's options in the shape its own model declares, wherever a project sets them.
pub fn feature_options(ctx: &Context, name: &str) -> Value {
    let out = Value::empty_map();
    if let Value::Map(given) = child(&option(ctx, entry("feature")), name) {
        for (key, val) in given.borrow().iter() {
            setp(&out, key, val.clone());
        }
    }
    let own: Vec<&OptionEntry> = OPTION.iter().filter(|entry| Some(name) == entry.feature).collect();
    let prefix = format!("{}.{}.", path("feature"), name);
    // Every moved key goes before any is restored, since options may swap paths.
    for entry in &own {
        let key = entry.key.unwrap_or_default();
        if entry.path.starts_with(&prefix) && entry.path != prefix.clone() + key {
            let first = entry.path[prefix.len()..].split('.').next().unwrap_or_default();
            vs::del_prop(out.clone(), &Value::str(first));
        }
    }
    for entry in &own {
        let val = option(ctx, *entry);
        if !val.is_noval() {
            setp(&out, entry.key.unwrap_or_default(), val);
        }
    }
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
    table.push(derived.scheme);
    table.push(derived.allowmethod);
    table.push(derived.allowop);
    table
}

/// Where a caller set a moved or retired option, the first by id, and whether it moved.
pub fn refused_option(opts: &Value) -> Option<(&'static OptionEntry, &'static str, bool)> {
    for entry in OPTION.iter() {
        if let Some(at) = entry.was.iter().find(|at| lookup(opts, at).is_some()) {
            return Some((entry, at, true));
        }
        if entry.retired.is_some() && lookup(opts, entry.path).is_some() {
            return Some((entry, entry.path, false));
        }
    }
    None
}

/// The names a comma-separated allow option lists, upper-cased.
pub fn allow_set(list: &Value) -> Value {
    let set = Value::empty_map();
    if let Value::Str(names) = list {
        for name in names.split(',').map(|name| name.trim().to_ascii_uppercase()) {
            if !name.is_empty() {
                setp(&set, &name, Value::Bool(true));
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
