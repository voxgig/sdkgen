// Every form, multipart and raw point this SDK has, driven through a real
// entity operation against a local listener that decodes what arrives. The
// cases come from the client's own config; the entities they run on come
// from the generated table in codec_entities.

#![allow(dead_code)]

mod codec_entities;
mod common;

use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::rc::Rc;
use std::sync::{Arc, Mutex};

use codec_entities::{entity, new_client, CodecEntity};
use RUSTCRATE::core::helpers::{get_str, getp, ja, jo, setp};
use RUSTCRATE::{bytes_value, make_config, BinarySource, OpWith, Value};

#[derive(Clone, Default)]
struct Answer {
    ty: String,
    body: Vec<u8>,
}

#[derive(Clone)]
struct Arrived {
    method: String,
    headers: Vec<(String, String)>,
    body: Vec<u8>,
}

impl Arrived {
    fn header(&self, name: &str) -> String {
        self.headers
            .iter()
            .find(|(k, _)| k.eq_ignore_ascii_case(name))
            .map(|(_, v)| v.clone())
            .unwrap_or_default()
    }
}

#[derive(Clone)]
struct Net {
    answer: Arc<Mutex<Answer>>,
    arrivals: Arc<Mutex<Vec<Arrived>>>,
}

impl Net {
    fn answer(&self, ty: &str, body: &[u8]) {
        *self.answer.lock().unwrap() = Answer { ty: ty.to_string(), body: body.to_vec() };
    }

    fn arrived(&self) -> Arrived {
        let all = self.arrivals.lock().unwrap();
        assert!(!all.is_empty(), "nothing arrived");
        all[all.len() - 1].clone()
    }
}

fn serve(stream: TcpStream, net: &Net) -> std::io::Result<()> {
    let mut reader = BufReader::new(stream.try_clone()?);
    let mut line = String::new();
    reader.read_line(&mut line)?;
    let method = line.split(' ').next().unwrap_or("").to_string();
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
    let length = headers
        .iter()
        .find(|(k, _)| k == "content-length")
        .and_then(|(_, v)| v.parse::<usize>().ok())
        .unwrap_or(0);
    let mut body = vec![0u8; length];
    reader.read_exact(&mut body)?;
    net.arrivals.lock().unwrap().push(Arrived { method, headers, body });

    let answer = net.answer.lock().unwrap().clone();
    let ty = if answer.ty.is_empty() { "application/json".to_string() } else { answer.ty };
    let mut out = stream;
    write!(
        out,
        "HTTP/1.1 200 OK\r\ncontent-type: {}\r\ncontent-length: {}\r\nconnection: close\r\n\r\n",
        ty,
        answer.body.len()
    )?;
    out.write_all(&answer.body)?;
    out.flush()
}

fn listen() -> (String, Net) {
    let listener = TcpListener::bind("127.0.0.1:0").expect("a local listener");
    let base = format!("http://{}", listener.local_addr().unwrap());
    let net = Net { answer: Arc::default(), arrivals: Arc::default() };
    let served = net.clone();
    std::thread::spawn(move || {
        for stream in listener.incoming().flatten() {
            let _ = serve(stream, &served);
        }
    });
    (base, net)
}

fn content(name: &str) -> Vec<u8> {
    let mut out = format!("file:{}", name).into_bytes();
    out.extend_from_slice(&[0, 0xFF, b'\r', b'\n', b'-', b'-']);
    out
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

// Headers that state a transfer's length, coding, range or condition. A value of a
// test's own there would spoil it, so a point that requires one goes without.
const TRANSFER_HEADERS: [&str; 7] =
    ["accept-encoding", "content-length", "if-match", "if-none-match", "if-range", "range", "transfer-encoding"];

// What a call on the point must carry: its path parameters, and the fields
// its selector requires to exist.
fn params(point: &Value) -> Value {
    let out = Value::empty_map();
    for part in strs(&getp(point, "parts")) {
        for piece in part.as_str().unwrap_or("").split('{').skip(1) {
            if let Some((name, _)) = piece.split_once('}') {
                setp(&out, name, Value::str("p1"));
            }
        }
    }
    for arg in strs(&getp(&getp(point, "args"), "params")) {
        if let Some(name) = get_str(&arg, "name") {
            setp(&out, &name, Value::str("p1"));
        }
    }
    let left: Vec<String> = strs(&getp(&getp(point, "args"), "header")).iter()
        .filter(|arg| get_str(arg, "orig").or_else(|| get_str(arg, "name"))
            .is_some_and(|wire| TRANSFER_HEADERS.contains(&wire.to_lowercase().as_str())))
        .filter_map(|arg| get_str(arg, "name"))
        .collect();
    for name in strs(&getp(&getp(point, "select"), "exist")) {
        if let Value::Str(name) = name {
            if getp(&out, &name).is_noval() && !left.contains(&name) {
                setp(&out, &name, Value::str("p1"));
            }
        }
    }
    out
}

// The entity's binary slots as its generated table names them (name, read,
// write): the generator's own definition.
fn slots_of(ename: &str) -> Vec<(&'static str, bool, bool)> {
    entity(&new_client(jo(vec![("base", Value::str("http://api.test")), ("auth", jo(vec![("active", Value::Bool(false))]))])), ename).map(|e| e.slots).unwrap_or_default()
}

// The operation and the point a slot moves through, by way: of several
// operations that send its file, the handle sends by the first.
fn slot_way(ops: &Value, slot: &str, read: bool) -> Option<(&'static str, Value)> {
    let side = if read { "response" } else { "body" };
    let opnames: &[&'static str] = if read { &["load"] } else { &["update", "patch", "create"] };
    opnames.iter().find_map(|opname| {
        strs(&getp(&getp(ops, opname), "points")).into_iter().find(|p| {
            let part = getp(p, side);
            Some("raw".to_string()) == get_str(&part, "kind") && getp(&part, "binary") == Value::Bool(true)
                && action(p).unwrap_or_default() == slot
        }).map(|p| (*opname, p))
    })
}

// The point a slot moves through, by way, unless it is left out.
fn slot_point(ops: &Value, slot: &str, read: bool) -> Option<Value> {
    let (opname, point) = slot_way(ops, slot, read)?;
    if transfer_header(ops, opname, &point).is_some() { None } else { Some(point) }
}

// The transfer header a call must give to reach an endpoint. The suite has no value for
// one, so it leaves the endpoint out and says so. A call reaches its operation's only
// endpoint, and the only one without an action, whatever it lacks.
fn transfer_header(ops: &Value, opname: &str, point: &Value) -> Option<String> {
    let rivals = strs(&getp(&getp(ops, opname), "points")).iter()
        .filter(|one| action(point).is_some() || action(one).is_none()).count();
    let needed = strs(&getp(&getp(point, "select"), "exist"));
    strs(&getp(&getp(point, "args"), "header")).iter()
        .filter(|arg| 1 < rivals && needed.contains(&getp(arg, "name")))
        .filter_map(|arg| get_str(arg, "orig").or_else(|| get_str(arg, "name")))
        .find(|wire| TRANSFER_HEADERS.contains(&wire.to_lowercase().as_str()))
}

fn reachable(ops: &Value, opname: &str) -> Vec<Value> {
    strs(&getp(&getp(ops, opname), "points")).into_iter()
        .filter(|point| transfer_header(ops, opname, point).is_none()).collect()
}

fn action(point: &Value) -> Option<String> {
    get_str(&getp(point, "select"), "$action")
}

const WRITES: [&str; 3] = ["create", "update", "patch"];

fn label_of(ename: &str, opname: &str, point: &Value) -> String {
    format!("{}.{}{}", ename, opname, action(point).map(|a| format!(":{}", a)).unwrap_or_default())
}

fn is_coded(side: &Value) -> bool {
    get_str(side, "kind").is_some_and(|kind| ["form", "multipart", "raw"].contains(&kind.as_str()))
}

// Every endpoint whose body or answer is no JSON, and whether the suite drives it: it
// sends the body of a write and reads the answer of a load.
fn coded() -> Vec<(String, bool)> {
    let entities = getp(&make_config(), "entity");
    let mut out = Vec::new();
    for ename in keys(&entities) {
        let ops = getp(&getp(&entities, &ename), "op");
        for opname in keys(&ops) {
            for point in strs(&getp(&getp(&ops, &opname), "points")) {
                let sends = is_coded(&getp(&point, "body"));
                let answers = is_coded(&getp(&point, "response"));
                if sends || answers {
                    let driven = (sends && WRITES.contains(&opname.as_str())) || (answers && "load" == opname);
                    out.push((label_of(&ename, &opname, &point), driven));
                }
            }
        }
    }
    out
}

// Fails where no case drives a point the suite can drive, and says so where there is none.
fn drives_every_point(cases: &[Case], left: &[(String, String)]) {
    let points = coded();
    assert!(!points.is_empty(), "no form, multipart or raw point was found");
    let missed: Vec<&str> = points.iter()
        .filter(|(label, driven)| {
            let start = format!("{} ", label);
            *driven && !left.iter().any(|(out, _)| out == label)
                && !cases.iter().any(|case| case.name.starts_with(&start))
        })
        .map(|(label, _)| label.as_str())
        .collect();
    assert!(missed.is_empty(), "no case drives {}", missed.join(", "));
    if !points.iter().any(|(_, driven)| *driven) {
        let labels: Vec<&str> = points.iter().map(|(label, _)| label.as_str()).collect();
        println!("codec: skipped, the suite sends what a write sends and reads what a load reads, so it drives none of {}",
            labels.join(", "));
    }
}

fn args(point: &Value) -> Value {
    let out = params(point);
    if let Some(a) = action(point) {
        setp(&out, "$action", Value::str(a));
    }
    out
}

#[derive(Debug, PartialEq)]
enum Part {
    Text(String, Vec<u8>),
    File(String, Vec<u8>, Option<String>, Option<String>),
}

fn part_name(p: &Part) -> &str {
    match p {
        Part::Text(n, _) | Part::File(n, _, _, _) => n,
    }
}

// The data a form or multipart point is sent, the sources beside it, and the
// parts it must arrive as.
fn plan(body: &Value) -> (Value, OpWith, Vec<Part>) {
    let kind = get_str(body, "kind").unwrap_or_default();
    let data = Value::empty_map();
    let mut sources = Vec::new();
    let mut expect = Vec::new();
    for field in strs(&getp(body, "fields")) {
        let name = match get_str(&field, "name") {
            Some(n) => n,
            None => continue,
        };
        if getp(&field, "binary") == Value::Bool(true) {
            let ty = if "form" == kind {
                None
            } else {
                Some(get_str(&field, "media").unwrap_or("application/octet-stream".to_string()))
            };
            sources.push((
                name.clone(),
                BinarySource::bytes(content(&name), Some(&format!("/local/dir/{}.bin", name)), ty.as_deref()),
            ));
            expect.push(if "form" == kind {
                Part::Text(name.clone(), content(&name))
            } else {
                let base = name.rsplit(['/', '\\']).next().unwrap_or_default();
                Part::File(name.clone(), content(&name), Some(format!("{}.bin", base)), ty)
            });
        } else if get_str(&field, "style").as_deref() == Some("deepObject") {
            let list = getp(&field, "list") == Value::Bool(true);
            setp(&data, &name, match list {
                true => ja(vec![Value::str("a"), Value::str("b c")]),
                false => jo(vec![
                    ("a", Value::str("b c")),
                    ("d", ja(vec![jo(vec![("e", ja(vec![Value::str("f")]))])])),
                ]),
            });
            let pairs = if list { [("[]", "a"), ("[]", "b c")] } else { [("[a]", "b c"), ("[d][0][e][]", "f")] };
            expect.extend(pairs.map(|(at, text)| Part::Text(format!("{name}{at}"), text.as_bytes().to_vec())));
        } else if getp(&field, "list") == Value::Bool(true) {
            setp(&data, &name, Value::list(vec![Value::str("a"), Value::str("b c")]));
            expect.push(Part::Text(name.clone(), b"a".to_vec()));
            expect.push(Part::Text(name.clone(), b"b c".to_vec()));
        } else if let Some(join) = get_str(&field, "join") {
            setp(&data, &name, Value::list(vec![Value::str("a"), Value::str("b")]));
            expect.push(Part::Text(name.clone(), format!("a{}b", join).into_bytes()));
        } else {
            let v = format!("v\"{}\r\n", name);
            setp(&data, &name, Value::str(v.clone()));
            expect.push(Part::Text(name.clone(), v.into_bytes()));
        }
    }
    (data, OpWith::sources(sources), expect)
}

fn unhex(c: u8) -> u8 {
    (c as char).to_digit(16).unwrap_or(0) as u8
}

fn form_decode(text: &[u8]) -> Vec<u8> {
    let mut out = Vec::new();
    let mut i = 0;
    while i < text.len() {
        match text[i] {
            b'+' => out.push(b' '),
            b'%' if i + 2 < text.len() => {
                out.push(unhex(text[i + 1]) * 16 + unhex(text[i + 2]));
                i += 2;
            }
            c => out.push(c),
        }
        i += 1;
    }
    out
}

fn form_parts(body: &[u8]) -> Vec<Part> {
    if body.is_empty() {
        return Vec::new();
    }
    body.split(|b| b'&' == *b)
        .map(|pair| {
            let at = pair.iter().position(|b| b'=' == *b).unwrap_or(pair.len());
            let name = String::from_utf8_lossy(&form_decode(&pair[..at])).to_string();
            let value = if at < pair.len() { form_decode(&pair[at + 1..]) } else { Vec::new() };
            Part::Text(name, value)
        })
        .collect()
}

fn find(hay: &[u8], needle: &[u8], from: usize) -> Option<usize> {
    if needle.len() > hay.len() {
        return None;
    }
    (from..=hay.len() - needle.len()).find(|&i| &hay[i..i + needle.len()] == needle)
}

// Each part of a multipart body, as its head and its content.
fn multipart_chunks(arrived: &Arrived) -> Vec<(String, Vec<u8>)> {
    let ty = arrived.header("content-type");
    let boundary = ty.split("boundary=").nth(1).expect("no boundary in the content type");
    let boundary = boundary.split(';').next().unwrap().to_string();
    let body = &arrived.body;
    let delim = format!("--{}", boundary).into_bytes();
    let close = format!("--{}--\r\n", boundary).into_bytes();
    assert!(body.ends_with(&close), "the body does not close");

    let mut chunks = Vec::new();
    let mut at = find(body, &delim, 0).expect("no first delimiter");
    loop {
        let start = at + delim.len();
        if body[start..].starts_with(b"--") {
            break;
        }
        let next = find(body, &delim, start).expect("an unterminated part");
        let chunk = &body[start + 2..next - 2];
        let split = find(chunk, b"\r\n\r\n", 0).expect("a part without a blank line");
        chunks.push((String::from_utf8_lossy(&chunk[..split]).to_string(), chunk[split + 4..].to_vec()));
        at = next;
    }
    chunks
}

fn multipart_parts(arrived: &Arrived) -> Vec<Part> {
    let mut parts = Vec::new();
    for (head, content) in multipart_chunks(arrived) {
        let mut name = String::new();
        let mut filename = None;
        let mut ctype = None;
        for line in head.split("\r\n") {
            if let Some(disp) = line.strip_prefix("Content-Disposition: form-data; ") {
                for param in disp.split("; ") {
                    if let Some(v) = param.strip_prefix("name=") {
                        name = v.trim_matches('"').to_string();
                    }
                    if let Some(v) = param.strip_prefix("filename=") {
                        filename = Some(v.trim_matches('"').to_string());
                    }
                }
            } else if let Some(t) = line.strip_prefix("Content-Type: ") {
                ctype = Some(t.to_string());
            } else {
                panic!("a part header that is not allowed: {:?}", line);
            }
        }
        parts.push(match filename {
            Some(_) => Part::File(name, content, filename, ctype),
            None => Part::Text(name, content),
        });
    }
    parts
}

// The parts a multipart body sent for one field, each as its head and its content.
fn field_parts(arrived: &Arrived, field: &str) -> Vec<(String, Vec<u8>)> {
    let disposition = format!("Content-Disposition: form-data; name=\"{}\"", field);
    multipart_chunks(arrived)
        .into_iter()
        .filter(|(head, _)| {
            let first = head.split("\r\n").next().unwrap_or("");
            first == disposition || first.starts_with(&format!("{};", disposition))
        })
        .collect()
}

// Bytes in a file field's data, and the content of each part sent for them.
fn given_bytes() -> Vec<(&'static str, Value, Vec<&'static str>)> {
    vec![
        ("bytes sends one file", bytes_value(b"hello"), vec!["hello"]),
        ("a list of bytes sends a file each", Value::list(vec![bytes_value(b"one"), bytes_value(b"two")]), vec!["one", "two"]),
        ("no bytes sends an empty file", bytes_value(b""), vec![""]),
    ]
}

// A raw body's list holding an item that is not a byte, with that item's
// index and how the refusal names it.
fn not_bytes() -> Vec<(Vec<f64>, usize, &'static str)> {
    vec![(vec![1.0, 256.0, 2.0], 1, "256"), (vec![0.0, -1.0], 1, "-1"), (vec![1.5, 300.0], 0, "1.5")]
}

fn code(res: Result<impl Sized, RUSTCRATE::ProjectNameError>) -> String {
    match res {
        Ok(_) => "ok".to_string(),
        Err(e) => e.code,
    }
}

type Run = Box<dyn Fn(&str, &Net)>;

struct Case {
    name: String,
    run: Run,
}

fn ent(base: &str, ename: &str) -> CodecEntity {
    let client = new_client(jo(vec![("base", Value::str(base)), ("auth", jo(vec![("active", Value::Bool(false))]))]));
    entity(&client, ename).expect("the generated codec table names the entity")
}

fn session_entity(ename: &str) -> bool {
    entity(&new_client(jo(vec![("base", Value::str("http://api.test")), ("auth", jo(vec![("active", Value::Bool(false))]))])), ename).map_or(false, |e| e.session.is_some())
}

// The cases, and the label of each endpoint left out with a line that names it.
fn cases() -> (Vec<Case>, Vec<(String, String)>) {
    let config = make_config();
    let mut out: Vec<Case> = Vec::new();
    let mut left: Vec<(String, String)> = Vec::new();

    for ename in keys(&getp(&config, "entity")) {
        let ops = getp(&getp(&getp(&config, "entity"), &ename), "op");
        for opname in keys(&ops) {
            for point in strs(&getp(&getp(&ops, &opname), "points")) {
                let label = label_of(&ename, &opname, &point);
                let rb = getp(&point, "body");
                let rs = getp(&point, "response");
                let rbkind = get_str(&rb, "kind").unwrap_or_default();
                let writes = WRITES.contains(&opname.as_str());

                if let Some(header) = transfer_header(&ops, &opname, &point) {
                    if is_coded(&rb) || is_coded(&rs) {
                        let line = format!("codec: {} left out, its endpoint requires {}", label, header);
                        left.push((label, line));
                    }
                    continue;
                }

                if ("form" == rbkind || "multipart" == rbkind) && writes {
                    let (ename, opname, point, rb) =
                        (ename.clone(), opname.clone(), point.clone(), rb.clone());
                    out.push(Case {
                        name: format!("{} sends a {} body", label, rbkind),
                        run: Box::new(move |base, net| {
                            let e = ent(base, &ename);
                            let (data, opwith, expect) = plan(&rb);
                            let a = args(&point);
                            for k in keys(&data) {
                                setp(&a, &k, getp(&data, &k));
                            }
                            net.answer("application/json", b"{\"id\":\"p1\"}");
                            (e.op)(&opname, a, Value::Noval, opwith).expect("the operation");
                            let arrived = net.arrived();
                            let got = if Some("form".to_string()) == get_str(&rb, "kind") {
                                assert_eq!(arrived.header("content-type"), get_str(&rb, "media").unwrap());
                                form_parts(&arrived.body)
                            } else {
                                multipart_parts(&arrived)
                            };
                            let got: Vec<Part> = got
                                .into_iter()
                                .filter(|g| expect.iter().any(|x| part_name(x) == part_name(g)))
                                .collect();
                            assert_eq!(got, expect);
                        }),
                    });
                }

                if "multipart" == rbkind && writes {
                    for field in strs(&getp(&rb, "fields")) {
                        let name = match get_str(&field, "name") {
                            Some(name) if getp(&field, "binary") == Value::Bool(true) => name,
                            _ => continue,
                        };
                        for (what, value, files) in given_bytes() {
                            let (ename, opname, point, name) =
                                (ename.clone(), opname.clone(), point.clone(), name.clone());
                            out.push(Case {
                                name: format!("{}: file field \"{}\" given {}", label, name, what),
                                run: Box::new(move |base, net| {
                                    let parts = |value: Value, sources: Vec<(String, BinarySource)>| {
                                        let a = args(&point);
                                        if !value.is_noval() {
                                            setp(&a, &name, value);
                                        }
                                        net.answer("application/json", b"{\"id\":\"p1\"}");
                                        (ent(base, &ename).op)(&opname, a, Value::Noval, OpWith::sources(sources))
                                            .expect("the operation");
                                        field_parts(&net.arrived(), &name)
                                    };
                                    let src = BinarySource::bytes(b"hello".to_vec(), None, None);
                                    let head = match parts(Value::Noval, vec![(name.clone(), src)]).as_slice() {
                                        [(head, content)] if content == b"hello" => head.clone(),
                                        other => panic!("a byte source in the field arrived as {:?}", other),
                                    };
                                    let want: Vec<(String, Vec<u8>)> =
                                        files.iter().map(|f| (head.clone(), f.as_bytes().to_vec())).collect();
                                    assert_eq!(parts(value.clone(), Vec::new()), want);
                                }),
                            });
                        }
                    }
                }

                let binary = "raw" == rbkind && getp(&rb, "binary") == Value::Bool(true);
                let slot = action(&point).unwrap_or_default();
                let slotted = binary && slots_of(&ename).iter().any(|(s, _, w)| *w && *s == slot)
                    && slot_way(&ops, &slot, false).is_some_and(|(by, _)| by == opname);
                // The reference's bare-stream case past limit.buffer has no counterpart:
                // bytes reach an operation only as a BinarySource, never a bare stream.
                // A session's append is sent through its operation here, as
                // the reference does; the session's own rules are its driver's.
                if "raw" == rbkind && writes {
                    for (items, at, shown) in not_bytes() {
                        let (ename, opname, point) = (ename.clone(), opname.clone(), point.clone());
                        out.push(Case {
                            name: format!("{} refuses a raw list holding {}", label, shown),
                            run: Box::new(move |base, net| {
                                let e = ent(base, &ename);
                                net.answer("application/json", b"{\"id\":\"p1\"}");
                                (e.set)(params(&point));
                                let a = args(&point);
                                setp(&a, "$body", Value::list(items.iter().map(|n| Value::Num(*n)).collect()));
                                let err = match (e.op)(&opname, a, Value::Noval, OpWith::default()) {
                                    Ok(_) => panic!("a raw list holding {} answered ok", shown),
                                    Err(err) => err,
                                };
                                assert_eq!(err.code, "binary_source_refused", "{}", err.msg);
                                let named = format!("{} at index {}", shown, at);
                                assert!(err.msg.contains(&named), "{}", err.msg);
                                assert!(net.arrivals.lock().unwrap().is_empty(), "the refused body was sent");
                            }),
                        });
                    }

                    let (ename, opname, point, rb, label2) =
                        (ename.clone(), opname.clone(), point.clone(), rb.clone(), label.clone());
                    let way = if slotted { "binary" } else if binary { "plain binary" } else { "text" };
                    out.push(Case {
                        name: format!("{} sends a raw {} body", label, way),
                        run: Box::new(move |base, net| {
                            let e = ent(base, &ename);
                            net.answer("application/json", b"{\"id\":\"p1\"}");
                            (e.set)(params(&point));
                            let media = get_str(&rb, "media").unwrap_or_default();
                            if slotted {
                                let put = e.put.as_ref().expect("an entity with a binary slot");
                                let src = BinarySource::bytes(content(&label2), None, Some(&media));
                                assert!(put(&slot, src, Value::Noval).expect("put"), "put resolves to the entity");
                                assert_eq!(net.arrived().body, content(&label2));
                            } else if binary {
                                // A plain operation takes its raw body as a source beside the data.
                                let src = BinarySource::bytes(content(&label2), None, Some(&media));
                                (e.op)(&opname, args(&point), Value::Noval,
                                    OpWith::sources(vec![("$body".to_string(), src)])).expect("the operation");
                                assert_eq!(net.arrived().body, content(&label2));
                            } else {
                                let text = format!("text \"{}\"\n", label2);
                                let a = Value::empty_map();
                                if let Some(act) = action(&point) {
                                    setp(&a, "$action", Value::str(act));
                                }
                                setp(&a, "$body", Value::str(text.clone()));
                                (e.op)(&opname, a, Value::Noval, OpWith::default()).expect("the operation");
                                assert_eq!(net.arrived().body, text.into_bytes());
                            }
                            assert_eq!(net.arrived().header("content-type"), media);
                        }),
                    });
                }

                if Some("raw".to_string()) == get_str(&rs, "kind") && "load" == opname {
                    let binary = getp(&rs, "binary") == Value::Bool(true);
                    let (ename, point, rs, label2) =
                        (ename.clone(), point.clone(), rs.clone(), label.clone());
                    out.push(Case {
                        name: format!("{} reads a raw {} body", label, if binary { "binary" } else { "text" }),
                        run: Box::new(move |base, net| {
                            let e = ent(base, &ename);
                            (e.set)(params(&point));
                            let media = get_str(&rs, "media").unwrap_or_default();
                            if binary {
                                net.answer(&media, &content(&label2));
                                let slot = action(&point).unwrap_or_default();
                                let bytes = e.bytes.as_ref().expect("an entity with a binary slot");
                                assert_eq!(bytes(&slot, Value::Noval, Value::Noval).expect("bytes"), content(&label2));
                                let refused = (e.op)("load", args(&point), Value::Noval, OpWith::default());
                                assert_eq!(code(refused), "binary_sink_required");
                            } else {
                                let text = format!("café {}", label2);
                                net.answer(&media, text.as_bytes());
                                let explain = jo(vec![]);
                                let ctrl = jo(vec![("explain", explain.clone())]);
                                let data = (e.op)("load", args(&point), ctrl, OpWith::default())
                                    .expect("the operation");
                                assert_eq!(getp(&data, "$body"), Value::str(text.clone()));
                                assert_eq!(getp(&getp(&explain, "result"), "text"), Value::str(text));
                            }
                        }),
                    });
                }
            }
        }

        out.extend(store_cases(&ename, &ops));

        if let Some(e) = entity(&new_client(jo(vec![("base", Value::str("http://api.test")), ("auth", jo(vec![("active", Value::Bool(false))]))])), &ename) {
            if let (Some(_), Some(_)) = (&e.inactive, &e.bytes) {
                let ename = ename.clone();
                out.push(Case {
                    name: format!("{} refuses what needs the binary feature", ename),
                    run: Box::new(move |base, _net| {
                        let e = ent(base, &ename);
                        let bytes = e.bytes.as_ref().unwrap();
                        let put = e.put.as_ref().unwrap();
                        // With the binary feature on, these are its to answer.
                        let featured = new_client(jo(vec![("base", Value::str(base)), ("auth", jo(vec![("active", Value::Bool(false))]))])).binary_ext().is_some();
                        if !featured {
                            let inactive = e.inactive.as_ref().unwrap();
                            for res in inactive("") {
                                assert_eq!(code(res), "binary_feature_inactive");
                            }
                            let range = jo(vec![("range", Value::str("bytes=0-1"))]);
                            assert_eq!(code(bytes("", range, Value::Noval)), "binary_feature_inactive");
                        }
                        if e.named {
                            assert_eq!(code(bytes("nope", Value::Noval, Value::Noval)), "binary_slot_unknown");
                        }
                        for (slot, read, write) in &e.slots {
                            if !read {
                                assert_eq!(code(bytes(slot, Value::Noval, Value::Noval)), "binary_slot_direction");
                            }
                            if !write {
                                let src = BinarySource::bytes("x", None, None);
                                assert_eq!(code(put(slot, src, Value::Noval)), "binary_slot_direction");
                            }
                        }
                    }),
                });
            }
        }
    }
    (out, left)
}

#[test]
fn codec_points_round_trip() {
    let (cases, left) = cases();
    for (_, line) in &left {
        println!("{}", line);
    }
    drives_every_point(&cases, &left);

    let (base, net) = listen();
    let mut ran = 0;
    let mut failed = 0;
    for case in &cases {
        ran += 1;
        net.arrivals.lock().unwrap().clear();
        *net.answer.lock().unwrap() = Answer::default();
        let outcome = catch_unwind(AssertUnwindSafe(|| (case.run)(&base, &net)));
        if outcome.is_err() {
            failed += 1;
            eprintln!("codec: FAILED {}", case.name);
        } else {
            println!("codec: ok {}", case.name);
        }
    }
    println!("codec: ran {} case(s), {} failed", ran, failed);
    assert_eq!(0, failed, "codec cases failed");
}


// The slots of an entity that answer bytes, by name, and the write points of
// any binary field, driven offline against the test feature's byte store. A
// record here never holds a source: the data is a value union with no
// variant for one, so there is no data() refusal to drive.
fn store_cases(ename: &str, ops: &Value) -> Vec<Case> {
    let mut out: Vec<Case> = Vec::new();
    let mut reads: Vec<(String, Value)> = Vec::new();
    for point in reachable(ops, "load") {
        let rs = getp(&point, "response");
        if Some("raw".to_string()) == get_str(&rs, "kind") && getp(&rs, "binary") == Value::Bool(true) {
            reads.push((action(&point).unwrap_or_default(), point.clone()));
        }
    }
    // A plain raw binary body, in test mode: the operation it is, its bytes not kept.
    let table = slots_of(ename);
    for opname in ["create", "update", "patch"] {
        if session_entity(ename) {
            break;
        }
        for point in reachable(ops, opname) {
            let rb = getp(&point, "body");
            let raw = Some("raw".to_string()) == get_str(&rb, "kind") && getp(&rb, "binary") == Value::Bool(true);
            let slot = action(&point).unwrap_or_default();
            if !raw || table.iter().any(|(s, _, w)| *w && *s == slot) {
                continue;
            }
            let (ename, opname, point, rb) = (ename.to_string(), opname.to_string(), point.clone(), rb.clone());
            out.push(Case {
                name: format!("{}.{}: a plain raw binary body is answered as the operation offline", ename, opname),
                run: Box::new(move |_base, _net| {
                    let id = params(&point);
                    let seed = if "create" == opname { Value::empty_map() } else { jo(vec![("p1", id.clone())]) };
                    let client = RUSTCRATE::test_sdk(jo(vec![("entity", jo(vec![(ename.as_str(), seed)]))]), Value::Noval);
                    let e = entity(&client, &ename).expect("the entity");
                    let media = get_str(&rb, "media");
                    let src = BinarySource::bytes(content("plain"), None, media.as_deref());
                    let data = (e.op)(&opname, args(&point), Value::Noval,
                        OpWith::sources(vec![("$body".to_string(), src)])).expect("the operation");
                    let text = Some("raw".to_string()) == get_str(&getp(&point, "response"), "kind");
                    if !text && "create" == opname {
                        assert!(!getp(&data, "id").is_noval(), "create answered no record");
                    } else if !text {
                        for k in keys(&id) {
                            assert_eq!(getp(&data, &k), getp(&id, &k), "the record {} names", k);
                        }
                    }
                    assert!(!RUSTCRATE::utility::voxgigstruct::jsonify(&data, None).contains("file:plain"));
                }),
            });
        }
    }

    let seeded = |ename: &str, point: &Value, slots: Value| -> Client {
        let testopts = jo(vec![("entity", jo(vec![(ename, jo(vec![("p1", params(point))]))]))]);
        if !slots.is_noval() {
            setp(&testopts, "binary", jo(vec![(ename, jo(vec![("p1", slots)]))]));
        }
        RUSTCRATE::test_sdk(testopts, Value::Noval)
    };

    for (slot, point) in &reads {
        let (ename, slot, point) = (ename.to_string(), slot.clone(), point.clone());
        out.push(Case {
            name: format!("{}: slot \"{}\" never written answers 404, and a seeded one its bytes", ename, slot),
            run: Box::new(move |_base, _net| {
                let client = seeded(&ename, &point, Value::Noval);
                let e = entity(&client, &ename).expect("the entity");
                (e.set)(params(&point));
                let bytes = e.bytes.as_ref().expect("a binary slot");
                let missing = bytes(&slot, Value::Noval, Value::Noval).err().expect("a miss");
                assert_eq!(missing.status, 404);

                let key = if slot.is_empty() { "$body" } else { slot.as_str() };
                let media = get_str(&getp(&point, "response"), "media").unwrap_or_default();
                let seed = jo(vec![(key, jo(vec![
                    ("data", Value::str(format!("seed\u{0}{}", slot))),
                    ("type", Value::str(media)),
                ]))]);
                let client = seeded(&ename, &point, seed);
                let e = entity(&client, &ename).expect("the entity");
                (e.set)(params(&point));
                let got = (e.bytes.as_ref().unwrap())(&slot, Value::Noval, Value::Noval).expect("the seed");
                assert_eq!(got, format!("seed\u{0}{}", slot).into_bytes());
            }),
        });
    }

    for opname in ["create", "update", "patch"] {
        for point in reachable(ops, opname) {
            let rb = getp(&point, "body");
            let slot = action(&point).unwrap_or_default();
            let raw = Some("raw".to_string()) == get_str(&rb, "kind") && getp(&rb, "binary") == Value::Bool(true);
            let read = reads.iter().find(|(s, _)| *s == slot).map(|(_, p)| p.clone());
            if let (true, Some(read)) = (raw, read) {
                let (ename, opname, point, rb) = (ename.to_string(), opname.to_string(), point.clone(), rb.clone());
                out.push(Case {
                    name: format!("{}.{}: slot \"{}\" round-trips offline, outside the record", ename, opname, slot),
                    run: Box::new(move |_base, _net| {
                        let client = seeded(&ename, &point, Value::Noval);
                        let e = entity(&client, &ename).expect("the entity");
                        let both = params(&read);
                        for name in keys(&params(&point)) {
                            setp(&both, &name, Value::str("p1"));
                        }
                        (e.set)(both);
                        let bytes = content(&format!("offline {}", slot));
                        let media = get_str(&rb, "media");
                        let src = BinarySource::bytes(bytes.clone(), None, media.as_deref());
                        assert!((e.put.as_ref().unwrap())(&slot, src, Value::Noval).expect("put"));
                        assert_eq!((e.bytes.as_ref().unwrap())(&slot, Value::Noval, Value::Noval).expect("bytes"), bytes);
                        let view = RUSTCRATE::core::helpers::call_vfn(
                            &getp(&client.get_utility().custom.borrow(), "testSlots"), &Value::Noval);
                        let one = match getp(&getp(&view, &ename), "p1") {
                            Value::Map(m) => m.borrow().get(&slot).cloned().unwrap_or(Value::Noval),
                            _ => Value::Noval,
                        };
                        assert_eq!(keys(&one), vec!["etag".to_string(), "size".to_string(), "type".to_string()]);
                        assert_eq!(getp(&one, "size"), Value::Num(bytes.len() as f64));
                        assert!(!RUSTCRATE::utility::voxgigstruct::jsonify(&view, None).contains("offline"));
                    }),
                });
            }
            if Some("multipart".to_string()) == get_str(&rb, "kind") && "create" == opname {
                for field in strs(&getp(&rb, "fields")) {
                    let name = get_str(&field, "name").unwrap_or_default();
                    let read = reads.iter().find(|(s, _)| *s == name).map(|(_, p)| p.clone());
                    let read = match read {
                        Some(r) if getp(&field, "binary") == Value::Bool(true) => r,
                        _ => continue,
                    };
                    let (ename, point, media) = (ename.to_string(), point.clone(), get_str(&field, "media"));
                    out.push(Case {
                        name: format!("{}.create: multipart field \"{}\" fills its slot offline", ename, name),
                        run: Box::new(move |_base, _net| {
                            let client = RUSTCRATE::test_sdk(
                                jo(vec![("entity", jo(vec![(ename.as_str(), Value::empty_map())]))]), Value::Noval);
                            let e = entity(&client, &ename).expect("the entity");
                            let bytes = content(&format!("part {}", name));
                            let src = BinarySource::bytes(bytes.clone(), None, media.as_deref());
                            let made = (e.op)("create", args(&point), Value::Noval,
                                OpWith::sources(vec![(name.clone(), src)])).expect("create");
                            assert!(!RUSTCRATE::utility::voxgigstruct::jsonify(&made, None).contains("part "));
                            let id = getp(&made, "id");
                            let m = Value::empty_map();
                            for k in keys(&params(&read)) {
                                let v = getp(&made, &k);
                                setp(&m, &k, if v.is_noval() { id.clone() } else { v });
                            }
                            (e.set)(m);
                            let got = (e.bytes.as_ref().unwrap())(&name, Value::Noval, Value::Noval).expect("bytes");
                            assert_eq!(got, bytes);
                        }),
                    });
                }
            }
        }
    }
    out
}

type Client = codec_entities::Client;

// --- other origins, through the client's own handle and its transport --------

const SECRET: &str = "ORIGIN-SECRET-w2e3r4t5";
const CAPABILITY: &str = "CAPSIG-q1w2e3r4t5";

#[derive(Clone)]
struct Hop {
    where_: String,
    method: String,
    url: String,
    headers: Vec<(String, String)>,
    body: Vec<u8>,
}

fn read_request(reader: &mut BufReader<TcpStream>) -> std::io::Result<(String, String, Vec<(String, String)>, Vec<u8>)> {
    let mut line = String::new();
    reader.read_line(&mut line)?;
    let mut words = line.split(' ');
    let method = words.next().unwrap_or("").to_string();
    let url = words.next().unwrap_or("").to_string();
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
    if headers.iter().any(|(k, v)| k == "transfer-encoding" && v.contains("chunked")) {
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
    Ok((method, url, headers, body))
}

// The API redirects by path; the other origin records what reaches it.
fn origin_listener(where_: &'static str, host: &str, hops: Arc<Mutex<Vec<Hop>>>, other: Arc<Mutex<String>>) -> String {
    let listener = TcpListener::bind(format!("{}:0", if "localhost" == host { "127.0.0.1" } else { host }))
        .expect("a local listener");
    let base = format!("http://{}:{}", host, listener.local_addr().unwrap().port());
    std::thread::spawn(move || {
        for stream in listener.incoming().flatten() {
            let hops = hops.clone();
            let other = other.clone();
            std::thread::spawn(move || -> std::io::Result<()> {
                let mut reader = BufReader::new(stream.try_clone()?);
                let (method, url, headers, body) = read_request(&mut reader)?;
                hops.lock().unwrap().push(Hop {
                    where_: where_.to_string(), method: method.clone(), url: url.clone(),
                    headers: headers.clone(), body: body.clone(),
                });
                let mut out = stream;
                let path = url.split('?').next().unwrap_or("").to_string();
                let far = other.lock().unwrap().clone();
                let (status, location) = if "other" == where_ {
                    ("200 OK", None)
                } else {
                    match path.as_str() {
                        "/dl-out" => ("302 Found", Some(format!("{}/file?sig={}&x=1", far, CAPABILITY))),
                        "/dl-in" => ("302 Found", Some("/file".to_string())),
                        "/up-out" => ("307 Temporary Redirect", Some(format!("{}/up", far))),
                        "/up-in" => ("307 Temporary Redirect", Some("/up-landed".to_string())),
                        _ if path.starts_with("/redirect-") => {
                            if "GET" == method {
                                ("302 Found", Some(format!("{}/far?sig={}", far, CAPABILITY)))
                            } else {
                                ("307 Temporary Redirect", Some(format!("{}/far?sig={}", far, CAPABILITY)))
                            }
                        }
                        _ => ("200 OK", None),
                    }
                };
                let want = headers.iter().find(|(k, _)| k == "x-want").map(|(_, v)| v.clone())
                    .unwrap_or_else(|| "application/octet-stream".to_string());
                let payload: &[u8] = if location.is_some() { b"" } else if "GET" == method { b"FAR-BYTES" } else { b"{}" };
                let mut head = format!("HTTP/1.1 {}\r\nconnection: close\r\ncontent-type: {}\r\ncontent-length: {}\r\n",
                    status, want, payload.len());
                if let Some(l) = location {
                    head.push_str(&format!("location: {}\r\n", l));
                }
                head.push_str("\r\n");
                out.write_all(head.as_bytes())?;
                out.write_all(payload)?;
                out.flush()
            });
        }
    });
    base
}

struct Origins {
    api: String,
    other: String,
    hops: Arc<Mutex<Vec<Hop>>>,
}

fn origins() -> Origins {
    let hops: Arc<Mutex<Vec<Hop>>> = Arc::default();
    let far: Arc<Mutex<String>> = Arc::default();
    let other = origin_listener("other", "localhost", hops.clone(), far.clone());
    *far.lock().unwrap() = other.clone();
    let api = origin_listener("api", "127.0.0.1", hops.clone(), far);
    Origins { api, other, hops }
}

impl Origins {
    fn take(&self) -> Vec<Hop> {
        std::mem::take(&mut *self.hops.lock().unwrap())
    }
}

// RFC 4648 base64; other bytes are skipped.
fn unbase64(s: &str) -> Vec<u8> {
    const A: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let (mut out, mut acc, mut bits) = (Vec::new(), 0u32, 0);
    for c in s.bytes() {
        if let Some(i) = A.iter().position(|&a| a == c) {
            acc = ((acc << 6) | i as u32) & 0xFFFF;
            bits += 6;
            if 8 <= bits {
                bits -= 8;
                out.push((acc >> bits) as u8);
            }
        }
    }
    out
}

// The credential where a hop may carry it: where this API's own auth puts it
// (a header, a Basic pair, a cookie, the query), or in the header these cases
// set, which is all an API declaring no auth carries.
fn carries(h: &Hop) -> bool {
    h.url.contains(SECRET) || h.headers.iter().any(|(k, v)| {
        let basic = "authorization" == k && v.get(..6).map_or(false, |p| p.eq_ignore_ascii_case("basic "));
        v.contains(SECRET) || (basic && String::from_utf8_lossy(&unbase64(&v[6..])).contains(SECRET))
    })
}

fn leaked(hops: &[Hop]) -> usize {
    hops.iter().filter(|h| "other" == h.where_ && carries(h)).count()
}

#[test]
fn binary_origins_through_the_handle() {
    let o = origins();
    let config = make_config();
    let (mut refused, mut followed, mut leaks) = (0, 0, 0);
    let mut any = false;
    for ename in keys(&getp(&config, "entity")) {
        let ops = getp(&getp(&getp(&config, "entity"), &ename), "op");
        let table = slots_of(&ename);
        let ways: Vec<(bool, Value)> = table.iter().filter(|(_, r, _)| *r)
            .filter_map(|(s, _, _)| slot_point(&ops, s, true).map(|p| (true, p)))
            .chain(table.iter().filter(|(_, _, w)| *w)
                .filter_map(|(s, _, _)| slot_point(&ops, s, false).map(|p| (false, p))))
            .collect();
        for (read, point) in ways {
            any = true;
            {
                let rs = getp(&point, "response");
                let rb = getp(&point, "body");
                let want = if read { get_str(&rs, "media").unwrap_or_default() } else { "application/json".to_string() };
                let opts = common::credential(Value::str(SECRET), Value::str(SECRET), None);
                for (key, val) in [
                    ("base", Value::str(format!("{}/redirect-", o.api))),
                    ("clean", jo(vec![("values", RUSTCRATE::core::helpers::ja(vec![Value::str(SECRET)]))])),
                    ("headers", jo(vec![
                        ("authorization", Value::str(format!("Bearer {}", SECRET))),
                        ("x-want", Value::str(want)),
                    ])),
                ] {
                    common::place(&opts, key, val, false);
                }
                let client = new_client(common::signed(opts));
                let e = entity(&client, &ename).expect("the entity");
                (e.set)(params(&point));
                let slot = action(&point).unwrap_or_default();
                let explain = Value::empty_map();
                let ctrl = jo(vec![("explain", explain.clone())]);
                o.take();
                if read {
                    let got = (e.bytes.as_ref().unwrap())(&slot, Value::Noval, ctrl).expect("the download");
                    assert_eq!(got, b"FAR-BYTES".to_vec());
                    let hops = o.take();
                    assert_eq!(hops.iter().map(|h| h.where_.as_str()).collect::<Vec<_>>(), vec!["api", "other"]);
                    assert!(carries(&hops[0]), "the API was not sent the credential");
                    leaks += leaked(&hops);
                    followed += 1;
                } else {
                    let media = get_str(&rb, "media");
                    let src = BinarySource::bytes(b"UP".to_vec(), None, media.as_deref());
                    let err = (e.put.as_ref().unwrap())(&slot, src, ctrl).err().expect("refused");
                    assert_eq!(err.code, "binary_redirect_refused");
                    let hops = o.take();
                    assert_eq!(hops.iter().map(|h| h.where_.as_str()).collect::<Vec<_>>(), vec!["api"]);
                    let text = format!("{}{}{}", err.to_json(), err.msg,
                        RUSTCRATE::utility::voxgigstruct::jsonify(&explain, None));
                    assert!(!getp(&explain, "fetchdef").is_noval() || !getp(&explain, "err").is_noval(),
                        "the explain record is empty");
                    assert!(!text.contains(CAPABILITY), "the Location reached a diagnostic: {}", text);
                    refused += 1;
                }
            }
        }
    }
    if !any {
        println!("binary: origins skipped, this SDK declares no binary slot");
    } else if 0 == followed {
        println!("binary: origins has no read slot to follow");
    } else if 0 == refused {
        println!("binary: origins has no write slot to refuse");
    }
    println!("binary: origins refused {} redirect(s), followed {}, leaked {} credential(s)", refused, followed, leaks);
    assert_eq!(0, leaks);
}

// The transport itself, called with the transfer record a handle makes.
fn transfer_ctx(client: &Client, way: Option<&str>, plan: Option<Rc<RUSTCRATE::utility::binary::BodyPlan>>) -> Rc<RUSTCRATE::Context> {
    let ctrl = match way {
        Some(w) => jo(vec![("transfer", jo(vec![("slot", Value::str("audio")), ("direction", Value::str(w))]))]),
        None => Value::empty_map(),
    };
    let ctx = client.get_utility().make_context(
        RUSTCRATE::CtxSpec { ctrl: Some(ctrl), point: Some(Value::empty_map()), ..Default::default() },
        Some(&client.get_root_ctx()),
    );
    *ctx.plan.borrow_mut() = plan;
    ctx
}

fn fetch(client: &Client, ctx: &Rc<RUSTCRATE::Context>, url: &str, method: &str, body: Option<&str>) -> Result<Value, RUSTCRATE::ProjectNameError> {
    let fetchdef = jo(vec![
        ("method", Value::str(method)),
        ("headers", jo(vec![("authorization", Value::str(format!("Bearer {}", SECRET)))])),
    ]);
    if let Some(b) = body {
        setp(&fetchdef, "body", Value::str(b));
    }
    client.get_utility().fetch(ctx, url, &fetchdef)
}

struct Abc {
    replay: bool,
    opens: Rc<std::cell::RefCell<usize>>,
}

impl RUSTCRATE::utility::binary::SourceContent for Abc {
    fn kind(&self) -> &'static str {
        "stream"
    }
    fn size(&self) -> Option<u64> {
        Some(3)
    }
    fn replayable(&self) -> bool {
        self.replay
    }
    fn open(&self, _ctx: &RUSTCRATE::Context) -> Result<Box<dyn Read>, RUSTCRATE::ProjectNameError> {
        *self.opens.borrow_mut() += 1;
        Ok(Box::new(std::io::Cursor::new(b"abc".to_vec())))
    }
}

fn abc(replay: bool) -> (Rc<RUSTCRATE::utility::binary::BodyPlan>, Rc<std::cell::RefCell<usize>>) {
    use RUSTCRATE::utility::binary::{BodyPlan, PlanPart};
    let opens = Rc::new(std::cell::RefCell::new(0));
    let src = BinarySource::from_content(Rc::new(Abc { replay, opens: opens.clone() }), None, None);
    (Rc::new(BodyPlan::new(vec![PlanPart::Source(src)], None)), opens)
}

fn status(out: &Value) -> i64 {
    RUSTCRATE::core::helpers::to_int(&getp(out, "status"))
}

#[test]
fn binary_origins_at_the_transport() {
    let o = origins();
    let opts = |hosts: Vec<&str>| jo(vec![
        ("base", Value::str(o.api.clone())),
        ("auth", jo(vec![("active", Value::Bool(false))])),
        ("clean", jo(vec![("values", Value::list(vec![Value::str(SECRET)]))])),
        ("feature", jo(vec![("binary", jo(vec![("hosts", Value::list(hosts.into_iter().map(Value::str).collect()))]))])),
    ]);
    let client = new_client(opts(vec![]));

    // O1: a download follows bare, and the capability is masked from then on.
    let ctx = transfer_ctx(&client, Some("read"), None);
    let out = fetch(&client, &ctx, &format!("{}/dl-out", o.api), "GET", None).expect("O1");
    assert_eq!(status(&out), 200);
    let hops = o.take();
    assert_eq!(hops.iter().map(|h| (h.where_.as_str(), h.url.split('?').next().unwrap().to_string()))
        .collect::<Vec<_>>(), vec![("api", "/dl-out".to_string()), ("other", "/file".to_string())]);
    assert_eq!(leaked(&hops), 0);
    let cleaned = RUSTCRATE::utility::clean::clean_str(&ctx, &format!("Location: {}/file?sig={}&x=1", o.other, CAPABILITY));
    assert!(!cleaned.contains(CAPABILITY), "O1: {}", cleaned);

    // O2: no transfer keeps today's rule, and registers nothing.
    let plain = new_client(opts(vec![]));
    let ctx = transfer_ctx(&plain, None, None);
    assert_eq!(status(&fetch(&plain, &ctx, &format!("{}/dl-out", o.api), "GET", None).expect("O2")), 200);
    let cleaned = RUSTCRATE::utility::clean::clean_str(&ctx, CAPABILITY);
    assert!(cleaned.contains(CAPABILITY), "O2: a capability was registered without a transfer");
    o.take();

    // O3: an upload never follows to another origin, nor with retry on.
    let retrying = opts(vec![]);
    if common::fh_has_feature("retry") {
        let on = jo(vec![("active", Value::Bool(true)), ("delay", jo(vec![("min", Value::Num(1.0))]))]);
        common::place(&retrying, "feature.retry", on, false);
    }
    let retrying = new_client(retrying);
    let ctx = transfer_ctx(&retrying, Some("write"), None);
    let err = fetch(&retrying, &ctx, &format!("{}/up-out", o.api), "PUT", Some("UP")).err().expect("O3 bytes");
    assert_eq!(err.code, "binary_redirect_refused");
    assert!(err.msg.contains("an upload never follows"), "{}", err.msg);
    let (plan, _) = abc(false);
    let ctx = transfer_ctx(&retrying, Some("write"), Some(plan));
    assert_eq!(fetch(&retrying, &ctx, &format!("{}/up-out", o.api), "PUT", None).err().map(|e| e.code),
        Some("binary_redirect_refused".to_string()), "O3 stream");
    let ctx = transfer_ctx(&retrying, Some("read"), None);
    assert_eq!(fetch(&retrying, &ctx, &format!("{}/up-out", o.api), "PUT", Some("UP")).err().map(|e| e.code),
        Some("binary_redirect_refused".to_string()), "O3 a body on a read");
    assert_eq!(o.take().iter().map(|h| h.where_.as_str()).collect::<Vec<_>>(), vec!["api", "api", "api"], "O3");

    // O4: a listed host takes the upload, bare.
    let listed = new_client(opts(vec!["localhost"]));
    let ctx = transfer_ctx(&listed, Some("write"), None);
    assert_eq!(status(&fetch(&listed, &ctx, &format!("{}/up-out", o.api), "PUT", Some("UP")).expect("O4")), 200);
    let hops = o.take();
    let far = hops.iter().find(|h| "other" == h.where_).expect("O4: the other origin");
    assert_eq!(far.body, b"UP".to_vec());
    assert_eq!(leaked(&hops), 0);

    // O5, O6: a stream on a hop that keeps its body.
    let (plan, _) = abc(false);
    let ctx = transfer_ctx(&client, Some("write"), Some(plan));
    let err = fetch(&client, &ctx, &format!("{}/up-in", o.api), "PUT", None).err().expect("O5");
    assert!(err.msg.contains("cannot be sent again"), "{}", err.msg);
    assert_eq!(o.take().len(), 1);
    let (plan, opens) = abc(true);
    let ctx = transfer_ctx(&client, Some("write"), Some(plan));
    assert_eq!(status(&fetch(&client, &ctx, &format!("{}/up-in", o.api), "PUT", None).expect("O6")), 200);
    let hops = o.take();
    assert_eq!(*opens.borrow(), 2, "O6: opened again once");
    assert!(hops.len() == 2 && hops.iter().all(|h| h.body == b"abc".to_vec()));
    assert!(carries(&hops[1]), "O6: the same origin kept its credential");

    // O7: a download to a host the list does not name.
    let cdn = new_client(opts(vec!["cdn.example.com"]));
    let ctx = transfer_ctx(&cdn, Some("read"), None);
    let err = fetch(&cdn, &ctx, &format!("{}/dl-out", o.api), "GET", None).err().expect("O7");
    assert_eq!(err.code, "binary_redirect_refused");
    assert!(!err.msg.contains(CAPABILITY));
    assert!(o.take().iter().all(|h| "api" == h.where_));
}

#[test]
fn binary_origins_hop_rule() {
    use RUSTCRATE::utility::transfer::hop_refusal;
    let none: Vec<String> = Vec::new();
    let listed = vec!["far.example".to_string()];
    assert_eq!(hop_refusal("https://a.example/x", "https://b.example/y", false, &none), None);
    assert!(hop_refusal("https://a.example/x", "http://b.example/y", false, &none).is_some());
    assert!(hop_refusal("https://a.example/x", "http://a.example/y", false, &none).is_some());
    assert!(hop_refusal("https://127.0.0.1/x", "http://localhost/y", false, &none).is_some());
    assert!(hop_refusal("http://a.example/x", "http://b.example/y", false, &none).is_some());
    assert!(hop_refusal("http://a.example/x", "ftp://b.example/y", false, &none).is_some());
    assert_eq!(hop_refusal("http://127.0.0.1:1/x", "http://localhost:2/y", false, &none), None);
    assert_eq!(hop_refusal("http://a.example/x", "http://far.example/y", false, &listed), None);
    assert!(hop_refusal("https://a.example/x", "http://far.example/y", false, &listed).is_some());
    assert!(hop_refusal("https://a.example/x", "https://b.example/y", true, &none).is_some());
}

// --- connect and idle limits, at the transport ---------------------------------

// A stall lasts until the client goes away, STALL at most: a GET sends
// nothing after its head, so a read of its connection ends at the close.
const STALL: std::time::Duration = std::time::Duration::from_secs(10);

fn stall(reader: &mut BufReader<TcpStream>) {
    let _ = reader.get_ref().set_read_timeout(Some(STALL));
    let _ = reader.read(&mut [0u8; 1]);
}

fn limits_listener() -> String {
    let listener = TcpListener::bind("127.0.0.1:0").expect("a local listener");
    let base = format!("http://{}", listener.local_addr().unwrap());
    std::thread::spawn(move || {
        for stream in listener.incoming().flatten() {
            std::thread::spawn(move || -> std::io::Result<()> {
                let mut reader = BufReader::new(stream.try_clone()?);
                let mut line = String::new();
                reader.read_line(&mut line)?;
                let path = line.split(' ').nth(1).unwrap_or("").to_string();
                if "/stall-upload" != path {
                    loop {
                        let mut h = String::new();
                        reader.read_line(&mut h)?;
                        if h.trim_end().is_empty() {
                            break;
                        }
                    }
                }
                let mut out = stream;
                let head = "HTTP/1.1 200 OK\r\ncontent-type: application/octet-stream\r\nconnection: close\r\n\r\n";
                match path.as_str() {
                    "/silent" => stall(&mut reader),
                    // An upload the peer never reads hides the client's close.
                    "/stall-upload" => std::thread::sleep(STALL),
                    "/up-slow" => {
                        loop {
                            let mut size = String::new();
                            reader.read_line(&mut size)?;
                            let n = usize::from_str_radix(size.trim(), 16).unwrap_or(0);
                            let mut chunk = vec![0u8; n + 2];
                            reader.read_exact(&mut chunk)?;
                            if 0 == n {
                                break;
                            }
                        }
                        out.write_all(b"HTTP/1.1 200 OK\r\ncontent-length: 0\r\nconnection: close\r\n\r\n")?;
                    }
                    "/stall-headers" => {
                        out.write_all(head.as_bytes())?;
                        out.flush()?;
                        stall(&mut reader);
                    }
                    "/stall-body" => {
                        out.write_all(head.as_bytes())?;
                        out.write_all(b"abc")?;
                        out.flush()?;
                        stall(&mut reader);
                    }
                    _ => {
                        out.write_all(head.as_bytes())?;
                        for _ in 0..8 {
                            out.write_all(b"x")?;
                            out.flush()?;
                            std::thread::sleep(std::time::Duration::from_millis(80));
                        }
                    }
                }
                Ok(())
            });
        }
    });
    base
}

// A download's body, handed over as the binary feature takes it.
fn download(client: &Client, base: &str, path: &str) -> (Result<Value, RUSTCRATE::ProjectNameError>, Option<Result<Vec<u8>, RUSTCRATE::ProjectNameError>>) {
    let ctx = transfer_ctx(client, Some("read"), None);
    ctx.transfer().unwrap().borrow_mut().receive = Some(Rc::new(|_, _| Ok(())));
    let out = fetch(client, &ctx, &format!("{}{}", base, path), "GET", None);
    let reader = ctx.stream_in.borrow_mut().take();
    let body = reader.map(|mut r| {
        let mut all = Vec::new();
        r.read_to_end(&mut all).map(|_| all).map_err(|e| RUSTCRATE::utility::binary::sdk_error(&e).expect("an SDK error"))
    });
    (out, body)
}

fn limited(base: &str, connect: f64, idle: f64, extra: Vec<(&str, Value)>) -> Client {
    let opts = jo(vec![
        ("base", Value::str(base)),
        ("auth", jo(vec![("active", Value::Bool(false))])),
        ("feature", jo(vec![("binary", jo(vec![("connect", Value::Num(connect)), ("idle", Value::Num(idle))]))])),
    ]);
    for (k, v) in extra {
        setp(&opts, k, v);
    }
    new_client(opts)
}

fn kind(err: &RUSTCRATE::ProjectNameError) -> (String, String, Value) {
    (err.code.clone(), get_str(&err.timeout, "kind").unwrap_or_default(), getp(&err.timeout, "ms"))
}

#[test]
fn binary_limits_at_the_transport() {
    let base = limits_listener();

    // L1: ureq sees the connection, so a server that accepts and answers
    // nothing has passed the connect phase: idle is what lapses.
    let (out, _) = download(&limited(&base, 60.0, 60.0, vec![]), &base, "/silent");
    assert_eq!(kind(&out.err().expect("L1")), ("timeout".to_string(), "idle".to_string(), Value::Num(60.0)));

    // L2, L3: the headers arrive; the body lapses. idle bounds the wait for
    // the headers too, so it is several times the server's turnaround on a
    // loaded machine, and shorter than the stall.
    for path in ["/stall-headers", "/stall-body"] {
        let (out, body) = download(&limited(&base, 10000.0, 1000.0, vec![]), &base, path);
        assert_eq!(status(&out.expect(path)), 200);
        let err = body.expect("a body").err().expect(path);
        assert_eq!(kind(&err), ("timeout".to_string(), "idle".to_string(), Value::Num(1000.0)), "{}", path);
    }

    // L4: an endless upload to a server that never reads it. With retry off:
    // another attempt would find the stream spent.
    struct Endless;
    impl Read for Endless {
        fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
            buf.fill(b'z');
            Ok(buf.len())
        }
    }
    struct Forever;
    impl RUSTCRATE::utility::binary::SourceContent for Forever {
        fn kind(&self) -> &'static str {
            "stream"
        }
        fn size(&self) -> Option<u64> {
            None
        }
        fn replayable(&self) -> bool {
            false
        }
        fn open(&self, _ctx: &RUSTCRATE::Context) -> Result<Box<dyn Read>, RUSTCRATE::ProjectNameError> {
            Ok(Box::new(Endless))
        }
    }
    use RUSTCRATE::utility::binary::{BodyPlan, PlanPart};
    let client = limited(&base, 10000.0, 100.0, vec![
        ("feature", jo(vec![
            ("binary", jo(vec![("connect", Value::Num(10000.0)), ("idle", Value::Num(100.0))])),
            ("retry", jo(vec![("active", Value::Bool(false))])),
        ])),
    ]);
    let src = BinarySource::from_content(Rc::new(Forever), None, None);
    let ctx = transfer_ctx(&client, Some("write"), Some(Rc::new(BodyPlan::new(vec![PlanPart::Source(src)], None))));
    let err = fetch(&client, &ctx, &format!("{}/stall-upload", base), "PUT", None).err().expect("L4");
    assert_eq!(kind(&err).1, "idle", "L4: {}", err.msg);

    // L5: a slow body that keeps moving. The limit is many times the gap, for
    // a loaded machine.
    let (out, body) = download(&limited(&base, 10000.0, 1500.0, vec![]), &base, "/trickle");
    assert_eq!(status(&out.expect("L5")), 200);
    assert_eq!(body.expect("a body").expect("L5"), b"xxxxxxxx".to_vec());

    // L6: a record request is never held to the limits.
    let client = limited(&base, 1.0, 1.0, vec![]);
    let ctx = transfer_ctx(&client, None, None);
    *ctx.point.borrow_mut() = jo(vec![("response", jo(vec![("kind", Value::str("raw"))]))]);
    let out = fetch(&client, &ctx, &format!("{}/trickle", base), "GET", None).expect("L6");
    assert_eq!(getp(&out, "body"), Value::str("xxxxxxxx"));

    // L7: the timeout feature times a record request after it returns, and
    // leaves a transfer to its limits.
    let timed = |idle: f64| limited(&base, 10000.0, idle, vec![
        ("feature", jo(vec![
            ("binary", jo(vec![("idle", Value::Num(idle))])),
            ("timeout", jo(vec![("active", Value::Bool(true)), ("ms", Value::Num(50.0))])),
        ])),
    ]);
    // An option for a feature the SDK does not generate is refused.
    if getp(&getp(&make_config(), "feature"), "timeout").is_nullish() {
        return;
    }
    let client = timed(60.0);
    let ctx = transfer_ctx(&client, None, None);
    *ctx.point.borrow_mut() = jo(vec![("response", jo(vec![("kind", Value::str("raw"))]))]);
    match fetch(&client, &ctx, &format!("{}/trickle", base), "GET", None) {
        Err(err) if "timeout" == err.code => assert!(err.timeout.is_noval(), "L7: {}", err.msg),
        Err(err) => panic!("L7: {}", err.msg),
        Ok(_) => panic!("L7: the timeout feature did not time the record request"),
    }
    let (out, body) = download(&timed(1500.0), &base, "/trickle");
    assert_eq!(status(&out.expect("L7 transfer")), 200);
    assert_eq!(body.expect("a body").expect("L7"), b"xxxxxxxx".to_vec());
    // An upload that keeps moving for longer than the feature's deadline.
    struct Trickle(usize);
    impl Read for Trickle {
        fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
            if 8 <= self.0 {
                return Ok(0);
            }
            std::thread::sleep(std::time::Duration::from_millis(80));
            self.0 += 1;
            buf[0] = b'x';
            Ok(1)
        }
    }
    struct Slow;
    impl RUSTCRATE::utility::binary::SourceContent for Slow {
        fn kind(&self) -> &'static str {
            "stream"
        }
        fn size(&self) -> Option<u64> {
            None
        }
        fn replayable(&self) -> bool {
            false
        }
        fn open(&self, _ctx: &RUSTCRATE::Context) -> Result<Box<dyn Read>, RUSTCRATE::ProjectNameError> {
            Ok(Box::new(Trickle(0)))
        }
    }
    let client = timed(1500.0);
    let src = BinarySource::from_content(Rc::new(Slow), None, None);
    let plan = RUSTCRATE::utility::binary::BodyPlan::new(vec![RUSTCRATE::utility::binary::PlanPart::Source(src)], None);
    let ctx = transfer_ctx(&client, Some("write"), Some(Rc::new(plan)));
    assert_eq!(status(&fetch(&client, &ctx, &format!("{}/up-slow", base), "PUT", None).expect("L7 upload")), 200);
    let (_, body) = download(&timed(1000.0), &base, "/stall-body");
    assert_eq!(kind(&body.expect("a body").err().expect("L7 stall")).1, "idle");
}

// --- the core read, the binary feature off ----------------------------------

// A file read in core holds the type, identity and length rules, by the
// functions the feature uses: answered from a script, nothing listening.
#[test]
fn codec_core_read() {
    let config = make_config();
    let entmap = getp(&config, "entity");
    let mut read: Option<(String, String, Value)> = None;
    for ename in keys(&entmap) {
        let ops = getp(&getp(&entmap, &ename), "op");
        for (slot, _, _) in slots_of(&ename).into_iter().filter(|(_, r, _)| *r) {
            if read.is_none() {
                read = slot_point(&ops, slot, true).map(|point| (ename.clone(), slot.to_string(), point));
            }
        }
    }
    let Some((ename, slot, point)) = read else {
        println!("codec: core read ran 0 case(s), 0 failed");
        return;
    };
    let media = get_str(&getp(&point, "response"), "media").unwrap_or_default();
    let file: Vec<u8> = [b"CORE-".to_vec(), vec![b'c'; 95]].concat();
    let answer = |headers: Vec<(&str, String)>, body: &[u8]| {
        let hs = Value::empty_map();
        for (k, v) in headers {
            setp(&hs, k, Value::str(v));
        }
        jo(vec![
            ("status", Value::Num(200.0)),
            ("statusText", Value::str("OK")),
            ("headers", hs),
            ("body", RUSTCRATE::utility::media::bytes_value(body)),
        ])
    };
    let sent: Rc<std::cell::RefCell<Vec<Value>>> = Rc::new(std::cell::RefCell::new(Vec::new()));
    let core = |reply: Value| -> (Client, CodecEntity) {
        let seen = sent.clone();
        let fetch = RUSTCRATE::core::helpers::vfn(move |args| {
            let def = RUSTCRATE::utility::voxgigstruct::get_elem(args, &Value::Num(1.0), Value::Noval);
            seen.borrow_mut().push(getp(&def, "headers"));
            reply.clone()
        });
        let client = new_client(jo(vec![("base", Value::str("http://api.test")), ("auth", jo(vec![("active", Value::Bool(false))])), ("system", jo(vec![("fetch", fetch)]))]));
        let e = entity(&client, &ename).expect("the generated codec table names the entity");
        (e.set)(params(&point));
        (client, e)
    };
    let typed = |extra: Vec<(&'static str, String)>| {
        let mut h = vec![("content-type", media.clone())];
        h.extend(extra);
        h
    };
    let read_of = |e: &CodecEntity| (e.bytes.as_ref().expect("a binary read"))(&slot, Value::Noval, Value::Noval);

    let (_c, e) = core(answer(typed(vec![("content-length", "100".into()), ("content-encoding", "identity, IDENTITY".into())]), &file));
    assert_eq!(read_of(&e).expect("identity listed twice is identity"), file);
    let asked: Vec<String> = match sent.borrow().last() {
        Some(Value::Map(m)) => m.borrow().iter().filter(|(k, _)| k.eq_ignore_ascii_case("accept-encoding"))
            .filter_map(|(_, v)| v.as_str().map(String::from)).collect(),
        _ => Vec::new(),
    };
    assert_eq!(asked, vec!["identity".to_string()], "the core read asks for the bytes as stored");

    let (_c, e) = core(answer(typed(vec![("content-encoding", "gzip".into())]), &file));
    let err = read_of(&e).err().expect("a coded answer is refused");
    assert_eq!(err.code, "binary_type_unexpected", "{}", err.msg);
    assert!(err.msg.contains("content-encoding gzip"), "{}", err.msg);

    let (_c, e) = core(answer(vec![("content-type", "text/html".into())], b"<b>x"));
    assert_eq!(read_of(&e).err().map(|e| e.code), Some("binary_type_unexpected".to_string()));

    let (_c, e) = core(answer(typed(vec![("content-length", "200".into())]), &file));
    let err = read_of(&e).err().expect("a short body is refused");
    assert_eq!(err.code, "binary_truncated", "{}", err.msg);
    assert!(err.msg.contains("100 of the 200 bytes"), "{}", err.msg);

    struct Broken(usize);
    impl Read for Broken {
        fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
            if 40 <= self.0 {
                return Err(std::io::Error::other("socket hang up"));
            }
            let n = buf.len().min(40 - self.0);
            buf[..n].fill(b'c');
            self.0 += n;
            Ok(n)
        }
    }
    let (client, e) = core(Value::Noval);
    let headers = typed(vec![("content-length", "100".into())]);
    let util = client.get_root_ctx().util();
    *util.fetcher.borrow_mut() = Rc::new(move |ctx, _url, _def| {
        *ctx.stream_in.borrow_mut() = Some(Box::new(Broken(0)));
        let hs = Value::empty_map();
        for (k, v) in &headers {
            setp(&hs, k, Value::str(v.clone()));
        }
        Ok(jo(vec![("status", Value::Num(200.0)), ("statusText", Value::str("OK")), ("headers", hs)]))
    });
    let err = read_of(&e).err().expect("a body that breaks is refused");
    assert_eq!(err.code, "binary_truncated", "{}", err.msg);
    assert!(!format!("{}{}", err.msg, err.to_json()).contains("socket hang up"), "{}", err.msg);
    println!("codec: core read ran 5 case(s), 0 failed");
}
