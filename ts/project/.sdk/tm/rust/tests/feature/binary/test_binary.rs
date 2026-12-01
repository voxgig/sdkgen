// Every binary slot this SDK has, moved through the binary feature against a
// local listener that honours ranges and validators, serves digests and a
// file name, and misbehaves when a case asks it to. The slots come from the
// client's own config; the entities from the generated table beside the
// codec suite.

#![allow(dead_code)]

#[path = "../../codec_entities/mod.rs"]
mod codec_entities;

use std::cell::RefCell;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::rc::Rc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

use codec_entities::{entity, new_client, CodecEntity, Handle};
use RUSTCRATE::core::control::{BinaryCtrl, DigestInfo, Progress, ResumeToken};
use RUSTCRATE::core::helpers::{get_str, getp, jo, setp};
use RUSTCRATE::core::types::FetcherFn;
use RUSTCRATE::feature::binary::plugin::plugins;
use RUSTCRATE::utility::binary::Sink;
use RUSTCRATE::utility::clean::base64_encode;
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

fn read_request(reader: &mut BufReader<TcpStream>) -> std::io::Result<Arrived> {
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

fn params(point: &Value) -> Value {
    let out = Value::empty_map();
    for part in strs(&getp(point, "parts")) {
        if let Value::Str(s) = part {
            if s.starts_with('{') && s.ends_with('}') && 2 < s.len() {
                setp(&out, &s[1..s.len() - 1], Value::str("p1"));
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

fn slots() -> Found {
    let config = make_config();
    let entmap = getp(&config, "entity");
    let mut out = Found { read: Vec::new(), write: Vec::new(), multipart: Vec::new() };
    for ename in keys(&entmap) {
        let ops = getp(&getp(&entmap, &ename), "op");
        for opname in keys(&ops) {
            for point in strs(&getp(&getp(&ops, &opname), "points")) {
                let slot = get_str(&getp(&point, "select"), "$action").unwrap_or_default();
                let one = Slot { entity: ename.clone(), slot: slot.clone(), op: opname.clone(), point: point.clone() };
                let res = getp(&point, "response");
                let body = getp(&point, "body");
                let binary = |v: &Value| getp(v, "binary") == Value::Bool(true);
                let kind = |v: &Value| get_str(v, "kind").unwrap_or_default();
                if "load" == opname && "raw" == kind(&res) && binary(&res) {
                    out.read.push(one.clone());
                }
                let writes = ["update", "patch", "create"].contains(&opname.as_str());
                if writes && "raw" == kind(&body) && binary(&body)
                    && !out.write.iter().any(|w| w.entity == ename && w.slot == slot)
                {
                    out.write.push(one.clone());
                }
                if writes && "multipart" == kind(&body) && strs(&getp(&body, "fields")).iter().any(binary) {
                    out.multipart.push(one);
                }
            }
        }
    }
    out
}

fn has(plugin: &str) -> bool {
    let p = plugins();
    match plugin {
        "stream" => p.stream.is_some(),
        "fs" => p.fs.is_some(),
        "resume" => p.resume.is_some(),
        _ => p.digest.is_some(),
    }
}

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
    let all = jo(vec![("base", Value::str(base)), ("feature", jo(vec![("binary", binary)]))]);
    if let Value::Map(m) = &sdkopts {
        for (k, v) in m.borrow().iter() {
            setp(&all, k, v.clone());
        }
    }
    new_client(all)
}

fn ent(client: &codec_entities::Client, s: &Slot) -> CodecEntity {
    let e = entity(client, &s.entity).expect("the generated table names the entity");
    (e.set)(params(&s.point));
    e
}

fn handle(client: &codec_entities::Client, s: &Slot) -> Box<dyn Handle> {
    let e = ent(client, s);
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
    add("past maxBuffer is refused in memory", Box::new(move |net| {
        let h = handle(&client(net, Value::Noval, o(vec![("maxBuffer", n(100))])), &sl);
        eq(code(h.bytes(Value::Noval, BinaryCtrl::default())), "binary_too_large".into(), "refused")
    }));

    let sl = s.clone();
    add("past maxBuffer with no declared length is refused as it arrives", Box::new(move |net| {
        net.fault("chunked", None);
        let h = handle(&client(net, Value::Noval, o(vec![("maxBuffer", n(100))])), &sl);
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
    add("requireDigest refuses a file with no digest", Box::new(move |net| {
        net.fault("nodigest", None);
        let h = handle(&client(net, o(vec![("requireDigest", Value::Bool(true))]), Value::Noval), &sl);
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
        add("an undeclared length past maxBytes fails, and leaves no partial file", Box::new(move |net| {
            net.fault("chunked", None);
            let dir = tmpdir();
            let h = handle(&client(net, o(vec![("maxBytes", n(100))]), Value::Noval), &sl);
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
        add("a stream source past maxBuffer still moves, unbuffered", Box::new(move |net| {
            let cl = client(net, Value::Noval, o(vec![("maxBuffer", n(1024))]));
            let h = handle(&cl, &sl);
            let body: Vec<u8> = (0..64u8).flat_map(|i| vec![i; 512]).collect();
            let src = cl.binary().stream(std::io::Cursor::new(body), None, None, None).map_err(|e| e.msg)?;
            h.put(src, Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
            let got = net.arrivals()[0].body.clone();
            eq((got.len(), got.last().copied()), (64 * 512, Some(63)), "arrived")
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
    if !has("fs") && !has("stream") {
        return Vec::new();
    }
    let lab = label(s);
    let field = strs(&getp(&getp(&s.point, "body"), "fields"))
        .into_iter()
        .find(|f| getp(f, "binary") == Value::Bool(true))
        .and_then(|f| get_str(&f, "name"))
        .unwrap_or_default();
    let mut content = b"part\x00\xff".to_vec();
    content.extend_from_slice(lab.as_bytes());
    let sl = s.clone();
    vec![(format!("{}: a multipart body streams its file part", lab), Box::new(move |net: &Net| {
        let cl = client(net, Value::Noval, Value::Noval);
        let src = if has("fs") {
            let path = tmpdir().join("part.bin");
            std::fs::write(&path, &content).unwrap();
            cl.binary().path(&path.to_string_lossy(), None, Some("application/octet-stream")).map_err(|e| e.msg)?
        } else {
            cl.binary().stream(std::io::Cursor::new(content.clone()), None, Some("part.bin"), None).map_err(|e| e.msg)?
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

// An SDK built with every feature need not declare a binary slot. libtest
// has no runtime skip, so each test returns early and the suite says so once;
// the binary lane requires the `ran` line, so a skip there still fails it.
fn no_slot(found: &Found) -> bool {
    static SAID: std::sync::Once = std::sync::Once::new();
    let none = found.read.is_empty() && found.write.is_empty() && found.multipart.is_empty();
    if none {
        SAID.call_once(|| println!("binary: skipped, this SDK declares no binary slot"));
    }
    none
}

#[test]
fn binary_slots_move_through_the_feature() {
    let _cleanup = Cleanup;
    let found = slots();
    if no_slot(&found) {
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
    RUSTCRATE::test_sdk(testopts, jo(vec![("feature", jo(vec![("binary", jo(vec![("active", Value::Bool(true))]))]))]))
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
            let h = handle(&cl, &sl);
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
                let h = handle(&cl, &sl);
                h.put(cl.binary().bytes(c.clone(), None, None), o(vec![("digest", Value::str("sha-256"))]), BinaryCtrl::default()).map_err(|e| e.msg)?;
                eq(h.bytes(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?, c.clone(), "read back")
            }));
        }
        if has("stream") {
            let (sl, rd, c) = (s.clone(), read.clone(), content.clone());
            add(s, "put() of a stream source stores it whole", Box::new(move || {
                let cl = offline(&rd, None);
                let h = handle(&cl, &sl);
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
    if no_slot(&found) {
        return;
    }
    let cases = store_cases(&found);
    assert!(!cases.is_empty(), "no binary slot was found");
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
                let opts = o(vec![("maxBytes", Value::Num(bad)), ("idle", Value::Num(bad)), ("connect", Value::Num(bad))]);
                let h = handle(&via(fetch, opts), &rd);
                let got = if has("stream") {
                    let mut all = Vec::new();
                    h.stream(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?.read_to_end(&mut all).map_err(|e| e.to_string())?;
                    all
                } else {
                    h.bytes(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?
                };
                eq(got.len(), f.len(), &format!("maxBytes {}", bad))?;
                let (t, f3) = (ty.clone(), f.clone());
                let (fetch, _) = scripted(move |_, _, _| ans(200, t(&[]), Some(&f3[..])));
                let cl = client_at("http://api.test", Value::Noval,
                    jo(vec![("maxBuffer", Value::Num(bad)), ("system", jo(vec![("fetch", fetch)]))]));
                eq(handle(&cl, &rd).bytes(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?.len(), f.len(), &format!("maxBuffer {}", bad))?;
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
                let h = handle(&via(fetch, o(vec![("identity", Value::Bool(false)), ("requireDigest", Value::Bool(require))])), &rd);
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
    assert!(!cases.is_empty(), "no binary slot was found");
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
    if no_slot(&found) {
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
        if !getp(&getp(&make_config(), "feature"), "netsim").is_nullish() {
            let (rd, net) = (read.clone(), listen(vec![(url_of(&read.point), media.clone())]));
            add("H38: a simulated body fault touches a transfer and nothing else", Box::new(move || {
                let faults = o(vec![("cut", o(vec![("after", n(10))])), ("corrupt", o(vec![("at", n(2))]))]);
                let cl = new_client(o(vec![
                    ("base", Value::str(net.base.clone())),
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
                let opts = || o(vec![("idle", n(200))]);
                let wait = || std::thread::sleep(std::time::Duration::from_millis(300));
                let mut reader = handle(&client_at(&base, opts(), Value::Noval), &rd).stream(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
                let (mut got, mut chunk) = (0, vec![0u8; 65536]);
                loop {
                    let k = reader.read(&mut chunk).map_err(|e| e.to_string())?;
                    if 0 == k {
                        break;
                    }
                    got += k;
                    wait();
                }
                eq(got, CUT, "stream")?;
                let mut piped = 0;
                let mut slow = |c: &[u8]| -> std::io::Result<()> {
                    piped += c.len();
                    wait();
                    Ok(())
                };
                handle(&client_at(&base, opts(), Value::Noval), &rd).pipe(Sink::Callback(&mut slow), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
                eq(piped, CUT, "pipe")?;
                let mut unread = handle(&client_at(&base, opts(), Value::Noval), &rd).stream(Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
                std::thread::sleep(std::time::Duration::from_millis(500));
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
    out
}

#[test]
fn binary_transport() {
    let _cleanup = Cleanup;
    let found = slots();
    if no_slot(&found) {
        return;
    }
    run_block("transport", transport_cases(&found));
}


// A save() that survives a broken body, against a listener that serves one
// file per version, honours ranges and If-Range, and cuts each answer where
// a case says; and the same loop against the test feature's faults.
const RESUME_SIZE: usize = 70000;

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
        h("repr-digest", &sha("sha-256", &body)),
    ];
    let range = req.header("range").and_then(|r| {
        let (a, b) = r.strip_prefix("bytes=")?.split_once('-')?;
        let start = a.parse::<usize>().ok()?;
        let end = if b.is_empty() { RESUME_SIZE - 1 } else { b.parse::<usize>().ok()? };
        Some((start, end))
    });
    let honour = range.is_some() && !plan.norange && req.header("if-range").map_or(true, |t| t == tag);
    let (status, part) = match range {
        Some((start, end)) if honour || plan.lie => {
            headers.push(h("content-range", &format!("bytes {}-{}/{}", start, end, RESUME_SIZE)));
            ("206 Partial Content", body[start..=end].to_vec())
        }
        _ => ("200 OK", body),
    };
    headers.push(h("content-length", &part.len().to_string()));
    match cut {
        None => respond(&mut out, status, &headers, &part),
        Some(n) => {
            respond(&mut out, status, &headers, &part[..n.min(part.len())])?;
            std::thread::sleep(std::time::Duration::from_millis(20));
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
            RUSTCRATE::test_sdk(testopts, jo(vec![("feature", jo(vec![("binary", jo(vec![("active", Value::Bool(true))]))]))]))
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
    if no_slot(&found) {
        return;
    }
    let Some(read) = found.read.first().cloned() else {
        println!("binary: resume ran 0 case(s), 0 failed");
        return;
    };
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

type Reply = (Value, Option<Streamed>);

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
            let require = || o(vec![("requireDigest", Value::Bool(true))]);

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

        let hard = victim.with_extension("hard");
        if std::fs::hard_link(&k.part, &hard).is_ok() {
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
        eq(h.token().map_err(|e| e.msg)?, Some(token.clone()), "token")?;
        h.save(&path_of(&dir, "b.bin"), Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
        eq(h.token().map_err(|e| e.msg)?, Some(token.clone()), "kept by a later save")?;
        h.save_resume(&path_of(&dir, "a.bin"), &token, Value::Noval, BinaryCtrl::default()).map_err(|e| e.msg)?;
        eq(std::fs::read(dir.join("a.bin")).unwrap_or_default() == rfull(), true, "the whole file")?;
        eq(h.token().map_err(|e| e.msg)?, None, "token after the resume")?;
        eq(listing(&dir), vec!["a.bin".to_string(), "b.bin".to_string()], "listing")
    }));
    out
}
