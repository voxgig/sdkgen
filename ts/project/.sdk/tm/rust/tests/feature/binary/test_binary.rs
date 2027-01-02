// Every binary slot this SDK has, moved through the binary feature against a
// local listener that honours ranges and validators, serves digests and a
// file name, and misbehaves when a case asks it to. The slots come from the
// client's own config; the entities from the generated table beside the
// codec suite.

#![allow(dead_code)]

#[path = "../../codec_entities/mod.rs"]
mod codec_entities;
#[path = "../../common/mod.rs"]
mod common;

use std::cell::RefCell;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::rc::Rc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

use codec_entities::{entity, new_client, CodecEntity, Handle};
use RUSTCRATE::core::control::{BinaryCtrl, DigestInfo, Progress, ResumeToken};
use RUSTCRATE::core::helpers::{get_str, getp, getpath, ja, jo, setp};
use RUSTCRATE::core::types::FetcherFn;
use RUSTCRATE::feature::binary::plugin::plugins;
use RUSTCRATE::feature::binary::{FileTruncate, FileWrite, FILE_TRUNCATE, FILE_WRITE};
use RUSTCRATE::utility::binary::Sink;
use RUSTCRATE::utility::clean::base64_encode;
use RUSTCRATE::utility::transfer::percent_decode;
use RUSTCRATE::{make_config, OpWith, ProjectNameError, Value};

const ETAG: &str = "\"v1\"";
const SIZE: usize = 70000;

type R = Result<(), String>;

#[derive(Clone, Default)]
struct Arrived {
    method: String,
    url: String,
    headers: Vec<(String, String)>,
    body: Vec<u8>,
}

impl Arrived {
    fn header(&self, name: &str) -> Option<String> {
        self.headers.iter().find(|(k, _)| k == name).map(|(_, v)| v.clone())
    }
}

#[derive(Default)]
struct State {
    fault: String,
    name: String,
    arrivals: Vec<Arrived>,
    media: Vec<(String, String)>,
}

#[derive(Clone)]
struct Net {
    base: String,
    state: Arc<Mutex<State>>,
}

impl Net {
    fn fault(&self, fault: &str, name: Option<&str>) {
        let mut s = self.state.lock().unwrap();
        s.fault = fault.to_string();
        s.name = name.unwrap_or("take.bin").to_string();
    }

    fn arrivals(&self) -> Vec<Arrived> {
        self.state.lock().unwrap().arrivals.clone()
    }
}

fn file(url: &str) -> Vec<u8> {
    (0..SIZE).map(|i| ((i * 7 + url.len()) & 255) as u8).collect()
}

fn sha(alg: &str, body: &[u8]) -> String {
    let algo = if "sha-512" == alg { &ring::digest::SHA512 } else { &ring::digest::SHA256 };
    format!("{}=:{}:", alg, base64_encode(ring::digest::digest(algo, body).as_ref()))
}

fn percent(name: &str) -> String {
    name.bytes()
        .map(|b| {
            if b.is_ascii_alphanumeric() || b"-._~".contains(&b) {
                (b as char).to_string()
            } else {
                format!("%{:02X}", b)
            }
        })
        .collect()
}

// A connection that ends before its request's empty line has asked for nothing.
fn read_request(reader: &mut BufReader<TcpStream>) -> std::io::Result<Arrived> {
    let mut read = || -> std::io::Result<String> {
        let mut line = String::new();
        reader.read_line(&mut line)?;
        let whole = line.strip_suffix('\n').ok_or(std::io::ErrorKind::UnexpectedEof)?;
        Ok(whole.trim_end().to_string())
    };
    let line = read()?;
    let mut words = line.split(' ');
    let method = words.next().unwrap_or("").to_string();
    let url = words.next().unwrap_or("").split('?').next().unwrap_or("").to_string();
    let mut headers = Vec::new();
    loop {
        let h = read()?;
        if h.is_empty() {
            break;
        }
        if let Some((k, v)) = h.split_once(':') {
            headers.push((k.trim().to_lowercase(), v.trim().to_string()));
        }
    }
    let mut body = Vec::new();
    let chunked = headers.iter().any(|(k, v)| k == "transfer-encoding" && v.contains("chunked"));
    if chunked {
        loop {
            let mut size = String::new();
            reader.read_line(&mut size)?;
            let n = usize::from_str_radix(size.trim().split(';').next().unwrap_or("0"), 16).unwrap_or(0);
            let mut chunk = vec![0u8; n + 2];
            reader.read_exact(&mut chunk)?;
            if 0 == n {
                break;
            }
            body.extend_from_slice(&chunk[..n]);
        }
    } else if let Some((_, v)) = headers.iter().find(|(k, _)| k == "content-length") {
        body = vec![0u8; v.parse().unwrap_or(0)];
        reader.read_exact(&mut body)?;
    }
    Ok(Arrived { method, url, headers, body })
}

fn respond(out: &mut TcpStream, status: &str, headers: &[(String, String)], body: &[u8]) -> std::io::Result<()> {
    let mut head = format!("HTTP/1.1 {}\r\nconnection: close\r\n", status);
    for (k, v) in headers {
        head.push_str(&format!("{}: {}\r\n", k, v));
    }
    head.push_str("\r\n");
    out.write_all(head.as_bytes())?;
    out.write_all(body)?;
    out.flush()
}

fn serve(stream: TcpStream, state: &Arc<Mutex<State>>) -> std::io::Result<()> {
    let mut reader = BufReader::new(stream.try_clone()?);
    let req = read_request(&mut reader)?;
    let mut out = stream;
    let (fault, name, media) = {
        let mut s = state.lock().unwrap();
        s.arrivals.push(req.clone());
        let media = s.media.iter().find(|(u, _)| *u == req.url).map(|(_, m)| m.clone());
        (s.fault.clone(), s.name.clone(), media.unwrap_or("application/octet-stream".to_string()))
    };
    let h = |k: &str, v: &str| (k.to_string(), v.to_string());

    if "GET" != req.method {
        let im = req.header("if-match");
        if (im.is_some() && im.as_deref() != Some(ETAG)) || req.header("if-none-match").as_deref() == Some("*") {
            return respond(&mut out, "412 Precondition Failed", &[h("content-type", "application/json")], b"{\"error\":\"precondition\"}");
        }
        return respond(&mut out, "200 OK", &[h("content-type", "application/json"), h("etag", "\"v2\"")], b"{\"id\":\"p1\"}");
    }

    let body = file(&req.url);
    let printable = name.bytes().all(|b| (0x20..0x7f).contains(&b));
    let disposition = if printable {
        format!("attachment; filename=\"{}\"", name.replace('\\', "\\\\").replace('"', "\\\""))
    } else {
        format!("attachment; filename*=UTF-8''{}", percent(&name))
    };
    let mut headers = vec![
        h("content-type", if "wrongtype" == fault { "text/html" } else { &media }),
        h("etag", ETAG),
        h("accept-ranges", "bytes"),
        h("content-disposition", &disposition),
    ];
    if "nodigest" != fault && "sha512" != fault {
        headers.push(h("repr-digest", &sha("sha-256", if "corrupt" == fault { b"x" } else { &body })));
    }
    if "sha512" == fault {
        headers.push(h("content-digest", &sha("sha-512", &body)));
    }

    let range = req.header("range").and_then(|r| {
        let spec = r.strip_prefix("bytes=")?.to_string();
        let (a, b) = spec.split_once('-')?;
        Some((a.to_string(), b.to_string()))
    });
    if let (Some((a, b)), false) = (range, "norange" == fault) {
        let (mut start, mut end) = if a.is_empty() {
            (SIZE - b.parse::<usize>().unwrap_or(0), SIZE - 1)
        } else {
            (a.parse().unwrap_or(0), b.parse::<usize>().unwrap_or(0).min(SIZE - 1))
        };
        if "badrange" == fault {
            start += 1;
            end += 1;
        }
        let part = &body[start.min(SIZE)..(end + 1).min(SIZE)];
        headers.push(h("content-range", &format!("bytes {}-{}/{}", start, end, SIZE)));
        headers.push(h("content-length", &part.len().to_string()));
        return respond(&mut out, "206 Partial Content", &headers, part);
    }

    if "gzip" == fault {
        let mut enc = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::default());
        enc.write_all(&body)?;
        let zipped = enc.finish()?;
        headers.push(h("content-encoding", "gzip"));
        headers.push(h("content-length", &zipped.len().to_string()));
        return respond(&mut out, "200 OK", &headers, &zipped);
    }

    if "chunked" == fault {
        // No declared length: the connection's close ends the body.
        return respond(&mut out, "200 OK", &headers, &body);
    }

    headers.push(h("content-length", &body.len().to_string()));
    if "stall" == fault {
        respond(&mut out, "200 OK", &headers, &body[..1000])?;
        std::thread::sleep(std::time::Duration::from_secs(5));
        return Ok(());
    }
    respond(&mut out, "200 OK", &headers, &body)
}

fn listen(media: Vec<(String, String)>) -> Net {
    let listener = TcpListener::bind("127.0.0.1:0").expect("a local listener");
    let base = format!("http://{}", listener.local_addr().unwrap());
    let state = Arc::new(Mutex::new(State { name: "take.bin".to_string(), media, ..Default::default() }));
    let served = state.clone();
    std::thread::spawn(move || {
        for stream in listener.incoming().flatten() {
            let state = served.clone();
            std::thread::spawn(move || {
                let _ = serve(stream, &state);
            });
        }
    });
    Net { base, state }
}

fn strs(val: &Value) -> Vec<Value> {
    match val {
        Value::List(l) => l.borrow().clone(),
        _ => Vec::new(),
    }
}

fn keys(val: &Value) -> Vec<String> {
    match val {
        Value::Map(m) => {
            let mut k: Vec<String> = m.borrow().keys().cloned().collect();
            k.sort();
            k
        }
        _ => Vec::new(),
    }
}

// What a call on the point must carry: its path parameters, and the fields
// its selector requires to exist.
fn params(point: &Value) -> Value {
    let out = Value::empty_map();
    for part in strs(&getp(point, "parts")) {
        if let Value::Str(s) = part {
            if s.starts_with('{') && s.ends_with('}') && 2 < s.len() {
                setp(&out, &s[1..s.len() - 1], Value::str("p1"));
            }
        }
    }
    for arg in strs(&getp(&getp(point, "args"), "params")) {
        if let Some(name) = get_str(&arg, "name") {
            setp(&out, &name, Value::str("p1"));
        }
    }
    for name in strs(&getp(&getp(point, "select"), "exist")) {
        if let Value::Str(name) = name {
            if getp(&out, &name).is_noval() {
                setp(&out, &name, Value::str("p1"));
            }
        }
    }
    out
}

fn url_of(point: &Value) -> String {
    let parts: Vec<String> = strs(&getp(point, "parts"))
        .iter()
        .map(|p| match p {
            Value::Str(s) if s.starts_with('{') => "p1".to_string(),
            Value::Str(s) => s.clone(),
            _ => String::new(),
        })
        .collect();
    format!("/{}", parts.join("/"))
}

#[derive(Clone)]
struct Slot {
    entity: String,
    slot: String,
    op: String,
    point: Value,
}

fn label(s: &Slot) -> String {
    format!("{}.{}{}", s.entity, s.op, if s.slot.is_empty() { String::new() } else { format!(":{}", s.slot) })
}

struct Found {
    read: Vec<Slot>,
    write: Vec<Slot>,
    multipart: Vec<Slot>,
}

// The slots as the SDK's own table names them, which the generator derives:
// an unnamed raw binary write beside no unnamed read is no slot, but a
// session's append or a plain operation's body.
fn slots() -> Found {
    let config = make_config();
    let entmap = getp(&config, "entity");
    let mut out = Found { read: Vec::new(), write: Vec::new(), multipart: Vec::new() };
    let probe = new_client(o(vec![
        ("base", Value::str("http://api.test")),
        ("auth", jo(vec![("active", Value::Bool(false))])),
    ]));
    let binary = |v: &Value| getp(v, "binary") == Value::Bool(true);
    let kind = |v: &Value| get_str(v, "kind").unwrap_or_default();
    let named = |point: &Value| get_str(&getp(point, "select"), "$action").unwrap_or_default();
    for ename in keys(&entmap) {
        let ops = getp(&getp(&entmap, &ename), "op");
        let table = entity(&probe, &ename).map(|e| e.slots).unwrap_or_default();
        let point_of = |opname: &str, side: &str, slot: &str| {
            strs(&getp(&getp(&ops, opname), "points")).into_iter().find(|p| {
                let part = getp(p, side);
                "raw" == kind(&part) && binary(&part) && named(p) == slot
            })
        };
        for (slot, read, write) in &table {
            if *read {
                if let Some(point) = point_of("load", "response", slot) {
                    out.read.push(Slot { entity: ename.clone(), slot: slot.to_string(), op: "load".into(), point });
                }
            }
            if *write {
                for opname in ["update", "patch", "create"] {
                    if let Some(point) = point_of(opname, "body", slot) {
                        out.write.push(Slot { entity: ename.clone(), slot: slot.to_string(), op: opname.into(), point });
                        break;
                    }
                }
            }
        }
        for opname in keys(&ops) {
            if !["update", "patch", "create"].contains(&opname.as_str()) {
                continue;
            }
            for point in strs(&getp(&getp(&ops, &opname), "points")) {
                let body = getp(&point, "body");
                if "multipart" == kind(&body) && strs(&getp(&body, "fields")).iter().any(binary) {
                    out.multipart.push(Slot { entity: ename.clone(), slot: named(&point), op: opname.clone(), point });
                }
            }
        }
    }
    for found in [&mut out.read, &mut out.write, &mut out.multipart] {
        found.retain(reached);
    }
    out
}

// Whether a call reaches a slot's endpoint without a transfer header, for which the
// suite has no value: else it is left out, by name. A call reaches its operation's only
// endpoint, and the only one without an action, whatever it lacks.
fn reached(s: &Slot) -> bool {
    static SAID: std::sync::Mutex<Vec<String>> = std::sync::Mutex::new(Vec::new());
    let rivals = points_of(&s.entity, &s.op).iter()
        .filter(|one| !s.slot.is_empty() || get_str(&getp(one, "select"), "$action").is_none()).count();
    let header = declared(&s.point, "header").into_iter()
        .find(|arg| 1 < rivals && exist(&s.point).contains(&name_of(arg)) && is_transfer(&wire_of(arg)));
    let Some(arg) = header else { return true };
    let line = format!("binary: {} left out, its endpoint requires {}", label(s), wire_of(&arg));
    let mut said = SAID.lock().unwrap();
    if !said.contains(&line) {
        println!("{}", line);
        said.push(line);
    }
    false
}

fn has(plugin: &str) -> bool {
    let p = plugins();
    match plugin {
        "stream" => p.stream.is_some(),
        "fs" => p.fs.is_some(),
        "resume" => p.resume.is_some(),
        "session-tus" => p.session_tus.is_some(),
        "session-rufh" => p.session_rufh.is_some(),
        _ => p.digest.is_some(),
    }
}

fn featured(name: &str) -> bool {
    !getp(&getp(&make_config(), "feature"), name).is_nullish()
}

// These features on, and a retry only where it is one of them.
fn unretried(on: &[&str]) -> Value {
    let features = Value::empty_map();
    if featured("retry") {
        setp(&features, "retry", o(vec![("active", Value::Bool(false))]));
    }
    for name in on {
        setp(&features, name, o(vec![("active", Value::Bool(true))]));
    }
    o(vec![("feature", features)])
}

// The listener finds a file by its route, to which a project may add a prefix.
fn client(net: &Net, opts: Value, sdkopts: Value) -> codec_entities::Client {
    client_at(&net.base, opts, sdkopts)
}

fn client_at(base: &str, opts: Value, sdkopts: Value) -> codec_entities::Client {
    let binary = jo(vec![("active", Value::Bool(true))]);
    if let Value::Map(m) = &opts {
        for (k, v) in m.borrow().iter() {
            setp(&binary, k, v.clone());
        }
    }
    let all = jo(vec![("base", Value::str(base)), ("auth", jo(vec![("active", Value::Bool(false))])),
        ("path", jo(vec![("prefix", Value::str("")), ("suffix", Value::str(""))]))]);
    if let Value::Map(m) = &sdkopts {
        for (k, v) in m.borrow().iter() {
            setp(&all, k, v.clone());
        }
    }
    let features = jo(vec![("binary", binary)]);
    let given = getp(&all, "feature");
    for name in keys(&given) {
        setp(&features, &name, getp(&given, &name));
    }
    setp(&all, "feature", features);
    new_client(all)
}

fn ent(client: &codec_entities::Client, s: &Slot) -> CodecEntity {
    ent_with(client, s, held_by(s))
}

fn ent_with(client: &codec_entities::Client, s: &Slot, matched: Value) -> CodecEntity {
    let e = entity(client, &s.entity).expect("the generated table names the entity");
    (e.set)(matched);
    e
}

fn handle(client: &codec_entities::Client, s: &Slot) -> Box<dyn Handle> {
    let e = ent(client, s);
    (e.handle.as_ref().expect("an entity with a binary slot"))(&s.slot)
}

// The handle that writes a slot, on an entity whose match serves its read too.
fn storing(client: &codec_entities::Client, s: &Slot, read: &Slot) -> Box<dyn Handle> {
    let matched = held_by(read);
    for name in keys(&held_by(s)) {
        setp(&matched, &name, getp(&held_by(s), &name));
    }
    let e = ent_with(client, s, matched);
    (e.handle.as_ref().expect("an entity with a binary slot"))(&s.slot)
}

fn code<T>(res: Result<T, ProjectNameError>) -> String {
    match res {
        Ok(_) => "ok".to_string(),
        Err(e) => e.code,
    }
}

fn check(ok: bool, what: &str) -> R {
    if ok {
        Ok(())
    } else {
        Err(what.to_string())
    }
}

fn eq<T: PartialEq + std::fmt::Debug>(got: T, want: T, what: &str) -> R {
    if got == want {
        Ok(())
    } else {
        Err(format!("{}: got {:?}, want {:?}", what, got, want))
    }
}

fn o(pairs: Vec<(&str, Value)>) -> Value {
    jo(pairs)
}

fn n(v: u64) -> Value {
    Value::Num(v as f64)
}

fn span(start: f64, length: f64) -> Value {
    o(vec![("range", o(vec![("start", Value::Num(start)), ("length", Value::Num(length))]))])
}

thread_local! {
    static MADE: RefCell<Vec<std::path::PathBuf>> = const { RefCell::new(Vec::new()) };
}

// Each test removes the directories its thread made, on success and on failure.
struct Cleanup;

impl Drop for Cleanup {
    fn drop(&mut self) {
        MADE.with(|made| {
            for dir in made.borrow_mut().drain(..) {
                let _ = std::fs::remove_dir_all(dir);
            }
        });
    }
}

fn tmpdir() -> std::path::PathBuf {
    let mut bytes = [0u8; 8];
    getrandom::getrandom(&mut bytes).unwrap();
    let dir = std::env::temp_dir().join(format!("binary-test-{}", bytes.iter().map(|b| format!("{:02x}", b)).collect::<String>()));
    std::fs::create_dir_all(&dir).unwrap();
    MADE.with(|made| made.borrow_mut().push(dir.clone()));
    dir
}

fn listing(dir: &std::path::Path) -> Vec<String> {
    let mut names: Vec<String> = std::fs::read_dir(dir)
        .unwrap()
        .flatten()
        .map(|e| e.file_name().to_string_lossy().to_string())
        .collect();
    names.sort();
    names
}

// A transport that answers with the listener's headers and one byte fewer
// than they declare: it hands the body over as a reader, as the transport
// contract's response stream.
fn short_client(net: &Net) -> codec_entities::Client {
    let client = client(net, Value::Noval, Value::Noval);
    let util = client.get_root_ctx().util();
    let inner: FetcherFn = util.fetcher.borrow().clone();
    *util.fetcher.borrow_mut() = Rc::new(move |ctx, url, fetchdef| {
        let out = inner(ctx, url, fetchdef)?;
        let taken = ctx.stream_in.borrow_mut().take();
        if let Some(mut reader) = taken {
            let mut all = Vec::new();
            reader.read_to_end(&mut all).ok();
            all.pop();
            *ctx.stream_in.borrow_mut() = Some(Box::new(std::io::Cursor::new(all)));
        }
        Ok(out)
    });
    client
}

// A supplied transport that keeps each fetch definition it is handed and
// answers an upload's record.
fn recording() -> (Value, Rc<RefCell<Vec<Value>>>) {
    let defs: Rc<RefCell<Vec<Value>>> = Rc::new(RefCell::new(Vec::new()));
    let seen = defs.clone();
    let fetch = RUSTCRATE::core::helpers::vfn(move |args| {
        let def = RUSTCRATE::utility::voxgigstruct::get_elem(args, &Value::Num(1.0), Value::Noval);
        // Opened while the call is in flight, as a transport would.
        let reopen = getp(&def, "reopen");
        if !reopen.is_noval() {
            setp(&def, "reopened", RUSTCRATE::core::helpers::call_vfn(&reopen, &Value::Noval));
        }
        seen.borrow_mut().push(def);
        jo(vec![
            ("status", Value::Num(200.0)),
            ("statusText", Value::str("OK")),
            ("headers", jo(vec![("content-type", Value::str("application/json"))])),
            ("json", RUSTCRATE::core::helpers::json_thunk(jo(vec![("id", Value::str("p1"))]))),
            ("body", Value::str("{\"id\":\"p1\"}")),
        ])
    });
    (fetch, defs)
}

type Case = (String, Box<dyn Fn(&Net) -> R>);

fn ctrl_progress(seen: Rc<RefCell<Vec<Progress>>>) -> BinaryCtrl {
    BinaryCtrl {
        progress: Some(Rc::new(move |p: &Progress| seen.borrow_mut().push(p.clone()))),
        ..Default::default()
    }
}

fn read_cases(s: &Slot) -> Vec<Case> {
    let lab = label(s);
    let url = url_of(&s.point);
    let mut out: Vec<Case> = Vec::new();
    let mut add = |name: &str, run: Box<dyn Fn(&Net) -> R>| out.push((format!("{}: {}", lab, name), run));

    let (sl, u) = (s.clone(), url.clone());
    add("bytes() reads the whole file, verified", Box::new(move |net| {
        let h = handle(&client(net, Value::Noval, Value::Noval), &sl);
        let got = h.bytes(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
        eq(got, file(&u), "bytes")?;
        let info = h.info().ok_or("no info")?;
        eq(info.size, Some(SIZE as u64), "size")?;
        eq(info.etag.as_deref(), Some(ETAG), "etag")?;
        eq(info.name.as_deref(), Some("take.bin"), "name")?;
        eq(info.digest.map(|d| d.verified), Some(has("digest")), "verified")?;
        eq(net.arrivals()[0].header("accept-encoding").as_deref(), Some("identity"), "accept-encoding")
    }));

    let (sl, u) = (s.clone(), url.clone());
    add("bytes() reads a range { start, length }", Box::new(move |net| {
        let h = handle(&client(net, Value::Noval, Value::Noval), &sl);
        let got = h.bytes(span(10.0, 5.0), BinaryCtrl::default()).map_err(|e| e.msg)?;
        eq(got, file(&u)[10..15].to_vec(), "range")?;
        eq(net.arrivals()[0].header("range").as_deref(), Some("bytes=10-14"), "range header")?;
        let r = h.info().and_then(|i| i.range).ok_or("no range info")?;
        eq((r.start, r.end, r.total), (10, 14, Some(SIZE as u64)), "info range")
    }));

    let (sl, u) = (s.clone(), url.clone());
    add("bytes() reads a range { last }", Box::new(move |net| {
        let h = handle(&client(net, Value::Noval, Value::Noval), &sl);
        let got = h.bytes(o(vec![("range", o(vec![("last", n(4))]))]), BinaryCtrl::default()).map_err(|e| e.msg)?;
        eq(got, file(&u)[SIZE - 4..].to_vec(), "last")
    }));

    let sl = s.clone();
    add("a range the server ignores is refused, unless taken whole", Box::new(move |net| {
        net.fault("norange", None);
        let h = handle(&client(net, Value::Noval, Value::Noval), &sl);
        eq(code(h.bytes(span(0.0, 4.0), BinaryCtrl::default())), "binary_range_ignored".into(), "refused")?;
        let opts = span(0.0, 4.0);
        setp(&opts, "acceptWhole", Value::Bool(true));
        eq(h.bytes(opts, BinaryCtrl::default()).map_err(|e| e.msg)?.len(), SIZE, "whole")
    }));

    let sl = s.clone();
    add("a 206 for another range is refused", Box::new(move |net| {
        net.fault("badrange", None);
        let h = handle(&client(net, Value::Noval, Value::Noval), &sl);
        eq(code(h.bytes(span(0.0, 4.0), BinaryCtrl::default())), "binary_truncated".into(), "refused")
    }));

    let sl = s.clone();
    add("an invalid range is refused before any request", Box::new(move |net| {
        let h = handle(&client(net, Value::Noval, Value::Noval), &sl);
        eq(code(h.bytes(span(-1.0, 4.0), BinaryCtrl::default())), "binary_range_invalid".into(), "refused")?;
        eq(net.arrivals().len(), 0, "arrivals")
    }));

    for (fault, what) in [("wrongtype", "an undeclared media type is refused"), ("gzip", "a compressed answer is refused")] {
        let sl = s.clone();
        add(what, Box::new(move |net| {
            net.fault(fault, None);
            let h = handle(&client(net, Value::Noval, Value::Noval), &sl);
            eq(code(h.bytes(Value::Noval, BinaryCtrl::default())), "binary_type_unexpected".into(), "refused")
        }));
    }

    let sl = s.clone();
    add("fewer bytes than declared is a failed transfer", Box::new(move |net| {
        let h = handle(&short_client(net), &sl);
        eq(code(h.bytes(Value::Noval, BinaryCtrl::default())), "binary_truncated".into(), "refused")
    }));

    let sl = s.clone();
    add("past limit.buffer is refused in memory", Box::new(move |net| {
        let h = handle(&client(net, Value::Noval, o(vec![("limit", o(vec![("buffer", n(100))]))])), &sl);
        eq(code(h.bytes(Value::Noval, BinaryCtrl::default())), "binary_too_large".into(), "refused")
    }));

    let sl = s.clone();
    add("past limit.buffer with no declared length is refused as it arrives", Box::new(move |net| {
        net.fault("chunked", None);
        let h = handle(&client(net, Value::Noval, o(vec![("limit", o(vec![("buffer", n(100))]))])), &sl);
        eq(code(h.bytes(Value::Noval, BinaryCtrl::default())), "binary_too_large".into(), "refused")
    }));

    let sl = s.clone();
    add("a digest that does not match fails closed", Box::new(move |net| {
        net.fault("corrupt", None);
        let h = handle(&client(net, Value::Noval, Value::Noval), &sl);
        if has("digest") {
            eq(code(h.bytes(Value::Noval, BinaryCtrl::default())), "binary_digest_mismatch".into(), "refused")
        } else {
            h.bytes(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
            eq(h.info().and_then(|i| i.digest).map(|d| d.verified), Some(false), "verified")
        }
    }));

    let sl = s.clone();
    add("a SHA-512 Content-Digest is verified", Box::new(move |net| {
        net.fault("sha512", None);
        let h = handle(&client(net, Value::Noval, Value::Noval), &sl);
        h.bytes(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
        let d = h.info().and_then(|i| i.digest).ok_or("no digest")?;
        eq((d.algorithm.as_str(), d.verified), ("sha-512", has("digest")), "digest")
    }));

    let sl = s.clone();
    add("digest.required refuses a file with no digest", Box::new(move |net| {
        net.fault("nodigest", None);
        let h = handle(&client(net, o(vec![("digest", o(vec![("required", Value::Bool(true))]))]), Value::Noval), &sl);
        eq(code(h.bytes(Value::Noval, BinaryCtrl::default())), "binary_digest_required".into(), "refused")
    }));

    let sl = s.clone();
    add("read: false refuses before any request", Box::new(move |net| {
        let h = handle(&client(net, o(vec![("read", Value::Bool(false))]), Value::Noval), &sl);
        eq(code(h.bytes(Value::Noval, BinaryCtrl::default())), "binary_denied".into(), "bytes")?;
        if has("fs") {
            let dir = tmpdir();
            let kept = dir.join("kept.bin");
            std::fs::write(&kept, "mine").unwrap();
            eq(code(h.save(&kept.to_string_lossy(), Value::Noval, BinaryCtrl::default())), "binary_denied".into(), "save")?;
        }
        eq(net.arrivals().len(), 0, "arrivals")
    }));

    let sl = s.clone();
    add("progress reports the count, and once at the end", Box::new(move |net| {
        let seen = Rc::new(RefCell::new(Vec::new()));
        let h = handle(&client(net, Value::Noval, Value::Noval), &sl);
        h.bytes(Value::Noval, ctrl_progress(seen.clone())).map_err(|e| e.msg)?;
        let last = seen.borrow().last().cloned().ok_or("no progress")?;
        eq(last, Progress { slot: sl.slot.clone(), direction: "read".into(), count: SIZE as u64,
            total: Some(SIZE as u64), attempt: 1, restarted: false }, "last progress")
    }));

    if has("stream") {
        let (sl, u) = (s.clone(), url.clone());
        add("stream() yields the file a chunk at a time", Box::new(move |net| {
            let h = handle(&client(net, Value::Noval, Value::Noval), &sl);
            let mut reader = h.stream(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
            let mut got = Vec::new();
            reader.read_to_end(&mut got).map_err(|e| e.to_string())?;
            eq(got, file(&u), "stream")?;
            eq(reader.info().and_then(|i| i.size), Some(SIZE as u64), "size")
        }));

        let sl = s.clone();
        add("stream() fails on its last read when bytes are missing", Box::new(move |net| {
            let h = handle(&short_client(net), &sl);
            let mut reader = h.stream(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
            let mut got = Vec::new();
            let e = reader.read_to_end(&mut got).err().ok_or("no failure")?;
            eq(RUSTCRATE::utility::binary::sdk_error(&e).map(|e| e.code), Some("binary_truncated".into()), "code")
        }));

        let (sl, u) = (s.clone(), url.clone());
        add("pipe() writes into a callback and a writer", Box::new(move |net| {
            let h = handle(&client(net, Value::Noval, Value::Noval), &sl);
            let mut got = Vec::new();
            let mut cb = |chunk: &[u8]| -> std::io::Result<()> {
                got.extend_from_slice(chunk);
                Ok(())
            };
            check(h.pipe(Sink::Callback(&mut cb), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?, "resolves to the entity")?;
            eq(got, file(&u), "callback")?;
            let mut written: Vec<u8> = Vec::new();
            h.pipe(Sink::Writer(&mut written), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
            eq(written, file(&u), "writer")
        }));
    } else {
        let sl = s.clone();
        add("stream() and pipe() name the stream plugin", Box::new(move |net| {
            let h = handle(&client(net, Value::Noval, Value::Noval), &sl);
            let mut cb = |_c: &[u8]| -> std::io::Result<()> { Ok(()) };
            for e in [h.stream(Value::Noval, BinaryCtrl::default()).err(), h.pipe(Sink::Callback(&mut cb), Value::Noval, BinaryCtrl::default()).err()] {
                let e = e.ok_or("not refused")?;
                eq(e.code.as_str(), "binary_feature_inactive", "code")?;
                check(e.msg.contains("stream plugin"), &e.msg)?;
            }
            Ok(())
        }));
    }

    if has("fs") {
        for (label, base) in [
            ("ASCII", format!("{}.bin", "n".repeat(251))),
            ("multi-byte", "\u{00e9}".repeat(127) + "x"),
        ] {
            let (sl, u) = (s.clone(), url.clone());
            let name = format!("a destination name of 255 bytes ({}) saves, and leaves no partial file", label);
            let named = name.clone();
            add(&name, Box::new(move |net| {
                assert_eq!(base.len(), 255);
                let dir = tmpdir();
                let path = dir.join(&base);
                // A file system with a shorter name limit cannot hold the case.
                if std::fs::write(&path, b"").and_then(|_| std::fs::remove_file(&path)).is_err() {
                    println!("binary: skip {}: the temporary directory holds no 255-byte name", named);
                    return Ok(());
                }
                let h = handle(&client(net, Value::Noval, Value::Noval), &sl);
                check(h.save(&path.to_string_lossy(), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?, "resolves to the entity")?;
                eq(std::fs::read(&path).unwrap(), file(&u), "content")?;
                eq(listing(&dir), vec![base.clone()], "listing")
            }));
        }

        let (sl, u) = (s.clone(), url.clone());
        add("save() writes the file whole, owner-only, and never over one", Box::new(move |net| {
            let dir = tmpdir();
            let path = dir.join("out.bin");
            let p = path.to_string_lossy().to_string();
            let h = handle(&client(net, Value::Noval, Value::Noval), &sl);
            check(h.save(&p, Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?, "resolves to the entity")?;
            eq(std::fs::read(&path).unwrap(), file(&u), "content")?;
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                eq(std::fs::metadata(&path).unwrap().permissions().mode() & 0o777, 0o600, "mode")?;
            }
            std::fs::write(&path, "mine").unwrap();
            net.state.lock().unwrap().arrivals.clear();
            eq(code(h.save(&p, Value::Noval, BinaryCtrl::default())), "binary_exists".into(), "exists")?;
            eq(std::fs::read_to_string(&path).unwrap(), "mine".to_string(), "kept")?;
            eq(net.arrivals().len(), 0, "an existing file is refused before any request")?;
            h.save(&p, o(vec![("overwrite", Value::Bool(true))]), BinaryCtrl::default()).map_err(|e| e.msg)?;
            eq(std::fs::read(&path).unwrap(), file(&u), "replaced")?;
            eq(listing(&dir).iter().filter(|f| f.ends_with(".part")).count(), 0, "partials")
        }));

        let sl = s.clone();
        add("save() never writes through a link", Box::new(move |net| {
            let dir = tmpdir();
            let aim = dir.join("aim.txt");
            std::fs::write(&aim, "kept").unwrap();
            let link = dir.join("link.bin");
            #[cfg(unix)]
            {
                std::os::unix::fs::symlink(&aim, &link).unwrap();
            }
            #[cfg(not(unix))]
            {
                return Ok(());
            }
            let h = handle(&client(net, Value::Noval, Value::Noval), &sl);
            eq(code(h.save(&link.to_string_lossy(), o(vec![("overwrite", Value::Bool(true))]), BinaryCtrl::default())),
                "binary_path_refused".into(), "refused")?;
            eq(std::fs::read_to_string(&aim).unwrap(), "kept".to_string(), "target")?;
            eq(net.arrivals().len(), 0, "a link is refused before any request")
        }));

        let sl = s.clone();
        add("a failed save leaves no partial file", Box::new(move |net| {
            let dir = tmpdir();
            let h = handle(&short_client(net), &sl);
            eq(code(h.save(&dir.join("x.bin").to_string_lossy(), Value::Noval, BinaryCtrl::default())), "binary_truncated".into(), "refused")?;
            eq(listing(&dir), Vec::<String>::new(), "listing")
        }));

        let sl = s.clone();
        add("an undeclared length past size.max fails, and leaves no partial file", Box::new(move |net| {
            net.fault("chunked", None);
            let dir = tmpdir();
            let h = handle(&client(net, o(vec![("size", o(vec![("max", n(100))]))]), Value::Noval), &sl);
            eq(code(h.save(&dir.join("x.bin").to_string_lossy(), Value::Noval, BinaryCtrl::default())), "binary_too_large".into(), "refused")?;
            eq(listing(&dir), Vec::<String>::new(), "listing")
        }));

        let sl = s.clone();
        add("a progress callback that panics is dropped, and the save completes", Box::new(move |net| {
            let dir = tmpdir();
            let ctrl = BinaryCtrl {
                progress: Some(Rc::new(|_p: &Progress| panic!("the progress callback broke"))),
                ..Default::default()
            };
            let h = handle(&client(net, Value::Noval, Value::Noval), &sl);
            let target = dir.join("x.bin").to_string_lossy().to_string();
            let unwound = catch_unwind(AssertUnwindSafe(|| h.save(&target, Value::Noval, ctrl)));
            check(matches!(unwound, Ok(Ok(true))), "the panic reached the caller")?;
            eq(listing(&dir), vec!["x.bin".to_string()], "listing")
        }));

        let sl = s.clone();
        add("a cancelled save leaves no partial file", Box::new(move |net| {
            net.fault("stall", None);
            let dir = tmpdir();
            let flag = Arc::new(AtomicBool::new(false));
            let hit = flag.clone();
            let ctrl = BinaryCtrl {
                cancel: Some(flag.clone()),
                progress: Some(Rc::new(move |_p: &Progress| hit.store(true, Ordering::SeqCst))),
                ..Default::default()
            };
            let h = handle(&client(net, Value::Noval, Value::Noval), &sl);
            eq(code(h.save(&dir.join("x.bin").to_string_lossy(), Value::Noval, ctrl)), "request_aborted".into(), "refused")?;
            eq(listing(&dir), Vec::<String>::new(), "listing")
        }));

        for (given, expected) in [
            ("../../etc/passwd", Some("passwd")), ("/abs/x.wav", Some("x.wav")), ("C:\\dir\\y.wav", Some("y.wav")),
            ("CON.wav", Some("_CON.wav")), ("a\u{1}b\r\n.wav", Some("ab.wav")), ("..", None),
        ] {
            let (sl, u) = (s.clone(), url.clone());
            add(&format!("saveInto() makes the name {:?} safe", given), Box::new(move |net| {
                net.fault("", Some(given));
                let dir = tmpdir();
                let d = dir.to_string_lossy().to_string();
                let h = handle(&client(net, Value::Noval, Value::Noval), &sl);
                match expected {
                    None => {
                        eq(code(h.save_into(&d, Value::Noval, BinaryCtrl::default())), "binary_path_refused".into(), "refused")?;
                        h.save_into(&d, o(vec![("name", Value::str("mine.bin"))]), BinaryCtrl::default()).map_err(|e| e.msg)?;
                        eq(listing(&dir), vec!["mine.bin".to_string()], "listing")
                    }
                    Some(name) => {
                        h.save_into(&d, Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
                        eq(listing(&dir), vec![name.to_string()], "listing")?;
                        eq(std::fs::read(dir.join(name)).unwrap(), file(&u), "content")
                    }
                }
            }));
        }
    } else {
        let sl = s.clone();
        add("save() and saveInto() name the fs plugin", Box::new(move |net| {
            let h = handle(&client(net, Value::Noval, Value::Noval), &sl);
            for e in [h.save("x", Value::Noval, BinaryCtrl::default()).err(), h.save_into(".", Value::Noval, BinaryCtrl::default()).err()] {
                let e = e.ok_or("not refused")?;
                eq(e.code.as_str(), "binary_feature_inactive", "code")?;
                check(e.msg.contains("fs plugin"), &e.msg)?;
            }
            Ok(())
        }));
    }
    out
}

fn write_cases(s: &Slot) -> Vec<Case> {
    let lab = label(s);
    let mut content = b"RIFF\x00\xff".to_vec();
    content.extend_from_slice(lab.as_bytes());
    content.extend_from_slice(b"\r\n--");
    let mut out: Vec<Case> = Vec::new();
    let mut add = |name: &str, run: Box<dyn Fn(&Net) -> R>| out.push((format!("{}: {}", lab, name), run));

    let (sl, c) = (s.clone(), content.clone());
    add("put() sends bytes and resolves to the entity", Box::new(move |net| {
        let cl = client(net, Value::Noval, Value::Noval);
        let h = handle(&cl, &sl);
        check(h.put(cl.binary().bytes(c.clone(), None, None), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?, "resolves to the entity")?;
        eq(net.arrivals()[0].body.clone(), c.clone(), "body")?;
        eq(h.info().and_then(|i| i.etag), Some("\"v2\"".to_string()), "etag")
    }));

    let sl = s.clone();
    add("a string is content, never a path", Box::new(move |net| {
        let cl = client(net, Value::Noval, Value::Noval);
        let h = handle(&cl, &sl);
        h.put(cl.binary().bytes("/etc/passwd", None, None), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
        eq(net.arrivals()[0].body.clone(), b"/etc/passwd".to_vec(), "body")
    }));

    let (sl, c) = (s.clone(), content.clone());
    add("put() is conditional", Box::new(move |net| {
        let cl = client(net, Value::Noval, Value::Noval);
        let h = handle(&cl, &sl);
        let src = || cl.binary().bytes(c.clone(), None, None);
        let first = h.put(src(), o(vec![("ifMatch", Value::str("\"other\""))]), BinaryCtrl::default()).err().ok_or("not refused")?;
        eq(first.status, 412, "status")?;
        h.put(src(), o(vec![("ifMatch", Value::str(ETAG))]), BinaryCtrl::default()).map_err(|e| e.msg)?;
        eq(net.arrivals()[1].header("if-match").as_deref(), Some(ETAG), "if-match")?;
        let last = h.put(src(), o(vec![("ifNoneMatch", Value::str("*"))]), BinaryCtrl::default()).err().ok_or("not refused")?;
        eq(last.status, 412, "status")
    }));

    let (sl, c) = (s.clone(), content.clone());
    add("write: false refuses before any request, by handle and by operation", Box::new(move |net| {
        let cl = client(net, o(vec![("write", Value::Bool(false))]), Value::Noval);
        let h = handle(&cl, &sl);
        eq(code(h.put(cl.binary().bytes(c.clone(), None, None), Value::Noval, BinaryCtrl::default())), "binary_denied".into(), "handle")?;
        let e = ent(&cl, &sl);
        let args = params(&sl.point);
        if !sl.slot.is_empty() {
            setp(&args, "$action", Value::str(sl.slot.clone()));
        }
        let with = OpWith::sources(vec![("$body".to_string(), cl.binary().bytes(c.clone(), None, None))]);
        eq(code((e.op)(&sl.op, args, Value::Noval, with)), "binary_denied".into(), "operation")?;
        eq(net.arrivals().len(), 0, "arrivals")
    }));

    if has("digest") {
        let (sl, c) = (s.clone(), content.clone());
        add("put() sends a digest of the content", Box::new(move |net| {
            let cl = client(net, Value::Noval, Value::Noval);
            let h = handle(&cl, &sl);
            h.put(cl.binary().bytes(c.clone(), None, None), o(vec![("digest", Value::str("sha-256"))]), BinaryCtrl::default()).map_err(|e| e.msg)?;
            eq(net.arrivals()[0].header("repr-digest"), Some(sha("sha-256", &c)), "repr-digest")
        }));
    }

    if has("fs") {
        let (sl, c) = (s.clone(), content.clone());
        add("put() streams a file named in code", Box::new(move |net| {
            let dir = tmpdir();
            let path = dir.join("up.bin");
            std::fs::write(&path, &c).unwrap();
            let cl = client(net, Value::Noval, Value::Noval);
            let h = handle(&cl, &sl);
            let seen = Rc::new(RefCell::new(Vec::new()));
            let src = cl.binary().path(&path.to_string_lossy(), None, None).map_err(|e| e.msg)?;
            h.put(src, Value::Noval, ctrl_progress(seen.clone())).map_err(|e| e.msg)?;
            eq(net.arrivals()[0].body.clone(), c.clone(), "body")?;
            eq(net.arrivals()[0].header("content-length"), Some(c.len().to_string()), "content-length")?;
            let last = seen.borrow().last().map(|p| p.count);
            eq(last, Some(c.len() as u64), "progress")
        }));

        let (sl, c) = (s.clone(), content.clone());
        add("a file upload is marked a transfer, with a reopen for another attempt", Box::new(move |net| {
            let path = tmpdir().join("again.bin");
            std::fs::write(&path, &c).unwrap();
            let (fetch, defs) = recording();
            let cl = client(net, Value::Noval, jo(vec![("system", jo(vec![("fetch", fetch)]))]));
            let h = handle(&cl, &sl);
            let src = cl.binary().path(&path.to_string_lossy(), None, None).map_err(|e| e.msg)?;
            h.put(src, Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
            let def = defs.borrow().first().cloned().ok_or("no request")?;
            eq(get_str(&getp(&def, "transfer"), "direction").as_deref(), Some("write"), "direction")?;
            check(!getp(&def, "reopen").is_noval(), "no reopen")?;
            eq(RUSTCRATE::utility::media::body_bytes(&getp(&def, "reopened")), Some(c.clone()), "reopen()")
        }));

        let sl = s.clone();
        add("a file that holds no bytes arrives with a length of zero", Box::new(move |net| {
            let path = tmpdir().join("empty.bin");
            std::fs::write(&path, b"").unwrap();
            let cl = client(net, Value::Noval, Value::Noval);
            let src = cl.binary().path(&path.to_string_lossy(), None, None).map_err(|e| e.msg)?;
            handle(&cl, &sl).put(src, Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
            let sent = &net.arrivals()[0];
            eq((sent.body.len(), sent.header("content-length")), (0, Some("0".to_string())), "the request")
        }));

        let (sl, c, lb) = (s.clone(), content.clone(), lab.clone());
        add("a failed upload of a file carries neither its bytes nor its path", Box::new(move |net| {
            let dir = tmpdir();
            let path = dir.join("secret-name.bin");
            std::fs::write(&path, &c).unwrap();
            let cl = client(net, Value::Noval, Value::Noval);
            let h = handle(&cl, &sl);
            let src = cl.binary().path(&path.to_string_lossy(), None, None).map_err(|e| e.msg)?;
            let e = h.put(src, o(vec![("ifMatch", Value::str("\"other\""))]), BinaryCtrl::default()).err().ok_or("not refused")?;
            let text = format!("{}{:?}{}", e.to_json(), e, e.msg);
            check(!text.contains(&lb), &text)?;
            check(!text.contains("secret-name"), &text)
        }));
    } else {
        add("binary.path() names the fs plugin", Box::new(move |net| {
            let e = client(net, Value::Noval, Value::Noval).binary().path("x", None, None).err().ok_or("not refused")?;
            eq(e.code.as_str(), "binary_feature_inactive", "code")?;
            check(e.msg.contains("fs plugin"), &e.msg)
        }));
    }

    if has("stream") {
        let (sl, c) = (s.clone(), content.clone());
        add("put() streams a source once, and refuses it spent", Box::new(move |net| {
            let cl = client(net, Value::Noval, Value::Noval);
            let h = handle(&cl, &sl);
            let src = cl.binary().stream(std::io::Cursor::new(c.clone()), None, None, None).map_err(|e| e.msg)?;
            h.put(src.clone(), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
            eq(net.arrivals()[0].body.clone(), c.clone(), "body")?;
            eq(code(h.put(src, Value::Noval, BinaryCtrl::default())), "binary_source_spent".into(), "spent")?;
            eq(net.arrivals().len(), 1, "a spent source is refused before any request")
        }));

        let (sl, c) = (s.clone(), content.clone());
        add("a streamed upload is marked a transfer, with no reopen", Box::new(move |net| {
            let (fetch, defs) = recording();
            let cl = client(net, Value::Noval, jo(vec![("system", jo(vec![("fetch", fetch)]))]));
            let h = handle(&cl, &sl);
            let src = cl.binary().stream(std::io::Cursor::new(c.clone()), None, None, None).map_err(|e| e.msg)?;
            h.put(src, Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
            let def = defs.borrow().first().cloned().ok_or("no request")?;
            eq(get_str(&getp(&def, "transfer"), "direction").as_deref(), Some("write"), "direction")?;
            eq(get_str(&getp(&def, "transfer"), "slot").as_deref(), Some(sl.slot.as_str()), "slot")?;
            check(getp(&def, "reopen").is_noval(), "a stream has no reopen")
        }));

        let sl = s.clone();
        add("a stream source past limit.buffer still moves, unbuffered", Box::new(move |net| {
            let cl = client(net, Value::Noval, o(vec![("limit", o(vec![("buffer", n(1024))]))]));
            let h = handle(&cl, &sl);
            let body: Vec<u8> = (0..64u8).flat_map(|i| vec![i; 512]).collect();
            let src = cl.binary().stream(std::io::Cursor::new(body), None, None, None).map_err(|e| e.msg)?;
            h.put(src, Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
            let got = net.arrivals()[0].body.clone();
            eq((got.len(), got.last().copied()), (64 * 512, Some(63)), "arrived")
        }));

        let sl = s.clone();
        add("a stream that holds no bytes arrives with a length of zero", Box::new(move |net| {
            let cl = client(net, Value::Noval, Value::Noval);
            let src = cl.binary().stream(std::io::empty(), Some(0), None, None).map_err(|e| e.msg)?;
            handle(&cl, &sl).put(src, Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
            let sent = &net.arrivals()[0];
            eq((sent.body.len(), sent.header("content-length")), (0, Some("0".to_string())), "the request")
        }));

        let sl = s.clone();
        add("a source that fails mid-send under its transfer limits is refused, its error not repeated", Box::new(move |net| {
            struct Broken(usize);
            impl Read for Broken {
                fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
                    if 65536 <= self.0 {
                        return Err(std::io::Error::other("the source broke mid-send"));
                    }
                    let n = buf.len().min(65536 - self.0);
                    buf[..n].fill(7);
                    self.0 += n;
                    Ok(n)
                }
            }
            let cl = client(net, o(vec![("idle", n(5000)), ("connect", n(5000))]), Value::Noval);
            let h = handle(&cl, &sl);
            let src = cl.binary().stream(Broken(0), None, None, None).map_err(|e| e.msg)?;
            let err = h.put(src, Value::Noval, BinaryCtrl::default()).err().ok_or("not refused")?;
            eq(err.code.as_str(), "binary_source_refused", "code")?;
            check(!format!("{}{}", err.msg, err.to_json()).contains("the source broke mid-send"), &err.msg)
        }));
    } else {
        add("binary.stream() names the stream plugin", Box::new(move |net| {
            let e = client(net, Value::Noval, Value::Noval).binary().stream(std::io::empty(), None, None, None).err().ok_or("not refused")?;
            eq(e.code.as_str(), "binary_feature_inactive", "code")?;
            check(e.msg.contains("stream plugin"), &e.msg)
        }));
    }
    out
}

fn multipart_cases(s: &Slot) -> Vec<Case> {
    let lab = label(s);
    let field = strs(&getp(&getp(&s.point, "body"), "fields"))
        .into_iter()
        .find(|f| getp(f, "binary") == Value::Bool(true))
        .and_then(|f| get_str(&f, "name"))
        .unwrap_or_default();
    let mut content = b"part\x00\xff".to_vec();
    content.extend_from_slice(lab.as_bytes());
    let sl = s.clone();
    vec![(format!("{}: a multipart body carries its file part", lab), Box::new(move |net: &Net| {
        let cl = client(net, Value::Noval, Value::Noval);
        let src = if has("fs") {
            let path = tmpdir().join("part.bin");
            std::fs::write(&path, &content).unwrap();
            cl.binary().path(&path.to_string_lossy(), None, Some("application/octet-stream")).map_err(|e| e.msg)?
        } else if has("stream") {
            cl.binary().stream(std::io::Cursor::new(content.clone()), None, Some("part.bin"), None).map_err(|e| e.msg)?
        } else {
            cl.binary().bytes(content.clone(), Some("part.bin"), None)
        };
        let e = entity(&cl, &sl.entity).ok_or("no entity")?;
        let args = params(&sl.point);
        if !sl.slot.is_empty() {
            setp(&args, "$action", Value::str(sl.slot.clone()));
        }
        (e.op)(&sl.op, args, Value::Noval, OpWith::sources(vec![(field.clone(), src)])).map_err(|e| e.msg)?;
        let body = net.arrivals()[0].body.clone();
        let find = |needle: &[u8]| body.windows(needle.len()).any(|w| w == needle);
        check(find(b"filename=\"part.bin\""), "no file name")?;
        check(find(&content), "no content")
    }) as Box<dyn Fn(&Net) -> R>)]
}

// An SDK that declares no binary slot and no upload session has nothing to
// drive: libtest has no runtime skip, so every test returns early and one
// line says why, with each block's counted line at zero.
fn nothing(found: &Found) -> bool {
    static SAID: std::sync::Once = std::sync::Once::new();
    let none = found.read.is_empty() && found.write.is_empty() && found.multipart.is_empty()
        && sessions().is_empty();
    if none {
        SAID.call_once(|| {
            println!("binary: skipped, this SDK declares no binary slot");
            for block in ["", "store ", "arguments ", "resume ", "session ", "hardening ", "transport "] {
                println!("binary: {}ran 0 case(s), 0 failed", block);
            }
        });
    }
    none
}

// A block that needs what this SDK lacks is left out, and says so, with its
// counted line at zero.
fn lacking(block: &str, why: Option<&str>) -> bool {
    let Some(why) = why else { return false };
    let at = if block.is_empty() { "binary: ".to_string() } else { format!("binary: {} ", block) };
    println!("{}skipped, {}", at, why);
    println!("{}ran 0 case(s), 0 failed", at);
    true
}

fn no_read(found: &Found) -> Option<&'static str> {
    if found.read.is_empty() { Some("this SDK declares no binary slot to read") } else { None }
}

fn only_sessions(found: &Found) -> Option<&'static str> {
    if found.read.is_empty() && found.write.is_empty() && found.multipart.is_empty() {
        Some("this SDK declares no binary slot, only upload sessions")
    } else {
        None
    }
}

#[test]
fn binary_slots_move_through_the_feature() {
    let _cleanup = Cleanup;
    let found = slots();
    if nothing(&found) || lacking("", only_sessions(&found)) {
        return;
    }
    let mut cases: Vec<Case> = Vec::new();
    for s in &found.read {
        cases.extend(read_cases(s));
    }
    for s in &found.write {
        cases.extend(write_cases(s));
    }
    for s in &found.multipart {
        cases.extend(multipart_cases(s));
    }
    assert!(!cases.is_empty(), "no binary slot was found");

    let media: Vec<(String, String)> = found
        .read
        .iter()
        .map(|s| (url_of(&s.point), get_str(&getp(&s.point, "response"), "media").unwrap_or_default()))
        .collect();
    let net = listen(media);
    let mut ran = 0;
    let mut failed = 0;
    for (name, run) in &cases {
        ran += 1;
        {
            let mut st = net.state.lock().unwrap();
            st.arrivals.clear();
            st.fault.clear();
            st.name = "take.bin".to_string();
        }
        let outcome = catch_unwind(AssertUnwindSafe(|| run(&net)));
        match outcome {
            Ok(Ok(())) => println!("binary: ok {}", name),
            Ok(Err(why)) => {
                failed += 1;
                println!("binary: FAILED {}: {}", name, why);
            }
            Err(_) => {
                failed += 1;
                println!("binary: FAILED {}: panicked", name);
            }
        }
    }
    println!("binary: ran {} case(s), {} failed", ran, failed);
    assert_eq!(0, failed, "binary cases failed");
}

#[test]
fn a_server_file_name_and_a_digest_field() {
    use RUSTCRATE::feature::binary::{disposition_name, offered_digest, safe_name, Offered};
    assert_eq!(safe_name("../../etc/passwd").as_deref(), Some("passwd"));
    assert_eq!(safe_name("CON.wav").as_deref(), Some("_CON.wav"));
    assert_eq!(safe_name("com1").as_deref(), Some("_com1"));
    assert_eq!(safe_name("a. . "), Some("a".to_string()));
    assert_eq!(safe_name(".."), None);
    assert_eq!(disposition_name("attachment; filename=\"a\\\"b.wav\"").as_deref(), Some("ab.wav"));
    assert_eq!(disposition_name("attachment; filename=\"x.bin\"; filename*=UTF-8''caf%C3%A9.bin").as_deref(), Some("café.bin"));
    let offered = |alg: &str, value: &str, invalid: bool| Some(Offered { algorithm: alg.into(), value: value.into(), invalid });
    assert_eq!(offered_digest("md5=:AAA=:, sha-256=:BBB=:"), offered("sha-256", "BBB=", false));
    assert_eq!(offered_digest("sha-256=:AAAA:,sha-512=:BBBB:").map(|d| d.algorithm), Some("sha-512".to_string()));
    assert_eq!(offered_digest("md5=:AAA=:"), None);
    assert_eq!(offered_digest("sha-256=:not base64!:"), offered("sha-256", "", true));
    assert_eq!(offered_digest("sha-256=:AAAA:, sha-256=:BBBB:"), offered("sha-256", "BBBB", false));
}


#[test]
fn the_range_rules() {
    use RUSTCRATE::core::control::ByteRange;
    use RUSTCRATE::utility::transfer::{content_range, range_answered};
    for refused in ["bytes 5-2/*", "bytes 0-9/5", "bytes 0-9/9", "bytes +0-9/10", "bytes 0x0-9/10",
        "bytes 0-9/99999999999999999999", "bytes 0-9", "Bytes 0-9/10", "bytes  0-9/10", "bytes 0-0/0"] {
        assert_eq!(content_range(refused), None, "{}", refused);
    }
    assert_eq!(content_range("bytes 0-9/10"), Some((0, 9, Some(10))));
    assert_eq!(content_range("bytes 3-4/*"), Some((3, 4, None)));
    let span = |start, length| Some(ByteRange::Span { start, length });
    let last = |n| Some(ByteRange::Last(n));
    for (asked, header, want) in [
        (span(0, 10), "bytes 0-9/*", true), (span(5, 10), "bytes 5-7/8", true), (span(5, 10), "bytes 5-7/*", false),
        (last(4), "bytes 6-9/10", true), (last(10), "bytes 0-9/*", false), (last(3), "bytes 6-9/10", false),
        (last(100), "bytes 900-999/1000", true), (last(100), "bytes 998-999/1000", false), (last(100), "bytes 0-69/70", true),
        (None, "bytes 0-9/10", false),
    ] {
        assert_eq!(range_answered(&asked, content_range(header)), want, "{:?} {}", asked, header);
    }
}

// The same handle in test mode, against the test feature's byte store: no
// listener, every slot seeded or written through the feature itself.
const STORE: usize = 1000;

fn seeded(s: &Slot) -> Vec<u8> {
    (0..STORE).map(|i| ((i * 13 + s.slot.len()) & 255) as u8).collect()
}

fn offline(s: &Slot, digest: Option<&str>) -> codec_entities::Client {
    offline_seeded(s, digest, true)
}

fn offline_seeded(s: &Slot, digest: Option<&str>, typed: bool) -> codec_entities::Client {
    let media = get_str(&getp(&s.point, "response"), "media")
        .or_else(|| get_str(&getp(&s.point, "body"), "media"))
        .unwrap_or_else(|| "application/octet-stream".to_string());
    let data = Value::list(seeded(s).into_iter().map(|b| Value::Num(b as f64)).collect());
    let seed = if typed { jo(vec![("data", data), ("type", Value::str(media))]) } else { data };
    if let Some(d) = digest {
        setp(&seed, "digest", Value::str(d));
    }
    let key = if s.slot.is_empty() { "$body" } else { s.slot.as_str() };
    let testopts = jo(vec![
        ("entity", jo(vec![(s.entity.as_str(), jo(vec![("p1", params(&s.point))]))])),
        ("binary", jo(vec![(s.entity.as_str(), jo(vec![("p1", jo(vec![(key, seed)]))]))])),
    ]);
    RUSTCRATE::test_sdk(testopts, common::at_path(&jo(vec![("feature", jo(vec![("binary", jo(vec![("active", Value::Bool(true))]))]))])))
}

type StoreCase = (String, Box<dyn Fn() -> R>);

fn store_cases(found: &Found) -> Vec<StoreCase> {
    let mut out: Vec<StoreCase> = Vec::new();
    let mut add = |s: &Slot, name: &str, run: Box<dyn Fn() -> R>| {
        out.push((format!("{}:{}: {}", s.entity, if s.slot.is_empty() { "(unnamed)" } else { &s.slot }, name), run))
    };
    for s in &found.read {
        let sl = s.clone();
        add(s, "bytes() reads the seeded slot, verified where it can be", Box::new(move || {
            let h = handle(&offline(&sl, None), &sl);
            eq(h.bytes(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?, seeded(&sl), "bytes")?;
            let info = h.info().ok_or("no info")?;
            eq(info.size, Some(STORE as u64), "size")?;
            eq(info.etag.as_ref().map(|e| e.len()), Some(34), "etag")?;
            eq(info.digest.map(|d| d.verified), Some(has("digest")), "verified")
        }));
        let sl = s.clone();
        add(s, "a slot seeded with no type is answered as the point declares", Box::new(move || {
            let h = handle(&offline_seeded(&sl, None, false), &sl);
            eq(h.bytes(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?, seeded(&sl), "bytes")
        }));
        let sl = s.clone();
        add(s, "bytes() reads a range of each form", Box::new(move || {
            let h = handle(&offline(&sl, None), &sl);
            eq(h.bytes(span(10.0, 5.0), BinaryCtrl::default()).map_err(|e| e.msg)?, seeded(&sl)[10..15].to_vec(), "span")?;
            let r = h.info().and_then(|i| i.range).ok_or("no range")?;
            eq((r.start, r.end, r.total), (10, 14, Some(STORE as u64)), "info range")?;
            let last = h.bytes(o(vec![("range", o(vec![("last", n(4))]))]), BinaryCtrl::default()).map_err(|e| e.msg)?;
            eq(last, seeded(&sl)[STORE - 4..].to_vec(), "last")
        }));
        let sl = s.clone();
        add(s, "ifMatch reads the version named, and refuses another", Box::new(move || {
            let h = handle(&offline(&sl, None), &sl);
            h.bytes(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
            let etag = h.info().and_then(|i| i.etag).ok_or("no etag")?;
            eq(h.bytes(o(vec![("ifMatch", Value::str(etag))]), BinaryCtrl::default()).map_err(|e| e.msg)?, seeded(&sl), "named")?;
            let err = h.bytes(o(vec![("ifMatch", Value::str("\"other\""))]), BinaryCtrl::default()).err().ok_or("not refused")?;
            eq(err.status, 412, "status")
        }));
        let sl = s.clone();
        add(s, "a seeded digest that does not match fails closed", Box::new(move || {
            let wrong = sha("sha-256", b"not the content");
            let h = handle(&offline(&sl, Some(&wrong)), &sl);
            if has("digest") {
                eq(code(h.bytes(Value::Noval, BinaryCtrl::default())), "binary_digest_mismatch".into(), "refused")
            } else {
                h.bytes(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
                eq(h.info().and_then(|i| i.digest).map(|d| d.verified), Some(false), "verified")
            }
        }));
        if has("stream") {
            let sl = s.clone();
            add(s, "stream() and pipe() read the slot", Box::new(move || {
                let h = handle(&offline(&sl, None), &sl);
                let mut got = Vec::new();
                h.stream(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?
                    .read_to_end(&mut got).map_err(|e| e.to_string())?;
                eq(got, seeded(&sl), "stream")?;
                let mut piped: Vec<u8> = Vec::new();
                h.pipe(Sink::Writer(&mut piped), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
                eq(piped, seeded(&sl), "pipe")
            }));
        }
        if has("fs") {
            let sl = s.clone();
            add(s, "save() writes the slot to a file", Box::new(move || {
                let h = handle(&offline(&sl, None), &sl);
                let file = tmpdir().join("saved.bin");
                check(h.save(&file.to_string_lossy(), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?, "resolves to the entity")?;
                eq(std::fs::read(&file).unwrap(), seeded(&sl), "file")
            }));
        }
    }
    for s in &found.write {
        let read = match found.read.iter().find(|r| r.entity == s.entity && r.slot == s.slot) {
            Some(r) => r.clone(),
            None => continue,
        };
        let mut content = b"stored\x00\xff".to_vec();
        content.extend_from_slice(s.slot.as_bytes());
        let (sl, rd, c) = (s.clone(), read.clone(), content.clone());
        add(s, "put() stores what bytes() then reads, under its conditions", Box::new(move || {
            let cl = offline(&rd, None);
            let h = storing(&cl, &sl, &rd);
            h.bytes(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
            let before = h.info().and_then(|i| i.etag).ok_or("no etag")?;
            let src = || cl.binary().bytes(c.clone(), None, None);
            eq(h.put(src(), o(vec![("ifMatch", Value::str("\"other\""))]), BinaryCtrl::default()).err().map(|e| e.status), Some(412), "ifMatch")?;
            eq(h.put(src(), o(vec![("ifNoneMatch", Value::str("*"))]), BinaryCtrl::default()).err().map(|e| e.status), Some(412), "ifNoneMatch")?;
            h.put(src(), o(vec![("ifMatch", Value::str(before.clone()))]), BinaryCtrl::default()).map_err(|e| e.msg)?;
            check(h.info().and_then(|i| i.etag) != Some(before), "the stored version did not change")?;
            eq(h.bytes(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?, c.clone(), "read back")
        }));
        if has("digest") {
            let (sl, rd, c) = (s.clone(), read.clone(), content.clone());
            add(s, "put() with a digest is checked by the store", Box::new(move || {
                let cl = offline(&rd, None);
                let h = storing(&cl, &sl, &rd);
                h.put(cl.binary().bytes(c.clone(), None, None), o(vec![("digest", Value::str("sha-256"))]), BinaryCtrl::default()).map_err(|e| e.msg)?;
                eq(h.bytes(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?, c.clone(), "read back")
            }));
        }
        if has("stream") {
            let (sl, rd, c) = (s.clone(), read.clone(), content.clone());
            add(s, "put() of a stream source stores it whole", Box::new(move || {
                let cl = offline(&rd, None);
                let h = storing(&cl, &sl, &rd);
                let (a, b) = c.split_at(3);
                let src = cl.binary().stream(std::io::Cursor::new(a.to_vec()).chain(std::io::Cursor::new(b.to_vec())), None, None, None).map_err(|e| e.msg)?;
                h.put(src, Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
                eq(h.bytes(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?, c.clone(), "read back")
            }));
        }
    }
    out
}

#[test]
fn binary_slots_move_through_the_store() {
    let _cleanup = Cleanup;
    let found = slots();
    if nothing(&found) || lacking("store", no_read(&found)) {
        return;
    }
    let cases = store_cases(&found);
    let mut failed = 0;
    for (name, run) in &cases {
        match catch_unwind(AssertUnwindSafe(|| run())) {
            Ok(Ok(())) => println!("binary: ok {}", name),
            Ok(Err(why)) => {
                failed += 1;
                println!("binary: FAILED {}: {}", name, why);
            }
            Err(_) => {
                failed += 1;
                println!("binary: FAILED {}: panicked", name);
            }
        }
    }
    println!("binary: store ran {} case(s), {} failed", cases.len(), failed);
    assert_eq!(0, failed, "store cases failed");
}

// Each call through a slot's handle takes the query, header and cookie
// arguments of its endpoint from the entity's match. The transport is
// scripted: it keeps what each request carried of them.
const KINDS: [&str; 3] = ["query", "header", "cookie"];

// Headers that state a transfer's length, range or condition.
fn is_transfer(header: &str) -> bool {
    ["accept-encoding", "content-length", "if-match", "if-none-match", "if-range", "range"]
        .contains(&header.to_lowercase().as_str())
}

// Others that a transfer, or a feature that is on, sends by itself.
const SENT_HEADERS: [&str; 12] = [
    "accept", "content-digest", "content-type", "cookie", "idempotency-key", "repr-digest",
    "traceparent", "user-agent", "x-client-id", "x-request-id", "x-span-id", "x-trace-id",
];

// Those, and the ones that the client sends with every request.
fn is_set(header: &str) -> bool {
    let name = header.to_lowercase();
    is_transfer(header) || SENT_HEADERS.contains(&name.as_str())
        || keys(&getp(&getp(&make_config(), "options"), "headers")).iter().any(|one| name == one.to_lowercase())
}

#[derive(Clone, Debug)]
struct SlotArg {
    kind: &'static str,
    name: String,
    wire: String,
    value: Value,
    needed: bool,
}

impl SlotArg {
    fn same(&self, other: &SlotArg) -> bool {
        self.kind == other.kind && self.name == other.name && self.wire == other.wire
    }
}

fn declared(point: &Value, kind: &str) -> Vec<Value> {
    strs(&getp(&getp(point, "args"), kind))
}

fn exist(point: &Value) -> Vec<String> {
    strs(&getp(&getp(point, "select"), "exist")).iter().filter_map(|n| n.as_str().map(String::from)).collect()
}

fn points_of(ename: &str, opname: &str) -> Vec<Value> {
    strs(&getp(&getp(&getp(&getp(&getp(&make_config(), "entity"), ename), "op"), opname), "points"))
}

fn every_arg(point: &Value) -> Vec<Value> {
    ["params"].iter().chain(KINDS.iter()).flat_map(|kind| declared(point, kind)).collect()
}

fn name_of(arg: &Value) -> String {
    get_str(arg, "name").unwrap_or_default()
}

fn wire_of(arg: &Value) -> String {
    get_str(arg, "orig").filter(|wire| !wire.is_empty()).unwrap_or_else(|| name_of(arg))
}

fn without(map: &Value, names: &[String]) -> Value {
    let out = Value::empty_map();
    for name in keys(map).iter().filter(|name| !names.contains(name)) {
        setp(&out, name, getp(map, name));
    }
    out
}

// What a slot's entity holds: what the endpoint requires, less each transfer header, and
// less any other header sent by itself where the endpoint is its operation's only one.
fn held_by(s: &Slot) -> Value {
    let sent = if 1 == points_of(&s.entity, &s.op).len() { is_set } else { is_transfer };
    let set: Vec<String> =
        declared(&s.point, "header").iter().filter(|arg| sent(&wire_of(arg))).map(name_of).collect();
    without(&params(&s.point), &set)
}

// A value of its own for the nth argument, where its type is a plain one.
fn plain_value(arg: &Value, n: usize) -> Option<Value> {
    match get_str(arg, "type").unwrap_or_default().trim_matches(|c| '`' == c || '$' == c) {
        "STRING" | "ANY" => Some(Value::str(format!("a{}", n))),
        "INTEGER" | "NUMBER" => Some(Value::Num((10 + n) as f64)),
        "BOOLEAN" => Some(Value::Bool(true)),
        _ => None,
    }
}

// The arguments an endpoint takes outside its path that hold one plain value,
// each by a name no other one has.
fn slot_args(point: &Value) -> Vec<SlotArg> {
    let mut out: Vec<SlotArg> = Vec::new();
    let names: Vec<String> = every_arg(point).iter().map(name_of).collect();
    for kind in KINDS {
        for arg in declared(point, kind) {
            let (name, wire) = (name_of(&arg), wire_of(&arg));
            let alone = 1 == names.iter().filter(|one| **one == name).count();
            let fit = alone && !("header" == kind && is_set(&wire));
            if let (Some(value), true) = (plain_value(&arg, out.len()), fit) {
                let needed = exist(point).contains(&name);
                out.push(SlotArg { kind, name, wire, value, needed });
            }
        }
    }
    out
}

fn changed(args: &[SlotArg], kinds: &[&str]) -> Vec<SlotArg> {
    let mut out = args.to_vec();
    for arg in out.iter_mut().filter(|arg| kinds.contains(&arg.kind)) {
        arg.value = match &arg.value {
            Value::Num(n) => Value::Num(n + 100.0),
            Value::Str(s) => Value::str(format!("{}x", s)),
            other => other.clone(),
        };
    }
    out
}

fn only(args: &[SlotArg], when: impl Fn(&SlotArg) -> bool) -> Vec<SlotArg> {
    args.iter().filter(|arg| when(arg)).cloned().collect()
}

// A map with each of these arguments under its name.
fn naming(out: Value, args: &[SlotArg]) -> Value {
    for arg in args {
        setp(&out, &arg.name, arg.value.clone());
    }
    out
}

fn cased(kind: &str, name: &str) -> String {
    if "header" == kind { name.to_lowercase() } else { name.to_string() }
}

fn text_of(val: &Value) -> String {
    match val {
        Value::Num(n) => n.to_string(),
        Value::Bool(b) => b.to_string(),
        other => other.as_str().unwrap_or_default().to_string(),
    }
}

// What a request carries under any name of these arguments, and what it is to.
fn carried(url: &str, def: &Value, args: &[SlotArg]) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    let mut note = |kind: &str, name: &str, value: &str| {
        let name = cased(kind, name);
        if "header" == kind && is_set(&name) {
            return;
        }
        if args.iter().any(|arg| name == cased(kind, &arg.name) || name == cased(kind, &arg.wire)) {
            out.push(format!("{} {}={}", kind, name, value));
        }
    };
    let headers = getp(def, "headers");
    for name in keys(&headers) {
        note("header", &name, &text_of(&getp(&headers, &name)));
    }
    let query = url.split_once('?').map(|(_, query)| query.to_string()).unwrap_or_default();
    for (kind, pairs, sep) in [("query", query, '&'), ("cookie", header_of(&headers, "cookie"), ';')] {
        for (name, value) in pairs.split(sep).filter_map(|pair| pair.trim().split_once('=')) {
            note(kind, &percent_decode(name), &percent_decode(value));
        }
    }
    out.sort();
    out
}

fn expected(args: &[SlotArg]) -> Vec<String> {
    let mut out: Vec<String> =
        args.iter().map(|arg| format!("{} {}={}", arg.kind, cased(arg.kind, &arg.wire), text_of(&arg.value))).collect();
    out.sort();
    out
}

fn args_file() -> Vec<u8> {
    [b"FILE-".to_vec(), vec![b'z'; 995]].concat()
}

// The part of the file a read asks for, `cut` short.
fn part_of(s: &Slot, def: &Value, cut: Option<usize>) -> Value {
    let file = args_file();
    let range = header_of(&getp(def, "headers"), "range");
    let span: Option<(usize, usize)> = range
        .strip_prefix("bytes=")
        .and_then(|r| r.split_once('-'))
        .and_then(|(a, b)| Some((a.parse().ok()?, b.parse().ok()?)));
    let (start, end) = span.unwrap_or((0, file.len() - 1));
    let part = &file[start..=end];
    let media = get_str(&getp(&s.point, "response"), "media").unwrap_or("application/octet-stream".to_string());
    let (length, within) = (part.len().to_string(), format!("bytes {}-{}/{}", start, end, file.len()));
    let mut headers = vec![("content-type", media.as_str()), ("etag", ETAG), ("content-length", length.as_str())];
    if span.is_some() {
        headers.push(("content-range", within.as_str()));
    }
    answer(if span.is_some() { 206 } else { 200 }, &headers, Some(&part[..cut.unwrap_or(part.len())]))
}

struct ArgOptions {
    opts: Value,
    params: Value,
    feature: Value,
    cut: Option<usize>,
    record: bool,
}

fn plainly() -> ArgOptions {
    let none = Value::empty_map;
    ArgOptions { opts: none(), params: none(), feature: none(), cut: None, record: false }
}

// A slot's handle on an entity that holds a match alone, and the requests it
// sent. A read is cut short once at `cut`, or answered by a `record`.
struct ArgCall {
    a: Argued,
    ent: CodecEntity,
    h: Box<dyn Handle>,
    calls: Rc<RefCell<Vec<(String, Value)>>>,
}

impl ArgCall {
    fn send(&self, ctrl: BinaryCtrl) -> Result<(), ProjectNameError> {
        if self.a.reads() {
            return self.h.bytes(Value::Noval, ctrl).map(|_| ());
        }
        self.h.put(RUSTCRATE::BinarySource::bytes(args_file(), None, None), Value::Noval, ctrl).map(|_| ())
    }

    fn sent(&self) -> R {
        self.send(BinaryCtrl::default()).map_err(|e| e.msg)
    }

    fn carried(&self, want: Vec<Vec<String>>) -> R {
        let got: Vec<Vec<String>> =
            self.calls.borrow().iter().map(|(url, def)| carried(url, def, &self.a.args)).collect();
        eq(got, want, "what the requests carried")
    }

    fn saved(&self, file: &str, token: Option<&ResumeToken>) -> R {
        match token {
            Some(token) => self.h.save_resume(file, token, Value::Noval, BinaryCtrl::default()),
            None => self.h.save(file, Value::Noval, BinaryCtrl::default()),
        }
        .map_err(|e| e.msg)?;
        check(std::fs::read(file).unwrap_or_default() == args_file(), "the saved file")?;
        std::fs::remove_file(file).map_err(|e| e.to_string())
    }
}

#[derive(Clone)]
struct Argued {
    slot: Slot,
    args: Vec<SlotArg>,
}

impl Argued {
    fn reads(&self) -> bool {
        "load" == self.slot.op
    }

    fn needed(&self) -> Vec<SlotArg> {
        only(&self.args, |arg| arg.needed)
    }

    // The client's params are strings and numbers.
    fn query(&self) -> Vec<SlotArg> {
        only(&self.args, |arg| "query" == arg.kind && Value::Bool(true) != arg.value)
    }

    fn header(&self) -> Option<SlotArg> {
        self.args.iter().find(|arg| "header" == arg.kind).cloned()
    }

    fn renamed(&self) -> Vec<SlotArg> {
        let names: Vec<String> = every_arg(&self.slot.point).iter().map(name_of).collect();
        only(&self.args, |arg| !names.contains(&arg.wire))
    }

    // The entity's own load, and the arguments it shares with the slot.
    fn load(&self) -> Value {
        points_of(&self.slot.entity, "load").into_iter()
            .find(|p| getp(&getp(p, "select"), "$action").is_nullish()
                && getp(&getp(p, "response"), "binary") != Value::Bool(true))
            .unwrap_or(Value::Noval)
    }

    fn shared(&self) -> Vec<SlotArg> {
        let load = self.load();
        only(&self.args, |arg| !exist(&load).contains(&arg.name)
            && declared(&load, arg.kind).iter().any(|one| Some(&arg.name) == get_str(one, "name").as_ref()))
    }

    fn matching(&self, given: &[SlotArg]) -> Value {
        naming(held_by(&self.slot), given)
    }

    fn lacking(&self, args: &[SlotArg]) -> Value {
        without(&self.matching(&self.args), &args.iter().map(|arg| arg.name.clone()).collect::<Vec<String>>())
    }

    // What every call gives, each a value of its type where that is a plain one.
    fn given(&self) -> Option<Value> {
        let out = held_by(&self.slot);
        for arg in every_arg(&self.slot.point).iter().filter(|arg| !getp(&out, &name_of(arg)).is_noval()) {
            setp(&out, &name_of(arg), plain_value(arg, 0)?);
        }
        Some(out)
    }

    fn call(&self, mtch: Value, given: ArgOptions) -> ArgCall {
        let (slot, cut) = (self.slot.clone(), std::cell::Cell::new(given.cut));
        let record = given.record || !self.reads();
        let (fetch, calls) =
            scripted(move |_, def, _| if record { json_ok() } else { part_of(&slot, def, cut.take()) });
        let cl = client_at("http://api.test", given.opts, o(vec![
            ("params", given.params),
            ("feature", given.feature),
            ("system", o(vec![("fetch", fetch)])),
        ]));
        let ent = entity(&cl, &self.slot.entity).expect("the generated table names the entity");
        (ent.matchv)(Some(mtch));
        let h = (ent.handle.as_ref().expect("an entity with a binary slot"))(&self.slot.slot);
        ArgCall { a: self.clone(), ent, h, calls }
    }
}

fn argument_cases(found: &Found) -> Vec<(String, Box<dyn Fn() -> R>)> {
    let mut out: Vec<(String, Box<dyn Fn() -> R>)> = Vec::new();
    for slot in found.read.iter().chain(found.write.iter()) {
        let a = Argued { slot: slot.clone(), args: slot_args(&slot.point) };
        let points = points_of(&slot.entity, &slot.op);
        let named = |p: &Value| get_str(&getp(p, "select"), "$action").unwrap_or_default() == slot.slot;
        if a.args.is_empty() || 1 != points.iter().filter(|p| named(p)).count() {
            continue;
        }
        let lab = format!("{}.{}:{}", slot.entity, slot.op, if slot.slot.is_empty() { "(unnamed)" } else { &slot.slot });
        let mut add = |name: &str, when: bool, run: fn(&Argued) -> R| {
            let a = a.clone();
            if when {
                out.push((format!("{}: {}", lab, name), Box::new(move || run(&a))));
            }
        };

        add("each argument the match holds is sent once, by its own name", true, |a| {
            let call = a.call(a.matching(&a.args), plainly());
            let mut want = vec![expected(&a.args)];
            call.sent()?;
            if a.reads() {
                call.h.bytes(span(0.0, 5.0), BinaryCtrl::default()).map_err(|e| e.msg)?;
                want.push(expected(&a.args));
                if has("stream") {
                    let mut reader = call.h.stream(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
                    reader.read_to_end(&mut Vec::new()).map_err(|e| e.to_string())?;
                    want.push(expected(&a.args));
                }
            }
            call.carried(want)
        });

        add("an argument the match leaves out is not sent", true, |a| {
            let call = a.call(a.matching(&a.needed()), plainly());
            call.sent()?;
            call.carried(vec![expected(&a.needed())])
        });

        add("the match may hold an argument by the name it is sent under", !a.renamed().is_empty(), |a| {
            let mtch = a.lacking(&a.renamed());
            for arg in a.renamed() {
                setp(&mtch, &arg.wire, arg.value);
            }
            let call = a.call(mtch, plainly());
            call.sent()?;
            call.carried(vec![expected(&a.args)])
        });

        add("a call leaves the match as it was, and the next one sends what it then holds", true, |a| {
            let others = changed(&a.args, &KINDS);
            let call = a.call(a.matching(&a.args), plainly());
            call.sent()?;
            call.sent()?;
            eq((call.ent.matchv)(None), a.matching(&a.args), "the match after two calls")?;
            (call.ent.matchv)(Some(a.matching(&others)));
            call.sent()?;
            call.carried(vec![expected(&a.args), expected(&a.args), expected(&others)])
        });

        add("a header the call passes itself is sent instead", a.header().is_some(), |a| {
            let header = a.header().ok_or("no header argument")?;
            let call = a.call(a.matching(&a.args), plainly());
            let own = o(vec![(header.wire.as_str(), Value::str("own"))]);
            call.send(BinaryCtrl::from(o(vec![("headers", own)]))).map_err(|e| e.msg)?;
            let mut want = a.args.clone();
            for arg in want.iter_mut().filter(|arg| arg.same(&header)) {
                arg.value = Value::str("own");
            }
            call.carried(vec![expected(&want)])
        });

        add("the match comes before the client's params, which give what it lacks", !a.query().is_empty(), |a| {
            let params = naming(Value::empty_map(), &changed(&a.query(), &KINDS));
            let call = a.call(a.matching(&a.args), ArgOptions { params, ..plainly() });
            call.sent()?;
            (call.ent.matchv)(Some(a.lacking(&a.query())));
            call.sent()?;
            call.carried(vec![expected(&a.args), expected(&changed(&a.args, &["query"]))])
        });

        // An operation's only endpoint is taken whatever the match lacks.
        let refuses = !a.needed().is_empty() && !slot.slot.is_empty() && 1 < points.len();
        add("a required argument the match lacks stops the call before a request", refuses, |a| {
            let last = a.needed().pop().ok_or("no required argument")?;
            let call = a.call(a.lacking(&[last.clone()]), plainly());
            eq(code(call.send(BinaryCtrl::default())).as_str(), "point_no_match", &last.name)?;
            call.carried(vec![])
        });

        add("the entity's own load takes them from its call alone", !a.shared().is_empty(), |a| {
            let plain = Argued { slot: a.slot.clone(), args: a.shared() };
            let call = plain.call(a.matching(&a.args), ArgOptions { record: true, ..plainly() });
            for given in [vec![], a.shared()] {
                let reqmatch = naming(params(&a.load()), &given);
                (call.ent.op)("load", reqmatch, Value::Noval, OpWith::default()).map_err(|e| e.msg)?;
            }
            call.carried(vec![vec![], expected(&a.shared())])
        });

        let validates = !getp(&getp(&make_config(), "feature"), "validate").is_nullish() && a.given().is_some();
        add("validate passes what the match holds, strict or not", validates, |a| {
            for strict in [false, true] {
                let mtch = naming(a.given().ok_or("no plain value")?, &a.args);
                let on = o(vec![("active", Value::Bool(true)), ("strict", Value::Bool(strict))]);
                let call = a.call(mtch, ArgOptions { feature: o(vec![("validate", on)]), ..plainly() });
                call.sent()?;
                call.carried(vec![expected(&a.args)])?;
            }
            Ok(())
        });

        let resumes = a.reads() && has("fs") && has("resume");
        add("a save that is resumed sends them on each request, from a kept token too", resumes, |a| {
            let file = tmpdir().join("args.bin").to_string_lossy().to_string();
            let whole = a.call(a.matching(&a.args), ArgOptions { cut: Some(400), ..plainly() });
            whole.saved(&file, None)?;
            whole.carried(vec![expected(&a.args), expected(&a.args)])?;

            let once = o(vec![("attempts", n(1))]);
            let first = a.call(a.matching(&a.args), ArgOptions { opts: once, cut: Some(400), ..plainly() });
            let e = refused(first.h.save(&file, keep(), BinaryCtrl::default()))?;
            let token = e.resume.as_ref().ok_or(format!("no token on the error: {}", e.msg))?;
            let next = a.call(a.matching(&a.args), plainly());
            next.saved(&file, Some(token))?;
            next.carried(vec![expected(&a.args)])
        });
    }
    out
}

#[test]
fn binary_slots_take_their_arguments_from_the_match() {
    let _cleanup = Cleanup;
    let found = slots();
    if nothing(&found) {
        return;
    }
    let cases = argument_cases(&found);
    let why = "this SDK declares no binary slot that takes an argument outside its path";
    if !lacking("arguments", cases.is_empty().then_some(why)) {
        run_block("arguments", cases);
    }
}

#[test]
fn an_entity_keeps_its_own_transfer_info() {
    // What info() answers lives on the entity: a second instance of the same
    // record has none of the first's, and the first keeps its own however
    // many others come and go.
    let found = slots();
    let s = match found.read.first() {
        Some(s) => s.clone(),
        None => return,
    };
    let cl = offline(&s, None);
    let first = handle(&cl, &s);
    first.bytes(Value::Noval, BinaryCtrl::default()).expect("a read");
    for _ in 0..64 {
        let other = handle(&cl, &s);
        assert!(other.info().is_none(), "a new entity inherited another's info");
    }
    assert_eq!(first.info().and_then(|i| i.size), Some(STORE as u64));
}


// What the reviews found, a case per rule. Most cases answer from a script
// in place of the transport: a system.fetch of values, or, where the case
// needs a body that streams, the client's fetcher handing over a reader as
// the default transport does.
type Client = codec_entities::Client;

fn scripted(reply: impl Fn(&str, &Value, usize) -> Value + 'static) -> (Value, Rc<RefCell<Vec<(String, Value)>>>) {
    let calls: Rc<RefCell<Vec<(String, Value)>>> = Rc::new(RefCell::new(Vec::new()));
    let seen = calls.clone();
    let fetch = RUSTCRATE::core::helpers::vfn(move |args| {
        let url = RUSTCRATE::utility::voxgigstruct::get_elem(args, &Value::Num(0.0), Value::Noval);
        let def = RUSTCRATE::utility::voxgigstruct::get_elem(args, &Value::Num(1.0), Value::Noval);
        let url = url.as_str().unwrap_or_default().to_string();
        seen.borrow_mut().push((url.clone(), def.clone()));
        let n = seen.borrow().len();
        reply(&url, &def, n)
    });
    (fetch, calls)
}

fn answer(status: u16, headers: &[(&str, &str)], body: Option<&[u8]>) -> Value {
    let hs = Value::empty_map();
    for (k, v) in headers {
        setp(&hs, k, Value::str(*v));
    }
    let out = jo(vec![
        ("status", Value::Num(status as f64)),
        ("statusText", Value::str("x")),
        ("headers", hs),
    ]);
    if let Some(body) = body {
        let value = match std::str::from_utf8(body) {
            Ok(text) => Value::str(text),
            Err(_) => RUSTCRATE::utility::media::bytes_value(body),
        };
        setp(&out, "body", value);
    }
    out
}

fn json_ok() -> Value {
    let out = answer(200, &[("content-type", "application/json")], Some(b"{\"id\":\"p1\"}"));
    setp(&out, "json", RUSTCRATE::core::helpers::json_thunk(jo(vec![("id", Value::str("p1"))])));
    out
}

fn via(fetch: Value, opts: Value) -> Client {
    client_at("http://api.test", opts, jo(vec![("system", jo(vec![("fetch", fetch)]))]))
}

type Streamed = Box<dyn Read>;

// The transport replaced by a script whose answer may hand its body over as
// a reader. A transport and the hop loop are both out of it.
fn streamed_via(
    opts: Value,
    reply: impl Fn(&Rc<RUSTCRATE::core::context::Context>, &Value, usize) -> (Value, Option<Streamed>) + 'static,
) -> (Client, Rc<RefCell<Vec<Value>>>) {
    let cl = client_at("http://api.test", opts, Value::Noval);
    let calls: Rc<RefCell<Vec<Value>>> = Rc::new(RefCell::new(Vec::new()));
    let seen = calls.clone();
    let util = cl.get_root_ctx().util();
    *util.fetcher.borrow_mut() = Rc::new(move |ctx, _url, def| {
        seen.borrow_mut().push(def.clone());
        let n = seen.borrow().len();
        let (out, stream) = reply(ctx, def, n);
        if let Some(stream) = stream {
            *ctx.stream_in.borrow_mut() = Some(stream);
        }
        Ok(out)
    });
    (cl, calls)
}

// A body that counts what its reader pulled, and says when it is let go.
#[derive(Clone, Default)]
struct Tally {
    pulls: Rc<std::cell::Cell<usize>>,
    taken: Rc<std::cell::Cell<usize>>,
    dropped: Rc<std::cell::Cell<bool>>,
}

struct Counted {
    chunks: usize,
    size: usize,
    tally: Tally,
    fail_after: Option<String>,
}

impl Read for Counted {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        let n = self.tally.pulls.get() + 1;
        self.tally.pulls.set(n);
        if self.chunks < n {
            return match &self.fail_after {
                Some(why) => Err(std::io::Error::other(why.clone())),
                None => Ok(0),
            };
        }
        let take = buf.len().min(self.size);
        buf[..take].fill((n & 255) as u8);
        self.tally.taken.set(self.tally.taken.get() + take);
        Ok(take)
    }
}

impl Drop for Counted {
    fn drop(&mut self) {
        self.tally.dropped.set(true);
    }
}

fn counted(chunks: usize, size: usize) -> (Streamed, Tally) {
    let tally = Tally::default();
    (Box::new(Counted { chunks, size, tally: tally.clone(), fail_after: None }), tally)
}

fn refused<T>(res: Result<T, ProjectNameError>) -> Result<ProjectNameError, String> {
    res.err().ok_or_else(|| "expected a refusal".to_string())
}

// A FIFO this platform sees as one: a tool that only pretends leaves
// something else behind.
fn mkfifo(path: &std::path::Path) -> bool {
    let made = std::process::Command::new("mkfifo").arg(path).status().map_or(false, |s| s.success());
    if made && !is_fifo(path) {
        let _ = std::fs::remove_file(path);
        return false;
    }
    made
}

#[cfg(unix)]
fn is_fifo(path: &std::path::Path) -> bool {
    use std::os::unix::fs::FileTypeExt;
    std::fs::symlink_metadata(path).map_or(false, |m| m.file_type().is_fifo())
}

#[cfg(not(unix))]
fn is_fifo(_path: &std::path::Path) -> bool {
    false
}

fn hardening_cases(found: &Found, net: &Net) -> Vec<(String, Box<dyn Fn() -> R>)> {
    let mut out: Vec<(String, Box<dyn Fn() -> R>)> = Vec::new();
    let mut add = |name: &str, run: Box<dyn Fn() -> R>| out.push((name.to_string(), run));
    let file: Rc<Vec<u8>> = Rc::new([b"FILE-".to_vec(), vec![b'x'; 995]].concat());

    if let Some(read) = found.read.first().cloned() {
        let media = get_str(&getp(&read.point, "response"), "media").unwrap_or("application/octet-stream".into());
        let typed = {
            let media = media.clone();
            move |extra: &[(&str, &str)]| -> Vec<(String, String)> {
                let mut h = vec![("content-type".to_string(), media.clone())];
                h.extend(extra.iter().map(|(k, v)| (k.to_string(), v.to_string())));
                h
            }
        };
        let typed = Rc::new(typed);
        let ans = |status: u16, h: Vec<(String, String)>, body: Option<&[u8]>| {
            let refs: Vec<(&str, &str)> = h.iter().map(|(k, v)| (k.as_str(), v.as_str())).collect();
            answer(status, &refs, body)
        };

        let (rd, ty, f) = (read.clone(), typed.clone(), file.clone());
        add("H1: a 204, a 300 and a redirect past the hop limit are their status errors", Box::new(move || {
            for status in [204u16, 300] {
                let (ty, f) = (ty.clone(), f.clone());
                let (fetch, _) = scripted(move |_, _, _| ans(status, ty(&[]), if 204 == status { None } else { Some(&f[..]) }));
                let e = refused(handle(&via(fetch, Value::Noval), &rd).bytes(Value::Noval, BinaryCtrl::default()))?;
                eq((e.code.as_str(), e.status), ("request_status", status as i64), "status error")?;
            }
            let ty2 = ty.clone();
            let (fetch, calls) = scripted(move |url, _, _| ans(302, ty2(&[("location", url)]), Some(b"NOT-THE-FILE")));
            let e = refused(handle(&via(fetch, Value::Noval), &rd).bytes(Value::Noval, BinaryCtrl::default()))?;
            eq((e.code.as_str(), e.status), ("request_status", 302), "past the hop limit")?;
            let made = calls.borrow().len();
            eq(made, 6, "requests")
        }));

        let (rd, ty, f) = (read.clone(), typed.clone(), file.clone());
        add("H2: a Content-Range other than the range asked, or unparsable, is refused, and never panics", Box::new(move || {
            let last = |n: u64| o(vec![("range", o(vec![("last", Value::Num(n as f64))]))]);
            let table: Vec<(Value, &str)> = vec![
                (last(10), "bytes 0-9/*"),
                (span(0.0, 10.0), "bytes 0-9/5"),
                (span(5.0, 3.0), "bytes 7-5/*"),
                (span(0.0, 10.0), "bytes 0-9/99999999999999999999"),
                (span(0.0, 10.0), "bytes +0-9/10"),
                (span(0.0, 10.0), "bytes 0x0-9/10"),
                (last(4), "bytes 10-5/*"),
                (last(4), "bytes 0-18446744073709551615/5"),
                (span(0.0, 5.0), "bytes 0-18446744073709551615/18446744073709551615"),
                (last(4), "bytes 0-0/0"),
            ];
            for (range, header) in table {
                let (ty, f) = (ty.clone(), f.clone());
                let (fetch, _) = scripted(move |_, _, _| ans(206, ty(&[("content-range", header), ("content-length", "10")]), Some(&f[..10])));
                let got = catch_unwind(AssertUnwindSafe(|| code(handle(&via(fetch, Value::Noval), &rd).bytes(range.clone(), BinaryCtrl::default()))));
                eq(got.map_err(|_| "panicked".to_string()), Ok("binary_truncated".to_string()), header)?;
            }
            let (ty, f2) = (ty.clone(), f.clone());
            let (fetch, _) = scripted(move |_, _, _| ans(206, ty(&[("content-range", "bytes 0-9/1000"), ("content-length", "10")]), Some(&f2[..10])));
            eq(handle(&via(fetch, Value::Noval), &rd).bytes(span(0.0, 10.0), BinaryCtrl::default()).map_err(|e| e.msg)?, f[..10].to_vec(), "a range within the file")
        }));

        let (rd, ty, f) = (read.clone(), typed.clone(), file.clone());
        add("H3: a Content-Length not all digits is undeclared; one that does not fit is too large", Box::new(move || {
            let (t1, f1) = (ty.clone(), f.clone());
            let (fetch, _) = scripted(move |_, _, _| ans(200, t1(&[("content-length", "0x10")]), Some(&f1[..])));
            eq(handle(&via(fetch, Value::Noval), &rd).bytes(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?.len(), f.len(), "hex")?;
            let (t2, f2) = (ty.clone(), f.clone());
            let (fetch, _) = scripted(move |_, _, _| ans(200, t2(&[("content-length", "99999999999999999999")]), Some(&f2[..])));
            eq(code(handle(&via(fetch, Value::Noval), &rd).bytes(Value::Noval, BinaryCtrl::default())), "binary_too_large".into(), "too large")
        }));

        let (rd, ty) = (read.clone(), typed.clone());
        add("H4: a body that ends before its declared length is binary_truncated, its cause unseen", Box::new(move || {
            let ty = ty.clone();
            let (cl, _) = streamed_via(Value::Noval, move |_, _, _| {
                let tally = Tally::default();
                let body = Counted { chunks: 1, size: 5, tally, fail_after: Some("terminated at /local/x".into()) };
                (ans(200, ty(&[("content-length", "10")]), None), Some(Box::new(body) as Streamed))
            });
            let e = refused(handle(&cl, &rd).bytes(Value::Noval, BinaryCtrl::default()))?;
            eq(e.code.as_str(), "binary_truncated", "code")?;
            let text = format!("{}{}{:?}", e.msg, e.to_json(), e);
            check(!text.contains("/local/x"), &text)
        }));

        let (rd, ty, f) = (read.clone(), typed.clone(), file.clone());
        add("H5: a numeric option out of range takes its default; a range past 2^53 is invalid", Box::new(move || {
            // A NaN or an infinity cannot reach the options: validation refuses it.
            for bad in [-1.0, 1.5, 1e20] {
                let (t, f2) = (ty.clone(), f.clone());
                let (fetch, _) = scripted(move |_, _, _| ans(200, t(&[]), Some(&f2[..])));
                let opts = o(vec![("size", o(vec![("max", Value::Num(bad))])), ("idle", Value::Num(bad)), ("connect", Value::Num(bad))]);
                let h = handle(&via(fetch, opts), &rd);
                let got = if has("stream") {
                    let mut all = Vec::new();
                    h.stream(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?.read_to_end(&mut all).map_err(|e| e.to_string())?;
                    all
                } else {
                    h.bytes(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?
                };
                eq(got.len(), f.len(), &format!("size.max {}", bad))?;
                let (t, f3) = (ty.clone(), f.clone());
                let (fetch, _) = scripted(move |_, _, _| ans(200, t(&[]), Some(&f3[..])));
                let cl = client_at("http://api.test", Value::Noval,
                    jo(vec![("limit", jo(vec![("buffer", Value::Num(bad))])), ("system", jo(vec![("fetch", fetch)]))]));
                eq(handle(&cl, &rd).bytes(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?.len(), f.len(), &format!("limit.buffer {}", bad))?;
            }
            let (fetch, calls) = scripted(|_, _, _| Value::Noval);
            eq(code(handle(&via(fetch, Value::Noval), &rd).bytes(span(9007199254740991.0, 2.0), BinaryCtrl::default())),
                "binary_range_invalid".into(), "past 2^53")?;
            let made = calls.borrow().len();
            eq(made, 0, "requests")
        }));

        let (rd, ty, f) = (read.clone(), typed.clone(), file.clone());
        add("H6: a digest that does not parse fails closed; of two, the last counts", Box::new(move || {
            let (t, f1) = (ty.clone(), f.clone());
            let (fetch, _) = scripted(move |_, _, _| ans(200, t(&[("repr-digest", "sha-256=:not base64!:")]), Some(&f1[..])));
            eq(code(handle(&via(fetch, Value::Noval), &rd).bytes(Value::Noval, BinaryCtrl::default())), "binary_digest_mismatch".into(), "invalid")?;
            let twice = format!("{}, {}", sha("sha-256", b"x"), sha("sha-256", &f));
            let (t, f2) = (ty.clone(), f.clone());
            let (fetch, _) = scripted(move |_, _, _| ans(200, t(&[("repr-digest", &twice)]), Some(&f2[..])));
            let h = handle(&via(fetch, Value::Noval), &rd);
            eq(h.bytes(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?, f.to_vec(), "bytes")?;
            eq(h.info().and_then(|i| i.digest).map(|d| d.verified), Some(has("digest")), "verified")
        }));

        let rd = read.clone();
        add("H7: an error answer to a file point is read to 64 KiB, the rest let go", Box::new(move || {
            let tally = Rc::new(RefCell::new(Tally::default()));
            let seen = tally.clone();
            let (cl, _) = streamed_via(Value::Noval, move |_, _, _| {
                let (body, t) = counted(1024, 1024);
                *seen.borrow_mut() = t;
                (answer(500, &[("content-type", "application/json")], None), Some(body))
            });
            let e = refused(handle(&cl, &rd).bytes(Value::Noval, BinaryCtrl::default()))?;
            eq(e.status, 500, "status")?;
            let taken = tally.borrow().taken.get();
            check(taken <= 65536, &format!("took {} bytes of the error body", taken))?;
            let dropped = tally.borrow().dropped.get();
            check(dropped, "the rest of the body was kept")
        }));

        let rd = read.clone();
        add("H7: a JSON error answer is read past a byte-order mark", Box::new(move || {
            let (cl, _) = streamed_via(Value::Noval, |_, _, _| {
                let body: Streamed = Box::new("\u{FEFF}{\"id\":\"e1\"}".as_bytes());
                (answer(422, &[("content-type", "application/json")], None), Some(body))
            });
            let e = refused(handle(&cl, &rd).bytes(Value::Noval, BinaryCtrl::default()))?;
            eq(getp(&getp(&e.result, "body"), "id"), Value::str("e1"), "the record of the error")
        }));

        let (rd, ty) = (read.clone(), typed.clone());
        add("H13: the explain record never holds the transfer record", Box::new(move || {
            let canary = format!("H13-CANARY-{}", "z".repeat(40));
            let (t, c) = (ty.clone(), canary.clone());
            let (fetch, _) = scripted(move |_, _, _| ans(200, t(&[]), Some(c.as_bytes())));
            let explain = Value::empty_map();
            handle(&via(fetch, Value::Noval), &rd).bytes(Value::Noval, BinaryCtrl::from(jo(vec![("explain", explain.clone())]))).map_err(|e| e.msg)?;
            let fd = getp(&explain, "fetchdef");
            check(!fd.is_noval(), "no explain record")?;
            check(getp(&fd, "transfer").is_noval() && getp(&fd, "reopen").is_noval(), "the transfer is shown")?;
            let text = RUSTCRATE::utility::voxgigstruct::jsonify(&explain, None);
            check(!text.contains(&canary), "the content reached the record")
        }));

        let (rd, ty) = (read.clone(), typed.clone());
        add("H16: a refused or abandoned download lets its body go", Box::new(move || {
            let tally = Rc::new(RefCell::new(Tally::default()));
            let seen = tally.clone();
            let (cl, _) = streamed_via(Value::Noval, move |_, _, _| {
                let (body, t) = counted(10, 100);
                *seen.borrow_mut() = t;
                (answer(200, &[("content-type", "text/html")], None), Some(body))
            });
            eq(code(handle(&cl, &rd).bytes(Value::Noval, BinaryCtrl::default())), "binary_type_unexpected".into(), "refused")?;
            check(tally.borrow().dropped.get(), "the refused body was kept")?;
            if has("stream") {
                let seen = tally.clone();
                let t = ty.clone();
                let (cl, _) = streamed_via(Value::Noval, move |_, _, _| {
                    let (body, tl) = counted(10, 100);
                    *seen.borrow_mut() = tl;
                    (ans(200, t(&[]), None), Some(body))
                });
                let mut reader = handle(&cl, &rd).stream(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
                let mut one = [0u8; 100];
                reader.read(&mut one).map_err(|e| e.to_string())?;
                drop(reader);
                check(tally.borrow().dropped.get(), "an abandoned stream() kept its body")?;
            }
            Ok(())
        }));

        if has("stream") {
            let (rd, ty) = (read.clone(), typed.clone());
            add("H42: a stream() that was never read is let go by cancel()", Box::new(move || {
                for times in [1, 2] {
                    let tally = Rc::new(RefCell::new(Tally::default()));
                    let (seen, t) = (tally.clone(), ty.clone());
                    let (cl, _) = streamed_via(Value::Noval, move |_, _, _| {
                        let (body, tl) = counted(64, 1024);
                        *seen.borrow_mut() = tl;
                        (ans(200, t(&[]), None), Some(body))
                    });
                    let mut reader = handle(&cl, &rd).stream(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
                    for _ in 0..times {
                        reader.cancel();
                    }
                    check(tally.borrow().dropped.get(), &format!("{}: the response of an unread stream was kept", times))?;
                    check(0 == tally.borrow().pulls.get(), "read before it was asked")?;
                }
                Ok(())
            }));

            let (rd, ty) = (read.clone(), typed.clone());
            add("H19: a slow reader holds the download back", Box::new(move || {
                let tally = Rc::new(RefCell::new(Tally::default()));
                let (seen, t) = (tally.clone(), ty.clone());
                let (cl, _) = streamed_via(Value::Noval, move |_, _, _| {
                    let (body, tl) = counted(64, 1024);
                    *seen.borrow_mut() = tl;
                    (ans(200, t(&[]), None), Some(body))
                });
                let mut reader = handle(&cl, &rd).stream(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
                let mut chunk = [0u8; 1024];
                for _ in 0..3 {
                    reader.read(&mut chunk).map_err(|e| e.to_string())?;
                }
                let pulls = tally.borrow().pulls.get();
                check(pulls <= 3 + 3, &format!("pulled {} for 3 read", pulls))
            }));
        }

        let (rd, ty, f) = (read.clone(), typed.clone(), file.clone());
        add("H20: a supplied fetch is asked not to follow, and its own redirect is refused", Box::new(move || {
            let t = ty.clone();
            let (fetch, calls) = scripted(move |_, _, _| ans(302, t(&[("location", "http://elsewhere.test/f")]), Some(b"")));
            eq(code(handle(&via(fetch, Value::Noval), &rd).bytes(Value::Noval, BinaryCtrl::default())), "binary_redirect_refused".into(), "hop")?;
            eq(get_str(&calls.borrow()[0].1, "redirect"), Some("manual".to_string()), "redirect")?;
            let (t, f2) = (ty.clone(), f.clone());
            let (fetch, _) = scripted(move |_, _, _| {
                let out = ans(200, t(&[]), Some(&f2[..]));
                setp(&out, "redirected", Value::Bool(true));
                setp(&out, "url", Value::str("http://elsewhere.test/f"));
                out
            });
            eq(code(handle(&via(fetch, Value::Noval), &rd).bytes(Value::Noval, BinaryCtrl::default())), "binary_redirect_refused".into(), "followed")
        }));

        let (rd, ty, f) = (read.clone(), typed.clone(), file.clone());
        add("H22: a progress callback that panics never changes a read", Box::new(move || {
            let (t, f1) = (ty.clone(), f.clone());
            let (fetch, calls) = scripted(move |_, _, _| ans(200, t(&[]), Some(&f1[..])));
            let ctrl = BinaryCtrl { progress: Some(Rc::new(|_p: &Progress| panic!("CALLER-CALLBACK"))), ..Default::default() };
            eq(handle(&via(fetch, Value::Noval), &rd).bytes(Value::Noval, ctrl.clone()).map_err(|e| e.msg)?, f.to_vec(), "bytes")?;
            eq(calls.borrow().len(), 1, "requests")?;
            if has("stream") {
                let (t, f2) = (ty.clone(), f.clone());
                let (fetch, _) = scripted(move |_, _, _| ans(200, t(&[]), Some(&f2[..])));
                let mut got = Vec::new();
                handle(&via(fetch, Value::Noval), &rd).stream(Value::Noval, ctrl).map_err(|e| e.msg)?
                    .read_to_end(&mut got).map_err(|e| e.to_string())?;
                eq(got, f.to_vec(), "stream")?;
            }
            Ok(())
        }));

        let (rd, ty, f) = (read.clone(), typed.clone(), file.clone());
        add("H29: a coded answer is never digest-verified; identity listed twice is identity", Box::new(move || {
            let coded = {
                let mut enc = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::default());
                enc.write_all(&f).unwrap();
                enc.finish().unwrap()
            };
            let dg = sha("sha-256", &coded);
            for require in [false, true] {
                let (t, f1, d) = (ty.clone(), f.clone(), dg.clone());
                let (fetch, _) = scripted(move |_, _, _| ans(200, t(&[("content-encoding", "gzip"), ("content-digest", &d), ("repr-digest", &d)]), Some(&f1[..])));
                let h = handle(&via(fetch, o(vec![("identity", Value::Bool(false)), ("digest", o(vec![("required", Value::Bool(require))]))])), &rd);
                if require {
                    eq(code(h.bytes(Value::Noval, BinaryCtrl::default())), "binary_digest_required".into(), "required")?;
                } else {
                    eq(h.bytes(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?, f.to_vec(), "bytes")?;
                    let d = h.info().and_then(|i| i.digest).ok_or("no digest")?;
                    eq((d.algorithm.as_str(), d.verified, d.reason.as_deref()), ("sha-256", false, Some("coded")), "digest")?;
                }
            }
            for listed in ["identity, identity", " IDENTITY ,identity"] {
                let (t, f1) = (ty.clone(), f.clone());
                let whole = sha("sha-256", &f);
                let (fetch, _) = scripted(move |_, _, _| ans(200, t(&[("content-encoding", listed), ("repr-digest", &whole)]), Some(&f1[..])));
                let h = handle(&via(fetch, Value::Noval), &rd);
                eq(h.bytes(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?, f.to_vec(), listed)?;
                eq(h.info().and_then(|i| i.digest).map(|d| d.verified), Some(has("digest")), listed)?;
            }
            Ok(())
        }));

        let (rd, ty, f, all) = (read.clone(), typed.clone(), file.clone(), found.read.clone());
        add("A11: an unknown slot name is refused by info(); a digest name is never a key that counts", Box::new(move || {
            let whole = format!("__proto__=:AAAA:, constructor=x, {}", sha("sha-256", &f));
            let (t, f1) = (ty.clone(), f.clone());
            let (fetch, _) = scripted(move |_, _, _| ans(200, t(&[("repr-digest", &whole)]), Some(&f1[..])));
            let h = handle(&via(fetch, Value::Noval), &rd);
            h.bytes(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
            eq(h.info().and_then(|i| i.digest).map(|d| d.verified), Some(has("digest")), "verified")?;
            // Only an entity with named slots takes a slot name.
            if let Some(named) = all.iter().find(|r| !r.slot.is_empty()) {
                let cl = client_at("http://api.test", Value::Noval, Value::Noval);
                let e = ent(&cl, named);
                for name in ["toString", "__proto__", "nope"] {
                    let other = (e.handle.as_ref().ok_or("no handle")?)(name);
                    eq(other.info_checked().err().map(|e| e.code), Some("binary_slot_unknown".to_string()), name)?;
                }
            }
            Ok(())
        }));

        if has("stream") && has("digest") {
            let (rd, ty, f) = (read.clone(), typed.clone(), file.clone());
            add("A6: a stream() that fails while it is read is the SDK's error, with its prefix", Box::new(move || {
                let (t, f1) = (ty.clone(), f.clone());
                let (fetch, _) = scripted(move |_, _, _| ans(200, t(&[("repr-digest", &sha("sha-256", b"other"))]), Some(&f1[..])));
                let mut reader = handle(&via(fetch, Value::Noval), &rd).stream(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
                let mut got = Vec::new();
                let e = reader.read_to_end(&mut got).err().ok_or("no failure")?;
                let e = RUSTCRATE::utility::binary::sdk_error(&e).ok_or("not the SDK's error")?;
                eq(e.code.as_str(), "binary_digest_mismatch", "code")?;
                check(e.msg.contains("SDK: load: The file does not match") && 1 == e.msg.matches("SDK: ").count(), &e.msg)
            }));
        }

        if has("fs") {
            let (rd, ty) = (read.clone(), typed.clone());
            add("H1: a 304 to a conditional save leaves the file and creates nothing", Box::new(move || {
                let dir = tmpdir();
                let path = dir.join("keep.wav");
                std::fs::write(&path, "PRECIOUS-LOCAL-COPY").unwrap();
                let t = ty.clone();
                let (fetch, _) = scripted(move |_, _, _| ans(304, t(&[("etag", "\"v1\"")]), None));
                let e = refused(handle(&via(fetch, Value::Noval), &rd).save(&path.to_string_lossy(),
                    o(vec![("overwrite", Value::Bool(true)), ("ifNoneMatch", Value::str("\"v1\""))]), BinaryCtrl::default()))?;
                eq((e.code.as_str(), e.status), ("request_status", 304), "status")?;
                eq(std::fs::read_to_string(&path).unwrap(), "PRECIOUS-LOCAL-COPY".to_string(), "kept")?;
                eq(listing(&dir), vec!["keep.wav".to_string()], "listing")
            }));

            let (rd, ty, f) = (read.clone(), typed.clone(), file.clone());
            add("H8 H9: a missing directory and a long name are refused before any request, naming no path", Box::new(move || {
                let dir = tmpdir();
                let long = format!("{}.wav", "n".repeat(300));
                for (path, secret) in [(dir.join("no-such-sub").join("x.wav"), "no-such-sub"), (dir.join(&long), "nnnnnnnnnn")] {
                    let (t, f1) = (ty.clone(), f.clone());
                    let (fetch, calls) = scripted(move |_, _, _| ans(200, t(&[]), Some(&f1[..])));
                    let explain = Value::empty_map();
                    let e = refused(handle(&via(fetch, Value::Noval), &rd).save(&path.to_string_lossy(), Value::Noval,
                        BinaryCtrl::from(jo(vec![("explain", explain.clone())]))))?;
                    eq(e.code.as_str(), "binary_path_refused", &e.msg)?;
                    eq(calls.borrow().len(), 0, "requests")?;
                    let text = format!("{}{}{:?}{}", e.msg, e.to_json(), e, RUSTCRATE::utility::voxgigstruct::jsonify(&explain, None));
                    check(!text.contains(&*dir.to_string_lossy()) && !text.contains(secret), &text)?;
                }
                let file_parent = dir.join("plain");
                std::fs::write(&file_parent, "x").unwrap();
                let (fetch, _) = scripted(|_, _, _| Value::Noval);
                let e = refused(handle(&via(fetch, Value::Noval), &rd).save(&file_parent.join("x.wav").to_string_lossy(), Value::Noval, BinaryCtrl::default()))?;
                eq(e.code.as_str(), "binary_path_refused", &e.msg)?;
                check(e.msg.contains("is not a directory"), &e.msg)
            }));

            let (rd, ty, f) = (read.clone(), typed.clone(), file.clone());
            add("H9: a special file is never a destination, nor a source", Box::new(move || {
                let dir = tmpdir();
                let fifo = dir.join("pipe");
                if mkfifo(&fifo) {
                    let (t, f1) = (ty.clone(), f.clone());
                    let (fetch, calls) = scripted(move |_, _, _| ans(200, t(&[]), Some(&f1[..])));
                    eq(code(handle(&via(fetch, Value::Noval), &rd).save(&fifo.to_string_lossy(), o(vec![("overwrite", Value::Bool(true))]), BinaryCtrl::default())),
                        "binary_path_refused".into(), "fifo")?;
                    eq(calls.borrow().len(), 0, "requests")?;
                } else {
                    println!("binary: H9: no mkfifo here, the FIFO half is not run");
                }
                if std::path::Path::new("/dev/zero").exists() {
                    let e = client_at("http://api.test", Value::Noval, Value::Noval).binary().path("/dev/zero", None, None).err();
                    eq(e.map(|e| e.code), Some("binary_source_refused".to_string()), "/dev/zero")?;
                }
                Ok(())
            }));

            let (rd, ty, f) = (read.clone(), typed.clone(), file.clone());
            add("H10: a server name of 250 bytes saves whole; of 300, cut at a character", Box::new(move || {
                for name in [format!("{}.wav", "a".repeat(246)), format!("{}.wav", "\u{e9}".repeat(150))] {
                    let dir = tmpdir();
                    let header = format!("attachment; filename*=UTF-8''{}", percent(&name));
                    let (t, f1) = (ty.clone(), f.clone());
                    let (fetch, _) = scripted(move |_, _, _| ans(200, t(&[("content-disposition", &header)]), Some(&f1[..])));
                    handle(&via(fetch, Value::Noval), &rd).save_into(&dir.to_string_lossy(), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
                    let saved = listing(&dir);
                    eq(saved.len(), 1, "one file")?;
                    check(saved[0].len() <= 255 && (name.starts_with(&saved[0]) || saved[0] == name), &saved[0])?;
                }
                Ok(())
            }));

            let (rd, ty, f) = (read.clone(), typed.clone(), file.clone());
            add("H11 A11: dotfiles, controls and format characters never reach a saved name; the header is read parameter by parameter", Box::new(move || {
                let enc = |name: &str| format!("attachment; filename*=UTF-8''{}", percent(name));
                let table: Vec<(String, Option<&str>)> = vec![
                    ("attachment; filename=\".bashrc\"".into(), Some("bashrc")),
                    (enc("invoice\u{202e}txt.exe"), Some("invoicetxt.exe")),
                    (enc("a\u{85}b\u{2028}c.wav"), Some("abc.wav")),
                    ("attachment; filename=\"plain.wav\"; filename*=UTF-8''bad%ZZ.wav".into(), Some("plain.wav")),
                    ("attachment; filename*=UTF-8''%E3%80%80".into(), None),
                    (enc("invoice\u{61c}txt.exe"), Some("invoicetxt.exe")),
                    (enc("pay\u{200b}pal.exe"), Some("paypal.exe")),
                    (enc("\u{feff}report.pdf"), Some("report.pdf")),
                    (enc("\u{200b}"), None),
                    ("attachment; filename=\"safe.txt; filename*=UTF-8''evil.exe\"".into(), Some("safe.txt; filename=UTF-8''evil.exe")),
                    ("attachment; xfilename=\"chosen.exe\"".into(), None),
                    ("attachment; filename=\"a.wav\"; xfilename*=UTF-8''b.wav".into(), Some("a.wav")),
                ];
                for (header, want) in table {
                    let dir = tmpdir();
                    let (t, f1, hd) = (ty.clone(), f.clone(), header.clone());
                    let (fetch, _) = scripted(move |_, _, _| ans(200, t(&[("content-disposition", &hd)]), Some(&f1[..])));
                    let done = handle(&via(fetch, Value::Noval), &rd).save_into(&dir.to_string_lossy(), Value::Noval, BinaryCtrl::default());
                    match want {
                        None => eq(code(done), "binary_path_refused".into(), &header)?,
                        Some(want) => {
                            done.map_err(|e| e.msg)?;
                            eq(listing(&dir), vec![want.to_string()], &header)?;
                        }
                    }
                }
                Ok(())
            }));

            let (rd, ty, f) = (read.clone(), typed.clone(), file.clone());
            add("H12: a progress callback that panics is dropped; a body that breaks leaves no partial", Box::new(move || {
                let dir = tmpdir();
                let (t, f1) = (ty.clone(), f.clone());
                let (fetch, _) = scripted(move |_, _, _| ans(200, t(&[]), Some(&f1[..])));
                let ctrl = BinaryCtrl { progress: Some(Rc::new(|_p: &Progress| panic!("caller"))), ..Default::default() };
                handle(&via(fetch, Value::Noval), &rd).save(&dir.join("p.wav").to_string_lossy(), Value::Noval, ctrl).map_err(|e| e.msg)?;
                eq(listing(&dir), vec!["p.wav".to_string()], "saved")?;
                let broken = tmpdir();
                let (t, n) = (ty.clone(), f.len().to_string());
                let (cl, _) = streamed_via(Value::Noval, move |_, _, _| {
                    let body = Counted { chunks: 1, size: 100, tally: Tally::default(), fail_after: Some("cut".into()) };
                    (ans(200, t(&[("content-length", &n)]), None), Some(Box::new(body) as Streamed))
                });
                eq(code(handle(&cl, &rd).save(&broken.join("p.wav").to_string_lossy(), Value::Noval, BinaryCtrl::default())), "binary_truncated".into(), "broken")?;
                eq(listing(&broken), Vec::<String>::new(), "listing")
            }));

            let (rd, base) = (read.clone(), net.base.clone());
            let state = net.state.clone();
            add("H14: a cancel from another thread ends a stalled save within the idle limit, and leaves nothing", Box::new(move || {
                state.lock().unwrap().fault = "stall".into();
                let dir = tmpdir();
                let flag = Arc::new(AtomicBool::new(false));
                let setter = flag.clone();
                let ctrl = BinaryCtrl { cancel: Some(flag), ..Default::default() };
                let began = std::time::Instant::now();
                let thread = std::thread::spawn(move || {
                    std::thread::sleep(std::time::Duration::from_millis(300));
                    setter.store(true, Ordering::SeqCst);
                });
                let h = handle(&client_at(&base, o(vec![("idle", n(1000))]), Value::Noval), &rd);
                let got = code(h.save(&dir.join("s.wav").to_string_lossy(), Value::Noval, ctrl));
                let _ = thread.join();
                state.lock().unwrap().fault.clear();
                eq(got, "request_aborted".into(), "code")?;
                check(began.elapsed() < std::time::Duration::from_millis(4500), "the stalled read was not ended")?;
                eq(listing(&dir), Vec::<String>::new(), "listing")
            }));

            let (rd, ty, f) = (read.clone(), typed.clone(), file.clone());
            add("H22: a progress callback that panics never changes a save; its last report sees info()", Box::new(move || {
                let dir = tmpdir();
                let path = dir.join("g.bin");
                let (t, f1) = (ty.clone(), f.clone());
                let (fetch, calls) = scripted(move |_, _, _| ans(200, t(&[("etag", "\"k1\"")]), Some(&f1[..])));
                let h: Rc<Box<dyn Handle>> = Rc::new(handle(&via(fetch, Value::Noval), &rd));
                let seen: Rc<RefCell<Vec<Option<i64>>>> = Rc::new(RefCell::new(Vec::new()));
                let (hh, ss) = (Rc::downgrade(&h), seen.clone());
                let ctrl = BinaryCtrl {
                    progress: Some(Rc::new(move |_p: &Progress| {
                        ss.borrow_mut().push(hh.upgrade().and_then(|h| h.info()).map(|i| i.status));
                        panic!("CALLER-CALLBACK")
                    })),
                    ..Default::default()
                };
                h.save(&path.to_string_lossy(), Value::Noval, ctrl).map_err(|e| e.msg)?;
                eq(std::fs::read(&path).unwrap(), f.to_vec(), "file")?;
                eq(calls.borrow().len(), 1, "requests")?;
                eq(seen.borrow().last().cloned(), Some(Some(200)), "the final report came before the record")?;
                eq(listing(&dir), vec!["g.bin".to_string()], "listing")
            }));

            let (rd, ty, f) = (read.clone(), typed.clone(), file.clone());
            add("H27: a name the server gives never replaces a file, whatever overwrite says", Box::new(move || {
                let dir = tmpdir();
                let d = dir.to_string_lossy().to_string();
                std::fs::write(dir.join("keep-me.cfg"), "LOCAL").unwrap();
                let (t, f1) = (ty.clone(), f.clone());
                let (fetch, _) = scripted(move |_, _, _| ans(200, t(&[("content-disposition", "attachment; filename=\"keep-me.cfg\"")]), Some(&f1[..])));
                let opts = || o(vec![("overwrite", Value::Bool(true)), ("name", Value::str("mine.bin"))]);
                let e = refused(handle(&via(fetch, Value::Noval), &rd).save_into(&d, opts(), BinaryCtrl::default()))?;
                eq(e.code.as_str(), "binary_exists", "code")?;
                check(e.msg.contains("keep-me.cfg") && e.msg.contains("server") && !e.msg.contains(&d), &e.msg)?;
                eq(std::fs::read_to_string(dir.join("keep-me.cfg")).unwrap(), "LOCAL".to_string(), "kept")?;
                std::fs::write(dir.join("mine.bin"), "OLD").unwrap();
                let (t, f2) = (ty.clone(), f.clone());
                let (fetch, _) = scripted(move |_, _, _| ans(200, t(&[]), Some(&f2[..])));
                handle(&via(fetch, Value::Noval), &rd).save_into(&d, opts(), BinaryCtrl::default()).map_err(|e| e.msg)?;
                eq(std::fs::read(dir.join("mine.bin")).unwrap(), f.to_vec(), "the caller's own name")
            }));
        }
    }

    let write = found.write.iter().find(|w| found.read.iter().any(|r| r.entity == w.entity && r.slot == w.slot))
        .or(found.write.first()).cloned();
    if let Some(write) = write {
        let ok200 = || answer(200, &[("content-type", "application/json")], Some(b"{}"));
        if has("fs") {
            let (wr, f) = (write.clone(), file.clone());
            add("H8: a path source removed after it was made fails naming no path", Box::new(move || {
                let dir = tmpdir();
                let src = dir.join("secret-source-name.wav");
                std::fs::write(&src, &f[..]).unwrap();
                let (fetch, _) = scripted(move |_, _, _| ok200());
                let cl = via(fetch, Value::Noval);
                let source = cl.binary().path(&src.to_string_lossy(), None, None).map_err(|e| e.msg)?;
                std::fs::remove_file(&src).unwrap();
                let e = refused(handle(&cl, &wr).put(source, Value::Noval, BinaryCtrl::default()))?;
                eq(e.code.as_str(), "binary_source_refused", &e.msg)?;
                let text = format!("{}{}{:?}", e.msg, e.to_json(), e);
                check(!text.contains(&*dir.to_string_lossy()) && !text.contains("secret-source-name"), &text)
            }));

            let (wr, f) = (write.clone(), file.clone());
            add("H37: a path source replaced by a FIFO or another file is refused, without blocking", Box::new(move || {
                let dir = tmpdir();
                let src = dir.join("src.bin");
                let (fetch, _) = scripted(move |_, _, _| ok200());
                let cl = via(fetch, Value::Noval);
                std::fs::write(&src, &f[..]).unwrap();
                let same = cl.binary().path(&src.to_string_lossy(), None, None).map_err(|e| e.msg)?;
                std::fs::write(dir.join("src.new"), vec![1u8; f.len()]).unwrap();
                std::fs::rename(dir.join("src.new"), &src).unwrap();
                if cfg!(unix) {
                    eq(code(handle(&cl, &wr).put(same, Value::Noval, BinaryCtrl::default())), "binary_source_refused".into(), "another file")?;
                } else {
                    println!("binary: H37: no inode here, another file of the same size is not told apart");
                }
                let fifo = cl.binary().path(&src.to_string_lossy(), None, None).map_err(|e| e.msg)?;
                std::fs::remove_file(&src).unwrap();
                if mkfifo(&src) {
                    let began = std::time::Instant::now();
                    eq(code(handle(&cl, &wr).put(fifo, Value::Noval, BinaryCtrl::default())), "binary_source_refused".into(), "fifo")?;
                    check(began.elapsed() < std::time::Duration::from_secs(5), "the open blocked")?;
                }
                Ok(())
            }));

            let wr = write.clone();
            add("an empty file that has grown when it is sent again is refused", Box::new(move || {
                let src = tmpdir().join("late.bin");
                std::fs::write(&src, b"").unwrap();
                let listener = TcpListener::bind("127.0.0.1:0").map_err(|e| e.to_string())?;
                let base = format!("http://{}", listener.local_addr().unwrap());
                let (late, asked) = (src.clone(), Arc::new(Mutex::new(0)));
                let seen = asked.clone();
                std::thread::spawn(move || {
                    for mut out in listener.incoming().flatten() {
                        *seen.lock().unwrap() += 1;
                        std::fs::write(&late, b"late").unwrap();
                        let _ = read_request(&mut BufReader::new(out.try_clone().unwrap()));
                        let moved = [("location", "/moved"), ("content-length", "0")].map(|(k, v)| (k.to_string(), v.to_string()));
                        let _ = respond(&mut out, "307 Temporary Redirect", &moved, b"");
                    }
                });
                let cl = client_at(&base, Value::Noval, Value::Noval);
                let source = cl.binary().path(&src.to_string_lossy(), None, None).map_err(|e| e.msg)?;
                eq(code(handle(&cl, &wr).put(source, Value::Noval, BinaryCtrl::default())), "binary_source_refused".into(), "the code")?;
                std::thread::sleep(std::time::Duration::from_millis(50));
                let asked = *asked.lock().unwrap();
                eq(asked, 1, "requests")
            }));
        }

        if has("stream") {
            let wr = write.clone();
            add("a stream source declaring more bytes than it yields, or fewer, is refused", Box::new(move || {
                for size in [10u64, 3] {
                    let (fetch, _) = scripted(move |_, _, _| ok200());
                    let cl = via(fetch, Value::Noval);
                    let source = cl.binary().stream(std::io::Cursor::new(vec![0u8; 5]), Some(size), None, None).map_err(|e| e.msg)?;
                    eq(code(handle(&cl, &wr).put(source, Value::Noval, BinaryCtrl::default())), "binary_source_refused".into(), &format!("size {}", size))?;
                }
                Ok(())
            }));

            // The SDK's own transport looks at such a stream, so a listener counts.
            let (wr, nt) = (write.clone(), net.clone());
            add("a stream that declares no bytes and gives some sends nothing", Box::new(move || {
                let cl = client(&nt, Value::Noval, Value::Noval);
                let before = nt.arrivals().len();
                let source = cl.binary().stream(std::io::Cursor::new(vec![0u8; 3]), Some(0), None, None).map_err(|e| e.msg)?;
                eq(code(handle(&cl, &wr).put(source, Value::Noval, BinaryCtrl::default())), "binary_source_refused".into(), "the code")?;
                std::thread::sleep(std::time::Duration::from_millis(50));
                eq(nt.arrivals().len() - before, 0, "requests")
            }));

            let wr = write.clone();
            add("a stream longer than it declares gives no request the whole of that length", Box::new(move || {
                let got = Rc::new(std::cell::Cell::new(0));
                let g = got.clone();
                let (cl, _) = streamed_via(Value::Noval, move |ctx, _, _| {
                    if let Some(plan) = ctx.plan.borrow().clone() {
                        let mut body = plan.open(ctx);
                        let mut buf = [0u8; 8];
                        while let Ok(n @ 1..) = body.read(&mut buf) {
                            g.set(g.get() + n);
                        }
                    }
                    (ok200(), None)
                });
                let pieces = std::io::Cursor::new(vec![0u8; 3]).chain(std::io::Cursor::new(vec![0u8; 2]));
                let source = cl.binary().stream(pieces, Some(3), None, None).map_err(|e| e.msg)?;
                let _ = handle(&cl, &wr).put(source, Value::Noval, BinaryCtrl::default());
                check(got.get() < 3, &format!("{} of the 3 bytes went", got.get()))
            }));

            let wr = write.clone();
            add("H15: an upload answered early lets its stream source go", Box::new(move || {
                let (cl, _) = streamed_via(Value::Noval, |_, _, _| (answer(413, &[("content-type", "application/json")], Some(b"{}")), None));
                let (reader, tally) = counted(usize::MAX, 1024);
                let source = cl.binary().stream(reader, None, None, None).map_err(|e| e.msg)?;
                let kept = source.clone();
                eq(refused(handle(&cl, &wr).put(source, Value::Noval, BinaryCtrl::default()))?.status, 413, "status")?;
                check(tally.dropped.get(), "the caller's stream was kept")?;
                drop(kept);
                Ok(())
            }));

            let wr = write.clone();
            add("H19: a slow transport holds the upload back", Box::new(move || {
                let seen = Rc::new(std::cell::Cell::new(usize::MAX));
                let tally = Rc::new(RefCell::new(Tally::default()));
                let (s, tl) = (seen.clone(), tally.clone());
                let (cl, _) = streamed_via(Value::Noval, move |ctx, _, _| {
                    if let Some(plan) = ctx.plan.borrow().clone() {
                        let mut body = plan.open(ctx);
                        let mut chunk = [0u8; 1024];
                        let _ = body.read(&mut chunk);
                        let _ = body.read(&mut chunk);
                    }
                    s.set(tl.borrow().pulls.get());
                    (answer(413, &[("content-type", "application/json")], Some(b"{}")), None)
                });
                let (reader, t) = counted(usize::MAX, 1024);
                *tally.borrow_mut() = t;
                let source = cl.binary().stream(reader, None, None, None).map_err(|e| e.msg)?;
                let _ = handle(&cl, &wr).put(source, Value::Noval, BinaryCtrl::default());
                check(seen.get() <= 2 + 3, &format!("produced {} chunks for 2 read", seen.get()))
            }));
        }

        let wr = write.clone();
        add("H22 B10: a progress callback that panics never changes a put; info() has the bytes sent", Box::new(move || {
            let (fetch, _) = scripted(move |_, _, _| ok200());
            let cl = via(fetch, Value::Noval);
            let h = handle(&cl, &wr);
            let ctrl = || BinaryCtrl { progress: Some(Rc::new(|_p: &Progress| panic!("CALLER-CALLBACK"))), ..Default::default() };
            check(h.put(cl.binary().bytes(vec![0u8; 300], None, None), Value::Noval, ctrl()).map_err(|e| e.msg)?, "resolves to the entity")?;
            eq(h.info().and_then(|i| i.size), Some(300), "bytes")?;
            if has("stream") {
                let src = cl.binary().stream(std::io::Cursor::new(vec![0u8; 400]), Some(400), None, None).map_err(|e| e.msg)?;
                h.put(src, Value::Noval, ctrl()).map_err(|e| e.msg)?;
                eq(h.info().and_then(|i| i.size), Some(400), "stream")?;
            }
            Ok(())
        }));
    }

    if let Some(multi) = found.multipart.first().cloned() {
        let f = file.clone();
        add("H21: a multipart create answered 302 is refused; a 303 is followed", Box::new(move || {
            let field = multipart_field(&multi);
            for status in [302u16, 301] {
                let (fetch, _) = scripted(move |_, def, _| if get_str(def, "method").as_deref() == Some("POST") {
                    answer(status, &[("location", "/elsewhere")], Some(b""))
                } else {
                    json_ok()
                });
                let cl = via(fetch, Value::Noval);
                let src = cl.binary().bytes(f.to_vec(), Some("f.bin"), None);
                eq(code(multi_op(&cl, &multi, &field, src)), "binary_redirect_refused".into(), &status.to_string())?;
            }
            let (fetch, calls) = scripted(move |_, def, _| if get_str(def, "method").as_deref() == Some("POST") {
                answer(303, &[("location", "/done")], Some(b""))
            } else {
                json_ok()
            });
            let cl = via(fetch, Value::Noval);
            let src = cl.binary().bytes(f.to_vec(), Some("f.bin"), None);
            multi_op(&cl, &multi, &field, src).map_err(|e| e.msg)?;
            let methods: Vec<String> = calls.borrow().iter().map(|(_, d)| get_str(d, "method").unwrap_or_default()).collect();
            eq(methods, vec!["POST".to_string(), "GET".to_string()], "methods")
        }));
    }
    if let Some(read) = found.read.first().cloned() {
        if has("fs") && has("resume") {
            out.extend(resume_hardening_cases(&read));
        }
    }
    out
}

fn multipart_field(s: &Slot) -> String {
    strs(&getp(&getp(&s.point, "body"), "fields"))
        .into_iter()
        .find(|f| getp(f, "binary") == Value::Bool(true))
        .and_then(|f| get_str(&f, "name"))
        .unwrap_or_default()
}

fn select_args(s: &Slot) -> Value {
    let args = params(&s.point);
    if !s.slot.is_empty() {
        setp(&args, "$action", Value::str(s.slot.clone()));
    }
    args
}

fn multi_op(cl: &Client, s: &Slot, field: &str, src: RUSTCRATE::BinarySource) -> Result<Value, ProjectNameError> {
    let e = entity(cl, &s.entity).expect("the generated table names the entity");
    (e.op)(&s.op, select_args(s), Value::Noval, OpWith::sources(vec![(field.to_string(), src)]))
}

fn run_block(label: &str, cases: Vec<(String, Box<dyn Fn() -> R>)>) {
    let mut failed = 0;
    for (name, run) in &cases {
        match catch_unwind(AssertUnwindSafe(|| run())) {
            Ok(Ok(())) => println!("binary: ok {}", name),
            Ok(Err(why)) => {
                failed += 1;
                println!("binary: FAILED {}: {}", name, why);
            }
            Err(_) => {
                failed += 1;
                println!("binary: FAILED {}: panicked", name);
            }
        }
    }
    println!("binary: {} ran {} case(s), {} failed", label, cases.len(), failed);
    assert_eq!(0, failed, "{} cases failed", label);
}

#[test]
fn binary_hardening() {
    let _cleanup = Cleanup;
    let found = slots();
    if nothing(&found) || lacking("hardening", only_sessions(&found)) {
        return;
    }
    let media: Vec<(String, String)> = found
        .read
        .iter()
        .map(|s| (url_of(&s.point), get_str(&getp(&s.point, "response"), "media").unwrap_or_default()))
        .collect();
    let net = listen(media);
    run_block("hardening", hardening_cases(&found, &net));
}


// What the wire may do to a transfer: a server that closes early, a slow
// reader, a suffix range, a redirect to a request that carries a file. None
// of it may panic or resolve a call wrongly.
const BIG: usize = 1048576;
const CUT: usize = 200000;

fn whole() -> Vec<u8> {
    (0..BIG).map(|i| ((i * 13 + 5) & 255) as u8).collect()
}

// A listener per kind: one that declares the whole file and closes after
// CUT bytes, answering a range with the rest of it whole, and one that sends
// CUT bytes at once. Each keeps the first byte of each range it was asked.
fn raw_listener(media: String, early: bool) -> (String, Arc<Mutex<Vec<String>>>) {
    let listener = TcpListener::bind("127.0.0.1:0").expect("a local listener");
    let base = format!("http://{}", listener.local_addr().unwrap());
    let asked: Arc<Mutex<Vec<String>>> = Arc::new(Mutex::new(Vec::new()));
    let seen = asked.clone();
    std::thread::spawn(move || {
        let body = whole();
        let digest = sha("sha-256", if early { &body } else { &body[..CUT] });
        for stream in listener.incoming().flatten() {
            let (media, body, digest, seen) = (media.clone(), body.clone(), digest.clone(), seen.clone());
            std::thread::spawn(move || {
                let mut reader = BufReader::new(match stream.try_clone() {
                    Ok(s) => s,
                    Err(_) => return,
                });
                let mut out = stream;
                let Ok(req) = read_request(&mut reader) else {
                    return;
                };
                let from = req.header("range").and_then(|r| r.strip_prefix("bytes=")?.split('-').next()?.parse::<usize>().ok());
                seen.lock().unwrap().push(from.map(|n| n.to_string()).unwrap_or_default());
                let common = format!("content-type: {}\r\netag: \"t1\"\r\naccept-ranges: bytes\r\nrepr-digest: {}\r\nconnection: close", media, digest);
                if let (Some(start), true) = (from, early) {
                    let head = format!("HTTP/1.1 206 Partial Content\r\n{}\r\ncontent-length: {}\r\ncontent-range: bytes {}-{}/{}\r\n\r\n", common, BIG - start, start, BIG - 1, BIG);
                    let _ = out.write_all(head.as_bytes());
                    let _ = out.write_all(&body[start..]);
                    let _ = out.flush();
                    return;
                }
                let length = if early { BIG } else { CUT };
                let head = format!("HTTP/1.1 200 OK\r\n{}\r\ncontent-length: {}\r\n\r\n", common, length);
                let _ = out.write_all(head.as_bytes());
                let _ = out.write_all(&body[..CUT]);
                let _ = out.flush();
                let _ = out.shutdown(std::net::Shutdown::Both);
            });
        }
    });
    (base, asked)
}

fn transport_cases(found: &Found) -> Vec<(String, Box<dyn Fn() -> R>)> {
    let mut out: Vec<(String, Box<dyn Fn() -> R>)> = Vec::new();
    let mut add = |name: &str, run: Box<dyn Fn() -> R>| out.push((name.to_string(), run));
    let file: Rc<Vec<u8>> = Rc::new([b"FILE-".to_vec(), vec![b'y'; 995]].concat());

    if let Some(read) = found.read.first().cloned() {
        let media = get_str(&getp(&read.point, "response"), "media").unwrap_or("application/octet-stream".into());
        let (early, asked) = raw_listener(media.clone(), true);
        let (flood, _) = raw_listener(media.clone(), false);

        if has("stream") {
            let (rd, base) = (read.clone(), early.clone());
            add("H23: a body closed early under a slow reader fails the call, never the process", Box::new(move || {
                let h = handle(&client_at(&base, Value::Noval, Value::Noval), &rd);
                let mut took = 0;
                let mut slow = |chunk: &[u8]| -> std::io::Result<()> {
                    took += chunk.len();
                    std::thread::sleep(std::time::Duration::from_millis(15));
                    Ok(())
                };
                let e = refused(h.pipe(Sink::Callback(&mut slow), Value::Noval, BinaryCtrl::default()))?;
                eq(e.code.as_str(), "binary_truncated", &e.msg)?;
                check(took < BIG, &format!("took {}", took))
            }));
        }

        if has("fs") {
            let (rd, base) = (read.clone(), early.clone());
            add("H23: a body closed early fails a save and leaves nothing behind", Box::new(move || {
                let dir = tmpdir();
                let h = handle(&client_at(&base, o(vec![("attempts", n(1))]), Value::Noval), &rd);
                eq(code(h.save(&dir.join("early.bin").to_string_lossy(), Value::Noval, BinaryCtrl::default())), "binary_truncated".into(), "code")?;
                eq(listing(&dir), Vec::<String>::new(), "listing")
            }));
        }

        if has("fs") && has("resume") {
            let (rd, base, asked) = (read.clone(), early.clone(), asked.clone());
            add("H23: a body closed early is asked again from where it stopped, and completes", Box::new(move || {
                asked.lock().unwrap().clear();
                let dir = tmpdir();
                let h = handle(&client_at(&base, Value::Noval, Value::Noval), &rd);
                h.save(&path_of(&dir, "resumed.bin"), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
                let asked = asked.lock().unwrap().clone();
                eq(asked.len(), 2, &format!("{:?}", asked))?;
                eq(asked[0].as_str(), "", "the first request")?;
                let from: usize = asked[1].parse().unwrap_or(0);
                check(0 < from && from <= CUT, &format!("{:?}", asked))?;
                eq(sha("sha-256", &std::fs::read(dir.join("resumed.bin")).unwrap_or_default()), sha("sha-256", &whole()), "the file")
            }));
        }

        // Only where the SDK has netsim: a body fault touches a transfer alone.
        if featured("netsim") {
            let (rd, net) = (read.clone(), listen(vec![(url_of(&read.point), media.clone())]));
            add("H38: a simulated body fault touches a transfer and nothing else", Box::new(move || {
                let faults = o(vec![("cut", o(vec![("after", n(10))])), ("corrupt", o(vec![("at", n(2))]))]);
                let cl = new_client(o(vec![
                    ("base", Value::str(net.base.clone())),
                    ("auth", jo(vec![("active", Value::Bool(false))])),
                    ("path", o(vec![("prefix", Value::str("")), ("suffix", Value::str(""))])),
                    ("feature", o(vec![
                        ("binary", o(vec![("active", Value::Bool(true))])),
                        ("netsim", o(vec![("active", Value::Bool(true)), ("body", faults)])),
                    ])),
                ]));
                let res = cl.direct(o(vec![("path", Value::str("/json")), ("method", Value::str("POST"))])).map_err(|e| e.msg)?;
                eq(getp(&getp(&res, "data"), "id"), Value::str("p1"), "the JSON call's data")?;
                let h = handle(&cl, &rd);
                eq(code(h.bytes(Value::Noval, BinaryCtrl::default())), "binary_truncated".into(), "the first read")?;
                eq(h.bytes(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?, self::file(&url_of(&rd.point)), "the next read")
            }));
        }

        let (rd, m, f) = (read.clone(), media.clone(), file.clone());
        add("H28: a suffix range is answered whole, or refused", Box::new(move || {
            let last = o(vec![("range", o(vec![("last", n(100))]))]);
            let (m1, f1) = (m.clone(), f.clone());
            let (fetch, _) = scripted(move |_, _, _| answer(206, &[("content-type", &m1), ("content-range", "bytes 998-999/1000"), ("content-length", "2")], Some(&f1[..2])));
            eq(code(handle(&via(fetch, Value::Noval), &rd).bytes(last.clone(), BinaryCtrl::default())), "binary_truncated".into(), "short")?;
            let (m2, f2) = (m.clone(), f.clone());
            let (fetch, _) = scripted(move |_, _, _| answer(206, &[("content-type", &m2), ("content-range", "bytes 0-69/70"), ("content-length", "70")], Some(&f2[..70])));
            eq(handle(&via(fetch, Value::Noval), &rd).bytes(last, BinaryCtrl::default()).map_err(|e| e.msg)?, f[..70].to_vec(), "a shorter file whole")
        }));

        if has("stream") {
            let (rd, base) = (read.clone(), flood.clone());
            add("H30: the idle limit times the network, not a reader that waits", Box::new(move || {
                // Each reader waits once, half as long again as the limit.
                let opts = || o(vec![("idle", n(1000))]);
                let wait = || std::thread::sleep(std::time::Duration::from_millis(1500));
                let mut reader = handle(&client_at(&base, opts(), Value::Noval), &rd).stream(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
                let (mut got, mut chunk) = (0, vec![0u8; 65536]);
                loop {
                    let k = reader.read(&mut chunk).map_err(|e| e.to_string())?;
                    if 0 == k {
                        break;
                    }
                    if 0 == got {
                        wait();
                    }
                    got += k;
                }
                eq(got, CUT, "stream")?;
                let mut piped = 0;
                let mut slow = |c: &[u8]| -> std::io::Result<()> {
                    if 0 == piped {
                        wait();
                    }
                    piped += c.len();
                    Ok(())
                };
                handle(&client_at(&base, opts(), Value::Noval), &rd).pipe(Sink::Callback(&mut slow), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
                eq(piped, CUT, "pipe")?;
                let mut unread = handle(&client_at(&base, opts(), Value::Noval), &rd).stream(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
                wait();
                let mut late = Vec::new();
                unread.read_to_end(&mut late).map_err(|e| e.to_string())?;
                eq(late.len(), CUT, "unread")
            }));
        }
    }

    // A request that carries a file follows a 307 or 308 by the upload rule,
    // or fails; the redirect is never its answer.
    let redirected = |send: Rc<dyn Fn(&Client, RUSTCRATE::BinarySource) -> Result<Value, ProjectNameError>>, ty: String, f: Rc<Vec<u8>>| -> R {
        let size = |def: &Value| RUSTCRATE::utility::media::body_bytes(&getp(def, "body")).map_or(0, |b| b.len());
        for status in [307u16, 308] {
            let (fetch, calls) = scripted(move |url, _, _| if url.ends_with("/moved") {
                json_ok()
            } else {
                answer(status, &[("location", "/moved")], Some(b""))
            });
            let cl = via(fetch, Value::Noval);
            let src = if has("fs") {
                let path = tmpdir().join("up.bin");
                std::fs::write(&path, &f[..]).unwrap();
                cl.binary().path(&path.to_string_lossy(), None, Some(&ty)).map_err(|e| e.msg)?
            } else {
                cl.binary().bytes(f.to_vec(), Some("up.bin"), Some(&ty))
            };
            send(&cl, src).map_err(|e| format!("{}: {}", status, e.msg))?;
            let calls = calls.borrow();
            eq(calls.len(), 2, &format!("{} requests", status))?;
            eq(calls[1].0.as_str(), "http://api.test/moved", &status.to_string())?;
            eq(size(&calls[1].1), size(&calls[0].1), &status.to_string())?;
            check(f.len() <= size(&calls[1].1), &status.to_string())?;
            for location in [Some("https://elsewhere.test/moved"), None] {
                let (fetch, calls) = scripted(move |_, _, _| match location {
                    Some(l) => answer(status, &[("location", l)], Some(b"")),
                    None => answer(status, &[], Some(b"")),
                });
                let cl = via(fetch, Value::Noval);
                let e = refused(send(&cl, cl.binary().bytes(f.to_vec(), Some("up.bin"), Some(&ty))))?;
                eq(e.code.as_str(), "binary_redirect_refused", &format!("{} {:?}", status, location))?;
                eq(calls.borrow().len(), 1, "requests")?;
            }
        }
        Ok(())
    };
    let redirected = Rc::new(redirected);

    if let Some(multi) = found.multipart.first().cloned() {
        let (r, f) = (redirected.clone(), file.clone());
        add("H34: a multipart create answered 307 or 308 follows by the upload rule, or fails", Box::new(move || {
            let field = multipart_field(&multi);
            let ty = strs(&getp(&getp(&multi.point, "body"), "fields")).into_iter()
                .find(|x| getp(x, "binary") == Value::Bool(true))
                .and_then(|x| get_str(&x, "media"))
                .unwrap_or("application/octet-stream".into());
            let m = multi.clone();
            r(Rc::new(move |cl, src| multi_op(cl, &m, &field, src)), ty, f.clone())
        }));
    }

    if let Some(write) = found.write.first().cloned() {
        let (r, f) = (redirected.clone(), file.clone());
        add("H34: a plain operation sending a file as $body follows a 307 or 308 by the upload rule, or fails", Box::new(move || {
            let ty = get_str(&getp(&write.point, "body"), "media").unwrap_or("application/octet-stream".into());
            let w = write.clone();
            r(Rc::new(move |cl, src| {
                let e = entity(cl, &w.entity).expect("the generated table names the entity");
                (e.op)(&w.op, select_args(&w), Value::Noval, OpWith::sources(vec![("$body".to_string(), src)]))
            }), ty, f.clone())
        }));
    }

    // The same rule holds a file given as data, bytes or a string.
    let as_data = |send: Rc<dyn Fn(&Client, Value) -> Result<Value, ProjectNameError>>, f: Rc<Vec<u8>>| -> R {
        let size = |def: &Value| RUSTCRATE::utility::media::body_bytes(&getp(def, "body")).map_or(0, |b| b.len());
        let refusals = [
            (Some("https://elsewhere.test/moved"), "an upload never follows a redirect to another origin"),
            (None, "it names no location"),
        ];
        for bytes in [true, false] {
            let file = || if bytes {
                RUSTCRATE::utility::media::bytes_value(&f)
            } else {
                Value::str(String::from_utf8_lossy(&f).into_owned())
            };
            for status in [307u16, 308] {
                for (location, why) in refusals {
                    let (fetch, calls) = scripted(move |_, _, _| match location {
                        Some(l) => answer(status, &[("location", l)], Some(b"")),
                        None => answer(status, &[], Some(b"")),
                    });
                    let e = refused(send(&via(fetch, Value::Noval), file()))?;
                    eq(e.code.as_str(), "binary_redirect_refused", &format!("{} {:?}: {}", status, location, e.msg))?;
                    check(e.msg.contains(why), &e.msg)?;
                    eq(calls.borrow().len(), 1, "requests")?;
                }

                let (fetch, calls) = scripted(move |url, _, _| if url.ends_with("/moved") {
                    json_ok()
                } else {
                    answer(status, &[("location", "/moved")], Some(b""))
                });
                send(&via(fetch, Value::Noval), file()).map_err(|e| format!("{}: {}", status, e.msg))?;
                let calls = calls.borrow();
                eq(calls.len(), 2, &format!("{} requests", status))?;
                eq(calls[1].0.as_str(), "http://api.test/moved", &status.to_string())?;
                eq(size(&calls[1].1), size(&calls[0].1), &status.to_string())?;
                check(f.len() <= size(&calls[1].1), &status.to_string())?;
            }
        }
        Ok(())
    };
    let as_data = Rc::new(as_data);

    if let Some(multi) = found.multipart.first().cloned() {
        let (d, f) = (as_data.clone(), file.clone());
        add("H34: a multipart create sending a file as data follows a 307 or 308 by the upload rule, or fails", Box::new(move || {
            let (m, field) = (multi.clone(), multipart_field(&multi));
            d(Rc::new(move |cl, file| {
                let e = entity(cl, &m.entity).expect("the generated table names the entity");
                let args = select_args(&m);
                setp(&args, &field, file);
                (e.op)(&m.op, args, Value::Noval, OpWith::default())
            }), f.clone())
        }));
    }

    if let Some(write) = found.write.first().cloned() {
        let (d, f) = (as_data.clone(), file.clone());
        add("H34: a plain operation sending a file as data in $body follows a 307 or 308 by the upload rule, or fails", Box::new(move || {
            let w = write.clone();
            d(Rc::new(move |cl, file| {
                let e = entity(cl, &w.entity).expect("the generated table names the entity");
                let args = select_args(&w);
                setp(&args, "$body", file);
                (e.op)(&w.op, args, Value::Noval, OpWith::default())
            }), f.clone())
        }));
    }
    out
}

// Takes every request whole, and answers the first of a connection under /late/
// after a while and under /once/ at once, and no other.
struct Slow {
    at: String,
    came: Arc<Mutex<Vec<Vec<u8>>>>,
}

impl Slow {
    fn base(&self, way: &str) -> String {
        format!("http://{}{}", self.at, way)
    }

    fn made(&self) -> usize {
        self.came.lock().unwrap().len()
    }

    // What came on each connection whose first request went under `way`.
    fn came(&self, way: &str) -> Vec<Vec<u8>> {
        let under = format!(" {}/", way);
        let first = |got: &&Vec<u8>| String::from_utf8_lossy(&got[..got.len().min(256)]).split("\r\n").next().unwrap().contains(&under);
        self.came.lock().unwrap().iter().filter(first).cloned().collect()
    }
}

// How many bytes the head of a request has, its empty line among them.
fn head_end(got: &[u8]) -> Option<usize> {
    got.windows(4).position(|four| b"\r\n\r\n" == four).map(|at| at + 4)
}

fn slow_listener(media: String) -> Slow {
    let listener = TcpListener::bind("127.0.0.1:0").expect("a local listener");
    let at = listener.local_addr().unwrap().to_string();
    let came: Arc<Mutex<Vec<Vec<u8>>>> = Arc::default();
    let kept = came.clone();
    std::thread::spawn(move || {
        for mut stream in listener.incoming().flatten() {
            let nth = {
                let mut all = kept.lock().unwrap();
                all.push(Vec::new());
                all.len() - 1
            };
            let (kept, media) = (kept.clone(), media.clone());
            std::thread::spawn(move || -> std::io::Result<()> {
                let mut answered = false;
                let mut chunk = vec![0u8; 65536];
                loop {
                    let k = stream.read(&mut chunk)?;
                    if 0 == k {
                        return Ok(());
                    }
                    let head = {
                        let mut all = kept.lock().unwrap();
                        all[nth].extend_from_slice(&chunk[..k]);
                        head_end(&all[nth]).map(|end| String::from_utf8_lossy(&all[nth][..end]).into_owned())
                    };
                    let Some(head) = head.filter(|_| !answered) else {
                        continue;
                    };
                    answered = true;
                    let line = head.split("\r\n").next().unwrap_or("");
                    let ty = if line.starts_with("GET ") { media.as_str() } else { "application/json" };
                    let last = if line.contains(" /late/") { "connection: close\r\n" } else { "" };
                    let reply = format!("HTTP/1.1 200 OK\r\n{}content-type: {}\r\ncontent-length: 2\r\n\r\n{{}}", last, ty);
                    if line.contains(" /once/") {
                        stream.write_all(reply.as_bytes())?;
                    }
                    if line.contains(" /late/") {
                        let mut out = stream.try_clone()?;
                        std::thread::spawn(move || {
                            std::thread::sleep(std::time::Duration::from_millis(2000));
                            out.write_all(reply.as_bytes())?;
                            out.shutdown(std::net::Shutdown::Write)
                        });
                    }
                }
            });
        }
    });
    Slow { at, came }
}

// Answers the first request of a connection as its path asks. What states no
// length has no end either, but for the one that the listener cuts.
fn odd_listener(media: String) -> String {
    let listener = TcpListener::bind("127.0.0.1:0").expect("a local listener");
    let base = format!("http://{}", listener.local_addr().unwrap());
    let say = |status: &str, headers: String, text: &[u8]| {
        [format!("HTTP/1.1 {}\r\nconnection: close\r\ncontent-type: {}\r\n\r\n", status, headers).as_bytes(), text].concat()
    };
    let coded = |text: &[u8]| format!("application/json\r\ncontent-encoding: gzip\r\ncontent-length: {}", text.len());
    let zipped = {
        let mut enc = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::default());
        enc.write_all(WHY).unwrap();
        enc.finish().unwrap()
    };
    let says = [
        ("open", say("403 Forbidden", "application/json".into(), WHY)),
        ("cut", say("403 Forbidden", "application/json\r\ncontent-length: 99".into(), WHY)),
        ("coded", say("403 Forbidden", coded(&zipped), &zipped)),
        ("false", say("403 Forbidden", coded(WHY), WHY)),
        ("moved", say("302 Found", "application/json\r\nlocation: /file".into(), WHY)),
        ("file", say("200 OK", format!("{}\r\ncontent-length: 4", media), b"FILE")),
    ];
    std::thread::spawn(move || {
        let mut held = Vec::new();
        for stream in listener.incoming().flatten() {
            let Ok(req) = stream.try_clone().and_then(|s| read_request(&mut BufReader::new(s))) else {
                continue;
            };
            let kind = req.url.split('/').nth(1).unwrap_or("").to_string();
            let Some((_, text)) = says.iter().find(|(name, _)| *name == kind) else {
                continue;
            };
            let _ = (&stream).write_all(text);
            if "cut" == kind {
                let _ = stream.shutdown(std::net::Shutdown::Write);
            }
            held.push(stream);
        }
    });
    base
}

const WHY: &[u8] = b"{\"why\":\"held\"}";

fn limits(connect: u64, idle: u64) -> Value {
    o(vec![("connect", n(connect)), ("idle", n(idle))])
}

fn lapse(e: &ProjectNameError) -> (String, String, Value) {
    (e.code.clone(), get_str(&e.timeout, "kind").unwrap_or_default(), getp(&e.timeout, "ms"))
}

fn lapsed(kind: &str, ms: u64) -> (String, String, Value) {
    ("timeout".to_string(), kind.to_string(), n(ms))
}

// The signal of a call in both of its forms, done once the flag is set.
fn signals(stop: &Arc<AtomicBool>) -> [BinaryCtrl; 2] {
    let flag = stop.clone();
    let signal = RUSTCRATE::core::helpers::vfn(move |_| Value::Bool(flag.load(Ordering::SeqCst)));
    [BinaryCtrl { cancel: Some(stop.clone()), ..Default::default() }, o(vec![("signal", signal)]).into()]
}

const ALIKE: [&[&str]; 3] = [&[], &["timeout"], &["retry", "timeout"]];

fn limit_cases(found: &Found) -> Vec<(String, Box<dyn Fn() -> R>)> {
    use std::time::{Duration, Instant};
    let mut out: Vec<(String, Box<dyn Fn() -> R>)> = Vec::new();
    let mut add = |name: &str, run: Box<dyn Fn() -> R>| out.push((name.to_string(), run));
    let media = found.read.first().and_then(|read| get_str(&getp(&read.point, "response"), "media"))
        .unwrap_or("application/octet-stream".into());
    let slow = Rc::new(slow_listener(media.clone()));
    let features = || ALIKE.into_iter().filter(|on| on.iter().all(|name| featured(name)));

    if let Some(read) = found.read.first().cloned() {
        let (rd, odd) = (read.clone(), odd_listener(media.clone()));
        add("a refusal keeps its status and a redirect is followed, whatever becomes of their text", Box::new(move || {
            let held = || o(vec![("why", Value::str("held"))]);
            let reads = |path: &str, limit: u64| {
                handle(&client_at(&format!("{}{}", odd, path), limits(limit, limit), unretried(&[])), &rd)
                    .bytes(Value::Noval, BinaryCtrl::default())
            };
            for (path, body) in [("/open", held()), ("/cut", held()), ("/coded", held()), ("/false", Value::Noval)] {
                let e = refused(reads(path, 1000))?;
                eq((e.code.as_str(), e.status), ("request_status", 403), &format!("{}: {}", path, e.msg))?;
                eq(getp(&e.result, "body"), body, path)?;
            }
            let (cl, _) = streamed_via(Value::Noval, |_, _, _| {
                let broken = std::io::Cursor::new(WHY).chain(Counted { chunks: 0, size: 0, tally: Tally::default(), fail_after: Some("cut".into()) });
                (answer(403, &[("content-type", "application/json")], None), Some(Box::new(broken)))
            });
            let e = refused(handle(&cl, &rd).bytes(Value::Noval, BinaryCtrl::default()))?;
            eq((e.code.as_str(), e.status), ("request_status", 403), "a supplied fetch")?;
            eq(getp(&e.result, "body"), held(), "a supplied fetch")?;
            let began = Instant::now();
            eq(reads("/moved", 20000).map_err(|e| e.msg)?, b"FILE".to_vec(), "the redirect")?;
            check(began.elapsed() < Duration::from_secs(10), &format!("followed after {:?}", began.elapsed()))
        }));

        let (rd, slow) = (read.clone(), slow.clone());
        add("a file asked for and never answered ends at the connect limit", Box::new(move || {
            let reads = |way: &str, limits: Value, on: &[&str]| {
                handle(&client_at(&slow.base(way), limits, unretried(on)), &rd).bytes(Value::Noval, BinaryCtrl::default())
            };
            for on in features() {
                let way = format!("/never/r{}", on.len());
                eq(lapse(&refused(reads(&way, limits(300, 20000), on))?), lapsed("connect", 300), &way)?;
                eq(slow.came(&way).len(), 1, &format!("{} requests", way))?;
            }
            // The same on a connection that is kept from another request.
            eq(reads("/once/r", limits(301, 20000), &[]).map_err(|e| e.msg)?, b"{}".to_vec(), "the first")?;
            eq(lapse(&refused(reads("/once/r", limits(301, 20000), &[]))?), lapsed("connect", 301), "the next")?;
            let came = slow.came("/once/r");
            let asked: usize = came.iter().map(|got| String::from_utf8_lossy(got).matches("\r\n\r\n").count()).sum();
            eq((came.len(), asked), (1, 2), "connections and requests")?;
            // Until a byte has moved the idle limit does not run.
            eq(reads("/late/r", limits(20000, 300), &[]).map_err(|e| e.msg)?, b"{}".to_vec(), "a late answer")
        }));
    }

    for (way, slot) in [("read", found.read.first()), ("write", found.write.first())] {
        let Some(slot) = slot.cloned() else { continue };
        let slow = slow.clone();
        add(&format!("a {} whose answer never comes ends with its caller's signal", way), Box::new(move || {
            for nth in 0..2 {
                let stop = Arc::new(AtomicBool::new(false));
                let [flag, signal] = signals(&stop);
                let ctrl = if 0 == nth { flag } else { signal };
                let cl = client_at(&slow.base("/never/s"), limits(20000, 20000), unretried(&[]));
                let began = Instant::now();
                std::thread::spawn(move || {
                    std::thread::sleep(Duration::from_millis(200));
                    stop.store(true, Ordering::SeqCst);
                });
                let h = handle(&cl, &slot);
                let got = if "read" == way {
                    h.bytes(Value::Noval, ctrl).map(|_| true)
                } else {
                    h.put(cl.binary().bytes("text", None, None), Value::Noval, ctrl)
                };
                eq(refused(got)?.code.as_str(), "request_aborted", "code")?;
                check(began.elapsed() < Duration::from_secs(10), &format!("ended after {:?}", began.elapsed()))?;
            }
            Ok(())
        }));
    }

    let Some(own) = found.write.first().cloned() else { return out };

    let (wr, at) = (own.clone(), slow.clone());
    add("an upload from memory runs on past the connect limit while it moves", Box::new(move || {
        for (i, content) in [whole()[..CUT].to_vec(), "line\n".repeat(40000).into_bytes()].into_iter().enumerate() {
            let put = |way: &str, limits: Value| {
                let cl = client_at(&at.base(way), limits, unretried(&[]));
                handle(&cl, &wr).put(cl.binary().bytes(content.clone(), None, None), Value::Noval, BinaryCtrl::default())
            };
            let way = format!("/late/{}", i);
            put(&way, limits(1000, 20000)).map_err(|e| e.msg)?;
            let came = at.came(&way);
            eq(came.len(), 1, "connections")?;
            let end = head_end(&came[0]).ok_or("no request came")?;
            let head = String::from_utf8_lossy(&came[0][..end]).to_lowercase();
            eq(head.matches("\r\ncontent-length: 200000\r\n").count(), 1, &head)?;
            check(!head.contains("transfer-encoding"), &head)?;
            check(content == came[0][end..], &format!("form {} arrived otherwise", i))?;
            let e = refused(put(&format!("/never/{}", i), limits(20000, 300)))?;
            eq(lapse(&e), lapsed("idle", 300), &e.msg)?;
        }
        Ok(())
    }));

    let wr = own.clone();
    add("an upload from memory ends with its caller's signal", Box::new(move || {
        for nth in 0..2 {
            let stop = Arc::new(AtomicBool::new(false));
            let [flag, signal] = signals(&stop);
            let listener = TcpListener::bind("127.0.0.1:0").expect("a local listener");
            let base = format!("http://{}", listener.local_addr().unwrap());
            // Reads bit by bit, and has the call cancelled by the first of them.
            let slowly = std::thread::spawn(move || {
                let mut took = 0;
                let Ok((mut stream, _)) = listener.accept() else { return took };
                let mut chunk = vec![0u8; 65536];
                while let Ok(k) = stream.read(&mut chunk) {
                    if 0 == k {
                        break;
                    }
                    took += k;
                    stop.store(true, Ordering::SeqCst);
                    std::thread::sleep(Duration::from_millis(10));
                }
                took
            });
            let cl = client_at(&base, Value::Noval, unretried(&[]));
            let source = cl.binary().bytes(vec![0u8; 1 << 24], None, None);
            let e = refused(handle(&cl, &wr).put(source, Value::Noval, if 0 == nth { flag } else { signal }))?;
            eq(e.code.as_str(), "request_aborted", &e.msg)?;
            let took = slowly.join().map_err(|_| "the listener failed")?;
            check(took < 1 << 24, &format!("{} bytes arrived", took))?;
        }
        Ok(())
    }));

    let (wr, at) = (own.clone(), slow.clone());
    add("a connection that is never made ends at the connect limit", Box::new(move || {
        for on in features() {
            let cl = client_at(&format!("https://{}", at.at), limits(300, 20000), unretried(on));
            let mut forms = vec![cl.binary().bytes("text", None, None)];
            if has("stream") {
                forms.push(cl.binary().stream(std::io::Cursor::new("text"), Some(4), None, None).map_err(|e| e.msg)?);
            }
            for form in forms {
                let made = at.made();
                let e = refused(handle(&cl, &wr).put(form, Value::Noval, BinaryCtrl::default()))?;
                eq(lapse(&e), lapsed("connect", 300), &e.msg)?;
                eq(at.made() - made, 1, &format!("connections with {:?}", on))?;
            }
        }
        Ok(())
    }));

    if has("stream") {
        add("a stream that is interrupted is read on", Box::new(move || {
            struct Interrupted(u8);
            impl Read for Interrupted {
                fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
                    self.0 += 1;
                    match self.0 {
                        2 => (&b"text"[..]).read(buf),
                        1 | 3 => Err(std::io::ErrorKind::Interrupted.into()),
                        _ => Ok(0),
                    }
                }
            }
            for size in [Some(4), None] {
                let net = listen(Vec::new());
                let cl = client(&net, Value::Noval, unretried(&[]));
                let source = cl.binary().stream(Interrupted(0), size, None, None).map_err(|e| e.msg)?;
                handle(&cl, &own).put(source, Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
                eq(net.arrivals()[0].body.clone(), b"text".to_vec(), "the body")?;
            }
            Ok(())
        }));
    }
    out
}

#[test]
fn binary_transport() {
    let _cleanup = Cleanup;
    let found = slots();
    if nothing(&found) || lacking("transport", only_sessions(&found)) {
        return;
    }
    let mut cases = transport_cases(&found);
    cases.extend(limit_cases(&found));
    run_block("transport", cases);
}


// A save() that survives a broken body, against a listener that serves one
// file per version, honours ranges and If-Range, and cuts each answer where
// a case says; and the same loop against the test feature's faults.
const RESUME_SIZE: usize = 70000;
const STALL_IDLE: u64 = 1000;

fn version(v: usize) -> Vec<u8> {
    (0..RESUME_SIZE).map(|i| ((i * 7 + v * 31) & 255) as u8).collect()
}

#[derive(Clone, Default)]
struct Plan {
    cuts: Vec<usize>,
    version: usize,
    weak: bool,
    norange: bool,
    lie: bool,
    retag_after: Option<usize>,
    no_length: bool,
    short_range: usize,
    star_short: Option<usize>,
    nodigest: bool,
}

#[derive(Clone)]
struct ResumeNet {
    base: String,
    plan: Arc<Mutex<Plan>>,
    gets: Arc<Mutex<Vec<Arrived>>>,
}

impl ResumeNet {
    fn set(&self, plan: Plan) {
        *self.plan.lock().unwrap() = Plan { version: 1, ..plan };
    }

    fn gets(&self) -> Vec<Arrived> {
        self.gets.lock().unwrap().clone()
    }
}

fn resume_serve(stream: TcpStream, net: &ResumeNet, media: &str) -> std::io::Result<()> {
    let mut reader = BufReader::new(stream.try_clone()?);
    let req = read_request(&mut reader)?;
    let mut out = stream;
    let (plan, cut) = {
        let mut gets = net.gets.lock().unwrap();
        gets.push(req.clone());
        let mut plan = net.plan.lock().unwrap();
        if plan.retag_after.map_or(false, |n| n < gets.len()) {
            plan.version = 2;
        }
        let cut = if plan.cuts.is_empty() { None } else { Some(plan.cuts.remove(0)) };
        (plan.clone(), cut)
    };
    let body = version(plan.version);
    let tag = format!("{}\"r{}\"", if plan.weak { "W/" } else { "" }, plan.version);
    let h = |k: &str, v: &str| (k.to_string(), v.to_string());
    let mut headers = vec![
        h("content-type", media),
        h("etag", &tag),
        h("accept-ranges", "bytes"),
    ];
    if !plan.nodigest {
        headers.push(h("repr-digest", &sha("sha-256", &body)));
    }
    let range = req.header("range").and_then(|r| {
        let (a, b) = r.strip_prefix("bytes=")?.split_once('-')?;
        let start = a.parse::<usize>().ok()?;
        let end = if b.is_empty() { RESUME_SIZE - 1 } else { b.parse::<usize>().ok()? };
        Some((start, end))
    });
    let honour = range.is_some() && !plan.norange && req.header("if-range").map_or(true, |t| t == tag);
    let star = plan.star_short.is_some() && range.is_some() && (honour || plan.lie);
    let (status, part) = match range {
        Some((start, end)) if honour || plan.lie => {
            let end = end - plan.short_range;
            if star {
                net.plan.lock().unwrap().star_short = None;
            }
            let total = if star { "*".to_string() } else { RESUME_SIZE.to_string() };
            headers.push(h("content-range", &format!("bytes {}-{}/{}", start, end, total)));
            let part = body[start..=end].to_vec();
            ("206 Partial Content", part[..part.len() - plan.star_short.unwrap_or(0)].to_vec())
        }
        _ => ("200 OK", body),
    };
    // ureq reads a close, chunked or not, as the end of a body of no declared
    // length: a stall past the idle limit cuts one instead.
    let sized = !star && !(plan.no_length && "200 OK" == status);
    if sized {
        headers.push(h("content-length", &part.len().to_string()));
    }
    match cut {
        None => respond(&mut out, status, &headers, &part),
        Some(n) => {
            respond(&mut out, status, &headers, &part[..n.min(part.len())])?;
            let wait = if sized { 20 } else { 3 * STALL_IDLE };
            std::thread::sleep(std::time::Duration::from_millis(wait));
            out.shutdown(std::net::Shutdown::Both)
        }
    }
}

fn resume_listener(media: String) -> ResumeNet {
    let listener = TcpListener::bind("127.0.0.1:0").expect("a local listener");
    let net = ResumeNet {
        base: format!("http://{}", listener.local_addr().unwrap()),
        plan: Arc::new(Mutex::new(Plan { version: 1, ..Default::default() })),
        gets: Arc::new(Mutex::new(Vec::new())),
    };
    let served = net.clone();
    std::thread::spawn(move || {
        for stream in listener.incoming().flatten() {
            let (net, media) = (served.clone(), media.clone());
            std::thread::spawn(move || {
                let _ = resume_serve(stream, &net, &media);
            });
        }
    });
    net
}

fn partials(dir: &std::path::Path) -> Vec<String> {
    listing(dir).into_iter().filter(|n| n.ends_with(".part")).collect()
}

fn path_of(dir: &std::path::Path, name: &str) -> String {
    dir.join(name).to_string_lossy().to_string()
}

fn keep() -> Value {
    o(vec![("keepPartial", Value::Bool(true))])
}

type ResumeCase = (String, Box<dyn Fn(&ResumeNet) -> R>);

fn resume_cases(read: &Slot) -> Vec<ResumeCase> {
    let mut out: Vec<ResumeCase> = Vec::new();
    let mut add = |name: &str, run: Box<dyn Fn(&ResumeNet) -> R>| out.push((name.to_string(), run));
    let rc = |net: &ResumeNet, opts: Value| client_at(&net.base, opts, Value::Noval);

    if has("fs") && has("resume") {
        let rd = read.clone();
        add("a cut body is asked again from where it stopped, If-Range on its validator", Box::new(move |net| {
            net.set(Plan { cuts: vec![1000], ..Default::default() });
            let dir = tmpdir();
            let seen: Rc<RefCell<Vec<Progress>>> = Rc::new(RefCell::new(Vec::new()));
            handle(&rc(net, Value::Noval), &rd).save(&path_of(&dir, "r.bin"), Value::Noval, ctrl_progress(seen.clone())).map_err(|e| e.msg)?;
            eq(std::fs::read(dir.join("r.bin")).unwrap(), version(1), "file")?;
            let gets = net.gets();
            eq(gets.len(), 2, "requests")?;
            eq(gets[1].header("range").as_deref(), Some("bytes=1000-69999"), "range")?;
            eq(gets[1].header("if-range").as_deref(), Some("\"r1\""), "if-range")?;
            let last = seen.borrow().last().cloned().ok_or("no progress")?;
            eq((last.count, last.attempt, last.restarted), (RESUME_SIZE as u64, 2, false), "last progress")?;
            eq(partials(&dir), Vec::<String>::new(), "partials")
        }));

        let rd = read.clone();
        add("three cuts at different offsets still make one whole file", Box::new(move |net| {
            net.set(Plan { cuts: vec![500, 20000, 9000], ..Default::default() });
            let dir = tmpdir();
            handle(&rc(net, Value::Noval), &rd).save(&path_of(&dir, "r.bin"), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
            eq(std::fs::read(dir.join("r.bin")).unwrap(), version(1), "file")?;
            let ranges: Vec<Option<String>> = net.gets().iter().skip(1).map(|g| g.header("range")).collect();
            eq(ranges, vec![Some("bytes=500-69999".into()), Some("bytes=20500-69999".into()), Some("bytes=29500-69999".into())], "ranges")
        }));

        let rd = read.clone();
        add("a server that ignores the range restarts the file from zero, and says so", Box::new(move |net| {
            net.set(Plan { cuts: vec![4000], norange: true, ..Default::default() });
            let dir = tmpdir();
            let seen: Rc<RefCell<Vec<Progress>>> = Rc::new(RefCell::new(Vec::new()));
            handle(&rc(net, Value::Noval), &rd).save(&path_of(&dir, "r.bin"), Value::Noval, ctrl_progress(seen.clone())).map_err(|e| e.msg)?;
            eq(std::fs::read(dir.join("r.bin")).unwrap(), version(1), "file")?;
            let last = seen.borrow().last().map(|p| p.restarted);
            eq(last, Some(true), "restarted")
        }));

        let rd = read.clone();
        add("a file that changes between attempts is never joined: it restarts whole", Box::new(move |net| {
            net.set(Plan { cuts: vec![30000], retag_after: Some(1), ..Default::default() });
            let dir = tmpdir();
            handle(&rc(net, Value::Noval), &rd).save(&path_of(&dir, "r.bin"), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
            eq(std::fs::read(dir.join("r.bin")).unwrap(), version(2), "file")?;
            eq(net.gets()[1].header("if-range").as_deref(), Some("\"r1\""), "if-range")
        }));

        let rd = read.clone();
        add("with restart: false a changed file fails binary_changed, and leaves nothing", Box::new(move |net| {
            net.set(Plan { cuts: vec![30000], retag_after: Some(1), ..Default::default() });
            let dir = tmpdir();
            let h = handle(&rc(net, o(vec![("restart", Value::Bool(false))])), &rd);
            eq(code(h.save(&path_of(&dir, "r.bin"), Value::Noval, BinaryCtrl::default())), "binary_changed".into(), "code")?;
            eq(listing(&dir), Vec::<String>::new(), "listing")
        }));

        let rd = read.clone();
        add("a server that answers a resume with another version is refused", Box::new(move |net| {
            net.set(Plan { cuts: vec![30000], retag_after: Some(1), lie: true, ..Default::default() });
            let dir = tmpdir();
            let h = handle(&rc(net, Value::Noval), &rd);
            eq(code(h.save(&path_of(&dir, "r.bin"), Value::Noval, BinaryCtrl::default())), "binary_truncated".into(), "code")?;
            eq(listing(&dir), Vec::<String>::new(), "listing")
        }));

        let rd = read.clone();
        add("a cut body of no declared length takes its length from the resume", Box::new(move |net| {
            net.set(Plan { cuts: vec![1000], no_length: true, ..Default::default() });
            let dir = tmpdir();
            let seen: Rc<RefCell<Vec<Progress>>> = Rc::new(RefCell::new(Vec::new()));
            handle(&rc(net, o(vec![("idle", n(STALL_IDLE))])), &rd).save(&path_of(&dir, "r.bin"), Value::Noval, ctrl_progress(seen.clone())).map_err(|e| e.msg)?;
            eq(std::fs::read(dir.join("r.bin")).unwrap(), version(1), "file")?;
            eq(net.gets()[1].header("range").as_deref(), Some("bytes=1000-"), "range")?;
            let last = seen.borrow().last().cloned().ok_or("no progress")?;
            eq(last.total, Some(RESUME_SIZE as u64), "last progress total")
        }));

        let rd = read.clone();
        add("a resume of no declared length that stops short of the file is refused", Box::new(move |net| {
            net.set(Plan { cuts: vec![1000], no_length: true, short_range: 100, nodigest: true, ..Default::default() });
            let dir = tmpdir();
            let h = handle(&rc(net, o(vec![("idle", n(STALL_IDLE))])), &rd);
            eq(code(h.save(&path_of(&dir, "r.bin"), Value::Noval, BinaryCtrl::default())), "binary_truncated".into(), "code")?;
            eq(listing(&dir), Vec::<String>::new(), "listing")
        }));

        let rd = read.clone();
        add("a resume of unknown total is held to its own range, and asked again", Box::new(move |net| {
            net.set(Plan { cuts: vec![1000], no_length: true, star_short: Some(2000), nodigest: true, ..Default::default() });
            let dir = tmpdir();
            handle(&rc(net, o(vec![("idle", n(STALL_IDLE))])), &rd).save(&path_of(&dir, "r.bin"), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
            eq(std::fs::read(dir.join("r.bin")).unwrap(), version(1), "file")?;
            let ranges: Vec<Option<String>> = net.gets().iter().skip(1).map(|g| g.header("range")).collect();
            let closed = format!("bytes={}-{}", RESUME_SIZE - 2000, RESUME_SIZE - 1);
            eq(ranges, vec![Some("bytes=1000-".into()), Some(closed)], "ranges")
        }));

        let rd = read.clone();
        add("a weak validator means no resume: one request, and the failure is final", Box::new(move |net| {
            net.set(Plan { cuts: vec![1000], weak: true, ..Default::default() });
            let dir = tmpdir();
            let h = handle(&rc(net, Value::Noval), &rd);
            refused(h.save(&path_of(&dir, "r.bin"), keep(), BinaryCtrl::default()))?;
            eq(net.gets().len(), 1, "requests")?;
            eq(listing(&dir), Vec::<String>::new(), "listing")?;
            eq(h.token().map_err(|e| e.msg)?, None, "token")
        }));

        let rd = read.clone();
        add("the attempts option bounds the loop", Box::new(move |net| {
            net.set(Plan { cuts: vec![100, 100, 100, 100], ..Default::default() });
            let dir = tmpdir();
            let h = handle(&rc(net, o(vec![("attempts", n(3))])), &rd);
            refused(h.save(&path_of(&dir, "r.bin"), Value::Noval, BinaryCtrl::default()))?;
            eq(net.gets().len(), 3, "requests")?;
            eq(listing(&dir), Vec::<String>::new(), "listing")
        }));

        if has("digest") {
            let rd = read.clone();
            add("the digest is verified over the whole resumed file", Box::new(move |net| {
                net.set(Plan { cuts: vec![33333], ..Default::default() });
                let h = handle(&rc(net, Value::Noval), &rd);
                h.save(&path_of(&tmpdir(), "r.bin"), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
                let want = DigestInfo { algorithm: "sha-256".into(), verified: true, reason: None };
                eq(h.info().and_then(|i| i.digest), Some(want), "digest")
            }));
        }

        let rd = read.clone();
        add("a kept partial resumes in another client from its token", Box::new(move |net| {
            net.set(Plan { cuts: vec![5000], ..Default::default() });
            let dir = tmpdir();
            let file = path_of(&dir, "r.bin");
            let first = handle(&rc(net, o(vec![("attempts", n(1))])), &rd);
            refused(first.save(&file, keep(), BinaryCtrl::default()))?;
            let token = first.token().map_err(|e| e.msg)?.ok_or("no token")?;
            eq((token.offset, token.size, token.etag.as_str()), (5000, RESUME_SIZE as u64, "\"r1\""), "token")?;
            check(!token.to_json().contains(&dir.to_string_lossy().to_string()), "the token names a path")?;
            eq(partials(&dir).len(), 1, "partials")?;

            let other = handle(&rc(net, Value::Noval), &rd);
            let bad = [
                ResumeToken { slot: "other".into(), ..token.clone() },
                ResumeToken { offset: 4000, ..token.clone() },
                ResumeToken { etag: "W/\"r1\"".into(), ..token.clone() },
                ResumeToken { part: "../x.part".into(), ..token.clone() },
            ];
            for t in bad.iter() {
                eq(code(other.save_resume(&file, t, Value::Noval, BinaryCtrl::default())), "binary_resume_invalid".into(), &format!("{:?}", t))?;
            }
            eq(net.gets().len(), 1, "no request for a bad token")?;
            other.save_resume(&file, &token, Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
            eq(std::fs::read(&file).unwrap(), version(1), "file")?;
            let gets = net.gets();
            eq(gets[1].header("range").as_deref(), Some("bytes=5000-69999"), "range")?;
            eq(gets[1].header("if-range").as_deref(), Some("\"r1\""), "if-range")?;
            eq(partials(&dir), Vec::<String>::new(), "partials")
        }));

        let rd = read.clone();
        add("a token read back from its JSON is the token", Box::new(move |net| {
            net.set(Plan { cuts: vec![5000], ..Default::default() });
            let dir = tmpdir();
            let h = handle(&rc(net, o(vec![("attempts", n(1))])), &rd);
            refused(h.save(&path_of(&dir, "r.bin"), keep(), BinaryCtrl::default()))?;
            let token = h.token().map_err(|e| e.msg)?.ok_or("no token")?;
            eq(ResumeToken::from_json(&token.to_json()).map_err(|e| e.msg)?, token, "round trip")?;
            eq(code(ResumeToken::from_json("{\"offset\":1}")), "binary_resume_invalid".into(), "no marker")
        }));

        if has("stream") {
            let rd = read.clone();
            add("stream() is not resumed: a cut stream fails once", Box::new(move |net| {
                net.set(Plan { cuts: vec![1000], ..Default::default() });
                let mut reader = handle(&rc(net, Value::Noval), &rd).stream(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
                let mut all = Vec::new();
                check(reader.read_to_end(&mut all).is_err(), "the cut stream read whole")?;
                eq(net.gets().len(), 1, "requests")
            }));
        }
    } else if has("fs") {
        let rd = read.clone();
        add("without the resume plugin a cut save fails once, and a token is refused", Box::new(move |net| {
            net.set(Plan { cuts: vec![1000], ..Default::default() });
            let dir = tmpdir();
            let h = handle(&rc(net, Value::Noval), &rd);
            refused(h.save(&path_of(&dir, "r.bin"), keep(), BinaryCtrl::default()))?;
            eq(net.gets().len(), 1, "requests")?;
            eq(listing(&dir), Vec::<String>::new(), "listing")?;
            let e = refused(h.save_resume(&path_of(&dir, "r.bin"), &ResumeToken::default(), Value::Noval, BinaryCtrl::default()))?;
            eq(e.code.as_str(), "binary_feature_inactive", "code")?;
            check(e.msg.contains("resume plugin"), &e.msg)
        }));
    }

    // The same loop against the store and its simulated faults: no socket.
    if has("fs") && has("resume") {
        let offline = |rd: &Slot, net: Value| {
            let media = get_str(&getp(&rd.point, "response"), "media").unwrap_or("application/octet-stream".into());
            let data = Value::list(version(3).into_iter().map(|b| Value::Num(b as f64)).collect());
            let key = if rd.slot.is_empty() { "$body" } else { rd.slot.as_str() };
            let seed = jo(vec![("data", data), ("type", Value::str(media))]);
            let testopts = jo(vec![
                ("entity", jo(vec![(rd.entity.as_str(), jo(vec![("p1", params(&rd.point))]))])),
                ("binary", jo(vec![(rd.entity.as_str(), jo(vec![("p1", jo(vec![(key, seed)]))]))])),
                ("net", net),
            ]);
            RUSTCRATE::test_sdk(testopts, common::at_path(&jo(vec![("feature", jo(vec![("binary", jo(vec![("active", Value::Bool(true))]))]))])))
        };
        let offline = Rc::new(offline);

        let (rd, off) = (read.clone(), offline.clone());
        add("offline: a cut in the store's answer is resumed to the whole file", Box::new(move |_| {
            let net = o(vec![("body", o(vec![("cut", o(vec![("after", n(12345)), ("times", n(2))]))]))]);
            let h = handle(&off(&rd, net), &rd);
            let dir = tmpdir();
            h.save(&path_of(&dir, "r.bin"), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
            eq(std::fs::read(dir.join("r.bin")).unwrap(), version(3), "file")?;
            if has("digest") {
                eq(h.info().and_then(|i| i.digest).map(|d| d.verified), Some(true), "verified")?;
            }
            Ok(())
        }));

        if has("digest") {
            let (rd, off) = (read.clone(), offline.clone());
            add("offline: a corrupt byte fails the digest, and nothing is kept", Box::new(move |_| {
                let net = o(vec![("body", o(vec![("corrupt", o(vec![("at", n(777))]))]))]);
                let h = handle(&off(&rd, net), &rd);
                let dir = tmpdir();
                eq(code(h.save(&path_of(&dir, "r.bin"), keep(), BinaryCtrl::default())), "binary_digest_mismatch".into(), "code")?;
                eq(listing(&dir), Vec::<String>::new(), "listing")
            }));
        }

        let (rd, off) = (read.clone(), offline.clone());
        add("offline: a stall shorter than the idle limit is waited through", Box::new(move |_| {
            let slept: Rc<RefCell<Vec<f64>>> = Rc::new(RefCell::new(Vec::new()));
            let keepms = slept.clone();
            let sleep = RUSTCRATE::core::helpers::vfn(move |ms| {
                if let Value::Num(v) = ms {
                    keepms.borrow_mut().push(*v);
                }
                Value::Noval
            });
            let net = o(vec![("sleep", sleep), ("body", o(vec![("stall", o(vec![("after", n(100)), ("ms", n(5))]))]))]);
            let h = handle(&off(&rd, net), &rd);
            let dir = tmpdir();
            h.save(&path_of(&dir, "r.bin"), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
            eq(std::fs::read(dir.join("r.bin")).unwrap(), version(3), "file")?;
            let slept = slept.borrow().clone();
            eq(slept, vec![5.0], "slept")
        }));
    }
    out
}

#[test]
fn binary_resume() {
    let _cleanup = Cleanup;
    let found = slots();
    if nothing(&found) || lacking("resume", no_read(&found)) {
        return;
    }
    let Some(read) = found.read.first().cloned() else { return };
    let media = get_str(&getp(&read.point, "response"), "media").unwrap_or("application/octet-stream".into());
    let net = resume_listener(media);
    let cases = resume_cases(&read);
    assert!(!cases.is_empty() || !has("fs"), "no resume case was built");
    let mut failed = 0;
    for (name, run) in &cases {
        *net.gets.lock().unwrap() = Vec::new();
        net.set(Plan::default());
        match catch_unwind(AssertUnwindSafe(|| run(&net))) {
            Ok(Ok(())) => println!("binary: ok {}", name),
            Ok(Err(why)) => {
                failed += 1;
                println!("binary: FAILED {}: {}", name, why);
            }
            Err(_) => {
                failed += 1;
                println!("binary: FAILED {}: panicked", name);
            }
        }
    }
    println!("binary: resume ran {} case(s), {} failed", cases.len(), failed);
    assert_eq!(0, failed, "resume cases failed");
}


// The resume rules H24, H25, H26, H40 and H41, against a script whose first
// answer breaks at a byte and whose later answers are the rest of one file.
const RSIZE: usize = 20000;

fn rfull() -> Vec<u8> {
    (0..RSIZE).map(|i| ((i * 11 + 17) & 255) as u8).collect()
}

// A body that ends in a failure where the network would cut it.
struct Broken(std::io::Cursor<Vec<u8>>);

impl Read for Broken {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        match self.0.read(buf)? {
            0 => Err(std::io::Error::other("cut")),
            k => Ok(k),
        }
    }
}

// A body whose every read is its script's next answer: bytes, none at the
// end, or a failure.
struct Steps(Box<dyn FnMut(usize) -> std::io::Result<Vec<u8>>>, usize);

impl Read for Steps {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        self.1 += 1;
        let piece = (self.0)(self.1)?;
        buf[..piece.len()].copy_from_slice(&piece);
        Ok(piece.len())
    }
}

// A body that counts each time it is let go.
struct Held(Streamed, Rc<std::cell::Cell<usize>>);

impl Read for Held {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        self.0.read(buf)
    }
}

impl Drop for Held {
    fn drop(&mut self) {
        self.1.set(self.1.get() + 1);
    }
}

type Reply = (Value, Option<Streamed>);

// An answer whose body, its own or the one given, counts its releases.
fn held(reply: Reply, released: &Rc<std::cell::Cell<usize>>, body: Option<Streamed>) -> Reply {
    let (value, own) = reply;
    (value, body.or(own).map(|b| Box::new(Held(b, released.clone())) as Streamed))
}

#[derive(Clone)]
struct Kit {
    media: String,
}

struct Kept {
    dir: std::path::PathBuf,
    file: String,
    err: ProjectNameError,
    token: ResumeToken,
    part: std::path::PathBuf,
}

impl Kept {
    fn bytes(&self) -> Vec<u8> {
        std::fs::read(&self.part).unwrap_or_default()
    }

    fn placed(&self) -> bool {
        std::path::Path::new(&self.file).exists()
    }
}

impl Kit {
    fn reply(&self, status: u16, over: Vec<(&str, Option<String>)>, body: Streamed) -> Reply {
        let mut headers: Vec<(String, String)> = vec![("content-type".into(), self.media.clone())];
        for (k, v) in over {
            headers.retain(|(name, _)| name != k);
            if let Some(v) = v {
                headers.push((k.to_string(), v));
            }
        }
        let refs: Vec<(&str, &str)> = headers.iter().map(|(k, v)| (k.as_str(), v.as_str())).collect();
        (answer(status, &refs, None), Some(body))
    }

    fn cut(&self, at: usize, extra: Vec<(&str, Option<String>)>) -> Reply {
        let mut over = vec![("etag", Some("\"k1\"".to_string())), ("content-length", Some(RSIZE.to_string()))];
        over.extend(extra);
        self.reply(200, over, Box::new(Broken(std::io::Cursor::new(rfull()[..at].to_vec()))))
    }

    // A 206 for the rest of the file from `first`, each header overridable,
    // or left out where given as None.
    fn rest(&self, first: usize, extra: Vec<(&str, Option<String>)>, body: Option<Vec<u8>>) -> Reply {
        let mut over = vec![
            ("etag", Some("\"k1\"".to_string())),
            ("content-range", Some(format!("bytes {}-{}/{}", first, RSIZE - 1, RSIZE))),
            ("content-length", Some((RSIZE - first).to_string())),
        ];
        over.extend(extra);
        let body = body.unwrap_or_else(|| rfull()[first..].to_vec());
        self.reply(206, over, Box::new(std::io::Cursor::new(body)))
    }

    fn whole(&self, etag: &str) -> Reply {
        let over = vec![("etag", Some(etag.to_string())), ("content-length", Some(RSIZE.to_string()))];
        self.reply(200, over, Box::new(std::io::Cursor::new(rfull())))
    }

    // The whole file, with a strong validator, a quarter at a time.
    fn quarters(&self) -> Reply {
        let over = vec![("etag", Some("\"k1\"".to_string())), ("content-length", Some(RSIZE.to_string()))];
        let size = RSIZE / 4;
        let body = Steps(Box::new(move |k| Ok(if k <= 4 { rfull()[(k - 1) * size..k * size].to_vec() } else { Vec::new() })), 0);
        self.reply(200, over, Box::new(body))
    }

    // A save broken at `at` bytes that kept its partial.
    fn kept(&self, rd: &Slot, at: usize) -> Result<Kept, String> {
        let dir = tmpdir();
        let file = path_of(&dir, "k.bin");
        let kit = self.clone();
        let (cl, _) = streamed_via(o(vec![("attempts", n(1))]), move |_, _, _| kit.cut(at, vec![]));
        let h = handle(&cl, rd);
        let err = refused(h.save(&file, keep(), BinaryCtrl::default()))?;
        let token = h.token().map_err(|e| e.msg)?.ok_or("no token was kept")?;
        let part = dir.join(&token.part);
        Ok(Kept { dir, file, err, token, part })
    }
}

// The fs plugin's file calls replaced for one case, the platform's put back
// however it ends.
struct Faulted(Option<Rc<FileWrite>>, Option<Rc<FileTruncate>>);

impl Faulted {
    fn new(write: Option<Rc<FileWrite>>, truncate: Option<Rc<FileTruncate>>) -> Faulted {
        Faulted(write.map(|w| FILE_WRITE.with(|c| c.replace(w))), truncate.map(|t| FILE_TRUNCATE.with(|c| c.replace(t))))
    }
}

impl Drop for Faulted {
    fn drop(&mut self) {
        if let Some(w) = self.0.take() {
            FILE_WRITE.with(|c| *c.borrow_mut() = w);
        }
        if let Some(t) = self.1.take() {
            FILE_TRUNCATE.with(|c| *c.borrow_mut() = t);
        }
    }
}

// A disk that fills: the first write passes, the second writes half of what
// it is given, and every one after fails.
fn filling() -> Rc<FileWrite> {
    let calls = Rc::new(std::cell::Cell::new(0usize));
    Rc::new(move |file: &mut dyn Write, buf: &[u8]| {
        calls.set(calls.get() + 1);
        match calls.get() {
            1 => file.write(buf),
            2 => file.write(&buf[..buf.len() / 2]),
            _ => Err(std::io::ErrorKind::StorageFull.into()),
        }
    })
}

// A truncation that always fails, and how often it was asked.
fn stuck() -> (Rc<FileTruncate>, Rc<std::cell::Cell<usize>>) {
    let calls = Rc::new(std::cell::Cell::new(0usize));
    let seen = calls.clone();
    let call = move |_: &dyn Fn(u64) -> std::io::Result<()>, _: u64| -> std::io::Result<()> {
        seen.set(seen.get() + 1);
        Err(std::io::Error::other("i/o error"))
    };
    (Rc::new(call), calls)
}

fn resume_hardening_cases(read: &Slot) -> Vec<(String, Box<dyn Fn() -> R>)> {
    let mut out: Vec<(String, Box<dyn Fn() -> R>)> = Vec::new();
    let mut add = |name: &str, run: Box<dyn Fn() -> R>| out.push((name.to_string(), run));
    let kit = Kit { media: get_str(&getp(&read.point, "response"), "media").unwrap_or("application/octet-stream".into()) };
    let s = |v: &str| Some(v.to_string());

    let (rd, k0) = (read.clone(), kit.clone());
    add("H24: a token resume takes a 206 only as its continuation; the partial is left as it was", Box::new(move || {
        let k = k0.kept(&rd, 5000)?;
        eq(k.err.code.as_str(), "binary_truncated", "the first save")?;
        let before = k.bytes();
        let others: Vec<(&str, Vec<(&str, Option<String>)>, usize)> = vec![
            ("no etag", vec![("etag", None)], 5000),
            ("a weak etag", vec![("etag", s("W/\"k1\""))], 5000),
            ("another etag", vec![("etag", s("\"k2\""))], 5000),
            ("another first byte", vec![], 4000),
            ("another total", vec![("content-range", s("bytes 5000-19999/30000"))], 5000),
            ("no total", vec![("content-range", s("bytes 5000-19999/*"))], 5000),
        ];
        for (name, over, first) in others {
            let kit = k0.clone();
            let (cl, _) = streamed_via(Value::Noval, move |_, _, _| kit.rest(first, over.clone(), None));
            let e = refused(handle(&cl, &rd).save_resume(&k.file, &k.token, Value::Noval, BinaryCtrl::default()))?;
            eq(e.code.as_str(), "binary_resume_invalid", name)?;
            eq(k.bytes() == before, true, name)?;
            check(!k.placed(), name)?;
        }
        let kit = k0.clone();
        let (cl, _) = streamed_via(o(vec![("restart", Value::Bool(false))]), move |_, _, _| kit.whole("\"k2\""));
        eq(code(handle(&cl, &rd).save_resume(&k.file, &k.token, Value::Noval, BinaryCtrl::default())), "binary_changed".into(), "a changed file")?;
        eq(k.bytes() == before, true, "a changed file")?;
        let mut elsewhere = k.token.clone();
        elsewhere.matched.insert("other".into(), "p2".into());
        let kit = k0.clone();
        let (cl, calls) = streamed_via(Value::Noval, move |_, _, _| kit.rest(5000, vec![], None));
        eq(code(handle(&cl, &rd).save_resume(&k.file, &elsewhere, Value::Noval, BinaryCtrl::default())), "binary_resume_invalid".into(), "another record")?;
        eq(calls.borrow().len(), 0, "requests for another record")?;
        let kit = k0.clone();
        let (cl, _) = streamed_via(Value::Noval, move |_, _, _| kit.rest(5000, vec![("content-digest", Some(sha("sha-256", &rfull()[5000..])))], None));
        let h = handle(&cl, &rd);
        h.save_resume(&k.file, &k.token, Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
        eq(std::fs::read(&k.file).unwrap() == rfull(), true, "the whole file")?;
        check(h.info().and_then(|i| i.digest).map_or(true, |d| !d.verified), "a digest of the part verified the file")?;
        eq(partials(&k.dir), Vec::<String>::new(), "partials")
    }));

    let (rd, k0) = (read.clone(), kit.clone());
    add("H24: a continuation that sends more than it declared, or starts elsewhere, is final", Box::new(move || {
        let k = k0.kept(&rd, 5000)?;
        let kit = k0.clone();
        let more = [rfull()[5000..].to_vec(), vec![0u8; 100]].concat();
        let (cl, calls) = streamed_via(Value::Noval, move |_, _, _| kit.rest(5000, vec![], Some(more.clone())));
        eq(code(handle(&cl, &rd).save_resume(&k.file, &k.token, Value::Noval, BinaryCtrl::default())), "binary_truncated".into(), "more")?;
        eq(calls.borrow().len(), 1, "requests")?;
        check(!k.placed(), "placed")?;
        let dir = tmpdir();
        let kit = k0.clone();
        let (cl, calls) = streamed_via(Value::Noval, move |_, _, n| if 1 == n { kit.cut(5000, vec![]) } else { kit.rest(6000, vec![], None) });
        eq(code(handle(&cl, &rd).save(&path_of(&dir, "g.bin"), Value::Noval, BinaryCtrl::default())), "binary_truncated".into(), "elsewhere")?;
        eq(calls.borrow().len(), 2, "requests")?;
        eq(listing(&dir), Vec::<String>::new(), "listing")
    }));

    let (rd, k0) = (read.clone(), kit.clone());
    add("H40: a continuation is checked as the first answer is: its media type and its coding", Box::new(move || {
        let wrongs: Vec<(&str, Vec<(&str, Option<String>)>)> = vec![
            ("another media type", vec![("content-type", s("text/html"))]),
            ("a coded answer", vec![("content-encoding", s("gzip"))]),
        ];
        for (name, over) in wrongs {
            let dir = tmpdir();
            let (kit, ov) = (k0.clone(), over.clone());
            let (cl, calls) = streamed_via(Value::Noval, move |_, _, n| if 1 == n { kit.cut(5000, vec![]) } else { kit.rest(5000, ov.clone(), None) });
            let e = refused(handle(&cl, &rd).save(&path_of(&dir, "g.bin"), keep(), BinaryCtrl::default()))?;
            eq(e.code.as_str(), "binary_type_unexpected", name)?;
            eq(calls.borrow().len(), 2, name)?;
            check(!dir.join("g.bin").exists(), name)?;
            let part = e.resume.as_ref().map(|t| t.part.clone()).ok_or("no token on the error")?;
            eq(std::fs::read(dir.join(part)).unwrap_or_default() == rfull()[..5000].to_vec(), true, "the continuation was written")?;

            let bare = tmpdir();
            let (kit, ov) = (k0.clone(), over.clone());
            let (cl, _) = streamed_via(Value::Noval, move |_, _, n| if 1 == n { kit.cut(5000, vec![]) } else { kit.rest(5000, ov.clone(), None) });
            eq(code(handle(&cl, &rd).save(&path_of(&bare, "g.bin"), Value::Noval, BinaryCtrl::default())), "binary_type_unexpected".into(), name)?;
            eq(listing(&bare), Vec::<String>::new(), name)?;

            let k = k0.kept(&rd, 5000)?;
            let before = k.bytes();
            let (kit, ov) = (k0.clone(), over.clone());
            let (cl, _) = streamed_via(Value::Noval, move |_, _, _| kit.rest(5000, ov.clone(), None));
            eq(code(handle(&cl, &rd).save_resume(&k.file, &k.token, Value::Noval, BinaryCtrl::default())), "binary_type_unexpected".into(), name)?;
            eq(k.bytes() == before, true, name)?;
            check(!k.placed(), name)?;
        }
        Ok(())
    }));

    if has("digest") {
        let (rd, k0) = (read.clone(), kit.clone());
        add("H41: a digest on a resumed download is verified, or it does not count", Box::new(move || {
            let part = |alg: &str| sha(alg, &rfull()[5000..]);
            let wrong = sha("sha-256", b"another file");
            let resumed = |over: Vec<(&'static str, Option<String>)>, opts: Value| -> Result<(Kept, Box<dyn Handle>, Option<ProjectNameError>, Vec<u8>), String> {
                let k = k0.kept(&rd, 5000)?;
                let before = k.bytes();
                let kit = k0.clone();
                let (cl, _) = streamed_via(opts, move |_, _, _| kit.rest(5000, over.clone(), None));
                let h = handle(&cl, &rd);
                let e = h.save_resume(&k.file, &k.token, Value::Noval, BinaryCtrl::default()).err();
                Ok((k, h, e, before))
            };
            let require = || o(vec![("digest", o(vec![("required", Value::Bool(true))]))]);

            let (k, _, e, _) = resumed(vec![("content-digest", Some(wrong.clone()))], Value::Noval)?;
            eq(e.map(|e| e.code), Some("binary_digest_mismatch".into()), "a wrong digest of the part passed")?;
            check(!k.placed(), "placed")?;

            let (k, _, e, before) = resumed(vec![("content-digest", Some(part("sha-256")))], require())?;
            eq(e.map(|e| e.code), Some("binary_digest_required".into()), "a digest of the part stood for the file")?;
            check(!k.placed(), "placed")?;
            eq(k.bytes() == before, true, "the partial as it was")?;

            let (_, h, e, _) = resumed(vec![("content-digest", Some(part("sha-256")))], Value::Noval)?;
            eq(e.map(|e| e.msg), None, "the part's digest")?;
            check(h.info().and_then(|i| i.digest).map_or(true, |d| !d.verified), "a digest of the part verified the file")?;

            for alg in ["sha-256", "sha-512"] {
                let (k, h, e, _) = resumed(vec![("repr-digest", Some(sha(alg, &rfull())))], require())?;
                eq(e.map(|e| e.msg), None, alg)?;
                eq(std::fs::read(&k.file).unwrap_or_default() == rfull(), true, alg)?;
                let want = DigestInfo { algorithm: alg.into(), verified: true, reason: None };
                eq(h.info().and_then(|i| i.digest), Some(want), alg)?;
            }

            let (k, _, e, _) = resumed(vec![("repr-digest", Some(wrong.clone()))], Value::Noval)?;
            eq(e.map(|e| e.code), Some("binary_digest_mismatch".into()), "a wrong whole digest")?;
            check(!k.placed(), "placed")?;

            let dir = tmpdir();
            let (kit, w) = (k0.clone(), wrong.clone());
            let (cl, _) = streamed_via(Value::Noval, move |_, _, n| if 1 == n { kit.cut(5000, vec![]) } else {
                kit.rest(5000, vec![("content-digest", Some(w.clone()))], None)
            });
            eq(code(handle(&cl, &rd).save(&path_of(&dir, "g.bin"), Value::Noval, BinaryCtrl::default())), "binary_digest_mismatch".into(), "a continuation's wrong digest passed")?;
            eq(listing(&dir), Vec::<String>::new(), "listing")?;
            let kit = k0.clone();
            let (cl, _) = streamed_via(Value::Noval, move |_, _, n| if 1 == n {
                kit.cut(5000, vec![("repr-digest", Some(sha("sha-256", &rfull())))])
            } else {
                kit.rest(5000, vec![("content-digest", Some(sha("sha-256", &rfull()[5000..])))], None)
            });
            let h = handle(&cl, &rd);
            h.save(&path_of(&dir, "g.bin"), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
            eq(std::fs::read(dir.join("g.bin")).unwrap_or_default() == rfull(), true, "the whole file")?;
            eq(h.info().and_then(|i| i.digest).map(|d| d.verified), Some(true), "verified")
        }));
    }

    let (rd, k0) = (read.clone(), kit.clone());
    add("H25: a kept partial that is a link, has another name, or other content is refused", Box::new(move || {
        let k = k0.kept(&rd, 5000)?;
        check(!k.token.sha256.is_empty(), "the token binds no content")?;
        let before = k.bytes();
        let victim = tmpdir().join("victim.bin");
        let resume = |file: &str, token: &ResumeToken| -> Result<String, String> {
            let kit = k0.clone();
            let (cl, calls) = streamed_via(Value::Noval, move |_, _, _| kit.rest(5000, vec![], None));
            let e = refused(handle(&cl, &rd).save_resume(file, token, Value::Noval, BinaryCtrl::default()))?;
            eq(calls.borrow().len(), 0, "requests")?;
            Ok(e.code)
        };
        let invalid = "binary_resume_invalid".to_string();

        std::fs::write(&victim, &before).unwrap();
        let away = k.part.with_extension("away");
        std::fs::rename(&k.part, &away).unwrap();
        #[cfg(unix)]
        let linked = std::os::unix::fs::symlink(&victim, &k.part).is_ok();
        #[cfg(not(unix))]
        let linked = false;
        if linked {
            eq(resume(&k.file, &k.token)?, invalid.clone(), "a link")?;
            eq(std::fs::read(&victim).unwrap() == before, true, "the victim")?;
            std::fs::remove_file(&k.part).unwrap();
        } else {
            println!("binary: H25: no symbolic link here, the link half is not run");
        }
        std::fs::rename(&away, &k.part).unwrap();

        // The SDK sees a link count only where std reports one.
        let link_counted = cfg!(unix);
        let hard = victim.with_extension("hard");
        if !link_counted {
            println!("binary: H25: no link count here, the second-name half is not run");
        } else if std::fs::hard_link(&k.part, &hard).is_ok() {
            eq(resume(&k.file, &k.token)?, invalid.clone(), "a second link")?;
            std::fs::remove_file(&hard).unwrap();
        } else {
            println!("binary: H25: no hard link here, the second-name half is not run");
        }

        let mut other = before.clone();
        other[100] ^= 0xff;
        std::fs::write(&k.part, &other).unwrap();
        eq(resume(&k.file, &k.token)?, invalid.clone(), "other content")?;
        eq(k.bytes() == other, true, "the partial as it was")?;
        std::fs::write(&k.part, &before).unwrap();

        eq(resume(&path_of(&k.dir, "z.bin"), &k.token)?, invalid.clone(), "another destination")?;
        eq(resume(&path_of(&k.dir, "k"), &k.token)?, invalid.clone(), "a destination it prefixes")?;
        eq(resume(&k.file, &ResumeToken { sha256: String::new(), ..k.token.clone() })?, invalid.clone(), "no hash")?;
        eq(k.bytes() == before, true, "the partial")?;
        check(!k.placed(), "placed")
    }));

    #[cfg(unix)]
    {
        let (rd, k0) = (read.clone(), kit.clone());
        add("H25: a partial swapped for a link while it is written is never moved into place", Box::new(move || {
            let k = k0.kept(&rd, 5000)?;
            let victim = tmpdir().join("victim.bin");
            std::fs::write(&victim, "VICTIM").unwrap();
            let swapped = Rc::new(std::cell::Cell::new(false));
            let (flag, part, target) = (swapped.clone(), k.part.clone(), victim.clone());
            let ctrl = BinaryCtrl {
                progress: Some(Rc::new(move |_p: &Progress| {
                    if flag.get() {
                        return;
                    }
                    flag.set(true);
                    let _ = std::fs::rename(&part, part.with_extension("away"));
                    let _ = std::os::unix::fs::symlink(&target, &part);
                })),
                ..Default::default()
            };
            let kit = k0.clone();
            let (cl, _) = streamed_via(Value::Noval, move |_, _, _| kit.rest(5000, vec![], None));
            let e = refused(handle(&cl, &rd).save_resume(&k.file, &k.token, Value::Noval, ctrl))?;
            check(swapped.get(), "no progress was reported")?;
            eq(e.code.as_str(), "binary_resume_invalid", "code")?;
            eq(std::fs::read_to_string(&victim).unwrap(), "VICTIM".to_string(), "the victim")?;
            check(!k.placed(), "the destination was written")
        }));
    }

    let (rd, k0) = (read.clone(), kit.clone());
    add("H26: a failed save's token is on its error, and a later save of the slot keeps it", Box::new(move || {
        let dir = tmpdir();
        let kit = k0.clone();
        let (cl, _) = streamed_via(o(vec![("attempts", n(1))]), move |_, def, n| {
            if 1 == n {
                kit.cut(7000, vec![])
            } else if !getp(&getp(def, "headers"), "range").is_nullish() {
                kit.rest(7000, vec![], None)
            } else {
                kit.whole("\"k1\"")
            }
        });
        let h = handle(&cl, &rd);
        let e = refused(h.save(&path_of(&dir, "a.bin"), keep(), BinaryCtrl::default()))?;
        let token = e.resume.clone().ok_or("no token on the error")?;
        eq(token.offset, 7000, "offset")?;
        check(!e.to_json().contains(&dir.to_string_lossy().to_string()), "the error names a path")?;
        check(e.to_json().contains("\"resume\""), "the error does not show its token")?;
        // The error masks a credential that the token's match holds.
        let kept = h.token().map_err(|e| e.msg)?.ok_or("no token")?;
        eq(ResumeToken { matched: kept.matched.clone(), ..token.clone() }, kept.clone(), "token")?;
        h.save(&path_of(&dir, "b.bin"), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
        eq(h.token().map_err(|e| e.msg)?, Some(kept), "kept by a later save")?;
        h.save_resume(&path_of(&dir, "a.bin"), &token, Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
        eq(std::fs::read(dir.join("a.bin")).unwrap_or_default() == rfull(), true, "the whole file")?;
        eq(h.token().map_err(|e| e.msg)?, None, "token after the resume")?;
        eq(listing(&dir), vec!["a.bin".to_string(), "b.bin".to_string()], "listing")
    }));

    let (rd, k0) = (read.clone(), kit.clone());
    add("a link that a token's match holds is masked on the error, and the token still resumes", Box::new(move || {
        let kit = k0.clone();
        let (cl, _) = streamed_via(o(vec![("attempts", n(1))]), move |_, _, n| {
            if 1 == n { kit.cut(7000, vec![]) } else { kit.rest(7000, vec![], None) }
        });
        let config = make_config();
        setp(&getpath(&["entity", &rd.entity], &config), "links", ja(vec![Value::str("at")]));
        *cl.get_root_ctx().config.borrow_mut() = config;
        let matched = held_by(&rd);
        setp(&matched, "at", Value::str("https://files.test/a?sig=1"));
        let h = (ent_with(&cl, &rd, matched).handle.expect("an entity with a binary slot"))(&rd.slot);
        let file = path_of(&tmpdir(), "a.bin");
        let token = refused(h.save(&file, keep(), BinaryCtrl::default()))?.resume.ok_or("no token on the error")?;
        eq(token.matched.get("at").map(String::as_str), Some("[redacted]"), "the link in the token's match")?;
        h.save_resume(&file, &token, Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
        eq(std::fs::read(&file).unwrap_or_default() == rfull(), true, "the whole file")
    }));

    let (rd, k0) = (read.clone(), kit.clone());
    add("H44: a write that fails partway through a chunk keeps the partial its token resumes", Box::new(move || {
        let dir = tmpdir();
        let file = path_of(&dir, "w.bin");
        let kit = k0.clone();
        let (cl, calls) = streamed_via(Value::Noval, move |_, _, _| kit.quarters());
        let disk = Faulted::new(Some(filling()), None);
        let e = refused(handle(&cl, &rd).save(&file, keep(), BinaryCtrl::default()));
        drop(disk);
        let e = e?;
        eq(e.code.as_str(), "binary_path_refused", &e.msg)?;
        eq(calls.borrow().len(), 1, "requests")?;
        let token = e.resume.clone().filter(|t| 0 < t.offset).ok_or("the error carries no token")?;
        let held = std::fs::metadata(dir.join(&token.part)).map_err(|_| "the token's partial is gone")?.len();
        check(held == token.offset, &format!("the partial holds {} bytes, its token {}", held, token.offset))?;
        let (kit, at) = (k0.clone(), token.offset as usize);
        let (cl, _) = streamed_via(Value::Noval, move |_, _, _| kit.rest(at, vec![], None));
        handle(&cl, &rd).save_resume(&file, &token, Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
        check(std::fs::read(&file).unwrap_or_default() == rfull(), "the file is not the source")?;
        eq(partials(&dir), Vec::<String>::new(), "partials")
    }));

    let (rd, k0) = (read.clone(), kit.clone());
    add("H44: a partial that cannot be rolled back is not kept", Box::new(move || {
        let dir = tmpdir();
        let file = path_of(&dir, "w.bin");
        let kit = k0.clone();
        let (cl, _) = streamed_via(Value::Noval, move |_, _, _| kit.quarters());
        let h = handle(&cl, &rd);
        let (cutback, asked) = stuck();
        let disk = Faulted::new(Some(filling()), Some(cutback));
        let e = refused(h.save(&file, keep(), BinaryCtrl::default()));
        drop(disk);
        let e = e?;
        eq(e.code.as_str(), "binary_path_refused", &e.msg)?;
        let from = e.resume.as_ref().map(|t| t.offset);
        check(from.is_none(), &format!("the error carries a token from {}", from.unwrap_or_default()))?;
        check(h.token().map_err(|e| e.msg)?.is_none(), "the client holds a token for the slot")?;
        check(partials(&dir).is_empty(), "a partial is left beside the destination")?;
        check(!std::path::Path::new(&file).exists(), "the destination was written")?;
        check(0 < asked.get(), "the partial was never cut back")
    }));

    let (rd, k0) = (read.clone(), kit.clone());
    add("H44: a restart whose truncation fails lets its answer go", Box::new(move || {
        let dir = tmpdir();
        let released = Rc::new(std::cell::Cell::new(0usize));
        let (kit, tally) = (k0.clone(), released.clone());
        let (cl, calls) = streamed_via(Value::Noval, move |_, _, n| {
            if 1 == n {
                kit.cut(5000, vec![])
            } else {
                held(kit.whole("\"k2\""), &tally, None)
            }
        });
        let h = handle(&cl, &rd);
        let disk = Faulted::new(None, Some(stuck().0));
        let e = refused(h.save(&path_of(&dir, "g.bin"), keep(), BinaryCtrl::default()));
        drop(disk);
        let e = e?;
        eq(e.code.as_str(), "binary_path_refused", &e.msg)?;
        eq(calls.borrow().len(), 2, "requests")?;
        check(1 == released.get(), &format!("the restart's answer was let go {} time(s)", released.get()))?;
        check(partials(&dir).is_empty(), "a partial is left beside the destination")?;
        check(h.token().map_err(|e| e.msg)?.is_none(), "the client holds a token for the slot")
    }));

    // Every answer the loop leaves behind is let go once: a cut one before
    // the rest is asked for, a refused continuation as it fails, an aborted
    // one where the cancel stopped it.
    let (rd, k0) = (read.clone(), kit.clone());
    add("every answer the loop leaves is let go once, a broken one before the rest is asked for", Box::new(move || {
        let head = 5000;
        let mut problems: Vec<String> = Vec::new();
        let mut expect = |good: bool, what: String| {
            if !good {
                problems.push(what);
            }
        };
        let tally = || Rc::new(std::cell::Cell::new(0usize));
        let script = |step: Box<dyn FnMut(usize) -> std::io::Result<Vec<u8>>>| -> Streamed { Box::new(Steps(step, 0)) };
        let whole = |dir: &std::path::Path| std::fs::read(dir.join("r.bin")).unwrap_or_default() == rfull();

        let (a, b, c) = (tally(), tally(), tally());
        let seen_at_ask: Rc<RefCell<Vec<usize>>> = Rc::new(RefCell::new(Vec::new()));
        let (kit, ta, tb, tc, seen) = (k0.clone(), a.clone(), b.clone(), c.clone(), seen_at_ask.clone());
        let (cl, _) = streamed_via(Value::Noval, move |_, _, n| match n {
            1 => held(kit.cut(head, vec![]), &ta, None),
            2 => {
                seen.borrow_mut().push(ta.get());
                let broken: Streamed = Box::new(Broken(std::io::Cursor::new(rfull()[head..2 * head].to_vec())));
                held(kit.rest(head, vec![], None), &tb, Some(broken))
            }
            _ => {
                seen.borrow_mut().push(tb.get());
                held(kit.rest(2 * head, vec![], None), &tc, None)
            }
        });
        let dir = tmpdir();
        handle(&cl, &rd).save(&path_of(&dir, "r.bin"), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
        check(whole(&dir), "the file is not the whole")?;
        let at = seen_at_ask.borrow().clone();
        expect(at == vec![1, 1], format!("cut: released before each ask {:?}", at));
        expect((a.get(), b.get(), c.get()) == (1, 1, 1), format!("cut: released {}, {}, {}", a.get(), b.get(), c.get()));

        let (d, e) = (tally(), tally());
        let (kit, td, te) = (k0.clone(), d.clone(), e.clone());
        let (cl, _) = streamed_via(Value::Noval, move |_, _, n| {
            if 1 == n {
                held(kit.cut(head, vec![]), &td, None)
            } else {
                held(kit.rest(head + 1, vec![], None), &te, None)
            }
        });
        let err = refused(handle(&cl, &rd).save(&path_of(&tmpdir(), "r.bin"), Value::Noval, BinaryCtrl::default()))?;
        eq(err.code.as_str(), "binary_truncated", &err.msg)?;
        expect((d.get(), e.get()) == (1, 1), format!("refused: released {}, {}", d.get(), e.get()));

        let f = tally();
        let (kit, tf) = (k0.clone(), f.clone());
        let (cl, _) = streamed_via(Value::Noval, move |_, _, _| {
            let body = script(Box::new(move |k| {
                Ok(match k {
                    1 => rfull()[..head].to_vec(),
                    2 => rfull()[head..].to_vec(),
                    _ => Vec::new(),
                })
            }));
            held(kit.cut(head, vec![]), &tf, Some(body))
        });
        let flag = Arc::new(AtomicBool::new(false));
        let setter = flag.clone();
        let ctrl = BinaryCtrl {
            progress: Some(Rc::new(move |_p: &Progress| setter.store(true, Ordering::SeqCst))),
            cancel: Some(flag),
            ..Default::default()
        };
        let stop = refused(handle(&cl, &rd).save(&path_of(&tmpdir(), "r.bin"), Value::Noval, ctrl))?;
        eq(stop.code.as_str(), "request_aborted", &stop.msg)?;
        expect(1 == f.get(), format!("aborted: released {}", f.get()));

        // A read that the idle limit has ended.
        let idle = 200;
        let (g, h2) = (tally(), tally());
        let stall_seen: Rc<RefCell<Vec<usize>>> = Rc::new(RefCell::new(Vec::new()));
        let (kit, tg, th, seen) = (k0.clone(), g.clone(), h2.clone(), stall_seen.clone());
        let (cl, _) = streamed_via(o(vec![("idle", n(idle))]), move |ctx, _, k| {
            if 1 == k {
                let lapse = RUSTCRATE::utility::transfer::timeout_error(ctx, "idle", idle);
                let body = script(Box::new(move |r| {
                    if 1 == r {
                        return Ok(rfull()[..head].to_vec());
                    }
                    std::thread::sleep(std::time::Duration::from_millis(idle));
                    Err(RUSTCRATE::utility::binary::io_error(lapse.clone()))
                }));
                return held(kit.cut(head, vec![]), &tg, Some(body));
            }
            seen.borrow_mut().push(tg.get());
            held(kit.rest(head, vec![], None), &th, None)
        });
        let dir = tmpdir();
        handle(&cl, &rd).save(&path_of(&dir, "r.bin"), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
        check(whole(&dir), "the stalled file is not the whole")?;
        let at = stall_seen.borrow().clone();
        expect(at == vec![1] && 1 == g.get() && 1 == h2.get(), format!("stall: at ask {:?}, released {}, {}", at, g.get(), h2.get()));

        let (s1, s2) = (tally(), tally());
        let short_seen: Rc<RefCell<Vec<usize>>> = Rc::new(RefCell::new(Vec::new()));
        let (kit, t1, t2, seen) = (k0.clone(), s1.clone(), s2.clone(), short_seen.clone());
        let (cl, _) = streamed_via(Value::Noval, move |_, _, k| {
            if 1 == k {
                let ended: Streamed = Box::new(std::io::Cursor::new(rfull()[..head].to_vec()));
                return held(kit.cut(head, vec![]), &t1, Some(ended));
            }
            seen.borrow_mut().push(t1.get());
            held(kit.rest(head, vec![], None), &t2, None)
        });
        let dir = tmpdir();
        handle(&cl, &rd).save(&path_of(&dir, "r.bin"), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
        check(whole(&dir), "the short file is not the whole")?;
        let at = short_seen.borrow().clone();
        expect(at == vec![1] && 1 == s1.get() && 1 == s2.get(), format!("short: at ask {:?}, released {}, {}", at, s1.get(), s2.get()));
        check(problems.is_empty(), &problems.join("; "))
    }));
    out
}


// --- upload sessions -----------------------------------------------------------

// The listener serves every session entity of the SDK, each dialect by its
// path. Each request takes what its case planned (the fault) under the
// lock, as it arrives and before it answers a byte.

const SESSION_SIZE: usize = 5000;

const SESSION_SIGNED: &str = "q8Zt4LmW2xYb";

fn session_content(seed: usize) -> Vec<u8> {
    (0..SESSION_SIZE).map(|i| ((i * 13 + seed) & 255) as u8).collect()
}

#[derive(Clone)]
struct SessionRef {
    entity: String,
    dialect: String,
    path: String,
}

fn sessions() -> Vec<SessionRef> {
    let config = make_config();
    let entmap = getp(&config, "entity");
    let probe = new_client(o(vec![
        ("base", Value::str("http://api.test")),
        ("auth", jo(vec![("active", Value::Bool(false))])),
    ]));
    let mut out = Vec::new();
    for ename in keys(&entmap) {
        let Some(e) = entity(&probe, &ename) else { continue };
        let Some(session) = &e.session else { continue };
        let create = strs(&getp(&getp(&getp(&getp(&entmap, &ename), "op"), "create"), "points"));
        let Some(point) = create.first() else { continue };
        let parts: Vec<String> = strs(&getp(point, "parts")).iter().filter_map(|p| p.as_str().map(String::from)).collect();
        out.push(SessionRef { entity: ename.clone(), dialect: session.dialect().to_string(), path: format!("/{}", parts.join("/")) });
    }
    out
}

// The arguments outside their path that both endpoints send() calls declare.
fn session_args(r: &SessionRef) -> Vec<SlotArg> {
    let ops = getp(&getp(&getp(&make_config(), "entity"), &r.entity), "op");
    let points = |opname: &str| strs(&getp(&getp(&ops, opname), "points"));
    let append = ["update", "patch", "create"].iter().flat_map(|opname| points(opname)).find(|p| {
        let body = getp(p, "body");
        Some("raw") == get_str(&body, "kind").as_deref() && getp(&body, "binary") == Value::Bool(true)
    });
    match (points("load").first(), append) {
        (Some(read), Some(append)) => {
            let others = slot_args(&append);
            only(&slot_args(read), |arg| others.iter().any(|one| one.same(arg)))
        }
        _ => vec![],
    }
}

fn session_plugin(r: &SessionRef) -> &'static str {
    if "tus" == r.dialect { "session-tus" } else { "session-rufh" }
}

#[derive(Default, Clone)]
struct SessKept {
    size: usize,
    bytes: Vec<u8>,
    dialect: String,
    location: String,
}

#[derive(Default)]
struct SessState {
    fault: String,
    kept: Vec<(String, SessKept)>,
    patches: Vec<(Vec<(String, String)>, usize)>,
    reads: usize,
    paths: Vec<(String, String)>,
    other: String,
}

impl SessState {
    fn kept(&mut self, id: &str) -> Option<&mut SessKept> {
        self.kept.iter_mut().find(|(k, _)| k == id).map(|(_, v)| v)
    }
}

#[derive(Clone)]
struct SessNet {
    base: String,
    state: Arc<Mutex<SessState>>,
}

impl SessNet {
    fn fault(&self, fault: &str) {
        self.state.lock().unwrap().fault = fault.to_string();
    }
    fn stored(&self, id: &str) -> Vec<u8> {
        self.state.lock().unwrap().kept(id).map(|k| k.bytes.clone()).unwrap_or_default()
    }
    fn patches(&self) -> Vec<(Vec<(String, String)>, usize)> {
        self.state.lock().unwrap().patches.clone()
    }
    fn reads(&self) -> usize {
        self.state.lock().unwrap().reads
    }
}

fn read_head(reader: &mut BufReader<TcpStream>) -> std::io::Result<(String, String, Vec<(String, String)>)> {
    let mut line = String::new();
    reader.read_line(&mut line)?;
    let mut words = line.split(' ');
    let method = words.next().unwrap_or("").to_string();
    let url = words.next().unwrap_or("").split('?').next().unwrap_or("").to_string();
    let mut headers = Vec::new();
    loop {
        let mut h = String::new();
        reader.read_line(&mut h)?;
        let h = h.trim_end().to_string();
        if h.is_empty() {
            break;
        }
        if let Some((k, v)) = h.split_once(':') {
            headers.push((k.trim().to_lowercase(), v.trim().to_string()));
        }
    }
    Ok((method, url, headers))
}

// The body as it arrives; with `stop`, no more once that many bytes are in.
fn read_body(reader: &mut BufReader<TcpStream>, headers: &[(String, String)], stop: Option<usize>) -> std::io::Result<Vec<u8>> {
    let mut body = Vec::new();
    let chunked = headers.iter().any(|(k, v)| k == "transfer-encoding" && v.contains("chunked"));
    let full = |b: &Vec<u8>| stop.map_or(false, |s| s <= b.len());
    if chunked {
        loop {
            let mut size = String::new();
            reader.read_line(&mut size)?;
            let n = usize::from_str_radix(size.trim().split(';').next().unwrap_or("0"), 16).unwrap_or(0);
            if 0 == n {
                let mut end = String::new();
                reader.read_line(&mut end)?;
                break;
            }
            let mut chunk = vec![0u8; n];
            reader.read_exact(&mut chunk)?;
            body.extend_from_slice(&chunk);
            if full(&body) {
                return Ok(body);
            }
            let mut crlf = [0u8; 2];
            reader.read_exact(&mut crlf)?;
        }
    } else if let Some((_, v)) = headers.iter().find(|(k, _)| k == "content-length") {
        let mut left: usize = v.parse().unwrap_or(0);
        let mut buf = [0u8; 256];
        while 0 < left {
            let n = reader.read(&mut buf[..left.min(256)])?;
            if 0 == n {
                break;
            }
            body.extend_from_slice(&buf[..n]);
            left -= n;
            if full(&body) {
                return Ok(body);
            }
        }
    }
    Ok(body)
}

fn session_respond(out: &mut TcpStream, status: u16, headers: Vec<(String, String)>, body: Option<String>) -> std::io::Result<()> {
    let body = body.unwrap_or_default();
    let mut all = headers;
    all.push(("content-length".to_string(), body.len().to_string()));
    let text = match status {
        200 => "200 OK", 201 => "201 Created", 204 => "204 No Content", 400 => "400 Bad Request",
        404 => "404 Not Found", 409 => "409 Conflict", 412 => "412 Precondition Failed", _ => "500 Server Error",
    };
    respond(out, text, &all, body.as_bytes())
}

fn session_serve(stream: TcpStream, net: &SessNet) -> std::io::Result<()> {
    let mut reader = BufReader::new(stream.try_clone()?);
    let (method, url, headers) = read_head(&mut reader)?;
    let mut out = stream;
    let h = |k: &str, v: &str| (k.to_string(), v.to_string());
    let header = |name: &str| headers.iter().find(|(k, _)| k == name).map(|(_, v)| v.clone()).unwrap_or_default();
    let id = url.rsplit('/').next().unwrap_or("").to_string();
    let (dialect, fault, drop, advance, other) = {
        let mut s = net.state.lock().unwrap();
        let dialect = s.paths.iter().find(|(p, _)| url.starts_with(p.as_str())).map(|(_, d)| d.clone()).unwrap_or_default();
        let fault = s.fault.clone();
        let patch = "PATCH" == method;
        let drop = patch && "drop" == fault;
        let advance = patch && "advance" == fault;
        if drop || advance {
            s.fault.clear();
        }
        (dialect, fault, drop, advance, s.other.clone())
    };
    let json = h("content-type", "application/json");
    let own: Vec<(String, String)> = if "tus" == dialect { vec![h("tus-resumable", "1.0.0")] } else { vec![] };

    if drop {
        let body = read_body(&mut reader, &headers, Some(1000))?;
        if let Some(k) = net.state.lock().unwrap().kept(&id) {
            k.bytes.extend_from_slice(&body[..600.min(body.len())]);
        }
        return out.shutdown(std::net::Shutdown::Both);
    }
    let body = read_body(&mut reader, &headers, None)?;

    if "POST" == method {
        let spec = RUSTCRATE::utility::jsonparse::json_parse(&String::from_utf8_lossy(&body)).unwrap_or(Value::Noval);
        let size = match getp(&spec, "size") { Value::Num(n) => n as usize, _ => 0 };
        let mut s = net.state.lock().unwrap();
        let id = format!("s{}", s.kept.len());
        let location = if "elsewhere" == fault {
            format!("{}{}/{}?signature={}", other, url, id, SESSION_SIGNED)
        } else {
            format!("{}/{}", url, id)
        };
        s.kept.push((id.clone(), SessKept { size, bytes: Vec::new(), dialect: dialect.clone(), location: location.clone() }));
        drop_lock(s);
        let mut hs = vec![json.clone(), h("location", &location)];
        hs.extend(own.clone());
        return session_respond(&mut out, 201, hs, Some(format!("{{\"id\":\"{}\",\"size\":{},\"offset\":0}}", id, size)));
    }

    let mut s = net.state.lock().unwrap();
    let missing = s.kept(&id).is_none();
    if missing || "expire" == fault || ("lapse" == fault && "PATCH" == method) {
        drop_lock(s);
        return session_respond(&mut out, 404, vec![json], Some("{\"error\":\"gone\"}".to_string()));
    }
    if "GET" == method {
        s.reads += 1;
        let k = s.kept(&id).unwrap().clone();
        drop_lock(s);
        let mut hs = vec![json];
        hs.extend(own);
        if "ietf" == k.dialect {
            hs.push(h("upload-offset", &k.bytes.len().to_string()));
        }
        if "limit" == fault {
            hs.push(h("upload-limit", "max-append-size=1024"));
        }
        return session_respond(&mut out, 200, hs,
            Some(format!("{{\"id\":\"{}\",\"size\":{},\"offset\":{}}}", id, k.size, k.bytes.len())));
    }
    s.patches.push((headers.clone(), body.len()));
    let k = s.kept(&id).unwrap();
    let ty = header("content-type");
    let offset: usize = header("upload-offset").parse().unwrap_or(usize::MAX);
    if "tus" == k.dialect && ("1.0.0" != header("tus-resumable") || "application/offset+octet-stream" != ty) {
        drop_lock(s);
        return session_respond(&mut out, 412, own, None);
    }
    if "ietf" == k.dialect && ("11" != header("upload-draft-interop-version") || "application/partial-upload" != ty) {
        drop_lock(s);
        return session_respond(&mut out, 400, vec![], None);
    }
    if advance {
        k.bytes.extend_from_slice(&body[..100.min(body.len())]);
    }
    let ietf = "ietf" == k.dialect;
    if offset != k.bytes.len() {
        let mut hs = own;
        hs.push(h("upload-offset", &k.bytes.len().to_string()));
        if ietf {
            hs.push(h("upload-complete", "?0"));
        }
        drop_lock(s);
        return session_respond(&mut out, 409, hs, None);
    }
    k.bytes.extend_from_slice(&body);
    let complete = k.bytes.len() == k.size;
    if ietf && complete != ("?1" == header("upload-complete")) {
        drop_lock(s);
        return session_respond(&mut out, 400, vec![], None);
    }
    let mut hs = own;
    hs.push(h("upload-offset", &k.bytes.len().to_string()));
    if ietf {
        hs.push(h("upload-complete", if complete { "?1" } else { "?0" }));
    }
    drop_lock(s);
    session_respond(&mut out, 204, hs, None)
}

fn drop_lock<T>(_guard: T) {}

fn session_listener(found: &[SessionRef]) -> SessNet {
    let bind = |host: &str| {
        let l = TcpListener::bind(format!("{}:0", host)).expect("a local listener");
        let port = l.local_addr().unwrap().port();
        (l, port)
    };
    let (listener, port) = bind("127.0.0.1");
    let (elsewhere, other) = bind("localhost");
    let net = SessNet {
        base: format!("http://127.0.0.1:{}", port),
        state: Arc::new(Mutex::new(SessState {
            paths: found.iter().map(|f| (f.path.clone(), f.dialect.clone())).collect(),
            other: format!("http://localhost:{}", other),
            ..Default::default()
        })),
    };
    let served = net.clone();
    std::thread::spawn(move || {
        for stream in listener.incoming().flatten() {
            let net = served.clone();
            std::thread::spawn(move || {
                let _ = session_serve(stream, &net);
            });
        }
    });
    std::thread::spawn(move || {
        for mut stream in elsewhere.incoming().flatten() {
            let mut reader = BufReader::new(stream.try_clone().unwrap());
            if read_head(&mut reader).is_ok() {
                let _ = session_respond(&mut stream, 500, vec![], None);
            }
        }
    });
    net
}

fn chunked(chunk: u64, attempts: Option<u64>) -> Value {
    let session = o(vec![("chunk", n(chunk))]);
    if let Some(a) = attempts {
        setp(&session, "attempts", n(a));
    }
    o(vec![("session", session)])
}

fn session_of(cl: &codec_entities::Client, r: &SessionRef) -> Box<dyn codec_entities::Session> {
    entity(cl, &r.entity).and_then(|e| e.session).expect("a session entity")
}

// A client each operation of whose session entity declares this server.
fn serving(cl: codec_entities::Client, r: &SessionRef, url: &str) -> codec_entities::Client {
    let ops = getpath(&["entity", r.entity.as_str(), "op"], &cl.get_root_ctx().config.borrow());
    for name in keys(&ops) {
        if let Value::List(points) = getpath(&[name.as_str(), "points"], &ops) {
            for point in points.borrow().iter() {
                setp(point, "servers", ja(vec![jo(vec![("url", Value::str(url))])]));
            }
        }
    }
    cl
}

fn opened(cl: &codec_entities::Client, r: &SessionRef, size: usize) -> Result<Box<dyn codec_entities::Session>, String> {
    let s = session_of(cl, r);
    s.create(o(vec![("size", n(size as u64))]), OpWith::default()).map_err(|e| format!("create: {}", e.msg))?;
    Ok(s)
}

fn id_of(s: &dyn codec_entities::Session) -> String {
    get_str(&s.data(), "id").unwrap_or_default()
}

fn conflicted<T>(res: Result<T, ProjectNameError>, why: &str) -> Result<ProjectNameError, String> {
    let e = refused(res)?;
    eq(e.code.as_str(), "binary_session_conflict", &format!("{}: {}", why, e.msg))?;
    eq(e.status, 409, why)?;
    Ok(e)
}

fn sha256_of(bytes: &[u8]) -> String {
    base64_encode(ring::digest::digest(&ring::digest::SHA256, bytes).as_ref())
}

fn bytes_src(bytes: Vec<u8>) -> RUSTCRATE::BinarySource {
    RUSTCRATE::BinarySource::bytes(bytes, None, None)
}

// What a scripted session server holds, and what a case may answer first.
#[derive(Default)]
struct Script {
    size: usize,
    bytes: Vec<u8>,
    patches: usize,
    reads: usize,
    puts: Vec<String>,
    complete: bool,
    location: Option<String>,
    asked: String,
}

struct Said {
    status: u16,
    headers: Vec<(&'static str, String)>,
    body: Option<String>,
}

fn said(status: u16, headers: Vec<(&'static str, String)>, body: Option<&str>) -> Said {
    Said { status, headers, body: body.map(String::from) }
}

type ReadScript = Box<dyn Fn(&Script) -> Option<Said>>;
type AppendScript = Box<dyn Fn(&mut Script, usize, &[u8], bool) -> Option<Said>>;

fn ietf_done(r: &SessionRef, done: bool) -> Vec<(&'static str, String)> {
    if "ietf" == r.dialect { vec![("upload-complete", (if done { "?1" } else { "?0" }).to_string())] } else { vec![] }
}

fn header_of(headers: &Value, name: &str) -> String {
    match headers {
        Value::Map(m) => m
            .borrow()
            .iter()
            .find(|(k, _)| k.eq_ignore_ascii_case(name))
            .and_then(|(_, v)| v.as_str().map(String::from))
            .unwrap_or_default(),
        _ => String::new(),
    }
}

fn sent_body(ctx: &Rc<RUSTCRATE::Context>, def: &Value) -> Result<Vec<u8>, ProjectNameError> {
    let plan = ctx.plan.borrow().clone();
    if let Some(plan) = plan {
        let mut all = Vec::new();
        plan.open(ctx).read_to_end(&mut all).map_err(|e| {
            RUSTCRATE::utility::binary::sdk_error(&e).unwrap_or_else(|| ProjectNameError::new("fetch_body", "the body failed"))
        })?;
        return Ok(all);
    }
    Ok(match getp(def, "body") {
        Value::Str(s) => s.into_bytes(),
        other => RUSTCRATE::utility::media::body_bytes(&other).unwrap_or_default(),
    })
}

fn reply(r: &SessionRef, said: Said) -> Value {
    let hs = jo(vec![("content-type", Value::str("application/json"))]);
    if "tus" == r.dialect {
        setp(&hs, "tus-resumable", Value::str("1.0.0"));
    }
    for (k, v) in said.headers {
        setp(&hs, k, Value::str(v));
    }
    let out = jo(vec![("status", Value::Num(said.status as f64)), ("statusText", Value::str("x")), ("headers", hs)]);
    if let Some(body) = said.body {
        let parsed = RUSTCRATE::utility::jsonparse::json_parse(&body).unwrap_or(Value::Noval);
        setp(&out, "json", RUSTCRATE::core::helpers::json_thunk(parsed));
        setp(&out, "body", Value::str(body));
    }
    out
}

// A client whose transport is a session server of a single upload: it answers as
// its dialect does, unless the case's script answers first. The transport
// reads the request body as a transport would.
fn scripted_client(
    r: &SessionRef,
    script: &Rc<RefCell<Script>>,
    read: Option<Rc<ReadScript>>,
    append: Option<Rc<AppendScript>>,
    opts: Value,
) -> codec_entities::Client {
    let cl = client_at("http://api.test", opts, Value::Noval);
    let (r, s) = (r.clone(), script.clone());
    let util = cl.get_root_ctx().util();
    *util.fetcher.borrow_mut() = Rc::new(move |ctx, url, def| {
        let method = get_str(def, "method").unwrap_or_else(|| "GET".to_string()).to_uppercase();
        let body = sent_body(ctx, def)?;
        let headers = getp(def, "headers");
        let mut s = s.borrow_mut();
        let path = url.split_once("://").map(|(_, rest)| &rest[rest.find('/').unwrap_or(rest.len())..]).unwrap_or(url);
        if "POST" == method {
            let spec = RUSTCRATE::utility::jsonparse::json_parse(&String::from_utf8_lossy(&body)).unwrap_or(Value::Noval);
            s.size = match getp(&spec, "size") { Value::Num(n) => n as usize, _ => 0 };
            s.complete = "tus" == r.dialect && 0 == s.size;
            s.asked = url.to_string();
            let location = s.location.clone().unwrap_or_else(|| format!("{}/s1", path));
            return Ok(reply(&r, said(201, vec![("location", location)],
                Some(&format!("{{\"id\":\"s1\",\"size\":{},\"offset\":0}}", s.size)))));
        }
        if "GET" == method {
            s.reads += 1;
            let given = read.as_ref().and_then(|f| f(&s));
            let mut hs = vec![("upload-offset", s.bytes.len().to_string())];
            hs.extend(ietf_done(&r, s.complete));
            let default = said(200, hs, Some(&format!("{{\"id\":\"s1\",\"size\":{},\"offset\":{}}}", s.size, s.bytes.len())));
            return Ok(reply(&r, given.unwrap_or(default)));
        }
        s.patches += 1;
        let complete = header_of(&headers, "upload-complete");
        s.puts.push(complete.clone());
        let offset: usize = header_of(&headers, "upload-offset").parse().unwrap_or(usize::MAX);
        let last = "?1" == complete;
        if let Some(given) = append.as_ref().and_then(|f| f(&mut s, offset, &body, last)) {
            return Ok(reply(&r, given));
        }
        if offset != s.bytes.len() {
            return Ok(reply(&r, said(409, vec![("upload-offset", s.bytes.len().to_string())], None)));
        }
        s.bytes.extend_from_slice(&body);
        s.complete = s.bytes.len() == s.size && ("tus" == r.dialect || last);
        let mut hs = vec![("upload-offset", s.bytes.len().to_string())];
        hs.extend(ietf_done(&r, s.complete));
        Ok(reply(&r, said(204, hs, None)))
    });
    cl
}

type SessionCase = (String, Rc<dyn Fn(&SessionRef) -> R>);

const HELD_ARGUMENTS: &str = "send() takes the arguments its entity's match holds";

// A caller's reader that says whether it was let go.
struct Watched {
    inner: std::io::Cursor<Vec<u8>>,
    gone: Rc<std::cell::Cell<bool>>,
}

impl Read for Watched {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        let n = buf.len().min(500);
        self.inner.read(&mut buf[..n])
    }
}

impl Drop for Watched {
    fn drop(&mut self) {
        self.gone.set(true);
    }
}

fn watched(bytes: Vec<u8>) -> (Watched, Rc<std::cell::Cell<bool>>) {
    let gone = Rc::new(std::cell::Cell::new(false));
    (Watched { inner: std::io::Cursor::new(bytes), gone: gone.clone() }, gone)
}

fn session_cases(net: &SessNet, found: &[SessionRef]) -> Vec<SessionCase> {
    let mut out: Vec<SessionCase> = Vec::new();
    let mut add = |name: &str, run: Box<dyn Fn(&SessionRef) -> R>| out.push((name.to_string(), Rc::from(run)));
    let first = found.first().map(|f| f.entity.clone()).unwrap_or_default();

    let nt = net.clone();
    add("send() moves the whole source in chunks, with the dialect's own headers", Box::new(move |r| {
        let cl = client_at(&nt.base, chunked(1000, None), Value::Noval);
        let ent = opened(&cl, r, SESSION_SIZE)?;
        let seen = Rc::new(RefCell::new(Vec::new()));
        let same = ent.send(bytes_src(session_content(1)), Value::Noval, ctrl_progress(seen.clone())).map_err(|e| e.msg)?;
        check(same, "send() resolves to the entity")?;
        eq(nt.stored(&id_of(&*ent)) == session_content(1), true, "stored")?;
        let patches = nt.patches();
        eq(patches.len(), 5, "appends")?;
        let header = |i: usize, k: &str| patches[i].0.iter().find(|(n, _)| n == k).map(|(_, v)| v.clone()).unwrap_or_default();
        if "tus" == r.dialect {
            eq(header(4, "tus-resumable").as_str(), "1.0.0", "tus header")?;
        } else {
            eq(header(4, "upload-complete").as_str(), "?1", "last")?;
            eq(header(0, "upload-complete").as_str(), "?0", "first")?;
        }
        let out = eq(seen.borrow().last().map(|p| p.count), Some(SESSION_SIZE as u64), "last progress");
        out
    }));

    add(HELD_ARGUMENTS, Box::new(move |r| {
        let args = session_args(r);
        let script = Rc::new(RefCell::new(Script::default()));
        let cl = scripted_client(r, &script, None, None, chunked(2000, None));
        let sent: Rc<RefCell<Vec<Vec<String>>>> = Rc::default();
        let util = cl.get_root_ctx().util();
        let inner: FetcherFn = util.fetcher.borrow().clone();
        let (seen, given) = (sent.clone(), args.clone());
        *util.fetcher.borrow_mut() = Rc::new(move |ctx, url, def| {
            if Some("POST") != get_str(def, "method").as_deref() {
                seen.borrow_mut().push(carried(url, def, &given));
            }
            inner(ctx, url, def)
        });
        let e = entity(&cl, &r.entity).expect("a session entity");
        let ent = e.session.as_ref().expect("a session entity");
        ent.create(o(vec![("size", n(SESSION_SIZE as u64))]), OpWith::default()).map_err(|e| e.msg)?;
        (e.matchv)(Some(naming((e.matchv)(None), &args)));
        ent.send(bytes_src(session_content(16)), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
        let s = script.borrow();
        check(s.bytes == session_content(16), "stored")?;
        check(0 < s.patches && 0 < s.reads, &format!("{} append(s), {} read(s)", s.patches, s.reads))?;
        let got = sent.borrow().clone();
        eq(got, vec![expected(&args); s.patches + s.reads], "what the requests carried")
    }));

    let nt = net.clone();
    add("a dropped append resumes from the offset the server holds", Box::new(move |r| {
        if !has("fs") {
            return Ok(());
        }
        let file = tmpdir().join("up.bin");
        std::fs::write(&file, session_content(2)).unwrap();
        let cl = client_at(&nt.base, chunked(2000, None), Value::Noval);
        let ent = opened(&cl, r, SESSION_SIZE)?;
        nt.fault("drop");
        let src = cl.binary().path(&file.to_string_lossy(), None, None).map_err(|e| e.msg)?;
        ent.send(src, Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
        eq(nt.stored(&id_of(&*ent)) == session_content(2), true, "stored")
    }));

    let nt = net.clone();
    add("a stream source that failed after bytes left is spent, never buffered", Box::new(move |r| {
        if !has("stream") {
            return Ok(());
        }
        let cl = client_at(&nt.base, chunked(2000, None), Value::Noval);
        let ent = opened(&cl, r, SESSION_SIZE)?;
        nt.fault("drop");
        let (reader, _) = watched(session_content(3));
        let src = cl.binary().stream(reader, Some(SESSION_SIZE as u64), None, None).map_err(|e| e.msg)?;
        eq(code(ent.send(src, Value::Noval, BinaryCtrl::default())).as_str(), "binary_source_spent", "code")?;
        eq(nt.reads(), 1, "offset reads")
    }));

    let nt = net.clone();
    add("a 409 moves the append to the offset read after it", Box::new(move |r| {
        let cl = client_at(&nt.base, chunked(1000, None), Value::Noval);
        let ent = opened(&cl, r, SESSION_SIZE)?;
        nt.fault("advance");
        ent.send(bytes_src(session_content(4)), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
        eq(nt.stored(&id_of(&*ent)) == session_content(4), true, "stored")?;
        eq(nt.reads(), 2, "offset reads")
    }));

    let nt = net.clone();
    add("an expired session is final, with its status", Box::new(move |r| {
        for lapse in ["expire", "lapse"] {
            let cl = client_at(&nt.base, Value::Noval, Value::Noval);
            let ent = opened(&cl, r, SESSION_SIZE)?;
            nt.fault(lapse);
            let e = refused(ent.send(bytes_src(session_content(5)), Value::Noval, BinaryCtrl::default()))?;
            eq(e.code.as_str(), "binary_session_expired", lapse)?;
            eq(e.status, 404, lapse)?;
        }
        Ok(())
    }));

    let nt = net.clone();
    add("a token resumes the session in another client", Box::new(move |r| {
        let cl = client_at(&nt.base, chunked(2000, Some(1)), Value::Noval);
        let ent = opened(&cl, r, SESSION_SIZE)?;
        nt.fault("drop");
        refused(ent.send(bytes_src(session_content(6)), Value::Noval, BinaryCtrl::default()))?;
        let text = ent.token().map_err(|e| e.msg)?.to_json();
        let token = RUSTCRATE::core::control::SessionToken::from_json(&text).map_err(|e| e.msg)?;
        check(text.contains("\"binary$\":\"session\""), "the token's JSON names itself")?;
        eq(token.entity.as_str(), r.entity.as_str(), "entity")?;
        let again = client_at(&nt.base, chunked(2000, None), Value::Noval);
        let resumed = session_of(&again, r).resume(&token).map_err(|e| e.msg)?;
        resumed.send(bytes_src(session_content(6)), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
        eq(nt.stored(token.matched.get("id").map(|s| s.as_str()).unwrap_or("")) == session_content(6), true, "stored")
    }));

    let nt = net.clone();
    add("a token on the server its operations declare resumes there", Box::new(move |r| {
        let client = || serving(client_at("", chunked(2000, Some(1)), Value::Noval), r, &nt.base);
        let ent = opened(&client(), r, SESSION_SIZE)?;
        nt.fault("drop");
        refused(ent.send(bytes_src(session_content(10)), Value::Noval, BinaryCtrl::default()))?;
        let text = ent.token().map_err(|e| e.msg)?.to_json();
        let mut token = RUSTCRATE::core::control::SessionToken::from_json(&text).map_err(|e| e.msg)?;
        check(token.url.clone().unwrap_or_default().starts_with(&nt.base), "the session is on another server")?;
        let resumed = session_of(&client(), r).resume(&token).map_err(|e| e.msg)?;
        resumed.send(bytes_src(session_content(10)), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
        eq(nt.stored(token.matched.get("id").map_or("", |id| id.as_str())) == session_content(10), true, "stored")?;
        token.url = Some(format!("{}/x", nt.state.lock().unwrap().other));
        eq(code(session_of(&client(), r).resume(&token)).as_str(), "binary_resume_invalid", "another origin")
    }));

    // The token is a record of its own: what it cannot hold (no token, a
    // record that is not scalars, a negative offset) its JSON reading refuses.
    let nt = net.clone();
    add("a token for another entity, or none, is refused", Box::new(move |r| {
        let ent = session_of(&client_at(&nt.base, Value::Noval, Value::Noval), r);
        let other = RUSTCRATE::core::control::SessionToken {
            entity: "other".to_string(),
            dialect: r.dialect.clone(),
            ..Default::default()
        };
        eq(code(ent.resume(&other)).as_str(), "binary_resume_invalid", "another entity")?;
        let json = |extra: &str| format!(
            "{{\"binary$\":\"session\",\"entity\":\"{}\",\"dialect\":\"{}\",{}}}", r.entity, r.dialect, extra);
        for text in ["null".to_string(), json("\"match\":{\"id\":{}},\"offset\":0"), json("\"match\":{},\"offset\":-1")] {
            eq(code(RUSTCRATE::core::control::SessionToken::from_json(&text)).as_str(), "binary_resume_invalid", &text)?;
        }
        Ok(())
    }));

    let nt = net.clone();
    add("a session on another origin is refused, and its URL is a secret", Box::new(move |r| {
        let cl = client_at(&nt.base, Value::Noval, Value::Noval);
        nt.fault("elsewhere");
        let ent = opened(&cl, r, SESSION_SIZE)?;
        nt.fault("");
        let told = nt.state.lock().unwrap().kept(&id_of(&*ent)).map(|k| k.location.clone()).unwrap_or_default();
        let ctx = cl.get_root_ctx();
        let cleaned = |v: &str| RUSTCRATE::utility::voxgigstruct::jsonify(
            &cl.get_utility().clean(&ctx, &jo(vec![("v", Value::str(v))])), None);
        check(!told.is_empty() && !cleaned(&told).contains(&told), "the create's Location was not masked")?;
        let masked = |own: &codec_entities::Client| {
            let signed = format!("signature={}", SESSION_SIGNED);
            let forms = [told.as_str(), told.trim_start_matches("http://"), &signed, SESSION_SIGNED];
            let seen = own.get_utility().clean(&own.get_root_ctx(), &ja(forms.map(Value::str).to_vec()));
            eq(seen, ja(vec![Value::str("[redacted]"); forms.len()]), "the forms of the session's URL")
        };
        masked(&cl)?;
        eq(code(ent.send(bytes_src(session_content(7)), Value::Noval, BinaryCtrl::default())).as_str(),
            "binary_redirect_refused", "send")?;
        let url = ent.token().map_err(|e| e.msg)?.url.unwrap_or_default();
        check(url.starts_with(&nt.state.lock().unwrap().other), &url)?;
        check(!cleaned(&url).contains(&url), "the token's URL was not masked")?;
        eq(url, told.clone(), "the token's URL")?;
        let later = client_at(&nt.base, o(vec![("hosts", ja(vec![Value::str("localhost")]))]), Value::Noval);
        session_of(&later, r).resume(&ent.token().map_err(|e| e.msg)?).map_err(|e| e.msg)?;
        masked(&later)
    }));

    let nt = net.clone();
    add("write: false refuses before any request", Box::new(move |r| {
        let cl = client_at(&nt.base, o(vec![("write", Value::Bool(false))]), Value::Noval);
        let ent = opened(&cl, r, SESSION_SIZE)?;
        nt.state.lock().unwrap().patches.clear();
        eq(code(ent.send(bytes_src(session_content(8)), Value::Noval, BinaryCtrl::default())).as_str(), "binary_denied", "code")?;
        eq(nt.patches().len(), 0, "appends")
    }));

    let nt = net.clone();
    add("a server's max-append-size bounds each append", Box::new(move |r| {
        if "ietf" != r.dialect {
            return Ok(());
        }
        let cl = client_at(&nt.base, chunked(4000, None), Value::Noval);
        let ent = opened(&cl, r, SESSION_SIZE)?;
        nt.fault("limit");
        ent.send(bytes_src(session_content(9)), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
        let lengths: Vec<usize> = nt.patches().iter().map(|p| p.1).collect();
        check(lengths.iter().all(|l| *l <= 1024), &format!("{:?}", lengths))?;
        eq(nt.stored(&id_of(&*ent)) == session_content(9), true, "stored")
    }));

    let nt = net.clone();
    add("send() names the dialect's plugin when the SDK lacks it", Box::new(move |r| {
        if has(session_plugin(r)) {
            return Ok(());
        }
        let cl = client_at(&nt.base, Value::Noval, Value::Noval);
        let ent = opened(&cl, r, SESSION_SIZE)?;
        let e = refused(ent.send(bytes_src(session_content(10)), Value::Noval, BinaryCtrl::default()))?;
        eq(e.code.as_str(), "binary_feature_inactive", "code")?;
        check(e.msg.contains(&format!("{} plugin", session_plugin(r))), &e.msg)
    }));

    // What a session server, a token or the caller's own code may not do to a
    // send(): each case scripts the server on the transport, so none depends
    // on the listener above or on a clock.

    let script = |r: &SessionRef, read: Option<ReadScript>, append: Option<AppendScript>, opts: Value, size: usize|
        -> Result<(codec_entities::Client, Box<dyn codec_entities::Session>, Rc<RefCell<Script>>), String> {
        let s = Rc::new(RefCell::new(Script::default()));
        let cl = scripted_client(r, &s, read.map(Rc::new), append.map(Rc::new), opts);
        let ent = opened(&cl, r, size)?;
        Ok((cl, ent, s))
    };
    let script = Rc::new(script);

    let sc = script.clone();
    add("H32: an append answered with an offset past what it sent is refused for good", Box::new(move |r| {
        let (_, ent, s) = sc(r, None, Some(Box::new(|s, _, body, _| {
            s.bytes.extend_from_slice(body);
            Some(said(204, vec![("upload-offset", SESSION_SIZE.to_string())], None))
        })), chunked(1000, None), SESSION_SIZE)?;
        conflicted(ent.send(bytes_src(session_content(11)), Value::Noval, BinaryCtrl::default()), "offset past the bytes sent")?;
        eq(s.borrow().patches, 1, "appends")?;
        let out = eq(s.borrow().bytes.len(), 1000, "held");
        out
    }));

    let sc = script.clone();
    add("H32: an offset read past the size is refused before any append", Box::new(move |r| {
        let (_, ent, s) = sc(r, Some(Box::new(|s| Some(said(200, vec![("upload-offset", "999999".to_string())],
            Some(&format!("{{\"id\":\"s1\",\"size\":{},\"offset\":999999}}", s.size)))))), None,
            chunked(1000, None), SESSION_SIZE)?;
        conflicted(ent.send(bytes_src(session_content(12)), Value::Noval, BinaryCtrl::default()), "read past the size")?;
        let out = eq(s.borrow().patches, 0, "appends");
        out
    }));

    let sc = script.clone();
    add("H32: an offset that does not fit a safe integer is refused, read or answered", Box::new(move |r| {
        const HUGE: &str = "99999999999999999999";
        let (_, ent, s) = sc(r, Some(Box::new(|s| Some(said(200, vec![("upload-offset", HUGE.to_string())],
            Some(&format!("{{\"id\":\"s1\",\"size\":{}}}", s.size)))))), None, Value::Noval, SESSION_SIZE)?;
        conflicted(ent.send(bytes_src(session_content(13)), Value::Noval, BinaryCtrl::default()), "read")?;
        eq(s.borrow().patches, 0, "appends")?;
        let (_, ent, s) = sc(r, None, Some(Box::new(|_, _, _, _| Some(said(204, vec![("upload-offset", HUGE.to_string())], None)))),
            chunked(1000, None), SESSION_SIZE)?;
        let e = conflicted(ent.send(bytes_src(session_content(13)), Value::Noval, BinaryCtrl::default()), "answered")?;
        check(e.msg.contains("safe integer"), &e.msg)?;
        let out = eq(s.borrow().patches, 1, "appends");
        out
    }));

    let sc = script.clone();
    add("H32: a 409 is judged by the offset read after it, never by its own header", Box::new(move |r| {
        let (_, ent, s) = sc(r, None, Some(Box::new(|_, _, _, _| Some(said(409, vec![("upload-offset", SESSION_SIZE.to_string())], None)))),
            chunked(1000, Some(3)), SESSION_SIZE)?;
        refused(ent.send(bytes_src(session_content(14)), Value::Noval, BinaryCtrl::default()))?;
        let s = s.borrow();
        eq((s.bytes.len(), s.patches, s.reads), (0, 3, 3), "held, appends, reads")
    }));

    let sc = script.clone();
    add("H32: an append answered without the offset it reached is refused", Box::new(move |r| {
        let (_, ent, s) = sc(r, None, Some(Box::new(|s, _, body, _| {
            s.bytes.extend_from_slice(body);
            Some(said(204, vec![], None))
        })), chunked(1000, None), SESSION_SIZE)?;
        let e = conflicted(ent.send(bytes_src(session_content(15)), Value::Noval, BinaryCtrl::default()), "no offset")?;
        check(e.msg.contains("without the offset"), &e.msg)?;
        let out = eq(s.borrow().patches, 1, "appends");
        out
    }));

    let sc = script.clone();
    add("H32: an offset short of what was sent is continued from", Box::new(move |r| {
        let tus = "tus" == r.dialect;
        let rr = r.clone();
        let (_, ent, s) = sc(r, None, Some(Box::new(move |s, offset, body, last| {
            if offset != s.bytes.len() {
                return None;
            }
            let taken = if body.len() <= 100 { body } else { &body[..body.len() - 100] };
            s.bytes.extend_from_slice(taken);
            s.complete = s.bytes.len() == s.size && (tus || last);
            let mut hs = vec![("upload-offset", s.bytes.len().to_string())];
            hs.extend(ietf_done(&rr, s.complete));
            Some(said(204, hs, None))
        })), chunked(1000, None), SESSION_SIZE)?;
        ent.send(bytes_src(session_content(16)), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
        let out = eq(s.borrow().bytes == session_content(16), true, "held");
        out
    }));

    let sc = script.clone();
    add("H32: an append the server takes no bytes of is a failure", Box::new(move |r| {
        let rr = r.clone();
        let (_, ent, s) = sc(r, None, Some(Box::new(move |s, _, _, _| Some(if 20 < s.patches {
            said(410, vec![], Some("{}"))
        } else {
            let mut hs = vec![("upload-offset", s.bytes.len().to_string())];
            hs.extend(ietf_done(&rr, false));
            said(204, hs, None)
        }))), chunked(1000, Some(3)), SESSION_SIZE)?;
        conflicted(ent.send(bytes_src(session_content(17)), Value::Noval, BinaryCtrl::default()), "no advance")?;
        let out = eq(s.borrow().patches, 3, "appends");
        out
    }));

    let sc = script.clone();
    add("H32: an empty source completes the session the dialect's way", Box::new(move |r| {
        for streamed in [false, true] {
            if streamed && !has("stream") {
                continue;
            }
            let (cl, ent, s) = sc(r, None, None, Value::Noval, 0)?;
            let source = match streamed {
                true => cl.binary().stream(std::io::empty(), Some(0), None, None).map_err(|e| e.msg)?,
                false => bytes_src(Vec::new()),
            };
            check(ent.send(source, Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?, "the entity")?;
            let want: Vec<String> = if "ietf" == r.dialect { vec!["?1".to_string()] } else { vec![] };
            eq(s.borrow().puts.clone(), want, "appends")?;
            check(s.borrow().complete, "the server does not hold the upload complete")?;
        }
        Ok(())
    }));

    let sc = script.clone();
    add("a stream that declares no bytes and gives some is refused by send()", Box::new(move |r| {
        if !has("stream") {
            return Ok(());
        }
        let (cl, ent, s) = sc(r, None, None, Value::Noval, 0)?;
        let source = cl.binary().stream(std::io::Cursor::new(vec![0u8; 3]), Some(0), None, None).map_err(|e| e.msg)?;
        let err = refused(ent.send(source, Value::Noval, BinaryCtrl::default()))?;
        eq(err.code.as_str(), "binary_source_refused", "the code")?;
        let out = eq(s.borrow().patches, 0, "appends");
        out
    }));

    let sc = script.clone();
    add("H32: the IETF upload ends only when the server says it is complete", Box::new(move |r| {
        if "ietf" != r.dialect {
            return Ok(());
        }
        let (_, ent, s) = sc(r, None, Some(Box::new(|s, offset, body, last| {
            if offset != s.bytes.len() {
                return None;
            }
            s.bytes.extend_from_slice(body);
            let mut hs = vec![("upload-offset", s.bytes.len().to_string())];
            if last {
                hs.push(("upload-complete", "?0".to_string()));
            }
            Some(said(204, hs, None))
        })), chunked(1000, None), SESSION_SIZE)?;
        conflicted(ent.send(bytes_src(session_content(18)), Value::Noval, BinaryCtrl::default()), "unconfirmed")?;
        eq(s.borrow().reads, 2, "offset reads")?;

        let (_, ent, s) = sc(r, None, Some(Box::new(|s, offset, body, last| {
            if offset != s.bytes.len() {
                return None;
            }
            s.bytes.extend_from_slice(body);
            s.complete = last;
            Some(if last {
                said(200, vec![("upload-complete", "?1".to_string())], Some("{\"id\":\"s1\"}"))
            } else {
                said(204, vec![("upload-offset", s.bytes.len().to_string())], None)
            })
        })), chunked(1000, None), SESSION_SIZE)?;
        check(ent.send(bytes_src(session_content(18)), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?, "the entity")?;
        let out = eq(s.borrow().bytes == session_content(18), true, "held");
        out
    }));

    let sc = script.clone();
    add("H32: an IETF append answered with Upload-Complete alone took all it was sent", Box::new(move |r| {
        if "ietf" != r.dialect {
            return Ok(());
        }
        let rr = r.clone();
        let (_, ent, s) = sc(r, None, Some(Box::new(move |s, offset, body, last| {
            if offset != s.bytes.len() {
                return None;
            }
            s.bytes.extend_from_slice(body);
            s.complete = last;
            Some(said(204, ietf_done(&rr, last), None))
        })), chunked(1000, None), SESSION_SIZE)?;
        check(ent.send(bytes_src(session_content(18)), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?, "the entity")?;
        let s = s.borrow();
        eq(s.bytes == session_content(18), true, "held")?;
        eq((s.patches, s.reads), (5, 1), "appends and offset reads")
    }));

    let sc = script.clone();
    add("H32: an IETF upload whose target refuses it is over", Box::new(move |r| {
        if "ietf" != r.dialect {
            return Ok(());
        }
        for (status, nth) in [(403u16, 1usize), (422, 5)] {
            let rr = r.clone();
            let (cl, ent, s) = sc(r, None, Some(Box::new(move |s, _, body, _| {
                if nth != s.patches {
                    return None;
                }
                s.bytes.extend_from_slice(body);
                s.complete = true;
                Some(said(status, ietf_done(&rr, true), Some("{\"message\":\"refused\"}")))
            })), chunked(1000, None), SESSION_SIZE)?;
            let e = refused(ent.send(bytes_src(session_content(18)), Value::Noval, BinaryCtrl::default()))?;
            eq(e.status, i64::from(status), &e.msg)?;
            let again = conflicted(ent.send(bytes_src(session_content(18)), Value::Noval, BinaryCtrl::default()), "sent again")?;
            check(again.msg.contains(&format!("ended with HTTP {}", status)), &again.msg)?;
            eq((s.borrow().patches, s.borrow().reads), (nth, 1), "appends and offset reads")?;
            let text = ent.token().map_err(|e| e.msg)?.to_json();
            check(text.contains(&format!("\"refused\":{}", status)), &text)?;
            let token = RUSTCRATE::core::control::SessionToken::from_json(&text).map_err(|e| e.msg)?;
            eq(code(session_of(&cl, r).resume(&token)).as_str(), "binary_resume_invalid", "resume")?;
        }
        Ok(())
    }));

    let sc = script.clone();
    add("H32: an IETF upload that is complete before its last byte is refused", Box::new(move |r| {
        if "ietf" != r.dialect {
            return Ok(());
        }
        let early = |patches: usize, read: Option<ReadScript>, append: Option<AppendScript>| -> R {
            let (_, ent, s) = sc(r, read, append, chunked(1000, None), SESSION_SIZE)?;
            let e = conflicted(ent.send(bytes_src(session_content(18)), Value::Noval, BinaryCtrl::default()), "complete early")?;
            check(e.msg.contains("before its last byte"), &e.msg)?;
            let s = s.borrow();
            eq((s.patches, s.reads), (patches, 1), "appends and offset reads")
        };
        for stated in [vec![("upload-offset", "1000".to_string())], vec![]] {
            let rr = r.clone();
            early(1, None, Some(Box::new(move |_, _, _, _| {
                let mut hs = stated.clone();
                hs.extend(ietf_done(&rr, true));
                Some(said(204, hs, None))
            })))?;
        }
        let rr = r.clone();
        early(0, Some(Box::new(move |s| {
            let mut hs = vec![("upload-offset", "1000".to_string())];
            hs.extend(ietf_done(&rr, true));
            Some(said(200, hs, Some(&format!("{{\"id\":\"s1\",\"size\":{},\"offset\":1000}}", s.size))))
        })), None)
    }));

    let sc = script.clone();
    add("H32: a parameter on a header of the IETF dialect changes nothing", Box::new(move |r| {
        if "ietf" != r.dialect {
            return Ok(());
        }
        fn stated(s: &Script) -> Vec<(&'static str, String)> {
            vec![
                ("upload-offset", format!("{};a=1", s.bytes.len())),
                ("upload-length", format!("{};a", s.size)),
                ("upload-complete", format!("{};a=\"b;c\"", if s.complete { "?1" } else { "?0" })),
                ("upload-limit", "max-size=9000;a, max-append-size=2000;a=\"b\"".to_string()),
            ]
        }
        let (_, ent, s) = sc(r, Some(Box::new(|s| {
            Some(said(200, stated(s), Some(&format!("{{\"id\":\"s1\",\"offset\":{}}}", s.bytes.len()))))
        })), Some(Box::new(|s, offset, body, last| {
            if offset != s.bytes.len() {
                return None;
            }
            s.bytes.extend_from_slice(body);
            s.complete = last;
            Some(said(204, stated(s), None))
        })), Value::Noval, SESSION_SIZE)?;
        check(ent.send(bytes_src(session_content(18)), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?, "the entity")?;
        let s = s.borrow();
        eq(s.bytes == session_content(18), true, "held")?;
        eq((s.patches, s.reads), (3, 1), "appends and offset reads")
    }));

    let sc = script.clone();
    add("H33: a server that rewinds after every success fails within attempts", Box::new(move |r| {
        let rr = r.clone();
        let (_, ent, s) = sc(r, None, Some(Box::new(move |s, offset, body, _| {
            if 50 < s.patches {
                return None;
            }
            if 0 != offset {
                s.bytes.clear();
                return Some(said(409, vec![("upload-offset", "0".to_string())], None));
            }
            s.bytes = body.to_vec();
            let mut hs = vec![("upload-offset", s.bytes.len().to_string())];
            hs.extend(ietf_done(&rr, false));
            Some(said(204, hs, None))
        })), chunked(1000, Some(3)), SESSION_SIZE)?;
        conflicted(ent.send(bytes_src(session_content(19)), Value::Noval, BinaryCtrl::default()), "rewinds")?;
        let patches = s.borrow().patches;
        check(patches <= 6, &format!("appends sent: {}", patches))
    }));

    // Rust's failing callback is a panic: caught and dropped where it is
    // called, while the panic hook still reports it.
    let sc = script.clone();
    add("H22: a progress callback that throws, or rejects, changes nothing in send()", Box::new(move |r| {
        let mut kinds = vec!["bytes"];
        if has("stream") {
            kinds.push("stream");
        }
        for kind in kinds {
            let (cl, ent, s) = sc(r, None, None, chunked(1000, None), SESSION_SIZE)?;
            let src = if "bytes" == kind {
                bytes_src(session_content(20))
            } else {
                cl.binary().stream(std::io::Cursor::new(session_content(20)), Some(SESSION_SIZE as u64), None, None)
                    .map_err(|e| e.msg)?
            };
            let calls = Rc::new(std::cell::Cell::new(0));
            let counted = calls.clone();
            let ctrl = BinaryCtrl {
                progress: Some(Rc::new(move |_p: &Progress| {
                    counted.set(counted.get() + 1);
                    panic!("caller bug");
                })),
                ..Default::default()
            };
            check(ent.send(src, Value::Noval, ctrl).map_err(|e| e.msg)?, kind)?;
            eq(s.borrow().bytes == session_content(20), true, kind)?;
            eq(s.borrow().reads, 1, kind)?;
            check(0 < calls.get(), kind)?;
        }
        Ok(())
    }));

    let fe = first.clone();
    add("H22: a progress callback that throws does not cut a put()'s body", Box::new(move |r| {
        let found = slots();
        let Some(write) = found.write.first() else { return Ok(()) };
        if r.entity != fe {
            return Ok(());
        }
        let content = vec![7u8; 70000];
        let file = tmpdir().join("up.bin");
        std::fs::write(&file, &content).unwrap();
        let mut kinds = Vec::new();
        if has("stream") {
            kinds.push("stream");
        }
        if has("fs") {
            kinds.push("path");
        }
        for kind in kinds {
            let (cl, arrived) = plan_client();
            let src = if "stream" == kind {
                cl.binary().stream(std::io::Cursor::new(content.clone()), Some(content.len() as u64), None, None)
            } else {
                cl.binary().path(&file.to_string_lossy(), None, None)
            }
            .map_err(|e| e.msg)?;
            let ctrl = BinaryCtrl { progress: Some(Rc::new(|_p: &Progress| panic!("caller bug"))), ..Default::default() };
            check(handle(&cl, write).put(src, Value::Noval, ctrl).map_err(|e| e.msg)?, kind)?;
            eq(arrived.borrow().clone(), vec![content.len()], kind)?;
        }
        Ok(())
    }));

    let sc = script.clone();
    add("H35: send() lets the caller's stream go, whatever the end", Box::new(move |r| {
        if !has("stream") {
            return Ok(());
        }
        for status in [410u16, 413] {
            let (cl, ent, _) = sc(r, None, Some(Box::new(move |_, _, _, _| Some(said(status, vec![], Some("{}"))))),
                chunked(1000, None), SESSION_SIZE)?;
            let (reader, gone) = watched(session_content(0));
            let src = cl.binary().stream(reader, Some(SESSION_SIZE as u64), None, None).map_err(|e| e.msg)?;
            refused(ent.send(src, Value::Noval, BinaryCtrl::default()))?;
            check(gone.get(), &format!("{}: the caller's stream was kept", status))?;
        }
        let (cl, ent, _) = sc(r, Some(Box::new(|_| Some(said(410, vec![], Some("{}"))))), None, Value::Noval, SESSION_SIZE)?;
        let (reader, gone) = watched(session_content(0));
        let src = cl.binary().stream(reader, Some(SESSION_SIZE as u64), None, None).map_err(|e| e.msg)?;
        eq(code(ent.send(src, Value::Noval, BinaryCtrl::default())).as_str(), "binary_session_expired", "code")?;
        check(gone.get(), "the unread stream was kept")?;

        let (cl, ent, s) = sc(r, None, None, chunked(1000, None), 3000)?;
        let (reader, gone) = watched(session_content(0));
        let src = cl.binary().stream(reader, None, None, None).map_err(|e| e.msg)?;
        check(ent.send(src, o(vec![("size", n(3000))]), BinaryCtrl::default()).map_err(|e| e.msg)?, "the entity")?;
        eq(s.borrow().bytes.len(), 3000, "held")?;
        check(gone.get(), "the longer stream was kept after the send")
    }));

    // A session the server dropped after its first append, and its token.
    let dropped = {
        let sc = script.clone();
        move |r: &SessionRef, content: Vec<u8>|
            -> Result<(Rc<RefCell<Script>>, RUSTCRATE::core::control::SessionToken), String> {
            let (_, ent, s) = sc(r, None, Some(Box::new(|s, _, _, _| if 2 == s.patches { Some(said(500, vec![], Some("{}"))) } else { None })),
                chunked(1000, Some(1)), SESSION_SIZE)?;
            refused(ent.send(bytes_src(content), Value::Noval, BinaryCtrl::default()))?;
            let token = RUSTCRATE::core::control::SessionToken::from_json(&ent.token().map_err(|e| e.msg)?.to_json())
                .map_err(|e| e.msg)?;
            Ok((s, token))
        }
    };
    let dropped = Rc::new(dropped);

    let (sc, dr) = (script.clone(), dropped.clone());
    add("H36: a resumed session refuses a source of another size", Box::new(move |r| {
        let (s, token) = dr(r, session_content(21))?;
        eq(token.offset, 1000, "offset")?;
        let again = session_of(&scripted_client(r, &s, None, None, Value::Noval), r);
        let patches = s.borrow().patches;
        let bigger = [session_content(21), session_content(21)].concat();
        let resumed = again.resume(&token).map_err(|e| e.msg)?;
        eq(code(resumed.send(bytes_src(bigger), Value::Noval, BinaryCtrl::default())).as_str(), "binary_resume_invalid", "bigger")?;
        let resumed = again.resume(&token).map_err(|e| e.msg)?;
        eq(code(resumed.send(bytes_src(session_content(21)), o(vec![("size", n(6000))]), BinaryCtrl::default())).as_str(),
            "binary_resume_invalid", "size option")?;
        eq(s.borrow().patches, patches, "appends")?;

        let (_, ent, fresh) = sc(r, None, None, Value::Noval, SESSION_SIZE)?;
        eq(code(ent.send(bytes_src(session_content(21)), o(vec![("size", n(6000))]), BinaryCtrl::default())).as_str(),
            "binary_source_refused", "fresh")?;
        let (_, ent, told) = sc(r, Some(Box::new(|s| Some(said(200,
            vec![("upload-offset", "0".to_string()), ("upload-length", "6000".to_string())],
            Some(&format!("{{\"id\":\"s1\",\"size\":{},\"offset\":0}}", s.size)))))), None, Value::Noval, SESSION_SIZE)?;
        eq(code(ent.send(bytes_src(session_content(21)), Value::Noval, BinaryCtrl::default())).as_str(),
            "binary_source_refused", "told")?;
        let out = eq(fresh.borrow().patches + told.borrow().patches, 0, "appends");
        out
    }));

    let dr = dropped.clone();
    add("H36: a resumed session refuses a source of other content, and takes its own", Box::new(move |r| {
        let (s, token) = dr(r, session_content(22))?;
        eq(token.sha256.clone(), Some(sha256_of(&session_content(22)[..1000])), "digest")?;
        let again = session_of(&scripted_client(r, &s, None, None, chunked(1000, None)), r);
        let patches = s.borrow().patches;
        let other = again.resume(&token).map_err(|e| e.msg)?;
        eq(code(other.send(bytes_src(session_content(23)), Value::Noval, BinaryCtrl::default())).as_str(),
            "binary_resume_invalid", "other content")?;
        eq(s.borrow().patches, patches, "appends")?;
        let resumed = again.resume(&token).map_err(|e| e.msg)?;
        check(resumed.send(bytes_src(session_content(22)), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?, "the entity")?;
        eq(s.borrow().bytes == session_content(22), true, "held")?;
        eq(resumed.token().map_err(|e| e.msg)?.sha256, Some(sha256_of(&session_content(22))), "the whole file's digest")
    }));

    add("H39: a token naming credentials, another scheme or an unlisted origin is refused", Box::new(move |r| {
        let token = |url: Option<&str>, offset: u64, sha: Option<&str>| RUSTCRATE::core::control::SessionToken {
            entity: r.entity.clone(),
            dialect: r.dialect.clone(),
            matched: [("id".to_string(), "s1".to_string())].into_iter().collect(),
            offset,
            size: Some(10),
            url: url.map(String::from),
            sha256: sha.map(String::from),
            ..Default::default()
        };
        let cl = client_at("http://api.test", o(vec![("hosts", Value::list(vec![Value::str("cdn.test")]))]), Value::Noval);
        let ent = session_of(&cl, r);
        for (what, t) in [
            ("userinfo", token(Some("http://user:pw@api.test/upload/s1"), 0, None)),
            ("ftp", token(Some("ftp://api.test/upload/s1"), 0, None)),
            ("ftp listed", token(Some("ftp://cdn.test/upload/s1"), 0, None)),
            ("javascript", token(Some("javascript:alert(1)"), 0, None)),
            ("unlisted", token(Some("http://elsewhere.test/upload/s1"), 0, None)),
            ("offset", token(None, 11, None)),
            ("digest", token(None, 0, Some("not a digest"))),
        ] {
            eq(code(ent.resume(&t)).as_str(), "binary_resume_invalid", what)?;
        }
        for url in ["http://api.test/upload/s1", "https://cdn.test/upload/s1"] {
            let resumed = ent.resume(&token(Some(url), 0, None)).map_err(|e| e.msg)?;
            eq(resumed.token().map_err(|e| e.msg)?.url, Some(url.to_string()), url)?;
        }
        Ok(())
    }));

    add("H39: a session whose Location is a query alone keeps the path of its create", Box::new(move |r| {
        let s = Rc::new(RefCell::new(Script { location: Some("?upload_id=s1".to_string()), ..Default::default() }));
        let cl = scripted_client(r, &s, None, None, Value::Noval);
        let ent = opened(&cl, r, SESSION_SIZE)?;
        let asked = s.borrow().asked.clone();
        let want = format!("{}?upload_id=s1", asked.split('?').next().unwrap_or(""));
        eq(ent.token().map_err(|e| e.msg)?.url, Some(want), "url")
    }));

    add("H39: resume() makes the token's URL and record a secret of the client", Box::new(move |r| {
        let cl = client_at("http://api.test", Value::Noval, Value::Noval);
        let url = "http://api.test/upload/s1?sig=CAPSIG-r5t6y7u8i9";
        let id = "CAPID-o9i8u7y6t5";
        session_of(&cl, r)
            .resume(&RUSTCRATE::core::control::SessionToken {
                entity: r.entity.clone(),
                dialect: r.dialect.clone(),
                matched: [("id".to_string(), id.to_string())].into_iter().collect(),
                url: Some(url.to_string()),
                ..Default::default()
            })
            .map_err(|e| e.msg)?;
        let seen = RUSTCRATE::utility::voxgigstruct::jsonify(
            &cl.get_utility().clean(&cl.get_root_ctx(), &jo(vec![("url", Value::str(url)), ("id", Value::str(id))])), None);
        check(!seen.contains("CAPSIG") && !seen.contains(id), &seen)
    }));

    let sc = script.clone();
    add("H39: an append limit below the floor is refused; a limit of zero is none", Box::new(move |r| {
        if "ietf" != r.dialect {
            return Ok(());
        }
        for (limit, patches) in [("500", 0), ("0", 5)] {
            let rr = r.clone();
            let (_, ent, s) = sc(r, Some(Box::new(move |s| {
                let mut hs = vec![("upload-offset", s.bytes.len().to_string()),
                    ("upload-limit", format!("max-append-size={}", limit))];
                hs.extend(ietf_done(&rr, s.complete));
                Some(said(200, hs, Some(&format!("{{\"id\":\"s1\",\"size\":{},\"offset\":{}}}", s.size, s.bytes.len()))))
            })), None, chunked(1000, None), SESSION_SIZE)?;
            let sent = ent.send(bytes_src(session_content(24)), Value::Noval, BinaryCtrl::default());
            if "500" == limit {
                let e = conflicted(sent, "limit")?;
                check(e.msg.contains("500"), &e.msg)?;
            } else {
                sent.map_err(|e| e.msg)?;
            }
            eq(s.borrow().patches, patches, &format!("max-append-size={}", limit))?;
        }
        Ok(())
    }));

    let sc = script.clone();
    add("a chunk option of 0 takes the default chunk", Box::new(move |r| {
        let (_, ent, s) = sc(r, None, None, chunked(0, None), SESSION_SIZE)?;
        ent.send(bytes_src(session_content(25)), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
        eq(s.borrow().patches, 1, "appends")?;
        let out = eq(s.borrow().bytes == session_content(25), true, "held");
        out
    }));

    add("a source in a field the operation does not declare binary is refused, unsent", Box::new(move |r| {
        let s = Rc::new(RefCell::new(Script::default()));
        let cl = scripted_client(r, &s, None, None, Value::Noval);
        let made = session_of(&cl, r).create(
            o(vec![("size", n(5))]),
            OpWith::sources(vec![("note".to_string(), bytes_src(b"x".to_vec()))]),
        );
        eq(code(made).as_str(), "binary_source_refused", "code")?;
        let out = eq(s.borrow().size, 0, "the create was sent");
        out
    }));

    let fe = first.clone();
    add("a source that changes, says more than it has, or is spent is refused", Box::new(move |r| {
        let found = slots();
        let Some(write) = found.write.first() else { return Ok(()) };
        if r.entity != fe {
            return Ok(());
        }
        let (cl, arrived) = plan_client();
        if has("stream") {
            let more = cl.binary().stream(std::io::Cursor::new(vec![0u8; 4000]), Some(3000), None, None).map_err(|e| e.msg)?;
            let e = refused(handle(&cl, write).put(more, Value::Noval, BinaryCtrl::default()))?;
            eq(e.code.as_str(), "binary_source_refused", "more")?;
            check(e.msg.contains("more than the 3000 bytes"), &e.msg)?;

            arrived.borrow_mut().clear();
            let once = cl.binary().stream(std::io::Cursor::new(vec![0u8; 100]), Some(100), None, None).map_err(|e| e.msg)?;
            handle(&cl, write).put(once.clone(), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
            eq(code(handle(&cl, write).put(once, Value::Noval, BinaryCtrl::default())).as_str(), "binary_source_spent", "once")?;
            eq(arrived.borrow().clone(), vec![100], "arrived")?;
        }
        if has("fs") {
            let file = tmpdir().join("grows.bin");
            std::fs::write(&file, vec![1u8; 3000]).unwrap();
            let named = cl.binary().path(&file.to_string_lossy(), None, None).map_err(|e| e.msg)?;
            let mut f = std::fs::OpenOptions::new().append(true).open(&file).unwrap();
            f.write_all(&[2u8; 10]).unwrap();
            drop(f);
            let e = refused(handle(&cl, write).put(named, Value::Noval, BinaryCtrl::default()))?;
            eq(e.code.as_str(), "binary_source_refused", "changed")?;
            check(e.msg.contains("changed size"), &e.msg)?;
        }
        Ok(())
    }));

    out
}

// A client whose transport reads each body as a transport would and keeps its
// length.
fn plan_client() -> (codec_entities::Client, Rc<RefCell<Vec<usize>>>) {
    let cl = client_at("http://api.test", Value::Noval, Value::Noval);
    let arrived = Rc::new(RefCell::new(Vec::new()));
    let seen = arrived.clone();
    let util = cl.get_root_ctx().util();
    *util.fetcher.borrow_mut() = Rc::new(move |ctx, _url, def| {
        let at = {
            let mut a = seen.borrow_mut();
            a.push(usize::MAX);
            a.len() - 1
        };
        let body = sent_body(ctx, def)?;
        seen.borrow_mut()[at] = body.len();
        Ok(json_ok())
    });
    (cl, arrived)
}

#[test]
fn binary_session() {
    let _cleanup = Cleanup;
    if nothing(&slots()) || lacking("session", sessions().is_empty().then_some("this SDK declares no upload session")) {
        return;
    }
    let found = sessions();
    let net = session_listener(&found);
    let cases = session_cases(&net, &found);
    let mut run: Vec<(String, Box<dyn Fn() -> R>)> = Vec::new();
    for f in &found {
        for (name, case) in &cases {
            let named = name.starts_with("send() names");
            if named == has(session_plugin(f)) || (HELD_ARGUMENTS == name && session_args(f).is_empty()) {
                continue;
            }
            let (f, net, case) = (f.clone(), net.clone(), case.clone());
            run.push((format!("{} ({}): {}", f.entity, f.dialect, name), Box::new(move || {
                {
                    let mut s = net.state.lock().unwrap();
                    s.fault.clear();
                    s.patches.clear();
                    s.reads = 0;
                }
                case(&f)
            })));
        }
    }
    run_block("session", run);
}
