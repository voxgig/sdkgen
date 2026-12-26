
mod common;

use common::{at_path, credential, place};
use RUSTCRATE::core::helpers::{call_vfn, getp, jo, vfn};
use RUSTCRATE::{test_sdk, Value};

const UTILS: [(&str, &str); 21] = [
    ("auth", "AUTH"),
    ("body", "BODY"),
    ("contextify", "CONTEXTIFY"),
    ("done", "DONE"),
    ("error", "ERROR"),
    ("findparam", "FINDPARAM"),
    ("fullurl", "FULLURL"),
    ("headers", "HEADERS"),
    ("method", "METHOD"),
    ("operator", "OPERATOR"),
    ("params", "PARAMS"),
    ("query", "QUERY"),
    ("reqform", "REQFORM"),
    ("request", "REQUEST"),
    ("resbasic", "RESBASIC"),
    ("resbody", "RESBODY"),
    ("resform", "RESFORM"),
    ("resheaders", "RESHEADERS"),
    ("response", "RESPONSE"),
    ("result", "RESULT"),
    ("spec", "SPEC"),
];

#[test]
fn custom_utility_basic() {
    let utility_opts = Value::empty_map();
    for (key, tag) in UTILS {
        let tag = tag.to_string();
        RUSTCRATE::core::helpers::setp(
            &utility_opts,
            key,
            vfn(move |_v| jo(vec![("util", Value::str(tag.clone()))])),
        );
    }

    let opts = credential(Value::str("APIKEY01"), Value::Noval, None);
    place(&opts, "utility", utility_opts, false);
    let client = test_sdk(Value::Noval, at_path(&opts));

    let u = client.get_utility();
    let custom = u.custom.borrow().clone();

    for (key, tag) in UTILS {
        let f = getp(&custom, key);
        assert!(
            matches!(f, Value::Func(_)),
            "expected custom utility {:?} to exist",
            key
        );
        let out = call_vfn(&f, &Value::Noval);
        assert_eq!(
            getp(&out, "util"),
            Value::str(tag),
            "custom utility {:?}",
            key
        );
    }
}
