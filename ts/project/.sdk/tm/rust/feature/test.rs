
use std::cell::RefCell;
use std::rc::Rc;

use crate::core::context::Context;
use crate::core::error::ProjectNameError;
use crate::core::helpers::{getp, getpath, jo, json_thunk, rand_int, setp, to_map};
use crate::core::types::{Feature, FetcherFn};
use crate::feature::support::*;
use crate::utility::binary::wire_text;
use crate::utility::media::bytes_value;
use crate::utility::param::param_value;
use crate::utility::transfer::STAND_IN;
use crate::utility::voxgigstruct as vs;
use crate::utility::voxgigstruct::Value;

pub mod store;

use store::{slot_kind, ByteStore, SlotKind};

pub struct TestFeature {
    pub name: String,
    pub active: bool,
    pub add_opts: Option<Value>,
    options: Value,
    pub store: ByteStore,
}

impl TestFeature {
    pub fn new() -> TestFeature {
        TestFeature {
            name: "test".to_string(),
            active: true,
            add_opts: None,
            options: Value::Noval,
            store: ByteStore::default(),
        }
    }
}

// The record a slot point names by its path parameters. A point with none
// names the entity's one record: the first by key, where more are held.
fn slot_record(ctx: &Rc<Context>, entmap: &Value) -> Value {
    let names = store::path_params(&ctx.point.borrow());
    let ent = if names.is_empty() {
        match vs::keysof_vec(entmap).first() {
            Some(first) => vs::get_prop(entmap, &Value::str(first), Value::Noval),
            None => Value::Noval,
        }
    } else {
        let args = Value::empty_map();
        for name in names {
            setp(&args, &name, param_value(ctx, &ctx.point.borrow().clone(), &name));
        }
        vs::get_elem(&matching(ctx, entmap, &args), &Value::Num(0.0), Value::Noval)
    };
    if let Value::Map(_) = &ent {
        vs::del_prop(ent.clone(), &Value::str("$KEY"));
        return ent;
    }
    Value::Noval
}

// A multipart write fills its slots after the record it names is written.
fn with_parts(
    store: &ByteStore,
    ctx: &Rc<Context>,
    entity: &str,
    id: &Value,
    fetchdef: &Value,
    kind: &Option<SlotKind>,
    answer: Value,
) -> Result<Value, ProjectNameError> {
    if Some(SlotKind::Parts) == *kind && !store.parts(ctx, entity, id, fetchdef)? {
        return Ok(store::bad_request());
    }
    Ok(answer)
}

/// The key a list's response transform
/// ["`$EACH`", "body", {"`$MERGE`": "`.<key>`"}] reads each item's record under.
fn item_envelope_key(restf: &Value) -> Option<String> {
    let spec = restf.as_list()?.borrow();
    if spec.len() != 3 || spec[0].as_str() != Some("`$EACH`") || spec[1].as_str() != Some("body") {
        return None;
    }
    let merge = vs::get_prop(&spec[2], &Value::str("`$MERGE`"), Value::Noval);
    let key = merge.as_str()?.strip_prefix("`.")?.strip_suffix('`')?;
    if key.is_empty() || key.contains(|c: char| c == '.' || c == '`' || c == '$') {
        return None;
    }
    Some(key.to_string())
}

fn envelope(ctx: &Rc<Context>, data: Value) -> Value {
    if data.is_noval() || data.is_null() {
        return data;
    }
    let restf = crate::core::helpers::getpath(&["transform", "res"], &ctx.point.borrow());
    if let (Some(key), Value::List(items)) = (item_envelope_key(&restf), &data) {
        let wrapped: Vec<Value> = items
            .borrow()
            .iter()
            .map(|item| jo(vec![(key.as_str(), item.clone())]))
            .collect();
        return Value::list(wrapped);
    }
    if let Value::Str(spec) = restf {
        // Rebuild whatever nesting the transform unwraps: a GraphQL op unwraps
        // `body.data.<field>`, not just one envelope property.
        if let Some(inner) = spec.strip_prefix("`body.").and_then(|r| r.strip_suffix('`')) {
            if !inner.is_empty() {
                let mut out = data;
                for seg in inner.split('.').rev() {
                    out = jo(vec![(seg, out)]);
                }
                return out;
            }
        }
    }
    data
}

fn respond(ctx: &Rc<Context>, status: i64, data: Value, extra: Vec<(&str, Value)>) -> Value {
    let payload = envelope(ctx, data);
    let out = jo(vec![
        ("status", Value::Num(status as f64)),
        ("statusText", Value::str("OK")),
        ("json", json_thunk(payload)),
        // Bytes, not text: the mock offers no text.
        ("body", bytes_value(STAND_IN)),
    ]);
    for (k, v) in extra {
        setp(&out, k, v);
    }
    out
}

fn held(src: &Value, key: &str) -> bool {
    let v = getp(src, key);
    !v.is_noval() && !v.is_null() && v != Value::str("__UNDEFINED__")
}

fn point_terminal(p: &Value) -> bool {
    match getp(p, "parts") {
        Value::List(l) => match l.borrow().last() {
            Some(Value::Str(s)) => s.starts_with('{'),
            _ => false,
        },
        _ => false,
    }
}

fn point_depth(p: &Value) -> usize {
    match getp(p, "parts") {
        Value::List(l) => l.borrow().len(),
        _ => 0,
    }
}

fn action_of(point: &Value) -> Value {
    getpath(&["select", "$action"], point)
}

// The entity's own endpoint: one that no action names, then a terminal
// `{param}`, which marks a record route, then the shallower path (the same
// rule as make_point).
fn pick_point(points: &Value) -> Value {
    let all: Vec<Value> = match points {
        Value::List(l) => l.borrow().clone(),
        _ => return Value::Noval,
    };
    let plain: Vec<Value> = all.iter().filter(|p| action_of(p).is_nullish()).cloned().collect();
    let list = if plain.is_empty() { all } else { plain };
    let mut point = match list.first() {
        Some(p) => p.clone(),
        None => return Value::Noval,
    };
    for cand in list.iter().skip(1) {
        if point_terminal(cand) != point_terminal(&point) {
            if point_terminal(cand) {
                point = cand.clone();
            }
        } else if point_depth(cand) < point_depth(&point) {
            point = cand.clone();
        }
    }
    point
}

fn reqd_names(point: &Value, kind: &str) -> Vec<String> {
    let mut names = vec![];
    if let Value::List(l) = getpath(&["args", kind], point) {
        for arg in l.borrow().iter() {
            if let (Value::Bool(true), Value::Str(name)) = (getp(arg, "reqd"), getp(arg, "name")) {
                names.push(name.to_string());
            }
        }
    }
    names
}

// The record the mock keeps: the request data without `$body`, which only the
// wire carries, and `$action`.
fn record(ctx: &Rc<Context>) -> Value {
    let out = vs::clone(&ctx.reqdata.borrow());
    for name in ["$body", "$action"] {
        vs::del_prop(out.clone(), &Value::str(name));
    }
    out
}

// Merges what a call gives into a stored record. A list takes the stored one's
// place, where struct's merge joins the two item by item.
fn take_over(held: &Value, given: &Value) -> Value {
    clear_lists(held, given);
    vs::merge(&Value::list(vec![held.clone(), given.clone()]), None)
}

fn clear_lists(held: &Value, given: &Value) {
    let Value::Map(sent) = given else { return };
    for (key, val) in sent.borrow().iter() {
        match (getp(held, key), val) {
            (Value::List(_), Value::List(_)) => setp(held, key, Value::empty_list()),
            (old @ Value::Map(_), Value::Map(_)) => clear_lists(&old, val),
            _ => {}
        }
    }
}

// The stored records a call means. The route it took may ask for more than
// the one build_args reads, or take it from the entity. Most seeds name no
// parent, so that rules out only a record that holds another value.
fn matching(ctx: &Rc<Context>, entmap: &Value, args: &Value) -> Value {
    let found = vs::select(entmap, &build_args(ctx, args));
    let point = ctx.point.borrow().clone();
    if point.is_nullish() || !action_of(&point).is_nullish() {
        return found;
    }

    let mut needs: Vec<(String, String)> = vec![];
    for kind in ["params", "query"] {
        let list = match getpath(&["args", kind], &point) {
            Value::List(list) => list.borrow().clone(),
            _ => continue,
        };
        for arg in list {
            let name = match getp(&arg, "name") {
                Value::Str(name) if "id" != name => name,
                _ => continue,
            };
            let val = if "query" == kind { getp(args, &name) } else { param_value(ctx, &point, &name) };
            if Some(true) == getp(&arg, "reqd").as_bool() && !val.is_nullish() {
                needs.push((name, wire_text(&val)));
            }
        }
    }

    let entname = ctx.op.borrow().entity.clone();
    let idfrom = getpath(&["entity", &entname, "id", "from"], &ctx.config.borrow());
    let holds = |ent: &Value| {
        needs.iter().all(|(name, val)| {
            let mut texts = vec![getp(ent, name)];
            if let Value::Str(path) = getp(&idfrom, name) {
                texts.push(vs::get_path(ent, &Value::Str(path), None));
            }
            texts.retain(|one| !one.is_nullish() && !vs::is_node(one));
            texts.is_empty() || texts.iter().any(|one| *val == wire_text(one))
        })
    };
    match &found {
        Value::List(list) => {
            Value::list(list.borrow().iter().filter(|ent| holds(ent)).cloned().collect())
        }
        _ => found,
    }
}

// An id is compared as text: the call or the record may hold it as a number.
fn id_forms(val: &Value) -> Vec<Value> {
    let text = wire_text(val);
    if !text.is_empty() && text.bytes().all(|b| b.is_ascii_digit()) {
        return vec![jo(vec![("`$LIKE`", Value::str(format!("^{}$", text)))])];
    }
    match val {
        Value::Num(_) => vec![val.clone(), Value::str(text)],
        _ => vec![val.clone()],
    }
}

fn build_args(ctx: &Rc<Context>, args: &Value) -> Value {
    let op = ctx.op.borrow().clone();
    let opname = op.name.clone();
    let entname = match ctx.entity() {
        Some(e) => e.get_name(),
        None => op.entity.clone(),
    };

    let points = crate::core::helpers::getpath(
        &["entity", &entname, "op", &opname, "points"],
        &ctx.config.borrow(),
    );
    let point = pick_point(&points);

    // Path AND query: a path-only read misses a query-addressed record
    // (e.g. GET /result?trace_id=), which has no path param at all.
    let reqd = [reqd_names(&point, "params"), reqd_names(&point, "query")].concat();

    let qand = Value::empty_list();
    let q = jo(vec![("`$AND`", qand.clone())]);

    let config = ctx.config.borrow().clone();
    let idfrom = crate::core::helpers::getpath(&["entity", &entname, "id", "from"], &config);

    let mut names: Vec<String> = match args {
        Value::Map(_) => vs::keysof_vec(args),
        _ => vec![],
    };

    // With no id in the call, the entity's held id (or composite parts) stands in.
    if !held(args, "id") {
        let parts: Vec<String> = match crate::core::helpers::getpath(&["entity", &entname, "id", "parts"], &config) {
            Value::List(l) => l.borrow().iter().map(|p| match p {
                Value::Str(s) => s.to_string(),
                other => vs::stringify(other, None, false),
            }).collect(),
            _ if opname == "list" => vec![],
            _ => vec!["id".to_string()],
        };
        let mtch = ctx.mtch.borrow().clone();
        let data = ctx.data.borrow().clone();
        for pname in parts {
            if !names.contains(&pname) && (held(&mtch, &pname) || held(&data, &pname)) {
                names.push(pname);
            }
        }
    }

    for key in names {
        if key == "id" || reqd.contains(&key) {
            let v = param_value(ctx, &ctx.point.borrow().clone(), &key);
            let ka = getp(&op.alias, &key);

            let mut qor: Vec<Value> = vec![];
            for form in id_forms(&v) {
                qor.push(jo(vec![(key.as_str(), form.clone())]));
                if let Value::Str(kas) = &ka {
                    qor.push(jo(vec![(kas.as_str(), form.clone())]));
                }

                // An alternative, never a replacement: a seed keeping the
                // parameter flat is still found.
                if let Value::Str(kf) = getp(&idfrom, &key) {
                    if kf.as_str() != key.as_str() {
                        let mut nest = form.clone();
                        for seg in kf.split('.').rev() {
                            nest = jo(vec![(seg, nest)]);
                        }
                        qor.push(nest);
                    }
                }
            }

            if let Value::List(l) = &qand {
                l.borrow_mut().push(jo(vec![("`$OR`", Value::list(qor))]));
            }
        }
    }

    {
        let ctrl = ctx.ctrl.borrow().clone();
        let c = ctrl.borrow();
        if c.has_explain() {
            setp(&c.explain, "test", jo(vec![("query", q.clone())]));
        }
    }

    q
}

// The entity's declared identity field (`entity.id.field`), where it names
// one other than the `id` every record already carries.
fn declared_id_field(config: &Value, entname: &str) -> Option<String> {
    match crate::core::helpers::getpath(&["entity", entname, "id", "field"], config) {
        Value::Str(f) if !f.is_empty() && f.as_str() != "id" => Some(f.to_string()),
        _ => None,
    }
}

// The keys besides `id` a record is found by: declared field, then route
// parameter.
fn own_id_fields(config: &Value, entname: &str) -> Vec<String> {
    let mut out: Vec<String> = vec![];
    for field in declared_id_field(config, entname).into_iter().chain([route_id_field(config, entname)]) {
        if field != "id" && !out.contains(&field) {
            out.push(field);
        }
    }
    out
}

// The parameter the entity's own route ends in, else the one query parameter
// it requires. A route that ends in a literal gives its last parameter, where
// no operation has a better answer.
fn route_id_field(config: &Value, entname: &str) -> String {
    let mut fallback: Option<String> = None;
    for opname in ["load", "remove", "update", "patch"] {
        let best = pick_point(&getpath(&["entity", entname, "op", opname, "points"], config));
        let last = store::path_params(&best).pop();
        if let (true, Some(name)) = (point_terminal(&best), &last) {
            return name.clone();
        }
        let mut reqd = reqd_names(&best, "query");
        if reqd.len() == 1 {
            return reqd.remove(0);
        }
        fallback = fallback.or(last);
    }
    fallback.unwrap_or_else(|| "id".to_string())
}

fn test_fetch(
    entity: &Value,
    store: &ByteStore,
    ctx: &Rc<Context>,
    _fullurl: &str,
    fetchdef: &Value,
) -> Result<Value, ProjectNameError> {
    let op = ctx.op.borrow().clone();
    // A record created for an entity nothing seeded is kept for the next call.
    let entmap = match to_map(&getp(entity, &op.entity)) {
        Value::Map(m) => Value::Map(m),
        _ => {
            let made = Value::empty_map();
            setp(entity, &op.entity, made.clone());
            made
        }
    };

    let loads = getp(&getp(&getp(&getp(&ctx.config.borrow(), "entity"), &op.entity), "op"), "load");
    let kind = slot_kind(&ctx.point.borrow(), &op.name, &getp(&loads, "points"));
    if let Some(way @ (SlotKind::Read | SlotKind::Write)) = kind {
        let ent = slot_record(ctx, &entmap);
        if ent.is_noval() {
            return Ok(respond(ctx, 404, Value::Noval, vec![("statusText", Value::str("Not found"))]));
        }
        return store.answer(ctx, &op.entity, &ent, fetchdef, way);
    }

    match op.name.as_str() {
        "load" => {
            let found = matching(ctx, &entmap, &ctx.reqmatch.borrow().clone());
            let ent = vs::get_elem(&found, &Value::Num(0.0), Value::Noval);
            if ent.is_noval() || ent.is_null() {
                return Ok(respond(ctx, 404,
                    Value::Noval,
                    vec![("statusText", Value::str("Not found"))],
                ));
            }
            vs::del_prop(ent.clone(), &Value::str("$KEY"));
            Ok(respond(ctx, 200, vs::clone(&ent), vec![]))
        }

        "list" => {
            let found = matching(ctx, &entmap, &ctx.reqmatch.borrow().clone());
            if found.is_noval() || found.is_null() {
                return Ok(respond(ctx, 404,
                    Value::Noval,
                    vec![("statusText", Value::str("Not found"))],
                ));
            }
            if let Value::List(l) = &found {
                for item in l.borrow().iter() {
                    vs::del_prop(item.clone(), &Value::str("$KEY"));
                }
            }
            Ok(respond(ctx, 200, vs::clone(&found), vec![]))
        }

        "update" | "patch" => {
            let rec = record(ctx);
            let found = matching(ctx, &entmap, &rec);
            let ent = vs::get_elem(&found, &Value::Num(0.0), Value::Noval);
            if ent.is_noval() || ent.is_null() {
                // update miss: 404, never another record
                return Ok(respond(ctx, 404,
                    Value::Noval,
                    vec![("statusText", Value::str("Not found"))],
                ));
            }
            if let (Value::Map(_), Value::Map(_)) = (&ent, &rec) {
                take_over(&ent, &rec);
            }
            vs::del_prop(ent.clone(), &Value::str("$KEY"));
            let id = getp(&ent, "id");
            with_parts(store, ctx, &op.entity, &id, fetchdef, &kind, respond(ctx, 200, vs::clone(&ent), vec![]))
        }

        "remove" => {
            let found = matching(ctx, &entmap, &ctx.reqmatch.borrow().clone());
            let ent = vs::get_elem(&found, &Value::Num(0.0), Value::Noval);
            // Remove only the first matched entity. If nothing matches,
            // succeed as a no-op rather than erroring. An action has an
            // endpoint of its own, which leaves the record.
            if let (Value::Map(_), true) = (&ent, action_of(&ctx.point.borrow()).is_nullish()) {
                let id = getp(&ent, "id");
                vs::del_prop(entmap, &id);
            }
            Ok(respond(ctx, 200, Value::Noval, vec![]))
        }

        "create" => {
            let _ = build_args(ctx, &ctx.reqdata.borrow().clone());
            let mut id = param_value(ctx, &ctx.point.borrow().clone(), "id");
            if id.is_noval() || id.is_null() {
                id = Value::str(format!(
                    "{:04x}{:04x}{:04x}{:04x}",
                    rand_int(0x10000),
                    rand_int(0x10000),
                    rand_int(0x10000),
                    rand_int(0x10000)
                ));
            }

            let mut ent = record(ctx);
            let stored = match action_of(&ctx.point.borrow()) {
                action if action.is_nullish() => Value::Noval,
                _ => vs::get_prop(&entmap, &id, Value::Noval),
            };
            if let (Value::Map(_), Value::Map(_)) = (&stored, &ent) {
                ent = take_over(&stored, &ent);
            }
            if let Value::Map(_) = &ent {
                setp(&ent, "id", id.clone());
                for id_field in own_id_fields(&ctx.config.borrow(), &op.entity) {
                    if getp(&ent, &id_field).is_noval() || getp(&ent, &id_field).is_null() {
                        setp(&ent, &id_field, id.clone());
                    }
                }
                vs::set_prop(entmap.clone(), &id, ent.clone());
                vs::del_prop(ent.clone(), &Value::str("$KEY"));
                let out = respond(ctx, 200, vs::clone(&ent), vec![]);
                return with_parts(store, ctx, &op.entity, &id, fetchdef, &kind, out);
            }
            Ok(respond(ctx, 200, ent, vec![]))
        }

        _ => Ok(respond(ctx, 404,
            Value::Noval,
            vec![("statusText", Value::str("Unknown operation"))],
        )),
    }
}

// make_netsim wraps a transport with simulated network conditions: latency
// (fixed or {min,max}), a budget of first-N failures (`failTimes` ->
// `failStatus`), first-N connection errors (`errorTimes`), or a hard
// `offline` outage. Counter-driven, so simulations are deterministic
// across a test.
fn make_netsim(net: Value, inner: FetcherFn) -> FetcherFn {
    let netcalls = Rc::new(RefCell::new(0i64));
    let waits = net.clone();
    let faults = crate::utility::transfer::body_faults(&getp(&net, "body"), Rc::new(move |ms| {
        fwait(&waits, &Value::Noval, ms as i64);
    }));

    Rc::new(move |ctx, url, fetchdef| {
        let call = {
            let mut n = netcalls.borrow_mut();
            *n += 1;
            *n
        };

        let pick_latency = || -> i64 {
            let l = getp(&net, "latency");
            if l.is_noval() || l.is_null() {
                return 0;
            }
            if let Value::Map(_) = l {
                let min = fopt_int(&l, "min", 0);
                let max = fopt_int(&l, "max", min);
                if max <= min {
                    return min;
                }
                return min + ((max - min) >> 1);
            }
            fopt_int(&net, "latency", 0).max(0)
        };

        let sleep = |ms: i64| -> Result<(), ProjectNameError> {
            if fwait(&net, fetchdef, ms) {
                return Err(ctx.make_error("request_aborted", "request aborted"));
            }
            Ok(())
        };

        if fopt_bool(&net, "offline", false) {
            sleep(pick_latency())?;
            return Err(ctx.make_error(
                "netsim_offline",
                &format!("Simulated network offline (URL was: \"{}\")", url),
            ));
        }
        if call <= fopt_int(&net, "errorTimes", 0) {
            sleep(pick_latency())?;
            return Err(ctx.make_error(
                "netsim_conn",
                &format!("Simulated connection error (call {})", call),
            ));
        }
        if call <= fopt_int(&net, "failTimes", 0) {
            sleep(pick_latency())?;
            let status = fopt_int(&net, "failStatus", 503);
            return Ok(jo(vec![
                ("status", Value::Num(status as f64)),
                ("statusText", Value::str("Simulated Failure")),
                ("body", bytes_value(STAND_IN)),
                ("json", json_thunk(Value::Noval)),
                ("headers", Value::empty_map()),
            ]));
        }
        sleep(pick_latency())?;
        faults.apply(ctx, fetchdef, inner(ctx, url, fetchdef))
    })
}

impl Feature for TestFeature {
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
        self.options = options.clone();

        let entity = match to_map(&getp(options, "entity")) {
            Value::Map(m) => Value::Map(m),
            _ => Value::empty_map(),
        };

        if let Some(client) = ctx.client() {
            *client.mode.borrow_mut() = "test".to_string();
        }

        // Ensure entity ids are correct.
        let config = ctx.config.borrow().clone();
        let mut fix_ids = |key: &Value, val: &Value, _parent: &Value, path: &[String]| -> Value {
            if path.len() == 2 {
                if let Value::Map(_) = val {
                    if let Value::Str(k) = key {
                        setp(val, "id", Value::str(k.clone()));
                        let declared = declared_id_field(&config, &path[0]);
                        for id_field in own_id_fields(&config, &path[0]) {
                            // A seed that says what its route's parameter holds keeps it.
                            let had = getp(val, &id_field);
                            if had.is_noval() || had.is_null() || declared.as_ref() == Some(&id_field) {
                                setp(val, &id_field, Value::str(k.clone()));
                            }
                        }
                    }
                }
            }
            val.clone()
        };
        vs::walk(entity.clone(), Some(&mut fix_ids), None, None);

        self.store = ByteStore::default();
        self.store.seed(&getp(options, "binary"));
        // The store, reached from a test through the client's utility.
        {
            let util = ctx.util();
            let custom = util.custom.borrow().clone();
            let seeder = self.store.clone();
            setp(&custom, "testSeedSlots", crate::core::helpers::vfn(move |seeds| {
                seeder.seed(seeds);
                Value::Noval
            }));
            let viewer = self.store.clone();
            setp(&custom, "testSlots", crate::core::helpers::vfn(move |_| viewer.describe()));
        }

        let entity_fixture = entity;
        let store = self.store.clone();
        let test_fetcher: FetcherFn = Rc::new(move |ctx2, url, fetchdef| {
            test_fetch(&entity_fixture, &store, ctx2, url, fetchdef)
        });

        // Optional network behaviour simulation over the mock transport.
        // Enable per test via `test_sdk({"net": ...}, Noval)`. When `net` is
        // absent the mock behaves exactly as before (no wrapping), so
        // existing generated tests are unaffected.
        let net = to_map(&getp(options, "net"));
        let util = ctx.util();
        if net.is_noval() {
            *util.fetcher.borrow_mut() = test_fetcher;
        } else {
            *util.fetcher.borrow_mut() = make_netsim(net, test_fetcher);
        }
    }
}
