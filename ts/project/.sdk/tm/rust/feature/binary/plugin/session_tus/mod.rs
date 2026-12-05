// The binary feature's session-tus plugin: tus 1.0.0, the core protocol. The
// client sends Tus-Resumable on every request, appends with Upload-Offset,
// and reads the offset back from the answer. No extension is asked for.

use std::rc::Rc;

use crate::feature::binary::{SessionAnswer, SessionPlugin};
use crate::utility::transfer::{integer_text, HeaderInt};

const TUS_VERSION: &str = "1.0.0";

const APPEND_TYPE: &str = "application/offset+octet-stream";

fn header(headers: &SessionAnswer, name: &str) -> String {
    headers.get(name).cloned().unwrap_or_default()
}

fn pairs(list: &[(&str, String)]) -> Vec<(String, String)> {
    list.iter().map(|(k, v)| (k.to_string(), v.clone())).collect()
}

struct Plugin;

impl SessionPlugin for Plugin {
    fn name(&self) -> &'static str {
        "session-tus"
    }

    fn dialect(&self) -> &'static str {
        "tus"
    }

    fn revision(&self) -> &'static str {
        "tus 1.0.0"
    }

    fn offset_headers(&self) -> Vec<(String, String)> {
        pairs(&[("tus-resumable", TUS_VERSION.to_string())])
    }

    fn append_headers(&self, offset: u64, _length: u64, _last: bool) -> Vec<(String, String)> {
        pairs(&[
            ("tus-resumable", TUS_VERSION.to_string()),
            ("upload-offset", offset.to_string()),
            ("content-type", APPEND_TYPE.to_string()),
        ])
    }

    // Digits only; unfit when the value does not fit the integer.
    fn offset_of(&self, headers: &SessionAnswer) -> HeaderInt {
        integer_text(&header(headers, "upload-offset"))
    }

    fn size_of(&self, headers: &SessionAnswer) -> HeaderInt {
        integer_text(&header(headers, "upload-length"))
    }
}

pub fn plugin() -> Rc<dyn SessionPlugin> {
    Rc::new(Plugin)
}
