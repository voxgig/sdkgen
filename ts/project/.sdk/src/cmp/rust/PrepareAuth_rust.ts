
import {
  Content,
  File,
  Folder,
  cmp,
  fact,
} from '@voxgig/sdkgen'

import {
  KIT,
} from '@voxgig/apidef'


const PrepareAuth = cmp(async function PrepareAuth(props: any) {
  const { target } = props
  const { model } = props.ctx$
  const authFact = fact(model.main[KIT], 'auth')

  // The generated source cannot use the `ProjectName` placeholder: that is
  // rewritten by Main's `Copy({from:'tm/rust'})`, and this file never
  // travels through that Copy. The real error type goes in here, spelled
  // the way Main_rust spells it in lib.rs's re-exports.
  const errtype = model.const.Name + 'Error'

  const active = !authFact.suppressed
  const where = authFact.in
  const name = authFact.name
  const prefix = authFact.prefix
  const schemes = fact(model.main[KIT], 'schemes')
  const basic = authFact.basic || schemes.some((s: any) => 'basic' === s.kind)
  const signed = schemes.some((s: any) => 'hmac' === s.kind)

  Folder({ name: 'utility' }, () => {
    File({ name: 'prepare_auth.' + target.ext }, () => {
      Content(render({ errtype, active, where, name, prefix, basic, signed }))
    })
  })
})


type AuthSpec = {
  errtype: string
  active: boolean
  where: string
  name: string
  prefix: string
  basic: boolean
  signed: boolean
}


function render(spec: AuthSpec): string {

  if (!spec.active) {
    return `// prepare_auth utility.
//
// GENERATED, not templated - see PrepareAuth_rust.
//
// This SDK is configured with authentication off, so there is no credential
// to place. The function stays in the pipeline because make_spec calls it
// unconditionally.

use std::cell::RefCell;
use std::rc::Rc;

use crate::core::context::Context;
use crate::core::error::${spec.errtype};
use crate::core::spec::Spec;

pub fn prepare_auth_util(ctx: &Rc<Context>) -> Result<Rc<RefCell<Spec>>, ${spec.errtype}> {
    let spec = ctx.spec.borrow().clone().ok_or_else(|| {
        ctx.make_error("auth_no_spec", "Expected context spec property to be defined.")
    })?;

    Ok(spec)
}
`
  }

  // HTTP Basic is header-only by definition: the scheme is
  // `Authorization: Basic base64(user:pass)`. It cannot be expressed as a
  // query parameter or a cookie, so the branch is emitted only where it can
  // mean something. The encoder is the clean utility's, which needs it for
  // the base64 form of every registered value.
  const withBasic = spec.basic && 'header' === spec.where

  const bag = bagName(spec.where)

  const head = `// prepare_auth utility.
//
// GENERATED, not templated: where the credential goes - header, query or
// cookie, and under what name - is a fact about THIS API, and tm/ can only
// hold one answer. See PrepareAuth_rust.

use std::cell::RefCell;
use std::rc::Rc;

use crate::core::context::Context;
use crate::core::error::${spec.errtype};
use crate::core::helpers::{getp, ja, jo, setp};
use crate::core::spec::Spec;
use crate::core::types::OutVal;
${withBasic ? `use crate::utility::clean::{base64_encode, clean_add};
` : 'header' === spec.where ? `use crate::utility::clean::clean_add;
` : ''}${'cookie' === spec.where ? `use crate::utility::prepare_headers::cookie_keep;
` : ''}${'header' === spec.where ? `use crate::utility::param::call_args;
` : ''}use crate::utility::option::{auth_scheme, entry, option, option_at, secrets_active, slot_option};
use crate::utility::voxgigstruct as vs;
use crate::utility::voxgigstruct::Value;

${credComment(spec.where)}
const CRED_NAME: &str = "${ruststr(credLiteral(spec.where, spec.name))}";
${'cookie' === spec.where ? `const COOKIE_HEADER: &str = "cookie";
` : ''}
/// The client's \`auth.name\` option, when set, replaces the name the API declares.
fn auth_name(ctx: &Context) -> String {
    match option(ctx, entry("auth.name")) {
        Value::Str(s) if !s.is_empty() => ${'header' === spec.where ? 's.to_lowercase()' : 's'},
        _ => CRED_NAME.to_string(),
    }
}
${'cookie' === spec.where ? COOKIE_HELPER : ''}
${'header' !== spec.where ? '' : `
fn named(ctx: &Context, key: &str) -> bool {
    let key = key.to_lowercase();
    key == CRED_NAME || key == auth_name(ctx)
}

/// A header the caller set under the scheme's name, in any case, goes out
/// where no credential is placed, and is replaced where one is.
fn own_spelled(headers: &Value, ctx: &Context) -> bool {
    match headers {
        Value::Map(m) => m.borrow().keys().any(|k| named(ctx, k)),
        _ => false,
    }
}
`}
/// Whether a credential went onto this request under the scheme's name, kept on
/// the call's context for the error a 401 or 403 becomes. None where the secrets
/// feature places the credential, later and perhaps on another thread.
fn credential_mark(ctx: &Rc<Context>, sent: bool) {
    if secrets_active(ctx) {
        return;
    }
${'header' !== spec.where ? '' : `    if !sent {
        if let Some(spec) = ctx.spec.borrow().clone() {
            if own_spelled(&spec.borrow().headers, ctx) {
                return;
            }
        }
    }
`}    let mark = if sent {
        jo(vec![("sent", Value::Bool(true))])
    } else {
        let needs = match getp(&auth_scheme(ctx), "needs") {
            Value::List(items) => Value::List(items),
            _ => getp(&ctx.config.borrow(), "needs"),
        };
        let needs: Vec<Value> = match needs {
            Value::List(items) => items.borrow().clone(),
            _ => vec![],
        };
        let unset: Vec<Value> = needs
            .iter()
            .filter(|need| match option_at(ctx, &vs::stringify(need, None, false)) {
                Value::Str(s) => s.is_empty(),
                _ => true,
            })
            .cloned()
            .collect();
        jo(vec![
            ("sent", Value::Bool(false)),
            ("off", Value::Bool(Value::Bool(false) == option(ctx, entry("auth.active")))),
            ("needs", ja(needs)),
            ("unset", ja(unset)),
        ])
    };
    ctx.out_set("credential", OutVal::Val(mark));
}

pub fn prepare_auth_util(ctx: &Rc<Context>) -> Result<Rc<RefCell<Spec>>, ${spec.errtype}> {
    let spec = ctx.spec.borrow().clone().ok_or_else(|| {
        ctx.make_error("auth_no_spec", "Expected context spec property to be defined.")
    })?;

    let ${bag} = spec.borrow().${bag}.clone();
${'header' !== spec.where ? '' : `
    // A call passing the credential header as an argument its operation
    // declares sends that value, under the declared or the run-time name.
    let mut own: Vec<Value> = call_args(ctx, "header")
        .into_iter()
        .filter(|(_, wire, val)| !(val.is_noval() || val.is_null()) && named(ctx, wire))
        .map(|(_, _, val)| val)
        .collect();
    // A call's own header of that name is the caller's credential too.
    let call = ctx.ctrl.borrow().borrow().headers.clone();
    if let Value::Map(call) = call {
        for (key, val) in call.borrow().iter() {
            if !(val.is_noval() || val.is_null()) && named(ctx, key) {
                own.push(val.clone());
            }
        }
    }
    if !own.is_empty() {
        // A redirect to another origin drops what the registry knows.
        for val in &own {
            clean_add(ctx, &vs::stringify(val, None, false));
        }
        credential_mark(ctx, true);
        return Ok(spec);
    }
`}
    // A client with auth switched off sends no credential.
    if Value::Bool(false) == option(ctx, entry("auth.active")) {
${clear(spec.where, 'CRED_NAME', 8)}        credential_mark(ctx, false);
        return Ok(spec);
    }

    let scheme = auth_scheme(ctx);
${signedBlock(spec.signed, spec.where)}
    let name = auth_name(ctx);
${'header' === spec.where ? '' : `
    // A credential left under the declared name would travel beside the renamed one.
    if name != CRED_NAME {
${clear(spec.where, 'CRED_NAME', 8)}    }
`}
    let cred = slot_option(ctx, &scheme, None);

    let skip = match &cred {
        Value::Noval | Value::Null => true,
        Value::Str(s) => s.is_empty(),
        _ => false,
    };
`

  const basicBlock = !withBasic ? '' : `
    // HTTP Basic joins the user and the password, base64-encoded. The password
    // may be empty (RFC 7617): Lob, for one, documents the key as the user with
    // a blank password (\`curl -u key:\`).
    if Value::str("basic") == getp(&scheme, "kind") {
        let pass = match slot_option(ctx, &scheme, Some("pass")) {
            Value::Str(s) => s,
            _ => String::new(),
        };

        if !skip {
            let cred_val = match &cred {
                Value::Str(s) => s.clone(),
                _ => String::new(),
            };
            let b64 = base64_encode(format!("{}:{}", cred_val, pass).as_bytes());
            // The joined, encoded pair is a wire form neither credential's own
            // registration covers.
            clean_add(ctx, &b64);
${unspell(12)}
            let auth_prefix = match option(ctx, entry("auth.prefix")) {
                Value::Str(s) => s,
                _ => String::new(),
            };
            // Empty prefix (raw apiKey credential) must not add a leading space.
            if auth_prefix.is_empty() {
                setp(&headers, &name, Value::str(b64));
            } else {
                setp(
                    &headers,
                    &name,
                    Value::str(format!("{} {}", auth_prefix, b64)),
                );
            }
        }

        credential_mark(ctx, !skip);
        return Ok(spec);
    }
`

  const tail = ('header' === spec.where ? `
    if !skip {
${place(spec.where)}
    }
` : `
    if skip {
${clear(spec.where, '&name', 8)}    } else {
${place(spec.where)}
    }
`) + `
    credential_mark(ctx, !skip);
    Ok(spec)
}
`

  return head + basicBlock + tail
}


// A signing scheme places no credential: the hmac feature signs each attempt.
function signedBlock(signed: boolean, where: string): string {
  return !signed ? '' : `
    if Value::str("hmac") == getp(&scheme, "kind") {
${clear(where, 'CRED_NAME', 8)}        return Ok(spec);
    }
`
}


function credLiteral(where: string, name: string): string {
  return 'header' === where ? String(name).toLowerCase() : String(name)
}


function credComment(where: string): string {
  if ('query' === where) {
    return '/// The query parameter this API reads the credential from.'
  }
  if ('cookie' === where) {
    return '/// The cookie name this API reads the credential from.'
  }
  return '/// The header this API reads the credential from.'
}


function bagName(where: string): string {
  return 'query' === where ? 'query' : 'headers'
}


// A cookie credential is a pair inside the `cookie` header, not a header. A
// header under the scheme's name is the caller's, and goes out.
function clear(where: string, name: string, indent: number): string {
  const pad = ' '.repeat(indent)
  if ('cookie' === where) {
    return `${pad}set_cookie(&headers, ${name}, None);\n`
  }
  return 'header' === where ? '' : `${pad}vs::del_prop(${bagName(where)}.clone(), &Value::str(${name}));\n`
}


// The credential replaces the caller's header under either name, in any case.
function unspell(indent: number): string {
  const pad = ' '.repeat(indent)
  return `${pad}let keys: Vec<String> = match &headers {
${pad}    Value::Map(m) => m.borrow().keys().cloned().collect(),
${pad}    _ => Vec::new(),
${pad}};
${pad}for key in keys {
${pad}    if key != name && named(ctx, &key) {
${pad}        vs::del_prop(headers.clone(), &Value::str(key));
${pad}    }
${pad}}
`
}


// The caller's other cookies stay; only the credential's pair is spliced.
const COOKIE_HELPER = `
/// Rewrites the cookie header with the named pair removed, then set to the
/// value when there is one; every other cookie is kept in order.
fn set_cookie(headers: &Value, name: &str, value: Option<&str>) {
    let existing = match getp(headers, COOKIE_HEADER) {
        Value::Str(s) => s,
        _ => String::new(),
    };
    let mut kept = cookie_keep(&existing, &[name.to_string()]);
    if let Some(value) = value {
        kept.push(format!("{}={}", name, value));
    }
    if kept.is_empty() {
        vs::del_prop(headers.clone(), &Value::str(COOKIE_HEADER));
    } else {
        setp(headers, COOKIE_HEADER, Value::str(kept.join("; ")));
    }
}
`


function place(where: string): string {
  if ('query' === where) {
    return `        let cred_val = match &cred {
            Value::Str(s) => s.clone(),
            _ => String::new(),
        };
        // No prefix: a query parameter carries the raw credential.
        setp(&query, &name, Value::str(cred_val));`
  }

  if ('cookie' === where) {
    return `        let cred_val = match &cred {
            Value::Str(s) => s.clone(),
            _ => String::new(),
        };
        // Spliced in, replacing an earlier pair of the same name, beside any
        // cookie the caller set.
        set_cookie(&headers, &name, Some(cred_val.as_str()));`
  }

  return `        let auth_prefix = match option(ctx, entry("auth.prefix")) {
            Value::Str(s) => s,
            _ => String::new(),
        };
        let cred_val = match &cred {
            Value::Str(s) => s.clone(),
            _ => String::new(),
        };
${'header' === where ? unspell(8) : ''}        // Empty prefix (raw apiKey credential) must not add a leading space.
        if auth_prefix.is_empty() {
            setp(&headers, &name, Value::str(cred_val));
        } else {
            setp(
                &headers,
                &name,
                Value::str(format!("{} {}", auth_prefix, cred_val)),
            );
        }`
}


function ruststr(s: string): string {
  return String(s).replace(/\\/g, '\\\\').replace(/"/g, '\\"')
}


export {
  PrepareAuth
}
