use std::collections::{BTreeMap, BTreeSet};
use std::rc::Rc;

use crate::core::context::Context;
use crate::core::error::ProjectNameError;
use crate::core::helpers::{call_vfn, get_str, getp, jo, setp, vfn};
use crate::core::types::{FetcherFn, OutVal};
use crate::utility::option::{entry, option, DERIVED};
use crate::utility::param::list_items;
use crate::utility::prepare_headers::{copied, header_text};
use crate::utility::transfer::join_url;
use crate::utility::voxgigstruct::Value;

/// A URL's origin, as the parser the transport connects with reads it: empty
/// where it names none.
pub fn origin_of(url: &str) -> String {
    ureq::request("GET", url)
        .request_url()
        .map_or_else(|_| String::new(), |read| read.as_url().origin().ascii_serialization())
}

/// The origins a link declares for itself; the model's `bn.link.origins`.
pub fn link_origins(link: &Value) -> Vec<String> {
    let origins = list_items(&getp(link, "origins"));
    origins.iter().filter_map(|one| one.as_str().map(str::to_string)).collect()
}

fn own(map: &Value, name: &str) -> Option<String> {
    get_str(map, name).filter(|text| !text.is_empty())
}

// Where the variable that opens a text ends: `{name}`, with no brace in it.
fn variable_end(text: &str) -> Option<usize> {
    let close = text.strip_prefix('{')?.find(|c| matches!(c, '{' | '}'))? + 1;
    Some(close + 1).filter(|_| 1 < close && text[close..].starts_with('}'))
}

fn fill(template: &str, mut value: impl FnMut(&str) -> String) -> String {
    let mut out = String::new();
    let mut rest = template;
    while let Some(open) = rest.find('{') {
        out.push_str(&rest[..open]);
        rest = &rest[open..];
        let end = match variable_end(rest) {
            Some(end) => {
                out.push_str(&value(&rest[1..end - 1]));
                end
            }
            None => {
                out.push('{');
                1
            }
        };
        rest = &rest[end..];
    }
    out + rest
}

// The length of the scheme a URL opens with, its colon included.
fn scheme_len(url: &str) -> usize {
    let bytes = url.as_bytes();
    if !bytes.first().map_or(false, |b| b.is_ascii_alphabetic()) {
        return 0;
    }
    match bytes.iter().position(|b| !(b.is_ascii_alphanumeric() || b"+.-".contains(b))) {
        Some(at) if b':' == bytes[at] => at + 1,
        _ => 0,
    }
}

pub struct ServerUrl {
    pub url: String,
    pub missing: Vec<String>,
}

/// A point's server as the client reaches it: each variable at the caller's
/// value by its name, else its default, else, in test mode, a stand-in.
pub fn server_url(ctx: &Context, server: &Value) -> ServerUrl {
    let given = getp(&option(ctx, &DERIVED.server), "variable");
    let testmode = Value::Bool(true) == option(ctx, &DERIVED.testmode);
    let variables = getp(server, "variables");
    let declared = own(server, "template").or_else(|| own(server, "url")).unwrap_or_default();
    let mut missing = Vec::new();
    let mut url = fill(&declared, |name| {
        if let Some(value) = own(&given, name).or_else(|| own(&variables, name)) {
            return value;
        }
        if testmode {
            return format!("test-{}", name);
        }
        missing.push(name.to_string());
        format!("{{{}}}", name)
    });
    if !missing.is_empty() {
        return ServerUrl { url, missing };
    }
    // A variable that opens the URL stands for its origin, as apidef reads it.
    let opened = variable_end(&declared).map_or(false, |end| {
        end == declared.len() || declared[end..].starts_with(|c| matches!(c, '/' | '?' | '#'))
    });
    if opened && !url[scheme_len(&url)..].starts_with("//") && !url.starts_with('/') {
        url = format!("https://{}", url);
    }
    let base = option(ctx, entry("base")).as_str().unwrap_or("").to_string();
    if !url.is_empty() && 0 == scheme_len(&url) && !base.is_empty() {
        url = join_url(&base, &url).unwrap_or(url);
    }
    ServerUrl { url, missing }
}

/// The API's origins: the client's base, a server the point declares, an
/// origin the link declares, and, without a base, a direct() call's URL. A
/// server with a variable left names none.
pub fn api_origin(ctx: &Context, url: &str, link: &Value) -> bool {
    let origin = origin_of(url);
    if origin.is_empty() || "null" == origin {
        return false;
    }
    let mut declared = Vec::new();
    match option(ctx, entry("base")) {
        Value::Str(base) if !base.is_empty() => declared.push(base),
        _ => declared.extend(get_str(&ctx.out_val("direct"), "path")),
    }
    let servers = list_items(&getp(&ctx.point.borrow(), "servers"));
    let filled = servers.iter().map(|server| server_url(ctx, server));
    declared.extend(filled.filter(|server| server.missing.is_empty()).map(|server| server.url));
    declared.extend(link_origins(link));
    declared.iter().any(|one| !one.contains(|c| matches!(c, '{' | '}')) && origin == origin_of(one))
}

/// What a bare request was built with. Nothing changes it: a wrapper reads a copy.
pub struct BareRecord {
    pub url: String,
    pub method: String,
    pub headers: BTreeMap<String, String>,
}

impl BareRecord {
    fn header_map(&self) -> Value {
        Value::map_of(self.headers.iter().map(|(name, value)| (name.clone(), Value::str(value))))
    }

    fn to_value(&self) -> Value {
        jo(vec![
            ("url", Value::str(&self.url)),
            ("method", Value::str(&self.method)),
            ("headers", self.header_map()),
        ])
    }

    fn from_value(record: &Value) -> BareRecord {
        BareRecord {
            url: get_str(record, "url").unwrap_or_default(),
            method: get_str(record, "method").unwrap_or_default(),
            headers: header_record(&getp(record, "headers")).unwrap_or_default(),
        }
    }
}

// A definition carries the record behind a function, the one value of the
// closed union that a wrapper cannot write into.
fn carry(fetchdef: &Value, record: &Rc<BareRecord>) {
    let record = record.clone();
    setp(fetchdef, "bare", vfn(move |_| record.to_value()));
}

/// A bare request's `bare` key holds its URL, method and headers as built,
/// and bare_request records the same on its call, so a wrapper that rebuilds
/// the definition does not lose it. No wrapper signs it or adds to it, and it
/// is refused unless all three still read as built.
pub fn mark_bare(url: &str, fetchdef: &Value) -> Rc<BareRecord> {
    let record = Rc::new(BareRecord {
        url: url.to_string(),
        method: method_of(fetchdef),
        headers: header_record(&getp(fetchdef, "headers")).unwrap_or_default(),
    });
    carry(fetchdef, &record);
    record
}

pub fn is_bare(fetchdef: &Value) -> bool {
    matches!(getp(fetchdef, "bare"), Value::Func(_))
}

/// The link fact whose URL a transfer is at: that of the request on its way.
pub fn link_of(ctx: &Context) -> Value {
    let at = ctx.leg.borrow().clone().or_else(|| ctx.transfer());
    let link = at.and_then(|transfer| transfer.borrow().link.clone());
    link.unwrap_or(Value::Noval)
}

/// The client's own tls trust judges the API's origins, and where a request that is not bare began.
pub fn trust_holds(ctx: &Context, url: &str, first: &str, fetchdef: &Value) -> bool {
    (!is_bare(fetchdef) && origin_of(first) == origin_of(url)) || api_origin(ctx, url, &link_of(ctx))
}

/// The record of a bare request: its definition's, else its call's latest for
/// the URL, an ended one too: an attempt given up on can still come. One to
/// neither such a URL nor one of the API's origins is bare with its URL changed.
pub fn bare_of(ctx: &Context, url: &str, fetchdef: &Value) -> Option<Rc<BareRecord>> {
    if is_bare(fetchdef) {
        let record = call_vfn(&getp(fetchdef, "bare"), &Value::Noval);
        return Some(Rc::new(BareRecord::from_value(&record)));
    }
    let live = bare_calls(ctx);
    let mut calls = bared_calls(ctx);
    calls.extend(live.iter().cloned());
    if let Some(same) = calls.iter().rev().find(|record| url == record.url) {
        return Some(same.clone());
    }
    let ours = || {
        api_origin(ctx, url, &link_of(ctx)) || (live.is_empty() && origin_of(url).is_empty())
    };
    calls.last().filter(|_| !ours()).cloned()
}

fn recorded(ctx: &Context, name: &str) -> Vec<Rc<BareRecord>> {
    match ctx.out_get(name) {
        Some(OutVal::Bare(calls)) => calls,
        _ => Vec::new(),
    }
}

pub fn bare_calls(ctx: &Context) -> Vec<Rc<BareRecord>> {
    recorded(ctx, "bare")
}

/// The last bare request a call sent to each URL, one that has ended too.
pub fn bared_calls(ctx: &Context) -> Vec<Rc<BareRecord>> {
    recorded(ctx, "bared")
}

fn method_of(fetchdef: &Value) -> String {
    own(fetchdef, "method").map_or_else(|| "GET".to_string(), |method| method.to_uppercase())
}

// As the transport reads headers: a map alone, a null one left unsent, any
// other as the text that goes out, and each spelling of a name as its own line.
fn header_record(headers: &Value) -> Option<BTreeMap<String, String>> {
    let mut out: BTreeMap<String, String> = BTreeMap::new();
    let given = match headers {
        Value::Noval | Value::Null => return Some(out),
        Value::Map(given) => given.borrow(),
        _ => return None,
    };
    for (name, value) in given.iter().filter(|(_, value)| !value.is_nullish()) {
        let text = header_text(name, value).trim().to_string();
        out.entry(name.to_lowercase())
            .and_modify(|sent| *sent = format!("{}, {}", sent, text))
            .or_insert(text);
    }
    Some(out)
}

pub fn bare_refusal(
    ctx: &Context,
    url: &str,
    fetchdef: &Value,
    built: &BareRecord,
) -> Option<ProjectNameError> {
    let refused = |why: String| {
        Some(ctx.make_error("binary_link_refused", &format!("a request to another origin {}", why)))
    };
    if url != built.url {
        return refused("had its URL changed after it was built".to_string());
    }
    if method_of(fetchdef) != built.method {
        return refused("had its method changed after it was built".to_string());
    }
    let Some(now) = header_record(&getp(fetchdef, "headers")) else {
        return refused("carries headers that cannot be read".to_string());
    };
    let names: BTreeSet<&str> = built
        .headers
        .keys()
        .chain(now.keys())
        .filter(|name| built.headers.get(*name) != now.get(*name))
        .map(String::as_str)
        .collect();
    if names.is_empty() {
        return None;
    }
    let names: Vec<&str> = names.into_iter().collect();
    refused(format!("had its headers changed after it was built: {}", names.join(", ")))
}

/// A bare request as sent, with its own headers and none of a caller's
/// transport's credentials, else refused; any other request as it is.
pub fn bare_checked(
    ctx: &Context,
    url: &str,
    fetchdef: &Value,
) -> Result<Value, ProjectNameError> {
    let Some(bare) = bare_of(ctx, url, fetchdef) else {
        return Ok(fetchdef.clone());
    };
    if let Some(refused) = bare_refusal(ctx, url, fetchdef, &bare) {
        return Err(refused);
    }
    let sent = copied(fetchdef);
    setp(&sent, "headers", bare.header_map());
    setp(&sent, "credentials", Value::str("omit"));
    carry(&sent, &bare);
    Ok(sent)
}

/// The check in front of the transport the client installed: its own, or the
/// test feature's mock.
pub fn bare_guard(inner: FetcherFn) -> FetcherFn {
    Rc::new(move |ctx, url, fetchdef| inner(ctx, url, &bare_checked(ctx, url, fetchdef)?))
}
