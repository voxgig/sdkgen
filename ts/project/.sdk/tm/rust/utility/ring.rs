// Values that hold themselves, which the struct library would follow on and on. A
// copy of one has a mark where it holds itself, with no JSON form and no text.

use std::collections::HashMap;

use crate::utility::binary::entries;
use crate::utility::clean::node_ptr;
use crate::utility::voxgigstruct as vs;
use crate::utility::voxgigstruct::{Sentinel, Value};

// A value nested deeper is read again by a walk that remembers where it has been.
const RING_DEPTH: usize = 64;

static CIRCULAR: Sentinel = Sentinel { tag: "circular" };

pub fn ring_mark(val: &Value) -> bool {
    matches!(val, Value::Sentinel(mark) if std::ptr::eq(*mark, &CIRCULAR))
}

/// A copy of one's own of what a program gives, which ends where the value meets
/// itself: a count of references would never free one that held itself.
pub fn ring_copy(val: &Value) -> Value {
    cut(val).map_or_else(|| vs::clone(val), |(copy, _)| copy)
}

/// The value itself, or such a copy where it holds itself.
pub fn ring_cut(val: &Value) -> Value {
    cut(val).map_or_else(|| val.clone(), |(copy, _)| copy)
}

/// The dotted place where a value first holds itself or has the mark.
pub fn ring_at(val: &Value) -> Option<String> {
    cut(val).map(|(_, at)| at)
}

// Whether a value is nested deeper than this many levels, or has the mark.
fn suspect(val: &Value, levels: usize) -> bool {
    let past = |item: &Value| match item {
        Value::List(_) | Value::Map(_) => 0 == levels || suspect(item, levels - 1),
        _ => ring_mark(item),
    };
    match val {
        Value::List(list) => list.borrow().iter().any(past),
        Value::Map(map) => map.borrow().values().any(past),
        _ => ring_mark(val),
    }
}

struct Part {
    node: usize,
    items: std::vec::IntoIter<(String, Value)>,
    at: String,
    copy: Value,
    before: usize,
}

// The copy with its marks, and the place of the first; None for a value that has an end.
fn cut(val: &Value) -> Option<(Value, String)> {
    if !suspect(val, RING_DEPTH) {
        return None;
    }
    // Without a copy where the walk is within a part, or its copy has a mark: it is given once.
    let mut met: HashMap<usize, Option<Value>> = HashMap::new();
    let mut marks = 0;
    let mut first = None;
    let root = Value::empty_list();
    let items = vec![(String::new(), val.clone())].into_iter();
    let mut parts = vec![Part { node: 0, items, at: String::new(), copy: root.clone(), before: 0 }];

    while let Some(part) = parts.last_mut() {
        let Some((name, item)) = part.items.next() else {
            if marks == part.before {
                met.insert(part.node, Some(part.copy.clone()));
            }
            parts.pop();
            continue;
        };
        let holder = part.copy.clone();
        let node = node_ptr(&item);
        let copy = match (node, node.and_then(|node| met.get(&node))) {
            (None, _) if !ring_mark(&item) => item,
            (_, Some(Some(made))) => made.clone(),
            (Some(node), None) => {
                let copy = if vs::is_list(&item) { Value::empty_list() } else { Value::empty_map() };
                part.at = name.clone();
                met.insert(node, None);
                let items = entries(&item).into_iter();
                parts.push(Part { node, items, at: String::new(), copy: copy.clone(), before: marks });
                copy
            }
            _ => {
                marks += 1;
                part.at = name.clone();
                first.get_or_insert_with(|| {
                    let names: Vec<&str> = parts.iter().skip(1).map(|part| part.at.as_str()).collect();
                    names.join(".")
                });
                Value::Sentinel(&CIRCULAR)
            }
        };
        match &holder {
            Value::List(list) => list.borrow_mut().push(copy),
            Value::Map(map) => {
                map.borrow_mut().insert(name, copy);
            }
            _ => {}
        }
    }
    let copy = vs::get_prop(&root, &Value::Num(0.0), Value::Noval);
    first.map(|at| (copy, at))
}
