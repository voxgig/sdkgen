
use crate::core::error::ProjectNameError;
use crate::utility::voxgigstruct::Value;

pub struct Control {
    pub throw: Option<bool>,
    pub err: Option<ProjectNameError>,
    // explain / paging are Value maps when supplied (Noval otherwise). They
    // are the caller's own maps (reference-shared), so recorded entries are
    // visible to the caller after the operation completes.
    pub explain: Value,
    pub actor: String,
    pub paging: Value,
    // Cancels the request: a Value::Func answering true once cancelled, such
    // as one reading an Arc<AtomicBool> another thread sets.
    pub signal: Value,
    // One of the point's declared response types, sent as Accept.
    pub accept: Option<String>,
}

impl Control {
    pub fn new() -> Control {
        Control {
            throw: None,
            err: None,
            explain: Value::Noval,
            actor: String::new(),
            paging: Value::Noval,
            signal: Value::Noval,
            accept: None,
        }
    }

    pub fn cancelled(&self) -> bool {
        crate::core::helpers::cancelled(&self.signal)
    }

    pub fn has_explain(&self) -> bool {
        matches!(self.explain, Value::Map(_))
    }
}

impl Default for Control {
    fn default() -> Control {
        Control::new()
    }
}
