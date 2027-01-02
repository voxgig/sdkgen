use std::borrow::Cow;
use std::cell::RefCell;
use std::collections::{HashMap, HashSet};
use std::rc::Rc;

use crate::core::context::Context;
use crate::core::error::ProjectNameError;
use crate::core::helpers::{getp, getpath, jo, setp};
use crate::core::response::{header_value, is_binary_response, Response};
use crate::core::spec::Spec;
use crate::core::types::OutVal;
use crate::utility::binary::{wire_text, Lifted};
use crate::utility::media::{is_raw_request, RAW_BODY};
use crate::utility::option::{entry, path, walk};
use crate::utility::voxgigstruct as vs;
use crate::utility::voxgigstruct::Value;

// Every registered secret VALUE (and its encoded forms) is replaced wherever
// it appears in a string, and every value under a sensitive KEY name is
// masked whatever it holds. The registry is the Rc-shared `values` list of
// the context's `cleancfg`, held beside the options rather than in them, so a
// feature registering a value later reaches the list every context reads.

const MAXDEPTH: usize = 32;
// How deep JSON is followed inside JSON strings. Each level is written back
// with its escapes escaped, so one more level can double the text.
const MAXNEST: usize = 8;
const CIRCULAR: &str = "[circular]";
const DEFAULT_MASK: &str = "[redacted]";

// The key of what stands in for a body of bytes; its value is the kind.
const BINARY: &str = "binary$";

// The letters that escape a character in a JSON string, and what each says.
const ESCAPES: &[u8] = b"\"\\/bfnrt";
const CONTROLS: &[u8] = b"\"\\/\x08\x0C\n\r\t";

// The search of a text for held links stays linear while no link holds more
// URLs than this.
const MOST_URLS: usize = 8;

struct CleanConfig {
    active: bool,
    keys: Vec<String>,
    values: Vec<String>,
    mask: String,
    hint: usize,
    min: usize,
    links: Option<Links>,
}

// The links that a call holds, in every form each travels in: the URLs sorted,
// each with the place of the longest other that it begins with, and the ones
// that name no host, which are told by standing alone.
struct Links {
    urls: Vec<Vec<u8>>,
    inner: Vec<Option<usize>>,
    alone: HashSet<Vec<u8>>,
}

// What stands in a text from one place to another, and what to write there.
struct Span {
    from: usize,
    to: usize,
    clear: Vec<u8>,
}

// Where the live bodies of this call that are bytes are held, each with its
// type. Handles, so a body is compared in place, never copied.
struct BinaryBody {
    spec: Option<Rc<RefCell<Spec>>>,
    reqdata: Value,
    lifted: Value,
    media: Option<String>,
    response: Option<Rc<RefCell<Response>>>,
    ctype: Option<String>,
}

fn normkey(key: &str) -> String {
    key.to_lowercase()
        .chars()
        .filter(|c| '-' != *c && '_' != *c)
        .collect()
}

// The names a list of keys gives, each as a key is compared.
fn clean_keys(keys: &Value) -> Vec<String> {
    clean_values(keys)
        .iter()
        .map(|k| normkey(k))
        .filter(|k| !k.is_empty())
        .collect()
}

/// The strings a list holds; anything else holds none.
pub fn clean_values(values: &Value) -> Vec<String> {
    match values {
        Value::List(l) => l
            .borrow()
            .iter()
            .filter_map(|v| match v {
                Value::Str(s) => Some(s.clone()),
                _ => None,
            })
            .collect(),
        _ => Vec::new(),
    }
}

fn count(val: &Value, dflt: usize) -> usize {
    match val {
        Value::Num(n) if n.is_finite() && 0.0 <= *n && 0.0 == n.fract() => *n as usize,
        _ => dflt,
    }
}

const CLEAN: [&str; 6] = ["active", "keys", "values", "mask", "hint", "min"];

/// Each clean setting's default: the table's where the spec holds a type, else the spec's.
pub fn clean_defaults() -> Value {
    let spec = crate::core::schema::optspec();
    let out = Value::empty_map();
    for key in CLEAN {
        let id = format!("clean.{}", key);
        let val = match entry(&id) {
            Some(found) if found.default.is_some() => found.default_value(),
            _ => walk(&spec, &path(&id)),
        };
        setp(&out, key, val);
    }
    out
}

/// The clean registry from a clean option block: what make_options stores
/// on the context as `cleancfg`.
pub fn make_clean_config(cleanopts: &Value) -> Value {
    let active = !matches!(getp(cleanopts, "active"), Value::Bool(false));
    let mask = match getp(cleanopts, "mask") {
        Value::Str(s) => s,
        _ => DEFAULT_MASK.to_string(),
    };
    jo(vec![
        ("active", Value::Bool(active)),
        (
            "keys",
            Value::list(clean_keys(&getp(cleanopts, "keys")).into_iter().map(Value::str).collect()),
        ),
        ("values", Value::empty_list()),
        ("mask", Value::str(mask)),
        ("hint", Value::Num(count(&getp(cleanopts, "hint"), 0) as f64)),
        ("min", Value::Num(count(&getp(cleanopts, "min"), 4).max(1) as f64)),
    ])
}

// A context without a registry (make_error is reached with a bare one) still
// masks by the defaults.
fn config_block(ctx: &Context) -> Value {
    let cfg = ctx.cleancfg.borrow().clone();
    if let Value::Map(_) = cfg {
        return cfg;
    }
    make_clean_config(&clean_defaults())
}

fn read_config(block: &Value) -> CleanConfig {
    CleanConfig {
        active: !matches!(getp(block, "active"), Value::Bool(false)),
        keys: clean_values(&getp(block, "keys")),
        values: clean_values(&getp(block, "values")),
        mask: match getp(block, "mask") {
            Value::Str(s) => s,
            _ => DEFAULT_MASK.to_string(),
        },
        hint: count(&getp(block, "hint"), 0),
        min: least(block),
        links: None,
    }
}

// The shortest text that the registry takes for a secret.
fn least(block: &Value) -> usize {
    count(&getp(block, "min"), 4).max(1)
}

// The client's registry, and what this call alone masks beside it.
fn call_config(ctx: &Context) -> CleanConfig {
    let mut cfg = read_config(&config_block(ctx));
    let own = clean_values(&ctx.out_val("clean"));
    if !own.is_empty() {
        cfg.values.extend(own);
        cfg.values.sort_by(|a, b| b.len().cmp(&a.len()));
    }
    cfg.links = call_links(ctx, cfg.min);
    cfg
}

// The model says where a link may stand: its name need not tell a capability.
// None is registered, for a list holds many, and an entity keeps its own.
fn call_links(ctx: &Context, min: usize) -> Option<Links> {
    // A context can outlive its entity, which it holds weakly.
    let entity = ctx.entity();
    let name = entity.as_ref().map_or_else(|| ctx.op.borrow().entity.clone(), |e| e.get_name());
    let paths = getpath(&["entity", &name, "links"], &ctx.config.borrow());
    if !matches!(paths, Value::List(_)) {
        return None;
    }

    let mut met: HashSet<Vec<u8>> = HashSet::new();
    let (mut held, mut alone) = (HashSet::new(), HashSet::new());
    let mut add = |link: &[u8]| {
        if met.contains(link) || length(link) < min || !link.iter().any(|c| b"/?".contains(c)) {
            return;
        }
        met.insert(link.to_vec());
        for form in forms(link) {
            if starts_url(&form) && url_starts(&form).len() <= MOST_URLS {
                held.insert(form);
            } else {
                alone.insert(form);
            }
        }
    };

    let mut fields: Vec<Vec<String>> = Vec::new();
    for path in clean_values(&paths) {
        match path.strip_prefix("header:") {
            Some(name) => {
                if let Some(response) = ctx.response.borrow().as_ref() {
                    add(header_value(&response.borrow().headers, name).as_bytes());
                }
            }
            None => fields.push(path.split('.').map(String::from).collect()),
        }
    }

    // Records can hold each other, so each is walked once.
    let own = entity.and_then(|e| e.held_data()).unwrap_or_else(|| ctx.data.borrow().clone());
    let mut nodes = vec![own, ctx.reqdata.borrow().clone()];
    let result = ctx.result.borrow().clone();
    let result = result.as_ref().map(|result| result.borrow());
    if let Some(result) = &result {
        nodes.extend([result.body.clone(), result.resdata.clone()]);
    }
    let mut walked = HashSet::new();
    while let Some(node) = nodes.pop() {
        if !node_ptr(&node).map_or(false, |at| walked.insert(at)) {
            continue;
        }
        match &node {
            Value::Map(m) => {
                for path in &fields {
                    let link = path.iter().fold(node.clone(), |at, name| getp(&at, name));
                    add(link.as_str().unwrap_or("").as_bytes());
                }
                nodes.extend(m.borrow().values().filter(|v| node_ptr(v).is_some()).cloned());
            }
            Value::List(l) => nodes.extend(l.borrow().iter().filter(|v| node_ptr(v).is_some()).cloned()),
            _ => {}
        }
    }

    // An answer already read has its text on the response before a result is made.
    let response = ctx.response.borrow().clone();
    let response = response.as_ref().map(|response| response.borrow());
    let read = response.as_ref().filter(|r| {
        !is_binary_response(&ctx.point.borrow(), &header_value(&r.headers, "content-type"))
    });
    let text = result.as_ref().map(|r| &r.text).filter(|text| !text.is_noval());
    let text = text.or(read.map(|r| &r.body));
    // An event stream, or an answer that did not parse, has its fields there alone.
    let unread = |body: &Value| body.is_nullish() || !getp(body, RAW_BODY).is_nullish();
    if let Some(Value::Str(text)) = text.filter(|_| result.as_ref().map_or(true, |r| unread(&r.body))) {
        let names: Vec<&[u8]> = fields.iter().filter_map(|path| path.last()).map(|name| name.as_bytes()).collect();
        field_texts(text.as_bytes(), &names).iter().for_each(|link| add(link));
    }

    if held.is_empty() && alone.is_empty() {
        return None;
    }
    Some(sort_links(held, alone))
}

// In order, what one URL begins with stands before it, so the nearest before it
// that it begins with is the longest.
fn sort_links(held: HashSet<Vec<u8>>, alone: HashSet<Vec<u8>>) -> Links {
    let mut urls: Vec<Vec<u8>> = held.into_iter().collect();
    urls.sort();
    let mut inner: Vec<Option<usize>> = Vec::with_capacity(urls.len());
    for i in 0..urls.len() {
        let mut at = i.checked_sub(1);
        while let Some(before) = at.filter(|at| !urls[i].starts_with(&urls[*at])) {
            at = inner[before];
        }
        inner.push(at);
    }
    Links { urls, inner, alone }
}

// The longest URL held that a text begins with. Where the last in order that is
// not after the text is no such URL, each that is one begins it too.
fn link_at<'a>(links: &'a Links, text: &[u8]) -> Option<&'a [u8]> {
    let mut at = links.urls.partition_point(|url| url.as_slice() <= text).checked_sub(1);
    let same = at.map_or(0, |at| links.urls[at].iter().zip(text).take_while(|(a, b)| a == b).count());
    while let Some(longer) = at.filter(|at| same < links.urls[*at].len()) {
        at = links.inner[longer];
    }
    at.map(|at| links.urls[at].as_slice())
}

/// Standard base64 (RFC 4648), for the encoded form of a registered value
/// and for the `Authorization: Basic` composite.
pub fn base64_encode(input: &[u8]) -> String {
    const ALPHABET: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

    let mut out = String::with_capacity((input.len() + 2) / 3 * 4);

    for chunk in input.chunks(3) {
        let b0 = chunk[0] as usize;
        let b1 = *chunk.get(1).unwrap_or(&0) as usize;
        let b2 = *chunk.get(2).unwrap_or(&0) as usize;

        out.push(ALPHABET[b0 >> 2] as char);
        out.push(ALPHABET[((b0 & 0x03) << 4) | (b1 >> 4)] as char);
        out.push(if 1 < chunk.len() {
            ALPHABET[((b1 & 0x0f) << 2) | (b2 >> 6)] as char
        } else {
            '='
        });
        out.push(if 2 < chunk.len() {
            ALPHABET[b2 & 0x3f] as char
        } else {
            '='
        });
    }

    out
}

// The encoded forms a value travels in: Basic and Bearer both carry base64,
// a query credential is percent-encoded, and a JSON dump escapes it.
fn forms(value: &[u8]) -> Vec<Vec<u8>> {
    let mut out: Vec<Vec<u8>> = vec![value.to_vec()];
    let mut add = |form: Vec<u8>| {
        if !form.is_empty() && !out.contains(&form) {
            out.push(form);
        }
    };
    add(base64_encode(value).into_bytes());
    if let Ok(text) = std::str::from_utf8(value) {
        add(vs::esc_url(&Value::str(text)).into_bytes());
    }
    add(between(&quote(value)).to_vec());
    out
}

/// Register a secret value in a clean registry. Idempotent; shorter than
/// `min` is not a secret the SDK can mask without blanking ordinary text.
/// Anything but a registry map registers nothing.
pub fn clean_add_cfg(block: &Value, value: &str) {
    if !matches!(block, Value::Map(_)) {
        return;
    }
    let list = match getp(block, "values") {
        Value::List(l) => l,
        _ => {
            let l = Value::empty_list();
            setp(block, "values", l.clone());
            match l {
                Value::List(l) => l,
                _ => return,
            }
        }
    };
    register(&mut list.borrow_mut(), least(block), value);
}

// Longest first, so a prefix of one value cannot break another.
fn register(values: &mut Vec<Value>, min: usize, value: &str) {
    if value.chars().count() < min {
        return;
    }
    let held = values.len();
    for form in forms(value.as_bytes()) {
        let form = Value::str(as_text(form));
        if !values.contains(&form) && form.as_str().map_or(false, |s| min <= s.chars().count()) {
            values.push(form);
        }
    }
    if held < values.len() {
        let size = |v: &Value| v.as_str().map_or(0, |s| s.len());
        values.sort_by(|a, b| size(b).cmp(&size(a)));
    }
}

/// Register a secret value the context's registry will mask from now on.
pub fn clean_add(ctx: &Rc<Context>, value: &str) {
    let cfg = ctx.cleancfg.borrow().clone();
    clean_add_cfg(&cfg, value);
}

/// For a value that is a secret of this call alone, which ends with it: a
/// client that kept each would hold and search more with every download.
pub fn clean_add_call(ctx: &Rc<Context>, value: &str) {
    let mut own = match ctx.out_val("clean") {
        Value::List(l) => l.borrow().clone(),
        _ => Vec::new(),
    };
    register(&mut own, least(&config_block(ctx)), value);
    ctx.out_set("clean", OutVal::Val(Value::list(own)));
}

// A text here is bytes: half of a surrogate pair, which a JSON string can
// state, is in no `str`, and a place in a text may split a character.
fn as_text(text: Vec<u8>) -> String {
    String::from_utf8(text).unwrap_or_else(|e| String::from_utf8_lossy(e.as_bytes()).into_owned())
}

// How many characters a text holds.
fn length(text: &[u8]) -> usize {
    text.iter().filter(|c| 0x80 != *c & 0xC0).count()
}

fn mask_value(cfg: &CleanConfig, value: &[u8]) -> Vec<u8> {
    let mut out = cfg.mask.clone().into_bytes();
    if 0 < cfg.hint && 2 * cfg.hint < length(value) {
        let mut at = value.len();
        for _ in 0..cfg.hint {
            at -= 1 + value[..at].iter().rev().take_while(|c| 0x80 == *c & 0xC0).count();
        }
        out.extend_from_slice(&value[at..]);
    }
    out
}

fn clean_string(cfg: &CleanConfig, text: &str) -> String {
    as_text(clean_text(cfg, text.as_bytes(), 0))
}

fn clean_text(cfg: &CleanConfig, text: &[u8], nest: usize) -> Vec<u8> {
    if cfg.links.as_ref().map_or(false, |links| links.alone.contains(text)) {
        return mask_value(cfg, text);
    }
    let mut spans = field_spans(cfg, text, nest);
    if let Some(links) = &cfg.links {
        spans.extend(link_spans(cfg, links, text));
    }
    let mut out = mask_spans(cfg, text, spans);
    for value in &cfg.values {
        let found = value_spans(cfg, &out, value);
        if !found.is_empty() {
            out = written(&out, found);
        }
    }
    out
}

// Where a registered value stands in a text. It holds no half of a surrogate
// pair, so it stands between two of them.
fn value_spans(cfg: &CleanConfig, text: &[u8], value: &str) -> Vec<Span> {
    let mut spans = Vec::new();
    let mut from = 0;
    while from < text.len() {
        let part = std::str::from_utf8(&text[from..]).or_else(|e| std::str::from_utf8(&text[from..][..e.valid_up_to()]));
        let part = part.unwrap_or("");
        // To ask first is cheap; a search for each place is dear to set up.
        let found = part.contains(value).then(|| part.match_indices(value));
        for (at, _) in found.into_iter().flatten() {
            spans.push(Span { from: from + at, to: from + at + value.len(), clear: mask_value(cfg, value.as_bytes()) });
        }
        from += part.len() + 1;
    }
    spans
}

// The secrets of a text are masked at once: a mask could hide a name or a link
// from the next search. A registered value that holds a field, as a key file
// does, is masked whole.
fn mask_spans(cfg: &CleanConfig, text: &[u8], mut spans: Vec<Span>) -> Vec<u8> {
    if spans.is_empty() {
        return text.to_vec();
    }
    for value in &cfg.values {
        spans.extend(value_spans(cfg, text, value));
    }
    spans.sort_by(|a, b| a.from.cmp(&b.from).then(b.to.cmp(&a.to)));
    let mut merged: Vec<Span> = Vec::with_capacity(spans.len());
    for span in spans {
        match merged.last_mut() {
            Some(last) if span.from < last.to => {
                if last.to < span.to {
                    last.to = span.to;
                    last.clear = cfg.mask.clone().into_bytes();
                }
            }
            _ => merged.push(span),
        }
    }
    written(text, merged)
}

// A text with what each span says in its place, in order.
fn written(text: &[u8], spans: Vec<Span>) -> Vec<u8> {
    let mut out = Vec::with_capacity(text.len());
    let mut at = 0;
    for span in spans {
        out.extend_from_slice(&text[at..span.from]);
        out.extend_from_slice(&span.clear);
        at = span.to;
    }
    out.extend_from_slice(&text[at..]);
    out
}

fn link_spans(cfg: &CleanConfig, links: &Links, text: &[u8]) -> Vec<Span> {
    let found = url_starts(text).into_iter().filter_map(|at| Some((at, link_at(links, &text[at..])?)));
    found.map(|(from, link)| Span { from, to: from + link.len(), clear: mask_value(cfg, link) }).collect()
}

fn url_starts(text: &[u8]) -> Vec<usize> {
    (0..text.len()).filter(|at| starts_url(&text[*at..])).collect()
}

// Whether a URL begins a text, its scheme in any case: as it stands,
// percent-encoded or in base64.
fn starts_url(text: &[u8]) -> bool {
    let begins = |text: &[u8], start: &[u8]| {
        text.len() >= start.len() && text[..start.len()].eq_ignore_ascii_case(start)
    };
    let among = |at: usize, set: &[u8]| text.get(at).map_or(false, |c| set.contains(&c.to_ascii_lowercase()));
    match text.first().map(u8::to_ascii_lowercase) {
        Some(b'h') if begins(text, b"http") => {
            let rest = if among(4, b"s") { &text[5..] } else { &text[4..] };
            begins(rest, b"://") || begins(rest, b"%3a%2f%2f")
        }
        Some(b'a' | b's') => {
            among(1, b"hf") && among(2, b"r") && among(3, b"0u") && among(4, b"cu")
                && (begins(&text[5..], b"dovl") || (among(5, b"hf") && begins(&text[6..], b"m6ly")))
        }
        _ => false,
    }
}

// JSON inside a text: what stands under a sensitive name, and each string that
// holds JSON or a link in turn. A text need not begin where a string does, so
// each quote may open one: every second quote belongs to the same reading,
// which masks a value within another once.
fn field_spans(cfg: &CleanConfig, text: &[u8], nest: usize) -> Vec<Span> {
    let mut spans = Vec::new();
    let mut named: HashMap<&[u8], bool> = HashMap::new();
    let mut masked = [0, 0];
    let (mut reading, mut rest) = (0, 0);
    while let Some(at) = next_quote(text, rest) {
        let next = string_end(text, at);
        let token = &text[at..next];
        if let Some(from) = field_value(text, next).filter(|from| masked[reading] <= *from) {
            let secret = *named.entry(token).or_insert_with(|| {
                unquote(token).map_or(false, |name| sensitive_key(cfg, Some(&String::from_utf8_lossy(&name))))
            });
            if secret {
                let to = value_end(text, from);
                masked[reading] = to;
                let value = &text[from..to];
                if !value.is_empty() && b"null" != value {
                    let clear = unquote(value).map_or(cfg.mask.clone().into_bytes(), |held| mask_value(cfg, &held));
                    spans.push(Span { from, to, clear: quote(&clear) });
                }
            }
        }
        // An escape can hide what a string says from a search of the text.
        if token.windows(2).any(|pair| b'\\' == pair[0] && b"\"/u\\".contains(&pair[1])) {
            if let Some(held) = unquote_cut(token) {
                let clear = if nest < MAXNEST { clean_text(cfg, &held, nest + 1) } else { cfg.mask.clone().into_bytes() };
                if *held != *clear {
                    spans.push(Span { from: at, to: next, clear: quote(&clear) });
                }
            }
        }
        if let Some(links) = &cfg.links {
            let link = between(token);
            if links.alone.contains(link) {
                spans.push(Span { from: at + 1, to: at + 1 + link.len(), clear: mask_value(cfg, link) });
            }
        }
        reading = 1 - reading;
        rest = next.max(at + 2) - 1;
    }
    spans
}

// Where the value of a JSON field begins, for a name that ends at `end`.
fn field_value(text: &[u8], end: usize) -> Option<usize> {
    let colon = past_space(text, end);
    (Some(&b':') == text.get(colon)).then(|| past_space(text, colon + 1))
}

// What a text states, as JSON does, for each field of these names, however it
// spells them.
fn field_texts(text: &[u8], names: &[&[u8]]) -> Vec<Vec<u8>> {
    let mut out = Vec::new();
    let mut rest = 0;
    while let Some(at) = next_quote(text, rest) {
        let next = string_end(text, at);
        if let Some(from) = field_value(text, next).filter(|from| text[*from..].starts_with(b"\"")) {
            if unquote(&text[at..next]).map_or(false, |name| names.contains(&&*name)) {
                out.extend(unquote_cut(&text[from..string_end(text, from)]).map(Cow::into_owned));
            }
        }
        rest = next.max(at + 2) - 1;
    }
    out
}

fn next_quote(text: &[u8], from: usize) -> Option<usize> {
    text[from..].iter().position(|c| b'"' == *c).map(|found| from + found)
}

fn past_space(text: &[u8], at: usize) -> usize {
    at + text[at..].iter().take_while(|c| **c <= b' ').count()
}

// Past the JSON string that begins at `at`.
fn string_end(text: &[u8], at: usize) -> usize {
    let mut i = at + 1;
    while i < text.len() {
        match text[i] {
            b'\\' => i += 1,
            b'"' => return i + 1,
            _ => {}
        }
        i += 1;
    }
    text.len()
}

// Past the JSON value that begins at `at`, a list or a map whole.
fn value_end(text: &[u8], at: usize) -> usize {
    let mut depth = 0;
    let mut i = at;
    while i < text.len() {
        match text[i] {
            b'"' => {
                i = string_end(text, i);
                if 0 == depth {
                    return i;
                }
                continue;
            }
            b'{' | b'[' => depth += 1,
            b'}' | b']' if 0 == depth => return i,
            b'}' | b']' => {
                depth -= 1;
                if 0 == depth {
                    return i + 1;
                }
            }
            c if 0 == depth && (b',' == c || c <= b' ') => return i,
            _ => {}
        }
        i += 1;
    }
    text.len()
}

// What a JSON string says; None where the text is no whole one.
fn unquote(token: &[u8]) -> Option<Cow<'_, [u8]>> {
    match token {
        [b'"', body @ .., b'"'] => unescape(body),
        _ => None,
    }
}

// Half of a surrogate pair stays, as the bytes UTF-8 would give it, so that
// quote can write it back.
fn unescape(body: &[u8]) -> Option<Cow<'_, [u8]>> {
    if !body.contains(&b'\\') {
        return Some(Cow::Borrowed(body));
    }
    let mut out = Vec::with_capacity(body.len());
    let mut at = 0;
    while let Some(c) = body.get(at) {
        at += 1;
        if *c < b' ' || b'"' == *c {
            return None;
        }
        if b'\\' != *c {
            out.push(*c);
            continue;
        }
        if let Some(plain) = ESCAPES.iter().position(|e| body.get(at) == Some(e)) {
            out.push(CONTROLS[plain]);
            at += 1;
            continue;
        }
        let mut code = escaped_code(&body[at..])?;
        at += 5;
        let low = body.get(at..).and_then(|rest| rest.strip_prefix(b"\\")).and_then(escaped_code);
        if let (0xD800..=0xDBFF, Some(low @ 0xDC00..=0xDFFF)) = (code, low) {
            code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00);
            at += 6;
        }
        match char::from_u32(code) {
            Some(c) => out.extend_from_slice(c.encode_utf8(&mut [0; 4]).as_bytes()),
            None => out.extend([0xED, 0x80 | (code >> 6 & 0x3F) as u8, 0x80 | (code & 0x3F) as u8]),
        }
    }
    Some(Cow::Owned(out))
}

// The code that `u` and its digits stand for, where a text begins with them.
fn escaped_code(text: &[u8]) -> Option<u32> {
    let digits = text.strip_prefix(b"u")?.get(..4)?;
    digits.iter().try_fold(0, |code, digit| Some(code << 4 | (*digit as char).to_digit(16)?))
}

// A JSON string as JSON.stringify writes it.
fn quote(text: &[u8]) -> Vec<u8> {
    let mut out = vec![b'"'];
    let mut at = 0;
    while at < text.len() {
        let c = text[at];
        match (CONTROLS.iter().position(|e| c == *e && b'/' != c), &text[at..]) {
            (Some(plain), _) => out.extend([b'\\', ESCAPES[plain]]),
            (_, [0xED, high @ 0xA0..=0xBF, low, ..]) => {
                let code = 0xD000 | u32::from(high & 0x3F) << 6 | u32::from(low & 0x3F);
                out.extend(format!("\\u{:04x}", code).bytes());
                at += 2;
            }
            _ if c < b' ' => out.extend(format!("\\u{:04x}", c).bytes()),
            _ => out.push(c),
        }
        at += 1;
    }
    out.push(b'"');
    out
}

// What stands between a string's quotes, the last of which a cut text lacks.
fn between(token: &[u8]) -> &[u8] {
    match token {
        [_, body @ .., b'"'] | [_, body @ ..] => body,
        _ => token,
    }
}

// As unquote, for a string that may run past the end of its text.
fn unquote_cut(token: &[u8]) -> Option<Cow<'_, [u8]>> {
    unquote(token).or_else(|| unescape(&token[1..])).or_else(|| unescape(&uncut(token)[1..]))
}

// Without the escape that the end of a text cuts short.
fn uncut(token: &[u8]) -> &[u8] {
    let cut = |at: &usize| match &token[*at..] {
        [b'\\'] => true,
        [b'\\', b'u' | b'U', digits @ ..] => digits.iter().all(u8::is_ascii_hexdigit),
        _ => false,
    };
    let from = token.len().saturating_sub(5);
    (from..token.len()).find(cut).map_or(token, |at| &token[..at])
}

fn sensitive_key(cfg: &CleanConfig, key: Option<&str>) -> bool {
    let key = match key {
        Some(k) => k,
        None => return false,
    };
    let nk = normkey(key);
    cfg.keys.iter().any(|k| nk.contains(k.as_str()))
}

pub(crate) fn node_ptr(val: &Value) -> Option<usize> {
    match val {
        Value::List(l) => Some(Rc::as_ptr(l) as *const () as usize),
        Value::Map(m) => Some(Rc::as_ptr(m) as *const () as usize),
        _ => None,
    }
}

// What a link states for itself is secret, so its answer's text is not shown
// until it is taken.
fn untaken_link(ctx: &Context) -> bool {
    let waits = ctx.transfer().map_or(false, |transfer| transfer.borrow().answered.is_some());
    let result = ctx.result.borrow().clone();
    waits && result.map_or(true, |result| result.borrow().body.is_nullish())
}

// The request body of a point the model marks binary, and a response body
// that is bytes. A string or a list shorter than the registry accepts is not
// told from ordinary data.
fn binary_body(ctx: &Context) -> Option<BinaryBody> {
    let point = ctx.point.borrow();
    let body = getp(&point, "body");
    let raw = is_raw_request(&point) && getp(&body, "binary") == Value::Bool(true);
    // An encoded multipart body, and a form body that carries a file, are a
    // string or a list of byte values here: described by the point's kind.
    let files = match getp(&body, "fields") {
        Value::List(l) => l.borrow().iter().any(|f| getp(f, "binary") == Value::Bool(true)),
        _ => false,
    };
    let kind = getp(&body, "kind");
    let encoded = kind == Value::str("multipart") || (kind == Value::str("form") && files);
    let sent = raw || encoded;
    let response = ctx.response.borrow().clone();
    let ctype = response.as_ref().map(|r| header_value(&r.borrow().headers, "content-type"));
    let answered =
        untaken_link(ctx) || ctype.as_deref().map_or(false, |t| is_binary_response(&point, t));
    if !sent && !answered {
        return None;
    }
    let min = count(&getp(&config_block(ctx), "min"), 4).max(1);
    let long = |live: &Value| match live {
        Value::Str(s) => min <= s.chars().take(min).count(),
        Value::List(l) => min <= l.borrow().len(),
        _ => false,
    };
    let spec = ctx.spec.borrow().clone().filter(|spec| sent && long(&spec.borrow().body));
    let reqdata = match &*ctx.reqdata.borrow() {
        Value::Map(data) if raw && data.borrow().get(RAW_BODY).map_or(false, &long) => {
            Value::Map(data.clone())
        }
        _ => Value::Noval,
    };
    let lifted = ctx
        .sources
        .borrow()
        .iter()
        .flatten()
        .find_map(|(name, v)| match v {
            Lifted::Data(d) if raw && RAW_BODY == name && long(d) => Some(d.clone()),
            _ => None,
        })
        .unwrap_or(Value::Noval);
    let response = response.filter(|r| answered && long(&r.borrow().body));
    if spec.is_none() && reqdata.is_noval() && lifted.is_noval() && response.is_none() {
        return None;
    }
    let media = if encoded {
        spec.as_ref()
            .map(|s| header_value(&s.borrow().headers, "content-type"))
            .filter(|t| !t.is_empty())
    } else {
        match getp(&body, "media") {
            Value::Str(s) => Some(s),
            _ => None,
        }
    };
    let ctype = ctype.filter(|t| !t.is_empty());
    Some(BinaryBody { spec, reqdata, lifted, media, response, ctype })
}

fn is_request_body(bin: &BinaryBody, val: &Value) -> bool {
    if let Some(spec) = &bin.spec {
        if spec.borrow().body == *val {
            return true;
        }
    }
    if !bin.lifted.is_noval() && bin.lifted == *val {
        return true;
    }
    match &bin.reqdata {
        Value::Map(data) => data.borrow().get(RAW_BODY).map_or(false, |body| body == val),
        _ => false,
    }
}

fn is_response_body(bin: &BinaryBody, val: &Value) -> bool {
    bin.response.as_ref().map_or(false, |r| r.borrow().body == *val)
}

// Bytes are described, never copied (ADR-006). The value union has no
// variant for bytes: a string, or a list of byte values, is bytes only as a
// live body, by identity or equal content. A response read as text does not
// say how many bytes it was, so it is not sized.
fn describe_binary(val: &Value, bin: Option<&BinaryBody>) -> Option<Value> {
    let bin = bin?;
    let size = match val {
        Value::Str(s) => s.len(),
        Value::List(l) => l.borrow().len(),
        _ => return None,
    };
    let (media, sized) = if is_request_body(bin, val) {
        (&bin.media, true)
    } else if is_response_body(bin, val) {
        (&bin.ctype, matches!(val, Value::List(_)))
    } else {
        return None;
    };
    let desc = jo(vec![(BINARY, Value::str("bytes"))]);
    if sized {
        setp(&desc, "size", Value::Num(size as f64));
    }
    if let Some(media) = media {
        setp(&desc, "type", Value::str(media.clone()));
    }
    Some(desc)
}

// A plain-data copy of what is about to leave: functions are dropped,
// cycles are cut, and no live node is shared with the copy - masking the
// copy must never mask the pipeline's own spec.
fn snapshot(
    cfg: &CleanConfig,
    bin: Option<&BinaryBody>,
    val: &Value,
    key: Option<&str>,
    depth: usize,
    seen: &mut Vec<usize>,
) -> Value {
    match val {
        Value::Noval | Value::Null => val.clone(),
        Value::Str(s) => {
            if sensitive_key(cfg, key) {
                Value::str(as_text(mask_value(cfg, s.as_bytes())))
            } else if let Some(desc) = describe_binary(val, bin) {
                desc
            } else {
                Value::str(clean_string(cfg, s))
            }
        }
        Value::Func(_) => Value::Noval,
        Value::Bool(_) | Value::Num(_) | Value::Sentinel(_) => {
            if sensitive_key(cfg, key) {
                Value::str(cfg.mask.clone())
            } else {
                val.clone()
            }
        }
        Value::List(_) | Value::Map(_) => {
            let ptr = node_ptr(val).unwrap_or(0);
            if MAXDEPTH <= depth || seen.contains(&ptr) {
                return Value::str(CIRCULAR);
            }
            if sensitive_key(cfg, key) {
                return Value::str(cfg.mask.clone());
            }
            if let Some(desc) = describe_binary(val, bin) {
                return desc;
            }
            seen.push(ptr);
            let out = match val {
                Value::List(l) => {
                    let items: Vec<Value> = l
                        .borrow()
                        .iter()
                        .map(|v| snapshot(cfg, bin, v, None, depth + 1, seen))
                        .collect();
                    Value::list(items)
                }
                Value::Map(m) => {
                    let out = Value::empty_map();
                    for (k, v) in m.borrow().iter() {
                        let cv = snapshot(cfg, bin, v, Some(k), depth + 1, seen);
                        if !cv.is_noval() {
                            let name = clean_name(cfg, &out, k);
                            setp(&out, &name, cv);
                        }
                    }
                    out
                }
                _ => Value::Noval,
            };
            seen.pop();
            out
        }
    }
}

// A registered value used as a property name is masked like any other
// string; names that mask alike take a counter, so none is lost.
fn clean_name(cfg: &CleanConfig, out: &Value, key: &str) -> String {
    let taken = |n: &str| match out {
        Value::Map(m) => m.borrow().get(n).is_some(),
        _ => false,
    };
    let name = clean_string(cfg, key);
    if name == key || !taken(&name) {
        return name;
    }
    let mut i = 1;
    while taken(&format!("{}#{}", name, i)) {
        i += 1;
    }
    format!("{}#{}", name, i)
}

fn clean_with(cfg: &CleanConfig, bin: Option<&BinaryBody>, val: &Value) -> Value {
    if !cfg.active {
        return val.clone();
    }
    match val {
        Value::Str(s) => Value::str(clean_string(cfg, s)),
        _ => snapshot(cfg, bin, val, None, 0, &mut Vec::new()),
    }
}

/// Clean a value on its way out. A string is redacted; anything else comes
/// back as a masked plain-data copy. Takes the bare context so a `Debug`
/// impl can reach it.
pub fn clean_value(ctx: &Context, val: &Value) -> Value {
    if !is_active(ctx) {
        return val.clone();
    }
    clean_with(&call_config(ctx), binary_body(ctx).as_ref(), val)
}

fn is_active(ctx: &Context) -> bool {
    !matches!(getp(&config_block(ctx), "active"), Value::Bool(false))
}

pub fn clean_util(ctx: &Rc<Context>, val: &Value) -> Value {
    clean_value(ctx, val)
}

/// String flavour of clean.
pub fn clean_str(ctx: &Rc<Context>, val: &str) -> String {
    if !is_active(ctx) {
        return val.to_string();
    }
    clean_string(&call_config(ctx), val)
}

/// Clean a value against a registry rather than a context, for a feature
/// that holds the registry but no context.
pub fn clean_cfg(block: &Value, val: &Value) -> Value {
    if !matches!(block, Value::Map(_)) {
        return val.clone();
    }
    clean_with(&read_config(block), None, val)
}

/// Is this key name sensitive under the context's clean configuration?
pub fn clean_key(ctx: &Rc<Context>, key: &str) -> bool {
    sensitive_key(&read_config(&config_block(ctx)), Some(key))
}

/// An error that never passed through make_error, returned as its cleaned
/// self: every text field and both snapshots.
pub fn clean_error(ctx: &Rc<Context>, mut err: ProjectNameError) -> ProjectNameError {
    if is_active(ctx) {
        let (cfg, bin) = (call_config(ctx), binary_body(ctx));
        err.msg = clean_string(&cfg, &err.msg);
        err.code = clean_string(&cfg, &err.code);
        err.result = clean_with(&cfg, bin.as_ref(), &err.result);
        err.spec = clean_with(&cfg, bin.as_ref(), &err.spec);
    }
    err
}

/// Every scalar under a sensitive name, at any depth and of any shape, is
/// registered in `block`: a credential mistyped as a map or a number is
/// still a credential.
pub fn clean_add_sensitive_cfg(block: &Value, val: &Value) {
    if !matches!(block, Value::Map(_)) {
        return;
    }
    let cfg = read_config(block);
    add_sensitive(&cfg, block, val, false, 0, &mut Vec::new());
}

/// Every scalar of a value that is itself a secret, whatever its names.
pub fn clean_add_secret_cfg(block: &Value, val: &Value) {
    if !matches!(block, Value::Map(_)) {
        return;
    }
    let cfg = read_config(block);
    add_sensitive(&cfg, block, val, true, 0, &mut Vec::new());
}

pub fn clean_add_sensitive(ctx: &Rc<Context>, val: &Value) {
    let cfg = ctx.cleancfg.borrow().clone();
    clean_add_sensitive_cfg(&cfg, val);
}

fn add_sensitive(
    cfg: &CleanConfig,
    block: &Value,
    val: &Value,
    under: bool,
    depth: usize,
    seen: &mut Vec<usize>,
) {
    if MAXDEPTH <= depth {
        return;
    }
    match val {
        Value::Str(s) if under => clean_add_cfg(block, s),
        Value::Num(n) if under => {
            clean_add_cfg(block, &vs::value::num_to_string(*n));
            clean_add_cfg(block, &wire_text(val));
        }
        Value::List(_) | Value::Map(_) => {
            let ptr = node_ptr(val).unwrap_or(0);
            if seen.contains(&ptr) {
                return;
            }
            seen.push(ptr);
            match val {
                Value::List(l) => {
                    for v in l.borrow().iter() {
                        add_sensitive(cfg, block, v, under, depth + 1, seen);
                    }
                }
                Value::Map(m) => {
                    for (k, v) in m.borrow().iter() {
                        let sub = under || sensitive_key(cfg, Some(k));
                        add_sensitive(cfg, block, v, sub, depth + 1, seen);
                    }
                }
                _ => {}
            }
        }
        _ => {}
    }
}

/// Whether a named value is a secret: by its name, or since clean would mask
/// what it holds. Answered with clean off too: a redirect asks, not a diagnostic.
pub fn clean_secret(ctx: &Rc<Context>, key: &str, value: &str) -> bool {
    let cfg = call_config(ctx);
    sensitive_key(&cfg, Some(key)) || value != clean_string(&cfg, value)
}
