use crate::core::helpers::jo;
use crate::utility::voxgigstruct as vs;
use crate::utility::voxgigstruct::Value;

#[derive(Clone)]
pub struct ProjectNameError {
    pub sdk: String,
    pub code: String,
    pub msg: String,
    // Cleaned snapshots attached by makeError (Noval until then).
    pub result: Value,
    pub spec: Value,
    pub status: i64,
    // The caller's fetcher error or a refused retry's failure; `timeout` is a lapsed transfer limit.
    pub cause: Option<std::rc::Rc<dyn std::error::Error>>,
    pub timeout: Value,
    // A failed save's resume token, where it kept its partial.
    pub resume: Option<crate::core::control::ResumeToken>,
}

impl ProjectNameError {
    pub fn new(code: &str, msg: &str) -> ProjectNameError {
        ProjectNameError {
            sdk: "ProjectName".to_string(),
            code: code.to_string(),
            msg: msg.to_string(),
            result: Value::Noval,
            spec: Value::Noval,
            status: -1,
            cause: None,
            timeout: Value::Noval,
            resume: None,
        }
    }

    /// A fetcher's error whose source is the caller's own, which a caller can downcast.
    pub fn with_cause(code: &str, msg: &str, cause: impl std::error::Error + 'static) -> ProjectNameError {
        let mut err = ProjectNameError::new(code, msg);
        err.cause = Some(std::rc::Rc::new(cause));
        err
    }

    /// A GraphQL server says so in its errors, under any status.
    pub fn not_found(&self) -> bool {
        404 == self.status || "request_notfound" == self.code
    }

    /// The error as a record. What makeError attached is already cleaned;
    /// the error carries no context.
    pub fn to_value(&self) -> Value {
        let out = jo(vec![
            ("sdk", Value::str(self.sdk.clone())),
            ("code", Value::str(self.code.clone())),
            ("message", Value::str(self.msg.clone())),
            ("status", Value::Num(self.status as f64)),
            ("result", self.result.clone()),
            ("spec", self.spec.clone()),
        ]);
        if !self.timeout.is_noval() {
            crate::core::helpers::setp(&out, "timeout", self.timeout.clone());
        }
        if let Some(token) = &self.resume {
            crate::core::helpers::setp(&out, "resume", token.to_value());
        }
        out
    }

    pub fn to_json(&self) -> String {
        vs::jsonify(&self.to_value(), Some(&vs::JsonFlags { indent: 0, offset: 0 }))
    }
}

// Hand-written rather than derived so the printed form is decided here: the
// message and the cleaned snapshots, nothing the pipeline holds live.
impl std::fmt::Debug for ProjectNameError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("ProjectNameError")
            .field("code", &self.code)
            .field("msg", &self.msg)
            .field("status", &self.status)
            .field("result", &self.result)
            .field("spec", &self.spec)
            .field("resume", &self.resume)
            .finish()
    }
}

impl std::fmt::Display for ProjectNameError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.msg)
    }
}

impl std::error::Error for ProjectNameError {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        self.cause.as_deref()
    }
}
