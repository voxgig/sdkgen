
use std::rc::Rc;

use crate::core::context::Context;
use crate::core::helpers::{get_i64, get_str, getp, setp};
use crate::core::types::{Feature, OutVal};
use crate::feature::support::*;
use crate::utility::voxgigstruct::Value;

const DEBUG_ENTRY_KEY: &str = "debug_entry";

pub struct DebugFeature {
    pub name: String,
    pub active: bool,
    pub add_opts: Option<Value>,
    options: Value,

    // Activity tracking (mirrors the ts client._debug record).
    pub entries: Vec<Value>,
}

impl DebugFeature {
    pub fn new() -> DebugFeature {
        DebugFeature {
            name: "debug".to_string(),
            active: true,
            add_opts: None,
            options: Value::Noval,
            entries: Vec::new(),
        }
    }

    // The core clean rules apply (clean.keys, every registered value); the
    // feature's own `redact` list ADDS header names on top of them.
    fn redact(&self, ctx: &Rc<Context>, headers: &Value) -> Value {
        let out = Value::empty_map();
        let patterns: Vec<String> = fopt_str_list(&self.options, "redact")
            .unwrap_or_default()
            .iter()
            .map(|p| p.to_lowercase())
            .collect();
        if let Value::Map(m) = headers {
            for (k, v) in m.borrow().iter() {
                let masked = patterns.iter().any(|p| k.to_lowercase() == *p);
                if masked {
                    setp(&out, k, Value::str("[redacted]"));
                } else {
                    setp(&out, k, v.clone());
                }
            }
        }
        ctx.util().clean(ctx, &out)
    }

    fn tracing(&self) -> bool {
        fopt_bool(&self.options, "trace", false)
    }

    fn open(&self, ctx: &Rc<Context>) -> Value {
        let prior = ctx.out_val(DEBUG_ENTRY_KEY);
        if let Value::Map(_) = prior {
            return prior;
        }

        let (entity, opname) = {
            let op = ctx.op.borrow();
            (op.entity.clone(), op.name.clone())
        };

        let entry = Value::empty_map();
        setp(&entry, "op", Value::str(format!("{}.{}", entity, opname)));
        setp(&entry, "correlationId", Value::str(ctx.id.clone()));
        setp(
            &entry,
            "start",
            Value::Num(fopt_now(&self.options)() as f64),
        );
        if self.tracing() {
            setp(&entry, "trace", Value::empty_map());
        }
        ctx.out_set(DEBUG_ENTRY_KEY, OutVal::Val(entry.clone()));
        entry
    }

    // Names, never values: bounded whatever the call carries.
    fn context(ctx: &Rc<Context>) -> Value {
        fn keys(val: &Value) -> Value {
            let mut names: Vec<String> = match val {
                Value::Map(m) => m.borrow().iter().map(|(k, _)| k.clone()).collect(),
                _ => Vec::new(),
            };
            names.sort();
            Value::list(names.into_iter().map(Value::str).collect())
        }

        let out = Value::empty_map();
        {
            let op = ctx.op.borrow();
            setp(&out, "op", Value::str(op.name.clone()));
            setp(&out, "entity", Value::str(op.entity.clone()));
        }
        setp(&out, "match", keys(&ctx.mtch.borrow()));
        setp(&out, "data", keys(&ctx.data.borrow()));
        setp(&out, "reqmatch", keys(&ctx.reqmatch.borrow()));
        setp(&out, "reqdata", keys(&ctx.reqdata.borrow()));
        out
    }

    fn copy(val: &Value) -> Value {
        let out = Value::empty_map();
        if let Value::Map(m) = val {
            for (k, v) in m.borrow().iter() {
                setp(&out, k, v.clone());
            }
        }
        out
    }

    fn finish(&mut self, ctx: &Rc<Context>, ok: bool) {
        // Finish once per operation: the marker in ctx.out is consumed here.
        let entry = match ctx.out_take(DEBUG_ENTRY_KEY) {
            Some(OutVal::Val(v)) if matches!(v, Value::Map(_)) => v,
            _ => return,
        };

        let result_ok = match ctx.result.borrow().clone() {
            Some(r) => r.borrow().ok,
            None => true,
        };
        setp(&entry, "ok", Value::Bool(ok && result_ok));
        let start = get_i64(&entry, "start").unwrap_or(0);
        let dur = (fopt_now(&self.options)() - start).max(0);
        setp(&entry, "durationMs", Value::Num(dur as f64));
        if getp(&entry, "status").is_noval() {
            if let Some(r) = ctx.result.borrow().clone() {
                setp(&entry, "status", Value::Num(r.borrow().status as f64));
            }
        }

        // The whole entry leaves through the buffer and the callback: the url
        // and the error message can carry a query credential the header mask
        // above never saw.
        let entry = ctx.util().clean(ctx, &entry);

        self.entries.push(entry.clone());
        let max = fopt_int(&self.options, "max", 100).max(0) as usize;
        while self.entries.len() > max {
            self.entries.remove(0);
        }

        let on_entry = getp(&self.options, "onEntry");
        if let Value::Func(_) = on_entry {
            call_sink(&on_entry, &entry);
        }
    }
}

impl Feature for DebugFeature {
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

    // A trace opens the entry with the call, so a call that stops before its
    // request is recorded too.
    fn pre_point(&mut self, ctx: &Rc<Context>) {
        if !self.active || !self.tracing() {
            return;
        }
        let trace = getp(&self.open(ctx), "trace");
        if let Value::Map(_) = trace {
            setp(&trace, "context", DebugFeature::context(ctx));
        }
    }

    fn pre_request(&mut self, ctx: &Rc<Context>) {
        if !self.active {
            return;
        }

        let entry = self.open(ctx);
        if let Some(spec) = ctx.spec.borrow().clone() {
            let s = spec.borrow();
            setp(&entry, "method", Value::str(s.method.clone()));
            if !s.url.is_empty() {
                setp(&entry, "url", Value::str(s.url.clone()));
            } else {
                setp(&entry, "url", Value::str(s.path.clone()));
            }
            let headers = self.redact(ctx, &s.headers);
            setp(&entry, "headers", headers.clone());

            // Copied now: a later hook adds to the live spec.
            let trace = getp(&entry, "trace");
            if let Value::Map(_) = trace {
                let snap = Value::empty_map();
                setp(&snap, "method", Value::str(s.method.clone()));
                if !s.url.is_empty() {
                    setp(&snap, "url", Value::str(s.url.clone()));
                }
                setp(&snap, "path", Value::str(s.path.clone()));
                setp(&snap, "params", DebugFeature::copy(&s.params));
                setp(&snap, "query", DebugFeature::copy(&s.query));
                setp(&snap, "headers", headers);
                if !s.body.is_noval() {
                    setp(&snap, "body", s.body.clone());
                }
                setp(&trace, "spec", snap);
            }
        }
    }

    fn pre_response(&mut self, ctx: &Rc<Context>) {
        if !self.active {
            return;
        }

        let entry = ctx.out_val(DEBUG_ENTRY_KEY);
        if !matches!(entry, Value::Map(_)) {
            return;
        }
        if let Some(response) = ctx.response.borrow().clone() {
            setp(
                &entry,
                "status",
                Value::Num(response.borrow().status as f64),
            );
            let url = get_str(&entry, "url").unwrap_or_default();
            if url.is_empty() {
                if let Some(spec) = ctx.spec.borrow().clone() {
                    setp(&entry, "url", Value::str(spec.borrow().url.clone()));
                }
            }
        }

        // The body is serialised here, where clean cannot mask a field by its
        // name, so only its size is kept; trace.spec.body holds the payload.
        let trace = getp(&entry, "trace");
        let fetchdef = ctx.out_val("fetchdef");
        if let (Value::Map(_), Value::Map(_)) = (&trace, &fetchdef) {
            let sent = Value::empty_map();
            setp(&sent, "url", getp(&fetchdef, "url"));
            setp(&sent, "method", getp(&fetchdef, "method"));
            setp(&sent, "headers", self.redact(ctx, &getp(&fetchdef, "headers")));
            // A list is a raw or encoded body's bytes.
            let size = match getp(&fetchdef, "body") {
                Value::Str(s) => Some(s.len()),
                Value::List(items) => Some(items.borrow().len()),
                _ => None,
            };
            if let Some(n) = size {
                setp(&sent, "bodySize", Value::Num(n as f64));
            }
            setp(&trace, "fetchdef", sent);
        }
    }

    fn pre_done(&mut self, ctx: &Rc<Context>) {
        self.finish(ctx, true);
    }

    fn pre_unexpected(&mut self, ctx: &Rc<Context>) {
        {
            let entry = ctx.out_val(DEBUG_ENTRY_KEY);
            if matches!(entry, Value::Map(_)) {
                let ctrl = ctx.ctrl.borrow().clone();
                let c = ctrl.borrow();
                if let Some(err) = &c.err {
                    setp(&entry, "error", Value::str(err.msg.clone()));
                }
            }
        }
        self.finish(ctx, false);
    }
}
