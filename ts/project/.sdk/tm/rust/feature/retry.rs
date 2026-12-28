
use std::cell::RefCell;
use std::rc::Rc;

use crate::core::context::Context;
use crate::core::error::ProjectNameError;
use crate::core::helpers::{now_ms, rand_int};
use crate::core::types::{Feature, FetcherFn};
use crate::feature::support::*;
use crate::utility::voxgigstruct::Value;

#[derive(Default)]
pub struct RetryTrack {
    // Activity tracking (mirrors the ts client._retry record).
    pub attempts: i64,
    pub retries: Vec<Value>,
}

pub struct RetryFeature {
    pub name: String,
    pub active: bool,
    pub add_opts: Option<Value>,
    options: Value,
    pub track: Rc<RefCell<RetryTrack>>,
}

impl RetryFeature {
    pub fn new() -> RetryFeature {
        RetryFeature {
            name: "retry".to_string(),
            active: true,
            add_opts: None,
            options: Value::Noval,
            track: Rc::new(RefCell::new(RetryTrack::default())),
        }
    }
}

impl Feature for RetryFeature {
    fn name(&self) -> String {
        self.name.clone()
    }
    fn active(&self) -> bool {
        self.active
    }
    fn add_options(&self) -> Option<Value> {
        self.add_opts.clone()
    }

    fn init(&mut self, ctx: &Rc<Context>, options: &Value) {
        self.options = options.clone();
        self.active = fopt_bool(options, "active", false);

        if !self.active {
            return;
        }

        let util = ctx.util();
        let inner: FetcherFn = util.fetcher.borrow().clone();
        let track = self.track.clone();
        let options = options.clone();

        *util.fetcher.borrow_mut() = Rc::new(move |ctx2, url, fetchdef| {
            with_retry(&track, &options, ctx2, url, fetchdef, &inner)
        });
    }
}

fn with_retry(
    track: &Rc<RefCell<RetryTrack>>,
    options: &Value,
    ctx: &Rc<Context>,
    url: &str,
    fetchdef: &Value,
    inner: &FetcherFn,
) -> Result<Value, ProjectNameError> {
    let max = fopt_int(options, "retries", 2);
    let min_delay = fopt_int(options, "minDelay", 50);
    let max_delay = fopt_int(options, "maxDelay", 2000);
    let factor = fopt_num(options, "factor", 2.0);

    let mut attempt: i64 = 0;

    loop {
        let out = inner(ctx, url, fetchdef);

        if fcancelled(fetchdef) || !retryable(options, &out) || attempt >= max {
            // Out of attempts (or not retryable): return the last
            // response/error as-is to preserve pipeline semantics.
            return out;
        }

        // A streamed body is sent again only from a fresh open of its plan,
        // and only where the method may be repeated; nothing buffers it.
        let plan = ctx.plan.borrow().clone();
        if let Some(plan) = plan {
            if !crate::utility::transfer::idempotent(ctx, fetchdef) {
                return out;
            }
            if !plan.replayable() {
                *ctx.stream_in.borrow_mut() = None;
                return Err(spent(ctx, &out));
            }
        }

        let wait = backoff(options, &out, attempt, min_delay, max_delay, factor);
        track_attempt(ctx, track, options, attempt + 1, &out, wait);
        // The body of an answer not handed on goes now, not when the next
        // answer replaces it.
        *ctx.stream_in.borrow_mut() = None;
        if fwait(options, fetchdef, wait) {
            return Err(ctx.make_error("request_aborted", "request aborted"));
        }
        attempt += 1;
    }
}

/// The SDK's own refusals: another attempt would be refused the same way.
const REFUSED: [&str; 14] = [
    "binary_redirect_refused",
    "binary_source_refused",
    "binary_source_spent",
    "fetch_getonly_block",
    "fetch_invalid",
    "fetch_mode_block",
    "fetch_no_client",
    "fetch_test_block",
    "fetch_tls",
    "hmac_body",
    "hmac_credential",
    "hmac_digest",
    "hmac_secret",
    "request_aborted",
];

fn retryable(options: &Value, out: &Result<Value, ProjectNameError>) -> bool {
    let res = match out {
        Err(e) => return !REFUSED.contains(&e.code.as_str()),
        Ok(r) => r,
    };
    if res.is_noval() || res.is_null() {
        return true;
    }
    let status = match fres_status(res) {
        Some(s) => s,
        None => return false,
    };
    let statuses: Vec<i64> = match fopt_list(options, "statuses") {
        Value::List(l) => l
            .borrow()
            .iter()
            .filter_map(|v| match v {
                Value::Num(n) => Some(*n as i64),
                _ => None,
            })
            .collect(),
        _ => vec![408, 425, 429, 500, 502, 503, 504],
    };
    statuses.contains(&status)
}

fn backoff(
    options: &Value,
    out: &Result<Value, ProjectNameError>,
    attempt: i64,
    min_delay: i64,
    max_delay: i64,
    factor: f64,
) -> i64 {
    // A server-provided Retry-After wins over the computed backoff.
    if let Ok(res) = out {
        if let Some(ra) = retry_after(res) {
            return ra.min(max_delay);
        }
    }
    let base = (min_delay as f64) * factor.powf(attempt as f64);
    let jitter = if fopt_bool(options, "jitter", true) && min_delay > 0 {
        rand_int(min_delay)
    } else {
        0
    };
    let wait = base as i64 + jitter;
    wait.min(max_delay)
}

fn retry_after(res: &Value) -> Option<i64> {
    retry_after_ms(&fres_header(res, "retry-after")?, now_ms())
}

/// RFC 9110 Retry-After: delay-seconds or an IMF-fixdate, else None.
pub fn retry_after_ms(value: &str, now: i64) -> Option<i64> {
    let s = value.trim_matches(|c| c == ' ' || c == '\t').as_bytes();
    if !s.is_empty() && s.iter().all(u8::is_ascii_digit) {
        let seconds = s.iter().fold(0i64, |n, c| {
            (n * 10 + (c - b'0') as i64).min(i64::MAX / 10_000)
        });
        return Some(seconds * 1000);
    }
    let text = |from: usize, to: usize| std::str::from_utf8(&s[from..to]).unwrap_or("");
    let num = |from: usize, to: usize| -> i64 {
        if s[from..to].iter().all(u8::is_ascii_digit) {
            text(from, to).parse().unwrap_or(-1)
        } else {
            -1
        }
    };
    if s.len() != 29
        || text(3, 5) != ", "
        || s[7] != b' '
        || s[11] != b' '
        || s[16] != b' '
        || s[19] != b':'
        || s[22] != b':'
        || text(25, 29) != " GMT"
        || !["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"].contains(&text(0, 3))
    {
        return None;
    }
    let months = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
    ];
    let m = months.iter().position(|&m| m == text(8, 11))? as i64 + 1;
    let (day, year, hour, min, sec) = (
        num(5, 7),
        num(12, 16),
        num(17, 19),
        num(20, 22),
        num(23, 25),
    );
    if !(1..=31).contains(&day)
        || year < 0
        || !(0..=23).contains(&hour)
        || !(0..=59).contains(&min)
        || !(0..=60).contains(&sec)
    {
        return None;
    }
    let y = if m <= 2 { year - 1 } else { year };
    let era = y.div_euclid(400);
    let yoe = y - era * 400;
    let doy = (153 * ((m + 9) % 12) + 2) / 5 + day - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    let days = era * 146097 + doe - 719468;
    let at = (((days * 24 + hour) * 60 + min) * 60 + sec) * 1000;
    Some((at - now).max(0))
}

fn track_attempt(
    ctx: &Rc<Context>,
    track: &Rc<RefCell<RetryTrack>>,
    options: &Value,
    attempt: i64,
    out: &Result<Value, ProjectNameError>,
    wait: i64,
) {
    let mut t = track.borrow_mut();
    t.attempts += 1;

    let entry = Value::empty_map();
    crate::core::helpers::setp(&entry, "attempt", Value::Num(attempt as f64));
    crate::core::helpers::setp(&entry, "wait", Value::Num(wait as f64));
    match out {
        Ok(res) => {
            if let Some(status) = fres_status(res) {
                crate::core::helpers::setp(&entry, "status", Value::Num(status as f64));
            }
        }
        Err(e) => {
            crate::core::helpers::setp(&entry, "error", Value::str(ctx.util().clean_str(ctx, &e.msg)));
        }
    }
    t.retries.push(entry);
    let max = fopt_int(options, "max", 1000).max(0) as usize;
    while t.retries.len() > max {
        t.retries.remove(0);
    }
}

fn spent(ctx: &Rc<Context>, out: &Result<Value, ProjectNameError>) -> ProjectNameError {
    let (failed, cause) = match out {
        Err(e) => (e.msg.clone(), e.clone()),
        Ok(res) => {
            let status = fres_status(res).unwrap_or(-1);
            let mut failure = ProjectNameError::new("request_status", &format!("status {}", status));
            failure.status = status;
            (format!("status {}", status), failure)
        }
    };
    let mut err = ctx.make_error(
        "binary_source_spent",
        &format!(
            "The request failed ({}) and is not retried: its body is a stream, which cannot be sent again.",
            failed
        ),
    );
    err.cause = Some(Rc::new(cause));
    err
}
