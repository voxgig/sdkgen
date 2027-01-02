
mod common;

use std::cell::{Cell, RefCell};
use std::rc::Rc;

use common::origin::{declaring, priced, status_of, Case, Stack, World};
use common::*;

use RUSTCRATE::core::helpers::{call_json, cancelled, get_bool, get_str, getp, ja, jo, setp, vfn};
use RUSTCRATE::feature::audit::AuditFeature;
use RUSTCRATE::feature::cache::CacheFeature;
use RUSTCRATE::feature::clienttrack::ClienttrackFeature;
use RUSTCRATE::feature::cost::CostFeature;
use RUSTCRATE::feature::debug::DebugFeature;
use RUSTCRATE::feature::idempotency::IdempotencyFeature;
use RUSTCRATE::feature::metrics::MetricsFeature;
use RUSTCRATE::feature::netsim::NetsimFeature;
use RUSTCRATE::feature::paging::PagingFeature;
use RUSTCRATE::feature::proxy::ProxyFeature;
use RUSTCRATE::feature::ratelimit::RatelimitFeature;
use RUSTCRATE::feature::rbac::RbacFeature;
use RUSTCRATE::feature::retry::RetryFeature;
use RUSTCRATE::feature::streaming::StreamingFeature;
use RUSTCRATE::feature::telemetry::TelemetryFeature;
use RUSTCRATE::feature::timeout::TimeoutFeature;
use RUSTCRATE::utility::fetcher::bare_request;
use RUSTCRATE::utility::media::set_text;
use RUSTCRATE::utility::origin::is_bare;
use RUSTCRATE::utility::voxgigstruct as vs;
use RUSTCRATE::{json_parse, Context, FeatureRef, Value};

fn fr<T: RUSTCRATE::Feature + 'static>(f: &Rc<RefCell<T>>) -> FeatureRef {
    f.clone() as FeatureRef
}

fn opspec(op: &str) -> FhOpSpec {
    FhOpSpec {
        op: op.to_string(),
        ..Default::default()
    }
}

// What a feature that lists its records on the client keeps of them: how many
// it records, how many stay, and the option. The default keeps a thousand.
const MAX_CASES: [(i64, usize, Option<f64>); 3] =
    [(3, 2, Some(2.0)), (3, 0, Some(0.0)), (1001, 1000, None)];

fn with_max(max: Option<f64>, options: Vec<(&str, Value)>) -> Value {
    let out = jo(options);
    if let Some(max) = max {
        setp(&out, "max", Value::Num(max));
    }
    out
}

fn first(records: &[Value], key: &str) -> Value {
    records.first().map_or(Value::Noval, |record| getp(record, key))
}

// --- netsim -----------------------------------------------------------------

#[test]
fn feature_netsim_fixed_latency_then_delegate() {
    if !fh_present(&["netsim"]) {
        return;
    }
    let clock = FhClock::new();
    let f = Rc::new(RefCell::new(NetsimFeature::new()));
    let h = fh_make(
        None,
        vec![(
            fr(&f),
            jo(vec![
                ("latency", Value::Num(250.0)),
                ("sleep", clock.sleep_fn()),
            ]),
        )],
    );
    let res = h.op(FhOpSpec {
        op: "load".to_string(),
        ctrl: jo(vec![("explain", Value::empty_map())]),
        ..Default::default()
    });
    assert!(res.ok, "expected ok, got err: {:?}", res.err.map(|e| e.msg));
    assert_eq!(clock.t(), 250, "expected 250ms latency");
    assert_eq!(f.borrow().track.borrow().calls, 1, "expected 1 call");
}

#[test]
fn feature_netsim_ranged_latency_in_min_max() {
    if !fh_present(&["netsim"]) {
        return;
    }
    let clock = FhClock::new();
    let f = Rc::new(RefCell::new(NetsimFeature::new()));
    let h = fh_make(
        None,
        vec![(
            fr(&f),
            jo(vec![
                (
                    "latency",
                    jo(vec![
                        ("min", Value::Num(100.0)),
                        ("max", Value::Num(300.0)),
                    ]),
                ),
                ("seed", Value::Num(7.0)),
                ("sleep", clock.sleep_fn()),
            ]),
        )],
    );
    h.op(opspec("load"));
    assert!(
        clock.t() >= 100 && clock.t() < 300,
        "expected latency in [100,300), got {}",
        clock.t()
    );
}

#[test]
fn feature_netsim_equal_min_max_latency_exact() {
    if !fh_present(&["netsim"]) {
        return;
    }
    let clock = FhClock::new();
    let f = Rc::new(RefCell::new(NetsimFeature::new()));
    let h = fh_make(
        None,
        vec![(
            fr(&f),
            jo(vec![
                (
                    "latency",
                    jo(vec![("min", Value::Num(50.0)), ("max", Value::Num(50.0))]),
                ),
                ("sleep", clock.sleep_fn()),
            ]),
        )],
    );
    h.op(opspec("load"));
    assert_eq!(clock.t(), 50, "expected exactly 50ms");
}

#[test]
fn feature_netsim_fail_times_returns_retryable_status() {
    if !fh_present(&["netsim"]) {
        return;
    }
    let f = Rc::new(RefCell::new(NetsimFeature::new()));
    let h = fh_make(
        None,
        vec![(
            fr(&f),
            jo(vec![
                ("failTimes", Value::Num(2.0)),
                ("failStatus", Value::Num(503.0)),
            ]),
        )],
    );
    let res = h.op(opspec("load"));
    assert_eq!(res.result.unwrap().borrow().status, 503);
    let res = h.op(opspec("load"));
    assert_eq!(res.result.unwrap().borrow().status, 503);
    let res = h.op(opspec("load"));
    assert!(res.ok, "expected third call to succeed");
}

#[test]
fn feature_netsim_fail_every_fails_every_nth() {
    if !fh_present(&["netsim"]) {
        return;
    }
    let f = Rc::new(RefCell::new(NetsimFeature::new()));
    let h = fh_make(
        None,
        vec![(fr(&f), jo(vec![("failEvery", Value::Num(2.0))]))],
    );
    assert!(h.op(opspec("load")).ok, "call 1 should succeed");
    assert!(!h.op(opspec("load")).ok, "call 2 should fail");
    assert!(h.op(opspec("load")).ok, "call 3 should succeed");
}

#[test]
fn feature_netsim_fail_rate_with_seed_deterministic() {
    if !fh_present(&["netsim"]) {
        return;
    }
    let f = Rc::new(RefCell::new(NetsimFeature::new()));
    let h = fh_make(
        None,
        vec![(
            fr(&f),
            jo(vec![("failRate", Value::Num(1.0)), ("seed", Value::Num(5.0))]),
        )],
    );
    assert!(!h.op(opspec("load")).ok, "expected deterministic failure");
}

#[test]
fn feature_netsim_error_times_connection_error() {
    if !fh_present(&["netsim"]) {
        return;
    }
    let f = Rc::new(RefCell::new(NetsimFeature::new()));
    let h = fh_make(None, vec![(fr(&f), jo(vec![("errorTimes", Value::Num(1.0))]))]);
    let res = h.op(opspec("load"));
    assert_eq!(fh_err_code(&res.err), "netsim_conn");
}

#[test]
fn feature_netsim_offline_fails_every_call() {
    if !fh_present(&["netsim"]) {
        return;
    }
    let f = Rc::new(RefCell::new(NetsimFeature::new()));
    let h = fh_make(None, vec![(fr(&f), jo(vec![("offline", Value::Bool(true))]))]);
    let res = h.op(opspec("load"));
    assert_eq!(fh_err_code(&res.err), "netsim_offline");
}

#[test]
fn feature_netsim_rate_limit_times_429_retry_after() {
    if !fh_present(&["netsim"]) {
        return;
    }
    let f = Rc::new(RefCell::new(NetsimFeature::new()));
    let h = fh_make(
        None,
        vec![(
            fr(&f),
            jo(vec![
                ("rateLimitTimes", Value::Num(1.0)),
                ("retryAfter", Value::Num(3.0)),
            ]),
        )],
    );
    let res = h.op(opspec("load"));
    let result = res.result.unwrap();
    assert_eq!(result.borrow().status, 429);
    assert_eq!(
        getp(&result.borrow().headers, "retry-after"),
        Value::str("3")
    );
}

// A body in short reads, as a transport hands one over.
struct Halves(Vec<u8>, usize);

impl std::io::Read for Halves {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        let n = (self.0.len() - self.1).min(5).min(buf.len());
        buf[..n].copy_from_slice(&self.0[self.1..self.1 + n]);
        self.1 += n;
        Ok(n)
    }
}

// Netsim's body faults over a transport answering `status`, with or without
// a body; each call returns its status and what reading the body gave.
fn body_faulted(body: Value, status: u16, bodied: bool) -> (Rc<RefCell<Vec<f64>>>, impl Fn() -> (Value, Result<Vec<u8>, (String, Vec<u8>)>)) {
    let util = RUSTCRATE::Utility::new();
    *util.fetcher.borrow_mut() = Rc::new(move |ctx, _url, _def| {
        if bodied {
            *ctx.stream_in.borrow_mut() = Some(Box::new(Halves(b"abcdefghij".to_vec(), 0)));
        }
        Ok(jo(vec![("status", Value::Num(status as f64)), ("headers", Value::empty_map())]))
    });
    let ctx = Context::new(RUSTCRATE::CtxSpec { utility: Some(util), ..Default::default() }, None);
    let slept: Rc<RefCell<Vec<f64>>> = Rc::new(RefCell::new(Vec::new()));
    let keep = slept.clone();
    let sleep = vfn(move |ms| {
        if let Value::Num(v) = ms {
            keep.borrow_mut().push(*v);
        }
        Value::Noval
    });
    let f = Rc::new(RefCell::new(NetsimFeature::new()));
    RUSTCRATE::Feature::init(&mut *f.borrow_mut(), &ctx, &jo(vec![("active", Value::Bool(true)), ("sleep", sleep), ("body", body)]));
    let def = jo(vec![("transfer", jo(vec![("slot", Value::str("")), ("direction", Value::str("read"))]))]);
    let call = move || {
        let res = ctx.util().fetch(&ctx, "http://api.test/f", &def).expect("the transport answers");
        let mut got = Vec::new();
        let read = match ctx.stream_in.borrow_mut().take() {
            None => Ok(got),
            Some(mut stream) => {
                let mut buf = [0u8; 64];
                loop {
                    match std::io::Read::read(&mut stream, &mut buf) {
                        Ok(0) => break Ok(got),
                        Ok(n) => got.extend_from_slice(&buf[..n]),
                        Err(e) => {
                            let code = RUSTCRATE::utility::binary::sdk_error(&e).map(|x| x.code).unwrap_or_default();
                            break Err((code, got));
                        }
                    }
                }
            }
        };
        (getp(&res, "status"), read)
    };
    (slept, call)
}

#[test]
fn feature_netsim_body_cut_fails_after_its_bytes_once() {
    if !fh_present(&["netsim"]) {
        return;
    }
    let (_, call) = body_faulted(jo(vec![("cut", jo(vec![("after", Value::Num(4.0)), ("times", Value::Num(1.0))]))]), 200, true);
    let (status, read) = call();
    assert_eq!(status, Value::Num(200.0));
    assert_eq!(read, Err(("netsim_cut".to_string(), b"abcd".to_vec())));
    assert_eq!(call().1, Ok(b"abcdefghij".to_vec()), "the next answer is whole");
}

#[test]
fn feature_netsim_body_corrupt_flips_its_byte_times() {
    if !fh_present(&["netsim"]) {
        return;
    }
    let (_, call) = body_faulted(jo(vec![("corrupt", jo(vec![("at", Value::Num(6.0)), ("times", Value::Num(2.0))]))]), 200, true);
    let mut flipped = b"abcdefghij".to_vec();
    flipped[6] ^= 0xff;
    assert_eq!(call().1, Ok(flipped.clone()));
    assert_eq!(call().1, Ok(flipped));
    assert_eq!(call().1, Ok(b"abcdefghij".to_vec()), "the third answer is whole");
}

#[test]
fn feature_netsim_body_stall_waits_through_the_injected_sleep() {
    if !fh_present(&["netsim"]) {
        return;
    }
    let (slept, call) = body_faulted(jo(vec![("stall", jo(vec![("after", Value::Num(3.0)), ("ms", Value::Num(250.0))]))]), 200, true);
    assert_eq!(call().1, Ok(b"abcdefghij".to_vec()));
    assert_eq!(*slept.borrow(), vec![250.0]);
}

#[test]
fn feature_netsim_body_fault_leaves_a_404_and_an_empty_answer_untouched() {
    if !fh_present(&["netsim"]) {
        return;
    }
    let cut = || jo(vec![("cut", jo(vec![("after", Value::Num(1.0))]))]);
    let (_, call) = body_faulted(cut(), 404, true);
    assert_eq!(call().1, Ok(b"abcdefghij".to_vec()), "a 404 with a body");
    let (_, call) = body_faulted(cut(), 200, false);
    assert_eq!(call().1, Ok(Vec::new()), "a 200 without one");
}

#[test]
fn feature_netsim_keeps_the_last_max_records() {
    if !fh_present(&["netsim"]) {
        return;
    }
    for (records, kept, max) in MAX_CASES {
        let f = Rc::new(RefCell::new(NetsimFeature::new()));
        let options = with_max(
            max,
            vec![("errorTimes", Value::Num(1.0)), ("failTimes", Value::Num(2.0))],
        );
        let h = fh_make(None, vec![(fr(&f), options)]);
        for _ in 0..records {
            h.op(opspec("load"));
        }
        let track = f.borrow().track.clone();
        let t = track.borrow();
        assert_eq!((records, kept), (t.calls, t.applied.len()));
        let oldest = if 0 < kept { Value::Num(503.0) } else { Value::Noval };
        assert_eq!(oldest, first(&t.applied, "failStatus"), "the oldest record went first");
    }
}

#[test]
fn feature_netsim_inactive_does_not_wrap() {
    if !fh_present(&["netsim"]) {
        return;
    }
    let f = Rc::new(RefCell::new(NetsimFeature::new()));
    let h = fh_make(
        None,
        vec![(
            fr(&f),
            jo(vec![
                ("active", Value::Bool(false)),
                ("offline", Value::Bool(true)),
            ]),
        )],
    );
    assert!(h.op(opspec("load")).ok, "inactive netsim must not simulate");
    assert_eq!(f.borrow().track.borrow().calls, 0);
}

// --- retry ------------------------------------------------------------------

#[test]
fn feature_retry_retries_transient_then_succeeds() {
    if !fh_present(&["retry", "netsim"]) {
        return;
    }
    let clock = FhClock::new();
    let rf = Rc::new(RefCell::new(RetryFeature::new()));
    let nf = Rc::new(RefCell::new(NetsimFeature::new()));
    let h = fh_make(
        None,
        vec![
            (
                fr(&nf),
                jo(vec![
                    ("failTimes", Value::Num(2.0)),
                    ("failStatus", Value::Num(503.0)),
                ]),
            ),
            (
                fr(&rf),
                jo(vec![
                    ("retries", Value::Num(3.0)),
                    ("minDelay", Value::Num(10.0)),
                    ("jitter", Value::Bool(false)),
                    ("sleep", clock.sleep_fn()),
                ]),
            ),
        ],
    );
    let res = h.op(opspec("load"));
    assert!(res.ok, "expected success after retries");
    assert_eq!(rf.borrow().track.borrow().attempts, 2, "expected 2 retries");
}

#[test]
fn feature_retry_gives_up_after_budget() {
    if !fh_present(&["retry", "netsim"]) {
        return;
    }
    let clock = FhClock::new();
    let rf = Rc::new(RefCell::new(RetryFeature::new()));
    let nf = Rc::new(RefCell::new(NetsimFeature::new()));
    let h = fh_make(
        None,
        vec![
            (
                fr(&nf),
                jo(vec![
                    ("failTimes", Value::Num(9.0)),
                    ("failStatus", Value::Num(500.0)),
                ]),
            ),
            (
                fr(&rf),
                jo(vec![
                    ("retries", Value::Num(2.0)),
                    ("minDelay", Value::Num(1.0)),
                    ("jitter", Value::Bool(false)),
                    ("sleep", clock.sleep_fn()),
                ]),
            ),
        ],
    );
    let res = h.op(opspec("load"));
    assert_eq!(res.result.unwrap().borrow().status, 500, "expected final 500");
}

#[test]
fn feature_retry_keeps_the_last_max_records() {
    if !fh_present(&["retry"]) {
        return;
    }
    for (records, kept, max) in MAX_CASES {
        let (server, _calls) = fh_recorder(Some(Rc::new(move |n, _fd| {
            let status = if n <= records { 503 } else { 200 };
            Ok(fh_response(status, Value::empty_map(), Value::Noval))
        })));
        let f = Rc::new(RefCell::new(RetryFeature::new()));
        let options = with_max(
            max,
            vec![
                ("retries", Value::Num(records as f64)),
                ("minDelay", Value::Num(1.0)),
                ("factor", Value::Num(1.0)),
                ("jitter", Value::Bool(false)),
                ("sleep", FhClock::new().sleep_fn()),
            ],
        );
        let h = fh_make(Some(server), vec![(fr(&f), options)]);
        assert!(h.op(opspec("load")).ok, "expected success after {} retries", records);
        let track = f.borrow().track.clone();
        let t = track.borrow();
        assert_eq!((records, kept), (t.attempts, t.retries.len()));
        let oldest = if 0 < kept { Value::Num(2.0) } else { Value::Noval };
        assert_eq!(oldest, first(&t.retries, "attempt"), "the oldest record went first");
    }
}

#[test]
fn feature_retry_does_not_retry_non_retryable_status() {
    if !fh_present(&["retry"]) {
        return;
    }
    let (server, calls) = fh_recorder(Some(Rc::new(|_n, _fd| {
        Ok(fh_response(404, Value::Noval, Value::Noval))
    })));
    let rf = Rc::new(RefCell::new(RetryFeature::new()));
    let h = fh_make(
        Some(server),
        vec![(
            fr(&rf),
            jo(vec![
                ("retries", Value::Num(3.0)),
                ("minDelay", Value::Num(0.0)),
            ]),
        )],
    );
    h.op(opspec("load"));
    assert_eq!(calls.borrow().len(), 1, "expected 1 call");
}

#[test]
fn feature_retry_retries_transport_error_then_returns_it() {
    if !fh_present(&["retry"]) {
        return;
    }
    let clock = FhClock::new();
    let n = Rc::new(RefCell::new(0));
    let nc = n.clone();
    let server: RUSTCRATE::FetcherFn = Rc::new(move |ctx: &Rc<Context>, _u, _f| {
        *nc.borrow_mut() += 1;
        Err(ctx.make_error("boom", "boom"))
    });
    let rf = Rc::new(RefCell::new(RetryFeature::new()));
    let h = fh_make(
        Some(server),
        vec![(
            fr(&rf),
            jo(vec![
                ("retries", Value::Num(2.0)),
                ("minDelay", Value::Num(1.0)),
                ("jitter", Value::Bool(false)),
                ("sleep", clock.sleep_fn()),
            ]),
        )],
    );
    let res = h.op(opspec("load"));
    assert!(!res.ok, "expected failure");
    assert_eq!(*n.borrow(), 3, "expected 3 attempts");
}

#[test]
fn feature_retry_a_fingerprint_that_is_none_is_refused_once() {
    if !fh_present(&["retry"]) {
        return;
    }
    let clock = FhClock::new();
    let retry = jo(vec![("active", Value::Bool(true)), ("sleep", clock.sleep_fn())]);
    let client = RUSTCRATE::ProjectNameSDK::new(at_path(&jo(vec![
        ("base", Value::str("https://127.0.0.1:1")),
        ("auth", jo(vec![("active", Value::Bool(false))])),
        ("tls", jo(vec![("fingerprint", Value::str("none"))])),
        ("feature", jo(vec![("retry", retry)])),
    ])))
    .expect("the client");
    let ctx = client.get_root_ctx();
    let fetchdef = jo(vec![("method", Value::str("GET")), ("headers", Value::empty_map())]);
    let err = client.get_utility().fetch(&ctx, "https://127.0.0.1:1/w", &fetchdef).err();
    assert_eq!(err.map(|e| e.code), Some("fetch_tls".to_string()));
    assert_eq!(clock.t(), 0);
}

#[test]
fn feature_retry_a_refusal_of_the_sdks_own_is_not_repeated_a_failure_is() {
    if !fh_present(&["retry"]) {
        return;
    }
    let once = (1, 0, 0);
    let thrice = (3, 2, 3);
    for (code, want) in [
        ("fetch_getonly_block", once),
        ("fetch_tls", once),
        ("hmac_secret", once),
        ("request_aborted", once),
        ("timeout", thrice),
        ("netsim_conn", thrice),
        ("custom", thrice),
    ] {
        let clock = FhClock::new();
        let n = Rc::new(RefCell::new(0));
        let nc = n.clone();
        let server: RUSTCRATE::FetcherFn = Rc::new(move |ctx: &Rc<Context>, _u, _f| {
            *nc.borrow_mut() += 1;
            Err(ctx.make_error(code, "no answer"))
        });
        let rf = Rc::new(RefCell::new(RetryFeature::new()));
        let h = fh_make(
            Some(server),
            vec![(
                fr(&rf),
                jo(vec![
                    ("retries", Value::Num(2.0)),
                    ("minDelay", Value::Num(1.0)),
                    ("jitter", Value::Bool(false)),
                    ("sleep", clock.sleep_fn()),
                ]),
            )],
        );
        assert!(!h.op(opspec("load")).ok, "{}: expected failure", code);
        let track = rf.borrow().track.clone();
        let records = track.borrow().retries.len();
        assert_eq!(want, (*n.borrow(), records, clock.t()), "{}: sent, records, ms", code);
    }
}

#[test]
fn feature_retry_record_masks_a_secret_its_error_quotes() {
    if !fh_present(&["retry"]) {
        return;
    }
    let server: RUSTCRATE::FetcherFn = Rc::new(|ctx: &Rc<Context>, url: &str, _f: &Value| {
        Err(ctx.make_error("boom", &format!("no answer from {}?key={}", url, AK_SECRET)))
    });
    let rf = Rc::new(RefCell::new(RetryFeature::new()));
    let h = fh_make(
        Some(server),
        vec![(
            fr(&rf),
            jo(vec![("retries", Value::Num(1.0)), ("minDelay", Value::Num(0.0))]),
        )],
    );
    h.utility.clean_add(&h.rootctx, AK_SECRET);
    h.op(opspec("load"));
    let feature = rf.borrow();
    let track = feature.track.borrow();
    let text = vs::stringify(&getp(&track.retries[0], "error"), None, false);
    assert!(text.ends_with("?key=[redacted]"), "{}", text);
}

#[test]
fn feature_retry_retries_nil_transport_result() {
    if !fh_present(&["retry"]) {
        return;
    }
    let n = Rc::new(RefCell::new(0));
    let nc = n.clone();
    let server: RUSTCRATE::FetcherFn = Rc::new(move |_c: &Rc<Context>, _u, _f| {
        *nc.borrow_mut() += 1;
        if *nc.borrow() < 2 {
            Ok(Value::Noval)
        } else {
            Ok(fh_response(
                200,
                jo(vec![("ok", Value::Bool(true))]),
                Value::Noval,
            ))
        }
    });
    let rf = Rc::new(RefCell::new(RetryFeature::new()));
    let h = fh_make(
        Some(server),
        vec![(
            fr(&rf),
            jo(vec![
                ("retries", Value::Num(3.0)),
                ("minDelay", Value::Num(0.0)),
            ]),
        )],
    );
    let res = h.op(opspec("load"));
    assert!(res.ok, "expected success");
    assert_eq!(*n.borrow(), 2, "expected 2 attempts");
}

#[test]
fn feature_retry_honours_server_retry_after() {
    if !fh_present(&["retry", "netsim"]) {
        return;
    }
    let clock = FhClock::new();
    let nf = Rc::new(RefCell::new(NetsimFeature::new()));
    let rf = Rc::new(RefCell::new(RetryFeature::new()));
    let h = fh_make(
        None,
        vec![
            (
                fr(&nf),
                jo(vec![
                    ("rateLimitTimes", Value::Num(1.0)),
                    ("retryAfter", Value::Num(2.0)),
                ]),
            ),
            (
                fr(&rf),
                jo(vec![
                    ("retries", Value::Num(2.0)),
                    ("minDelay", Value::Num(10.0)),
                    ("maxDelay", Value::Num(60000.0)),
                    ("jitter", Value::Bool(false)),
                    ("sleep", clock.sleep_fn()),
                ]),
            ),
        ],
    );
    let res = h.op(opspec("load"));
    assert!(res.ok, "expected success");
    assert_eq!(clock.t(), 2000, "expected 2000ms Retry-After wait");
}

#[test]
fn feature_retry_inactive_does_not_wrap() {
    if !fh_present(&["retry"]) {
        return;
    }
    let (server, calls) = fh_recorder(Some(Rc::new(|_n, _fd| {
        Ok(fh_response(503, Value::Noval, Value::Noval))
    })));
    let rf = Rc::new(RefCell::new(RetryFeature::new()));
    let h = fh_make(
        Some(server),
        vec![(fr(&rf), jo(vec![("active", Value::Bool(false))]))],
    );
    h.op(opspec("load"));
    assert_eq!(calls.borrow().len(), 1, "expected 1 call");
}

// --- timeout ----------------------------------------------------------------

#[test]
fn feature_timeout_slow_request_times_out() {
    if !fh_present(&["timeout"]) {
        return;
    }
    let server: RUSTCRATE::FetcherFn = Rc::new(|_c: &Rc<Context>, _u, _f| {
        std::thread::sleep(std::time::Duration::from_millis(60));
        Ok(fh_response(
            200,
            jo(vec![("ok", Value::Bool(true))]),
            Value::Noval,
        ))
    });
    let f = Rc::new(RefCell::new(TimeoutFeature::new()));
    let h = fh_make(Some(server), vec![(fr(&f), jo(vec![("ms", Value::Num(10.0))]))]);
    let res = h.op(opspec("load"));
    assert_eq!(fh_err_code(&res.err), "timeout", "expected timeout error");
    assert_eq!(f.borrow().track.borrow().count, 1, "expected 1 timeout");
}

#[test]
fn feature_timeout_fast_request_passes() {
    if !fh_present(&["timeout"]) {
        return;
    }
    let f = Rc::new(RefCell::new(TimeoutFeature::new()));
    let h = fh_make(None, vec![(fr(&f), jo(vec![("ms", Value::Num(1000.0))]))]);
    assert!(h.op(opspec("load")).ok, "expected success");
}

#[test]
fn feature_timeout_ms_zero_disables() {
    if !fh_present(&["timeout"]) {
        return;
    }
    let f = Rc::new(RefCell::new(TimeoutFeature::new()));
    let h = fh_make(None, vec![(fr(&f), jo(vec![("ms", Value::Num(0.0))]))]);
    assert!(h.op(opspec("load")).ok, "expected success");
}

#[test]
fn feature_timeout_inactive_does_not_wrap() {
    if !fh_present(&["timeout"]) {
        return;
    }
    let f = Rc::new(RefCell::new(TimeoutFeature::new()));
    let h = fh_make(None, vec![(fr(&f), jo(vec![("active", Value::Bool(false))]))]);
    assert!(h.op(opspec("load")).ok, "expected success");
}

#[test]
fn feature_timeout_a_deadline_ends_the_retry_beneath_it() {
    if !fh_present(&["timeout", "retry"]) {
        return;
    }
    let asked = Rc::new(Cell::new(0));
    let count = asked.clone();
    // Waits for its signal, and not for ever, and fails.
    let server: RUSTCRATE::FetcherFn = Rc::new(move |_c: &Rc<Context>, _u, fetchdef| {
        count.set(count.get() + 1);
        let signal = getp(fetchdef, "signal");
        let began = std::time::Instant::now();
        while !cancelled(&signal) && began.elapsed().as_secs() < 5 {
            std::thread::sleep(std::time::Duration::from_millis(5));
        }
        Err(RUSTCRATE::ProjectNameError::new("fetch_transport", "the request was ended"))
    });
    let h = fh_make(
        Some(server),
        vec![
            (fr(&Rc::new(RefCell::new(RetryFeature::new()))), jo(vec![("minDelay", Value::Num(1.0))])),
            (fr(&Rc::new(RefCell::new(TimeoutFeature::new()))), jo(vec![("ms", Value::Num(30.0))])),
        ],
    );
    let res = h.op(opspec("load"));
    assert_eq!(fh_err_code(&res.err), "timeout", "expected timeout error");
    assert_eq!(asked.get(), 1, "requests");
}

// --- ratelimit ----------------------------------------------------------------

#[test]
fn feature_ratelimit_throttles_once_burst_spent() {
    if !fh_present(&["ratelimit"]) {
        return;
    }
    let clock = FhClock::new();
    let f = Rc::new(RefCell::new(RatelimitFeature::new()));
    let h = fh_make(
        None,
        vec![(
            fr(&f),
            jo(vec![
                ("rate", Value::Num(1.0)),
                ("burst", Value::Num(2.0)),
                ("now", clock.now_fn()),
                ("sleep", clock.sleep_fn()),
            ]),
        )],
    );
    h.op(opspec("load"));
    h.op(opspec("load"));
    h.op(opspec("load"));
    assert_eq!(f.borrow().track.borrow().throttled, 1, "expected 1 throttle");
    assert!(clock.t() > 0, "expected the clock to advance while throttled");
}

#[test]
fn feature_ratelimit_burst_defaults_to_rate_and_refills() {
    if !fh_present(&["ratelimit"]) {
        return;
    }
    let clock = FhClock::new();
    let f = Rc::new(RefCell::new(RatelimitFeature::new()));
    let h = fh_make(
        None,
        vec![(
            fr(&f),
            jo(vec![
                ("rate", Value::Num(2.0)),
                ("now", clock.now_fn()),
                ("sleep", clock.sleep_fn()),
            ]),
        )],
    );
    h.op(opspec("load"));
    h.op(opspec("load"));
    clock.advance(1000); // refill
    h.op(opspec("load"));
    assert_eq!(
        f.borrow().track.borrow().throttled,
        0,
        "expected no throttling after refill"
    );
}

#[test]
fn feature_ratelimit_inactive_does_not_wrap() {
    if !fh_present(&["ratelimit"]) {
        return;
    }
    let f = Rc::new(RefCell::new(RatelimitFeature::new()));
    let h = fh_make(None, vec![(fr(&f), jo(vec![("active", Value::Bool(false))]))]);
    assert!(h.op(opspec("load")).ok, "expected success");
    assert_eq!(f.borrow().track.borrow().throttled, 0);
}

// --- cancel -------------------------------------------------------------------

// A signal that another thread cancels soon after the call starts ends each
// wait at once, and the call fails as request_aborted.
fn cancelling() -> Value {
    let flag = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
    let setter = flag.clone();
    std::thread::spawn(move || {
        std::thread::sleep(std::time::Duration::from_millis(50));
        setter.store(true, std::sync::atomic::Ordering::SeqCst);
    });
    jo(vec![(
        "signal",
        vfn(move |_| Value::Bool(flag.load(std::sync::atomic::Ordering::SeqCst))),
    )])
}

fn assert_aborted(res: &FhOpResult, started: std::time::Instant) {
    assert!(!res.ok, "a cancelled call succeeded");
    assert_eq!(fh_err_code(&res.err), "request_aborted");
    assert!(started.elapsed().as_millis() < 5000, "settled after {:?}", started.elapsed());
}

fn cancelled_op() -> FhOpSpec {
    FhOpSpec {
        op: "load".to_string(),
        ctrl: cancelling(),
        ..Default::default()
    }
}

#[test]
fn feature_cancel_ends_the_retry_backoff() {
    if !fh_present(&["retry"]) {
        return;
    }
    let (server, calls) = fh_recorder(Some(Rc::new(|_n, _fd| {
        Ok(fh_response(503, Value::Noval, Value::Noval))
    })));
    let rf = Rc::new(RefCell::new(RetryFeature::new()));
    let h = fh_make(
        Some(server),
        vec![(
            fr(&rf),
            jo(vec![
                ("retries", Value::Num(3.0)),
                ("minDelay", Value::Num(20000.0)),
                ("maxDelay", Value::Num(20000.0)),
                ("jitter", Value::Bool(false)),
            ]),
        )],
    );
    let started = std::time::Instant::now();
    assert_aborted(&h.op(cancelled_op()), started);
    assert_eq!(calls.borrow().len(), 1, "expected 1 call");
}

#[test]
fn feature_cancel_ends_the_netsim_latency() {
    if !fh_present(&["netsim"]) {
        return;
    }
    let nf = Rc::new(RefCell::new(NetsimFeature::new()));
    let h = fh_make(None, vec![(fr(&nf), jo(vec![("latency", Value::Num(20000.0))]))]);
    let started = std::time::Instant::now();
    assert_aborted(&h.op(cancelled_op()), started);
}

#[test]
fn feature_cancel_ends_the_ratelimit_wait() {
    if !fh_present(&["ratelimit"]) {
        return;
    }
    let rf = Rc::new(RefCell::new(RatelimitFeature::new()));
    let h = fh_make(
        None,
        vec![(fr(&rf), jo(vec![("rate", Value::Num(0.05)), ("burst", Value::Num(1.0))]))],
    );
    assert!(h.op(opspec("load")).ok, "the first call has a token");
    let started = std::time::Instant::now();
    assert_aborted(&h.op(cancelled_op()), started);
}

// --- cache --------------------------------------------------------------------

#[test]
fn feature_cache_serves_repeated_read_from_cache() {
    if !fh_present(&["cache"]) {
        return;
    }
    let (server, calls) = fh_recorder(None);
    let f = Rc::new(RefCell::new(CacheFeature::new()));
    let h = fh_make(Some(server), vec![(fr(&f), jo(vec![("ttl", Value::Num(10000.0))]))]);
    let a = h.op(FhOpSpec {
        op: "load".to_string(),
        path: "/w/1".to_string(),
        ..Default::default()
    });
    let b = h.op(FhOpSpec {
        op: "load".to_string(),
        path: "/w/1".to_string(),
        ..Default::default()
    });
    assert_eq!(calls.borrow().len(), 1, "expected 1 network call");
    assert_eq!(
        json_normalize(&a.data),
        json_normalize(&b.data),
        "expected identical cached data"
    );
    assert_eq!(f.borrow().track.borrow().hit, 1, "expected 1 hit");
}

#[test]
fn feature_cache_does_not_cache_non_get() {
    if !fh_present(&["cache"]) {
        return;
    }
    let (server, calls) = fh_recorder(None);
    let f = Rc::new(RefCell::new(CacheFeature::new()));
    let h = fh_make(Some(server), vec![(fr(&f), Value::Noval)]);
    h.op(FhOpSpec {
        op: "create".to_string(),
        path: "/w".to_string(),
        ..Default::default()
    });
    h.op(FhOpSpec {
        op: "create".to_string(),
        path: "/w".to_string(),
        ..Default::default()
    });
    assert_eq!(calls.borrow().len(), 2, "expected 2 calls");
}

#[test]
fn feature_cache_does_not_cache_non_2xx() {
    if !fh_present(&["cache"]) {
        return;
    }
    let (server, calls) = fh_recorder(Some(Rc::new(|_n, _fd| {
        Ok(fh_response(500, Value::Noval, Value::Noval))
    })));
    let f = Rc::new(RefCell::new(CacheFeature::new()));
    let h = fh_make(Some(server), vec![(fr(&f), Value::Noval)]);
    h.op(FhOpSpec {
        op: "load".to_string(),
        path: "/w".to_string(),
        ..Default::default()
    });
    h.op(FhOpSpec {
        op: "load".to_string(),
        path: "/w".to_string(),
        ..Default::default()
    });
    assert_eq!(calls.borrow().len(), 2, "expected 2 calls");
    assert_eq!(f.borrow().track.borrow().bypass, 2, "expected 2 bypasses");
}

fn fh_cache_read(h: &FhHarness, path: &str) -> FhOpResult {
    h.op(FhOpSpec {
        op: "load".to_string(),
        path: path.to_string(),
        ..Default::default()
    })
}

fn compact(v: &Value) -> String {
    vs::jsonify(v, Some(&vs::JsonFlags { indent: 0, offset: 0 }))
}

// Changes an answer where a later one would show it: at its top and below it.
fn fh_change(data: &Value) {
    if let Value::List(list) = getp(data, "list") {
        setp(&list.borrow()[1], "deep", Value::str("changed"));
    }
    setp(data, "id", Value::str("changed"));
}

#[test]
fn feature_cache_each_answer_has_a_body_of_its_own() {
    if !fh_present(&["cache"]) {
        return;
    }
    let text = concat!(
        r#"{"id":"w1","list":[1,{"deep":true}],"whole":3,"part":1.5,"#,
        r#""none":null,"empty":[],"bare":{}}"#
    );
    let (server, calls) = fh_recorder(Some(Rc::new(move |_n, _fd| Ok(fh_texted(text, Value::Noval)))));
    let f = Rc::new(RefCell::new(CacheFeature::new()));
    let h = fh_make(Some(server), vec![(fr(&f), jo(vec![("ttl", Value::Num(10000.0))]))]);
    let miss = fh_cache_read(&h, "/w/1");
    let hit = fh_cache_read(&h, "/w/1");
    for answer in [&miss, &hit] {
        assert_eq!(text, compact(&answer.data));
        fh_change(&answer.data);
        assert_eq!(
            text,
            compact(&fh_cache_read(&h, "/w/1").data),
            "a change to one answer reached a later one"
        );
    }
    assert_eq!(1, calls.borrow().len());
    let body = hit.ctx.response.borrow().as_ref().map(|res| res.borrow().body.clone());
    assert_eq!(Some(Value::str(text)), body);
    // An entry counts the values it holds beside its text.
    assert_eq!(text.len(), f.borrow().track.borrow().size);
}

#[test]
fn feature_cache_a_byte_order_mark_stays_in_the_text_alone() {
    if !fh_present(&["cache"]) {
        return;
    }
    let text = "\u{FEFF}{\"id\":\"w1\"}";
    let (server, calls) = fh_recorder(Some(Rc::new(move |_n, _fd| {
        let res = fh_texted(r#"{"id":"w1"}"#, Value::Noval);
        setp(&res, "body", Value::str(text));
        Ok(res)
    })));
    let f = Rc::new(RefCell::new(CacheFeature::new()));
    let h = fh_make(Some(server), vec![(fr(&f), jo(vec![("ttl", Value::Num(10000.0))]))]);
    for _ in 0..2 {
        let answer = fh_cache_read(&h, "/w/1");
        assert_eq!(r#"{"id":"w1"}"#, compact(&answer.data));
        let body = answer.ctx.response.borrow().as_ref().map(|res| res.borrow().body.clone());
        assert_eq!(Some(Value::str(text)), body);
    }
    assert_eq!(1, calls.borrow().len());
    assert_eq!(text.len(), f.borrow().track.borrow().size);
}

// Text has no infinite number: read from it, this one would be null.
#[test]
fn feature_cache_values_come_back_as_the_transport_gave_them() {
    if !fh_present(&["cache"]) {
        return;
    }
    let made = || {
        jo(vec![
            ("id", Value::str("w1")),
            ("moons", Value::Num(f64::INFINITY)),
            ("list", ja(vec![Value::Num(1.0), jo(vec![("deep", Value::Bool(true))])])),
        ])
    };
    for text in ["not-used", r#"{"id":"w1","moons":null,"list":[1,{"deep":true}]}"#] {
        let seed = made();
        let sent = seed.clone();
        let (server, calls) = fh_recorder(Some(Rc::new(move |_n, _fd| {
            let res = fh_response(200, sent.clone(), Value::Noval);
            setp(&res, "body", Value::str(text));
            Ok(res)
        })));
        let f = Rc::new(RefCell::new(CacheFeature::new()));
        let h = fh_make(Some(server), vec![(fr(&f), jo(vec![("ttl", Value::Num(10000.0))]))]);
        for n in 0..2 {
            let seen = fh_cache_read(&h, "/w/1").data;
            assert_eq!(made(), seen, "answer {}", n);
            fh_change(&seen);
            assert_eq!(made(), seed, "a change reached the transport's own value");
        }
        setp(&seed, "id", Value::str("theirs"));
        assert_eq!(made(), fh_cache_read(&h, "/w/1").data);
        assert_eq!(1, calls.borrow().len());
    }
}

#[test]
fn feature_cache_keeps_what_a_wrapper_beneath_it_changed() {
    if !fh_present(&["cache"]) {
        return;
    }
    let ours = || jo(vec![("id", Value::str("w1")), ("name", Value::str("ours"))]);
    let changes: [(&str, fn(&Value)); 3] = [
        ("in place", |res| setp(&call_json(&getp(res, "json")), "name", Value::str("ours"))),
        ("its own json", |res| {
            let data = jo(vec![("id", Value::str("w1")), ("name", Value::str("ours"))]);
            setp(res, "json", vfn(move |_| data.clone()));
        }),
        ("in place, once read", |res| {
            let read = getp(res, "json");
            setp(res, "json", vfn(move |_| {
                let data = call_json(&read);
                setp(&data, "name", Value::str("ours"));
                data
            }));
        }),
    ];
    for (how, change) in changes {
        let (server, calls) = fh_recorder(Some(Rc::new(move |_n, _fd| {
            let res = fh_texted(r#"{"id":"w1","name":"theirs"}"#, Value::Noval);
            change(&res);
            Ok(res)
        })));
        let f = Rc::new(RefCell::new(CacheFeature::new()));
        let h = fh_make(Some(server), vec![(fr(&f), jo(vec![("ttl", Value::Num(10000.0))]))]);
        for n in 0..2 {
            assert_eq!(ours(), fh_cache_read(&h, "/w/1").data, "{}: answer {}", how, n);
        }
        assert_eq!(1, calls.borrow().len(), "{}", how);
    }
}

// The text is no JSON, so that a reading of it shows.
#[test]
fn feature_cache_a_miss_takes_the_value_the_transport_read_and_reads_no_text() {
    if !fh_present(&["cache"]) {
        return;
    }
    let value = jo(vec![("id", Value::str("w1"))]);
    let given = value.clone();
    let (server, _calls) = fh_recorder(Some(Rc::new(move |_n, _fd| {
        let res = fh_response(200, Value::Noval, Value::Noval);
        set_text(&res, "unread".to_string(), given.clone());
        Ok(res)
    })));
    let f = Rc::new(RefCell::new(CacheFeature::new()));
    let h = fh_make(Some(server), vec![(fr(&f), jo(vec![("ttl", Value::Num(10000.0))]))]);
    match (&value, &fh_cache_read(&h, "/w/1").data) {
        (Value::Map(read), Value::Map(seen)) => assert!(Rc::ptr_eq(read, seen), "the value was copied"),
        (_, seen) => panic!("no value: {:?}", seen),
    }
    assert_eq!("unread".len(), f.borrow().track.borrow().size);
}

#[test]
fn feature_cache_hands_on_unread_what_it_will_not_store() {
    if !fh_present(&["cache"]) {
        return;
    }
    let over = "x".repeat(99);
    let no_store = jo(vec![("cache-control", Value::str("no-store"))]);
    let cases = [
        ("a text over the bound", fh_texted(&format!("\"{}\"", over), Value::Noval), 0),
        ("no lifetime", fh_texted("\"x\"", no_store), 0),
        // How long values are shows only once they are read.
        ("values over the bound", fh_response(200, Value::str(over), Value::Noval), 1),
    ];
    for (what, res, reads) in cases {
        let want = call_json(&getp(&res, "json"));
        let seen = Rc::new(RefCell::new(0));
        let (count, data) = (seen.clone(), want.clone());
        setp(
            &res,
            "json",
            vfn(move |_| {
                *count.borrow_mut() += 1;
                data.clone()
            }),
        );
        let f = Rc::new(RefCell::new(CacheFeature::new()));
        let options = jo(vec![
            ("ttl", Value::Num(10000.0)),
            ("size", jo(vec![("max", Value::Num(100.0))])),
        ]);
        let h = fh_make(Some(Rc::new(move |_ctx, _url, _fd| Ok(res.clone()))), vec![(fr(&f), options)]);
        let fetch = h.utility.fetcher.borrow().clone();
        let get = jo(vec![("method", Value::str("GET"))]);
        let out = match fetch(&h.rootctx, "http://api.test/w/1", &get) {
            Ok(out) => out,
            Err(err) => panic!("{}: {}", what, err.msg),
        };
        assert_eq!(reads, *seen.borrow(), "times the json was read: {}", what);
        assert_eq!(want, call_json(&getp(&out, "json")), "{}", what);
        let track = f.borrow().track.clone();
        assert_eq!((1, 0), (track.borrow().bypass, track.borrow().size), "{}", what);
    }
}

#[test]
fn feature_cache_asks_each_time_for_an_answer_that_hands_out_a_link() {
    if !fh_present(&["cache"]) {
        return;
    }
    let (server, calls) = fh_recorder(Some(Rc::new(|n, _fd| {
        Ok(fh_texted(&format!(r#"{{"url":"https://files.example.test/e1?sig={}"}}"#, n), Value::Noval))
    })));
    let f = Rc::new(RefCell::new(CacheFeature::new()));
    let h = fh_make(Some(server), vec![(fr(&f), Value::Noval)]);
    let load = |point: Value| {
        let (op, path) = ("load".to_string(), "/episode/e1/audio-link".to_string());
        get_str(&h.op(FhOpSpec { op, path, point, ..Default::default() }).data, "url").unwrap_or_default()
    };
    let link = [("url", "url"), ("slot", "audio"), ("dir", "read")];
    let link = jo(link.map(|(key, val)| (key, Value::str(val))).to_vec());
    let linked = jo(vec![("links", ja(vec![link]))]);
    assert_eq!("https://files.example.test/e1?sig=1", load(linked.clone()));
    assert_eq!("https://files.example.test/e1?sig=2", load(linked), "a stored link was handed out");
    let track = f.borrow().track.clone();
    assert_eq!((2, 0), (track.borrow().bypass, track.borrow().size));

    // Another point's answer is stored as before.
    assert_eq!(load(Value::empty_map()), load(Value::empty_map()));
    assert_eq!(3, calls.borrow().len());
}

#[test]
fn feature_cache_a_max_of_zero_or_below_stores_nothing() {
    if !fh_present(&["cache"]) {
        return;
    }
    for max in [0.0, -1.0] {
        let (server, _calls) = fh_recorder(Some(Rc::new(|n, _fd| {
            Ok(fh_texted(&format!("\"{}\"", n), Value::Noval))
        })));
        let f = Rc::new(RefCell::new(CacheFeature::new()));
        let options = jo(vec![("max", Value::Num(max))]);
        let h = fh_make(Some(server), vec![(fr(&f), options)]);
        for read in ["1", "2"] {
            assert_eq!(Value::str(read), h.op(opspec("load")).data, "max {}", max);
        }
        let track = f.borrow().track.clone();
        let t = track.borrow();
        assert_eq!((0, 0, 2, 0), (t.hit, t.miss, t.bypass, t.size), "max {}", max);
    }
}

#[test]
fn feature_cache_bounds_the_text_of_the_store() {
    if !fh_present(&["cache"]) {
        return;
    }
    let size_of = |path: &str| match path {
        "/large" => 90,
        "/over" => 101,
        _ => 40,
    };
    let calls = Rc::new(RefCell::new(0));
    let count = calls.clone();
    let server: RUSTCRATE::FetcherFn = Rc::new(move |_ctx, url, _fd| {
        *count.borrow_mut() += 1;
        let size: usize = size_of(url.trim_start_matches("http://api.test"));
        Ok(fh_texted(&format!("\"{}\"", "x".repeat(size - 2)), Value::Noval))
    });
    let f = Rc::new(RefCell::new(CacheFeature::new()));
    let options = jo(vec![
        ("ttl", Value::Num(10000.0)),
        ("size", jo(vec![("max", Value::Num(100.0))])),
    ]);
    let h = fh_make(Some(server), vec![(fr(&f), options)]);
    let steps = [
        ("/a", 1, 40),
        ("/b", 2, 80),
        // The oldest goes, and the two newest stay.
        ("/c", 3, 80),
        ("/b", 3, 80),
        ("/c", 3, 80),
        // Longer than the bound by itself: handed on whole, and nothing goes.
        ("/over", 4, 80),
        ("/b", 4, 80),
        ("/large", 5, 90),
        ("/large", 5, 90),
        ("/b", 6, 40),
    ];
    let track = f.borrow().track.clone();
    for (n, (path, wanted, total)) in steps.into_iter().enumerate() {
        let data = fh_cache_read(&h, path).data;
        assert_eq!(size_of(path), compact(&data).len(), "read {}", n);
        assert_eq!(
            (wanted, total),
            (*calls.borrow(), track.borrow().size),
            "calls and total after read {}, {}",
            n,
            path
        );
    }
    assert_eq!(1, track.borrow().bypass);
}

#[test]
fn feature_cache_an_entry_gives_its_text_back() {
    if !fh_present(&["cache"]) {
        return;
    }
    let clock = FhClock::new();
    let (server, _calls) = fh_recorder(Some(Rc::new(|n, _fd| {
        Ok(match n {
            9 => fh_response(500, Value::Noval, Value::Noval),
            _ => fh_texted(&format!("\"{}\"", n), Value::Noval),
        })
    })));
    let f = Rc::new(RefCell::new(CacheFeature::new()));
    let options = jo(vec![
        ("ttl", Value::Num(10000.0)),
        ("max", Value::Num(2.0)),
        ("now", clock.now_fn()),
    ]);
    let h = fh_make(Some(server), vec![(fr(&f), options)]);
    let steps = [
        ("load", "/a", 0, 3),
        ("load", "/a", 20000, 3), // replaces the expired one
        ("load", "/b", 0, 6),
        ("load", "/c", 0, 6), // evicts /a
        ("update", "/b", 0, 3),
        ("update", "/c", 0, 0),
        ("load", "/d", 0, 3),
        ("load", "/e", 20000, 6),
        ("load", "/d", 0, 3), // expired, and the read then failed
    ];
    for (op, path, wait, total) in steps {
        clock.advance(wait);
        h.op(FhOpSpec {
            op: op.to_string(),
            path: path.to_string(),
            ..Default::default()
        });
        assert_eq!(total, f.borrow().track.borrow().size, "{} {}", op, path);
    }
}

#[test]
fn feature_cache_passes_a_body_of_another_type_than_json_by_unread() {
    if !fh_present(&["cache"]) {
        return;
    }
    let sent: Rc<RefCell<Vec<Value>>> = Rc::new(RefCell::new(Vec::new()));
    let keep = sent.clone();
    let (server, calls) = fh_recorder(Some(Rc::new(move |_n, _fd| {
        let res = fh_response(
            200,
            Value::Noval,
            jo(vec![("content-type", Value::str("audio/wav"))]),
        );
        keep.borrow_mut().push(res.clone());
        Ok(res)
    })));
    let f = Rc::new(RefCell::new(CacheFeature::new()));
    let h = fh_make(Some(server), vec![(fr(&f), Value::Noval)]);
    let read = || {
        h.op(FhOpSpec {
            op: "load".to_string(),
            path: "/w/1/audio".to_string(),
            ..Default::default()
        })
    };
    let handed = |r: &FhOpResult| {
        r.ctx.response.borrow().as_ref().map(|res| res.borrow().headers.clone())
    };
    let a = read();
    let b = read();
    assert_eq!(calls.borrow().len(), 2, "the body was stored");
    // The transport's own response shares its headers map; a rebuilt copy does not.
    let same = |got: Option<Value>, i: usize| match (got, getp(&sent.borrow()[i], "headers")) {
        (Some(Value::Map(x)), Value::Map(y)) => Rc::ptr_eq(&x, &y),
        _ => false,
    };
    assert!(same(handed(&a), 0), "the cache handed on a copy it had read");
    assert!(same(handed(&b), 1), "the cache handed on a copy it had read");
    assert_eq!(f.borrow().track.borrow().bypass, 2, "expected 2 bypasses");
}

#[test]
fn feature_cache_refetches_after_ttl() {
    if !fh_present(&["cache"]) {
        return;
    }
    let clock = FhClock::new();
    let (server, calls) = fh_recorder(None);
    let f = Rc::new(RefCell::new(CacheFeature::new()));
    let h = fh_make(
        Some(server),
        vec![(
            fr(&f),
            jo(vec![("ttl", Value::Num(1000.0)), ("now", clock.now_fn())]),
        )],
    );
    h.op(FhOpSpec {
        op: "load".to_string(),
        path: "/w".to_string(),
        ..Default::default()
    });
    clock.advance(1500);
    h.op(FhOpSpec {
        op: "load".to_string(),
        path: "/w".to_string(),
        ..Default::default()
    });
    assert_eq!(calls.borrow().len(), 2, "expected 2 calls after ttl expiry");
}

#[test]
fn feature_cache_evicts_oldest_past_max() {
    if !fh_present(&["cache"]) {
        return;
    }
    let (server, calls) = fh_recorder(None);
    let f = Rc::new(RefCell::new(CacheFeature::new()));
    let h = fh_make(
        Some(server),
        vec![(
            fr(&f),
            jo(vec![("ttl", Value::Num(10000.0)), ("max", Value::Num(1.0))]),
        )],
    );
    h.op(FhOpSpec {
        op: "load".to_string(),
        path: "/a".to_string(),
        ..Default::default()
    });
    h.op(FhOpSpec {
        op: "load".to_string(),
        path: "/b".to_string(),
        ..Default::default()
    }); // evicts /a
    h.op(FhOpSpec {
        op: "load".to_string(),
        path: "/a".to_string(),
        ..Default::default()
    }); // miss again
    assert_eq!(calls.borrow().len(), 3, "expected 3 calls");
}

#[test]
fn feature_cache_inactive_does_not_wrap() {
    if !fh_present(&["cache"]) {
        return;
    }
    let (server, calls) = fh_recorder(None);
    let f = Rc::new(RefCell::new(CacheFeature::new()));
    let h = fh_make(
        Some(server),
        vec![(fr(&f), jo(vec![("active", Value::Bool(false))]))],
    );
    h.op(FhOpSpec {
        op: "load".to_string(),
        path: "/x".to_string(),
        ..Default::default()
    });
    h.op(FhOpSpec {
        op: "load".to_string(),
        path: "/x".to_string(),
        ..Default::default()
    });
    assert_eq!(calls.borrow().len(), 2, "expected 2 calls");
}

fn fh_cache_load(h: &FhHarness, path: &str, headers: Value) {
    h.op(FhOpSpec {
        op: "load".to_string(),
        path: path.to_string(),
        headers,
        ..Default::default()
    });
}

#[test]
fn feature_cache_keys_on_request_headers() {
    if !fh_present(&["cache"]) {
        return;
    }
    let (server, calls) = fh_recorder(None);
    let f = Rc::new(RefCell::new(CacheFeature::new()));
    let h = fh_make(Some(server), vec![(fr(&f), jo(vec![("ttl", Value::Num(10000.0))]))]);
    fh_cache_load(&h, "/w/1", jo(vec![("x-tenant", Value::str("tenant-a"))]));
    fh_cache_load(&h, "/w/1", jo(vec![("X-Tenant", Value::str("tenant-b"))]));
    assert_eq!(calls.borrow().len(), 2, "a second tenant was served the first tenant's entry");
    fh_cache_load(&h, "/w/1", jo(vec![("x-tenant", Value::str("tenant-b"))]));
    assert_eq!(calls.borrow().len(), 2, "the same headers did not share an entry");
}

#[test]
fn feature_cache_keeps_a_header_written_anew_for_each_call_out_of_the_key() {
    if !fh_present(&["cache", "clienttrack", "telemetry"]) {
        return;
    }
    // Each writer, under names of its own as well, and a header of the caller's.
    let tracker = || fr(&Rc::new(RefCell::new(ClienttrackFeature::new())));
    let tracer = || fr(&Rc::new(RefCell::new(TelemetryFeature::new())));
    let cases = vec![
        (tracker(), jo(vec![]), "X-Client-Id"),
        (tracker(), jo(vec![("request", Value::str("X-Call"))]), "X-Request-Id"),
        (tracer(), jo(vec![]), "X-Mine"),
        (
            tracer(),
            jo(vec![
                ("trace", Value::str("X-A")),
                ("span", Value::str("X-B")),
                ("parent", Value::str("X-C")),
            ]),
            "traceparent",
        ),
    ];
    for (writer, names, own) in cases {
        let (server, calls) = fh_recorder(None);
        let cache = Rc::new(RefCell::new(CacheFeature::new()));
        let h = fh_make(
            Some(server),
            vec![
                (fr(&cache), jo(vec![("ttl", Value::Num(10000.0))])),
                (writer, jo(vec![("headers", names)])),
            ],
        );
        let mut sent = Vec::new();
        for mine in [None, None, Some("a"), Some("b"), Some("b")] {
            let headers = mine.map_or(jo(vec![]), |v| jo(vec![(own, Value::str(v))]));
            fh_cache_load(&h, "/w/1", headers);
            sent.push(calls.borrow().len());
        }
        assert_eq!(sent, [1, 1, 2, 3, 3], "beside {}", own);
    }
}

#[test]
fn feature_cache_idempotency_keys_keep_two_equal_writes_apart() {
    if !fh_present(&["cache", "idempotency"]) {
        return;
    }
    let (server, calls) = fh_recorder(None);
    let cache = Rc::new(RefCell::new(CacheFeature::new()));
    let keys = Rc::new(RefCell::new(IdempotencyFeature::new()));
    let methods = Value::list(vec![Value::str("GET"), Value::str("POST")]);
    let h = fh_make(
        Some(server),
        vec![(fr(&cache), jo(vec![("methods", methods)])), (fr(&keys), Value::Noval)],
    );
    for _ in 0..2 {
        h.op(FhOpSpec { op: "create".to_string(), path: "/w".to_string(), ..Default::default() });
    }
    assert_eq!(calls.borrow().len(), 2, "the second write was served from the cache");
}

#[test]
fn feature_cache_a_write_drops_its_collection() {
    if !fh_present(&["cache"]) {
        return;
    }
    let (server, calls) = fh_recorder(None);
    let f = Rc::new(RefCell::new(CacheFeature::new()));
    let h = fh_make(Some(server), vec![(fr(&f), jo(vec![("ttl", Value::Num(10000.0))]))]);
    let paths = ["/w/1", "/w", "/w/1/part", "/other/1", "/w/2"];
    for p in paths {
        fh_cache_load(&h, p, Value::Noval);
    }
    h.op(FhOpSpec {
        op: "update".to_string(),
        method: "PUT".to_string(),
        path: "/w/1".to_string(),
        ..Default::default()
    });
    for p in paths {
        fh_cache_load(&h, p, Value::Noval);
    }
    assert_eq!(calls.borrow().len(), 9, "expected the collection refetched and /other cached");
    assert_eq!(f.borrow().track.borrow().hit, 2, "expected /other served from cache");
}

#[test]
fn feature_cache_control_prevents_storing() {
    if !fh_present(&["cache"]) {
        return;
    }
    for control in ["no-store", "private", "No-Cache", "max-age=60, private"] {
        let (server, calls) = fh_recorder(Some(Rc::new(move |_n, _fd| {
            Ok(fh_response(
                200,
                jo(vec![("ok", Value::Bool(true))]),
                jo(vec![("Cache-Control", Value::str(control))]),
            ))
        })));
        let f = Rc::new(RefCell::new(CacheFeature::new()));
        let h = fh_make(Some(server), vec![(fr(&f), jo(vec![("ttl", Value::Num(10000.0))]))]);
        fh_cache_load(&h, "/w", Value::Noval);
        fh_cache_load(&h, "/w", Value::Noval);
        assert_eq!(calls.borrow().len(), 2, "{} was stored", control);
    }
}

#[test]
fn feature_cache_max_age_caps_the_ttl() {
    if !fh_present(&["cache"]) {
        return;
    }
    let clock = FhClock::new();
    let (server, calls) = fh_recorder(Some(Rc::new(|_n, _fd| {
        Ok(fh_response(
            200,
            jo(vec![("ok", Value::Bool(true))]),
            jo(vec![("cache-control", Value::str("max-age=1"))]),
        ))
    })));
    let f = Rc::new(RefCell::new(CacheFeature::new()));
    let h = fh_make(
        Some(server),
        vec![(
            fr(&f),
            jo(vec![("ttl", Value::Num(10000.0)), ("now", clock.now_fn())]),
        )],
    );
    fh_cache_load(&h, "/w", Value::Noval);
    clock.advance(500);
    fh_cache_load(&h, "/w", Value::Noval);
    assert_eq!(calls.borrow().len(), 1, "expected a hit inside max-age");
    clock.advance(600);
    fh_cache_load(&h, "/w", Value::Noval);
    assert_eq!(calls.borrow().len(), 2, "expected max-age=1 to expire the entry before the ttl");
}

// --- idempotency ----------------------------------------------------------------

#[test]
fn feature_idempotency_adds_key_to_mutating_ops() {
    if !fh_present(&["idempotency"]) {
        return;
    }
    let (server, calls) = fh_recorder(None);
    let f = Rc::new(RefCell::new(IdempotencyFeature::new()));
    let h = fh_make(Some(server), vec![(fr(&f), Value::Noval)]);
    h.op(FhOpSpec {
        op: "create".to_string(),
        path: "/w".to_string(),
        ..Default::default()
    });
    assert!(
        !getp(&rec_headers(&calls, 0), "Idempotency-Key").is_noval(),
        "expected Idempotency-Key header on create"
    );
}

#[test]
fn feature_idempotency_adds_key_by_http_method() {
    if !fh_present(&["idempotency"]) {
        return;
    }
    let (server, calls) = fh_recorder(None);
    let f = Rc::new(RefCell::new(IdempotencyFeature::new()));
    let h = fh_make(Some(server), vec![(fr(&f), Value::Noval)]);
    h.op(FhOpSpec {
        op: "act".to_string(),
        method: "PUT".to_string(),
        path: "/w".to_string(),
        ..Default::default()
    });
    assert!(
        !getp(&rec_headers(&calls, 0), "Idempotency-Key").is_noval(),
        "expected Idempotency-Key header on PUT"
    );
}

#[test]
fn feature_idempotency_leaves_reads_untouched() {
    if !fh_present(&["idempotency"]) {
        return;
    }
    let (server, calls) = fh_recorder(None);
    let f = Rc::new(RefCell::new(IdempotencyFeature::new()));
    let h = fh_make(Some(server), vec![(fr(&f), Value::Noval)]);
    h.op(FhOpSpec {
        op: "load".to_string(),
        path: "/w/1".to_string(),
        ..Default::default()
    });
    assert!(
        getp(&rec_headers(&calls, 0), "Idempotency-Key").is_noval(),
        "expected no Idempotency-Key header on load"
    );
}

#[test]
fn feature_idempotency_preserves_caller_key_custom_header() {
    if !fh_present(&["idempotency"]) {
        return;
    }
    let (server, calls) = fh_recorder(None);
    let f = Rc::new(RefCell::new(IdempotencyFeature::new()));
    let h = fh_make(
        Some(server),
        vec![(fr(&f), jo(vec![("header", Value::str("X-Idem"))]))],
    );
    h.op(FhOpSpec {
        op: "create".to_string(),
        path: "/w".to_string(),
        headers: jo(vec![("X-Idem", Value::str("caller-1"))]),
        ..Default::default()
    });
    assert_eq!(
        getp(&rec_headers(&calls, 0), "X-Idem"),
        Value::str("caller-1"),
        "expected caller key preserved"
    );
}

#[test]
fn feature_idempotency_injected_keygen() {
    if !fh_present(&["idempotency"]) {
        return;
    }
    let (server, calls) = fh_recorder(None);
    let f = Rc::new(RefCell::new(IdempotencyFeature::new()));
    let h = fh_make(
        Some(server),
        vec![(fr(&f), jo(vec![("keygen", vfn(|_v| Value::str("K1")))]))],
    );
    h.op(FhOpSpec {
        op: "create".to_string(),
        path: "/w".to_string(),
        ..Default::default()
    });
    assert_eq!(
        getp(&rec_headers(&calls, 0), "Idempotency-Key"),
        Value::str("K1"),
        "expected injected key"
    );
    assert_eq!(f.borrow().last, "K1");
    assert_eq!(f.borrow().issued, 1);
}

// A generator that carries its state from one draw to the next is given away
// by the draws of one key.
#[test]
fn feature_idempotency_key_draws_do_not_follow_from_each_other() {
    if !fh_present(&["idempotency"]) {
        return;
    }
    let (server, calls) = fh_recorder(None);
    let f = Rc::new(RefCell::new(IdempotencyFeature::new()));
    let h = fh_make(Some(server), vec![(fr(&f), Value::Noval)]);
    h.op(FhOpSpec {
        op: "create".to_string(),
        path: "/w".to_string(),
        ..Default::default()
    });
    let key = f.borrow().last.clone();
    assert_eq!(key.len(), 24, "{}", key);
    assert_eq!(getp(&rec_headers(&calls, 0), "Idempotency-Key"), Value::str(&key));
    let part = |i: usize| u32::from_str_radix(&key[i * 6..i * 6 + 6], 16).unwrap();
    let after = |draw: u32| draw.wrapping_mul(1103515245).wrapping_add(12345) & 0xffffff;
    assert!((0..3).all(|i| part(i + 1) != after(part(i))), "{}", key);
}

#[test]
fn feature_idempotency_inactive_is_noop() {
    if !fh_present(&["idempotency"]) {
        return;
    }
    let (server, calls) = fh_recorder(None);
    let f = Rc::new(RefCell::new(IdempotencyFeature::new()));
    let h = fh_make(
        Some(server),
        vec![(fr(&f), jo(vec![("active", Value::Bool(false))]))],
    );
    h.op(FhOpSpec {
        op: "create".to_string(),
        path: "/w".to_string(),
        ..Default::default()
    });
    assert!(
        getp(&rec_headers(&calls, 0), "Idempotency-Key").is_noval(),
        "inactive idempotency must not add a key"
    );
}

// --- rbac -----------------------------------------------------------------------

#[test]
fn feature_rbac_denies_before_any_call() {
    if !fh_present(&["rbac"]) {
        return;
    }
    let (server, calls) = fh_recorder(None);
    let f = Rc::new(RefCell::new(RbacFeature::new()));
    let h = fh_make(
        Some(server),
        vec![(
            fr(&f),
            jo(vec![
                ("rules", jo(vec![("widget.remove", Value::str("admin"))])),
                ("permissions", Value::empty_list()),
            ]),
        )],
    );
    let res = h.op(FhOpSpec {
        op: "remove".to_string(),
        path: "/w/1".to_string(),
        ..Default::default()
    });
    assert_eq!(fh_err_code(&res.err), "rbac_denied");
    assert_eq!(calls.borrow().len(), 0, "expected no network calls");
    assert_eq!(f.borrow().denied, 1, "expected 1 denial");
}

#[test]
fn feature_rbac_allows_held_permission() {
    if !fh_present(&["rbac"]) {
        return;
    }
    let f = Rc::new(RefCell::new(RbacFeature::new()));
    let h = fh_make(
        None,
        vec![(
            fr(&f),
            jo(vec![
                ("rules", jo(vec![("widget.remove", Value::str("admin"))])),
                ("permissions", ja(vec![Value::str("admin")])),
            ]),
        )],
    );
    let res = h.op(FhOpSpec {
        op: "remove".to_string(),
        path: "/w/1".to_string(),
        ..Default::default()
    });
    assert!(res.ok, "expected allow");
}

#[test]
fn feature_rbac_op_rule_and_wildcard_grant() {
    if !fh_present(&["rbac"]) {
        return;
    }
    let f = Rc::new(RefCell::new(RbacFeature::new()));
    let h = fh_make(
        None,
        vec![(
            fr(&f),
            jo(vec![
                ("rules", jo(vec![("load", Value::str("read"))])),
                ("permissions", ja(vec![Value::str("*")])),
            ]),
        )],
    );
    assert!(h.op(opspec("load")).ok, "expected wildcard grant");
}

#[test]
fn feature_rbac_default_allow_and_deny_true() {
    if !fh_present(&["rbac"]) {
        return;
    }
    let fa = Rc::new(RefCell::new(RbacFeature::new()));
    let allow = fh_make(
        None,
        vec![(fr(&fa), jo(vec![("permissions", Value::empty_list())]))],
    );
    assert!(allow.op(opspec("load")).ok, "expected default allow");

    let fd = Rc::new(RefCell::new(RbacFeature::new()));
    let deny = fh_make(
        None,
        vec![(
            fr(&fd),
            jo(vec![
                ("deny", Value::Bool(true)),
                ("permissions", Value::empty_list()),
            ]),
        )],
    );
    let res = deny.op(opspec("load"));
    assert_eq!(fh_err_code(&res.err), "rbac_denied", "expected default deny");
}

#[test]
fn feature_rbac_inactive_is_noop() {
    if !fh_present(&["rbac"]) {
        return;
    }
    let f = Rc::new(RefCell::new(RbacFeature::new()));
    let h = fh_make(
        None,
        vec![(
            fr(&f),
            jo(vec![
                ("active", Value::Bool(false)),
                ("deny", Value::Bool(true)),
            ]),
        )],
    );
    assert!(h.op(opspec("load")).ok, "inactive rbac must not deny");
}

// --- metrics --------------------------------------------------------------------

#[test]
fn feature_metrics_counts_ok_and_err_per_op() {
    if !fh_present(&["metrics", "netsim"]) {
        return;
    }
    let f = Rc::new(RefCell::new(MetricsFeature::new()));
    let nf = Rc::new(RefCell::new(NetsimFeature::new()));
    let h = fh_make(
        None,
        vec![
            (
                fr(&nf),
                jo(vec![
                    ("failTimes", Value::Num(1.0)),
                    ("failStatus", Value::Num(500.0)),
                ]),
            ),
            (fr(&f), Value::Noval),
        ],
    );
    h.op(opspec("load"));
    h.op(opspec("load"));
    h.op(opspec("list"));
    {
        let fb = f.borrow();
        assert_eq!(
            (fb.total.count, fb.total.ok, fb.total.err),
            (3, 2, 1),
            "expected total 3/2/1"
        );
        let wl = fb.ops.get("widget.load").expect("widget.load bucket");
        assert_eq!(wl.count, 2, "expected widget.load count 2");
    }
}

#[test]
fn feature_metrics_injected_clock() {
    if !fh_present(&["metrics"]) {
        return;
    }
    let clock = FhClock::new();
    let f = Rc::new(RefCell::new(MetricsFeature::new()));
    let h = fh_make(None, vec![(fr(&f), jo(vec![("now", clock.now_fn())]))]);
    h.op(opspec("load"));
    assert_eq!(f.borrow().total.count, 1, "expected 1 recorded op");
    assert_eq!(f.borrow().total.total_ms, 0, "expected 0ms with frozen clock");
}

#[test]
fn feature_metrics_inactive_records_nothing() {
    if !fh_present(&["metrics"]) {
        return;
    }
    let f = Rc::new(RefCell::new(MetricsFeature::new()));
    let h = fh_make(None, vec![(fr(&f), jo(vec![("active", Value::Bool(false))]))]);
    h.op(opspec("load"));
    assert_eq!(f.borrow().total.count, 0, "expected no records");
}

// --- sensitive names ------------------------------------------------------------
// clean masks a value by the name of its field, and an operation or an actor is
// no field: a name holding a sensitive word reaches the sink in full.

#[test]
fn feature_sensitive_names_metrics_sink_gets_the_counters_of_each_such_operation() {
    if !fh_present(&["metrics"]) {
        return;
    }
    let seen: Rc<RefCell<Vec<Value>>> = Rc::new(RefCell::new(Vec::new()));
    let sk = seen.clone();
    let f = Rc::new(RefCell::new(MetricsFeature::new()));
    let sink = vfn(move |m| {
        sk.borrow_mut().push(m.clone());
        Value::Noval
    });
    let h = fh_make(None, vec![(fr(&f), jo(vec![("sink", sink)]))]);
    h.op(FhOpSpec {
        entity: "api_key_scope".to_string(),
        ..opspec("list")
    });
    h.op(FhOpSpec {
        entity: "token".to_string(),
        ..opspec("load")
    });
    let seen = seen.borrow();
    assert_eq!(seen.len(), 2);
    let ops = getp(&seen[1], "ops");
    assert_eq!(getp(&getp(&ops, "api_key_scope.list"), "count"), Value::Num(1.0));
    assert_eq!(getp(&getp(&ops, "token.load"), "count"), Value::Num(1.0));
    assert_eq!(getp(&getp(&seen[1], "total"), "count"), Value::Num(2.0));
}

#[test]
fn feature_sensitive_names_cost_sink_gets_each_such_actor_and_operation() {
    if !fh_present(&["cost"]) {
        return;
    }
    let sunk: Rc<RefCell<Vec<Value>>> = Rc::new(RefCell::new(Vec::new()));
    let sk = sunk.clone();
    let f = Rc::new(RefCell::new(CostFeature::new()));
    let sink = vfn(move |r| {
        sk.borrow_mut().push(r.clone());
        Value::Noval
    });
    let h = fh_make(
        None,
        vec![(fr(&f), jo(vec![("unit", Value::Num(1.0)), ("sink", sink)]))],
    );
    h.op(FhOpSpec {
        entity: "api_key_scope".to_string(),
        ctrl: jo(vec![("actor", Value::str("token-bot"))]),
        ..opspec("list")
    });
    let sunk = sunk.borrow();
    assert_eq!(getp(&sunk[0], "entity"), Value::str("api_key_scope"));
    assert_eq!(getp(&sunk[0], "actor"), Value::str("token-bot"));
    let fb = f.borrow();
    let t = fb.track.borrow();
    let op = t.ops.get("api_key_scope.list").map(|b| (b.calls, b.amount));
    assert_eq!(op, Some((1, 1.0)));
    let actor = t.actors.get("token-bot").map(|b| (b.calls, b.amount));
    assert_eq!(actor, Some((1, 1.0)));
}

// --- telemetry ------------------------------------------------------------------

#[test]
fn feature_telemetry_opens_spans_and_propagates_headers() {
    if !fh_present(&["telemetry"]) {
        return;
    }
    let (server, calls) = fh_recorder(None);
    let exported: Rc<RefCell<Vec<Value>>> = Rc::new(RefCell::new(Vec::new()));
    let ec = exported.clone();
    let f = Rc::new(RefCell::new(TelemetryFeature::new()));
    let h = fh_make(
        Some(server),
        vec![(
            fr(&f),
            jo(vec![(
                "exporter",
                vfn(move |span| {
                    ec.borrow_mut().push(span.clone());
                    Value::Noval
                }),
            )]),
        )],
    );
    let res = h.op(opspec("load"));
    assert!(res.ok, "expected success");
    assert_eq!(f.borrow().spans.len(), 1, "expected 1 span");
    assert_eq!(exported.borrow().len(), 1, "expected 1 export");
    let sent = rec_headers(&calls, 0);
    assert_eq!(
        getp(&sent, "X-Trace-Id"),
        getp(&f.borrow().spans[0], "traceId"),
        "expected propagated trace id"
    );
    let traceparent = get_str(&sent, "traceparent").unwrap_or_default();
    assert!(
        traceparent.starts_with("00-") && traceparent.ends_with("-01"),
        "expected W3C traceparent, got {:?}",
        traceparent
    );
}

#[test]
fn feature_telemetry_records_failed_span() {
    if !fh_present(&["telemetry", "netsim"]) {
        return;
    }
    let f = Rc::new(RefCell::new(TelemetryFeature::new()));
    let nf = Rc::new(RefCell::new(NetsimFeature::new()));
    let h = fh_make(
        None,
        vec![
            (
                fr(&nf),
                jo(vec![
                    ("failTimes", Value::Num(1.0)),
                    ("failStatus", Value::Num(500.0)),
                ]),
            ),
            (fr(&f), Value::Noval),
        ],
    );
    h.op(opspec("load"));
    let fb = f.borrow();
    assert_eq!(fb.spans.len(), 1, "expected 1 span");
    assert_eq!(get_bool(&fb.spans[0], "ok"), Some(false), "expected failed span");
}

#[test]
fn feature_telemetry_injected_idgen_and_clock() {
    if !fh_present(&["telemetry"]) {
        return;
    }
    let clock = FhClock::new();
    let f = Rc::new(RefCell::new(TelemetryFeature::new()));
    let h = fh_make(
        None,
        vec![(
            fr(&f),
            jo(vec![
                (
                    "idgen",
                    vfn(|kind| {
                        Value::str(format!(
                            "{}-X",
                            get_str(&jo(vec![("k", kind.clone())]), "k")
                                .unwrap_or_default()
                        ))
                    }),
                ),
                ("now", clock.now_fn()),
            ]),
        )],
    );
    h.op(opspec("load"));
    let fb = f.borrow();
    assert_eq!(getp(&fb.spans[0], "traceId"), Value::str("trace-X"));
    assert_eq!(getp(&fb.spans[0], "durationMs"), Value::Num(0.0));
}

#[test]
fn feature_telemetry_keeps_the_last_max_spans() {
    if !fh_present(&["telemetry"]) {
        return;
    }
    for (records, kept, max) in MAX_CASES {
        let exported = Rc::new(RefCell::new(0));
        let ec = exported.clone();
        let f = Rc::new(RefCell::new(TelemetryFeature::new()));
        let exporter = vfn(move |_span| {
            *ec.borrow_mut() += 1;
            Value::Noval
        });
        let h = fh_make(None, vec![(fr(&f), with_max(max, vec![("exporter", exporter)]))]);
        for n in 1..=records {
            h.op(FhOpSpec {
                op: "load".to_string(),
                entity: format!("w{}", n),
                ..Default::default()
            });
        }
        let tf = f.borrow();
        assert_eq!((records, kept, 0), (*exported.borrow(), tf.spans.len(), tf.active_spans));
        let oldest = if 0 < kept { Value::str("w2.load") } else { Value::Noval };
        assert_eq!(oldest, first(&tf.spans, "name"), "the oldest span went first");
    }
}

#[test]
fn feature_telemetry_inactive_records_nothing() {
    if !fh_present(&["telemetry"]) {
        return;
    }
    let f = Rc::new(RefCell::new(TelemetryFeature::new()));
    let h = fh_make(None, vec![(fr(&f), jo(vec![("active", Value::Bool(false))]))]);
    h.op(opspec("load"));
    assert_eq!(f.borrow().spans.len(), 0, "expected no spans");
}

// --- debug ----------------------------------------------------------------------

#[test]
fn feature_debug_a_max_of_zero_or_below_keeps_nothing() {
    if !fh_present(&["debug"]) {
        return;
    }
    for max in [0.0, -1.0] {
        let seen = Rc::new(RefCell::new(0));
        let count = seen.clone();
        let on_entry = vfn(move |_e| {
            *count.borrow_mut() += 1;
            Value::Noval
        });
        let f = Rc::new(RefCell::new(DebugFeature::new()));
        let options = jo(vec![("max", Value::Num(max)), ("onEntry", on_entry)]);
        let h = fh_make(None, vec![(fr(&f), options)]);
        h.op(opspec("load"));
        h.op(opspec("list"));
        assert_eq!(
            (0, 2),
            (f.borrow().entries.len(), *seen.borrow()),
            "max {}",
            max
        );
    }
}

#[test]
fn feature_debug_redacts_and_honours_onentry_max() {
    if !fh_present(&["debug"]) {
        return;
    }
    let seen: Rc<RefCell<Vec<Value>>> = Rc::new(RefCell::new(Vec::new()));
    let sc = seen.clone();
    let f = Rc::new(RefCell::new(DebugFeature::new()));
    let h = fh_make(
        None,
        vec![(
            fr(&f),
            jo(vec![
                ("max", Value::Num(1.0)),
                (
                    "onEntry",
                    vfn(move |e| {
                        sc.borrow_mut().push(e.clone());
                        Value::Noval
                    }),
                ),
            ]),
        )],
    );
    h.op(FhOpSpec {
        op: "load".to_string(),
        headers: jo(vec![("authorization", Value::str("Bearer secret"))]),
        ..Default::default()
    });
    h.op(opspec("list"));
    assert_eq!(f.borrow().entries.len(), 1, "expected ring buffer capped at 1");
    assert_eq!(seen.borrow().len(), 2, "expected onEntry for both ops");
    let headers = getp(&seen.borrow()[0], "headers");
    assert_eq!(
        getp(&headers, "authorization"),
        Value::str("[redacted]"),
        "expected redacted authorization"
    );
}

#[test]
fn feature_debug_captures_failures() {
    if !fh_present(&["debug", "netsim"]) {
        return;
    }
    let f = Rc::new(RefCell::new(DebugFeature::new()));
    let nf = Rc::new(RefCell::new(NetsimFeature::new()));
    let h = fh_make(
        None,
        vec![
            (
                fr(&nf),
                jo(vec![
                    ("failTimes", Value::Num(1.0)),
                    ("failStatus", Value::Num(500.0)),
                ]),
            ),
            (fr(&f), Value::Noval),
        ],
    );
    h.op(opspec("load"));
    let fb = f.borrow();
    assert_eq!(fb.entries.len(), 1, "expected 1 entry");
    assert_eq!(get_bool(&fb.entries[0], "ok"), Some(false), "expected failed entry");
}

#[test]
fn feature_debug_injected_clock_and_custom_redact() {
    if !fh_present(&["debug"]) {
        return;
    }
    let clock = FhClock::new();
    let f = Rc::new(RefCell::new(DebugFeature::new()));
    let h = fh_make(
        None,
        vec![(
            fr(&f),
            jo(vec![
                ("now", clock.now_fn()),
                ("redact", ja(vec![Value::str("x-secret")])),
            ]),
        )],
    );
    h.op(FhOpSpec {
        op: "load".to_string(),
        headers: jo(vec![
            ("x-secret", Value::str("hide")),
            ("x-ok", Value::str("show")),
        ]),
        ..Default::default()
    });
    let fb = f.borrow();
    let headers = getp(&fb.entries[0], "headers");
    assert_eq!(getp(&headers, "x-secret"), Value::str("[redacted]"));
    assert_eq!(getp(&headers, "x-ok"), Value::str("show"));
}

#[test]
fn feature_debug_inactive_records_nothing() {
    if !fh_present(&["debug"]) {
        return;
    }
    let f = Rc::new(RefCell::new(DebugFeature::new()));
    let h = fh_make(None, vec![(fr(&f), jo(vec![("active", Value::Bool(false))]))]);
    h.op(opspec("load"));
    assert_eq!(f.borrow().entries.len(), 0, "expected no entries");
}

#[test]
fn feature_debug_trace_off_by_default_and_on_records_context_spec_fetchdef() {
    if !fh_present(&["debug"]) {
        return;
    }
    let off = Rc::new(RefCell::new(DebugFeature::new()));
    fh_make(None, vec![(fr(&off), Value::Noval)]).op(opspec("load"));
    assert!(getp(&off.borrow().entries[0], "trace").is_noval(), "expected no trace by default");

    let f = Rc::new(RefCell::new(DebugFeature::new()));
    let h = fh_make(None, vec![(fr(&f), jo(vec![("trace", Value::Bool(true))]))]);
    h.op(FhOpSpec {
        op: "create".to_string(),
        reqdata: jo(vec![("name", Value::str("w1"))]),
        query: jo(vec![("q", Value::str("x"))]),
        body: jo(vec![("name", Value::str("w1"))]),
        headers: jo(vec![
            ("authorization", Value::str("Bearer secret")),
            ("x-plain", Value::str("kept")),
        ]),
        ..Default::default()
    });
    let fb = f.borrow();
    let trace = getp(&fb.entries[0], "trace");
    let context = getp(&trace, "context");
    let spec = getp(&trace, "spec");
    let fetchdef = getp(&trace, "fetchdef");
    assert_eq!(getp(&context, "op"), Value::str("create"));
    assert_eq!(getp(&context, "reqdata"), ja(vec![Value::str("name")]));
    assert_eq!(getp(&spec, "method"), Value::str("POST"));
    assert_eq!(getp(&getp(&spec, "query"), "q"), Value::str("x"));
    assert_eq!(getp(&getp(&spec, "body"), "name"), Value::str("w1"));
    assert_eq!(getp(&getp(&spec, "headers"), "authorization"), Value::str("[redacted]"));
    assert_eq!(getp(&fetchdef, "method"), Value::str("POST"));
    assert!(getp(&fetchdef, "url").as_str().unwrap_or_default().contains("q=x"),
        "expected the fetch definition's url");
    assert_eq!(getp(&getp(&fetchdef, "headers"), "x-plain"), Value::str("kept"));
}

#[test]
fn feature_debug_trace_keeps_the_body_size_never_a_sensitive_field() {
    if !fh_present(&["debug"]) {
        return;
    }
    let field = "CANARY-PW-j4k8m2n6p0";
    let seen: Rc<RefCell<Vec<Value>>> = Rc::new(RefCell::new(Vec::new()));
    let sc = seen.clone();
    let (server, calls) = fh_recorder(None);
    let f = Rc::new(RefCell::new(DebugFeature::new()));
    let h = fh_make(
        Some(server),
        vec![(
            fr(&f),
            jo(vec![
                ("trace", Value::Bool(true)),
                (
                    "onEntry",
                    vfn(move |e| {
                        sc.borrow_mut().push(e.clone());
                        Value::Noval
                    }),
                ),
            ]),
        )],
    );
    let data = jo(vec![("name", Value::str("w1")), ("password", Value::str(field))]);
    h.op(FhOpSpec {
        op: "create".to_string(),
        reqdata: data.clone(),
        body: data,
        ..Default::default()
    });
    let sent = getp(&getp(&calls.borrow()[0], "fetchdef"), "body");
    let sent = sent.as_str().unwrap_or_default().to_string();
    assert!(sent.contains(field), "the transport was not handed the field: {:?}", sent);
    let fb = f.borrow();
    for out in fb.entries.iter().chain(seen.borrow().iter()) {
        let text = format!("{:?}", out);
        assert!(!text.contains(field), "the field left the trace: {}", text);
    }
    let fetchdef = getp(&getp(&fb.entries[0], "trace"), "fetchdef");
    assert_eq!(getp(&fetchdef, "bodySize"), Value::Num(sent.len() as f64));
    assert!(getp(&fetchdef, "body").is_noval(), "expected no body, got {:?}", fetchdef);
}

// --- audit ----------------------------------------------------------------------

#[test]
fn feature_audit_a_max_of_zero_or_below_keeps_nothing() {
    if !fh_present(&["audit"]) {
        return;
    }
    for max in [0.0, -1.0] {
        let sunk = Rc::new(RefCell::new(0));
        let count = sunk.clone();
        let sink = vfn(move |_r| {
            *count.borrow_mut() += 1;
            Value::Noval
        });
        let f = Rc::new(RefCell::new(AuditFeature::new()));
        let options = jo(vec![("max", Value::Num(max)), ("sink", sink)]);
        let h = fh_make(None, vec![(fr(&f), options)]);
        h.op(opspec("load"));
        h.op(opspec("list"));
        assert_eq!(
            (0, 2),
            (f.borrow().records.len(), *sunk.borrow()),
            "max {}",
            max
        );
    }
}

#[test]
fn feature_audit_one_record_per_op_sink_actor() {
    if !fh_present(&["audit", "netsim"]) {
        return;
    }
    let sunk: Rc<RefCell<Vec<Value>>> = Rc::new(RefCell::new(Vec::new()));
    let sk = sunk.clone();
    let f = Rc::new(RefCell::new(AuditFeature::new()));
    let nf = Rc::new(RefCell::new(NetsimFeature::new()));
    let h = fh_make(
        None,
        vec![
            (
                fr(&nf),
                jo(vec![
                    ("failTimes", Value::Num(1.0)),
                    ("failStatus", Value::Num(500.0)),
                ]),
            ),
            (
                fr(&f),
                jo(vec![
                    ("actor", Value::str("svc")),
                    ("max", Value::Num(5.0)),
                    (
                        "sink",
                        vfn(move |r| {
                            sk.borrow_mut().push(r.clone());
                            Value::Noval
                        }),
                    ),
                ]),
            ),
        ],
    );
    h.op(FhOpSpec {
        op: "remove".to_string(),
        path: "/w/1".to_string(),
        ..Default::default()
    });
    h.op(FhOpSpec {
        op: "load".to_string(),
        ctrl: jo(vec![("actor", Value::str("per-call"))]),
        ..Default::default()
    });
    let fb = f.borrow();
    assert_eq!(fb.records.len(), 2, "expected 2 records");
    assert_eq!(getp(&fb.records[0], "outcome"), Value::str("error"));
    assert_eq!(getp(&fb.records[0], "actor"), Value::str("svc"));
    assert_eq!(getp(&fb.records[1], "actor"), Value::str("per-call"));
    assert_eq!(sunk.borrow().len(), 2, "expected 2 sunk records");
}

#[test]
fn feature_audit_default_actor_anonymous() {
    if !fh_present(&["audit"]) {
        return;
    }
    let f = Rc::new(RefCell::new(AuditFeature::new()));
    let h = fh_make(None, vec![(fr(&f), Value::Noval)]);
    h.op(opspec("load"));
    assert_eq!(
        getp(&f.borrow().records[0], "actor"),
        Value::str("anonymous")
    );
}

#[test]
fn feature_audit_injected_clock() {
    if !fh_present(&["audit"]) {
        return;
    }
    let f = Rc::new(RefCell::new(AuditFeature::new()));
    let h = fh_make(
        None,
        vec![(fr(&f), jo(vec![("now", vfn(|_v| Value::Num(42.0)))]))],
    );
    h.op(opspec("load"));
    assert_eq!(getp(&f.borrow().records[0], "ts"), Value::Num(42.0));
}

#[test]
fn feature_audit_inactive_records_nothing() {
    if !fh_present(&["audit"]) {
        return;
    }
    let f = Rc::new(RefCell::new(AuditFeature::new()));
    let h = fh_make(None, vec![(fr(&f), jo(vec![("active", Value::Bool(false))]))]);
    h.op(opspec("load"));
    assert_eq!(f.borrow().records.len(), 0, "expected no records");
}

// --- action keys ----------------------------------------------------------------
// A custom action is `$action` in the request argument, and its keys name it:
// `<entity>.<op>:<action>`, most specific first.

fn ak_audio() -> Value {
    jo(vec![("$action", Value::str("audio")), ("id", Value::str("e1"))])
}

fn ak_record() -> Value {
    jo(vec![("id", Value::str("e1"))])
}

fn ak_op(op: &str, reqmatch: Value, reqdata: Value) -> FhOpSpec {
    FhOpSpec {
        entity: "episode".to_string(),
        op: op.to_string(),
        reqmatch,
        reqdata,
        ..Default::default()
    }
}

fn ak_load(reqmatch: Value) -> FhOpSpec {
    ak_op("load", reqmatch, Value::Noval)
}

fn ak_rbac(rules: Vec<(&str, Value)>, permissions: Vec<Value>) -> Value {
    jo(vec![("rules", jo(rules)), ("permissions", ja(permissions))])
}

#[test]
fn feature_action_keys_rbac_record_granted_action_refused() {
    if !fh_present(&["rbac"]) {
        return;
    }
    let (server, calls) = fh_recorder(None);
    let f = Rc::new(RefCell::new(RbacFeature::new()));
    let h = fh_make(
        Some(server),
        vec![(
            fr(&f),
            ak_rbac(
                vec![
                    ("episode.load", Value::str("read")),
                    ("episode.load:audio", Value::str("audio")),
                ],
                vec![Value::str("read")],
            ),
        )],
    );
    assert!(h.op(ak_load(ak_record())).ok, "expected the record granted");
    let res = h.op(ak_load(ak_audio()));
    assert_eq!(fh_err_code(&res.err), "rbac_denied");
    assert_eq!(calls.borrow().len(), 1, "expected one transport call");
    assert_eq!(getp(&f.borrow().last, "action"), Value::str("audio"));
    let msg = res.err.map(|e| e.msg).unwrap_or_default();
    assert!(msg.contains("operation \"load:audio\""), "message: {}", msg);
}

#[test]
fn feature_action_keys_rbac_action_granted_record_refused() {
    if !fh_present(&["rbac"]) {
        return;
    }
    let f = Rc::new(RefCell::new(RbacFeature::new()));
    let h = fh_make(
        None,
        vec![(
            fr(&f),
            ak_rbac(
                vec![
                    ("episode.load", Value::str("read")),
                    ("episode.load:audio", Value::str("audio")),
                ],
                vec![Value::str("audio")],
            ),
        )],
    );
    assert_eq!(fh_err_code(&h.op(ak_load(ak_record())).err), "rbac_denied");
    assert!(h.op(ak_load(ak_audio())).ok, "expected the action granted");
}

#[test]
fn feature_action_keys_rbac_action_falls_back_to_its_operation() {
    if !fh_present(&["rbac"]) {
        return;
    }
    let f = Rc::new(RefCell::new(RbacFeature::new()));
    let h = fh_make(
        None,
        vec![(
            fr(&f),
            ak_rbac(vec![("episode.load", Value::str("read"))], vec![]),
        )],
    );
    assert_eq!(fh_err_code(&h.op(ak_load(ak_audio())).err), "rbac_denied");
}

#[test]
fn feature_action_keys_rbac_data_op_reads_reqdata_only() {
    if !fh_present(&["rbac"]) {
        return;
    }
    let upload = || jo(vec![("$action", Value::str("upload"))]);
    let f = Rc::new(RefCell::new(RbacFeature::new()));
    let h = fh_make(
        None,
        vec![(
            fr(&f),
            ak_rbac(vec![("episode.create:upload", Value::str("write"))], vec![]),
        )],
    );
    let res = h.op(ak_op("create", Value::Noval, upload()));
    assert_eq!(fh_err_code(&res.err), "rbac_denied");
    assert!(h.op(ak_op("create", upload(), Value::Noval)).ok, "expected reqmatch ignored");
}

#[test]
fn feature_action_keys_metrics_counts_action_apart() {
    if !fh_present(&["metrics"]) {
        return;
    }
    let f = Rc::new(RefCell::new(MetricsFeature::new()));
    let h = fh_make(None, vec![(fr(&f), Value::Noval)]);
    h.op(ak_load(ak_record()));
    h.op(ak_load(ak_audio()));
    h.op(ak_load(ak_audio()));
    let fb = f.borrow();
    assert_eq!(fb.total.count, 3);
    assert_eq!(fb.ops.get("episode.load").map(|b| b.count), Some(1));
    assert_eq!(fb.ops.get("episode.load:audio").map(|b| b.count), Some(2));
}

#[test]
fn feature_action_keys_audit_record_names_its_action() {
    if !fh_present(&["audit"]) {
        return;
    }
    let f = Rc::new(RefCell::new(AuditFeature::new()));
    let h = fh_make(None, vec![(fr(&f), Value::Noval)]);
    h.op(ak_load(ak_record()));
    h.op(ak_load(ak_audio()));
    let fb = f.borrow();
    assert!(getp(&fb.records[0], "action").is_noval(), "a plain record has no action");
    assert_eq!(getp(&fb.records[0], "op"), Value::str("load"));
    assert_eq!(getp(&fb.records[1], "action"), Value::str("audio"));
    assert_eq!(getp(&fb.records[1], "op"), Value::str("load"));
}

#[test]
fn feature_action_keys_cost_prices_action_apart() {
    if !fh_present(&["cost"]) {
        return;
    }
    let sunk: Rc<RefCell<Vec<Value>>> = Rc::new(RefCell::new(Vec::new()));
    let sk = sunk.clone();
    let f = Rc::new(RefCell::new(CostFeature::new()));
    let h = fh_make(
        None,
        vec![(
            fr(&f),
            jo(vec![
                (
                    "rates",
                    jo(vec![
                        ("episode.load", Value::Num(1.0)),
                        ("episode.load:audio", Value::Num(5.0)),
                    ]),
                ),
                (
                    "sink",
                    vfn(move |r| {
                        sk.borrow_mut().push(r.clone());
                        Value::Noval
                    }),
                ),
            ]),
        )],
    );
    h.op(ak_load(ak_record()));
    h.op(ak_load(ak_audio()));
    let fb = f.borrow();
    let t = fb.track.borrow();
    assert_eq!(t.amount, 6.0);
    let plain = t.ops.get("episode.load").map(|b| (b.calls, b.amount));
    assert_eq!(plain, Some((1, 1.0)));
    let audio = t.ops.get("episode.load:audio").map(|b| (b.calls, b.amount));
    assert_eq!(audio, Some((1, 5.0)));
    let sunk = sunk.borrow();
    assert_eq!(sunk.len(), 2);
    assert!(getp(&sunk[0], "action").is_noval(), "a plain record has no action");
    assert_eq!(getp(&sunk[1], "action"), Value::str("audio"));
    assert_eq!(getp(&t.last, "action"), Value::str("audio"));
}

#[test]
fn feature_action_keys_cost_action_falls_back_to_operation_rate() {
    if !fh_present(&["cost"]) {
        return;
    }
    let f = Rc::new(RefCell::new(CostFeature::new()));
    let h = fh_make(
        None,
        vec![(
            fr(&f),
            jo(vec![(
                "rates",
                jo(vec![("episode.load", Value::Num(2.0)), ("*", Value::Num(9.0))]),
            )]),
        )],
    );
    h.op(ak_load(ak_audio()));
    let fb = f.borrow();
    let t = fb.track.borrow();
    let audio = t.ops.get("episode.load:audio").map(|b| (b.calls, b.amount));
    assert_eq!(audio, Some((1, 2.0)));
}

// A caller's action can hold a registered secret: what a consumer reads is
// cleaned, while rules and rates still match the raw action.
const AK_SECRET: &str = "ak-secret-0123456789";

fn ak_secret_client(features: Vec<(FeatureRef, Value)>) -> FhHarness {
    let h = fh_make(None, features);
    h.utility.clean_add(&h.rootctx, AK_SECRET);
    h
}

fn ak_secret_load() -> FhOpSpec {
    ak_load(jo(vec![("$action", Value::str(AK_SECRET)), ("id", Value::str("e1"))]))
}

#[test]
fn feature_action_keys_rbac_record_is_cleaned() {
    if !fh_present(&["rbac"]) {
        return;
    }
    let f = Rc::new(RefCell::new(RbacFeature::new()));
    let rule = format!("episode.load:{}", AK_SECRET);
    let h = ak_secret_client(vec![(
        fr(&f),
        ak_rbac(vec![(rule.as_str(), Value::str("audio"))], vec![]),
    )]);
    let res = h.op(ak_secret_load());
    assert_eq!(fh_err_code(&res.err), "rbac_denied", "a raw-action rule decides");
    let action = getp(&f.borrow().last, "action");
    assert_eq!(action, Value::str(h.utility.clean_str(&h.rootctx, AK_SECRET)));
    assert!(!vs::stringify(&f.borrow().last, None, false).contains(AK_SECRET));
}

#[test]
fn feature_action_keys_metrics_bucket_is_cleaned() {
    if !fh_present(&["metrics"]) {
        return;
    }
    let f = Rc::new(RefCell::new(MetricsFeature::new()));
    let h = ak_secret_client(vec![(fr(&f), Value::Noval)]);
    h.op(ak_secret_load());
    h.op(ak_load(ak_audio()));
    let fb = f.borrow();
    assert_eq!(fb.total.count, 2);
    assert!(fb.ops.keys().all(|k| !k.contains(AK_SECRET)), "{:?}", fb.ops.keys());
    assert_eq!(fb.ops.get("episode.load:audio").map(|b| b.count), Some(1));
}

#[test]
fn feature_action_keys_cost_bucket_is_cleaned() {
    if !fh_present(&["cost"]) {
        return;
    }
    let f = Rc::new(RefCell::new(CostFeature::new()));
    let rule = format!("episode.load:{}", AK_SECRET);
    let h = ak_secret_client(vec![(
        fr(&f),
        jo(vec![(
            "rates",
            jo(vec![(rule.as_str(), Value::Num(7.0)), ("episode.load:audio", Value::Num(5.0))]),
        )]),
    )]);
    h.op(ak_secret_load());
    h.op(ak_load(ak_audio()));
    let fb = f.borrow();
    let t = fb.track.borrow();
    assert_eq!(t.amount, 12.0, "a raw-action rate prices the call");
    assert!(t.ops.keys().all(|k| !k.contains(AK_SECRET)), "{:?}", t.ops.keys());
    let audio = t.ops.get("episode.load:audio").map(|b| (b.calls, b.amount));
    assert_eq!(audio, Some((1, 5.0)));
}

// With `action` a sensitive key name, even a plain action is masked where a
// consumer reads it.
#[test]
fn feature_action_keys_sensitive_action_key_is_masked() {
    if !fh_present(&["rbac", "metrics", "cost"]) {
        return;
    }
    let rf = Rc::new(RefCell::new(RbacFeature::new()));
    let mf = Rc::new(RefCell::new(MetricsFeature::new()));
    let cf = Rc::new(RefCell::new(CostFeature::new()));
    let h = fh_make(
        None,
        vec![
            (fr(&rf), ak_rbac(vec![("episode.load:audio", Value::str("audio"))], vec![Value::str("audio")])),
            (fr(&mf), Value::Noval),
            (fr(&cf), jo(vec![("rates", jo(vec![("episode.load:audio", Value::Num(5.0))]))])),
        ],
    );
    let cleancfg = h.rootctx.cleancfg.borrow().clone();
    if let Value::List(keys) = getp(&cleancfg, "keys") {
        keys.borrow_mut().push(Value::str("action"));
    }
    let masked = get_str(
        &h.utility.clean(&h.rootctx, &jo(vec![("action", Value::str("audio"))])),
        "action",
    )
    .unwrap_or_default();
    assert_ne!(masked, "audio", "the harness made `action` a sensitive key");
    assert!(h.op(ak_load(ak_audio())).ok, "a raw-action rule decides");
    let bucket = format!("episode.load:{}", masked);
    assert_eq!(getp(&rf.borrow().last, "action"), Value::str(masked.clone()));
    assert_eq!(mf.borrow().ops.get(&bucket).map(|b| b.count), Some(1));
    let cfb = cf.borrow();
    let t = cfb.track.borrow();
    assert_eq!(t.ops.get(&bucket).map(|b| (b.calls, b.amount)), Some((1, 5.0)));
}

// --- one call, one id -----------------------------------------------------------

#[test]
fn feature_telemetry_debug_audit_carry_one_calls_context_id() {
    if !fh_present(&["telemetry", "debug", "audit"]) {
        return;
    }
    let tf = Rc::new(RefCell::new(TelemetryFeature::new()));
    let df = Rc::new(RefCell::new(DebugFeature::new()));
    let af = Rc::new(RefCell::new(AuditFeature::new()));
    let h = fh_make(
        None,
        vec![
            (fr(&tf), Value::Noval),
            (fr(&df), Value::Noval),
            (fr(&af), Value::Noval),
        ],
    );
    h.op(opspec("load"));
    h.op(opspec("list"));
    let ids = |recs: &[Value]| -> Vec<Value> {
        recs.iter().map(|rec| getp(rec, "correlationId")).collect()
    };
    let calls = ids(&af.borrow().records);
    assert_eq!(calls.len(), 2, "expected 2 audit records");
    assert!(
        calls
            .iter()
            .all(|id| matches!(id, Value::Str(s) if !s.is_empty())),
        "expected non-empty string ids, got {:?}",
        calls
    );
    assert_ne!(calls[0], calls[1], "expected one id per call");
    assert_eq!(ids(&tf.borrow().spans), calls, "expected the spans' ids");
    assert_eq!(
        ids(&df.borrow().entries),
        calls,
        "expected the debug entries' ids"
    );
}

// --- clienttrack ----------------------------------------------------------------

#[test]
fn feature_clienttrack_stable_client_id_unique_request_ids_ua() {
    if !fh_present(&["clienttrack"]) {
        return;
    }
    let (server, calls) = fh_recorder(None);
    let f = Rc::new(RefCell::new(ClienttrackFeature::new()));
    let h = fh_make(
        Some(server),
        vec![(
            fr(&f),
            jo(vec![
                ("clientName", Value::str("Acme")),
                ("clientVersion", Value::str("2.0.0")),
            ]),
        )],
    );
    h.op(opspec("load"));
    h.op(opspec("load"));
    let h0 = rec_headers(&calls, 0);
    let h1 = rec_headers(&calls, 1);
    assert_eq!(getp(&h0, "User-Agent"), Value::str("Acme/2.0.0"));
    assert_eq!(
        getp(&h0, "X-Client-Id"),
        getp(&h1, "X-Client-Id"),
        "expected stable client id"
    );
    assert_ne!(
        getp(&h0, "X-Request-Id"),
        getp(&h1, "X-Request-Id"),
        "expected fresh request ids"
    );
    assert_eq!(f.borrow().requests, 2, "expected 2 tracked requests");
}

#[test]
fn feature_clienttrack_does_not_clobber_caller_ua() {
    if !fh_present(&["clienttrack"]) {
        return;
    }
    let (server, calls) = fh_recorder(None);
    let f = Rc::new(RefCell::new(ClienttrackFeature::new()));
    let h = fh_make(Some(server), vec![(fr(&f), Value::Noval)]);
    h.op(FhOpSpec {
        op: "load".to_string(),
        headers: jo(vec![("User-Agent", Value::str("mine"))]),
        ..Default::default()
    });
    assert_eq!(
        getp(&rec_headers(&calls, 0), "User-Agent"),
        Value::str("mine"),
        "expected caller UA preserved"
    );
}

#[test]
fn feature_clienttrack_injected_idgen_fixed_session() {
    if !fh_present(&["clienttrack"]) {
        return;
    }
    let (server, calls) = fh_recorder(None);
    let f = Rc::new(RefCell::new(ClienttrackFeature::new()));
    let h = fh_make(
        Some(server),
        vec![(
            fr(&f),
            jo(vec![
                ("sessionId", Value::str("S1")),
                (
                    "idgen",
                    vfn(|kind| match kind {
                        Value::Str(k) => Value::str(format!("{}-1", k)),
                        _ => Value::str("x-1"),
                    }),
                ),
            ]),
        )],
    );
    h.op(opspec("load"));
    assert_eq!(
        getp(&rec_headers(&calls, 0), "X-Client-Id"),
        Value::str("S1"),
        "expected fixed session"
    );
    assert_eq!(
        getp(&rec_headers(&calls, 0), "X-Request-Id"),
        Value::str("request-1"),
        "expected injected request id"
    );
}

#[test]
fn feature_clienttrack_inactive_stamps_nothing() {
    if !fh_present(&["clienttrack"]) {
        return;
    }
    let (server, calls) = fh_recorder(None);
    let f = Rc::new(RefCell::new(ClienttrackFeature::new()));
    let h = fh_make(
        Some(server),
        vec![(fr(&f), jo(vec![("active", Value::Bool(false))]))],
    );
    h.op(opspec("load"));
    assert!(
        getp(&rec_headers(&calls, 0), "X-Client-Id").is_noval(),
        "inactive clienttrack must not stamp headers"
    );
}

// --- paging ---------------------------------------------------------------------

// What the config says of a list's paging, the answer the list gets, the
// requests it sends and the record it leaves. One with `answers` gets them in
// turn, and its record is that of the last one.
const PAGING_CASES: &str = r#"
[
  {"name": "a cursor at another path", "page": {"cursor": "body.meta.after"},
    "res": {"cursor": "c1", "meta": {"after": "c2"}},
    "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": "c2", "hasMore": true}},
  {"name": "no cursor at its path", "page": {"cursor": "body.meta.after"},
    "res": {"cursor": "c1", "meta": {"after": ""}},
    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a cursor in the body", "fields": ["about", "cursor", "limit"],
    "options": {"limit": 5}, "body": {"about": "x"}, "res": {"next_cursor": "c2"},
    "urls": ["/w", "/w"], "paging": {"cursor": "c2", "hasMore": true},
    "bodies": [{"about": "x", "limit": 5}, {"about": "x", "cursor": "c2", "limit": 5}]},
  {"name": "a page number in the body", "fields": ["page"], "res": {"next_page": 2},
    "urls": ["/w", "/w"], "paging": {"nextPage": 2, "hasMore": true},
    "bodies": [{"page": 1}, {"page": 2}]},
  {"name": "a more flag that wins over a cursor",
    "page": {"cursor": "body.page.end", "more": "body.page.more"},
    "res": {"has_more": true, "page": {"end": "c9", "more": false}},
    "urls": ["/w"], "paging": {"cursor": "c9", "hasMore": false}},
  {"name": "a total", "page": {"total": "body.meta.count"},
    "res": {"meta": {"count": 240}},
    "urls": ["/w"], "paging": {"totalCount": 240, "hasMore": false}},
  {"name": "a total the header states", "page": {"total": "body.meta.count"},
    "headers": {"x-total-count": "5"}, "res": {"meta": {"count": 240}},
    "urls": ["/w"], "paging": {"totalCount": 5, "hasMore": false}},
  {"name": "a relative next link at another path", "page": {"next": "body.links.next"},
    "options": {"next": "url"}, "res": {"links": {"next": "?after=2"}},
    "urls": ["/w", "/w?after=2"], "paging": {"next": "/w?after=2", "hasMore": true}},
  {"name": "a route that takes a cursor", "query": ["cursor"],
    "res": {}, "urls": ["/w"], "paging": {"hasMore": false}},
  {"name": "a route that takes a cursor and a page number", "query": ["cursor", "page"],
    "res": {}, "urls": ["/w?page=1"], "paging": {"hasMore": false}},
  {"name": "a blank cursor",
    "answers": [{"res": {"next_cursor": "c2"}}, {"res": {"next_cursor": " "}}],
    "urls": ["/w", "/w?cursor=c2"],
    "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
  {"name": "a blank header",
    "answers": [{"res": {}, "headers": {"x-next-page": "2"}},
      {"res": {}, "headers": {"x-next-page": "", "x-total-count": ""}}],
    "urls": ["/w", "/w?page=2"],
    "paging": {"nextPage": null, "totalCount": null, "hasMore": false}},
  {"name": "a cursor of 0", "query": ["cursor"],
    "answers": [{"res": {"next_cursor": 7}}, {"res": {"next_cursor": 0}}],
    "urls": ["/w", "/w?cursor=7"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a next page of 0",
    "answers": [{"res": {}, "headers": {"x-next-page": "2"}},
      {"res": {}, "headers": {"x-next-page": "0"}}],
    "urls": ["/w", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
  {"name": "a next page of false",
    "answers": [{"res": {"next_page": 2}}, {"res": {"next_page": false}}],
    "urls": ["/w", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
  {"name": "more pages by their number", "query": ["page"],
    "answers": [{"res": {"has_more": true}}, {"res": {"has_more": true}},
      {"res": {"has_more": false}}],
    "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "more pages by their number in the body", "fields": ["page"],
    "answers": [{"res": {"has_more": true}}, {"res": {"has_more": false}}],
    "urls": ["/w", "/w"], "paging": {"nextPage": null, "hasMore": false},
    "bodies": [{"page": 1}, {"page": 2}]},
  {"name": "more pages and nothing to ask with",
    "answers": [{"res": {"has_more": true}}],
    "urls": ["/w"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": true}},
  {"name": "a link to the page just asked for", "query": ["page"], "options": {"limit": 5},
    "answers": [{"res": {"next": "/w?page=1"}}],
    "urls": ["/w?limit=5&page=1"],
    "paging": {"next": "/w?page=1", "hasMore": false, "unreachable": true}},
  {"name": "the page number just asked for", "query": ["page"],
    "answers": [{"res": {"next_page": 2}}, {"res": {"next_page": 2}}],
    "urls": ["/w?page=1", "/w?page=2"],
    "paging": {"nextPage": 2, "hasMore": false, "unreachable": true}},
  {"name": "a cursor that comes back",
    "answers": [{"res": {"next_cursor": "c2"}}, {"res": {"next_cursor": "c2"}}],
    "urls": ["/w", "/w?cursor=c2"],
    "paging": {"cursor": "c2", "hasMore": false, "unreachable": true}},
  {"name": "a scroll until a page is empty", "query": ["cursor"],
    "page": {"cursor": "headers.x-cursor"},
    "answers": [{"res": [1], "headers": {"x-cursor": "s1"}},
      {"res": [2], "headers": {"x-cursor": "s1"}},
      {"res": [], "headers": {"x-cursor": "s1"}}],
    "urls": ["/w", "/w?cursor=s1", "/w?cursor=s1"],
    "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
  {"name": "an empty page with a new cursor", "query": ["cursor"],
    "page": {"cursor": "headers.x-cursor"},
    "answers": [{"res": [], "headers": {"x-cursor": "c2"}}, {"res": [1], "headers": {}}],
    "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a link beside the cursor just asked for", "query": ["cursor"],
    "answers": [{"res": {"next_cursor": "c2"}},
      {"res": {"cursor": "c2", "next": "/w?cursor=c3"}}, {"res": {"cursor": "c3"}}],
    "urls": ["/w", "/w?cursor=c2", "/w?cursor=c3"],
    "paging": {"cursor": null, "hasMore": false}},
  {"name": "a page number beside a cursor the route does not declare", "query": ["page"],
    "answers": [{"res": {"next_cursor": "c2", "next_page": 2}}, {"res": {}}],
    "urls": ["/w?page=1", "/w?page=2"], "paging": {"hasMore": false}},
  {"name": "a cursor beside an empty next cursor",
    "answers": [{"res": {"cursor": "c1", "next_cursor": null}}],
    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a link to another origin",
    "answers": [{"res": {"next": "https://other.test/w?page=2"}}],
    "urls": ["/w"],
    "paging": {"next": null, "foreign": "https://other.test/w?page=2",
      "hasMore": false, "unreachable": true}},
  {"name": "a URL for the next page",
    "answers": [{"res": {"next_page": "http://api.test/w?page=2"}}, {"res": {"next_page": null}}],
    "urls": ["/w", "/w?page=2"], "paging": {"next": null, "nextPage": null, "hasMore": false}},
  {"name": "a path for the next page",
    "answers": [{"res": {"nextPage": "/w?after=2"}}, {"res": {"nextPage": ""}}],
    "urls": ["/w", "/w?after=2"], "paging": {"next": null, "nextPage": null, "hasMore": false}},
  {"name": "a page number where a next is a link", "options": {"next": "url"},
    "answers": [{"res": {"next_page": "2"}}, {"res": {}}],
    "urls": ["/w", "/w?page=2"], "paging": {"next": null, "hasMore": false}},
  {"name": "a next that is a page number", "query": ["page"],
    "answers": [{"res": {"next": 2}}, {"res": {"next": "3"}}, {"res": {"next": null}}],
    "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
    "paging": {"cursor": null, "nextPage": null, "hasMore": false}},
  {"name": "a page number at another path", "page": {"next": "body.meta.next"}, "query": ["page"],
    "answers": [{"res": {"meta": {"next": 2}}}, {"res": {"meta": {"next": null}}}],
    "urls": ["/w?page=1", "/w?page=2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a number on a route that takes a cursor", "query": ["cursor", "page"],
    "answers": [{"res": {"next": 2}}, {"res": {"next": null}}],
    "urls": ["/w?page=1", "/w?cursor=2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a number the option reads as a cursor", "options": {"next": "cursor"}, "query": ["page"],
    "answers": [{"res": {"next": 2}}, {"res": {"next": null}}],
    "urls": ["/w?page=1", "/w?cursor=2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a link inside a next",
    "answers": [{"res": {"next": {"href": "?after=2"}}}, {"res": {"next": {"url": "/w?after=3"}}},
      {"res": {"next": {"page": 4}}}],
    "urls": ["/w", "/w?after=2", "/w?after=3"],
    "paging": {"next": null, "cursor": null, "hasMore": false}},
  {"name": "a link inside an object at another path", "page": {"next": "body._links.next"},
    "answers": [{"res": {"_links": {"next": {"href": "?page=2"}}}}, {"res": {"_links": {}}}],
    "urls": ["/w", "/w?page=2"], "paging": {"next": null, "cursor": null, "hasMore": false}},
  {"name": "a next that is a flag", "query": ["page"],
    "answers": [{"res": {"next": true}}, {"res": {"next": false}}],
    "urls": ["/w?page=1", "/w?page=2"], "paging": {"cursor": null, "nextPage": null, "hasMore": false}},
  {"name": "a flag where the cursor belongs", "page": {"cursor": "body.meta.after"},
    "answers": [{"res": {"meta": {"after": true}}}],
    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "an object where a cursor goes in the query", "query": ["cursor"],
    "answers": [{"res": {"next_cursor": {"id": 5}}}],
    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "an object where a cursor goes in the body", "fields": ["about", "cursor"],
    "body": {"about": "x"},
    "answers": [{"res": {"next_cursor": {"id": 5}}}, {"res": {"next_cursor": [6]}},
      {"res": {"next_cursor": {}}}],
    "urls": ["/w", "/w", "/w"], "paging": {"cursor": null, "hasMore": false},
    "bodies": [{"about": "x"}, {"about": "x", "cursor": {"id": 5}}, {"about": "x", "cursor": [6]}]},
  {"name": "a page count", "query": ["page"],
    "answers": [{"res": {"totalPages": 3}}, {"res": {"totalPages": 3}}, {"res": {"totalPages": 3}}],
    "urls": ["/w?page=1", "/w?page=2", "/w?page=3"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count at another path", "page": {"pages": "body.meta.of"}, "fields": ["page"],
    "answers": [{"res": {"total_pages": 1, "meta": {"of": "3"}}}, {"res": {"total_pages": 9, "meta": {}}}],
    "urls": ["/w", "/w"], "paging": {"nextPage": null, "hasMore": false},
    "bodies": [{"page": 1}, {"page": 2}]},
  {"name": "a page size and a total", "page": {"total": "body.total"}, "query": ["page"],
    "options": {"startPage": 5}, "answers": [{"res": {"pages": [3], "limit": 2, "total": 4}},
      {"res": {"pages": [3], "limit": 2, "total": 4}}],
    "urls": ["/w?page=5", "/w?page=6"], "paging": {"totalCount": 4, "nextPage": null, "hasMore": false}},
  {"name": "a page size at another path", "page": {"size": "body.meta.size"}, "query": ["page"],
    "answers": [{"res": {"meta": {"size": 2}}, "headers": {"x-total-count": "3"}},
      {"res": {"meta": {"size": 2}}, "headers": {"x-total-count": "3"}}],
    "urls": ["/w?page=1", "/w?page=2"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
  {"name": "a page size that only the request states", "options": {"limit": 2}, "query": ["page"],
    "answers": [{"res": {"size": 2}, "headers": {"x-total-count": "3"}}],
    "urls": ["/w?limit=2&page=1"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
  {"name": "a page size of 0", "query": ["page"],
    "answers": [{"res": {"pageSize": 0}, "headers": {"x-total-count": "3"}}],
    "urls": ["/w?page=1"], "paging": {"totalCount": 3, "nextPage": null, "hasMore": false}},
  {"name": "an empty page before the last", "page": {"pages": "headers.x-pages"}, "query": ["page"],
    "answers": [{"res": [1], "headers": {"x-pages": "3"}}, {"res": [], "headers": {"x-pages": "3"}}],
    "urls": ["/w?page=1", "/w?page=2"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a next link whose URL holds a comma", "query": ["page"],
    "answers": [{"res": {"id": 3}, "headers": {"link": "</w,x?page=2>; rel=next"}}, {"res": {"id": 3}}],
    "urls": ["/w?page=1", "/w,x?page=2"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a next page given as an object", "query": ["page"],
    "answers": [{"res": {"next_page": {"offset": "b", "path": "/w?offset=b", "uri": "http://api.test/w?offset=b"}}},
      {"res": {"nextPage": {"href": "/w?offset=c"}}}, {"res": {"next_page": null}}],
    "urls": ["/w?page=1", "/w?offset=b", "/w?offset=c"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a next object that holds a uri, and one without a link", "query": ["page"],
    "answers": [{"res": {"next": {"uri": "/w?after=2"}}}, {"res": {"next_page": {"offset": "c"}}}],
    "urls": ["/w?page=1", "/w?after=2"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count beside a link that is not next", "query": ["page"],
    "answers": [{"res": {"last_page": 3}, "headers": {"link": "</w?page=1>; rel=prev"}}],
    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count beside an empty header", "query": ["page"],
    "answers": [{"res": {"pageCount": 3}, "headers": {"x-next-page": ""}}],
    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count beside a next of null", "query": ["page"],
    "answers": [{"res": {"totalPages": 3, "next": null}}],
    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count beside a flag the model names", "page": {"more": "body.meta.more"},
    "query": ["page"], "answers": [{"res": {"totalPages": 3}}],
    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count on a route that takes no page",
    "answers": [{"res": {"totalPages": 3}}],
    "urls": ["/w"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a page count from page 0", "page": {"pages": "headers.x-pages"}, "query": ["page"],
    "options": {"startPage": 0}, "answers": [{"res": [1, 2], "headers": {"x-pages": "3"}},
      {"res": [3, 4], "headers": {"x-pages": "3"}}, {"res": [5], "headers": {"x-pages": "3"}}],
    "urls": ["/w?page=0", "/w?page=1", "/w?page=2"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "the next page by its header from page 0", "query": ["page"], "options": {"startPage": 0},
    "answers": [{"res": [1, 2], "headers": {"x-next-page": "1"}},
      {"res": [3, 4], "headers": {"x-next-page": "2"}}, {"res": [5], "headers": {"x-next-page": ""}}],
    "urls": ["/w?page=0", "/w?page=1", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
  {"name": "a cursor under the name the model records", "query": ["marker"],
    "page": {"cursor": "body.next_marker", "param": {"cursor": "marker"}},
    "answers": [{"res": {"next_marker": "m2"}}, {"res": {"next_marker": ""}}],
    "urls": ["/w", "/w?marker=m2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a page number and a size under the names the model records", "options": {"limit": 2},
    "query": ["pageNumber", "perPage"], "page": {"param": {"page": "pageNumber", "limit": "perPage"}, "start": 0},
    "answers": [{"res": {"totalPages": 2}}, {"res": {"totalPages": 2}}],
    "urls": ["/w?pageNumber=0&perPage=2", "/w?pageNumber=1&perPage=2"],
    "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a name an option sets over the one the model records", "query": ["after", "marker"],
    "options": {"cursorParam": "after"}, "page": {"cursor": "body.next_marker", "param": {"cursor": "marker"}},
    "answers": [{"res": {"next_marker": "m2"}}, {"res": {"next_marker": null}}],
    "urls": ["/w", "/w?after=m2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a first page an option sets over the one the model records", "query": ["page"],
    "options": {"startPage": 1}, "page": {"start": 0}, "answers": [{"res": {"totalPages": 1}}],
    "urls": ["/w?page=1"], "paging": {"nextPage": null, "hasMore": false, "unreachable": null}},
  {"name": "a place whose name holds a dot", "page": {"next": "body.@odata.nextLink"},
    "answers": [{"res": {"@odata.nextLink": "http://api.test/w?skip=2"}}, {"res": {}}],
    "urls": ["/w", "/w?skip=2"], "paging": {"next": null, "hasMore": false}},
  {"name": "a place inside another whose name holds a dot", "page": {"cursor": "body.meta.next.id"},
    "query": ["cursor"], "answers": [{"res": {"meta": {"next.id": "c2"}}}, {"res": {"meta": {}}}],
    "urls": ["/w", "/w?cursor=c2"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "a first page an option sets on a route that declares no page", "options": {"startPage": 1},
    "answers": [{"res": {"next_page": 2}}, {"res": {}}],
    "urls": ["/w?page=1", "/w?page=2"], "paging": {"nextPage": null, "hasMore": false}},
  {"name": "a first page an option sets on a route that takes a cursor", "options": {"startPage": 1},
    "query": ["cursor"], "answers": [{"res": {}}], "urls": ["/w"], "paging": {"cursor": null, "hasMore": false}},
  {"name": "GraphQL cursors", "vars": ["after"], "body": {"query": "q"},
    "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": "c2", "hasNextPage": true}}}}},
      {"res": {"data": {"w": {"pageInfo": {"endCursor": "c3", "hasNextPage": false}}}}}],
    "urls": ["/w", "/w"], "paging": {"cursor": "c3", "hasMore": false, "unreachable": null},
    "bodies": [{"query": "q", "variables": {}}, {"query": "q", "variables": {"after": "c2"}}]},
  {"name": "a null GraphQL cursor", "vars": ["after"], "body": {"query": "q"},
    "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": null}}}}}],
    "urls": ["/w"], "paging": {"cursor": null, "hasMore": false, "unreachable": null}},
  {"name": "a GraphQL cursor without its variable", "vars": [], "body": {"query": "q"},
    "answers": [{"res": {"data": {"w": {"pageInfo": {"endCursor": "c2", "hasNextPage": true}}}}}],
    "urls": ["/w"], "paging": {"cursor": "c2", "hasMore": false, "unreachable": true}}
]
"#;

fn paging_items(val: &Value) -> Vec<Value> {
    val.as_list().map_or(Vec::new(), |l| l.borrow().to_vec())
}

// A point as the generated config writes it.
fn paging_point(c: &Value) -> Value {
    if let Value::List(_) = getp(c, "vars") {
        let vars = paging_items(&getp(c, "vars"))
            .into_iter()
            .map(|name| jo(vec![("name", name)]))
            .collect();
        let page = jo(vec![
            ("connpath", Value::str("data.w")),
            ("cursor", Value::str("pageInfo.endCursor")),
            ("more", Value::str("pageInfo.hasNextPage")),
        ]);
        return jo(vec![
            ("kind", Value::str("graphql")),
            ("method", Value::str("POST")),
            ("graphql", jo(vec![("vars", ja(vars)), ("page", page)])),
        ]);
    }
    let transform = jo(vec![("res", Value::str("`body.items`"))]);
    if let Value::Map(page) = getp(c, "page") {
        let parts = jo(vec![]);
        for (part, held) in page.borrow().iter() {
            let path = held.as_str().map(|path| Value::str(format!("`{}`", path)));
            setp(&parts, part, path.unwrap_or(held.clone()));
        }
        setp(&transform, "page", parts);
    }
    let query = paging_items(&getp(c, "query"))
        .into_iter()
        .map(|name| jo(vec![("name", name.clone()), ("orig", name), ("kind", Value::str("query"))]))
        .collect();
    let point = jo(vec![
        ("kind", Value::str("http")),
        ("method", Value::str("GET")),
        ("args", jo(vec![("query", ja(query))])),
        ("transform", transform),
    ]);
    let fields = getp(c, "fields");
    if !fields.is_noval() {
        setp(&point, "method", Value::str("POST"));
        setp(&point, "fields", fields);
    }
    point
}

fn numbered() -> Value {
    paging_point(&jo(vec![("query", ja(vec![Value::str("page")]))]))
}

#[test]
fn feature_paging_follows_what_the_config_says() {
    if !fh_present(&["paging"]) {
        return;
    }
    for c in paging_items(&json_parse(PAGING_CASES).unwrap()) {
        let name = get_str(&c, "name").unwrap();
        let mut answers = paging_items(&getp(&c, "answers"));
        if answers.is_empty() {
            answers.push(c.clone());
        }
        let pages = answers.len();
        let (server, calls) = fh_recorder(Some(Rc::new(move |n, _fd| {
            let answer = &answers[(n as usize).min(pages) - 1];
            Ok(fh_response(200, getp(answer, "res"), getp(answer, "headers")))
        })));
        let f = Rc::new(RefCell::new(PagingFeature::new()));
        let h = fh_make(Some(server), vec![(fr(&f), getp(&c, "options"))]);
        let paging = jo(vec![]);
        for (n, url) in paging_items(&getp(&c, "urls")).iter().enumerate() {
            let point = paging_point(&c);
            h.op(FhOpSpec {
                op: "list".to_string(),
                method: get_str(&point, "method").unwrap(),
                path: "/w".to_string(),
                point,
                body: vs::clone(&getp(&c, "body")),
                ctrl: jo(vec![("paging", paging.clone())]),
                ..Default::default()
            });
            assert_eq!(rec_url(&calls, n), format!("http://api.test{}", url.as_str().unwrap()), "{}", name);
            if let Some(body) = paging_items(&getp(&c, "bodies")).get(n) {
                let sent = get_str(&rec_fetchdef(&calls, n), "body").unwrap();
                assert_eq!(json_parse(&sent).unwrap(), *body, "{}", name);
            }
            if n + 1 < pages {
                assert_eq!(getp(&paging, "hasMore"), Value::Bool(true), "{}: page {} is the last", name, n + 1);
            } else if n + 1 == pages {
                for (part, want) in getp(&c, "paging").as_map().unwrap().borrow().iter() {
                    let got = getp(&paging, part);
                    assert!(
                        if want.is_null() { got.is_nullish() } else { got == *want },
                        "{}: {} is {:?}", name, part, got
                    );
                }
            }
        }
    }
}

#[test]
fn feature_paging_stamps_page_limit_and_reads_headers() {
    if !fh_present(&["paging"]) {
        return;
    }
    let (server, calls) = fh_recorder(Some(Rc::new(|_n, _fd| {
        Ok(fh_response(
            200,
            jo(vec![(
                "items",
                ja(vec![Value::Num(1.0), Value::Num(2.0)]),
            )]),
            jo(vec![
                ("x-next-page", Value::str("2")),
                ("x-total-count", Value::str("5")),
                ("link", Value::str("</w?page=2>; rel=\"next\"")),
            ]),
        ))
    })));
    let f = Rc::new(RefCell::new(PagingFeature::new()));
    let h = fh_make(Some(server), vec![(fr(&f), jo(vec![("limit", Value::Num(2.0))]))]);
    let res = h.op(FhOpSpec {
        op: "list".to_string(),
        path: "/w".to_string(),
        point: numbered(),
        ..Default::default()
    });
    assert!(
        rec_url(&calls, 0).contains("page=1"),
        "expected page=1 stamped, got {}",
        rec_url(&calls, 0)
    );
    assert!(
        rec_url(&calls, 0).contains("limit=2"),
        "expected limit=2 stamped, got {}",
        rec_url(&calls, 0)
    );
    let paging = res.result.unwrap().borrow().paging.clone();
    assert_eq!(getp(&paging, "nextPage"), Value::Num(2.0));
    assert_eq!(getp(&paging, "totalCount"), Value::Num(5.0));
    assert_eq!(getp(&paging, "next"), Value::str("/w?page=2"));
}

#[test]
fn feature_paging_body_cursor_and_explicit_cursor() {
    if !fh_present(&["paging"]) {
        return;
    }
    let (server, calls) = fh_recorder(Some(Rc::new(|_n, _fd| {
        Ok(fh_response(
            200,
            jo(vec![
                ("nextCursor", Value::str("abc")),
                ("hasMore", Value::Bool(true)),
            ]),
            Value::Noval,
        ))
    })));
    let f = Rc::new(RefCell::new(PagingFeature::new()));
    let h = fh_make(Some(server), vec![(fr(&f), Value::Noval)]);
    let res = h.op(FhOpSpec {
        op: "list".to_string(),
        path: "/w".to_string(),
        ctrl: jo(vec![(
            "paging",
            jo(vec![("cursor", Value::str("xyz"))]),
        )]),
        ..Default::default()
    });
    assert!(
        rec_url(&calls, 0).contains("cursor=xyz"),
        "expected cursor=xyz stamped, got {}",
        rec_url(&calls, 0)
    );
    let paging = res.result.unwrap().borrow().paging.clone();
    assert_eq!(getp(&paging, "cursor"), Value::str("abc"));
    assert_eq!(getp(&paging, "hasMore"), Value::Bool(true));
}

// The documented hasMore loop, one request per page.
fn paging_walk(reply: FhReply) -> (Vec<String>, Value) {
    paging_walk_with(reply, Value::Noval)
}

fn paging_walk_with(reply: FhReply, options: Value) -> (Vec<String>, Value) {
    paging_walk_at(reply, options, Value::Noval)
}

// The operation takes a page number and declares the servers of the point given.
fn paging_walk_at(reply: FhReply, options: Value, point: Value) -> (Vec<String>, Value) {
    let asked = numbered();
    if !point.is_noval() {
        setp(&asked, "servers", getp(&point, "servers"));
    }
    let (server, calls) = fh_recorder(Some(reply));
    let f = Rc::new(RefCell::new(PagingFeature::new()));
    let h = fh_make(Some(server), vec![(fr(&f), options)]);
    let paging = jo(vec![]);
    let ctrl = jo(vec![("paging", paging.clone())]);
    let list = || FhOpSpec {
        op: "list".to_string(),
        path: "/w".to_string(),
        point: asked.clone(),
        ctrl: ctrl.clone(),
        ..Default::default()
    };
    h.op(list());
    while getp(&paging, "hasMore") == Value::Bool(true) && calls.borrow().len() < 4 {
        h.op(list());
    }
    let n = calls.borrow().len();
    ((0..n).map(|i| rec_url(&calls, i)).collect(), paging)
}

#[test]
fn feature_paging_body_next_is_sent_as_the_cursor() {
    if !fh_present(&["paging"]) {
        return;
    }
    let (urls, paging) = paging_walk(Rc::new(|n, _fd| {
        let next = ["c3", "c6"].get(n as usize - 1).map_or(Value::Null, |c| Value::str(*c));
        Ok(fh_response(200, jo(vec![("next", next)]), Value::Noval))
    }));
    assert_eq!(urls, vec![
        "http://api.test/w?page=1", "http://api.test/w?cursor=c3", "http://api.test/w?cursor=c6",
    ]);
    assert_eq!(getp(&paging, "hasMore"), Value::Bool(false));
}

#[test]
fn feature_paging_body_next_url_is_the_next_request() {
    if !fh_present(&["paging"]) {
        return;
    }
    let (urls, paging) = paging_walk(Rc::new(|n, _fd| {
        let next = ["http://api.test/v2/w?cursor=c%2F3&limit=3", "/v2/w?cursor=c6"]
            .get(n as usize - 1).map_or(Value::Null, |c| Value::str(*c));
        Ok(fh_response(200, jo(vec![("next", next)]), Value::Noval))
    }));
    assert_eq!(urls, vec![
        "http://api.test/w?page=1",
        "http://api.test/v2/w?cursor=c%2F3&limit=3",
        "http://api.test/v2/w?cursor=c6",
    ]);
    assert_eq!(getp(&paging, "hasMore"), Value::Bool(false));
}

#[test]
fn feature_paging_link_next_url_is_the_next_request() {
    if !fh_present(&["paging"]) {
        return;
    }
    let (urls, paging) = paging_walk(Rc::new(|n, _fd| {
        let headers = ["<http://api.test/w?after=b3>; rel=\"next\"", "</w?after=b6>; rel=\"next\""]
            .get(n as usize - 1).map_or(Value::Noval, |l| jo(vec![("link", Value::str(*l))]));
        Ok(fh_response(200, ja(vec![]), headers))
    }));
    assert_eq!(urls, vec![
        "http://api.test/w?page=1", "http://api.test/w?after=b3", "http://api.test/w?after=b6",
    ]);
    assert_eq!(getp(&paging, "hasMore"), Value::Bool(false));
}

#[test]
fn feature_paging_query_only_link_keeps_the_path() {
    if !fh_present(&["paging"]) {
        return;
    }
    let (urls, _) = paging_walk(Rc::new(|n, _fd| {
        let headers = ["</v1/items?page=2>; rel=\"next\"", "<?page=3>; rel=\"next\""]
            .get(n as usize - 1).map_or(Value::Noval, |l| jo(vec![("link", Value::str(*l))]));
        Ok(fh_response(200, ja(vec![]), headers))
    }));
    assert_eq!(urls, vec![
        "http://api.test/w?page=1", "http://api.test/v1/items?page=2", "http://api.test/v1/items?page=3",
    ]);
}

#[test]
fn feature_paging_path_relative_link_resolves_against_the_request() {
    if !fh_present(&["paging"]) {
        return;
    }
    let (urls, _) = paging_walk(Rc::new(|n, _fd| {
        let headers = ["</v1/items?page=2>; rel=\"next\"", "<more?page=3>; rel=\"next\""]
            .get(n as usize - 1).map_or(Value::Noval, |l| jo(vec![("link", Value::str(*l))]));
        Ok(fh_response(200, ja(vec![]), headers))
    }));
    assert_eq!(urls, vec![
        "http://api.test/w?page=1", "http://api.test/v1/items?page=2", "http://api.test/v1/more?page=3",
    ]);
}

#[test]
fn feature_paging_foreign_link_ends_the_walk() {
    if !fh_present(&["paging"]) {
        return;
    }
    let (urls, paging) = paging_walk(Rc::new(|_n, _fd| {
        Ok(fh_response(200, ja(vec![]),
            jo(vec![("link", Value::str("<https://elsewhere.test/w?after=b3>; rel=\"next\""))])))
    }));
    assert_eq!(urls, vec!["http://api.test/w?page=1"]);
    assert_eq!(getp(&paging, "hasMore"), Value::Bool(false));
    assert_eq!(getp(&paging, "foreign"), Value::str("https://elsewhere.test/w?after=b3"));
}

// A page that links to each of these in turn, then to nothing.
fn linking(links: &'static [&'static str]) -> FhReply {
    Rc::new(move |n, _fd| {
        let link = links.get(n as usize - 1).map_or(Value::Noval, |link| {
            jo(vec![("link", Value::str(format!("<{}>; rel=\"next\"", link)))])
        });
        Ok(fh_response(200, ja(vec![]), link))
    })
}

fn files_server(path: &str) -> Value {
    let url = Value::str(format!("https://files.api.test{}", path));
    jo(vec![("servers", ja(vec![jo(vec![("url", url)])]))])
}

#[test]
fn feature_paging_a_link_to_a_server_the_operation_declares_is_followed_there() {
    if !fh_present(&["paging"]) {
        return;
    }
    let next = "https://files.api.test/v1/w?after=b3";
    let (urls, paging) =
        paging_walk_at(linking(&["https://files.api.test/v1/w?after=b3"]), Value::Noval, files_server("/v1"));
    assert_eq!(urls, vec!["http://api.test/w?page=1", next]);
    assert_eq!(getp(&paging, "hasMore"), Value::Bool(false));
    assert!(getp(&paging, "foreign").is_nullish());

    let (urls, paging) = paging_walk(linking(&["https://files.api.test/v1/w?after=b3"]));
    assert_eq!(urls, vec!["http://api.test/w?page=1"]);
    assert_eq!(getp(&paging, "hasMore"), Value::Bool(false));
    assert_eq!(getp(&paging, "foreign"), Value::str(next));
}

#[test]
fn feature_paging_one_path_on_two_of_the_servers_is_two_requests() {
    if !fh_present(&["paging"]) {
        return;
    }
    const AGAIN: &str = "https://files.api.test/w?page=1";
    let (urls, paging) = paging_walk_at(linking(&[AGAIN, AGAIN, AGAIN]), Value::Noval, files_server(""));
    assert_eq!(urls, vec!["http://api.test/w?page=1", AGAIN]);
    assert_eq!(getp(&paging, "hasMore"), Value::Bool(false));
    assert_eq!(getp(&paging, "unreachable"), Value::Bool(true));
}

#[test]
fn feature_paging_a_path_in_a_link_from_a_server_it_followed_stays_on_that_server() {
    if !fh_present(&["paging"]) {
        return;
    }
    let links = linking(&["https://files.api.test/v1/w?after=b3", "/v1/w?after=c4"]);
    let (urls, paging) = paging_walk_at(links, Value::Noval, files_server("/v1"));
    assert_eq!(urls, vec![
        "http://api.test/w?page=1",
        "https://files.api.test/v1/w?after=b3",
        "https://files.api.test/v1/w?after=c4",
    ]);
    assert_eq!(getp(&paging, "hasMore"), Value::Bool(false));
}

#[test]
fn feature_paging_cursor_mode_sends_a_slash_cursor() {
    if !fh_present(&["paging"]) {
        return;
    }
    let (urls, paging) = paging_walk_with(Rc::new(|n, _fd| {
        let next = if n == 1 { Value::str("/c3") } else { Value::Null };
        Ok(fh_response(200, jo(vec![("next", next)]), Value::Noval))
    }), jo(vec![("next", Value::str("cursor"))]));
    assert_eq!(urls, vec!["http://api.test/w?page=1", "http://api.test/w?cursor=%2Fc3"]);
    assert_eq!(getp(&paging, "hasMore"), Value::Bool(false));
}

#[test]
fn feature_paging_non_list_not_paged() {
    if !fh_present(&["paging"]) {
        return;
    }
    let (server, calls) = fh_recorder(None);
    let f = Rc::new(RefCell::new(PagingFeature::new()));
    let h = fh_make(Some(server), vec![(fr(&f), Value::Noval)]);
    h.op(FhOpSpec {
        op: "load".to_string(),
        path: "/w/1".to_string(),
        point: numbered(),
        ..Default::default()
    });
    assert!(
        !rec_url(&calls, 0).contains("page="),
        "expected no page param, got {}",
        rec_url(&calls, 0)
    );
}

#[test]
fn feature_paging_inactive_stamps_nothing() {
    if !fh_present(&["paging"]) {
        return;
    }
    let (server, calls) = fh_recorder(None);
    let f = Rc::new(RefCell::new(PagingFeature::new()));
    let h = fh_make(
        Some(server),
        vec![(fr(&f), jo(vec![("active", Value::Bool(false))]))],
    );
    h.op(FhOpSpec {
        op: "list".to_string(),
        path: "/w".to_string(),
        point: numbered(),
        ..Default::default()
    });
    assert!(
        !rec_url(&calls, 0).contains("page="),
        "inactive paging must not stamp, got {}",
        rec_url(&calls, 0)
    );
}

// --- streaming ------------------------------------------------------------------

#[test]
fn feature_streaming_streams_list_items() {
    if !fh_present(&["streaming"]) {
        return;
    }
    let clock = FhClock::new();
    let (server, _calls) = fh_recorder(Some(Rc::new(|_n, _fd| {
        Ok(fh_response(
            200,
            ja(vec![Value::str("a"), Value::str("b"), Value::str("c")]),
            Value::Noval,
        ))
    })));
    let f = Rc::new(RefCell::new(StreamingFeature::new()));
    let h = fh_make(
        Some(server),
        vec![(
            fr(&f),
            jo(vec![
                ("chunkDelay", Value::Num(5.0)),
                ("sleep", clock.sleep_fn()),
            ]),
        )],
    );
    let res = h.op(FhOpSpec {
        op: "list".to_string(),
        path: "/w".to_string(),
        ..Default::default()
    });
    let result = res.result.unwrap();
    assert!(result.borrow().streaming, "expected streaming result");
    let stream = result.borrow().stream.clone().expect("expected stream fn");
    let seen = stream();
    assert_eq!(
        Value::list(seen),
        ja(vec![Value::str("a"), Value::str("b"), Value::str("c")]),
        "expected streamed items"
    );
    assert_eq!(clock.t(), 15, "expected 15ms paced delay");
}

#[test]
fn feature_streaming_batches_with_chunksize() {
    if !fh_present(&["streaming"]) {
        return;
    }
    let (server, _calls) = fh_recorder(Some(Rc::new(|_n, _fd| {
        Ok(fh_response(
            200,
            ja(vec![
                Value::Num(1.0),
                Value::Num(2.0),
                Value::Num(3.0),
                Value::Num(4.0),
                Value::Num(5.0),
            ]),
            Value::Noval,
        ))
    })));
    let f = Rc::new(RefCell::new(StreamingFeature::new()));
    let h = fh_make(
        Some(server),
        vec![(fr(&f), jo(vec![("chunkSize", Value::Num(2.0))]))],
    );
    let res = h.op(FhOpSpec {
        op: "list".to_string(),
        path: "/w".to_string(),
        ..Default::default()
    });
    let result = res.result.unwrap();
    let stream = result.borrow().stream.clone().expect("expected stream fn");
    let batches = Value::list(stream());
    let want = ja(vec![
        ja(vec![Value::Num(1.0), Value::Num(2.0)]),
        ja(vec![Value::Num(3.0), Value::Num(4.0)]),
        ja(vec![Value::Num(5.0)]),
    ]);
    assert_eq!(batches, want, "expected chunked batches");
}

#[test]
fn feature_streaming_failed_result_is_not_streamed() {
    if !fh_present(&["streaming"]) {
        return;
    }
    let (server, _calls) = fh_recorder(Some(Rc::new(|_n, _fd| {
        Ok(fh_response(503, ja(vec![]), Value::Noval))
    })));
    let f = Rc::new(RefCell::new(StreamingFeature::new()));
    let h = fh_make(Some(server), vec![(fr(&f), Value::Noval)]);
    let res = h.op(FhOpSpec {
        op: "list".to_string(),
        path: "/w".to_string(),
        ..Default::default()
    });
    let result = res.result.unwrap();
    assert!(
        !result.borrow().streaming && result.borrow().stream.is_none(),
        "a failed result must keep no stream"
    );
    assert_eq!(f.borrow().opened, 0, "expected no opened streams");
}

#[test]
fn feature_streaming_empty_list_streams_nothing() {
    if !fh_present(&["streaming"]) {
        return;
    }
    let (server, _calls) = fh_recorder(Some(Rc::new(|_n, _fd| {
        Ok(fh_response(200, ja(vec![]), Value::Noval))
    })));
    let f = Rc::new(RefCell::new(StreamingFeature::new()));
    let h = fh_make(Some(server), vec![(fr(&f), Value::Noval)]);
    let res = h.op(FhOpSpec {
        op: "list".to_string(),
        path: "/w".to_string(),
        ..Default::default()
    });
    let result = res.result.unwrap();
    let stream = result.borrow().stream.clone().expect("expected stream fn");
    assert!(stream().is_empty(), "an empty list streams nothing");
}

#[test]
fn feature_streaming_non_list_not_streamed() {
    if !fh_present(&["streaming"]) {
        return;
    }
    let f = Rc::new(RefCell::new(StreamingFeature::new()));
    let h = fh_make(None, vec![(fr(&f), Value::Noval)]);
    let res = h.op(opspec("load"));
    let result = res.result.unwrap();
    assert!(
        !result.borrow().streaming && result.borrow().stream.is_none(),
        "expected no stream on a non-list op"
    );
}

#[test]
fn feature_streaming_inactive_is_noop() {
    if !fh_present(&["streaming"]) {
        return;
    }
    let f = Rc::new(RefCell::new(StreamingFeature::new()));
    let h = fh_make(None, vec![(fr(&f), jo(vec![("active", Value::Bool(false))]))]);
    let res = h.op(FhOpSpec {
        op: "list".to_string(),
        path: "/w".to_string(),
        ..Default::default()
    });
    assert!(
        !res.result.unwrap().borrow().streaming,
        "inactive streaming must not attach"
    );
    assert_eq!(f.borrow().opened, 0, "expected no opened streams");
}

// --- proxy ----------------------------------------------------------------------

#[test]
fn feature_proxy_routes_through_proxy() {
    if !fh_present(&["proxy"]) {
        return;
    }
    let (server, calls) = fh_recorder(None);
    let f = Rc::new(RefCell::new(ProxyFeature::new()));
    let h = fh_make(
        Some(server),
        vec![(fr(&f), jo(vec![("url", Value::str("http://proxy:8080"))]))],
    );
    h.op(opspec("load"));
    assert_eq!(
        getp(&rec_fetchdef(&calls, 0), "proxy"),
        Value::str("http://proxy:8080"),
        "expected proxy annotation"
    );
    assert_eq!(f.borrow().track.borrow().routed, 1, "expected 1 routed call");
}

#[test]
fn feature_proxy_bypasses_noproxy_hosts() {
    if !fh_present(&["proxy"]) {
        return;
    }
    let (server, calls) = fh_recorder(None);
    let f = Rc::new(RefCell::new(ProxyFeature::new()));
    let h = fh_make(
        Some(server),
        vec![(
            fr(&f),
            jo(vec![
                ("url", Value::str("http://proxy:8080")),
                ("noProxy", ja(vec![Value::str("api.test")])),
            ]),
        )],
    );
    h.op(opspec("load"));
    assert!(
        getp(&rec_fetchdef(&calls, 0), "proxy").is_noval(),
        "expected noProxy bypass"
    );
}

// The tests of this binary share one environment, so a single test sets it.
#[test]
fn feature_proxy_fromenv_reads_the_environment() {
    if !fh_present(&["proxy"]) {
        return;
    }
    let vars = [
        ("HTTPS_PROXY", "http://env-proxy:8080"),
        ("NO_PROXY", "api.test"),
    ];
    let prev = vars.map(|(key, _)| (key, std::env::var(key).ok()));
    for (key, value) in vars {
        std::env::set_var(key, value);
    }

    let route = |mut options: Vec<(&str, Value)>| {
        options.push(("fromEnv", Value::Bool(true)));
        let (server, calls) = fh_recorder(None);
        let f = Rc::new(RefCell::new(ProxyFeature::new()));
        let h = fh_make(Some(server), vec![(fr(&f), jo(options))]);
        h.op(opspec("load"));
        getp(&rec_fetchdef(&calls, 0), "proxy")
    };
    let other = || ja(vec![Value::str("other.test")]);
    let absent = route(vec![("noProxy", other())]);
    let empty = route(vec![("url", Value::str("")), ("noProxy", ja(vec![]))]);
    let listed = route(vec![("url", Value::str("")), ("noProxy", other())]);

    for (key, value) in prev {
        match value {
            Some(v) => std::env::set_var(key, v),
            None => std::env::remove_var(key),
        }
    }

    let proxy = Value::str("http://env-proxy:8080");
    assert_eq!(absent, proxy, "an absent url reads HTTPS_PROXY");
    assert!(empty.is_noval(), "an empty noProxy reads NO_PROXY");
    assert_eq!(listed, proxy, "an empty url reads HTTPS_PROXY");
}

#[test]
fn feature_proxy_an_empty_url_is_no_url() {
    if !fh_present(&["proxy"]) {
        return;
    }
    let (server, calls) = fh_recorder(None);
    let f = Rc::new(RefCell::new(ProxyFeature::new()));
    let h = fh_make(
        Some(server),
        vec![(
            fr(&f),
            jo(vec![("url", Value::str("")), ("noProxy", ja(vec![]))]),
        )],
    );
    h.op(opspec("load"));
    assert!(
        getp(&rec_fetchdef(&calls, 0), "proxy").is_noval(),
        "an empty url must not route"
    );
}

#[test]
fn feature_proxy_no_url_is_noop() {
    if !fh_present(&["proxy"]) {
        return;
    }
    let (server, calls) = fh_recorder(None);
    let f = Rc::new(RefCell::new(ProxyFeature::new()));
    let h = fh_make(Some(server), vec![(fr(&f), Value::Noval)]);
    h.op(opspec("load"));
    assert!(
        getp(&rec_fetchdef(&calls, 0), "proxy").is_noval(),
        "expected no proxy annotation"
    );
}

#[test]
fn feature_proxy_inactive_does_not_wrap() {
    if !fh_present(&["proxy"]) {
        return;
    }
    let (server, calls) = fh_recorder(None);
    let f = Rc::new(RefCell::new(ProxyFeature::new()));
    let h = fh_make(
        Some(server),
        vec![(
            fr(&f),
            jo(vec![
                ("active", Value::Bool(false)),
                ("url", Value::str("http://proxy:8080")),
            ]),
        )],
    );
    h.op(opspec("load"));
    assert!(
        getp(&rec_fetchdef(&calls, 0), "proxy").is_noval(),
        "inactive proxy must not route"
    );
}

// --- station --------------------------------------------------------------------

#[test]
fn feature_station_inert_without_open_station() {
    if !fh_present(&["station"]) {
        return;
    }
    let f = RUSTCRATE::make_feature("station");
    assert_eq!(
        "station",
        f.borrow().name(),
        "generated factory has a station arm"
    );
    let h = fh_make(None, vec![(f, Value::Noval)]);
    let res = h.op(opspec("load"));
    assert!(res.ok, "expected inert station to pass the op through");
}

// --- composition ----------------------------------------------------------------

#[test]
fn feature_composition_cache_hit_skips_simulated_failure() {
    if !fh_present(&["cache", "netsim"]) {
        return;
    }
    let nf = Rc::new(RefCell::new(NetsimFeature::new()));
    let cf = Rc::new(RefCell::new(CacheFeature::new()));
    let h = fh_make(
        None,
        vec![
            (fr(&nf), jo(vec![("failEvery", Value::Num(2.0))])),
            (fr(&cf), jo(vec![("ttl", Value::Num(10000.0))])),
        ],
    );
    let res = h.op(FhOpSpec {
        op: "load".to_string(),
        path: "/w".to_string(),
        ..Default::default()
    });
    assert!(res.ok, "first load should succeed");
    let res = h.op(FhOpSpec {
        op: "load".to_string(),
        path: "/w".to_string(),
        ..Default::default()
    });
    assert!(res.ok, "second load should hit the cache");
    assert_eq!(nf.borrow().track.borrow().calls, 1, "expected 1 simulated call");
}

// keep vs referenced
#[test]
fn feature_support_smoke() {
    assert_eq!(vs::stringify(&Value::str("x"), None, false), "x");
}

// --- file transfers: the test feature's byte store ----------------------------

use std::io::Read as _;

use RUSTCRATE::utility::binary::{BinarySource, BodyPlan, Lifted, PlanPart, SourceContent};
use RUSTCRATE::{CtxSpec, FetcherFn, Operation, ProjectNameError};

const DOC_ETAG_LEN: usize = 34;

fn doc_point(way: &str) -> Value {
    let point = jo(vec![
        ("parts", ja(vec![Value::str("doc"), Value::str("{id}"), Value::str("file")])),
        ("select", jo(vec![("$action", Value::str("file"))])),
    ]);
    match way {
        "read" => setp(&point, "response", jo(vec![("kind", Value::str("raw")), ("binary", Value::Bool(true))])),
        "write" => setp(&point, "body", jo(vec![("kind", Value::str("raw")), ("binary", Value::Bool(true))])),
        _ => setp(&point, "body", jo(vec![
            ("kind", Value::str("multipart")),
            ("fields", ja(vec![
                jo(vec![("name", Value::str("file")), ("binary", Value::Bool(true))]),
                jo(vec![("name", Value::str("title"))]),
            ])),
        ])),
    }
    point
}

struct Store {
    client: Rc<RUSTCRATE::ProjectNameSDK>,
}

fn store(seed: bool) -> Store {
    let testopts = jo(vec![("entity", jo(vec![("doc", jo(vec![("d1", jo(vec![("title", Value::str("one"))]))]))]))]);
    if seed {
        setp(&testopts, "binary", jo(vec![("doc", jo(vec![("d1", jo(vec![("file", jo(vec![
            ("data", Value::str("0123456789")),
            ("type", Value::str("text/plain")),
        ]))]))]))]));
    }
    Store { client: RUSTCRATE::test_sdk(testopts, Value::Noval) }
}

struct Answer {
    status: i64,
    headers: Value,
    body: Vec<u8>,
    record: Value,
}

impl Answer {
    fn header(&self, name: &str) -> String {
        RUSTCRATE::core::response::header_value(&self.headers, name)
    }
}

impl Store {
    fn call(&self, op: &str, way: &str, id: Option<&str>, headers: Vec<(&str, &str)>, body: Value) -> Answer {
        let utility = self.client.get_utility();
        let explain = Value::empty_map();
        let ctx = utility.make_context(
            CtxSpec {
                opname: Some(op.to_string()),
                ctrl: Some(jo(vec![("explain", explain.clone())])),
                point: Some(doc_point(way)),
                ..Default::default()
            },
            Some(&self.client.get_root_ctx()),
        );
        *ctx.op.borrow_mut() = Rc::new(Operation::new(&jo(vec![
            ("entity", Value::str("doc")),
            ("name", Value::str(op)),
            ("input", Value::str(if "load" == op { "match" } else { "data" })),
        ])));
        if let Some(id) = id {
            *ctx.reqmatch.borrow_mut() = jo(vec![("id", Value::str(id))]);
            if "load" != op {
                *ctx.reqdata.borrow_mut() = jo(vec![("id", Value::str(id))]);
            }
        } else {
            *ctx.reqdata.borrow_mut() = jo(vec![("title", Value::str("made"))]);
        }
        let h = Value::empty_map();
        for (k, v) in headers {
            setp(&h, k, Value::str(v));
        }
        let fetchdef = jo(vec![("headers", h)]);
        if !body.is_noval() {
            setp(&fetchdef, "body", body);
        }
        let out = utility.fetch(&ctx, "http://mock/doc", &fetchdef).expect("the mock answers");
        let mut bytes = Vec::new();
        if let Some(mut r) = ctx.stream_in.borrow_mut().take() {
            r.read_to_end(&mut bytes).unwrap();
        }
        let record = RUSTCRATE::call_json(&getp(&out, "json"));
        let text = format!("{}{}", vs::jsonify(&out, None), vs::jsonify(&explain, None));
        assert!(!text.contains("0123456789"), "the mock emitted the content: {}", text);
        Answer {
            status: RUSTCRATE::core::helpers::to_int(&getp(&out, "status")),
            headers: getp(&out, "headers"),
            body: bytes,
            record,
        }
    }

    fn get(&self, headers: Vec<(&str, &str)>) -> Answer {
        self.call("load", "read", Some("d1"), headers, Value::Noval)
    }

    fn put(&self, headers: Vec<(&str, &str)>, body: Value) -> Answer {
        self.call("update", "write", Some("d1"), headers, body)
    }
}

#[test]
fn feature_test_store_answers_a_slot_as_a_server_would() {
    let s = store(true);
    let whole = s.get(vec![]);
    assert_eq!((whole.status, whole.body.as_slice()), (200, &b"0123456789"[..]));
    assert_eq!(whole.header("content-length"), "10");
    assert_eq!(whole.header("accept-ranges"), "bytes");
    let etag = whole.header("etag");
    assert_eq!(etag.len(), DOC_ETAG_LEN, "a strong etag: {}", etag);
    assert!(whole.header("repr-digest").starts_with("sha-256=:"));

    for (range, status, body, cr) in [
        ("bytes=2-4", 206, "234", "bytes 2-4/10"),
        ("bytes=7-", 206, "789", "bytes 7-9/10"),
        ("bytes=-3", 206, "789", "bytes 7-9/10"),
        ("bytes=8-20", 206, "89", "bytes 8-9/10"),
        ("bytes=-20", 206, "0123456789", "bytes 0-9/10"),
        ("bytes=10-", 416, "", "bytes */10"),
        ("bytes=-0", 416, "", "bytes */10"),
        ("bytes=4-2", 200, "0123456789", ""),
        ("bytes=0-1,4-5", 200, "0123456789", ""),
    ] {
        let a = s.get(vec![("range", range)]);
        assert_eq!((a.status, String::from_utf8_lossy(&a.body).to_string(), a.header("content-range")),
            (status, body.to_string(), cr.to_string()), "{}", range);
    }
    assert_eq!(s.get(vec![("range", "bytes=2-4")]).header("content-length"), "3");

    let weak = format!("\"other\", W/{}", etag);
    for (name, value, status) in [
        ("if-none-match", etag.as_str(), 304),
        ("if-none-match", weak.as_str(), 304),
        ("if-none-match", "\"other\"", 200),
        ("if-match", "\"other\"", 412),
        ("if-match", etag.as_str(), 200),
    ] {
        assert_eq!(s.get(vec![(name, value)]).status, status, "{}: {}", name, value);
    }
    let weak_match = format!("W/{}", etag);
    assert_eq!(s.get(vec![("if-match", weak_match.as_str())]).status, 412);
    let not_modified = s.get(vec![("if-none-match", etag.as_str())]);
    assert_eq!(not_modified.header("etag"), etag);
    assert!(not_modified.header("content-type").is_empty());
    assert_eq!(s.get(vec![("range", "bytes=0-0"), ("if-range", "\"other\"")]).status, 200);
    assert_eq!(s.get(vec![("range", "bytes=0-0"), ("if-range", etag.as_str())]).status, 206);
}

#[test]
fn feature_test_store_takes_a_write_under_its_conditions() {
    let s = store(true);
    let etag = s.get(vec![]).header("etag");
    assert_eq!(s.put(vec![("if-match", "\"other\"")], Value::str("x")).status, 412);
    assert_eq!(s.put(vec![("if-none-match", "*")], Value::str("x")).status, 412);
    assert_eq!(s.put(vec![("repr-digest", "sha-256=:AAAA:")], Value::str("x")).status, 400);

    let bytes = ja(vec![Value::Num(0.0), Value::Num(255.0), Value::Num(1.0)]);
    let put = s.put(vec![("content-type", "image/png"), ("if-match", etag.as_str())], bytes);
    assert_eq!(put.status, 200);
    assert_eq!(get_str(&put.record, "id").as_deref(), Some("d1"));
    assert_eq!(getp(&put.record, "title"), Value::str("one"), "a slot write leaves the record");
    let got = s.get(vec![]);
    assert_eq!((got.body.as_slice(), got.header("content-type")), (&[0u8, 255, 1][..], "image/png".to_string()));
    assert_ne!(got.header("etag"), etag);

    // A body streamed from its plan, with its own correct digest.
    let content = b"abc".to_vec();
    let digest = format!("sha-256=:{}:", RUSTCRATE::utility::clean::base64_encode(
        ring_sha256(&content).as_slice()));
    let streamed = s.client.get_utility();
    let _ = streamed;
    let ok = s.call_with_plan(vec![("repr-digest", digest.as_str())], content.clone());
    assert_eq!(ok, 200);
    assert_eq!(s.get(vec![]).body, content);
}

fn ring_sha256(data: &[u8]) -> Vec<u8> {
    ring::digest::digest(&ring::digest::SHA256, data).as_ref().to_vec()
}

impl Store {
    fn call_with_plan(&self, headers: Vec<(&str, &str)>, content: Vec<u8>) -> i64 {
        struct Once(Vec<u8>);
        impl SourceContent for Once {
            fn kind(&self) -> &'static str { "stream" }
            fn size(&self) -> Option<u64> { None }
            fn replayable(&self) -> bool { false }
            fn open(&self, _ctx: &Context) -> Result<Box<dyn std::io::Read>, ProjectNameError> {
                Ok(Box::new(std::io::Cursor::new(self.0.clone())))
            }
        }
        let utility = self.client.get_utility();
        let ctx = utility.make_context(
            CtxSpec { opname: Some("update".into()), point: Some(doc_point("write")), ..Default::default() },
            Some(&self.client.get_root_ctx()),
        );
        *ctx.op.borrow_mut() = Rc::new(Operation::new(&jo(vec![
            ("entity", Value::str("doc")), ("name", Value::str("update")), ("input", Value::str("data")),
        ])));
        *ctx.reqmatch.borrow_mut() = jo(vec![("id", Value::str("d1"))]);
        *ctx.reqdata.borrow_mut() = jo(vec![("id", Value::str("d1"))]);
        let src = BinarySource::from_content(Rc::new(Once(content)), None, None);
        *ctx.plan.borrow_mut() = Some(Rc::new(BodyPlan::new(vec![PlanPart::Source(src)], None)));
        let h = Value::empty_map();
        for (k, v) in headers {
            setp(&h, k, Value::str(v));
        }
        let out = utility.fetch(&ctx, "http://mock/doc", &jo(vec![("headers", h)])).expect("the mock answers");
        RUSTCRATE::core::helpers::to_int(&getp(&out, "status"))
    }
}

#[test]
fn feature_test_store_misses_and_multipart() {
    let s = store(false);
    assert_eq!(s.get(vec![]).status, 404, "a slot never written");
    assert_eq!(s.get(vec![("if-match", "*")]).status, 404);
    assert_eq!(s.call("update", "write", Some("nope"), vec![], Value::str("x")).status, 404);

    let boundary = "BOUNDARYx1";
    let mut body: Vec<u8> = Vec::new();
    body.extend_from_slice(format!("--{}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"f.png\"\r\nContent-Type: image/png\r\n\r\n", boundary).as_bytes());
    body.extend_from_slice(b"\0PART");
    body.extend_from_slice(format!("\r\n--{}\r\nContent-Disposition: form-data; name=\"title\"\r\n\r\nT\r\n--{}--\r\n", boundary, boundary).as_bytes());
    let ty = format!("multipart/form-data; boundary={}", boundary);
    let made = s.call("create", "parts", None, vec![("content-type", ty.as_str())],
        ja(body.iter().map(|b| Value::Num(*b as f64)).collect()));
    assert_eq!(made.status, 200);
    let id = get_str(&made.record, "id").expect("the created record");
    let got = s.call("load", "read", Some(&id), vec![], Value::Noval);
    assert_eq!((got.body.as_slice(), got.header("content-type")), (&b"\0PART"[..], "image/png".to_string()));

    // Described, never copied.
    let view = RUSTCRATE::core::helpers::call_vfn(
        &getp(&s.client.get_utility().custom.borrow(), "testSlots"), &Value::Noval);
    let one = getp(&getp(&getp(&view, "doc"), &id), "file");
    assert_eq!(vs::keysof_vec(&one), vec!["etag".to_string(), "size".to_string(), "type".to_string()]);
}

#[test]
fn feature_test_keeps_a_record_created_where_nothing_was_seeded() {
    let client = RUSTCRATE::test_sdk(Value::Noval, Value::Noval);
    let utility = client.get_utility();
    let call = |op: &str, data: Value, mtch: Value| {
        let ctx = utility.make_context(
            CtxSpec { opname: Some(op.to_string()), point: Some(jo(vec![])), ..Default::default() },
            Some(&client.get_root_ctx()),
        );
        *ctx.op.borrow_mut() = Rc::new(Operation::new(&jo(vec![
            ("entity", Value::str("fresh")), ("name", Value::str(op)),
            ("input", Value::str(if "create" == op { "data" } else { "match" })),
        ])));
        *ctx.reqdata.borrow_mut() = data;
        *ctx.reqmatch.borrow_mut() = mtch;
        utility.fetch(&ctx, "http://mock/fresh", &Value::empty_map()).expect("the mock answers")
    };
    let made = call("create", jo(vec![("title", Value::str("kept"))]), Value::empty_map());
    let id = get_str(&RUSTCRATE::call_json(&getp(&made, "json")), "id").expect("an id");
    let found = call("load", Value::empty_map(), jo(vec![("id", Value::str(id))]));
    assert_eq!(RUSTCRATE::core::helpers::to_int(&getp(&found, "status")), 200);
}

// --- file transfers: retry, metrics, audit, validate --------------------------

struct Counted {
    data: Vec<u8>,
    replay: bool,
    opens: Rc<RefCell<usize>>,
}

impl SourceContent for Counted {
    fn kind(&self) -> &'static str {
        "stream"
    }
    fn size(&self) -> Option<u64> {
        None
    }
    fn replayable(&self) -> bool {
        self.replay
    }
    fn open(&self, _ctx: &Context) -> Result<Box<dyn std::io::Read>, ProjectNameError> {
        *self.opens.borrow_mut() += 1;
        Ok(Box::new(std::io::Cursor::new(self.data.clone())))
    }
}

fn counted_plan(replay: bool) -> (Rc<BodyPlan>, Rc<RefCell<usize>>) {
    let opens = Rc::new(RefCell::new(0));
    let src = BinarySource::from_content(
        Rc::new(Counted { data: b"streamed".to_vec(), replay, opens: opens.clone() }), None, None);
    (Rc::new(BodyPlan::new(vec![PlanPart::Source(src)], None)), opens)
}

// A server that reads each streamed body whole, answering by the list given.
fn reading_server(statuses: Vec<i64>) -> (FetcherFn, Rc<RefCell<Vec<Vec<u8>>>>) {
    let bodies: Rc<RefCell<Vec<Vec<u8>>>> = Rc::new(RefCell::new(Vec::new()));
    let seen = bodies.clone();
    let server: FetcherFn = Rc::new(move |ctx, _url, _fetchdef| {
        let mut body = Vec::new();
        let plan = ctx.plan.borrow().clone();
        if let Some(plan) = plan {
            plan.open(ctx).read_to_end(&mut body).unwrap();
        }
        seen.borrow_mut().push(body);
        let n = seen.borrow().len();
        let status = *statuses.get(n - 1).unwrap_or(&200);
        Ok(fh_response(status, jo(vec![("ok", Value::Bool(true))]), Value::Noval))
    });
    (server, bodies)
}

fn retry_with(statuses: Vec<i64>) -> (FhHarness, Rc<RefCell<Vec<Vec<u8>>>>) {
    let (server, bodies) = reading_server(statuses);
    let rf = Rc::new(RefCell::new(RetryFeature::new()));
    let h = fh_make(Some(server), vec![(fr(&rf), jo(vec![
        ("retries", Value::Num(3.0)),
        ("minDelay", Value::Num(0.0)),
        ("jitter", Value::Bool(false)),
    ]))]);
    (h, bodies)
}

#[test]
fn feature_retry_sends_a_stream_again_only_from_a_fresh_open() {
    if !fh_present(&["retry"]) {
        return;
    }
    // D1: replayable, PUT, 503, 503, 200.
    let (h, bodies) = retry_with(vec![503, 503, 200]);
    let (plan, opens) = counted_plan(true);
    let res = h.op(FhOpSpec { op: "update".into(), method: "PUT".into(), plan: Some(plan), ..Default::default() });
    assert!(res.ok, "D1: {:?}", res.err);
    assert_eq!(*opens.borrow(), 3, "D1: a fresh open per attempt");
    assert_eq!(bodies.borrow().clone(), vec![b"streamed".to_vec(); 3]);

    // D2: a stream that cannot be read again, PUT, 503.
    let (h, bodies) = retry_with(vec![503]);
    let (plan, _) = counted_plan(false);
    let res = h.op(FhOpSpec { op: "update".into(), method: "PUT".into(), plan: Some(plan), ..Default::default() });
    let err = res.err.expect("D2: refused");
    assert_eq!(err.code, "binary_source_spent");
    assert!(err.msg.contains("status 503") && err.msg.contains("cannot be sent again"), "{}", err.msg);
    let cause = std::error::Error::source(&err)
        .and_then(|c| c.downcast_ref::<ProjectNameError>())
        .expect("D2: the failure is the source");
    assert_eq!(cause.status, 503);
    assert_eq!(bodies.borrow().len(), 1);

    // D3: POST is not repeated.
    let (h, bodies) = retry_with(vec![503, 200]);
    let (plan, _) = counted_plan(true);
    let res = h.op(FhOpSpec { op: "create".into(), method: "POST".into(), plan: Some(plan), ..Default::default() });
    assert_eq!(res.result.map(|r| r.borrow().status), Some(503), "D3");
    assert_eq!(bodies.borrow().len(), 1);

    // D4: unless the idempotency key names it.
    let (h, bodies) = retry_with(vec![503, 200]);
    let (plan, _) = counted_plan(true);
    let res = h.op(FhOpSpec {
        op: "create".into(), method: "POST".into(), plan: Some(plan),
        headers: jo(vec![("Idempotency-Key", Value::str("k1"))]), ..Default::default()
    });
    assert!(res.ok, "D4");
    assert_eq!(bodies.borrow().len(), 2);

    // D5: bytes keep today's retry.
    let (h, bodies) = retry_with(vec![503, 503, 200]);
    let res = h.op(FhOpSpec { op: "create".into(), method: "POST".into(), body: Value::str("bytes"), ..Default::default() });
    assert!(res.ok, "D5");
    assert_eq!(bodies.borrow().len(), 3);
}

// An empty header option names the default header, as the idempotency
// feature reads it.
#[test]
fn feature_retry_reads_an_empty_idempotency_header_as_the_default() {
    let client = RUSTCRATE::test_sdk(Value::Noval, at_path(&jo(vec![(
        "feature",
        jo(vec![("idempotency", jo(vec![("header", Value::str(""))]))]),
    )])));
    let ctx = client.get_root_ctx();
    let write = |headers: Value| jo(vec![("method", Value::str("POST")), ("headers", headers)]);
    assert!(
        RUSTCRATE::utility::transfer::idempotent(
            &ctx, &write(jo(vec![("Idempotency-Key", Value::str("k1"))]))),
        "a write keyed under the default header may be sent again"
    );
    assert!(
        !RUSTCRATE::utility::transfer::idempotent(&ctx, &write(Value::empty_map())),
        "an unkeyed write may not"
    );
}

#[test]
fn feature_retry_never_asks_again_for_a_body_that_fails_inside() {
    if !fh_present(&["retry"]) {
        return;
    }
    // D6: the 200 is retry's to judge; its body is read after the fetch.
    struct Half(bool);
    impl std::io::Read for Half {
        fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
            if self.0 {
                return Err(std::io::Error::other("the body broke"));
            }
            self.0 = true;
            buf[0] = b'h';
            Ok(1)
        }
    }
    let calls = Rc::new(RefCell::new(0));
    let counted = calls.clone();
    let server: FetcherFn = Rc::new(move |ctx, _url, _fetchdef| {
        *counted.borrow_mut() += 1;
        *ctx.stream_in.borrow_mut() = Some(Box::new(Half(false)));
        Ok(fh_response(200, Value::Noval, Value::Noval))
    });
    let rf = Rc::new(RefCell::new(RetryFeature::new()));
    let h = fh_make(Some(server), vec![(fr(&rf), jo(vec![("minDelay", Value::Num(0.0))]))]);
    let res = h.op(FhOpSpec {
        op: "load".into(),
        ctrl: jo(vec![("transfer", jo(vec![("slot", Value::str("audio")), ("direction", Value::str("read"))]))]),
        ..Default::default()
    });
    assert!(res.ok);
    assert_eq!(*calls.borrow(), 1);
    let mut rest = Vec::new();
    let body = res.ctx.stream_in.borrow_mut().take();
    assert!(body.expect("the body").read_to_end(&mut rest).is_err(), "reading the body fails");
}

// A body the server leaves for the pipeline, counting the times it is let go.
struct LetGo(Rc<RefCell<Vec<usize>>>, usize);

impl std::io::Read for LetGo {
    fn read(&mut self, _buf: &mut [u8]) -> std::io::Result<usize> {
        Ok(0)
    }
}

impl Drop for LetGo {
    fn drop(&mut self) {
        self.0.borrow_mut()[self.1] += 1;
    }
}

// Answers by the statuses given, the last repeating, each with a body.
fn letgo_server(statuses: Vec<i64>) -> (FetcherFn, Rc<RefCell<Vec<usize>>>) {
    let released = Rc::new(RefCell::new(Vec::new()));
    let held = released.clone();
    let server: FetcherFn = Rc::new(move |ctx, _url, _fetchdef| {
        let n = held.borrow().len();
        held.borrow_mut().push(0);
        *ctx.stream_in.borrow_mut() = Some(Box::new(LetGo(held.clone(), n)));
        Ok(fh_response(statuses[n.min(statuses.len() - 1)], Value::Noval, Value::Noval))
    });
    (server, released)
}

#[test]
fn feature_retry_lets_go_of_an_answer_before_it_waits() {
    if !fh_present(&["retry"]) {
        return;
    }
    let (server, retried) = letgo_server(vec![503, 503, 200]);
    let waits = Rc::new(RefCell::new(Vec::new()));
    let (seen, at) = (retried.clone(), waits.clone());
    let sleep = Value::func(move |_i, _v, _r, _s| {
        at.borrow_mut().push(seen.borrow().clone());
        Value::Noval
    });
    let rf = Rc::new(RefCell::new(RetryFeature::new()));
    let h = fh_make(Some(server), vec![(fr(&rf), jo(vec![
        ("retries", Value::Num(3.0)),
        ("minDelay", Value::Num(10.0)),
        ("jitter", Value::Bool(false)),
        ("sleep", sleep),
    ]))]);
    let res = h.op(opspec("load"));
    assert!(res.ok, "{:?}", res.err.map(|e| e.msg));

    let (server, spent) = letgo_server(vec![503]);
    let rf = Rc::new(RefCell::new(RetryFeature::new()));
    let h = fh_make(Some(server), vec![(fr(&rf), jo(vec![("minDelay", Value::Num(0.0))]))]);
    let (plan, _) = counted_plan(false);
    let res = h.op(FhOpSpec { op: "update".into(), method: "PUT".into(), plan: Some(plan), ..Default::default() });
    assert_eq!(fh_err_code(&res.err), "binary_source_spent");

    let (server, aborted) = letgo_server(vec![503]);
    let rf = Rc::new(RefCell::new(RetryFeature::new()));
    let h = fh_make(Some(server), vec![(fr(&rf), jo(vec![
        ("minDelay", Value::Num(20000.0)),
        ("maxDelay", Value::Num(20000.0)),
        ("jitter", Value::Bool(false)),
    ]))]);
    let started = std::time::Instant::now();
    let res = h.op(cancelled_op());
    assert_aborted(&res, started);

    assert_eq!(
        format!("waits {:?}, retried {:?}, spent {:?}, aborted {:?}",
            waits.borrow(), retried.borrow(), spent.borrow(), aborted.borrow()),
        "waits [[1], [1, 1]], retried [1, 1, 0], spent [1], aborted [1]",
        "the body of each answer retry does not hand on is let go before its wait"
    );
}

#[test]
fn feature_metrics_and_audit_count_the_bytes_a_transfer_moved() {
    if !fh_present(&["metrics", "audit"]) {
        return;
    }
    let mf = Rc::new(RefCell::new(MetricsFeature::new()));
    let af = Rc::new(RefCell::new(AuditFeature::new()));
    let server: FetcherFn = Rc::new(move |ctx, _url, _fetchdef| {
        if let Some(t) = ctx.transfer() {
            let mut t = t.borrow_mut();
            if "read" == t.direction && "first" == t.slot {
                t.attempt = 1;
                t.count = 5;
            } else if "handed" == t.slot {
                t.attempt = 1;
                t.streamed = true;
            } else if "read" == t.direction {
                t.bytes = Some(b"abc".to_vec());
            }
        }
        Ok(fh_response(200, jo(vec![("id", Value::str("p1"))]), Value::Noval))
    });
    let h = fh_make(Some(server), vec![(fr(&mf), Value::Noval), (fr(&af), Value::Noval)]);
    let transfer = |slot: &str, way: &str| jo(vec![("transfer", jo(vec![
        ("slot", Value::str(slot)), ("direction", Value::str(way)),
    ]))]);
    h.op(FhOpSpec { entity: "episode".into(), op: "load".into(), ctrl: transfer("first", "read"), ..Default::default() });
    h.op(FhOpSpec { entity: "episode".into(), op: "load".into(), ctrl: transfer("audio", "read"), ..Default::default() });
    h.op(FhOpSpec {
        entity: "episode".into(), op: "update".into(), ctrl: transfer("audio", "write"),
        body: Value::str("wxyz"), ..Default::default()
    });
    h.op(FhOpSpec { entity: "episode".into(), op: "list".into(), ..Default::default() });
    h.op(FhOpSpec { entity: "episode".into(), op: "load".into(), ctrl: transfer("handed", "read"), ..Default::default() });

    let m = mf.borrow();
    assert_eq!(m.total.bytes, Some((8, 4)));
    assert_eq!(m.ops.get("episode.load").and_then(|b| b.bytes), Some((8, 0)));
    assert_eq!(m.ops.get("episode.list").map(|b| b.bytes), Some(None), "a bucket with no transfer keeps its shape");

    let a = af.borrow();
    let rows: Vec<(String, Value, Value)> = a.records.iter()
        .map(|r| (get_str(r, "op").unwrap_or_default(), getp(r, "slot"), getp(r, "bytes"))).collect();
    assert_eq!(rows, vec![
        ("load".to_string(), Value::str("first"), Value::Num(5.0)),
        ("load".to_string(), Value::str("audio"), Value::Num(3.0)),
        ("update".to_string(), Value::str("audio"), Value::Num(4.0)),
        ("list".to_string(), Value::Noval, Value::Noval),
        ("load".to_string(), Value::str("handed"), Value::Noval),
    ]);
    assert_eq!(getp(a.records.last().unwrap(), "streamed"), Value::Bool(true), "a stream is recorded as handed over");
}

#[test]
fn feature_validate_checks_a_binary_field_as_content() {
    if !fh_present(&["validate"]) {
        return;
    }
    use RUSTCRATE::feature::validate::lifted_content;
    let client = RUSTCRATE::test_sdk(Value::Noval, Value::Noval);
    let check = |lifted: Option<Vec<(String, Lifted)>>, strict: bool| -> (Vec<String>, Value) {
        let ctx = client.get_utility().make_context(CtxSpec::default(), Some(&client.get_root_ctx()));
        *ctx.sources.borrow_mut() = lifted;
        let mut spec = jo(vec![
            ("title", Value::str("`$STRING`")),
            ("audio", Value::str("`$STRING`")),
        ]);
        if !strict {
            setp(&spec, "`$OPEN`", Value::Bool(true));
        }
        let payload = jo(vec![("title", Value::str("t"))]);
        let (checked, mut errs) = lifted_content(&ctx, &spec, &payload);
        spec = checked;
        let collector = Value::empty_list();
        let injdef = vs::InjectDef { errs: Some(collector.clone()), ..Default::default() };
        let _ = vs::validate(&payload, &spec, Some(&injdef));
        if let Value::List(l) = &collector {
            errs.extend(l.borrow().iter().map(|e| vs::stringify(e, None, false)));
        }
        (errs, payload)
    };
    let src = || Lifted::Source(BinarySource::bytes(b"\0secret-bytes".to_vec(), None, None));
    for strict in [false, true] {
        let (errs, payload) = check(Some(vec![("audio".into(), src())]), strict);
        assert!(errs.is_empty(), "F1: {:?}", errs);
        assert!(!vs::jsonify(&payload, None).contains("secret-bytes"), "F5: the content reached the payload");
    }
    let (errs, _) = check(Some(vec![
        ("audio".into(), src()),
        ("audio".into(), Lifted::Data(Value::str("text"))),
    ]), false);
    assert!(errs.is_empty(), "F2: {:?}", errs);
    let (errs, _) = check(Some(vec![("audio".into(), Lifted::Data(Value::Num(7.0)))]), false);
    assert!(errs.iter().any(|e| e.contains("audio to be file content")), "F3: {:?}", errs);
    let (errs, _) = check(None, false);
    assert!(errs.iter().any(|e| e.contains("audio")), "F4: {:?}", errs);
}

#[test]
fn feature_validate_tells_its_callback_of_a_wrong_file_once_and_masked() {
    if !fh_present(&["validate"]) {
        return;
    }
    use RUSTCRATE::feature::validate::ValidateFeature;
    use RUSTCRATE::Feature;
    let client = RUSTCRATE::test_sdk(Value::Noval, Value::Noval);
    for mode in ["throw", "report"] {
        for (title, count) in [(Value::str("t"), 1), (Value::Num(5.0), 2)] {
            let seen: Rc<RefCell<Vec<Value>>> = Rc::new(RefCell::new(Vec::new()));
            let told = seen.clone();
            let ctx = client.get_utility().make_context(CtxSpec {
                opname: Some("create".into()),
                reqdata: Some(jo(vec![("title", title), ("password", Value::str("hunter22"))])),
                ..CtxSpec::default()
            }, Some(&client.get_root_ctx()));
            *ctx.op.borrow_mut() = Rc::new(Operation::new(&jo(vec![
                ("entity", Value::str("episode")), ("name", Value::str("create")),
            ])));
            *ctx.sources.borrow_mut() = Some(vec![("audio".into(), Lifted::Data(Value::Num(7.0)))]);
            let mut f = ValidateFeature::new();
            f.init(&ctx, &jo(vec![
                ("active", Value::Bool(true)),
                ("mode", Value::str(mode)),
                ("onInvalid", vfn(move |report: &Value| {
                    told.borrow_mut().push(report.clone());
                    Value::Noval
                })),
            ]));
            f.spec = jo(vec![("episode", jo(vec![("op", jo(vec![("create", jo(vec![
                ("`$OPEN`", Value::Bool(true)),
                ("title", Value::str("`$STRING`")),
                ("audio", Value::str("`$STRING`")),
            ]))]))]))]);
            f.pre_spec(&ctx);
            assert_eq!(ctx.out_get("spec").is_none(), "report" == mode, "{}", mode);
            let seen = seen.borrow();
            assert_eq!(seen.len(), 1, "{}", mode);
            let errs: Vec<String> = match getp(&seen[0], "errs") {
                Value::List(l) => l.borrow().iter().map(|e| vs::stringify(e, None, false)).collect(),
                _ => vec![],
            };
            assert_eq!(errs.len(), count, "{}: {:?}", mode, errs);
            assert!(errs[0].contains("audio to be file content"), "{:?}", errs);
            assert_eq!(get_str(&getp(&seen[0], "data"), "password"), Some("[redacted]".to_string()));
        }
    }
}

#[test]
fn feature_validate_holds_an_action_to_what_its_own_route_takes() {
    if !fh_present(&["validate"]) {
        return;
    }
    use RUSTCRATE::feature::validate::ValidateFeature;
    use RUSTCRATE::Feature;
    let client = RUSTCRATE::test_sdk(Value::Noval, Value::Noval);
    let mut f = ValidateFeature::new();
    f.init(&client.get_root_ctx(), &jo(vec![("active", Value::Bool(true))]));
    f.spec = jo(vec![("episode", jo(vec![
        ("op", jo(vec![("create", jo(vec![
            ("`$OPEN`", Value::Bool(true)),
            ("title", Value::str("`$STRING`")),
        ]))])),
        ("action", jo(vec![("create", jo(vec![("publish", jo(vec![
            ("title", Value::str("`$ANY`")),
            ("shelf", Value::str("`$STRING`")),
        ]))]))])),
    ]))]);
    for (action, given, lacks) in [
        ("publish", "shelf", ""), ("publish", "title", "shelf"), ("", "shelf", "title"), ("copy", "title", ""),
    ] {
        let ctx = client.get_utility().make_context(CtxSpec {
            opname: Some("create".into()),
            reqdata: Some(jo(vec![(given, Value::str("a"))])),
            ..CtxSpec::default()
        }, Some(&client.get_root_ctx()));
        *ctx.op.borrow_mut() = Rc::new(Operation::new(&jo(vec![
            ("entity", Value::str("episode")), ("name", Value::str("create")),
        ])));
        if !action.is_empty() {
            *ctx.point.borrow_mut() = jo(vec![("select", jo(vec![("$action", Value::str(action))]))]);
        }
        f.pre_spec(&ctx);
        let said = match ctx.out_get("spec") {
            Some(RUSTCRATE::core::types::OutVal::Err(err)) => err.to_string(),
            _ => String::new(),
        };
        assert_eq!(lacks.is_empty(), said.is_empty(), "{} given {}: {}", action, given, said);
        assert!(lacks.is_empty() || said.contains(&format!("field {}", lacks)), "{}", said);
    }
}

#[test]
fn feature_validate_takes_a_byte_list_in_a_binary_field_as_content() {
    if !fh_present(&["validate"]) {
        return;
    }
    use RUSTCRATE::bytes_value;
    use RUSTCRATE::feature::validate::lifted_content;
    let client = RUSTCRATE::test_sdk(Value::Noval, Value::Noval);
    let check = |lifted: Vec<(String, Lifted)>| -> (Vec<String>, Value) {
        let ctx = client.get_utility().make_context(CtxSpec::default(), Some(&client.get_root_ctx()));
        *ctx.sources.borrow_mut() = Some(lifted);
        let payload = jo(vec![]);
        let (spec, mut errs) = lifted_content(&ctx, &jo(vec![("audio", Value::str("`$STRING`"))]), &payload);
        let collector = Value::empty_list();
        let injdef = vs::InjectDef { errs: Some(collector.clone()), ..Default::default() };
        let _ = vs::validate(&payload, &spec, Some(&injdef));
        if let Value::List(l) = &collector {
            errs.extend(l.borrow().iter().map(|e| vs::stringify(e, None, false)));
        }
        (errs, getp(&payload, "audio"))
    };
    let data = |value: Value| vec![("audio".to_string(), Lifted::Data(value))];
    let source = |bytes: &[u8]| BinarySource::bytes(bytes.to_vec(), None, None);

    let (errs, desc) = check(data(bytes_value(b"\0secret-bytes")));
    assert!(errs.is_empty(), "F7: {:?}", errs);
    assert_eq!(desc, source(b"\0secret-bytes").to_value(), "F7: described as the same bytes in a source");

    let (errs, desc) = check(vec![
        ("audio".into(), Lifted::Source(source(b"RIFF"))),
        ("audio".into(), Lifted::Data(Value::list(vec![bytes_value(&[0, 0]), Value::str("text")]))),
    ]);
    assert!(errs.is_empty(), "F8: {:?}", errs);
    assert_eq!(desc, Value::list(vec![
        source(b"RIFF").to_value(), source(&[0, 0]).to_value(), source(b"text").to_value(),
    ]), "F8");

    let (errs, desc) = check(data(bytes_value(b"")));
    assert!(errs.is_empty(), "F9: {:?}", errs);
    assert_eq!(desc, source(b"").to_value(), "F9: no bytes are an empty file");

    let (errs, _) = check(data(Value::list(vec![Value::Num(1.0), Value::Num(256.0)])));
    assert!(errs.iter().any(|e| e.contains("audio to be file content")), "F10: {:?}", errs);
}

#[test]
fn feature_lift_refuses_a_source_in_a_field_not_binary() {
    let client = RUSTCRATE::test_sdk(Value::Noval, Value::Noval);
    let ctx = client.get_utility().make_context(CtxSpec {
        point: Some(doc_point("parts")),
        ..Default::default()
    }, Some(&client.get_root_ctx()));
    ctx.passed.borrow_mut().push(("title".to_string(), BinarySource::bytes(b"x".to_vec(), None, None)));
    let err = RUSTCRATE::utility::binary::lift_sources(&ctx).err().expect("F6: refused");
    assert_eq!(err.code, "binary_source_refused");
}

// --- the origins of the API ---------------------------------------------------

#[test]
fn feature_cost_ratelimit_and_cache_leave_a_bare_request_out_of_what_they_count() {
    if !fh_present(&["cost", "ratelimit", "cache"]) {
        return;
    }
    let world = World::new();
    let cost = Rc::new(RefCell::new(CostFeature::new()));
    let rate = Rc::new(RefCell::new(RatelimitFeature::new()));
    let cache = Rc::new(RefCell::new(CacheFeature::new()));
    let features = vec![
        (fr(&cost), jo(vec![("header", Value::str("x-cost"))])),
        (fr(&rate), jo(vec![("rate", Value::Num(100.0)), ("burst", Value::Num(3.0))])),
        (fr(&cache), jo(vec![("ttl", Value::Num(10000.0))])),
    ];
    let sent: Rc<RefCell<Vec<&str>>> = Default::default();
    let calls = sent.clone();
    let transport: FetcherFn = Rc::new(move |_, _, def| {
        calls.borrow_mut().push(if is_bare(def) { "bare" } else { "api" });
        Ok(priced())
    });
    let stack = Stack::new(&world, Case { features, transport: Some(transport), ..Default::default() });
    let counted = || {
        let (cost, rate, cache) = (cost.borrow(), rate.borrow(), cache.borrow());
        let (cost, cache) = (cost.track.borrow(), cache.track.borrow());
        let spent = rate.track.borrow().tokens < 3.0;
        (cost.attempts, get_str(&cost.last, "source"), spent, cache.miss, cache.hit)
    };
    for _ in 0..2 {
        let given = jo(vec![("method", Value::str("GET"))]);
        let file = format!("{}/file", world.declared);
        assert_eq!(status_of(&bare_request(&stack.ctx(Value::Noval), &file, &given, None)), 200);
    }
    assert_eq!(*sent.borrow(), vec!["bare", "bare"]);
    assert_eq!(counted(), (0, None, false, 0, 0));
    for _ in 0..2 {
        assert_eq!(status_of(&stack.get(Value::Noval, &format!("{}/ok", world.api))), 200);
    }
    assert_eq!(*sent.borrow(), vec!["bare", "bare", "api"]);
    assert_eq!(counted(), (1, Some("header".to_string()), true, 1, 1));
}

fn pricing() -> (Rc<RefCell<CostFeature>>, Value) {
    let options = jo(vec![("header", Value::str("x-cost")), ("unit", Value::Num(1.0))]);
    (Rc::new(RefCell::new(CostFeature::new())), options)
}

fn priced_by(cost: &Rc<RefCell<CostFeature>>) -> Option<String> {
    get_str(&cost.borrow().track.borrow().last, "source")
}

#[test]
fn feature_cost_reads_a_price_only_from_an_answer_on_the_apis_origins() {
    if !fh_present(&["cost"]) {
        return;
    }
    let world = World::new();
    for (path, declares, source) in
        [("/up", true, "header"), ("/up-other", true, "unit"), ("/up", false, "unit")]
    {
        let (cost, options) = pricing();
        let stack = Stack::new(&world, Case { features: vec![(fr(&cost), options)], ..Default::default() });
        let point = if declares { declaring(&world.declared) } else { Value::empty_map() };
        assert_eq!(status_of(&stack.get(point, &format!("{}{}", world.api, path))), 200);
        assert_eq!(priced_by(&cost).as_deref(), Some(source), "{} {}", path, declares);
    }
}

#[test]
fn feature_cost_reads_a_price_from_an_answer_that_names_no_origin() {
    if !fh_present(&["cost"]) {
        return;
    }
    let world = World::new();
    for base in ["", world.api.as_str()] {
        let (cost, options) = pricing();
        let case = Case {
            features: vec![(fr(&cost), options)],
            transport: Some(Rc::new(|_, _, _| Ok(priced()))),
            options: Some(jo(vec![("base", Value::str(base))])),
            ..Default::default()
        };
        let stack = Stack::new(&world, case);
        assert_eq!(status_of(&stack.get(Value::Noval, "/planet/p01")), 200);
        assert_eq!(priced_by(&cost).as_deref(), Some("header"), "{:?}", base);
    }
}

#[test]
fn feature_cost_behind_the_cache_reads_no_price_from_another_origins_answer() {
    if !fh_present(&["cache", "cost"]) {
        return;
    }
    let world = World::new();
    let cache = Rc::new(RefCell::new(CacheFeature::new()));
    let (cost, options) = pricing();
    let features = vec![
        (fr(&cache), jo(vec![("ttl", Value::Num(10000.0))])),
        (fr(&cost), options),
    ];
    let stack = Stack::new(&world, Case { features, ..Default::default() });
    for round in ["stored", "replayed"] {
        let url = format!("{}/up-other", world.api);
        let answer = stack.get(declaring(&world.declared), &url);
        assert_eq!(status_of(&answer), 200, "{}", round);
        let from = get_str(&answer.unwrap_or(Value::Noval), "url");
        assert_eq!(from, Some(format!("{}/landed", world.otherhost)), "{}", round);
        assert_eq!(priced_by(&cost).as_deref(), Some("unit"), "{}", round);
    }
    let track = cache.borrow().track.clone();
    assert_eq!((track.borrow().miss, track.borrow().hit), (1, 1));
}
