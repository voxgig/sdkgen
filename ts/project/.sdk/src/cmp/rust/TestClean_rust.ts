import type {
  ModelEntity
} from '@voxgig/apidef'

import {
  cleanSkips,
  cmp,
  configDefinition,
  each,
  File,
  Content,
  entityCollection,
  targetFeatures,
  fact,
  entitySlots, linkedSlotOptions,
} from '@voxgig/sdkgen'

import {
  KIT,
} from '@voxgig/apidef'


import { rustMethodName } from './utility_rust'


// A custom action is not a trait method the sweep can call by name.
const CRUD = ['list', 'load', 'create', 'update', 'patch', 'remove']

const DIAGNOSTIC = ['log', 'debug', 'audit', 'telemetry', 'cost', 'metrics', 'clienttrack']


// The canary sweep (twin of TestClean_ts). Rust is statically typed, so the
// operation candidates the ts sweep finds by reflection are enumerated here
// at generation time, each with the path parameters its config points
// declare; the sweep still DRIVES them to find the first that completes.
// A second sweep does the same for a body of bytes.
const TestClean = cmp(function TestClean(props: any) {
  const { model } = props.ctx$
  const authFact = fact(model.main[KIT], 'auth')
  const { target, rustcrate } = props

  const Name = model.const.Name

  const auth = {
    suppressed: authFact.suppressed,
    where: authFact.in,
    name: 'header' === authFact.in
      ? authFact.name.toLowerCase() : authFact.name,
    basic: authFact.basic,
  }

  const features = Object.keys(targetFeatures(model, target))
    .filter((name) => DIAGNOSTIC.includes(name))
    .sort()

  const configEntity = configDefinition(model, target.name).def.entity || {}

  const candidates: Candidate[] = []
  const entities = each(entityCollection(model)).filter((e: any) => false !== e.active)
  each(entities, (entity: ModelEntity) => {
    const method = rustMethodName(entity.name)
    const ops = Object.keys((entity as any).op || {})
      .filter((op) => CRUD.includes(op))
      .sort((a, b) => CRUD.indexOf(a) - CRUD.indexOf(b))
    for (const op of ops) {
      candidates.push({
        name: entity.name + '.' + op, fn: 'drive_' + method + '_' + op,
        sfn: 'stream_' + method + '_' + op, method, op,
        params: pointParams(configEntity[entity.name]?.op?.[op]),
      })
    }
  })

  // Each slot's transfer through its entity's own handle; an SDK with no
  // slot names no handle.
  const slots: Slot[] = []
  each(entities, (entity: ModelEntity) => {
    const found = entitySlots(entity, linkedSlotOptions(model, target))
    const only = 1 === found.length && '' === found[0].name
    for (const s of found) {
      for (const way of ['read', 'write']) {
        const op = (s as any)[way]
        if (null == op) continue
        slots.push({
          entity: entity.name, method: rustMethodName(entity.name), slot: s.name, way, op,
          fn: 'transfer_' + rustMethodName(entity.name) + '_' + (s.name || 'body').replace(/[^A-Za-z0-9_]/g, '_') + '_' + way,
          handle: only ? '' : '"' + ruststr(s.name) + '"',
        })
      }
    }
  })

  File({ name: 'clean_test.' + target.ext }, () => {
    Content(render({ Name, rustcrate, auth, features, candidates, slots, skips: cleanSkips(model) }))
  })
})


type Candidate = {
  name: string, fn: string, sfn: string, method: string, op: string, params: string[]
}

type Slot = {
  entity: string, method: string, slot: string, way: string, op: string, fn: string, handle: string
}


// Every path parameter an operation's points declare, as the generated
// config carries them (points[].args.params[].name).
function pointParams(opdef: any): string[] {
  const names: string[] = []
  for (const point of opdef?.points || []) {
    for (const p of point?.args?.params || []) {
      if ('string' === typeof p?.name && !names.includes(p.name)) names.push(p.name)
    }
  }
  return names
}


function render(spec: {
  Name: string,
  rustcrate: string,
  auth: { suppressed: boolean, where: string, name: string, basic: boolean },
  features: string[],
  candidates: Candidate[],
  slots: Slot[],
  skips: { body: string, raw: string[], answer: string },
}): string {
  const { Name, rustcrate, auth, features, candidates, slots, skips } = spec

  const transfers = slots.map((t) => `fn ${t.fn}(sdk: &Rc<${Name}SDK>, mtch: Value, ctrl: Value) -> (Result<Value, ${Name}Error>, Value) {
    let ent = sdk.${t.method}(Value::Noval);
    ent.data(Some(&vs::clone(&mtch)));
    ent.matchv(Some(&mtch));
    let out = ${'read' === t.way
      ? `ent.binary(${t.handle}).bytes(Value::Noval, ctrl).map(|b| bytes_value(&b))`
      : `ent.binary(${t.handle})
        .put(sdk.binary().bytes(CONTENT.as_bytes().to_vec(), None, None), Value::Noval, ctrl)
        .map(|e| e.data(None))`};
    (out, ent.matchv(None))
}
`).join('\n')

  const slotTable = slots.map((t) => `    ("${ruststr(t.entity)}", "${ruststr(t.slot)}", "${t.way}", "${t.op}", ${t.fn}),`).join('\n')

  const drivers = candidates.map((c) => 'list' === c.op
    ? `fn ${c.fn}(sdk: &Rc<${Name}SDK>, mtch: Value, ctrl: Value) -> (Result<Value, ${Name}Error>, Value) {
    let ent = sdk.${c.method}(Value::Noval);
    let out = ent
        .list(mtch, ctrl)
        .map(|items| Value::list(items.iter().map(|e| e.data(None)).collect()));
    (out, ent.matchv(None))
}
`
    : `fn ${c.fn}(sdk: &Rc<${Name}SDK>, mtch: Value, ctrl: Value) -> (Result<Value, ${Name}Error>, Value) {
    let ent = sdk.${c.method}(Value::Noval);
    let out = ent.${c.op}(mtch, ctrl).map(|e| e.data(None));
    (out, ent.matchv(None))
}
`).join('\n') + '\n' + candidates.map((c) =>
    `fn ${c.sfn}(sdk: &Rc<${Name}SDK>, mtch: Value, callopts: Value) -> Result<Vec<Value>, ${Name}Error> {
    sdk.${c.method}(Value::Noval).stream("${c.op}", mtch, callopts).map(|items| items.collect())
}
`).join('\n')

  const table = candidates.map((c) => `    ("${c.name}", ${c.fn}, ${c.sfn}, &[${
    c.params.map((p) => '"' + ruststr(p) + '"').join(', ')}]),`).join('\n')

  return `// Generated canary sweep (see TestClean_rust): no credential and no body of
// bytes leaves the SDK in any form, and the sweep can see either when clean
// is switched off.

#![allow(dead_code, unused_imports)]

mod common;

use std::cell::RefCell;
use std::rc::Rc;

use common::{
    at_home, at_path, credential, fh_has_feature, path_of, place, set_ids, set_of, setting_path,
};
use ${rustcrate}::core::helpers::{getp, getpath, jo, json_thunk, setp, vfn};
use ${rustcrate}::core::schema::OPTION;
use ${rustcrate}::core::response::Response;
use ${rustcrate}::core::types::OutVal;
use ${rustcrate}::utility::clean;
use ${rustcrate}::utility::jsonparse::json_parse;
use ${rustcrate}::utility::option::walk;
use ${rustcrate}::utility::voxgigstruct as vs;
use ${rustcrate}::{
    bytes_value, Context, CtxSpec, Entity, Feature, FeatureRef, ${Name}EntityBase, ${Name}Error,
    ${Name}SDK, Value,
};

// Generated: the credential's wire placement is fixed when the SDK is built.
const AUTH_SUPPRESSED: bool = ${auth.suppressed};
const AUTH_WHERE: &str = "${ruststr(auth.where)}";
const AUTH_NAME: &str = "${ruststr(auth.name)}";
const AUTH_BASIC: bool = ${auth.basic};

// The diagnostic features this SDK ships.
const FEATURES: &[&str] = &[${features.map((f) => '"' + f + '"').join(', ')}];

const CANARY_APIKEY: &str = "CANARY-APIKEY-k9x2m7q4p1";
const CANARY_SECRET: &str = "CANARY-SECRET-w3e8r5t2y6";
const CANARY_HEADER: &str = "CANARY-HEADER-z1x4c7v0b3";
const CANARY_VALUE: &str = "CANARY-VALUE-n5m8b2v9c4";

// The options the client's set binds, its credential's first.
fn keys() -> Vec<String> {
    set_ids(&set_of(&Value::empty_map()))
}

// Every other credential record holds a canary of its own, which the client
// registers by the record's secret flag, wherever the model moves it.
fn records() -> Vec<(String, String)> {
    let filled = credential(Value::str(CANARY_APIKEY), Value::str(CANARY_SECRET), None);
    OPTION
        .iter()
        .filter(|entry| entry.active && entry.secret && walk(&filled, &setting_path(entry.id)).is_noval())
        .enumerate()
        .map(|(i, entry)| {
            let bare: String = entry.id.chars().filter(|c| c.is_ascii_alphanumeric()).collect();
            (entry.id.to_string(), format!("CANARY-RECORD{}-{}-q7w3e1", i, bare))
        })
        .collect()
}

// The values a sweep's client registers. Where the client takes no
// credential, nothing else registers the credential canary the scenarios quote.
fn values() -> Value {
    let mut values = vec![Value::str(CANARY_VALUE)];
    if keys().is_empty() {
        values.push(Value::str(CANARY_APIKEY));
    }
    Value::list(values)
}

// The credential canaries at the options the first scheme binds, and the rest.
fn with_credential(second: bool, rest: Vec<(&str, Value)>) -> Value {
    let pass = if second { Value::str(CANARY_SECRET) } else { Value::Noval };
    let opts = credential(Value::str(CANARY_APIKEY), pass, None);
    for (key, val) in rest {
        place(&opts, key, val, false);
    }
    opts
}

const MASK: &str = "[redacted]";

// The marker a body of bytes carries.
const CONTENT: &str = "CANARY-CONTENT-b7n3v9x1c5";

// The marker a response of bytes carries, as the default transport hands
// such a body on: read into text, and marked unreadable.
const RESPONSE: &str = "CANARY-RESPONSE-k2m8q4w6z0";

// A secret that the SDK is never told of, which only its field's name gives away.
const FIELD: &str = "CANARY-FIELD-h4g7j2k9l1";

// Every value this SDK accepts as a raw body.
const CARRIERS: [&str; 2] = ["bytes", "string"];

fn carrier(name: &str) -> Value {
    if "bytes" == name {
        bytes_value(CONTENT.as_bytes())
    } else {
        Value::str(CONTENT)
    }
}

// The sweep's own encoders: a leak of an encoded form must not hide behind
// the SDK's encoder.
fn b64(input: &str) -> String {
    const ALPHABET: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let bytes = input.as_bytes();
    let mut out = String::new();
    for chunk in bytes.chunks(3) {
        let b0 = chunk[0] as usize;
        let b1 = *chunk.get(1).unwrap_or(&0) as usize;
        let b2 = *chunk.get(2).unwrap_or(&0) as usize;
        out.push(ALPHABET[b0 >> 2] as char);
        out.push(ALPHABET[((b0 & 0x03) << 4) | (b1 >> 4)] as char);
        out.push(if 1 < chunk.len() { ALPHABET[((b1 & 0x0f) << 2) | (b2 >> 6)] as char } else { '=' });
        out.push(if 2 < chunk.len() { ALPHABET[b2 & 0x3f] as char } else { '=' });
    }
    out
}

fn pct(input: &str) -> String {
    let mut out = String::new();
    for b in input.bytes() {
        let c = b as char;
        if c.is_ascii_alphanumeric() || "-_.!~*'()".contains(c) {
            out.push(c);
        } else {
            out.push_str(&format!("%{:02X}", b));
        }
    }
    out
}

// Every form a canary can travel in.
fn forms() -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for v in [CANARY_APIKEY, CANARY_SECRET, CANARY_HEADER, CANARY_VALUE] {
        out.push(v.to_string());
        out.push(b64(v));
        out.push(pct(v));
    }
    out.push(b64(&format!("{}:{}", CANARY_APIKEY, CANARY_SECRET)));
    for (_, v) in records() {
        out.push(b64(&v));
        out.push(pct(&v));
        out.push(v);
    }
    out
}

struct Sink {
    name: String,
    text: String,
}

type Sinks = Rc<RefCell<Vec<Sink>>>;

fn push(sinks: &Sinks, name: &str, text: String) {
    sinks.borrow_mut().push(Sink { name: name.to_string(), text });
}

fn push_value(sinks: &Sinks, name: &str, val: &Value) {
    push(sinks, &format!("{}:json", name), vs::jsonify(val, None));
    push(sinks, &format!("{}:debug", name), format!("{:?}", val));
    push(sinks, &format!("{}:string", name), vs::stringify(val, None, false));
}

fn push_error(sinks: &Sinks, name: &str, err: &${Name}Error) {
    push(sinks, &format!("{}:message", name), err.to_string());
    push(sinks, &format!("{}:debug", name), format!("{:?}", err));
    push(sinks, &format!("{}:json", name), err.to_json());
}

fn capture(sinks: &Sinks, name: &'static str) -> Value {
    let sinks = sinks.clone();
    vfn(move |rec| {
        push_value(&sinks, name, rec);
        Value::Noval
    })
}

// Captures the serialised context from inside the pipeline: what a hook
// author would hand to a logger.
struct CaptureFeature {
    sinks: Sinks,
}

impl CaptureFeature {
    fn grab(&self, name: &str, ctx: &Rc<Context>) {
        push(&self.sinks, &format!("{}:debug", name), format!("{:?}", ctx));
        push(&self.sinks, &format!("{}:display", name), format!("{}", ctx));
        push_value(&self.sinks, name, &ctx.to_value());
    }
}

impl Feature for CaptureFeature {
    fn name(&self) -> String {
        "capture".to_string()
    }
    fn active(&self) -> bool {
        true
    }
    fn pre_request(&mut self, ctx: &Rc<Context>) {
        self.grab("ctx@PreRequest", ctx);
    }
    fn pre_response(&mut self, ctx: &Rc<Context>) {
        self.grab("ctx@PreResponse", ctx);
    }
    fn pre_unexpected(&mut self, ctx: &Rc<Context>) {
        self.grab("ctx@PreUnexpected", ctx);
    }
}

// A feature that fails the operation from inside the pipeline, quoting the
// request it saw. A rust hook has no error return, so it fails the result:
// an error make_error receives from a hook, not from the pipeline. For the
// same reason there is no variant failing in PreUnexpected: make_error has
// built and cleaned the error it returns before that hook runs.
struct ThrowFeature;

impl Feature for ThrowFeature {
    fn name(&self) -> String {
        "throwhook".to_string()
    }
    fn active(&self) -> bool {
        true
    }
    fn pre_response(&mut self, ctx: &Rc<Context>) {
        let spec = match ctx.spec.borrow().clone() {
            Some(s) => s.borrow().to_value(),
            None => Value::Noval,
        };
        let err = ctx.make_error("hook", &format!("hook saw {}", vs::jsonify(&spec, None)));
        if let Some(res) = ctx.result.borrow().clone() {
            res.borrow_mut().err = Some(err);
        }
    }
}

// A stream that succeeds, so the pipeline's terminal step never runs. A rust
// stream producer has no error channel, so no stream fails.
struct StreamOkFeature;

impl Feature for StreamOkFeature {
    fn name(&self) -> String {
        "streamok".to_string()
    }
    fn active(&self) -> bool {
        true
    }
    fn pre_done(&mut self, ctx: &Rc<Context>) {
        if let Some(res) = ctx.result.borrow().clone() {
            let items: Vec<Value> = match res.borrow().resdata.clone() {
                Value::List(l) => l.borrow().clone(),
                Value::Noval | Value::Null => Vec::new(),
                other => vec![other],
            };
            let stream: ${rustcrate}::core::result::StreamFn = Rc::new(move || items.clone());
            res.borrow_mut().stream = Some(stream);
        }
    }
}

// A feature that refuses the operation with the SDK's own error, as rbac
// does, whose code quotes a registered value; it records the error
// PreUnexpected hands a hook.
struct DenyFeature {
    sinks: Sinks,
}

impl Feature for DenyFeature {
    fn name(&self) -> String {
        "denyhook".to_string()
    }
    fn active(&self) -> bool {
        true
    }
    fn pre_point(&mut self, ctx: &Rc<Context>) {
        let err = ctx.make_error(&format!("denied:{}", CANARY_VALUE), "denied");
        ctx.out_set("point", OutVal::Err(err));
    }
    fn pre_unexpected(&mut self, ctx: &Rc<Context>) {
        let ctrl = ctx.ctrl.borrow().clone();
        let err = ctrl.borrow().err.clone();
        if let Some(err) = err {
            push_error(&self.sinks, "error", &err);
        }
    }
}

fn response(status: i64, data: Value, headers: &[(&str, &str)]) -> Value {
    let h = jo(vec![("content-type", Value::str("application/json"))]);
    for (k, v) in headers {
        setp(&h, k, Value::str(*v));
    }
    jo(vec![
        ("status", Value::Num(status as f64)),
        ("statusText", Value::str(if status < 400 { "OK" } else { "ERR" })),
        ("headers", h),
        ("body", Value::str(vs::jsonify(&data, None))),
        ("json", json_thunk(data)),
    ])
}

// A response under the type it declares, as the default transport hands one
// on: read into text, and marked where it did not read as JSON.
fn text_response(status: i64, ctype: &str, text: &str) -> Value {
    let data = json_parse(text);
    jo(vec![
        ("status", Value::Num(status as f64)),
        ("statusText", Value::str(if status < 400 { "OK" } else { "ERR" })),
        ("headers", jo(vec![("content-type", Value::str(ctype))])),
        ("body", Value::str(text)),
        ("unreadable", Value::Bool(data.is_err())),
        ("json", json_thunk(data.unwrap_or(Value::Noval))),
    ])
}

fn bytes_response(status: i64, ctype: &str) -> Value {
    text_response(status, ctype, RESPONSE)
}

#[derive(Clone, Copy, PartialEq)]
enum Scenario {
    Ok,
    NotFound,
    Server,
    Transport,
    NotJson,
    Bytes(i64),
}

const SCENARIOS: [Scenario; 5] = [
    Scenario::Ok,
    Scenario::NotFound,
    Scenario::Server,
    Scenario::Transport,
    Scenario::NotJson,
];

impl Scenario {
    fn name(&self) -> &'static str {
        match self {
            Scenario::Ok => "ok",
            Scenario::NotFound => "notfound",
            Scenario::Server => "server",
            Scenario::Transport => "transport",
            Scenario::NotJson => "notjson",
            Scenario::Bytes(_) => "bytes",
        }
    }

    fn respond(&self, url: &str) -> Value {
        match self {
            Scenario::Ok => response(
                200,
                jo(vec![("id", Value::str("i1")), ("name", Value::str("n1"))]),
                &[("x-session-token", "RESP-TOKEN-a1b2c3d4e5")],
            ),
            Scenario::NotFound => response(404, jo(vec![("error", Value::str("no such record"))]), &[]),
            Scenario::Server => response(500, jo(vec![("error", Value::str("boom"))]), &[]),
            Scenario::Transport => jo(vec![(
                "__err__",
                Value::str(format!("socket hang up (URL was: \\"{}\\")", url)),
            )]),
            Scenario::NotJson => jo(vec![
                ("status", Value::Num(200.0)),
                ("statusText", Value::str("OK")),
                ("headers", Value::empty_map()),
                ("body", Value::str("<html>")),
                ("json", json_thunk(Value::Noval)),
            ]),
            Scenario::Bytes(status) => bytes_response(*status, "audio/wav"),
        }
    }
}

// The transport seam: system.fetch is called with [url, fetchdef].
fn transport(scenario: Scenario) -> Value {
    transport_seen(scenario, Rc::new(RefCell::new(Value::Noval)))
}

// Keeps the body the transport is handed: where the bytes are meant to
// arrive, whole.
fn transport_seen(scenario: Scenario, seen: Rc<RefCell<Value>>) -> Value {
    Value::func(move |_inj, args, _r, _st| {
        let url = match vs::get_elem(args, &Value::Num(0.0), Value::Noval) {
            Value::Str(s) => s,
            _ => String::new(),
        };
        *seen.borrow_mut() = getp(&vs::get_elem(args, &Value::Num(1.0), Value::Noval), "body");
        scenario.respond(&url)
    })
}

// Offline, as every generated suite is: test mode resolves a required server
// variable to test-<name>, and with the test feature off the scenario's own
// transport answers.
fn offline(opts: Value) -> Value {
    if fh_has_feature("test") && walk(&opts, "feature.test.active").is_noval() {
        place(&opts, "feature.test.active", Value::Bool(false), false);
    }
    setp(&opts, "test", jo(vec![("active", Value::Bool(true))]));
    opts
}

// A signing scheme places no credential in the request: its signature is
// written on the transport's own copy, which no diagnostic reads.
fn signs() -> bool {
    let sdk = construct(with_credential(true, vec![]));
    let name = getpath(&["auth", "scheme"], &at_home(&sdk.options()));
    let sets = getp(&sdk.get_root_ctx().config.borrow(), "sets");
    let signs = match sets {
        Value::List(l) => l.borrow().iter().any(|set| {
            name == getp(set, "name")
                && match getp(set, "scheme") {
                    Value::List(held) => held.borrow().iter().all(|s| Value::str("hmac") == getp(s, "kind")),
                    _ => false,
                }
        }),
        _ => false,
    };
    signs
}

// A client the sweep cannot build leaves nothing swept: a harness error, not
// a leak.
fn construct(opts: Value) -> Rc<${Name}SDK> {
    construct_live(offline(opts))
}

fn construct_live(opts: Value) -> Rc<${Name}SDK> {
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| ${Name}SDK::new(at_path(&opts)))) {
        Ok(Ok(sdk)) => sdk,
        Ok(Err(err)) => panic!(
            "clean harness: the client could not be constructed, so nothing was swept: {}",
            err
        ),
        Err(cause) => panic!(
            "clean harness: the client could not be constructed, so nothing was swept: {}",
            cause
                .downcast_ref::<String>()
                .cloned()
                .or_else(|| cause.downcast_ref::<&str>().map(|s| s.to_string()))
                .unwrap_or_default()
        ),
    }
}

fn make_sdk(
    scenario: Scenario,
    sinks: &Sinks,
    cleanopts: Option<Value>,
    extra: Vec<FeatureRef>,
) -> Rc<${Name}SDK> {
    make_sdk_with(scenario, sinks, cleanopts, extra, None)
}

fn make_sdk_with(
    scenario: Scenario,
    sinks: &Sinks,
    cleanopts: Option<Value>,
    extra: Vec<FeatureRef>,
    auth: Option<Value>,
) -> Rc<${Name}SDK> {
    make_sdk_fetch(transport(scenario), sinks, cleanopts, extra, auth)
}

fn make_sdk_fetch(
    fetch: Value,
    sinks: &Sinks,
    cleanopts: Option<Value>,
    extra: Vec<FeatureRef>,
    auth: Option<Value>,
) -> Rc<${Name}SDK> {
    let sdk = construct(sweep_options(fetch, sinks, cleanopts, auth));
    extend(&sdk, sinks, extra);
    sdk
}

// The canary credentials, the diagnostic features with capturing sinks,
// and the transport.
fn sweep_options(fetch: Value, sinks: &Sinks, cleanopts: Option<Value>, auth: Option<Value>) -> Value {
    let feature = Value::empty_map();
    for name in FEATURES {
        let fopts = jo(vec![("active", Value::Bool(true))]);
        match *name {
            "log" => setp(&fopts, "logger", capture(sinks, "log")),
            "debug" => {
                setp(&fopts, "sink", capture(sinks, "debug"));
                setp(&fopts, "trace", Value::Bool(true));
            }
            "audit" => setp(&fopts, "sink", capture(sinks, "audit")),
            "telemetry" => setp(&fopts, "exporter", capture(sinks, "telemetry")),
            "cost" => setp(&fopts, "sink", capture(sinks, "cost")),
            _ => {}
        }
        setp(&feature, name, fopts);
    }

    let clean = jo(vec![("values", values())]);
    if let Some(Value::Map(m)) = cleanopts {
        for (k, v) in m.borrow().iter() {
            setp(&clean, k, v.clone());
        }
    }

    let opts = with_credential(true, vec![
        ("headers", jo(vec![("X-Custom-Token", Value::str(CANARY_HEADER))])),
        ("clean", clean),
        ("feature", feature),
        ("system", jo(vec![("fetch", fetch)])),
    ]);
    for (id, value) in records() {
        place(&opts, &setting_path(&id), Value::str(value), false);
    }
    if let Some(auth) = auth {
        setp(&opts, "auth", auth);
    }
    opts
}

// Rust options are pure data, so the extension feature is added after
// construction (the \`extend\` option of the ts client).
fn extend(sdk: &Rc<${Name}SDK>, sinks: &Sinks, extra: Vec<FeatureRef>) {
    let f: FeatureRef = Rc::new(RefCell::new(CaptureFeature { sinks: sinks.clone() }));
    sdk.features.borrow_mut().push(f);
    sdk.features.borrow_mut().extend(extra);
}

// What the operation returned, and the match its entity then holds.
type Drive = fn(&Rc<${Name}SDK>, Value, Value) -> (Result<Value, ${Name}Error>, Value);
type Stream = fn(&Rc<${Name}SDK>, Value, Value) -> Result<Vec<Value>, ${Name}Error>;

${drivers}
// Generated: every CRUD operation of every active entity, list and load
// first (they need no body), with the path parameters its points declare.
const CANDIDATES: &[(&str, Drive, Stream, &[&str])] = &[
${table}
];

#[derive(Clone)]
struct Target {
    name: &'static str,
    drive: Drive,
    stream: Stream,
    mtch: Value,
}

// The first operation that completes against a plain 200: with no
// arguments, else with every path parameter its points declare filled in.
// With data asked for, the first whose answer the SDK reads.
fn usable_op(data: bool) -> Option<Target> {
    let plain = construct(with_credential(false, vec![
        ("system", jo(vec![("fetch", transport(Scenario::Ok))])),
    ]));
    for (name, drive, stream, params) in CANDIDATES {
        if data && RAW_ANSWERS.contains(name) {
            continue;
        }
        let filled = Value::empty_map();
        for p in params.iter() {
            setp(&filled, p, Value::str("p1"));
        }
        for mtch in [Value::empty_map(), filled] {
            if drive(&plain, vs::clone(&mtch), Value::Noval).0.is_ok() {
                return Some(Target { name: *name, drive: *drive, stream: *stream, mtch });
            }
        }
    }
    None
}

const NOTHING_TO_SWEEP: &str =
    "SKIP: no operation of this SDK completes against a plain 200; nothing to sweep";

// Generated: why no body of bytes is swept, "" where a write sends one, and why
// no answer is.
const NO_BODY: &str = "${ruststr(skips.body)}";
const NO_ANSWER: &str = "${ruststr(skips.answer)}";

// Generated: the operations that answer a plain call with text or bytes.
const RAW_ANSWERS: &[&str] = &[${skips.raw.map((name) => '"' + ruststr(name) + '"').join(', ')}];

// Skips a sweep of a body of bytes, where no write sends one.
fn skip_body() {
    assert_ne!(NO_BODY, "", "a write of this SDK sends a binary body, and no accessor reaches it");
    println!("SKIP: {}", NO_BODY);
}

const NO_LINK: &str = "SKIP: no answer of this SDK hands out a link to a file; nothing to sweep";

// What a call on a point needs: its path parameters, and the fields its
// selector requires.
fn call_args(point: &Value) -> Value {
    let mtch = Value::empty_map();
    if let Value::List(params) = getp(&getp(point, "args"), "params") {
        for p in params.borrow().iter() {
            if let Value::Str(pname) = getp(p, "name") {
                setp(&mtch, &pname, Value::str("p1"));
            }
        }
    }
    if let Value::List(exist) = getp(&getp(point, "select"), "exist") {
        for name in exist.borrow().iter() {
            if let Value::Str(name) = name {
                setp(&mtch, name, Value::str("p1"));
            }
        }
    }
    mtch
}

// The first operation with a point that is wanted, with all that a call on
// that point needs filled in, and that point.
fn point_op(wanted: impl Fn(&Value, &str) -> bool) -> Option<(Target, Value)> {
    let plain = construct(with_credential(false, vec![]));
    let entities = getp(&plain.get_root_ctx().config.borrow(), "entity");
    for (name, drive, stream, _params) in CANDIDATES {
        let Some((entity, op)) = name.split_once('.') else {
            continue;
        };
        let opdef = getp(&getp(&getp(&entities, entity), "op"), op);
        let Value::List(points) = getp(&opdef, "points") else {
            continue;
        };
        for point in points.borrow().iter() {
            if !wanted(point, op) {
                continue;
            }
            let mtch = call_args(point);
            let action = getp(&getp(point, "select"), "$action");
            if !action.is_nullish() {
                setp(&mtch, "$action", action);
            }
            return Some((Target { name: *name, drive: *drive, stream: *stream, mtch }, point.clone()));
        }
    }
    None
}

// The first write that sends a raw body the model marks binary, and the media
// type the point declares.
fn binary_op() -> Option<(Target, Value)> {
    let (target, point) = point_op(|point, op| {
        let body = getp(point, "body");
        ["create", "patch", "update"].contains(&op)
            && getp(&body, "kind") == Value::str("raw")
            && getp(&body, "binary") == Value::Bool(true)
    })?;
    Some((target, getp(&getp(&point, "body"), "media")))
}

// One whose answer hands out a link to a file.
fn link_op() -> Option<(Target, Value)> {
    point_op(|point, _op| matches!(getp(point, "links"), Value::List(_)))
}

fn same_node(a: &Value, b: &Value) -> bool {
    match (a, b) {
        (Value::Map(x), Value::Map(y)) => Rc::ptr_eq(x, y),
        _ => false,
    }
}

fn drive(sdk: &Rc<${Name}SDK>, target: &Target, ctrl: Value, sinks: &Sinks) -> Option<${Name}Error> {
    drive_with(sdk, target, ctrl, sinks, Value::Noval)
}

// The same call with a raw body beside the match, when one is given.
fn drive_with(
    sdk: &Rc<${Name}SDK>,
    target: &Target,
    ctrl: Value,
    sinks: &Sinks,
    body: Value,
) -> Option<${Name}Error> {
    // A caller may keep the record it passed rather than read ctrl.explain.
    let held = getp(&ctrl, "explain");
    let args = vs::clone(&target.mtch);
    if !body.is_noval() {
        setp(&args, "$body", body);
    }
    let (res, mtch) = (target.drive)(sdk, args, ctrl.clone());
    let out = match res {
        Ok(out) => {
            push_value(sinks, "result", &out);
            None
        }
        Err(err) => {
            push_error(sinks, "error", &err);
            Some(err)
        }
    };
    // Raw, as a caller copying the match into another query reads it.
    push_value(sinks, "match", &mtch);
    let explain = getp(&ctrl, "explain");
    if let Value::Map(_) = explain {
        push_value(sinks, "explain", &explain);
    }
    if let Value::Map(_) = held {
        if !same_node(&held, &explain) {
            push_value(sinks, "explain:held", &held);
        }
    }
    out
}

// Header maps keep the caller's spelling; the assertion should not care.
fn header(map: &Value, name: &str) -> Option<String> {
    if let Value::Map(m) = map {
        for (k, v) in m.borrow().iter() {
            if k.to_lowercase() == name.to_lowercase() {
                return match v {
                    Value::Str(s) => Some(s.clone()),
                    other => Some(vs::stringify(other, None, false)),
                };
            }
        }
    }
    None
}

fn leaks(text: &str) -> Vec<String> {
    forms().into_iter().filter(|f| text.contains(f.as_str())).collect()
}

// Every run of digits in the text, in order, each closed by a comma: a list
// of byte values prints as its numbers, whatever stands between them.
fn numbers(text: &str) -> String {
    let mut out = String::from(",");
    let mut run = false;
    for c in text.chars() {
        if c.is_ascii_digit() {
            out.push(c);
            run = true;
        } else if run {
            out.push(',');
            run = false;
        }
    }
    if run {
        out.push(',');
    }
    out
}

// The forms bytes travel in once copied: text, a list of byte values (JSON,
// or Debug's Num(67)), hex, base64.
fn content_leaks(text: &str, marker: &str) -> Vec<&'static str> {
    let flat: String = text.chars().filter(|c| !c.is_whitespace()).collect();
    let values: String = marker.bytes().map(|b| format!("{},", b)).collect();
    let hex: String = marker.bytes().map(|b| format!("{:02x}", b)).collect();
    let mut found = Vec::new();
    if text.contains(marker) {
        found.push("text");
    }
    if numbers(text).contains(&format!(",{}", values)) {
        found.push("byte values");
    }
    if flat.to_lowercase().contains(&hex) {
        found.push("hex");
    }
    if flat.contains(&b64(marker)) {
        found.push("base64");
    }
    found
}

#[test]
fn clean_no_credential_leaves_the_sdk_in_any_form() {
    let Some(target) = usable_op(false) else {
        println!("{}", NOTHING_TO_SWEEP);
        return;
    };

    let sinks: Sinks = Rc::new(RefCell::new(Vec::new()));
    let mut errors: Vec<(String, ${Name}Error)> = Vec::new();
    let mut explains: Vec<(String, Value)> = Vec::new();

    for scenario in SCENARIOS {
        for variant in ["throw", "explain", "nothrow"] {
            let sdk = make_sdk(scenario, &sinks, None, Vec::new());
            let explain = Value::empty_map();
            let ctrl = match variant {
                "explain" => jo(vec![("explain", explain.clone())]),
                "nothrow" => jo(vec![("throw", Value::Bool(false)), ("explain", explain.clone())]),
                _ => Value::Noval,
            };
            let key = format!("{}/{}", scenario.name(), variant);
            if let Some(err) = drive(&sdk, &target, ctrl, &sinks) {
                errors.push((key.clone(), err));
            }
            if "throw" != variant {
                explains.push((key, explain));
            }
            push(&sinks, "sdk:debug", format!("{:?}", sdk));
            push(&sinks, "sdk:display", format!("{}", sdk));
        }
    }

    // A name given at run time replaces the declared one: the match leaves
    // out whichever name prepare_auth placed. A set of several schemes takes
    // no name.
    let several = match getp(&set_of(&Value::empty_map()), "scheme") {
        Value::List(schemes) => 1 < schemes.borrow().len(),
        _ => false,
    };
    if !several {
        let renamed = make_sdk_with(Scenario::Ok, &sinks, None, Vec::new(),
            Some(jo(vec![("name", Value::str("zzcred"))])));
        drive(&renamed, &target, Value::Noval, &sinks);
    }

    // A credential mistyped as a map is rejected by validation, whose message
    // quotes the value it rejected; with and without a clean block.
    let cleanblocks = if keys().is_empty() {
        Vec::new()
    } else {
        vec![Some(jo(vec![("values", Value::list(vec![Value::str(CANARY_VALUE)]))])), None]
    };
    for cleanblock in cleanblocks {
        let opts = credential(jo(vec![("value", Value::str(CANARY_APIKEY))]), Value::Noval, None);
        if let Some(cleanblock) = cleanblock {
            place(&opts, "clean", cleanblock, false);
        }
        match ${Name}SDK::new(at_path(&offline(opts))) {
            Ok(_) => panic!("a credential mistyped as a map should be rejected"),
            Err(err) => {
                push(&sinks, "rejected:msg", err.msg.clone());
                push(&sinks, "rejected:display", format!("{}", err));
            }
        }
    }

    // An error a feature hook raises, quoting the request, with explain on.
    let hooked = make_sdk(
        Scenario::Ok,
        &sinks,
        None,
        vec![Rc::new(RefCell::new(ThrowFeature)) as FeatureRef],
    );
    let hookerr = drive(&hooked, &target, jo(vec![("explain", Value::empty_map())]), &sinks);
    assert!(hookerr.is_some(), "the throwing hook should fail the operation");

    // The explain record a stream call is passed is cleaned however the
    // stream ends: from a feature's producer, or materialised by done.
    for (name, extra) in [
        ("stream-ok", vec![Rc::new(RefCell::new(StreamOkFeature)) as FeatureRef]),
        ("stream-plain", Vec::new()),
    ] {
        let streamed = make_sdk(Scenario::Ok, &sinks, None, extra);
        let explain = Value::empty_map();
        let callopts = jo(vec![("ctrl", jo(vec![("explain", explain.clone())]))]);
        let items = (target.stream)(&streamed, vs::clone(&target.mtch), callopts);
        assert!(items.is_ok(), "{}: only a failing stream raises", name);
        assert!(
            matches!(&explain, Value::Map(m) if 0 < m.borrow().len()),
            "{}: the explain record was not filled",
            name
        );
        push_value(&sinks, &format!("{}:explain", name), &explain);
    }

    // A feature's own error keeps its code, which is cleaned like the
    // message: returned, handed to a hook, and cleaned where a step's error
    // skips make_error.
    let denier = make_sdk(
        Scenario::Ok,
        &sinks,
        None,
        vec![Rc::new(RefCell::new(DenyFeature { sinks: sinks.clone() })) as FeatureRef],
    );
    let denied = drive(&denier, &target, Value::Noval, &sinks)
        .expect("the refusing hook should fail the operation");
    let stepped = clean::clean_error(
        &denier.get_root_ctx(),
        ${Name}Error::new(&format!("stepped:{}", CANARY_VALUE), "stepped"),
    );
    push_error(&sinks, "stepped", &stepped);

    // A client given no clean block at all masks by the schema defaults.
    let bare = construct(with_credential(true, vec![
        ("headers", jo(vec![("X-Custom-Token", Value::str(CANARY_HEADER))])),
        ("system", jo(vec![("fetch", transport(Scenario::NotFound))])),
    ]));
    let barerr = drive(&bare, &target, Value::Noval, &sinks)
        .expect("the 404 scenario must throw without a clean block");

    // The raw path returns its failure rather than an error.
    let raw = make_sdk(Scenario::Transport, &sinks, None, Vec::new())
        .direct(jo(vec![("path", Value::str("raw"))]))
        .expect("direct() returns its failure as data");
    assert_eq!(getp(&raw, "ok"), Value::Bool(false), "a transport failure should fail direct()");
    push_value(&sinks, "direct", &raw);

    // The clean registry holds every credential in plain form, and is no option.
    let held = at_home(&construct(with_credential(false, vec![])).options());
    let heldjson = vs::jsonify(&held, None);
    if let Some(key) = keys().first() {
        assert_eq!(walk(&held, key), Value::str(CANARY_APIKEY));
    }
    assert!(
        leaks(&heldjson.replacen(CANARY_APIKEY, "", 1)).is_empty(),
        "options() carries a credential beyond the option the caller set: {}",
        heldjson
    );

    let leaked: Vec<String> = sinks
        .borrow()
        .iter()
        .filter_map(|s| {
            let found = leaks(&s.text);
            if found.is_empty() {
                None
            } else {
                Some(format!("{} [{}]", s.name, found.join(", ")))
            }
        })
        .collect();

    println!(
        "clean: swept {} surface(s), {} leak(s)",
        sinks.borrow().len(),
        leaked.len()
    );
    let records = records();
    println!(
        "clean: {} other credential record(s) carried a canary{}",
        records.len(),
        if records.is_empty() {
            String::new()
        } else {
            format!(": {}", records.iter().map(|(id, _)| path_of(id)).collect::<Vec<String>>().join(", "))
        }
    );

    assert!(leaked.is_empty(), "credential leaked through: {}", leaked.join("; "));

    // The positive half: the slot the credential travelled in is masked,
    // and an unregistered token in a response header is masked by name.
    let notfound = errors
        .iter()
        .find(|(k, _)| k == "notfound/throw")
        .map(|(_, e)| e.clone())
        .expect("the 404 scenario must throw");
    assert_eq!(notfound.status, 404);

    let headers = getp(&notfound.spec, "headers");
    if !AUTH_SUPPRESSED && !signs() {
        if "query" == AUTH_WHERE {
            assert_eq!(header(&getp(&notfound.spec, "query"), AUTH_NAME), Some(MASK.to_string()));
        } else if "cookie" == AUTH_WHERE {
            let cookie = header(&headers, "cookie").unwrap_or_default();
            assert!(cookie.contains(MASK), "cookie: {}", cookie);
        } else {
            let cred = header(&headers, AUTH_NAME).unwrap_or_default();
            assert!(cred.ends_with(MASK), "{}: {}", AUTH_NAME, cred);
        }
    }
    assert_eq!(header(&headers, "x-custom-token"), Some(MASK.to_string()));
    assert_eq!(denied.code, format!("denied:{}", MASK));
    assert_eq!(stepped.code, format!("stepped:{}", MASK));
    assert_eq!(
        header(&getp(&barerr.spec, "headers"), "x-custom-token"),
        Some(MASK.to_string())
    );

    let explained = explains
        .iter()
        .find(|(k, _)| k == "ok/explain")
        .map(|(_, e)| e.clone())
        .unwrap_or(Value::Noval);
    let result = getp(&explained, "result");
    assert!(matches!(result, Value::Map(_)), "the explain record should carry the result");
    assert_eq!(header(&getp(&result, "headers"), "x-session-token"), Some(MASK.to_string()));
}

#[test]
fn clean_the_sweep_can_see_a_leak() {
    let Some(target) = usable_op(false) else {
        println!("{}", NOTHING_TO_SWEEP);
        return;
    };

    let sinks: Sinks = Rc::new(RefCell::new(Vec::new()));
    let sdk = make_sdk(
        Scenario::NotFound,
        &sinks,
        Some(jo(vec![("active", Value::Bool(false))])),
        Vec::new(),
    );
    let err = drive(&sdk, &target, Value::Noval, &sinks).expect("the 404 scenario must throw");

    // Explaining a failure must not cost it its error.
    let quiet: Sinks = Rc::new(RefCell::new(Vec::new()));
    let explained = drive(
        &make_sdk(Scenario::NotFound, &quiet, Some(jo(vec![("active", Value::Bool(false))])), Vec::new()),
        &target,
        jo(vec![("explain", Value::empty_map())]),
        &quiet,
    );
    assert_eq!(
        explained.map(|e| e.msg),
        Some(err.msg.clone()),
        "with clean off, explain lost the error"
    );

    let leaked = sinks.borrow().iter().filter(|s| !leaks(&s.text).is_empty()).count();
    assert!(0 < leaked, "with clean off, nothing showed the canary: the sweep is blind");

    if !AUTH_SUPPRESSED && !signs() {
        let text = vs::jsonify(&err.spec, None);
        // Of two schemes that share a name, only the later one's value goes out.
        assert!(
            text.contains(CANARY_APIKEY)
                || text.contains(CANARY_SECRET)
                || records().iter().any(|(_, v)| text.contains(v.as_str()))
                || text.contains(&b64(&format!("{}:{}", CANARY_APIKEY, CANARY_SECRET))),
            "the raw spec should carry the credential when clean is off"
        );
    }
    let _ = AUTH_BASIC;
}

#[test]
fn clean_masks_a_registered_value_used_as_a_name() {
    let sdk = construct(jo(vec![(
        "clean",
        jo(vec![("values", Value::list(vec![Value::str("ZZVAL-abc123"), Value::str("ZZVAL-xyz789")]))]),
    )]));
    let out = clean::clean_util(
        &sdk.get_root_ctx(),
        &jo(vec![
            ("ZZVAL-abc123", Value::Num(1.0)),
            ("ZZVAL-xyz789", Value::Num(2.0)),
            ("plain", Value::Num(3.0)),
        ]),
    );
    let keys: Vec<String> = match &out {
        Value::Map(m) => m.borrow().iter().map(|(k, _)| k.clone()).collect(),
        _ => Vec::new(),
    };
    assert_eq!(keys, vec![MASK.to_string(), format!("{}#1", MASK), "plain".to_string()]);
}

// A feature's name is not a field name: a feature called secrets does not
// make its settings secret, though a sensitive field inside it still is. An
// entity block, of per-entity settings or seeded records keyed by entity name
// and id, is not read at all, and nor are rbac's rules, keyed by entity and
// operation names.
#[test]
fn clean_reads_a_feature_name_as_a_name() {
    let seeded = jo(vec![(
        "zztoken",
        jo(vec![("ZZTOKEN01", jo(vec![("note", Value::str("PLAINRECORD-t5r3e1w9"))]))]),
    )]);
    let sdk = construct(with_credential(false, vec![
        (
            "feature",
            jo(vec![
                (
                    "secrets",
                    jo(vec![
                        ("active", Value::Bool(false)),
                        ("providers", Value::list(vec![jo(vec![
                            ("name", Value::str("ZZNAME-feat123")),
                            ("token", Value::str("ZZTOKEN-feat456")),
                        ])])),
                    ]),
                ),
                (
                    "rbac",
                    jo(vec![
                        ("active", Value::Bool(false)),
                        ("rules", jo(vec![("zztoken.load", Value::str("PLAINRULE-k7j5h3g1"))])),
                    ]),
                ),
                ("test", jo(vec![("active", Value::Bool(false)), ("entity", seeded)])),
            ]),
        ),
    ]));
    let ctx = sdk.get_root_ctx();
    assert_eq!(
        clean::clean_str(&ctx, "ZZNAME-feat123 ZZTOKEN-feat456"),
        format!("ZZNAME-feat123 {}", MASK)
    );
    assert_eq!(clean::clean_str(&ctx, "record PLAINRECORD-t5r3e1w9"), "record PLAINRECORD-t5r3e1w9");
    assert_eq!(clean::clean_str(&ctx, "rule PLAINRULE-k7j5h3g1"), "rule PLAINRULE-k7j5h3g1");
}

// In test mode, where a required option is not asked for.
#[test]
fn clean_honours_the_generated_config_clean_block() {
    let utility = construct(Value::empty_map()).get_utility();
    let config = jo(vec![(
        "options",
        at_path(&jo(vec![(
            "clean",
            jo(vec![
                ("keys", Value::list(vec![Value::str("zzsens")])),
                ("values", Value::list(vec![Value::str("CONFIG-SEEDED-1")])),
            ]),
        )])),
    )]);
    let ctx = utility.make_context(
        CtxSpec {
            options: Some(at_path(&jo(vec![
                ("clean", jo(vec![("values", Value::list(vec![Value::str("CALLER-SEEDED-2")]))])),
                ("test", jo(vec![("active", Value::Bool(true))])),
            ]))),
            config: Some(config.clone()),
            ..Default::default()
        },
        None,
    );
    utility.make_options(&ctx).unwrap();
    assert_eq!(
        clean::clean_str(&ctx, "a CONFIG-SEEDED-1 b CALLER-SEEDED-2"),
        format!("a {} b {}", MASK, MASK)
    );
    let out = clean::clean_util(
        &ctx,
        &jo(vec![("my_zzsens", Value::str("x")), ("other", Value::str("y"))]),
    );
    assert_eq!(getp(&out, "my_zzsens"), Value::str(MASK));
    assert_eq!(getp(&out, "other"), Value::str("y"));
    let cfgopts = at_home(&getp(&config, "options"));
    assert_eq!(getpath(&["clean", "keys"], &cfgopts), Value::list(vec![Value::str("zzsens")]));
    assert_eq!(getpath(&["clean", "values"], &cfgopts), Value::list(vec![Value::str("CONFIG-SEEDED-1")]));

    // A clean setting registers nothing, wherever the model places it.
    let keysctx = utility.make_context(
        CtxSpec {
            options: Some(at_path(&jo(vec![(
                "clean",
                jo(vec![("keys", Value::list(vec![Value::str("key"), Value::str("pass")]))]),
            )]))),
            config: Some(jo(vec![("options", Value::empty_map())])),
            ..Default::default()
        },
        None,
    );
    utility.make_options(&keysctx).unwrap();
    assert_eq!(
        clean::clean_str(&keysctx, "a key pass b"),
        "a key pass b",
        "a clean keys list is not registered as a secret"
    );
    let applied = clean::clean_util(&keysctx, &jo(vec![("pass", Value::str("v"))]));
    assert_eq!(getp(&applied, "pass"), Value::str(MASK), "the clean keys list applies");
}

#[test]
fn clean_no_body_of_bytes_leaves_the_sdk_in_any_form() {
    let Some((target, media)) = binary_op() else {
        skip_body();
        return;
    };

    let sinks: Sinks = Rc::new(RefCell::new(Vec::new()));
    let mut sent: Vec<(String, Value)> = Vec::new();
    let mut errors: Vec<(String, ${Name}Error)> = Vec::new();
    let mut explains: Vec<(String, Value)> = Vec::new();

    for name in CARRIERS {
        for scenario in &SCENARIOS[..4] {
            for variant in ["throw", "explain", "nothrow"] {
                let key = format!("{}/{}/{}", name, scenario.name(), variant);
                let seen = Rc::new(RefCell::new(Value::Noval));
                let sdk = make_sdk_fetch(
                    transport_seen(*scenario, seen.clone()),
                    &sinks,
                    None,
                    Vec::new(),
                    None,
                );
                let explain = Value::empty_map();
                let ctrl = match variant {
                    "explain" => jo(vec![("explain", explain.clone())]),
                    "nothrow" => jo(vec![("throw", Value::Bool(false)), ("explain", explain.clone())]),
                    _ => Value::Noval,
                };
                if let Some(err) = drive_with(&sdk, &target, ctrl, &sinks, carrier(name)) {
                    errors.push((key.clone(), err));
                }
                if "throw" != variant {
                    explains.push((key.clone(), explain));
                }
                sent.push((key, seen.borrow().clone()));
                push(&sinks, "sdk:debug", format!("{:?}", sdk));
                push(&sinks, "sdk:display", format!("{}", sdk));
            }
        }
    }

    let leaked: Vec<String> = sinks
        .borrow()
        .iter()
        .filter_map(|s| {
            let found = content_leaks(&s.text, CONTENT);
            if found.is_empty() {
                None
            } else {
                Some(format!("{} [{}]", s.name, found.join(", ")))
            }
        })
        .collect();

    println!(
        "clean: content swept {} surface(s), {} leak(s)",
        sinks.borrow().len(),
        leaked.len()
    );

    assert!(leaked.is_empty(), "a body of bytes leaked through: {}", leaked.join("; "));

    // The request itself is untouched: what the transport was handed is the body.
    for name in CARRIERS {
        let key = format!("{}/notfound/throw", name);
        let body = sent
            .iter()
            .find(|(k, _)| *k == key)
            .map(|(_, b)| b.clone())
            .unwrap_or(Value::Noval);
        assert_eq!(body, carrier(name), "{}: the transport was handed something else", name);
    }

    // The positive half: where the body was, what describes it now is.
    let desc = jo(vec![
        ("binary$", Value::str("bytes")),
        ("size", Value::Num(CONTENT.len() as f64)),
    ]);
    if let Value::Str(_) = media {
        setp(&desc, "type", media.clone());
    }
    for name in CARRIERS {
        let key = format!("{}/notfound/throw", name);
        let failed = errors
            .iter()
            .find(|(k, _)| *k == key)
            .map(|(_, e)| e.clone())
            .unwrap_or_else(|| panic!("{}: the 404 scenario must throw", name));
        assert_eq!(getp(&failed.spec, "body"), desc, "{}: the thrown spec", name);

        let key = format!("{}/ok/explain", name);
        let explained = explains
            .iter()
            .find(|(k, _)| *k == key)
            .map(|(_, e)| e.clone())
            .unwrap_or(Value::Noval);
        assert_eq!(
            getp(&getp(&explained, "spec"), "body"),
            desc,
            "{}: the explain record",
            name
        );
    }
}

#[test]
fn clean_the_sweep_can_see_a_body() {
    let Some((target, _media)) = binary_op() else {
        skip_body();
        return;
    };

    for name in CARRIERS {
        let sinks: Sinks = Rc::new(RefCell::new(Vec::new()));
        let sdk = make_sdk(
            Scenario::NotFound,
            &sinks,
            Some(jo(vec![("active", Value::Bool(false))])),
            Vec::new(),
        );
        let err = drive_with(&sdk, &target, Value::Noval, &sinks, carrier(name));
        assert!(err.is_some(), "{}: the 404 scenario must throw", name);
        let leaked = sinks.borrow().iter().filter(|s| !content_leaks(&s.text, CONTENT).is_empty()).count();
        assert!(0 < leaked, "{}: with clean off, nothing showed the bytes: the sweep is blind", name);
    }
}

#[test]
fn clean_no_response_of_bytes_leaves_the_sdk_in_any_form() {
    let Some(target) = usable_op(true) else {
        println!("SKIP: {}", NO_ANSWER);
        return;
    };

    let sinks: Sinks = Rc::new(RefCell::new(Vec::new()));
    let mut errors: Vec<(String, ${Name}Error)> = Vec::new();

    for status in [200, 404, 500] {
        for variant in ["throw", "explain", "nothrow"] {
            let sdk = make_sdk(Scenario::Bytes(status), &sinks, None, Vec::new());
            let ctrl = match variant {
                "explain" => jo(vec![("explain", Value::empty_map())]),
                "nothrow" => jo(vec![("throw", Value::Bool(false)), ("explain", Value::empty_map())]),
                _ => Value::Noval,
            };
            if let Some(err) = drive(&sdk, &target, ctrl, &sinks) {
                errors.push((format!("{}/{}", status, variant), err));
            }
            push(&sinks, "sdk:debug", format!("{:?}", sdk));
            push(&sinks, "sdk:display", format!("{}", sdk));
        }
    }

    let leaked: Vec<String> = sinks
        .borrow()
        .iter()
        .filter_map(|s| {
            let found = content_leaks(&s.text, RESPONSE);
            if found.is_empty() {
                None
            } else {
                Some(format!("{} [{}]", s.name, found.join(", ")))
            }
        })
        .collect();

    println!(
        "clean: response swept {} surface(s), {} leak(s)",
        sinks.borrow().len(),
        leaked.len()
    );

    assert!(leaked.is_empty(), "a response of bytes leaked through: {}", leaked.join("; "));

    // The failure still names what it could not read.
    let failed = errors
        .iter()
        .find(|(k, _)| k == "200/throw")
        .map(|(_, e)| e.clone())
        .expect("a response of bytes must fail the operation");
    assert_eq!(failed.code, "response_content_type");
    assert!(failed.msg.contains("audio/wav"), "the error does not name the type: {}", failed.msg);
}

// No sweep control: no surface of this SDK carries the response body, even
// with clean off. The rule is held for a hook that cleans one itself.
#[test]
fn clean_describes_a_response_of_bytes_a_hook_carries() {
    let carried = |ctype: &str, active: bool, body: Value| {
        let sdk = construct(jo(vec![("clean", jo(vec![("active", Value::Bool(active))]))]));
        let answer = bytes_response(200, ctype);
        setp(&answer, "body", body.clone());
        let ctx = sdk.get_utility().make_context(
            CtxSpec {
                response: Some(Rc::new(RefCell::new(Response::new(&answer)))),
                ..Default::default()
            },
            Some(&sdk.get_root_ctx()),
        );
        getp(&clean::clean_util(&ctx, &jo(vec![("body", body)])), "body")
    };
    let desc = jo(vec![("binary$", Value::str("bytes")), ("type", Value::str("audio/wav"))]);
    assert_eq!(carried("audio/wav", true, Value::str(RESPONSE)), desc);
    assert_eq!(carried("", true, Value::str(RESPONSE)), Value::str(RESPONSE));
    assert_eq!(carried("application/json", true, Value::str(RESPONSE)), Value::str(RESPONSE));
    assert_eq!(carried("audio/wav", false, Value::str(RESPONSE)), Value::str(RESPONSE));
    let sized = jo(vec![
        ("binary$", Value::str("bytes")),
        ("size", Value::Num(RESPONSE.len() as f64)),
        ("type", Value::str("audio/wav")),
    ]);
    assert_eq!(carried("audio/wav", true, bytes_value(RESPONSE.as_bytes())), sized);
}

// Each text states the canary in a field that a cleaned structure masks by name.
fn answers() -> Vec<(&'static str, &'static str, String)> {
    vec![
        ("json", "application/json",
            format!(r#"{{ "id":"i1", "access_token" : "{}", "size": 12345678901234567890 }}"#, FIELD)),
        ("nested", "application/json", format!(r#"{{"id":"i1","note":"{{\\"password\\":\\"{}\\"}}"}}"#, FIELD)),
        ("events", "text/event-stream", format!("data: {{\\"token\\":\\"{}\\"}}\\n\\ndata: {{\\"id\\":\\"i1\\"}}\\n", FIELD)),
        ("lines", "application/json", format!("{{\\"id\\":\\"i1\\"}}\\n{{\\"apikey\\":\\"{}\\"}}\\n", FIELD)),
        ("cut", "application/json", format!(r#"{{"id":"i1","access_token":"{}"#, FIELD)),
    ]
}

// The three ways a caller asks for its diagnostics.
fn ctrls() -> [Value; 3] {
    [
        Value::empty_map(),
        jo(vec![("explain", Value::empty_map())]),
        jo(vec![("throw", Value::Bool(false)), ("explain", Value::empty_map())]),
    ]
}

// How many surfaces were swept, and which of them show what is looked for. The
// entity that a call resolves to is the caller's data, not a diagnostic.
fn diagnosed(sinks: &Sinks, found: impl Fn(&str) -> Vec<String>) -> (usize, Vec<String>) {
    let sinks = sinks.borrow();
    let left = sinks.iter().filter(|s| !s.name.starts_with("result:"));
    let leaked = left.clone().map(|s| (&s.name, found(&s.text))).filter(|(_, found)| !found.is_empty());
    let leaked = leaked.map(|(name, found)| format!("{} [{}]", name, found.join(", "))).collect();
    (left.count(), leaked)
}

fn field_leaks(text: &str) -> Vec<String> {
    content_leaks(text, FIELD).into_iter().map(String::from).collect()
}

#[test]
fn clean_no_field_of_an_answer_leaves_the_sdk_in_its_text() {
    let Some(target) = usable_op(true) else {
        println!("SKIP: {}", NO_ANSWER);
        return;
    };

    let sinks: Sinks = Rc::new(RefCell::new(Vec::new()));
    let mut texts: Vec<(String, Value)> = Vec::new();

    for (name, ctype, text) in answers() {
        for status in [200, 404] {
            for ctrl in ctrls() {
                let text = text.clone();
                let fetch = vfn(move |_| text_response(status, ctype, &text));
                let sdk = make_sdk_fetch(fetch, &sinks, None, Vec::new(), None);
                drive(&sdk, &target, ctrl.clone(), &sinks);
                texts.push((format!("{}/{}", name, status), getpath(&["explain", "result", "text"], &ctrl)));
            }
        }
    }

    let (swept, leaked) = diagnosed(&sinks, field_leaks);
    println!("clean: answer swept {} surface(s), {} leak(s)", swept, leaked.len());
    assert!(leaked.is_empty(), "a field of an answer leaked through: {}", leaked.join("; "));

    // The rest of the text is kept as the server wrote it.
    let kept = Value::str(answers()[0].2.replace(FIELD, MASK));
    for key in ["json/200", "json/404"] {
        let explained: Vec<&Value> = texts.iter().filter(|(k, _)| k == key).skip(1).map(|(_, t)| t).collect();
        assert_eq!(vec![&kept, &kept], explained, "{}: the text of the explain record", key);
    }
}

#[test]
fn clean_the_sweep_can_see_a_field() {
    let Some(target) = usable_op(true) else {
        println!("SKIP: {}", NO_ANSWER);
        return;
    };

    for (name, ctype, text) in answers() {
        let sinks: Sinks = Rc::new(RefCell::new(Vec::new()));
        let fetch = vfn(move |_| text_response(404, ctype, &text));
        let off = Some(jo(vec![("active", Value::Bool(false))]));
        let sdk = make_sdk_fetch(fetch, &sinks, off, Vec::new(), None);
        drive(&sdk, &target, jo(vec![("explain", Value::empty_map())]), &sinks);
        let (_, leaked) = diagnosed(&sinks, field_leaks);
        assert!(!leaked.is_empty(), "{}: with clean off, nothing showed the field: the sweep is blind", name);
    }
}

// A capability URL: another origin's presigned address, with a marker in its
// path and in a query value.
const CAP_HOST: &str = "files.example.net";
const CAP_PATH: &str = "CANARY-CAPPATH-r6t1y8u3i5";
const CAP_SIG: &str = "CANARY-CAPSIG-o2p7a4s9d3";

// What a signed URL states beside its signature, which no mask may hide.
const PLAIN: [&str; 4] = ["host", "3600", "application/x-canary-plain", "attachment; filename=plain.bin"];

fn capability() -> String {
    let plain: String = PLAIN.iter().enumerate().map(|(i, word)| format!("&x{}={}", i, pct(word))).collect();
    format!("https://{}/{}/object.bin?sig={}{}", CAP_HOST, CAP_PATH, CAP_SIG, plain)
}

const NO_SLOT: &str = "SKIP: no slot of this SDK moves bytes; nothing to sweep";

fn cap_leaks(text: &str) -> Vec<String> {
    let mut found = Vec::new();
    for v in [CAP_PATH, CAP_SIG] {
        for f in [v.to_string(), b64(v), pct(v)] {
            if text.contains(f.as_str()) {
                found.push(f);
            }
        }
    }
    found
}

// How many of the texts a client masks are ones that the capability URL holds.
fn cap_kept(sdk: &Rc<${Name}SDK>) -> usize {
    let cap = capability();
    let holds = |text: &str| cap.contains(text) || PLAIN.iter().any(|word| word.contains(text));
    let values = clean::clean_values(&getp(&sdk.get_root_ctx().cleancfg.borrow(), "values"));
    values.iter().filter(|value| holds(value)).count()
}

// An answer that holds the link wherever the point says one stands, in the
// record its response transform takes.
fn handed(target: &Target, point: &Value, status: i64) -> Value {
    let cap = capability();
    // Another URL than the record's, which its mask would hide.
    let other = cap.replace(CAP_HOST, "other.example.net");
    let record = jo(vec![("id", Value::str("i1"))]);
    let mut headers: Vec<(String, &str)> = Vec::new();
    if let Value::List(links) = getp(point, "links") {
        for link in links.borrow().iter() {
            let url = getp(link, "url").as_str().unwrap_or("").to_string();
            match url.strip_prefix("header:") {
                Some(name) => headers.push((name.to_lowercase(), &other)),
                None => place(&record, &url, Value::str(&cap), false),
            }
        }
    }
    let mut body = if target.name.ends_with(".list") { Value::list(vec![record]) } else { record };
    if let Value::Str(res) = getpath(&["transform", "res"], point) {
        if let Some(part) = res.strip_prefix("\`body.").and_then(|part| part.strip_suffix('\`')) {
            let whole = Value::empty_map();
            place(&whole, part, body, false);
            body = whole;
        }
    }
    let headers: Vec<(&str, &str)> = headers.iter().map(|(name, cap)| (name.as_str(), *cap)).collect();
    response(status, body, &headers)
}

#[test]
fn clean_no_link_to_a_file_leaves_the_sdk_in_any_form() {
    let Some((target, point)) = link_op() else {
        println!("clean: link skipped, no answer of this SDK hands out a link to a file");
        println!("clean: link swept 0 surface(s), 0 leak(s)");
        return;
    };

    let sinks: Sinks = Rc::new(RefCell::new(Vec::new()));
    let mut kept = 0;

    for status in [200, 404] {
        for ctrl in ctrls() {
            let (to, at) = (target.clone(), point.clone());
            let fetch = vfn(move |_| handed(&to, &at, status));
            let sdk = make_sdk_fetch(fetch, &sinks, None, Vec::new(), None);
            drive(&sdk, &target, ctrl, &sinks);
            push(&sinks, "sdk:debug", format!("{:?}", sdk));
            push(&sinks, "sdk:display", format!("{}", sdk));
            kept += cap_kept(&sdk);
        }
    }

    let (swept, leaked) = diagnosed(&sinks, cap_leaks);
    println!("clean: link swept {} surface(s), {} leak(s)", swept, leaked.len());
    assert!(leaked.is_empty(), "a link to a file leaked through: {}", leaked.join("; "));
    assert_eq!(0, kept, "a client kept what a link holds after its call");
}

#[test]
fn clean_the_sweep_can_see_a_link() {
    let Some((target, point)) = link_op() else {
        println!("{}", NO_LINK);
        return;
    };

    let sinks: Sinks = Rc::new(RefCell::new(Vec::new()));
    let to = target.clone();
    let fetch = vfn(move |_| handed(&to, &point, 200));
    let off = Some(jo(vec![("active", Value::Bool(false))]));
    let sdk = make_sdk_fetch(fetch, &sinks, off, Vec::new(), None);
    drive(&sdk, &target, jo(vec![("explain", Value::empty_map())]), &sinks);
    let (_, leaked) = diagnosed(&sinks, cap_leaks);
    assert!(!leaked.is_empty(), "with clean off, nothing showed the link: the sweep is blind");
}

type Transfer = fn(&Rc<${Name}SDK>, Value, Value) -> (Result<Value, ${Name}Error>, Value);

${transfers}
// Generated: each slot's read and write (entity, slot, way, operation).
const SLOTS: &[(&str, &str, &str, &str, Transfer)] = &[
${slotTable}
];

// What a call on the slot's point needs, and the media type it moves.
fn slot_point(entity: &str, op: &str, slot: &str, way: &str) -> (Value, Value) {
    let plain = construct(with_credential(false, vec![]));
    let entities = getp(&plain.get_root_ctx().config.borrow(), "entity");
    let opdef = getp(&getp(&getp(&entities, entity), "op"), op);
    let side = if "read" == way { "response" } else { "body" };
    if let Value::List(points) = getp(&opdef, "points") {
        for point in points.borrow().iter() {
            let part = getp(point, side);
            if getp(&part, "kind") != Value::str("raw") || getp(&part, "binary") != Value::Bool(true) {
                continue;
            }
            let action = match getp(&getp(point, "select"), "$action") {
                Value::Str(s) => s,
                _ => String::new(),
            };
            if action != slot {
                continue;
            }
            return (call_args(point), getp(&part, "media"));
        }
    }
    (Value::empty_map(), Value::Noval)
}

// What the other origin answers once the redirect is followed.
#[derive(Clone, Copy, PartialEq)]
enum Far {
    Ok,
    Denied,
    Transport,
}

const FARS: [Far; 3] = [Far::Ok, Far::Denied, Far::Transport];

impl Far {
    fn name(&self) -> &'static str {
        match self {
            Far::Ok => "ok",
            Far::Denied => "denied",
            Far::Transport => "transport",
        }
    }

    // Each answer carries its own URL, as the platform's would.
    fn answer(&self, url: &str, way: &str, media: &Value) -> Value {
        let answered = |status: f64, ctype: &str, body: Value, json: Value| {
            jo(vec![
                ("status", Value::Num(status)),
                ("statusText", Value::str(if status < 400.0 { "OK" } else { "Forbidden" })),
                ("headers", jo(vec![
                    ("content-type", Value::str(ctype)),
                    ("content-location", Value::str(url)),
                ])),
                ("url", Value::str(url)),
                ("body", body),
                ("json", json_thunk(json)),
            ])
        };
        match self {
            Far::Ok if "read" == way => {
                let ctype = match media {
                    Value::Str(m) => m.clone(),
                    _ => "application/octet-stream".to_string(),
                };
                answered(200.0, &ctype, bytes_value(CONTENT.as_bytes()), Value::Noval)
            }
            Far::Ok => {
                let data = jo(vec![("id", Value::str("p1"))]);
                answered(200.0, "application/json", Value::str(vs::jsonify(&data, None)), data)
            }
            Far::Denied => {
                // Written unescaped, as the reference writes it.
                let body = format!(r#"{{"error":"signature expired","url":"{}"}}"#, url);
                let data = jo(vec![("error", Value::str("signature expired")), ("url", Value::str(url))]);
                answered(403.0, "application/json", Value::str(body), data)
            }
            Far::Transport => jo(vec![(
                "__err__",
                Value::str(format!("connection reset (URL was: {:?})", url)),
            )]),
        }
    }
}

// The transport beneath the hop rule: the API redirects every transfer to
// the capability URL, and that origin answers as far does.
fn cap_fetch(far: Far, way: &str, media: Value, hops: Rc<RefCell<Vec<String>>>) -> Value {
    let way = way.to_string();
    Value::func(move |_inj, args, _r, _st| {
        let url = match vs::get_elem(args, &Value::Num(0.0), Value::Noval) {
            Value::Str(s) => s,
            _ => String::new(),
        };
        let def = vs::get_elem(args, &Value::Num(1.0), Value::Noval);
        hops.borrow_mut().push(url.clone());
        if !url.starts_with(&format!("https://{}/", CAP_HOST)) {
            let get = match getp(&def, "method") {
                Value::Str(m) => m.eq_ignore_ascii_case("GET"),
                _ => true,
            };
            return jo(vec![
                ("status", Value::Num(if get { 302.0 } else { 307.0 })),
                ("statusText", Value::str("Redirect")),
                ("headers", jo(vec![("location", Value::str(capability()))])),
                ("body", Value::str("")),
                ("json", json_thunk(Value::Noval)),
            ]);
        }
        far.answer(&url, &way, &media)
    })
}

// Asks each call, once it has its answer, whether it hides the plain words.
struct PlainFeature {
    seen: Rc<RefCell<Vec<String>>>,
}

impl Feature for PlainFeature {
    fn name(&self) -> String {
        "plain".to_string()
    }
    fn active(&self) -> bool {
        true
    }
    fn pre_response(&mut self, ctx: &Rc<Context>) {
        self.seen.borrow_mut().push(clean::clean_str(ctx, &PLAIN.join(" ")));
    }
}

// A live client, as a transfer's redirect is followed only live; the other
// origin is one a write may follow to when listed.
fn capability_sdk(
    fetch: Value,
    sinks: &Sinks,
    listed: bool,
    cleanopts: Option<Value>,
    extra: Vec<FeatureRef>,
) -> Rc<${Name}SDK> {
    let opts = sweep_options(fetch, sinks, cleanopts, None);
    setp(&opts, "base", Value::str("https://api.example.test"));
    let hosts = Value::list(if listed { vec![Value::str(CAP_HOST)] } else { Vec::new() });
    setp(&getp(&opts, "feature"), "binary", jo(vec![("active", Value::Bool(false)), ("hosts", hosts)]));
    // Live, a signing scheme is refused without its feature.
    if signs() {
        setp(&getp(&opts, "feature"), "hmac", jo(vec![("active", Value::Bool(true))]));
    }
    let sdk = construct_live(opts);
    extend(&sdk, sinks, extra);
    sdk
}

fn cap_transfer(
    sdk: &Rc<${Name}SDK>,
    slot: &(&str, &str, &str, &str, Transfer),
    mtch: &Value,
    ctrl: Value,
    sinks: &Sinks,
) -> Option<${Name}Error> {
    let held = getp(&ctrl, "explain");
    let (res, matched) = (slot.4)(sdk, vs::clone(mtch), ctrl.clone());
    let out = match res {
        Ok(out) => {
            push_value(sinks, "result", &out);
            None
        }
        Err(err) => {
            push_error(sinks, "error", &err);
            Some(err)
        }
    };
    push_value(sinks, "match", &matched);
    push_value(sinks, "ctrl", &ctrl);
    let explain = getp(&ctrl, "explain");
    if let Value::Map(_) = explain {
        push_value(sinks, "explain", &explain);
    }
    if let Value::Map(_) = held {
        if !same_node(&held, &explain) {
            push_value(sinks, "explain:held", &held);
        }
    }
    push(sinks, "sdk:debug", format!("{:?}", sdk));
    push(sinks, "sdk:display", format!("{}", sdk));
    out
}

#[test]
fn clean_no_capability_url_leaves_the_sdk_in_any_form() {
    if SLOTS.is_empty() {
        println!("clean: capability skipped, this SDK declares no binary slot");
        println!("clean: capability swept 0 surface(s), 0 leak(s)");
        return;
    }

    let sinks: Sinks = Rc::new(RefCell::new(Vec::new()));
    let hops: Rc<RefCell<Vec<String>>> = Rc::new(RefCell::new(Vec::new()));
    let mut errors: Vec<(String, ${Name}Error)> = Vec::new();
    let seen: Rc<RefCell<Vec<String>>> = Rc::new(RefCell::new(Vec::new()));
    let mut kept = 0;

    for slot in SLOTS {
        let (mtch, media) = slot_point(slot.0, slot.3, slot.1, slot.2);
        // A write follows to another origin only where its host is listed.
        let listings: &[bool] = if "write" == slot.2 { &[true, false] } else { &[false] };
        for listed in listings {
            for far in FARS {
                for variant in ["throw", "explain", "nothrow"] {
                    let ctrl = match variant {
                        "explain" => jo(vec![("explain", Value::empty_map())]),
                        "nothrow" => jo(vec![("throw", Value::Bool(false)), ("explain", Value::empty_map())]),
                        _ => Value::Noval,
                    };
                    let key = format!("{}/{}/{}/{}/{}/{}", slot.0, slot.1, slot.2,
                        if *listed { "listed" } else { "unlisted" }, far.name(), variant);
                    let fetch = cap_fetch(far, slot.2, media.clone(), hops.clone());
                    let plain: FeatureRef = Rc::new(RefCell::new(PlainFeature { seen: seen.clone() }));
                    let sdk = capability_sdk(fetch, &sinks, *listed, None, vec![plain]);
                    if let Some(err) = cap_transfer(&sdk, slot, &mtch, ctrl, &sinks) {
                        errors.push((key, err));
                    }
                    kept += cap_kept(&sdk);
                }
            }
        }
    }

    let leaked: Vec<String> = sinks
        .borrow()
        .iter()
        .filter_map(|s| {
            let found = cap_leaks(&s.text);
            if found.is_empty() {
                None
            } else {
                Some(format!("{} [{}]", s.name, found.join(", ")))
            }
        })
        .collect();

    println!(
        "clean: capability swept {} surface(s), {} leak(s)",
        sinks.borrow().len(),
        leaked.len()
    );

    assert!(leaked.is_empty(), "a capability URL leaked through: {}", leaked.join("; "));

    // The URL is a secret of its call: the client keeps none of it, and the
    // plain words beside its signature stay readable.
    let seen = seen.borrow();
    let hid: Vec<&String> = seen.iter().filter(|text| PLAIN.join(" ") != **text).collect();
    println!(
        "clean: capability left {} value(s) with the client, hid plain words in {} call(s)",
        kept,
        hid.len()
    );
    assert_eq!(0, kept, "a client kept what a capability URL holds after its call");
    assert!(!seen.is_empty(), "no call was asked what it hides");
    assert!(hid.is_empty(), "a call hides plain words: {}", hid[0]);

    // The positive half: the redirect was followed, and what was refused says so.
    let cap = capability();
    assert!(
        hops.borrow().iter().any(|h| *h == cap),
        "no transfer reached the other origin: the sweep followed nothing"
    );
    for slot in SLOTS.iter().filter(|s| "write" == s.2) {
        let key = format!("{}/{}/write/unlisted/ok/throw", slot.0, slot.1);
        let code = errors.iter().find(|(k, _)| *k == key).map(|(_, e)| e.code.clone());
        assert_eq!(code.as_deref(), Some("binary_redirect_refused"), "an unlisted write must refuse the redirect: {}", key);
    }
}

#[test]
fn clean_the_sweep_can_see_a_capability_url() {
    let Some(slot) = SLOTS.first() else {
        println!("{}", NO_SLOT);
        return;
    };

    let sinks: Sinks = Rc::new(RefCell::new(Vec::new()));
    let (mtch, media) = slot_point(slot.0, slot.3, slot.1, slot.2);
    let fetch = cap_fetch(Far::Transport, slot.2, media, Rc::new(RefCell::new(Vec::new())));
    let off = Some(jo(vec![("active", Value::Bool(false))]));
    let sdk = capability_sdk(fetch, &sinks, true, off, Vec::new());
    let err = cap_transfer(&sdk, slot, &mtch, jo(vec![("explain", Value::empty_map())]), &sinks);
    assert!(err.is_some(), "a transport failure at the other origin must fail the transfer");
    let leaked = sinks.borrow().iter().filter(|s| !cap_leaks(&s.text).is_empty()).count();
    assert!(0 < leaked, "with clean off, nothing showed the capability URL: the sweep is blind");
}
`
}


function ruststr(s: string): string {
  return String(s).replace(/\\/g, '\\\\').replace(/"/g, '\\"')
}


export {
  TestClean
}
