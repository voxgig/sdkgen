
use std::cell::RefCell;
use std::rc::Rc;

use crate::core::context::Context;
use crate::core::spec::Spec;
use crate::core::helpers::{get_i64, get_str, getp, getpath, jo, setp};
use crate::core::types::{Feature, OutVal};
use crate::feature::support::*;
use crate::utility::binary::wire_text;
use crate::utility::origin::{api_origin, origin_of};
use crate::utility::voxgigstruct as vs;
use crate::utility::voxgigstruct::ordered_map::OrderedMap;
use crate::utility::voxgigstruct::Value;

// What the next page can be asked for with, best first.
const PARTS: [&str; 3] = ["cursor", "next", "nextPage"];

// The places of a next page in a body. A body with one of them, even an empty
// one, says there whether a page follows, and its counts are not read.
const PLACES: [&str; 8] = [
    "next", "cursor", "nextCursor", "next_cursor", "nextPage", "next_page", "hasMore", "has_more",
];

const PAGES: [&str; 9] = [
    "totalPages", "total_pages", "pageCount", "page_count", "lastPage", "last_page", "numPages",
    "num_pages", "pages",
];

const SIZES: [&str; 7] = [
    "pageSize", "page_size", "perPage", "per_page", "itemsPerPage", "items_per_page", "limit",
];

pub struct PagingFeature {
    pub name: String,
    pub active: bool,
    pub add_opts: Option<Value>,
    options: Value,

    // Activity tracking (mirrors the ts client._paging record).
    pub last: Value,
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

    // The walk goes on with the first part that asks for something new, else
    // with the cursor of a scroll. A part that comes before it leaves the record.
    fn advance(&self, ctx: &Rc<Context>, paging: &Value) {
        let point = ctx.point.borrow().clone();
        let order = self.order(&point);
        let mut at = order.iter().position(|part| {
            let val = getp(paging, part);
            !val.is_nullish() && !self.same(ctx, part, &val)
        });
        if at.is_none()
            && !getp(paging, "cursor").is_nullish()
            && declares(&point, &self.param(&point, "cursor"))
        {
            at = order.iter().position(|part| "cursor" == *part);
        }
        setp(paging, "hasMore", Value::Bool(at.is_some()));
        match at {
            Some(at) => order[..at].iter().for_each(|part| set(paging, part, Value::Noval)),
            None => setp(paging, "unreachable", Value::Bool(true)),
        }
    }

    // The parts a route can be asked with, best first. A link holds its own
    // request, and a server may ignore a name that its route does not declare.
    fn order(&self, point: &Value) -> Vec<&'static str> {
        let (declared, loose): (Vec<&str>, Vec<&str>) = PARTS
            .into_iter()
            .partition(|part| "next" == *part || declares(point, &self.param(point, part)));
        if graphql(point) {
            return declared.into_iter().filter(|part| "cursor" == *part).collect();
        }
        declared.into_iter().chain(loose).collect()
    }

    // What a route calls a part: an option's name for it, else the model's.
    fn param(&self, point: &Value, part: &str) -> String {
        if "cursor" == part && graphql(point) {
            return fopt_str(&self.options, "afterVar", "after");
        }
        let kind = if "nextPage" == part { "page" } else { part };
        let named = fopt_str(&getp(&form(point), "param"), kind, kind);
        fopt_str(&self.options, &format!("{}Param", kind), &named)
    }

    fn start(&self, point: &Value) -> i64 {
        fopt_int(&self.options, "startPage", fopt_int(&form(point), "start", 1))
    }

    // The number that asks for the first page, where the route declares one or
    // an option does. Else none, as a server may refuse what it does not declare.
    fn first(&self, point: &Value) -> Value {
        let cursor = !getp(&form(point), "cursor").is_nullish()
            || declares(point, &self.param(point, "cursor"));
        let set = ["pageParam", "startPage"]
            .iter()
            .any(|name| !getp(&self.options, name).is_nullish());
        if declares(point, &self.param(point, "nextPage")) || (set && !cursor) {
            return Value::Num(self.start(point) as f64);
        }
        Value::Noval
    }

    // Whether a part holds what the request just answered was asked for with.
    fn same(&self, ctx: &Rc<Context>, part: &str, val: &Value) -> bool {
        if let ("next", Some(link)) = (part, val.as_str()) {
            return self.repeats(ctx, link);
        }
        let asked = self.asked(ctx, part);
        !asked.is_nullish() && !val.is_nullish() && cursor_text(&asked) == cursor_text(val)
    }

    fn asked(&self, ctx: &Rc<Context>, part: &str) -> Value {
        let point = ctx.point.borrow().clone();
        let name = self.param(&point, part);
        let (body, query) = match ctx.spec.borrow().as_ref() {
            Some(spec) => (spec.borrow().body.clone(), spec.borrow().query.clone()),
            None => return Value::Noval,
        };
        if graphql(&point) {
            return getp(&getp(&body, "variables"), &name);
        }
        let from = if in_body(&point, &name) && vs::is_map(&body) { body } else { query };
        getp(&from, &name)
    }

    // The page after the one asked for, on a route that takes a page number.
    fn page_after(&self, ctx: &Rc<Context>) -> Option<i64> {
        let point = ctx.point.borrow().clone();
        if graphql(&point) || !declares(&point, &self.param(&point, "nextPage")) {
            return None;
        }
        let asked = Value::empty_map();
        num(self.asked(ctx, "nextPage"), &asked, "page");
        get_i64(&asked, "page").map(|page| page + 1)
    }

    // Whether the counts in an answer leave a page after this one: the number of
    // pages, else a page's size and the total.
    fn counts(&self, ctx: &Rc<Context>, answer: &Value, paging: &Value) -> bool {
        let form = form(&ctx.point.borrow());
        let (headers, body) = (getp(answer, "headers"), getp(answer, "body"));
        let after = match self.page_after(ctx) {
            Some(after) => after,
            None => return false,
        };
        if ["cursor", "next", "more"].iter().any(|part| !getp(&form, part).is_nullish())
            || PLACES.iter().any(|name| has(&body, name))
            || ["link", "x-next-page"].iter().any(|name| fheader_get(&headers, name).is_some())
        {
            return false;
        }

        let count = |part: &str, names: &[&str]| -> Option<i64> {
            let path = getp(&form, part);
            if !path.is_nullish() {
                return whole(&at(answer, path));
            }
            names.iter().find_map(|name| whole(&getp(&body, name)))
        };
        let asked = after - self.start(&ctx.point.borrow());
        if let Some(pages) = count("pages", &PAGES) {
            return asked < pages;
        }
        let size = count("size", &SIZES).unwrap_or(0);
        0 < size && asked.saturating_mul(size) < get_i64(paging, "totalCount").unwrap_or(0)
    }

    // Text or a number, and an object or a list too where the body carries it.
    fn cursor(&self, point: &Value, val: &Value) -> Value {
        if vs::is_node(val) && !vs::is_empty(val) && in_body(point, &self.param(point, "cursor")) {
            return val.clone();
        }
        next_mark(val.clone())
    }

    // Whether a number in `next` is that of a page: the route takes one, and no
    // cursor.
    fn by_number(&self, point: &Value) -> bool {
        "cursor" != fopt_str(&self.options, "next", "auto")
            && declares(point, &self.param(point, "nextPage"))
            && !declares(point, &self.param(point, "cursor"))
    }

    // Whether following a link would send the request just answered once more,
    // with the credential and the page size a followed link is given.
    fn repeats(&self, ctx: &Rc<Context>, link: &str) -> bool {
        let (url, authquery) = match ctx.spec.borrow().as_ref() {
            Some(spec) => (spec.borrow().url.clone(), spec.borrow().authquery.clone()),
            None => return false,
        };
        let limit_param = self.param(&ctx.point.borrow(), "limit");
        let home = Some(home(ctx)).filter(|own| !own.is_empty()).unwrap_or_else(|| origin_of(&url));
        let own = |text: &str| -> (String, String, Vec<(String, String)>) {
            let (path, mut query) = split(text);
            if !getp(&self.options, "limit").is_nullish()
                && query.iter().all(|(key, _)| *key != limit_param)
            {
                let limit = fopt_int(&self.options, "limit", 0);
                query.push((limit_param.clone(), limit.to_string()));
            }
            query.retain(|(key, _)| !authquery.contains(key));
            query.sort();
            let origin = Some(origin_of(text)).filter(|named| !named.is_empty());
            (origin.unwrap_or_else(|| home.clone()), path.trim_start_matches('/').to_string(), query)
        };
        !url.is_empty() && own(link) == own(&url)
    }

    fn read(&mut self, ctx: &Rc<Context>, empty: bool) {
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
        set(&paging, "nextPage", next_mark(getp(&paging, "nextPage")));

        // Link: <...>; rel="next"
        if let Some(Value::Str(ls)) = fheader_get(&headers, "link") {
            if let Some(next) = link_next(&ls) {
                set(&paging, "next", mark(Value::str(next)));
            }
        }

        // Whether another page follows, where the answer states it.
        let mut explicit_more: Option<bool> = None;

        // Relay connections carry the cursor in pageInfo, at the path the
        // model recorded for this op.
        let page = getpath(&["graphql", "page"], &point);
        if vs::is_map(&page) && vs::is_map(&body) {
            // `connpath` locates the connection object inside the response
            // envelope (data.<field>); the cursor/more paths are relative
            // to it.
            let mut conn = at(&body, getp(&page, "connpath"));
            if conn.is_nullish() {
                conn = body.clone();
            }
            set(&paging, "cursor", mark(at(&conn, getp(&page, "cursor"))));
            explicit_more = flag(at(&conn, getp(&page, "more")), explicit_more);
        }

        // A `next` is a link, the number of a page, a cursor, or whether one follows.
        let mode = fopt_str(&self.options, "next", "auto");
        let named = |part: &str| !getp(&form, part).is_nullish();
        let held = if named("next") { at(&answer, getp(&form, "next")) } else { getp(&body, "next") };
        let next = self.cursor(&point, &held);
        if let Some(href) = link(&held, &mode) {
            if named("next") || getp(&paging, "next").is_nullish() {
                setp(&paging, "next", Value::str(href));
            }
        } else if whole(&next).is_some() && self.by_number(&point) {
            if getp(&paging, "nextPage").is_nullish() {
                num(next, &paging, "nextPage");
            }
        } else if !next.is_nullish() {
            setp(&paging, "cursor", next);
        }
        if named("cursor") {
            set(&paging, "cursor", self.cursor(&point, &at(&answer, getp(&form, "cursor"))));
        }
        let more = if named("more") { at(&answer, getp(&form, "more")) } else { held };
        explicit_more = flag(more, explicit_more);

        // Body-level signals; camelCase forms win over snake_case ones.
        if !named("cursor") {
            // Beside a next cursor, even an empty one, `cursor` names the page at hand.
            let beside = has(&body, "nextCursor") || has(&body, "next_cursor");
            for name in if beside { vec!["next_cursor", "nextCursor"] } else { vec!["cursor"] } {
                let cursor = self.cursor(&point, &getp(&body, name));
                if !cursor.is_nullish() {
                    setp(&paging, "cursor", cursor);
                }
            }
        }
        let mut number = next_mark(getp(&body, "nextPage"));
        if number.is_nullish() {
            number = next_mark(getp(&body, "next_page"));
        }
        let along = ["nextPage", "next_page"].iter().find_map(|name| link(&getp(&body, name), &mode));
        match along.filter(|_| whole(&number).is_none()) {
            Some(href) => {
                if !named("next") && getp(&paging, "next").is_nullish() {
                    setp(&paging, "next", Value::str(href));
                }
            }
            None => {
                if getp(&paging, "nextPage").is_nullish() {
                    set(&paging, "nextPage", number);
                }
            }
        }
        if !named("more") {
            explicit_more = flag(getp(&body, "has_more"), explicit_more);
            explicit_more = flag(getp(&body, "hasMore"), explicit_more);
        }

        // A link to an origin that is not the API's is recorded, never
        // followed, and ends the walk.
        let url = ctx.spec.borrow().as_ref().map(|sp| sp.borrow().url.clone());
        if let (Some(l), Some(u)) = (getp(&paging, "next").as_str(), url) {
            setp(&paging, "next", Value::str(resolve(l, &u, &home(ctx))));
        }
        let link = getp(&paging, "next");
        if link.as_str().map_or(false, |l| foreign(ctx, l)) {
            setp(&paging, "foreign", link);
            set(&paging, "next", Value::Noval);
        }

        // An unchanged cursor is no next one where no record came with it, or
        // where the link that was followed held it.
        let followed = ctx.spec.borrow().as_ref().map_or(false, |sp| sp.borrow().followed);
        if (empty || followed) && self.same(ctx, "cursor", &getp(&paging, "cursor")) {
            set(&paging, "cursor", Value::Noval);
        }

        // What the server states wins over what a cursor implies: a last page
        // normally carries both an end cursor and `hasNextPage: false`.
        let given = has(&paging, "foreign") || PARTS.iter().any(|part| has(&paging, part));
        if explicit_more.unwrap_or_else(|| given || (!empty && self.counts(ctx, &answer, &paging))) {
            if let (false, Some(page)) = (given, self.page_after(ctx)) {
                setp(&paging, "nextPage", Value::Num(page as f64));
            }
            self.advance(ctx, &paging);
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

// Where the model says a list on this point puts the parts of a page.
fn form(point: &Value) -> Value {
    getpath(&["transform", "page"], point)
}

// What the answer holds at a path the model writes between backticks. The last
// name can hold dots, as `@odata.nextLink` does.
fn at(answer: &Value, path: Value) -> Value {
    let path = path.as_str().unwrap_or("").replace('`', "");
    let (mut held, mut rest) = (answer.clone(), path.as_str());
    while let (true, Some((name, beneath))) = (getp(&held, rest).is_nullish(), rest.split_once('.')) {
        held = getp(&held, name);
        rest = beneath;
    }
    getp(&held, rest)
}

fn graphql(point: &Value) -> bool {
    Some("graphql") == getp(point, "kind").as_str()
}

fn has(val: &Value, name: &str) -> bool {
    matches!(val, Value::Map(m) if m.borrow().contains_key(name))
}

// A link, a page number or a count is text or a number. A last page often holds
// blank text where the others hold a cursor.
fn mark(val: Value) -> Value {
    match &val {
        Value::Num(_) => val,
        Value::Str(s) if !s.trim().is_empty() => val,
        _ => Value::Noval,
    }
}

// A cursor's text, whatever the order of the names in one that is a map.
fn cursor_text(val: &Value) -> String {
    if vs::is_node(val) { vs::stringify(val, None, false) } else { wire_text(val) }
}

// What stands for a next page. A scan that is over holds 0 there.
fn next_mark(val: Value) -> Value {
    if "0" == wire_text(&val) { Value::Noval } else { mark(val) }
}

// A whole number, or text of digits alone.
fn whole(val: &Value) -> Option<i64> {
    let digits = wire_text(&mark(val.clone()));
    if digits.is_empty() || 18 < digits.len() || !digits.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    digits.parse().ok()
}

// The link a value holds. HAL writes one as an object.
fn link(val: &Value, mode: &str) -> Option<String> {
    if vs::is_map(val) {
        return ["href", "url", "uri"].iter().find_map(|name| match mark(getp(val, name)) {
            Value::Str(href) => Some(href),
            _ => None,
        });
    }
    let next = next_mark(val.clone());
    next.as_str().filter(|_| is_link(&next, mode)).map(str::to_string)
}

fn flag(val: Value, before: Option<bool>) -> Option<bool> {
    val.as_bool().or(before)
}

// A part that is none is not in the record.
fn set(paging: &Value, part: &str, val: Value) {
    if val.is_nullish() {
        vs::del_prop(paging.clone(), &Value::str(part));
    } else {
        setp(paging, part, val);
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
        || [["args", "query"], ["graphql", "vars"]].iter().any(|path| match getpath(path, point) {
            Value::List(args) => {
                args.borrow().iter().any(|arg| said(arg, "name") || said(arg, "orig"))
            }
            _ => false,
        })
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

fn foreign(ctx: &Rc<Context>, link: &str) -> bool {
    origin_len(link).is_some() && !api_origin(ctx, link, &Value::Noval)
}

// The operation's own origin, on a request that followed a link.
fn home(ctx: &Rc<Context>) -> String {
    get_str(&ctx.out_val("paging"), "origin").unwrap_or_default()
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
// the link, by hand: the standard library has no resolver. A link on the
// operation's own origin, which a followed request passes as own, comes back as
// its path and query, any other whole; an absolute link is left as it is.
fn resolve(link: &str, url: &str, own: &str) -> String {
    if url.is_empty() || has_scheme(link) {
        return link.to_string();
    }
    let link = link.split('#').next().unwrap_or("");
    let at = &url[..origin_len(url).unwrap_or(0)];
    let home = if at.is_empty() || own.is_empty() { origin_of(url) } else { own.to_string() };
    let (origin, link) = match link.strip_prefix("//") {
        Some(rest) => {
            let (host, path) = rest.split_at(rest.find(['/', '?']).unwrap_or(rest.len()));
            let scheme = at.split_once(':').map_or("http", |(scheme, _)| scheme);
            (format!("{}://{}", scheme, host), rooted(path))
        }
        None => (at.to_string(), link.to_string()),
    };
    let from = url[at.len()..].split('#').next().unwrap_or("");
    let (bpath, bquery) = match from.split_once('?') {
        Some((p, q)) => (p, Some(q)),
        None => (from, None),
    };
    let (rpath, rquery) = match link.split_once('?') {
        Some((p, q)) => (p, Some(q)),
        None => (link.as_str(), None),
    };
    let (path, query) = if rpath.is_empty() {
        (bpath.to_string(), rquery.or(bquery))
    } else if rpath.starts_with('/') {
        (remove_dots(rpath), rquery)
    } else {
        let dir = &bpath[..bpath.rfind('/').map_or(0, |k| k + 1)];
        (remove_dots(&format!("{}{}", dir, rpath)), rquery)
    };
    let path = match query {
        Some(q) => format!("{}?{}", rooted(&path), q),
        None => rooted(&path),
    };
    if origin.is_empty() || home == origin_of(&origin) { path } else { origin + &path }
}

fn rooted(path: &str) -> String {
    if path.starts_with('/') { path.to_string() } else { format!("/{}", path) }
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

// A URL's path as it is written, and the pairs of its query decoded.
fn split(text: &str) -> (&str, Vec<(String, String)>) {
    let rest = &text[origin_len(text).unwrap_or(0)..];
    let rest = rest.split('#').next().unwrap_or("");
    let (path, rawquery) = rest.split_once('?').unwrap_or((rest, ""));
    let query = rawquery.split('&').filter(|p| !p.is_empty()).map(|pair| {
        let (key, val) = pair.split_once('=').unwrap_or((pair, ""));
        (unescape(key), unescape(val))
    });
    (path, query.collect())
}

// The request goes to the link's path and query, on its base's origin unless
// the link names another of the API's. A name that the link repeats holds a
// list.
fn follow(spec: &Rc<RefCell<Spec>>, next: &str) {
    let (path, pairs) = split(next);
    let query = Value::empty_map();
    for (key, val) in pairs {
        let text = Value::str(val);
        match getp(&query, &key) {
            Value::List(named) => named.borrow_mut().push(text),
            Value::Noval => setp(&query, &key, text),
            held => setp(&query, &key, Value::list(vec![held, text])),
        }
    }

    let mut sp = spec.borrow_mut();
    for key in sp.authquery.clone() {
        setp(&query, &key, getp(&sp.query, &key));
    }
    let other = origin_of(next);
    if other.is_empty() || other == origin_of(&sp.base) {
        let end = origin_len(&sp.base).unwrap_or(0);
        sp.base.truncate(end);
    } else {
        sp.base = other;
    }
    sp.prefix = String::new();
    sp.path = path.to_string();
    sp.suffix = String::new();
    sp.followed = true;
    sp.query = query;
}

// Extract the URL of the `rel="next"` entry from a Link header value. The URL
// may hold a comma.
fn link_next(link: &str) -> Option<String> {
    let mut rest = link;
    while let Some(open) = rest.find('<') {
        let close = open + rest[open..].find('>')?;
        let end = rest[close..].find('<').map_or(rest.len(), |at| close + at);
        let params = rest[close..end].to_lowercase();
        if params.contains("rel=\"next\"") || params.contains("rel=next") {
            return Some(rest[open + 1..close].to_string());
        }
        rest = &rest[end..];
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

        // A per-call cursor/page from ctrl takes priority (auto-iteration).
        let paging = ctx.ctrl.borrow().borrow().paging.clone();

        // GraphQL paginates through operation VARIABLES, not the query
        // string. This hook runs after make_spec, so spec.body already holds
        // the { query, variables } envelope, and before make_fetch_def
        // serialises it.
        let point = ctx.point.borrow().clone();
        if graphql(&point) {
            self.graphql_pre_request(&spec, &point, &paging);
            return;
        }

        let next = getp(&paging, "next");
        let linked = next.as_str().filter(|l| !foreign(ctx, l));
        let part = self.order(&point).into_iter().find(|part| match *part {
            "next" => linked.is_some(),
            one => !getp(&paging, one).is_nullish(),
        });

        if Some("cursor") == part {
            let name = self.param(&point, "cursor");
            setp(&place(&spec, &point, &name), &name, getp(&paging, "cursor"));
        } else if let (Some("next"), Some(link)) = (part, linked) {
            let own = origin_of(&spec.borrow().base);
            ctx.out_set("paging", OutVal::Val(jo(vec![("origin", Value::Str(own))])));
            follow(&spec, link);
        } else {
            // A record written back by pre_result holds the page just fetched
            // as "page" and the one to fetch as "nextPage", so nextPage wins.
            let page_param = self.param(&point, "nextPage");
            let mut page = getp(&paging, "nextPage");
            if page.is_nullish() {
                page = getp(&paging, "page");
            }
            if page.is_nullish() {
                page = self.first(&point);
            }
            fill(&spec, &point, &page_param, page);
        }

        if !getp(&self.options, "limit").is_noval() {
            let limit = Value::Num(fopt_int(&self.options, "limit", 0) as f64);
            fill(&spec, &point, &self.param(&point, "limit"), limit);
        }
    }

    fn pre_result(&mut self, ctx: &Rc<Context>) {
        self.read(ctx, false);
    }

    // Only now are the records of a page unwrapped, and one without any ends a
    // scroll.
    fn pre_done(&mut self, ctx: &Rc<Context>) {
        let empty = ctx.result.borrow().as_ref().map_or(false, |result| {
            let result = result.borrow();
            !result.paging.is_nullish()
                && vs::is_list(&result.resdata)
                && vs::is_empty(&result.resdata)
        });
        if empty {
            self.read(ctx, true);
        }
    }
}
