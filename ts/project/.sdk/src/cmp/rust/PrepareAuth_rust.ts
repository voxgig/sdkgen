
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
use crate::core::helpers::{getp, getpath, ja, jo, setp};
use crate::core::spec::Spec;
use crate::core::types::OutVal;
${withBasic ? `use crate::utility::clean::{base64_encode, clean_add};
` : 'header' === spec.where ? `use crate::utility::clean::clean_add;
` : ''}${'cookie' === spec.where ? `use crate::utility::prepare_headers::cookie_keep;
` : ''}${'header' === spec.where ? `use crate::utility::param::call_args;
` : ''}use crate::utility::make_options::secrets_active;
use crate::utility::voxgigstruct as vs;
use crate::utility::voxgigstruct::Value;

${credComment(spec.where)}
const CRED_NAME: &str = "${ruststr(credLiteral(spec.where, spec.name))}";
${'cookie' === spec.where ? `const COOKIE_HEADER: &str = "cookie";
` : ''}const OPTION_APIKEY: &str = "apikey";
${withBasic ? `const OPTION_SECRET: &str = "secret";
` : ''}const NOT_FOUND: &str = "__NOTFOUND__";

/// The client's \`auth.name\` option, when set, replaces the name the API declares.
fn auth_name(options: &Value) -> String {
    match getpath(&["auth", "name"], options) {
        Value::Str(s) if !s.is_empty() => ${'header' === spec.where ? 's.to_lowercase()' : 's'},
        _ => CRED_NAME.to_string(),
    }
}
${'cookie' === spec.where ? COOKIE_HELPER : ''}
${'header' !== spec.where ? '' : `
/// A header the caller set under the scheme's name in another case is not
/// cleared, and goes out.
fn own_spelled(headers: &Value, options: &Value) -> bool {
    let declared = auth_name(options);
    match headers {
        Value::Map(m) => m.borrow().keys().any(|k| {
            let k = k.to_lowercase();
            k == CRED_NAME || k == declared
        }),
        _ => false,
    }
}
`}
/// Whether a credential went onto this request under the scheme's name, kept on
/// the call's context for the error a 401 or 403 becomes. None where the secrets
/// feature places the credential, later and perhaps on another thread.
fn credential_mark(ctx: &Rc<Context>, options: &Value, sent: bool) {
    if secrets_active(options) {
        return;
    }
${'header' !== spec.where ? '' : `    if !sent {
        if let Some(spec) = ctx.spec.borrow().clone() {
            if own_spelled(&spec.borrow().headers, options) {
                return;
            }
        }
    }
`}    let mark = if sent {
        jo(vec![("sent", Value::Bool(true))])
    } else {
        let needs = match getpath(&["__derived__", "scheme", "needs"], options) {
            Value::List(items) => Value::List(items),
            _ => getp(&ctx.config.borrow(), "needs"),
        };
        let needs: Vec<Value> = match needs {
            Value::List(items) => items.borrow().clone(),
            _ => vec![],
        };
        let unset: Vec<Value> = needs
            .iter()
            .filter(|need| match getp(options, &vs::stringify(need, None, false)) {
                Value::Str(s) => s.is_empty(),
                _ => true,
            })
            .cloned()
            .collect();
        let auth = getp(options, "auth");
        jo(vec![
            ("sent", Value::Bool(false)),
            ("off", Value::Bool(auth.is_noval() || auth.is_null())),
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
    let options = match ctx.client.borrow().clone() {
        Some(client) => client.options_map(),
        None => ctx.options.borrow().clone(),
    };
${'header' !== spec.where ? '' : `
    // A call passing the credential header as an argument its operation
    // declares sends that value, under the declared or the run-time name.
    let declared = auth_name(&options);
    let mut own = false;
    for (_, wire, val) in call_args(ctx, "header") {
        let wire = wire.to_lowercase();
        if !(val.is_noval() || val.is_null()) && (wire == CRED_NAME || wire == declared) {
            // A redirect to another origin drops what the registry knows.
            clean_add(ctx, &vs::stringify(&val, None, false));
            own = true;
        }
    }
    if own {
        credential_mark(ctx, &options, true);
        return Ok(spec);
    }
`}
    // Public APIs that need no auth omit the options.auth block entirely.
    let auth = getp(&options, "auth");
    if auth.is_noval() || auth.is_null() {
        ${clear(spec.where, 'CRED_NAME')};
        credential_mark(ctx, &options, false);
        return Ok(spec);
    }
${signedBlock(spec.signed, spec.where)}
    let name = auth_name(&options);

    // A credential left under the declared name would travel beside the renamed one.
    if name != CRED_NAME {
        ${clear(spec.where, 'CRED_NAME')};
    }

    let apikey = vs::get_prop(&options, &Value::str(OPTION_APIKEY), Value::str(NOT_FOUND));

    let skip = match &apikey {
        Value::Noval | Value::Null => true,
        Value::Str(s) => s == NOT_FOUND || s.is_empty(),
        _ => false,
    };
`

  const basicBlock = !withBasic ? '' : `
    // True HTTP Basic Auth joins the two credentials, base64-encoded - a single
    // token in the header (the branch below) can never authenticate against
    // an API that actually checks \`Authorization: Basic base64(user:pass)\`.
    // The password may be empty (RFC 7617): Lob, for one, documents the key as
    // the user with a blank password (\`curl -u key:\`).
    if let Value::Bool(true) = getpath(&["auth", "basic"], &options) {
        let secret = vs::get_prop(&options, &Value::str(OPTION_SECRET), Value::str(NOT_FOUND));

        let no_secret = match &secret {
            Value::Noval | Value::Null => true,
            Value::Str(s) => s == NOT_FOUND || s.is_empty(),
            _ => false,
        };

        if skip {
            ${clear(spec.where, '&name')};
        } else {
            let apikey_val = match &apikey {
                Value::Str(s) => s.clone(),
                _ => String::new(),
            };
            let secret_val = match &secret {
                Value::Str(s) if !no_secret => s.clone(),
                _ => String::new(),
            };
            let b64 = base64_encode(format!("{}:{}", apikey_val, secret_val).as_bytes());
            // The joined, encoded pair is a wire form neither credential's own
            // registration covers.
            clean_add(ctx, &b64);

            let auth_prefix = match getpath(&["auth", "prefix"], &options) {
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

        credential_mark(ctx, &options, !skip);
        return Ok(spec);
    }
`

  const tail = `
    if skip {
        ${clear(spec.where, '&name')};
    } else {
${place(spec.where)}
    }

    credential_mark(ctx, &options, !skip);
    Ok(spec)
}
`

  return head + basicBlock + tail
}


// A signing scheme places no credential: the hmac feature signs each attempt.
function signedBlock(signed: boolean, where: string): string {
  return !signed ? '' : `
    if let Value::Str(kind) = getpath(&["__derived__", "scheme", "kind"], &options) {
        if "hmac" == kind {
            ${clear(where, 'CRED_NAME')};
            return Ok(spec);
        }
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


// A cookie credential is a pair inside the `cookie` header, not a header.
function clear(where: string, name: string): string {
  if ('cookie' === where) {
    return `set_cookie(&headers, ${name}, None)`
  }
  return `vs::del_prop(${bagName(where)}.clone(), &Value::str(${name}))`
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
    return `        let apikey_val = match &apikey {
            Value::Str(s) => s.clone(),
            _ => String::new(),
        };
        // No prefix: a query parameter carries the raw credential.
        setp(&query, &name, Value::str(apikey_val));`
  }

  if ('cookie' === where) {
    return `        let apikey_val = match &apikey {
            Value::Str(s) => s.clone(),
            _ => String::new(),
        };
        // Spliced in, replacing an earlier pair of the same name, beside any
        // cookie the caller set.
        set_cookie(&headers, &name, Some(apikey_val.as_str()));`
  }

  return `        let auth_prefix = match getpath(&["auth", "prefix"], &options) {
            Value::Str(s) => s,
            _ => String::new(),
        };
        let apikey_val = match &apikey {
            Value::Str(s) => s.clone(),
            _ => String::new(),
        };
        // Empty prefix (raw apiKey credential) must not add a leading space.
        if auth_prefix.is_empty() {
            setp(&headers, &name, Value::str(apikey_val));
        } else {
            setp(
                &headers,
                &name,
                Value::str(format!("{} {}", auth_prefix, apikey_val)),
            );
        }`
}


function ruststr(s: string): string {
  return String(s).replace(/\\/g, '\\\\').replace(/"/g, '\\"')
}


export {
  PrepareAuth
}
