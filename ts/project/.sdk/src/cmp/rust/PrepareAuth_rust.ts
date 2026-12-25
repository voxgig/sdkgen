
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

  // Every scheme a set names is placed as its entry says, so each placement
  // one of them uses needs its code. A project's auth alone is the primary's.
  const placed = fact(model.main[KIT], 'schemes').filter((s: any) => 'hmac' !== s.kind)
  const wheres = [...new Set([authFact.in, ...placed.map((s: any) => s.in)])]
  const basic = (authFact.basic && 'header' === authFact.in) ||
    placed.some((s: any) => 'basic' === s.kind && 'header' === s.in)

  Folder({ name: 'utility' }, () => {
    File({ name: 'prepare_auth.' + target.ext }, () => {
      Content(render({ errtype, suppressed: authFact.suppressed, wheres, basic }))
    })
  })
})


type AuthSpec = {
  errtype: string
  suppressed: boolean
  wheres: string[]
  basic: boolean
}


function render(spec: AuthSpec): string {
  const query = spec.wheres.includes('query')
  const cookie = spec.wheres.includes('cookie')

  if (spec.suppressed) {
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

  return `// prepare_auth utility.
//
// GENERATED, not templated: where each scheme's credential goes - header,
// query or cookie, and under what name - is a fact about THIS API, and tm/ can
// only hold one answer. See PrepareAuth_rust.

use std::cell::RefCell;
use std::rc::Rc;

use crate::core::context::Context;
use crate::core::error::${spec.errtype};
use crate::core::helpers::{getp, ja, jo, setp};
use crate::core::spec::Spec;
use crate::core::types::OutVal;
` + (spec.basic ? `use crate::utility::clean::{base64_encode, clean_add};
` : '') + `use crate::utility::option::{
    declared_set, entry, feature_option, option, option_at, path, secrets_active, slot_id,
};
use crate::utility::prepare_headers::{
    ${cookie ? 'cookie_keep, ' : ''}drop_caller_headers, drop_headers,${query || cookie ? ' first_schemes,' : ''} own_headers, register_headers,
    scheme_headers, set_schemes,
};
${query || cookie ? `use crate::utility::voxgigstruct as vs;
` : ''}use crate::utility::voxgigstruct::Value;
${cookie ? `
const COOKIE_HEADER: &str = "cookie";
` : ''}
// \`where\` is a keyword in Rust, so the placement's field is \`place_in\`.
struct Placement {
    place_in: String,
${query || cookie ? `    declared: String,
` : ''}    name: String,
    prefix: String,
}

// Where a scheme sends its credential, and under what name. A set of one
// scheme takes the client's auth.name and auth.prefix options, beneath which
// make-options sets the scheme's own.
fn placement(ctx: &Context, scheme: &Value, lone: bool) -> Placement {
    let auth = getp(scheme, "auth");
    let place_in = match getp(&auth, "in") {
        Value::Str(s) => s,
        _ => "header".to_string(),
    };
    let fold = |name: String| if "header" == place_in { name.to_lowercase() } else { name };
    let declared = fold(text(&auth, "name"));
    let asked = if lone { option(ctx, entry("auth.name")) } else { Value::Noval };
    let prefix = if lone { option(ctx, entry("auth.prefix")) } else { getp(&auth, "prefix") };
    let name = match asked {
        Value::Str(s) if !s.is_empty() => fold(s),
        _ => declared${query || cookie ? '.clone()' : ''},
    };
    Placement {
        place_in,
${query || cookie ? `        declared,
` : ''}        name,
        prefix: match prefix {
            Value::Str(s) => s,
            _ => String::new(),
        },
    }
}

// Sets the credential under a name, or with none removes it.
fn place(spec: &Rc<RefCell<Spec>>, ${query || cookie ? '' : '_'}place_in: &str, name: &str, value: Option<&str>) {
    let headers = spec.borrow().headers.clone();
${query ? `
    if "query" == place_in {
        let query = spec.borrow().query.clone();
        match value {
            None => {
                vs::del_prop(query, &Value::str(name));
            }
            Some(value) => setp(&query, name, Value::str(value)),
        }
        return;
    }
` : ''}${cookie ? `
    // A cookie has no header of its own: its pair sits in the cookie header.
    if "cookie" == place_in {
        let existing = match getp(&headers, COOKIE_HEADER) {
            Value::Str(s) => s,
            _ => String::new(),
        };
        let mut kept = cookie_keep(&existing, &[name.to_string()]);
        if let Some(value) = value {
            kept.push(format!("{}={}", name, value));
        }
        if kept.is_empty() {
            vs::del_prop(headers, &Value::str(COOKIE_HEADER));
        } else {
            setp(&headers, COOKIE_HEADER, Value::str(kept.join("; ")));
        }
        return;
    }
` : ''}
    drop_headers(&headers, &[name.to_string()]);
    if let Some(value) = value {
        setp(&headers, name, Value::str(value));
    }
}

// A record's option. Where ts reads the secrets feature's value first, here
// the feature asks its chain at the transport, after this step, and places
// what that resolves there: a value it held from an earlier call would
// outlive the chain withdrawing it.
fn given(ctx: &Context, id: Option<&str>) -> Value {
    id.map_or(Value::Noval, |id| option(ctx, entry(id)))
}

// What a scheme sends.
fn credential(ctx: &Rc<Context>, scheme: &Value) -> Option<String> {${spec.basic ? `
    // HTTP Basic joins the user and the password, base64-encoded. The password
    // may be empty (RFC 7617): Lob, for one, documents the key as the user with
    // a blank password (\`curl -u key:\`).
    if "basic" == text(scheme, "kind") {
        let slot = getp(scheme, "slot");
        let user = filled(given(ctx, getp(&slot, "user").as_str()))?;
        let pass = filled(given(ctx, getp(&slot, "pass").as_str())).unwrap_or_default();
        let b64 = base64_encode(format!("{}:{}", user, pass).as_bytes());
        // The joined, encoded pair is a wire form neither credential's own
        // registration covers.
        clean_add(ctx, &b64);
        return Some(b64);
    }
` : ''}
    filled(given(ctx, slot_id(scheme, None).as_deref()))
}

// Whether a call's or a caller's headers hold the one a scheme sends its credential in.
fn carries(ctx: &Context, scheme: &Value, lone: bool, held: &[String]) -> bool {
    scheme_headers(ctx, std::slice::from_ref(scheme), lone).iter().any(|name| held.contains(name))
}

// Whether the set's credential went onto this request, kept on the call's
// context for the error a 401 or 403 becomes, with the feature it needed and
// lacked. A scheme this step did not place counts as sent where the caller's
// own header carries it, and with every one so carried there is no mark. None
// where the secrets or station feature places the credential, later and
// perhaps on another thread.
fn credential_mark(ctx: &Rc<Context>, set: &Value, lacking: &[Value], carried: &[String],
    feature: Option<&str>) {
    if secrets_active(ctx) {
        return;
    }
    let lone = 1 == set_schemes(set).len();
    let missing: Vec<&Value> =
        lacking.iter().filter(|scheme| !carries(ctx, scheme, lone, carried)).collect();
    if missing.is_empty() {
        if lacking.is_empty() {
            ctx.out_set("credential", OutVal::Val(jo(vec![("sent", Value::Bool(true))])));
        }
        return;
    }
    let needs: Vec<String> = match getp(set, "option") {
        Value::List(ids) => ids.borrow().iter().filter_map(|id| id.as_str().map(path)).collect(),
        _ => Vec::new(),
    };
    let theirs: Vec<String> = missing
        .iter()
        .flat_map(|scheme| match getp(scheme, "slot") {
            Value::Map(slot) => slot.borrow().values().filter_map(|id| id.as_str().map(path)).collect::<Vec<String>>(),
            _ => Vec::new(),
        })
        .collect();
    let unset: Vec<Value> = needs
        .iter()
        .filter(|need| {
            theirs.contains(need)
                && match option_at(ctx, need) {
                    Value::Str(s) => s.is_empty(),
                    _ => true,
                }
        })
        .map(|need| Value::str(need.as_str()))
        .collect();
    let mark = jo(vec![
        ("sent", Value::Bool(false)),
        ("off", Value::Bool(Value::Bool(false) == option(ctx, entry("auth.active")))),
        ("needs", ja(needs.iter().map(|need| Value::str(need.as_str())).collect())),
        ("unset", ja(unset)),
    ]);
    if let Some(feature) = feature {
        setp(&mark, "feature", Value::str(feature));
    }
    ctx.out_set("credential", OutVal::Val(mark));
}

pub fn prepare_auth_util(ctx: &Rc<Context>) -> Result<Rc<RefCell<Spec>>, ${spec.errtype}> {
    let spec = ctx.spec.borrow().clone().ok_or_else(|| {
        ctx.make_error("auth_no_spec", "Expected context spec property to be defined.")
    })?;

    let set = declared_set(ctx);
    let schemes = set_schemes(&set);
    let lone = 1 == schemes.len();
    let off = Value::Bool(false) == option(ctx, entry("auth.active"));
    let own = own_headers(ctx);
    register_headers(ctx);
${query || cookie ? `
    // Every query parameter and cookie the API's first set and this set send
    // under is this step's, and what it does not send there goes: a credential
    // left under one would travel beside the set's.
    let first = first_schemes(ctx);
    for (scheme, mine) in first.iter().map(|s| (s, false)).chain(schemes.iter().map(|s| (s, true))) {
        let at = placement(ctx, scheme, lone && mine);
        if "header" != at.place_in {
            place(&spec, &at.place_in, &at.declared, None);
            place(&spec, &at.place_in, &at.name, None);
        }
    }
` : ''}
    // A client with auth switched off sends no credential, and is marked
    // before its set is read.
    let mut marked = off;
    let mut signed = false;
    let mut sends: Vec<(Placement, String)> = Vec::new();
    let mut lacking: Vec<Value> = Vec::new();
    let mut feature: Option<&str> = None;
    for scheme in &schemes {
        // A call's own header under the scheme's name is its credential.
        let owned = carries(ctx, scheme, lone, &own);
        if off {
            if !owned {
                lacking.push(scheme.clone());
            }
            continue;
        }

        // The hmac feature writes the signature on each attempt, after this step.
        let signs = "hmac" == text(scheme, "kind");
        if signs && Value::Bool(true) == feature_option(ctx, "hmac", "active") {
            signed = true;
            continue;
        }

        marked = true;
        if owned {
            continue;
        }
        if signs {
            lacking.push(scheme.clone());
            feature = feature.or(Some("hmac"));
            continue;
        }

        let at = placement(ctx, scheme, lone);
        match credential(ctx, scheme) {
            None => {
                lacking.push(scheme.clone());
                // A token is bought by the secrets feature where the caller holds none.
                feature = feature.or(if "secrets" == text(scheme, "feature") { Some("secrets") } else { None });
            }
            Some(cred) => {
                // A raw credential (empty prefix, e.g. an apiKey scheme) goes in as-is;
                // only a non-empty prefix (Bearer/Basic/OAuth) is space-joined.
                let value =
                    if "header" == at.place_in && !at.prefix.is_empty() { format!("{} {}", at.prefix, cred) } else { cred };
                sends.push((at, value));
            }
        }
    }

    let headers = spec.borrow().headers.clone();
    if signed || !sends.is_empty() {
        drop_caller_headers(ctx, &headers, &own, &lacking);
    }
    // What the caller's own headers carry, read before the credentials go in.
    let carried: Vec<String> = match &headers {
        Value::Map(m) => m.borrow().keys().map(|key| key.to_lowercase()).collect(),
        _ => Vec::new(),
    };
    for (at, value) in &sends {
        place(&spec, &at.place_in, &at.name, Some(value));
    }

    if marked {
        credential_mark(ctx, &set, &lacking, &carried, feature);
    }
    Ok(spec)
}

fn text(val: &Value, key: &str) -> String {
    match getp(val, key) {
        Value::Str(s) => s,
        _ => String::new(),
    }
}

fn filled(val: Value) -> Option<String> {
    match val {
        Value::Str(s) if !s.is_empty() => Some(s),
        _ => None,
    }
}
`
}


export {
  PrepareAuth
}
