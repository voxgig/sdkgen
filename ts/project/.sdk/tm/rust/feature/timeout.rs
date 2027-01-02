
use std::cell::{Cell, RefCell};
use std::rc::Rc;
use std::time::{Duration, Instant};

use crate::core::context::Context;
use crate::core::error::ProjectNameError;
use crate::core::helpers::{cancelled, getp, setp, vfn};
use crate::core::types::{Feature, FetcherFn};
use crate::feature::support::*;
use crate::utility::prepare_headers::copied;
use crate::utility::transfer::transfer_of;
use crate::utility::voxgigstruct::Value;

#[derive(Default)]
pub struct TimeoutTrack {
    // Activity tracking (mirrors the ts client._timeout record).
    pub count: i64,
    pub ms: i64,
}

pub struct TimeoutFeature {
    pub name: String,
    pub active: bool,
    pub add_opts: Option<Value>,
    options: Value,
    pub track: Rc<RefCell<TimeoutTrack>>,
}

impl TimeoutFeature {
    pub fn new() -> TimeoutFeature {
        TimeoutFeature {
            name: "timeout".to_string(),
            active: true,
            add_opts: None,
            options: Value::Noval,
            track: Rc::new(RefCell::new(TimeoutTrack::default())),
        }
    }
}

impl Feature for TimeoutFeature {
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
            with_timeout(&track, &options, ctx2, url, fetchdef, &inner)
        });
    }
}

fn with_timeout(
    track: &Rc<RefCell<TimeoutTrack>>,
    options: &Value,
    ctx: &Rc<Context>,
    url: &str,
    fetchdef: &Value,
    inner: &FetcherFn,
) -> Result<Value, ProjectNameError> {
    // A file transfer is held to its connect and idle limits by the
    // transport itself, never to a deadline on the whole exchange.
    if let Some(transfer) = transfer_of(ctx) {
        let over = Rc::new(Cell::new(false));
        let outer = transfer.borrow_mut().over.replace(over.clone());
        let out = inner(ctx, url, &ending(fetchdef, move || over.get()));
        transfer.borrow_mut().over = outer;
        return out;
    }

    let ms = fopt_int(options, "ms", 30000);
    if ms <= 0 {
        return inner(ctx, url, fetchdef);
    }

    let now = fopt_now(options);
    let start = now();
    let until = Instant::now() + Duration::from_millis(ms as u64);
    let outer = ctx.until.replace(Some(until));
    let out = inner(ctx, url, &ending(fetchdef, move || until <= Instant::now()));
    ctx.until.set(outer);

    // The transport gives up at the deadline itself.
    if now() - start > ms || (out.is_err() && until <= Instant::now()) {
        let mut t = track.borrow_mut();
        t.count += 1;
        t.ms = ms;
        return Err(ctx.make_error(
            "timeout",
            &format!("Request exceeded timeout of {}ms", ms),
        ));
    }

    out
}

// The definition with a signal that is done as well once the time is over, so
// that a retry beneath neither waits nor sends again.
fn ending(fetchdef: &Value, over: impl Fn() -> bool + 'static) -> Value {
    let signal = getp(fetchdef, "signal");
    let def = copied(fetchdef);
    setp(&def, "signal", vfn(move |_| Value::Bool(over() || cancelled(&signal))));
    def
}
