use std::rc::Rc;

use crate::core::context::Context;
use crate::core::error::ProjectNameError;
use crate::core::helpers::{getp, setp};
use crate::utility::binary::{deep_pairs, entries, is_flat, wire_text};
use crate::utility::prepare_headers::copied;
use crate::utility::voxgigstruct as vs;
use crate::utility::voxgigstruct::Value;

// The {name} placeholders in a text, in order.
pub(crate) fn placeholders(text: &str) -> Vec<String> {
    let bytes = text.as_bytes();
    let mut out = Vec::new();
    let mut i = 0;
    while i < bytes.len() {
        if b'{' == bytes[i] {
            let mut j = i + 1;
            while j < bytes.len() && !b"{}/".contains(&bytes[j]) {
                j += 1;
            }
            if j < bytes.len() && b'}' == bytes[j] && j > i + 1 {
                out.push(text[i..=j].to_string());
                i = j + 1;
                continue;
            }
        }
        i += 1;
    }
    out
}

// Their names, without the braces.
pub(crate) fn path_names(text: &str) -> Vec<String> {
    placeholders(text).iter().map(|found| found[1..found.len() - 1].to_string()).collect()
}

// A URL's or a path's route, its query with the ?, and its fragment with the #.
pub(crate) fn part_url(url: &str) -> (&str, &str, &str) {
    let (bare, fragment) = url.split_at(url.find('#').unwrap_or(url.len()));
    let (route, query) = bare.split_at(bare.find('?').unwrap_or(bare.len()));
    (route, query, fragment)
}

pub fn make_url_util(ctx: &Rc<Context>) -> Result<String, ProjectNameError> {
    let spec = ctx.spec.borrow().clone().ok_or_else(|| {
        ctx.make_error("url_no_spec", "Expected context spec property to be defined.")
    })?;
    let result = ctx.result.borrow().clone().ok_or_else(|| {
        ctx.make_error("url_no_result", "Expected context result property to be defined.")
    })?;

    let (base, prefix, path, suffix, params, query, followed) = {
        let s = spec.borrow();
        (
            s.base.clone(),
            s.prefix.clone(),
            s.path.clone(),
            s.suffix.clone(),
            s.params.clone(),
            s.query.clone(),
            s.followed,
        )
    };

    let suffixless = suffix.is_empty();
    // join merges the // in a path's own query or a followed link; with no origin before it, a leading // names a host.
    let route = part_url(&path).0;
    let mut tail = path[route.len()..].to_string();
    let mut url = if followed {
        let route = route.strip_prefix('/').unwrap_or(route);
        format!("{}/{}", base, if base.is_empty() { route.trim_start_matches('/') } else { route })
    } else {
        vs::join(
            &Value::list(vec![
                Value::str(base.clone()),
                Value::str(prefix),
                Value::str(route),
                Value::str(suffix),
            ]),
            Some("/"),
            true,
        )
    };

    // A route ending in a slash keeps it, as defined or as passed to direct(), for
    // Django, and a host with no path takes /, or luasocket reads a query as the host.
    // A followed link keeps its own ending, whatever the route's.
    let orig_slash = !followed && matches!(getp(&ctx.point.borrow().clone(), "orig"),
        Value::Str(orig) if part_url(&orig).0.ends_with('/'));
    if (orig_slash || route.ends_with('/')) && suffixless && !url.ends_with('/') {
        url.push('/');
    }
    if let Some(authority) = url.find("://") {
        if 0 < authority && !url[authority + 3..].contains(|c| matches!(c, '/' | '?' | '#')) {
            url.push('/');
        }
    }

    let handled = ctx.transfer().is_some();
    let resmatch = if handled { copied(&ctx.mtch.borrow()) } else { Value::empty_map() };

    // Sent with the request, never recorded as the entity's match.
    let authquery = spec.borrow().authquery.clone();

    if let Value::Map(pm) = &params {
        let entries: Vec<(String, Value)> = pm
            .borrow()
            .iter()
            .map(|(k, v)| (k.clone(), v.clone()))
            .collect();
        for (key, val) in entries {
            let sent = simple_items(&val);
            if !sent.is_empty() {
                // A whole . or .. in the route is a dot segment, which moves the request to another one.
                let text = sent.join(",");
                if url.contains(&format!("{{{}}}", key)) && (text == "." || text == "..") {
                    return Err(ctx.make_error(
                        "url_param_invalid",
                        &format!("URL path parameter {} cannot be \"{}\".", key, text),
                    ));
                }
                let pat = format!("\\{{{}\\}}", vs::esc_re(&Value::str(key.clone())));
                let sub = sent.iter().map(|item| esc_key(item)).collect::<Vec<String>>().join(",");
                url = vs::re_replace(&pat, &url, &sub);
                tail = vs::re_replace(&pat, &tail, &sub);
                setp(&resmatch, &key, val);
            }
        }
    }

    // A placeholder left in the route would send the request to the wrong route.
    // The base's own placeholders are server variables, resolved with the options.
    let filled = url.strip_prefix(base.trim_end_matches('/')).unwrap_or(url.as_str());
    let unfilled = placeholders(&format!("{}{}", filled, tail));
    if !unfilled.is_empty() {
        return Err(ctx.make_error(
            "url_param_missing",
            &format!("URL path has no value for {}.", unfilled.join(", ")),
        ));
    }

    // Append query string from spec.query.
    let (_, own, fragment) = part_url(&tail);
    url.push_str(own);
    let mut qsep = if own.is_empty() {
        "?"
    } else if own.ends_with(|c| matches!(c, '?' | '&')) {
        ""
    } else {
        "&"
    };
    let point = ctx.point.borrow().clone();
    if let Value::Map(qm) = &query {
        let entries: Vec<(String, Value)> = qm
            .borrow()
            .iter()
            .map(|(k, v)| (k.clone(), v.clone()))
            .collect();
        for (key, val) in entries {
            if !val.is_noval() && !val.is_null() {
                // A name that a followed link repeats goes out as the link has it.
                let declared = if followed { &Value::Noval } else { &point };
                for pair in query_pairs(declared, &key, &val) {
                    url.push_str(qsep);
                    url.push_str(&pair);
                    qsep = "&";
                }
                if !handled && !authquery.contains(&key) {
                    setp(&resmatch, &key, val);
                }
            }
        }
    }

    result.borrow_mut().resmatch = resmatch;

    url.push_str(fragment);
    Ok(url)
}

// What the simple style of a path or a header sends: a list's items, or a map's
// names and values in turn, without a null one.
pub(crate) fn simple_items(val: &Value) -> Vec<String> {
    let given = |item: &Value| !item.is_noval() && !item.is_null();
    match val {
        Value::List(list) => list.borrow().iter().filter(|item| given(item)).map(wire_text).collect(),
        Value::Map(map) => vs::keysof_vec(val)
            .into_iter()
            .filter_map(|name| {
                let item = map.borrow().get(&name).filter(|item| given(item)).map(wire_text)?;
                Some([name, item])
            })
            .flatten()
            .collect(),
        _ => Some(val).filter(|item| given(item)).map(wire_text).into_iter().collect(),
    }
}

fn query_delimiter(style: &str) -> &'static str {
    match style {
        "spaceDelimited" => "%20",
        "pipeDelimited" => "%7C",
        "tabDelimited" => "%09",
        _ => ",",
    }
}

fn esc_key(key: &str) -> String {
    vs::esc_url(&Value::str(key))
}

fn esc_val(val: &Value) -> String {
    if matches!(val, Value::Null) {
        return String::new();
    }
    vs::esc_url(&Value::Str(wire_text(val)))
}

// What a name of a deepObject's map holds: a list of plain values is one text,
// with commas, and a null an empty one.
fn deep_held(val: &Value) -> Value {
    if val.is_nullish() {
        return Value::str("");
    }
    if !is_flat(val) {
        return val.clone();
    }
    let texts = simple_items(val);
    if texts.is_empty() { Value::Noval } else { Value::str(texts.join(",")) }
}

// A query value as its parameter's style and explode send it, where OpenAPI's
// default is form and exploded. An empty list or map sends nothing.
fn query_pairs(point: &Value, key: &str, val: &Value) -> Vec<String> {
    let is_list = vs::is_list(val);
    let is_map = vs::is_map(val);
    if !is_list && !is_map {
        return vec![format!("{}={}", esc_key(key), esc_val(val))];
    }
    let args: Vec<Value> = match getp(&getp(point, "args"), "query") {
        Value::List(ql) => ql.borrow().clone(),
        _ => Vec::new(),
    };
    let declared = |field: &str| {
        args.iter()
            .find(|qd| matches!(getp(qd, field), Value::Str(wire) if wire == key))
            .cloned()
    };
    let arg = declared("orig").or_else(|| declared("name")).unwrap_or(Value::Noval);
    let style = match getp(&arg, "style") {
        Value::Str(style) => style,
        _ => "form".to_string(),
    };
    let explode = match getp(&arg, "explode") {
        Value::Bool(explode) => explode,
        _ => "form" == style,
    };
    let mut held = entries(val);
    if is_map {
        held.sort_by(|a, b| a.0.cmp(&b.0));
    }
    if "deepObject" == style {
        let sent: Vec<(String, Value)> = match is_list {
            true => deep_pairs(key, val),
            false => held.iter().flat_map(|(k, v)| deep_pairs(&format!("{key}[{k}]"), &deep_held(v))).collect(),
        };
        return sent.iter().map(|(name, v)| format!("{}={}", esc_key(name), esc_val(v))).collect();
    }
    let mut pairs = Vec::new();
    let mut parts = Vec::new();
    for (k, v) in held {
        if explode {
            pairs.push(format!("{}={}", esc_key(if is_list { key } else { &k }), esc_val(&v)));
        } else if is_list {
            parts.push(esc_val(&v));
        } else {
            parts.push(esc_key(&k));
            parts.push(esc_val(&v));
        }
    }
    if !parts.is_empty() {
        pairs.push(format!("{}={}", esc_key(key), parts.join(query_delimiter(&style))));
    }
    pairs
}
