// The binary feature's session-rufh plugin: "Resumable Uploads for HTTP",
// pinned to draft-ietf-httpbis-resumable-upload-16 (interop version 11).
// Appends carry Upload-Offset and Upload-Complete, the last one true, and a
// server's Upload-Limit max-append-size bounds each.

use std::rc::Rc;

use crate::feature::binary::{SessionAnswer, SessionPlugin};
use crate::utility::transfer::{integer_text, HeaderInt, SAFE_MAX};

const REVISION: &str = "draft-ietf-httpbis-resumable-upload-16";

const INTEROP_VERSION: &str = "11";

const APPEND_TYPE: &str = "application/partial-upload";

fn header(headers: &SessionAnswer, name: &str) -> String {
    headers.get(name).cloned().unwrap_or_default()
}

// A value without the parameters a structured field may carry.
fn bare_item(text: &str) -> &str {
    text.split(';').next().unwrap_or("").trim()
}

fn pairs(list: &[(&str, String)]) -> Vec<(String, String)> {
    list.iter().map(|(k, v)| (k.to_string(), v.clone())).collect()
}

struct Plugin;

impl SessionPlugin for Plugin {
    fn name(&self) -> &'static str {
        "session-rufh"
    }

    fn dialect(&self) -> &'static str {
        "ietf"
    }

    fn revision(&self) -> &'static str {
        REVISION
    }

    fn offset_headers(&self) -> Vec<(String, String)> {
        pairs(&[("upload-draft-interop-version", INTEROP_VERSION.to_string())])
    }

    fn append_headers(&self, offset: u64, _length: u64, last: bool) -> Vec<(String, String)> {
        pairs(&[
            ("upload-draft-interop-version", INTEROP_VERSION.to_string()),
            ("upload-offset", offset.to_string()),
            ("upload-complete", if last { "?1" } else { "?0" }.to_string()),
            ("content-type", APPEND_TYPE.to_string()),
        ])
    }

    // Digits only; unfit when the value does not fit the integer.
    fn offset_of(&self, headers: &SessionAnswer) -> HeaderInt {
        integer_text(bare_item(&header(headers, "upload-offset")))
    }

    fn size_of(&self, headers: &SessionAnswer) -> HeaderInt {
        integer_text(bare_item(&header(headers, "upload-length")))
    }

    // Only max-append-size bounds an append, and zero is no bound.
    fn limit_of(&self, headers: &SessionAnswer) -> Option<u64> {
        header(headers, "upload-limit").split(',').find_map(|item| {
            let (key, value) = item.split_once('=')?;
            if "max-append-size" != key.trim() {
                return None;
            }
            match integer_text(bare_item(value)) {
                HeaderInt::Value(n) if 0 < n && n <= SAFE_MAX => Some(n),
                _ => None,
            }
        })
    }

    fn signals(&self) -> bool {
        true
    }

    // Upload-Complete is a structured boolean; anything else says nothing.
    fn complete_of(&self, headers: &SessionAnswer) -> Option<bool> {
        match bare_item(&header(headers, "upload-complete")) {
            "?1" => Some(true),
            "?0" => Some(false),
            _ => None,
        }
    }
}

pub fn plugin() -> Rc<dyn SessionPlugin> {
    Rc::new(Plugin)
}
