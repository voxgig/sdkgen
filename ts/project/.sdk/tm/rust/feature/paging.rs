
use std::cell::RefCell;
use std::rc::Rc;

use crate::core::context::Context;
use crate::core::spec::Spec;
use crate::core::helpers::{get_bool, getp, getpath, setp};
use crate::core::types::Feature;
use crate::feature::support::*;
use crate::utility::option::{entry, option};
use crate::utility::voxgigstruct::ordered_map::OrderedMap;
use crate::utility::voxgigstruct::Value;

pub struct PagingFeature {
    pub name: String,
    pub active: bool,
    pub add_opts: Option<Value>,
    options: Value,

    // Activity tracking (mirrors the ts client._paging record).
    pub last: Value,
}

// The model records connection/cursor/more as dot paths; core::getpath takes
// pre-split segments.
fn getpath_dotted(path: &str, store: &Value) -> Value {
    let segs: Vec<&str> = path.split('.').collect();
    getpath(&segs, store)
}

impl PagingFeature {
    pub fn new() -> PagingFeature {
        PagingFeature {
            name: "paging".to_string(),
            active: true,
            add_opts: None,
            options: Value::Noval,
            last: Value::Noval,
        }
    }

    // Relay pagination: the cursor is the `after` variable (or whatever the
    // model named it), and the page size is `first`.
    fn graphql_pre_request(
        &self, spec: &Rc<RefCell<Spec>>, point: &Value, paging: &Value,
    ) {
        let body = spec.borrow().body.clone();
        if !matches!(body, Value::Map(_)) {
            return;
        }

        let variables = {
            let v = getp(&body, "variables");
            if matches!(v, Value::Map(_)) {
                v
            } else {
                let nv = Value::empty_map();
                setp(&body, "variables", nv.clone());
                nv
            }
        };

        let after_var = fopt_str(&self.options, "afterVar", "after");
        let first_var = fopt_str(&self.options, "firstVar", "first");

        // Only bind variables the operation actually declares, or the server
        // rejects the document.
        let mut declared: Vec<String> = Vec::new();
        if let Value::List(varlist) = getpath(&["graphql", "vars"], point) {
            for v in varlist.borrow().iter() {
                if let Some(name) = getp(v, "name").as_str() {
                    declared.push(name.to_string());
                }
            }
        }

        let cursor = getp(paging, "cursor");
        if !cursor.is_noval() && !cursor.is_null()
            && declared.iter().any(|d| *d == after_var)
        {
            setp(&variables, &after_var, cursor);
        }

        // `limit: null` reads as unset, matching the reference's `null !=
        // limit`: fopt_int would otherwise coerce it to 0 and bind `first: 0`,
        // which relay servers reject or answer with an empty page.
        let limit = getp(&self.options, "limit");
        if !limit.is_noval() && !limit.is_null()
            && getp(&variables, &first_var).is_noval()
            && declared.iter().any(|d| *d == first_var)
        {
            setp(
                &variables,
                &first_var,
                Value::Num(fopt_int(&self.options, "limit", 0) as f64),
            );
        }
    }

    fn is_list(&self, ctx: &Rc<Context>) -> bool {
        let opname = ctx.op.borrow().name.clone();
        let ops =
            fopt_str_list(&self.options, "ops").unwrap_or_else(|| vec!["list".to_string()]);
        ops.iter().any(|o| *o == opname)
    }
}

// Where the model says a list on this point puts the parts of a page.
fn form(point: &Value) -> Value {
    getpath(&["transform", "page"], point)
}

// What the answer holds at a path the model writes between backticks.
fn at(answer: &Value, path: Value) -> Value {
    path.as_str().map_or(Value::Noval, |p| getpath_dotted(&p.replace('`', ""), answer))
}

// A cursor or a link is text or a number. An empty text is none, as a last
// page's cursor often is.
fn mark(val: Value) -> Value {
    match &val {
        Value::Num(_) => val,
        Value::Str(s) if !s.is_empty() => val,
        _ => Value::Noval,
    }
}

// Where a name travels: in the body where the route's body declares it, else
// in the query.
fn place(spec: &Rc<RefCell<Spec>>, point: &Value, name: &str) -> Value {
    let mut sp = spec.borrow_mut();
    if in_body(point, name) {
        if sp.body.is_nullish() {
            sp.body = Value::empty_map();
        }
        if matches!(sp.body, Value::Map(_)) {
            return sp.body.clone();
        }
    }
    if !matches!(sp.query, Value::Map(_)) {
        sp.query = Value::empty_map();
    }
    sp.query.clone()
}

fn fill(spec: &Rc<RefCell<Spec>>, point: &Value, name: &str, val: Value) {
    let to = place(spec, point, name);
    if !val.is_nullish() && getp(&to, name).is_nullish() {
        setp(&to, name, val);
    }
}

fn in_body(point: &Value, name: &str) -> bool {
    match getp(point, "fields") {
        Value::List(fields) => fields.borrow().iter().any(|f| f.as_str() == Some(name)),
        _ => false,
    }
}

fn declares(point: &Value, name: &str) -> bool {
    let said = |arg: &Value, key: &str| getp(arg, key).as_str() == Some(name);
    in_body(point, name)
        || match getpath(&["args", "query"], point) {
            Value::List(query) => {
                query.borrow().iter().any(|arg| said(arg, "name") || said(arg, "orig"))
            }
            _ => false,
        }
}

// A route that takes or answers a cursor and declares no page number starts
// without one, since its server may refuse a parameter it does not declare.
fn by_cursor(point: &Value, cursor_param: &str, page_param: &str) -> bool {
    !declares(point, page_param)
        && (!getp(&form(point), "cursor").is_nullish() || declares(point, cursor_param))
}

// The length of a URL's scheme and authority, when it has them.
fn origin_len(text: &str) -> Option<usize> {
    let bytes = text.as_bytes();
    if bytes.is_empty() || !bytes[0].is_ascii_alphabetic() {
        return None;
    }
    let scheme = bytes
        .iter()
        .position(|b| !(b.is_ascii_alphanumeric() || b"+.-".contains(b)))?;
    if !text[scheme..].starts_with("://") {
        return None;
    }
    let host = scheme + 3;
    Some(text[host..].find(|c| c == '/' || c == '?' || c == '#').map_or(text.len(), |i| host + i))
}

// Under the `next` option's default, a URL or an absolute path is a link and
// anything else a cursor; `cursor` and `url` pin the reading.
fn is_link(next: &Value, mode: &str) -> bool {
    match next.as_str() {
        Some(s) => mode == "url" || (mode != "cursor" && (origin_len(s).is_some() || s.starts_with('/'))),
        None => false,
    }
}

fn origin_of(text: &str) -> String {
    text[..origin_len(text).unwrap_or(0)].to_lowercase()
}

fn foreign(link: &str, base: &str) -> bool {
    let origin = origin_of(link);
    !origin.is_empty() && origin != origin_of(base)
}

fn unescape(text: &str) -> String {
    let bytes = text.as_bytes();
    let mut out: Vec<u8> = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        match bytes[i] {
            b'+' => out.push(b' '),
            b'%' if i + 2 < bytes.len() => {
                let hex = std::str::from_utf8(&bytes[i + 1..i + 3]).ok()
                    .and_then(|h| u8::from_str_radix(h, 16).ok());
                match hex {
                    Some(b) => {
                        out.push(b);
                        i += 2;
                    }
                    None => out.push(b'%'),
                }
            }
            b => out.push(b),
        }
        i += 1;
    }
    String::from_utf8(out).unwrap_or_else(|_| text.to_string())
}

fn has_scheme(text: &str) -> bool {
    let b = text.as_bytes();
    !b.is_empty()
        && b[0].is_ascii_alphabetic()
        && b.iter().position(|c| !(c.is_ascii_alphanumeric() || b"+.-".contains(c))).map_or(false, |i| b[i] == b':')
}

// RFC 3986 reference resolution against the URL of the request that returned
// the link, by hand: the standard library has no resolver. A link on that URL's
// origin comes back as its path and query; an absolute link is left as it is.
fn resolve(link: &str, url: &str) -> String {
    if url.is_empty() || has_scheme(link) {
        return link.to_string();
    }
    let link = link.split('#').next().unwrap_or("");
    let origin = &url[..origin_len(url).unwrap_or(0)];
    if link.starts_with("//") {
        return match origin.split_once(':') {
            Some((scheme, _)) => format!("{}:{}", scheme, link),
            None => link.to_string(),
        };
    }
    let from = url[origin.len()..].split('#').next().unwrap_or("");
    let (bpath, bquery) = match from.split_once('?') {
        Some((p, q)) => (p, Some(q)),
        None => (from, None),
    };
    let (rpath, rquery) = match link.split_once('?') {
        Some((p, q)) => (p, Some(q)),
        None => (link, None),
    };
    let (path, query) = if rpath.is_empty() {
        (bpath.to_string(), rquery.or(bquery))
    } else if rpath.starts_with('/') {
        (remove_dots(rpath), rquery)
    } else {
        let dir = &bpath[..bpath.rfind('/').map_or(0, |k| k + 1)];
        (remove_dots(&format!("{}{}", dir, rpath)), rquery)
    };
    let rooted = if path.starts_with('/') { path } else { format!("/{}", path) };
    match query {
        Some(q) => format!("{}?{}", rooted, q),
        None => rooted,
    }
}

// RFC 3986 section 5.2.4.
fn remove_dots(path: &str) -> String {
    let abs = path.starts_with('/');
    let segs: Vec<&str> = path.split('/').collect();
    let mut out: Vec<&str> = Vec::new();
    let last = segs.len() - 1;
    for (i, seg) in segs.iter().enumerate().skip(if abs { 1 } else { 0 }) {
        if *seg == "." || *seg == ".." {
            if *seg == ".." {
                out.pop();
            }
            if i == last {
                out.push("");
            }
        } else {
            out.push(seg);
        }
    }
    format!("{}{}", if abs { "/" } else { "" }, out.join("/"))
}

// The request goes to the link's path and query, on the SDK's own origin.
fn follow(spec: &Rc<RefCell<Spec>>, next: &str) {
    let rest = &next[origin_len(next).unwrap_or(0)..];
    let rest = rest.split('#').next().unwrap_or("");
    let (path, rawquery) = match rest.find('?') {
        Some(i) => (&rest[..i], &rest[i + 1..]),
        None => (rest, ""),
    };

    let query = Value::empty_map();
    for pair in rawquery.split('&').filter(|p| !p.is_empty()) {
        let (key, val) = match pair.find('=') {
            Some(i) => (&pair[..i], &pair[i + 1..]),
            None => (pair, ""),
        };
        setp(&query, &unescape(key), Value::str(unescape(val)));
    }

    let mut sp = spec.borrow_mut();
    for key in sp.authquery.clone() {
        setp(&query, &key, getp(&sp.query, &key));
    }
    let base = sp.base.clone();
    sp.base = base[..origin_len(&base).unwrap_or(0)].to_string();
    sp.prefix = String::new();
    sp.path = path.to_string();
    sp.suffix = String::new();
    sp.followed = true;
    sp.query = query;
}

// Extract the URL of the `rel="next"` entry from a Link header value.
fn link_next(link: &str) -> Option<String> {
    for seg in link.split(',') {
        let lower = seg.to_lowercase();
        if lower.contains("rel=\"next\"") || lower.contains("rel=next") {
            let open = seg.find('<')?;
            let close = seg.find('>')?;
            if open < close {
                return Some(seg[open + 1..close].to_string());
            }
        }
    }
    None
}

fn header_num(headers: &Value, name: &str, paging: &Value, key: &str) {
    num(fheader_get(headers, name).unwrap_or(Value::Noval), paging, key);
}

fn num(v: Value, paging: &Value, key: &str) {
    match v {
        Value::Str(s) => {
            let n = fparse_int(&s, -1);
            if n >= 0 {
                setp(paging, key, Value::Num(n as f64));
            }
        }
        Value::Num(n) => {
            setp(paging, key, Value::Num(n));
        }
        _ => {}
    }
}

impl Feature for PagingFeature {
    fn name(&self) -> String {
        self.name.clone()
    }
    fn active(&self) -> bool {
        self.active
    }
    fn add_options(&self) -> Option<Value> {
        self.add_opts.clone()
    }

    fn init(&mut self, _ctx: &Rc<Context>, options: &Value) {
        self.options = options.clone();
        self.active = fopt_bool(options, "active", false);
    }

    fn pre_request(&mut self, ctx: &Rc<Context>) {
        if !self.active || !self.is_list(ctx) {
            return;
        }
        let spec = match ctx.spec.borrow().clone() {
            Some(s) => s,
            None => return,
        };

        let page_param = fopt_str(&self.options, "pageParam", "page");
        let limit_param = fopt_str(&self.options, "limitParam", "limit");
        let cursor_param = fopt_str(&self.options, "cursorParam", "cursor");

        // A per-call cursor/page from ctrl takes priority (auto-iteration).
        let paging = ctx.ctrl.borrow().borrow().paging.clone();

        // GraphQL paginates through operation VARIABLES, not the query
        // string. This hook runs after make_spec, so spec.body already holds
        // the { query, variables } envelope, and before make_fetch_def
        // serialises it.
        let point = ctx.point.borrow().clone();
        if Some("graphql") == getp(&point, "kind").as_str() {
            self.graphql_pre_request(&spec, &point, &paging);
            return;
        }

        let cursor = getp(&paging, "cursor");
        let next = getp(&paging, "next");
        if !cursor.is_nullish() {
            setp(&place(&spec, &point, &cursor_param), &cursor_param, cursor);
        } else if next.as_str().map_or(false, |l| !foreign(l, &spec.borrow().base)) {
            follow(&spec, next.as_str().unwrap_or(""));
        } else {
            // A record written back by pre_result holds the page just fetched
            // as "page" and the one to fetch as "nextPage", so nextPage wins.
            let mut page = getp(&paging, "nextPage");
            if page.is_nullish() {
                page = getp(&paging, "page");
            }
            if page.is_nullish() && !by_cursor(&point, &cursor_param, &page_param) {
                page = Value::Num(fopt_int(&self.options, "startPage", 1) as f64);
            }
            fill(&spec, &point, &page_param, page);
        }

        if !getp(&self.options, "limit").is_noval() {
            let limit = Value::Num(fopt_int(&self.options, "limit", 0) as f64);
            fill(&spec, &point, &limit_param, limit);
        }
    }

    fn pre_result(&mut self, ctx: &Rc<Context>) {
        if !self.active || !self.is_list(ctx) {
            return;
        }
        let result = match ctx.result.borrow().clone() {
            Some(r) => r,
            None => return,
        };

        let (headers, body) = {
            let r = result.borrow();
            (r.headers.clone(), r.body.clone())
        };

        // The parts of a page the model finds in the answer. Each is read at
        // its path alone, and the others under their usual names in the body.
        let point = ctx.point.borrow().clone();
        let form = form(&point);
        let answer = Value::empty_map();
        setp(&answer, "headers", headers.clone());
        setp(&answer, "body", body.clone());

        let paging = Value::empty_map();
        setp(&paging, "hasMore", Value::Bool(false));
        header_num(&headers, "x-page", &paging, "page");
        num(at(&answer, getp(&form, "total")), &paging, "totalCount");
        header_num(&headers, "x-total-count", &paging, "totalCount");
        header_num(&headers, "x-next-page", &paging, "nextPage");

        // Link: <...>; rel="next"
        if let Some(Value::Str(ls)) = fheader_get(&headers, "link") {
            if let Some(next) = link_next(&ls) {
                setp(&paging, "next", Value::str(next));
            }
        }

        // Set when the response states hasMore outright, rather than leaving
        // it to be inferred from the presence of a cursor.
        let mut explicit_more = false;

        // Relay connections carry the cursor in pageInfo, at the path the
        // model recorded for this op.
        let page = getpath(&["graphql", "page"], &point);
        if matches!(page, Value::Map(_)) && matches!(body, Value::Map(_)) {
            // `connpath` locates the connection object inside the response
            // envelope (data.<field>); the cursor/more paths are relative
            // to it.
            let connpath = getp(&page, "connpath").as_str().unwrap_or("").to_string();
            let mut conn = body.clone();
            if !connpath.is_empty() {
                let sub = getpath_dotted(&connpath, &body);
                if !sub.is_noval() && !sub.is_null() {
                    conn = sub;
                }
            }

            let cursorpath = getp(&page, "cursor").as_str().unwrap_or("").to_string();
            if !cursorpath.is_empty() {
                let cursor = getpath_dotted(&cursorpath, &conn);
                if !cursor.is_noval() && !cursor.is_null() {
                    setp(&paging, "cursor", cursor);
                }
            }

            let morepath = getp(&page, "more").as_str().unwrap_or("").to_string();
            if !morepath.is_empty() {
                if let Value::Bool(more) = getpath_dotted(&morepath, &conn) {
                    setp(&paging, "hasMore", Value::Bool(more));
                    explicit_more = true;
                }
            }
        }

        let mode = fopt_str(&self.options, "next", "auto");
        let next = mark(at(&answer, getp(&form, "next")));
        if !next.is_noval() {
            setp(&paging, if is_link(&next, &mode) { "next" } else { "cursor" }, next);
        }
        if !getp(&form, "cursor").is_nullish() {
            setp(&paging, "cursor", mark(at(&answer, getp(&form, "cursor"))));
        }
        if let Value::Bool(more) = at(&answer, getp(&form, "more")) {
            setp(&paging, "hasMore", Value::Bool(more));
            explicit_more = true;
        }

        // Body-level signals; snake_case forms are read first so camelCase wins.
        if let Value::Map(_) = body {
            let next = getp(&body, "next");
            if getp(&form, "next").is_nullish() && !next.is_nullish() {
                if !is_link(&next, &mode) {
                    if getp(&form, "cursor").is_nullish() {
                        setp(&paging, "cursor", next);
                    }
                } else if getp(&paging, "next").is_noval() {
                    setp(&paging, "next", next);
                }
            }
            if getp(&form, "cursor").is_nullish() {
                for name in ["next_cursor", "cursor", "nextCursor"] {
                    let cursor = getp(&body, name);
                    if !cursor.is_nullish() {
                        setp(&paging, "cursor", cursor);
                    }
                }
            }
            if getp(&paging, "nextPage").is_noval() {
                let mut np = getp(&body, "nextPage");
                if np.is_noval() || np.is_null() {
                    np = getp(&body, "next_page");
                }
                if matches!(np, Value::Num(_) | Value::Str(_)) {
                    setp(&paging, "nextPage", np);
                }
            }
            if getp(&form, "more").is_nullish() {
                for name in ["has_more", "hasMore"] {
                    if let Some(more) = get_bool(&body, name) {
                        setp(&paging, "hasMore", Value::Bool(more));
                        explicit_more = true;
                    }
                }
            }
        }

        // A link to another origin is recorded, never followed, and ends the walk.
        let base = match ctx.spec.borrow().as_ref() {
            Some(sp) => sp.borrow().base.clone(),
            None => option(ctx, entry("base")).as_str().unwrap_or("").to_string(),
        };
        let url = ctx.spec.borrow().as_ref().map(|sp| sp.borrow().url.clone());
        if let (Some(l), Some(u)) = (getp(&paging, "next").as_str(), url) {
            setp(&paging, "next", Value::str(resolve(l, &u)));
        }
        let link = getp(&paging, "next");
        if link.as_str().map_or(false, |l| foreign(l, &base)) {
            setp(&paging, "foreign", link);
            setp(&paging, "next", Value::Noval);
        }

        // Cursor presence only INFERS another page. When the server stated
        // the answer outright — relay's `hasNextPage: false`, or a body
        // `hasMore` — that wins: a final page normally carries both an end
        // cursor and hasNextPage false, and inferring from the cursor there
        // would send the caller back for a page that does not exist, forever.
        if !explicit_more
            && get_bool(&paging, "hasMore") != Some(true)
            && (!getp(&paging, "next").is_noval()
                || !getp(&paging, "cursor").is_noval()
                || !getp(&paging, "nextPage").is_noval())
        {
            setp(&paging, "hasMore", Value::Bool(true));
        }

        if !getp(&paging, "foreign").is_noval()
            && getp(&paging, "cursor").is_noval()
            && getp(&paging, "nextPage").is_noval()
        {
            setp(&paging, "hasMore", Value::Bool(false));
        }

        result.borrow_mut().paging = paging.clone();
        self.last = paging.clone();

        // Value::Map is Rc-shared, so the caller's map is refilled in place;
        // a fresh map on ctrl never reaches the caller.
        let ctrl = ctx.ctrl.borrow().clone();
        let shared = ctrl.borrow().paging.clone();
        if let Value::Map(m) = &shared {
            let entries: Vec<(String, Value)> = match &paging {
                Value::Map(pm) => pm.borrow().iter().map(|(k, v)| (k.clone(), v.clone())).collect(),
                _ => Vec::new(),
            };
            let mut mm = m.borrow_mut();
            *mm = OrderedMap::new();
            for (k, v) in entries {
                mm.insert(k, v);
            }
        } else {
            ctrl.borrow_mut().paging = paging;
        }
    }
}
