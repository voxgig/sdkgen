// The binary feature's resume plugin: a save() that survives a broken body,
// asked again from the verified offset with If-Range, and the token of a
// partial it keeps. It reaches the feature only through the values the
// feature hands it.

use std::cell::RefCell;
use std::collections::BTreeMap;
use std::io::Read;
use std::rc::Rc;

use crate::core::context::Context;
use crate::core::control::{tick, DigestInfo, ResumeToken, Transfer, TransferInfo};
use crate::core::error::ProjectNameError;
use crate::core::helpers::{get_str, getp, setp};
use crate::core::response::{header_value, Response};
use crate::feature::binary::{ChunkSink, Expect, Hasher, Owner, ResumeEnv, ResumePlugin};
use crate::utility::binary::{aborted, sdk_error};
use crate::utility::option::feature_path;
use crate::utility::transfer::{answered_file, body_failure, content_coding, content_range, numeric_option, stopped};
use crate::utility::voxgigstruct::Value;

type Res<T> = Result<T, ProjectNameError>;

const ATTEMPTS: u64 = 5;

// Failures another attempt cannot mend.
const FINAL: [&str; 10] = [
    "binary_truncated", "binary_too_large", "binary_digest_mismatch", "binary_type_unexpected",
    "binary_changed", "binary_range_ignored", "binary_resume_invalid", "binary_path_refused",
    "binary_exists", "request_aborted",
];

fn err(code: &str, msg: &str) -> ProjectNameError {
    ProjectNameError::new(code, msg)
}

fn invalid(why: &str) -> ProjectNameError {
    err("binary_resume_invalid", &format!("The resume token does not fit this download: {}.", why))
}

fn not_base64(algorithm: &str) -> ProjectNameError {
    err("binary_digest_mismatch", &format!("The server's {} digest is not a base64 value.", algorithm))
}

// Only a strong validator names one version of a file.
fn strong(etag: &str) -> bool {
    let t = etag.trim();
    2 <= t.len() && t.starts_with('"') && t.ends_with('"') && !t[1..t.len() - 1].contains('"')
}

// A partial answer that continues a partial file: the same strong validator,
// from the offset, to the end of the file. The file's length, or None where it
// does not continue; one not yet known is the answer's. The token's first
// answer and a resume inside one save() are both held to it.
fn continues(res: &Response, offset: u64, total: Option<u64>, etag: &str) -> Option<u64> {
    let (first, last, answered) = content_range(&header_value(&res.headers, "content-range"))?;
    if 206 != res.status || !strong(etag) || header_value(&res.headers, "etag").trim() != etag || first != offset {
        return None;
    }
    let end = total.or(answered).unwrap_or(last + 1);
    (total.map_or(true, |t| answered == Some(t)) && last + 1 == end).then_some(end)
}

fn sha256_form(text: &str) -> bool {
    let b = text.as_bytes();
    44 == b.len() && b'=' == b[43] && b[..43].iter().all(|c| c.is_ascii_alphanumeric() || b'+' == *c || b'/' == *c)
}

// A failure while reading, and whether another attempt can mend it.
struct Failure {
    err: ProjectNameError,
    resumable: bool,
}

// A continuation's own digest: of its part, never of the file.
struct Part {
    algorithm: String,
    value: String,
    hash: Option<Box<dyn Hasher>>,
}

struct Run<'a> {
    env: &'a ResumeEnv,
    ctx: &'a Rc<Context>,
    transfer: &'a Rc<RefCell<Transfer>>,
    out: Box<dyn ChunkSink>,
    // The answer being read; dropping it lets its connection go.
    body: Option<Box<dyn Read>>,
    etag: String,
    total: Option<u64>,
    offset: u64,
    cap: Option<u64>,
    cap_name: String,
    hash: Option<Box<dyn Hasher>>,
    part: Option<Part>,
}

impl<'a> Run<'a> {
    fn cancelled(&self) -> bool {
        self.transfer.borrow().cancelled()
    }

    fn hasher(&self, algorithm: &str) -> Option<Box<dyn Hasher>> {
        self.env.digest.as_ref().map(|p| p.hasher(algorithm))
    }

    // A final failure: the partial kept with its token where the call asked
    // and a resume could mend it, else removed.
    fn fail(&mut self, e: ProjectNameError) -> ProjectNameError {
        let mut e = stopped(e, self.offset, self.total);
        self.body = None;
        let (keep_partial, slot) = {
            let t = self.transfer.borrow();
            (t.keep_partial, t.slot.clone())
        };
        // A partial is kept only while it holds exactly the bytes its token binds.
        let keep = keep_partial
            && 0 < self.offset
            && self.offset == self.out.size()
            && strong(&self.etag)
            && self.total.map_or(false, |t| self.offset < t)
            && "binary_digest_mismatch" != e.code;
        if keep {
            self.out.keep();
            let token = ResumeToken {
                entity: self.env.owner.entity.clone(),
                matched: self.env.owner.matched.clone(),
                slot,
                part: self.out.part(),
                offset: self.offset,
                size: self.total.unwrap_or_default(),
                etag: self.etag.clone(),
                sha256: self.out.sha256(),
            };
            self.env.keep_token(token.clone());
            e.resume = Some(token);
        } else {
            self.out.abort();
            self.env.drop_token(&slot, &self.out.part());
        }
        e
    }

    // The Content-Digest a continuation offers, checked over its own bytes.
    fn part_of(&mut self, headers: &Value) -> Res<()> {
        let offered = if !content_coding(headers).is_empty() || self.env.digest.is_none() {
            None
        } else {
            (self.env.offered_digest)(&header_value(headers, "content-digest"))
        };
        if let Some(d) = offered.as_ref().filter(|d| d.invalid) {
            let e = not_base64(&d.algorithm);
            return Err(self.fail(e));
        }
        self.part = offered.map(|d| Part { hash: self.hasher(&d.algorithm), algorithm: d.algorithm, value: d.value });
        Ok(())
    }

    // A whole answer (a 200) replaces whatever the partial held.
    fn whole(&mut self, headers: &Value, ex: &Expect) -> Res<Option<(String, String)>> {
        self.out.truncate()?;
        self.offset = 0;
        self.total = ex.length;
        self.cap = ex.cap;
        self.cap_name = ex.cap_name.clone();
        self.etag = header_value(headers, "etag").trim().to_string();
        Ok(ex.digest.clone())
    }

    fn resumable(&self, code: &str) -> bool {
        !FINAL.contains(&code) && !self.cancelled()
    }

    // One answer's body appended to the partial: None when it is whole. The
    // answer is let go however its body ends, before the rest is asked for.
    fn drain(&mut self) -> Option<Failure> {
        let failure = self.append();
        self.body = None;
        failure
    }

    fn append(&mut self) -> Option<Failure> {
        let mut buf = vec![0u8; 65536];
        loop {
            if self.cancelled() {
                return Some(Failure { err: aborted(), resumable: false });
            }
            let Some(body) = self.body.as_mut() else {
                break;
            };
            let n = match body.read(&mut buf) {
                Ok(n) => n,
                Err(_) if self.cancelled() => return Some(Failure { err: aborted(), resumable: false }),
                Err(e) => {
                    let code = sdk_error(&e).map(|f| f.code).unwrap_or_default();
                    let resumable = self.resumable(&code);
                    return Some(Failure { err: body_failure(e, self.offset, self.total), resumable });
                }
            };
            if 0 == n {
                break;
            }
            let next = self.offset + n as u64;
            if let Some(total) = self.total.filter(|t| *t < next) {
                let e = err("binary_truncated", &format!("The server sent more than the {} bytes it declared.", total));
                return Some(Failure { err: e, resumable: false });
            }
            if let Some(cap) = self.cap.filter(|c| *c < next) {
                let e = err(
                    "binary_too_large",
                    &format!("response: body is longer than {} ({} bytes)", self.cap_name, cap),
                );
                return Some(Failure { err: e, resumable: false });
            }
            let chunk = &buf[..n];
            if let Some(h) = self.hash.as_mut() {
                h.update(chunk);
            }
            if let Some(h) = self.part.as_mut().and_then(|p| p.hash.as_mut()) {
                h.update(chunk);
            }
            if let Err(e) = self.out.write(chunk) {
                return Some(Failure { err: e, resumable: false });
            }
            self.offset = next;
            self.transfer.borrow_mut().count = next;
            tick(self.transfer, false);
        }
        match self.total {
            Some(total) if self.offset != total => Some(Failure {
                err: err(
                    "binary_truncated",
                    &format!("The server sent {} of the {} bytes it declared.", self.offset, total),
                ),
                resumable: true,
            }),
            _ => None,
        }
    }

    // The rest of the file asked again, from what is verified so far, through
    // the transport seam so retry, timeout, netsim and the mock all apply.
    fn again(&mut self) -> Res<Response> {
        let util = self.ctx.util();
        let def = util.make_fetch_def(self.ctx)?;
        let headers = Value::empty_map();
        if let Value::Map(m) = getp(&def, "headers") {
            for (k, v) in m.borrow().iter() {
                if !k.eq_ignore_ascii_case("range") && !k.eq_ignore_ascii_case("if-range") {
                    setp(&headers, k, v.clone());
                }
            }
        }
        let end = self.total.map(|t| (t - 1).to_string()).unwrap_or_default();
        setp(&headers, "range", Value::str(format!("bytes={}-{}", self.offset, end)));
        setp(&headers, "if-range", Value::str(self.etag.clone()));
        setp(&def, "headers", headers);
        let url = get_str(&def, "url").unwrap_or_default();
        *self.ctx.stream_in.borrow_mut() = None;
        let method = get_str(&def, "method").unwrap_or_default();
        let ready = self.transfer.borrow().ready.clone();
        let ask = || util.fetch(self.ctx, &url, &def);
        let got = match ready {
            Some(ready) => ready(self.ctx, &method, &ask),
            None => ask(),
        };
        let stream = self.ctx.stream_in.borrow_mut().take();
        match got? {
            v @ Value::Map(_) => {
                let mut res = Response::new(&v);
                res.stream = stream;
                Ok(res)
            }
            _ => Err(err("request_no_response", "response: undefined")),
        }
    }

    fn record_digest(&mut self, digest: &Option<(String, String)>) -> Res<()> {
        if let Some(mut part) = self.part.take() {
            if let Some(h) = part.hash.as_mut() {
                if h.digest() != part.value {
                    let e = err(
                        "binary_digest_mismatch",
                        &format!("The rest of the file does not match its {} digest.", part.algorithm),
                    );
                    return Err(self.fail(e));
                }
            }
        }
        let Some((algorithm, value)) = digest else {
            return Ok(());
        };
        let verified = match self.hash.as_mut() {
            Some(h) => {
                if h.digest() != *value {
                    let e = err("binary_digest_mismatch", &format!("The file does not match its {} digest.", algorithm));
                    return Err(self.fail(e));
                }
                true
            }
            None => false,
        };
        let mut t = self.transfer.borrow_mut();
        let info = t.info.get_or_insert_with(TransferInfo::default);
        info.digest = Some(DigestInfo { algorithm: algorithm.clone(), verified, reason: None });
        Ok(())
    }
}

struct Plugin;

impl ResumePlugin for Plugin {
    // A token the caller kept, checked against the call that would use it.
    fn check(
        &self,
        token: &ResumeToken,
        owner: &Owner,
        cleaned: &BTreeMap<String, String>,
        slot: &str,
    ) -> Res<ResumeToken> {
        if token.entity != owner.entity || token.slot != slot {
            return Err(invalid("it is for another entity or slot"));
        }
        if token.matched != owner.matched && token.matched != *cleaned {
            return Err(invalid("it is for another record"));
        }
        if !strong(&token.etag) {
            return Err(invalid("it holds no strong validator"));
        }
        if token.offset < 1 || token.size <= token.offset {
            return Err(invalid("its offset is not within its size"));
        }
        if !sha256_form(&token.sha256) {
            return Err(invalid("it does not bind its partial file's content"));
        }
        Ok(token.clone())
    }

    // A download into a file that survives a broken body: appended where the
    // answer is the same version, restarted from zero where it is not, and
    // never a file that joins one version to another. It runs in the receive
    // step, so the operation is still one.
    fn receive(
        &self,
        env: &ResumeEnv,
        ctx: &Rc<Context>,
        response: &Rc<RefCell<Response>>,
        transfer: &Rc<RefCell<Transfer>>,
        expect: Expect,
        out: Box<dyn ChunkSink>,
    ) -> Res<()> {
        let opts = &env.options;
        let (from, asked) = {
            let t = transfer.borrow();
            (t.resume_from.clone(), t.range.is_some())
        };
        // A range the caller asked for is one answer, never resumed.
        let attempts = if asked && from.is_none() { 1 } else { numeric_option(&getp(opts, "attempts"), ATTEMPTS, 1) };
        let restart = getp(opts, "restart") != Value::Bool(false);
        let identity = getp(opts, "identity") != Value::Bool(false);
        let require = getp(opts, "requireDigest") == Value::Bool(true);

        let (status, headers) = {
            let r = response.borrow();
            (r.status, r.headers.clone())
        };
        let body = (env.body)(&mut response.borrow_mut());
        let mut run = Run {
            env,
            ctx,
            transfer,
            out,
            body: Some(body),
            etag: header_value(&headers, "etag").trim().to_string(),
            total: expect.length,
            offset: 0,
            cap: expect.cap,
            cap_name: expect.cap_name.clone(),
            hash: None,
            part: None,
        };
        let mut digest = expect.digest.clone();

        // A token's partial takes only its continuation, or a whole file where
        // a restart is allowed; anything else leaves it as it was.
        if let Some(from) = &from {
            if continues(&response.borrow(), from.offset, Some(from.size), &from.etag).is_some() {
                run.offset = from.offset;
                run.total = Some(from.size);
                let offered = if expect.coded { None } else { (env.offered_digest)(&header_value(&headers, "repr-digest")) };
                if let Some(d) = offered.as_ref().filter(|d| d.invalid) {
                    let e = not_base64(&d.algorithm);
                    return Err(run.fail(e));
                }
                digest = if env.digest.is_none() { None } else { offered.map(|d| (d.algorithm, d.value)) };
                // Only a digest of the whole file can stand for it.
                if digest.is_none() && require {
                    run.body = None;
                    run.out.keep();
                    return Err(err(
                        "binary_digest_required",
                        &format!("The server offered no digest of the whole file with the rest of it, and this \
                            SDK requires one (option {}).", feature_path("binary", "requireDigest")),
                    ));
                }
                run.part_of(&headers)?;
                transfer.borrow_mut().restarted = Some(false);
            } else if 206 == status || !restart {
                run.body = None;
                run.out.keep();
                return Err(if 206 == status {
                    invalid("the server answered a range other than the rest of the file")
                } else if run.etag != from.etag {
                    err("binary_changed", "The file changed since the partial was kept.")
                } else {
                    invalid("the server answered the whole file where the rest was asked for")
                });
            } else {
                digest = match run.whole(&headers, &expect) {
                    Ok(digest) => digest,
                    Err(e) => return Err(run.fail(e)),
                };
                transfer.borrow_mut().restarted = Some(true);
            }
        }

        run.hash = digest.as_ref().and_then(|(alg, _)| run.hasher(alg));
        if 0 < run.offset {
            if let Some(mut h) = run.hash.take() {
                let read = run.out.read(&mut |chunk| h.update(chunk));
                run.hash = Some(h);
                if let Err(e) = read {
                    return Err(run.fail(e));
                }
            }
        }
        {
            let mut t = transfer.borrow_mut();
            t.total = run.total;
            t.count = run.offset;
        }

        let mut attempt: u32 = 1;
        transfer.borrow_mut().attempt = attempt;
        while let Some(failure) = run.drain() {
            if !failure.resumable || 0 == run.offset || !strong(&run.etag) || attempts <= attempt as u64 {
                return Err(run.fail(failure.err));
            }

            loop {
                attempt += 1;
                transfer.borrow_mut().attempt = attempt;
                let mut next = match run.again() {
                    Ok(next) => next,
                    Err(e) => {
                        if attempts <= attempt as u64 || !run.resumable(&e.code) {
                            return Err(run.fail(e));
                        }
                        continue;
                    }
                };

                if 206 == next.status {
                    let Some(end) = continues(&next, run.offset, run.total, &run.etag) else {
                        let e = err("binary_truncated", "The server answered a resume with a range other than the rest of the file.");
                        return Err(run.fail(e));
                    };
                    run.total = Some(end);
                    transfer.borrow_mut().total = run.total;
                    run.body = Some((env.body)(&mut next));
                    let linked = transfer.borrow().media.clone();
                    if let Err(e) = answered_file(ctx, &next.headers, identity, linked.as_deref()) {
                        return Err(run.fail(e));
                    }
                    run.part_of(&next.headers)?;
                    transfer.borrow_mut().restarted = Some(false);
                    break;
                }

                if 200 == next.status {
                    let answered = header_value(&next.headers, "etag").trim().to_string();
                    if !restart && answered != run.etag {
                        let e = err(
                            "binary_changed",
                            "The file changed during the download, and this SDK does not restart one (option restart: false).",
                        );
                        return Err(run.fail(e));
                    }
                    let range = transfer.borrow_mut().range.take();
                    let ex = (env.expect)(ctx, &next, transfer);
                    transfer.borrow_mut().range = range;
                    let ex = match ex {
                        Ok(ex) => ex,
                        Err(e) => return Err(run.fail(e)),
                    };
                    run.body = Some((env.body)(&mut next));
                    run.part = None;
                    digest = match run.whole(&next.headers, &ex) {
                        Ok(digest) => digest,
                        Err(e) => {
                            // Raised as it is, past fail(): the answer in hand
                            // and the partial are still let go.
                            run.body = None;
                            run.out.abort();
                            env.drop_token(&transfer.borrow().slot, &run.out.part());
                            return Err(e);
                        }
                    };
                    run.hash = digest.as_ref().and_then(|(alg, _)| run.hasher(alg));
                    let mut t = transfer.borrow_mut();
                    t.total = run.total;
                    t.count = 0;
                    t.restarted = Some(true);
                    break;
                }

                let e = err(
                    "binary_truncated",
                    &format!(
                        "The download broke at {}{} bytes, and a resume was answered with status {}.",
                        run.offset,
                        run.total.map(|t| format!(" of {}", t)).unwrap_or_default(),
                        next.status
                    ),
                );
                return Err(run.fail(e));
            }
        }

        run.record_digest(&digest)?;

        if let Err(e) = run.out.commit() {
            run.out.abort();
            return Err(e);
        }
        let slot = transfer.borrow().slot.clone();
        env.drop_token(&slot, &run.out.part());
        Ok(())
    }
}

pub fn plugin() -> Rc<dyn ResumePlugin> {
    Rc::new(Plugin)
}
