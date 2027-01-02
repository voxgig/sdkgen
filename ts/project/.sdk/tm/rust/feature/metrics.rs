
use std::collections::HashMap;
use std::rc::Rc;

use crate::core::context::Context;
use crate::core::helpers::{getp, jo, setp, to_int};
use crate::core::types::{Feature, OutVal};
use crate::feature::support::*;
use crate::utility::op_key::op_file_key;
use crate::utility::transfer::transfer_moved;
use crate::utility::voxgigstruct::Value;

const METRICS_START_KEY: &str = "metrics_start";

#[derive(Default, Clone)]
pub struct MetricsBucket {
    pub count: i64,
    pub ok: i64,
    pub err: i64,
    pub total_ms: i64,
    pub max_ms: i64,
    // Bytes file transfers moved, (read, written); none until one is recorded.
    pub bytes: Option<(u64, u64)>,
    // How many of the calls moved their file by a link.
    pub linked: i64,
}

impl MetricsBucket {
    fn record(&self) -> Value {
        let out = jo(vec![
            ("count", Value::Num(self.count as f64)),
            ("ok", Value::Num(self.ok as f64)),
            ("err", Value::Num(self.err as f64)),
            ("totalMs", Value::Num(self.total_ms as f64)),
            ("maxMs", Value::Num(self.max_ms as f64)),
        ]);
        if let Some((read, written)) = self.bytes {
            setp(&out, "bytes", jo(vec![
                ("read", Value::Num(read as f64)),
                ("written", Value::Num(written as f64)),
            ]));
        }
        if 0 < self.linked {
            setp(&out, "via", jo(vec![("link", Value::Num(self.linked as f64))]));
        }
        out
    }
}

pub struct MetricsFeature {
    pub name: String,
    pub active: bool,
    pub add_opts: Option<Value>,
    options: Value,

    // Aggregates (mirrors the ts client._metrics record).
    pub total: MetricsBucket,
    pub ops: HashMap<String, MetricsBucket>,
}

impl MetricsFeature {
    pub fn new() -> MetricsFeature {
        MetricsFeature {
            name: "metrics".to_string(),
            active: true,
            add_opts: None,
            options: Value::Noval,
            total: MetricsBucket::default(),
            ops: HashMap::new(),
        }
    }

    fn record(&mut self, ctx: &Rc<Context>, ok: bool) {
        // Record once per operation: the missing start marker makes a second
        // call (PreDone followed by PreUnexpected on failure) a no-op.
        let start = match ctx.out_take(METRICS_START_KEY) {
            Some(OutVal::Val(v)) if matches!(v, Value::Num(_)) => to_int(&v),
            other => {
                // Put back anything unexpected (should not happen).
                if let Some(o) = other {
                    ctx.out_set(METRICS_START_KEY, o);
                }
                return;
            }
        };

        let dur = (fopt_now(&self.options)() - start).max(0);

        let key = op_file_key(ctx);

        bump(&mut self.total, ok, dur);
        bump(self.ops.entry(key.clone()).or_default(), ok, dur);

        // Bytes a file transfer moved, beside the counts; never the bytes.
        if let Some(moved) = transfer_moved(ctx) {
            for bucket in [&mut self.total, self.ops.entry(key).or_default()] {
                bucket.linked += i64::from(moved.linked);
                let Some(bytes) = moved.bytes else {
                    continue;
                };
                let (read, written) = bucket.bytes.get_or_insert((0, 0));
                if "read" == moved.direction {
                    *read += bytes;
                } else {
                    *written += bytes;
                }
            }
        }

        let sink = getp(&self.options, "sink");
        if let Value::Func(_) = sink {
            // A sink's panic never changes the operation's outcome.
            call_sink(&sink, &self.counters(ctx));
        }
    }

    // Each bucket is cleaned on its own, so a sensitive word in an operation
    // name cannot mask the counters filed under it.
    fn counters(&self, ctx: &Rc<Context>) -> Value {
        let ops = jo(vec![]);
        for (k, b) in self.ops.iter() {
            setp(&ops, k, ctx.util().clean(ctx, &b.record()));
        }
        jo(vec![("total", ctx.util().clean(ctx, &self.total.record())), ("ops", ops)])
    }
}

fn bump(bucket: &mut MetricsBucket, ok: bool, dur: i64) {
    bucket.count += 1;
    if ok {
        bucket.ok += 1;
    } else {
        bucket.err += 1;
    }
    bucket.total_ms += dur;
    if dur > bucket.max_ms {
        bucket.max_ms = dur;
    }
}

impl Feature for MetricsFeature {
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
        self.total = MetricsBucket::default();
        self.ops = HashMap::new();
    }

    fn pre_point(&mut self, ctx: &Rc<Context>) {
        if !self.active {
            return;
        }
        ctx.out_set(
            METRICS_START_KEY,
            OutVal::Val(Value::Num(fopt_now(&self.options)() as f64)),
        );
    }

    fn pre_done(&mut self, ctx: &Rc<Context>) {
        // Classify by the actual result: a 4xx/5xx that flows through still
        // reaches PreDone before the pipeline errors.
        let ok = match ctx.result.borrow().clone() {
            Some(r) => {
                let r = r.borrow();
                r.ok && r.err.is_none()
            }
            None => false,
        };
        self.record(ctx, ok);
    }

    fn pre_unexpected(&mut self, ctx: &Rc<Context>) {
        self.record(ctx, false);
    }
}
