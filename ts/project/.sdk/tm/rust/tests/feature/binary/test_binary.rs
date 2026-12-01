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
use RUSTCRATE::core::control::{BinaryCtrl, Progress};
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
        _ => p.digest.is_some(),
    }
}

fn client(net: &Net, opts: Value, sdkopts: Value) -> codec_entities::Client {
    let binary = jo(vec![("active", Value::Bool(true))]);
    if let Value::Map(m) = &opts {
        for (k, v) in m.borrow().iter() {
            setp(&binary, k, v.clone());
        }
    }
    let all = jo(vec![("base", Value::str(net.base.clone())), ("feature", jo(vec![("binary", binary)]))]);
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

fn tmpdir() -> std::path::PathBuf {
    let mut bytes = [0u8; 8];
    getrandom::getrandom(&mut bytes).unwrap();
    let dir = std::env::temp_dir().join(format!("binary-test-{}", bytes.iter().map(|b| format!("{:02x}", b)).collect::<String>()));
    std::fs::create_dir_all(&dir).unwrap();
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
        add("a progress callback that panics is not caught, and leaves no partial file", Box::new(move |net| {
            let dir = tmpdir();
            let ctrl = BinaryCtrl {
                progress: Some(Rc::new(|_p: &Progress| panic!("the progress callback broke"))),
                ..Default::default()
            };
            let h = handle(&client(net, Value::Noval, Value::Noval), &sl);
            let target = dir.join("x.bin").to_string_lossy().to_string();
            let unwound = catch_unwind(AssertUnwindSafe(|| h.save(&target, Value::Noval, ctrl)));
            check(unwound.is_err(), "the panic reached the caller")?;
            eq(listing(&dir), Vec::<String>::new(), "listing")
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
        add("a source that fails mid-send under its transfer limits reports its own error", Box::new(move |net| {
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
            check(err.msg.contains("the source broke mid-send"), &err.msg)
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
    use RUSTCRATE::feature::binary::{disposition_name, offered_digest, safe_name};
    assert_eq!(safe_name("../../etc/passwd").as_deref(), Some("passwd"));
    assert_eq!(safe_name("CON.wav").as_deref(), Some("_CON.wav"));
    assert_eq!(safe_name("com1").as_deref(), Some("_com1"));
    assert_eq!(safe_name("a. . "), Some("a".to_string()));
    assert_eq!(safe_name(".."), None);
    assert_eq!(disposition_name("attachment; filename=\"a\\\"b.wav\"").as_deref(), Some("ab.wav"));
    assert_eq!(disposition_name("attachment; filename=\"x.bin\"; filename*=UTF-8''caf%C3%A9.bin").as_deref(), Some("café.bin"));
    assert_eq!(offered_digest("md5=:AAA=:, sha-256=:BBB=:"), Some(("sha-256".to_string(), "BBB=".to_string())));
    assert_eq!(offered_digest("sha-256=:A=:,sha-512=:B=:").map(|d| d.0), Some("sha-512".to_string()));
    assert_eq!(offered_digest("md5=:AAA=:"), None);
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
