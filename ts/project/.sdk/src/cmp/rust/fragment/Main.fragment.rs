// ProjectNameSDK client (generated — mirrors the go Main fragment).

use std::cell::RefCell;
use std::rc::Rc;

use crate::core::config::{make_feature, shared_config};
use crate::core::context::{Context, CtxSpec};
use crate::core::error::ProjectNameError;
use crate::core::helpers::{call_json, get_str, getp, getpath, jo, setp, to_int, to_map};
use crate::core::spec::Spec;
use crate::core::types::{FeatureRef, FetcherFn, OutVal};
use crate::core::utility_type::Utility;
use crate::utility::option::{allow_text, allows, entry, feature_option, feature_path, option, path, DERIVED};
use crate::utility::origin::bare_guard;
use crate::utility::param::{direct_args, direct_params};
use crate::utility::prepare_headers::{copied, direct_ctrl};
use crate::utility::ring::ring_copy;
use crate::utility::voxgigstruct as vs;
use crate::utility::voxgigstruct::Value;

pub struct ProjectNameSDK {
    pub mode: RefCell<String>,
    options: RefCell<Value>,
    utility: Rc<Utility>,
    pub features: RefCell<Vec<FeatureRef>>,
    rootctx: RefCell<Option<Rc<Context>>>,
    // The active binary feature, set by its init.
    binary_ext: RefCell<Option<Rc<dyn crate::utility::binary::BinaryExt>>>,
    // A signing feature's signer, which the base transport asks to sign each
    // redirect hop it follows itself.
    pub signer: RefCell<Option<FetcherFn>>,
}

impl ProjectNameSDK {
    pub fn new(options: Value) -> Result<Rc<ProjectNameSDK>, ProjectNameError> {
        let sdk = Rc::new(ProjectNameSDK {
            mode: RefCell::new("live".to_string()),
            options: RefCell::new(Value::Noval),
            utility: Utility::new(),
            features: RefCell::new(Vec::new()),
            rootctx: RefCell::new(None),
            binary_ext: RefCell::new(None),
            signer: RefCell::new(None),
        });

        // The per-thread config (sdkgen rung L2): read-only on the request
        // path, so every client shares one rather than rebuilding it.
        let config = shared_config();

        let rootctx = sdk.utility.make_context(
            CtxSpec {
                owner: Some(Rc::downgrade(&sdk)),
                utility: Some(sdk.utility.clone()),
                config: Some(config),
                options: Some(options),
                shared: Some(Value::empty_map()),
                ..Default::default()
            },
            None,
        );

        let opts = sdk.utility.make_options(&rootctx)?;
        *sdk.options.borrow_mut() = opts.clone();

        if Value::Bool(true) == feature_option(&rootctx, "test", "active") {
            *sdk.mode.borrow_mut() = "test".to_string();
        }

        // A copy, so a write into the context's options reaches no request.
        *rootctx.options.borrow_mut() = vs::clone(&opts);
        *sdk.rootctx.borrow_mut() = Some(rootctx.clone());

        if let Value::List(order) = option(&rootctx, &DERIVED.featureorder) {
            let names: Vec<String> = order
                .borrow()
                .iter()
                .filter_map(|v| match v {
                    Value::Str(s) => Some(s.clone()),
                    _ => None,
                })
                .collect();
            for fname in names {
                if Value::Bool(true) == feature_option(&rootctx, &fname, "active") {
                    sdk.utility.feature_add(&rootctx, make_feature(&fname));
                }
            }
        }

        // NOTE: go/ts also accept live Feature objects via an `extend`
        // option; rust options are pure data (Value), so extension features
        // are added with utility.feature_add directly instead.

        // Base features init first, then the check of a bare request wraps their
        // transport, then signers, wherever they sit in the order, then the rest.
        let cfg = rootctx.config.borrow().clone();
        let role = |f: &FeatureRef| match getpath(&["feature", &f.borrow().name(), "transport"], &cfg) {
            Value::Str(s) => s,
            _ => String::new(),
        };
        let mut features: Vec<FeatureRef> = Vec::new();
        let mut signers: Vec<FeatureRef> = Vec::new();
        let mut at = 0;
        for f in sdk.features.borrow().iter() {
            match role(f).as_str() {
                "sign" => signers.push(f.clone()),
                r => {
                    features.push(f.clone());
                    if "base" == r {
                        at = features.len();
                    }
                }
            }
        }
        let rest = features.split_off(at);
        for f in features {
            sdk.utility.feature_init(&rootctx, &f);
        }
        let guarded = bare_guard(sdk.utility.fetcher.borrow().clone());
        *sdk.utility.fetcher.borrow_mut() = guarded;
        for f in signers.into_iter().chain(rest) {
            sdk.utility.feature_init(&rootctx, &f);
        }

        sdk.utility.feature_hook(&rootctx, "PostConstruct");

        Ok(sdk)
    }

    pub fn options(&self) -> Value {
        vs::clone(&self.options.borrow())
    }

    // The table make_options built, for a context made without one.
    pub(crate) fn optable(&self) -> Option<Rc<Vec<Value>>> {
        self.rootctx.borrow().as_ref().and_then(|ctx| ctx.optable.borrow().clone())
    }

    pub fn get_utility(&self) -> Rc<Utility> {
        Utility::copy(&self.utility)
    }

    // The client's source constructors; stream and path need the binary
    // feature's plugins.
    pub fn binary(&self) -> crate::utility::binary::Binary {
        crate::utility::binary::Binary { ext: self.binary_ext() }
    }

    pub fn binary_ext(&self) -> Option<Rc<dyn crate::utility::binary::BinaryExt>> {
        self.binary_ext.borrow().clone()
    }

    pub fn set_binary_ext(&self, ext: Rc<dyn crate::utility::binary::BinaryExt>) {
        *self.binary_ext.borrow_mut() = Some(ext);
    }

    pub fn get_root_ctx(&self) -> Rc<Context> {
        self.rootctx
            .borrow()
            .clone()
            .expect("SDK root context not initialised")
    }

    pub fn prepare(&self, fetchargs: Value) -> Result<Value, ProjectNameError> {
        let utility = &self.utility;

        let fetchargs = direct_args(&fetchargs)
            .map_err(|msg| self.get_root_ctx().make_error("request_args_invalid", &msg))?;

        let ctx = utility.make_context(
            CtxSpec {
                opname: Some("prepare".to_string()),
                ctrl: Some(direct_ctrl(&fetchargs)),
                ..Default::default()
            },
            Some(&self.get_root_ctx()),
        );
        ctx.out_set("direct", OutVal::Val(fetchargs.clone()));

        let urlpath = get_str(&fetchargs, "path").unwrap_or_default();
        let method = get_str(&fetchargs, "method")
            .filter(|m| !m.is_empty())
            .unwrap_or_else(|| "GET".to_string())
            .to_uppercase();

        if !allows(&option(&ctx, &DERIVED.allowmethod), &method) {
            return Err(ctx.make_error(
                "spec_method_allow",
                &format!(
                    "Method \"{}\" not allowed by SDK option {} value: \"{}\"",
                    method,
                    path("allow.method"),
                    allow_text(&option(&ctx, entry("allow.method")))
                ),
            ));
        }

        let params = direct_params(&ctx, &urlpath, &to_map(&getp(&fetchargs, "params")));
        let query = copied(&getp(&fetchargs, "query"));

        let headers = utility.prepare_headers(&ctx);

        let specmap = jo(vec![
            ("base", option(&ctx, entry("base"))),
            ("prefix", option(&ctx, entry("path.prefix"))),
            ("suffix", option(&ctx, entry("path.suffix"))),
            ("path", Value::str(urlpath)),
            ("method", Value::str(method)),
            ("params", params),
            ("query", query),
            ("headers", headers),
            ("body", getp(&fetchargs, "body")),
            ("step", Value::str("start")),
        ]);
        let spec = Rc::new(RefCell::new(Spec::new(&specmap)));
        *ctx.spec.borrow_mut() = Some(spec.clone());

        // A raw request has no point to declare its response type, so it
        // asks for the JSON it reads: an API that negotiates on Accept
        // otherwise answers in its own default format. A caller's own
        // accept wins.
        {
            let spec_headers = spec.borrow().headers.clone();
            let has_accept = match &spec_headers {
                Value::Map(m) => m.borrow().keys().any(|k| k.eq_ignore_ascii_case("accept")),
                _ => false,
            };
            if !has_accept {
                setp(&spec_headers, "accept", Value::str("application/json"));
            }
        }

        utility.prepare_auth(&ctx)?;

        utility.make_fetch_def(&ctx)
    }

    // Raw endpoint access is operator-controllable, like every entity op.
    // Blocking it means denying BOTH the 'direct' and 'graphql' tokens,
    // since either one reaches the same endpoint.
    pub fn direct(&self, fetchargs: Value) -> Result<Value, ProjectNameError> {
        if !self.op_allowed("direct") {
            return Ok(self.op_denied("direct"));
        }

        self.raw_request(fetchargs)
    }

    // Is this raw-access op permitted by the SDK's allow.op option?
    fn op_allowed(&self, op: &str) -> bool {
        allows(&option(&self.get_root_ctx(), &DERIVED.allowop), op)
    }

    fn op_denied(&self, op: &str) -> Value {
        let allow = allow_text(&option(&self.get_root_ctx(), entry("allow.op")));
        jo(vec![
            ("ok", Value::Bool(false)),
            ("err", Value::str(format!(
                "ProjectNameSDK: {}: operation not allowed by SDK option {} value: \"{}\"",
                op, path("allow.op"), allow))),
        ])
    }

    // Ungated request path shared by direct and graphql, each of which checks
    // its own allow.op token first. Private, rather than a flag on fetchargs:
    // a caller-supplied marker would let anyone opt straight back out of the
    // gate by passing it.
    fn raw_request(&self, fetchargs: Value) -> Result<Value, ProjectNameError> {
        let utility = &self.utility;

        let fetchdef = match self.prepare(fetchargs.clone()) {
            Ok(fd) => fd,
            Err(err) => {
                return Ok(jo(vec![
                    ("ok", Value::Bool(false)),
                    ("err", Value::str(err.msg.clone())),
                ]));
            }
        };
        let fetchargs = direct_args(&fetchargs).unwrap_or(fetchargs);

        let ctx = utility.make_context(
            CtxSpec {
                opname: Some("direct".to_string()),
                ctrl: Some(direct_ctrl(&fetchargs)),
                ..Default::default()
            },
            Some(&self.get_root_ctx()),
        );
        ctx.out_set("direct", OutVal::Val(fetchargs.clone()));

        let url = get_str(&fetchdef, "url").unwrap_or_default();
        let fetched = utility.fetch(&ctx, &url, &fetchdef);

        let fetched = match fetched {
            Err(err) => {
                return Ok(jo(vec![
                    ("ok", Value::Bool(false)),
                    ("err", Value::str(utility.clean_str(&ctx, &err.msg))),
                ]));
            }
            Ok(f) => f,
        };

        if fetched.is_noval() || fetched.is_null() {
            return Ok(jo(vec![
                ("ok", Value::Bool(false)),
                ("err", Value::str("response: undefined")),
            ]));
        }

        if let Value::Map(_) = &fetched {
            let status = to_int(&getp(&fetched, "status"));
            let headers = getp(&fetched, "headers");

            // No-body responses (204, 304) and explicit zero content-length
            // must skip JSON parsing.
            let content_length = match getp(&headers, "content-length") {
                Value::Str(s) => s,
                Value::Num(n) => format!("{}", n as i64),
                _ => String::new(),
            };
            let no_body = status == 204 || status == 304 || content_length == "0";

            let json_data = if no_body || !crate::core::response::has_body(&fetched) {
                Value::Noval
            } else {
                let jf = getp(&fetched, "json");
                if let Value::Func(_) = jf {
                    call_json(&jf)
                } else {
                    Value::Noval
                }
            };

            let events = crate::utility::media::is_event_stream(status, &headers);
            let body_err = if !no_body && !events && getp(&fetched, "unreadable") == Value::Bool(true) {
                let failed = if (200..300).contains(&status) {
                    None
                } else {
                    Some(ctx.make_error("request_status", &format!("request: {}: {}", status,
                        get_str(&fetched, "statusText").unwrap_or_default())))
                };
                Some(crate::core::response::unreadable_body(&ctx, status, &headers,
                    &getp(&fetched, "body"), &getp(&fetchdef, "headers"), failed))
            } else {
                None
            };

            // Bytes are not text: decoding them would invent characters.
            let bytes = crate::core::response::is_binary_response(&Value::Noval,
                &crate::core::response::header_value(&headers, "content-type"));
            let text = match getp(&fetched, "body") {
                _ if bytes => None,
                _ if no_body => Some(String::new()),
                Value::Str(text) => Some(text),
                _ => None,
            };
            let json_data = if events && (json_data.is_noval() || json_data.is_null()) {
                text.clone().map_or(json_data, Value::Str)
            } else {
                json_data
            };

            let mut out = vec![
                ("ok", Value::Bool(body_err.is_none() && (200..300).contains(&status))),
                ("status", Value::Num(status as f64)),
                ("headers", headers),
                ("data", json_data),
            ];
            if let Some(text) = text {
                out.push(("text", Value::Str(text)));
            }
            if let Some(err) = body_err {
                out.push(("err", Value::str(utility.clean_str(&ctx, &err.msg))));
            }
            return Ok(jo(out));
        }

        Ok(jo(vec![
            ("ok", Value::Bool(false)),
            ("err", Value::str("invalid response type")),
        ]))
    }

    pub fn graphql(
        &self, query: &str, variables: Value, ctrl: Value,
    ) -> Result<Value, ProjectNameError> {
        if !self.op_allowed("graphql") {
            return Ok(self.op_denied("graphql"));
        }

        let vars = match &variables {
            Value::Map(_) => variables,
            _ => Value::empty_map(),
        };
        let ctl = match &ctrl {
            Value::Map(_) => ctrl,
            _ => Value::empty_map(),
        };

        let res = self.raw_request(jo(vec![
            ("method", Value::str("POST")),
            ("headers", jo(vec![("content-type", Value::str("application/json"))])),
            ("body", jo(vec![("query", Value::str(query)), ("variables", vars)])),
            ("ctrl", ctl),
        ]))?;

        // Errors are read BEFORE any status check: a GraphQL parse or
        // validation failure comes back as HTTP 400 carrying the standard
        // { errors: [...] } body, and the raw path represents a non-2xx as
        // ok:false with no err — so returning early on status would discard
        // the server's own diagnostics, which are the only useful part of
        let errors = getpath(&["data", "errors"], &res);

        if let Value::List(items) = &errors {
            let first = items.borrow().first().cloned();
            if let Some(first) = first {
                let msg = get_str(&first, "message")
                    .filter(|m| !m.is_empty())
                    .unwrap_or_else(|| "graphql error".to_string());
                setp(&res, "ok", Value::Bool(false));
                setp(&res, "err",
                     Value::str(format!("ProjectNameSDK: graphql: {}", msg)));
                setp(&res, "graphql", errors.clone());
            }
        }

        Ok(res)
    }

    // <[SLOT]>
}

// The client holds the credential in its options; its default print is the
// name and the mode, never the options.
impl std::fmt::Debug for ProjectNameSDK {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("ProjectNameSDK")
            .field("mode", &*self.mode.borrow())
            .finish()
    }
}

impl std::fmt::Display for ProjectNameSDK {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "ProjectNameSDK({})", self.mode.borrow())
    }
}

pub fn test_sdk(testopts: Value, sdkopts: Value) -> Rc<ProjectNameSDK> {
    let sdkopts = match sdkopts {
        Value::Map(_) => ring_copy(&sdkopts),
        _ => Value::empty_map(),
    };

    let testopts = match testopts {
        Value::Map(_) => ring_copy(&testopts),
        _ => Value::empty_map(),
    };
    setp(&testopts, "active", Value::Bool(true));

    // Each test option at its own path, wherever the model places it.
    vs::set_path(&sdkopts, &Value::str(path("feature") + ".test"), Value::empty_map(), None);
    if let Value::Map(given) = &testopts {
        for (key, val) in given.borrow().iter() {
            vs::set_path(&sdkopts, &Value::str(feature_path("test", key)), val.clone(), None);
        }
    }

    // Nothing here answers an error, so what construction refuses panics.
    let sdk = ProjectNameSDK::new(sdkopts).expect("a test-mode client");
    *sdk.mode.borrow_mut() = "test".to_string();

    sdk
}
