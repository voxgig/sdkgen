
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


import { javaPackage } from './utility_java'


const PrepareAuth = cmp(async function PrepareAuth(props: any) {
  const { target } = props
  const { model } = props.ctx$
  const authFact = fact(model.main[KIT], 'auth')

  const javapackage = javaPackage(model)

  const active = !authFact.suppressed
  const where = authFact.in
  const name = authFact.name
  const schemes = fact(model.main[KIT], 'schemes')
  const basic = authFact.basic || schemes.some((s: any) => 'basic' === s.kind)
  const signed = schemes.some((s: any) => 'hmac' === s.kind)

  Folder({ name: 'utility' }, () => {
    File({ name: 'PrepareAuth.' + target.ext }, () => {
      Content(render({ javapackage, active, where, name, basic, signed }))
    })
  })
})


function render(spec: {
  javapackage: string, active: boolean, where: string, name: string,
  basic: boolean, signed: boolean
}): string {
  const jp = spec.javapackage

  if (!spec.active) {
    return `package ${jp}.utility;

import ${jp}.core.Context;
import ${jp}.core.Spec;

// This SDK is configured with authentication off, so there is no credential
// to place. The class stays in the pipeline because Register wires
// prepareAuth unconditionally and MakeSpec calls it on every request.
final class PrepareAuth {

  private PrepareAuth() {}

  static Spec prepareAuth(Context ctx) {
    Spec spec = ctx.spec;
    if (spec == null) {
      throw ctx.makeError("auth_no_spec",
          "Expected context spec property to be defined.");
    }

    return spec;
  }
}
`
  }

  const header = 'header' === spec.where
  const query = 'query' === spec.where
  const cookie = 'cookie' === spec.where

  // HTTP Basic is header-only by definition: the scheme is
  // `Authorization: Basic base64(user:pass)`. It cannot be expressed as a
  // query parameter or a cookie, so the branch is emitted only where it
  // can mean something.
  const basicBranch = spec.basic && header

  // The bag the credential lands in, per placement. Cookies ride the
  // header bag because a cookie IS a header.
  const bag = query ? 'query' : 'headers'

  const imports = [
    ...(basicBranch ? [
      'import java.nio.charset.StandardCharsets;',
      'import java.util.Base64;',
    ] : []),
    'import java.util.ArrayList;',
    'import java.util.LinkedHashMap;',
    'import java.util.List;',
    'import java.util.Map;',
  ].join('\n')

  const consts = [
    `  static final String CRED_NAME = "${javastr(credName(spec.where, spec.name))}";`,
    ...(cookie ? ['  static final String COOKIE_HEADER = "cookie";'] : []),
  ].join('\n')

  const basicBlock = basicBranch ? `
    // HTTP Basic joins the user and the password, base64-encoded. The password
    // may be empty (RFC 7617): Lob, for one, documents the key as the user with
    // a blank password (\`curl -u key:\`).
    if (null != scheme && "basic".equals(scheme.get("kind"))) {
      Object pass = Option.slotOption(ctx, scheme, "pass");

      if (sent) {
        String b64 = Base64.getEncoder().encodeToString(
            (cred + ":" + (pass instanceof String ? (String) pass : "")).getBytes(StandardCharsets.UTF_8));
        // The joined, encoded pair is a wire form neither credential's own
        // registration covers.
        ctx.utility.cleanAdd.apply(ctx, b64);
${unspell(8)}        // Empty prefix (raw apiKey credential) must not add a leading space.
        if ("".equals(prefix)) {
          headers.put(name, b64);
        }
        else {
          headers.put(name, prefix + " " + b64);
        }
      }

      credentialMark(ctx, sent);
      return spec;
    }
` : ''

  return `package ${jp}.utility;

${imports}

import ${jp}.core.Context;
import ${jp}.core.Spec;
${header ? `import ${jp}.utility.struct.Struct;
` : ''}
final class PrepareAuth {

  private PrepareAuth() {}

${consts}

  // The client's auth.name option, when set, replaces the name the API declares.
  static String authName(Context ctx) {
    Object name = Option.option(ctx, Option.OPTION.get("auth.name"));
    return name instanceof String && !"".equals(name)
        ? ${header ? '((String) name).toLowerCase(java.util.Locale.ROOT)' : '(String) name'} : CRED_NAME;
  }

${!header ? '' : `  // A header the caller set under the scheme's name, in any case, goes out
  // where no credential is placed, and is replaced where one is.
  static boolean ownSpelled(Context ctx, Map<String, Object> headers) {
    String declared = authName(ctx);
    if (null != headers) {
      for (String key : headers.keySet()) {
        String lower = String.valueOf(key).toLowerCase(java.util.Locale.ROOT);
        if (lower.equals(CRED_NAME) || lower.equals(declared)) {
          return true;
        }
      }
    }
    return false;
  }

`}  // Whether a credential went onto this request under the scheme's name, kept on
  // the call's context for the error a 401 or 403 becomes. None where the secrets
  // feature places the credential, later and perhaps on another thread.
  static void credentialMark(Context ctx, boolean sent) {
    if (null == ctx.out || Option.secretsActive(ctx)) {
      return;
    }
${!header ? '' : `    if (!sent && null != ctx.spec && ownSpelled(ctx, ctx.spec.headers)) {
      return;
    }
`}    Map<String, Object> mark = new LinkedHashMap<>();
    mark.put("sent", sent);
    if (!sent) {
      Map<String, Object> scheme = Option.authScheme(ctx);
      Object needs = null != scheme ? scheme.get("needs") : null;
      if (!(needs instanceof List)) {
        needs = null == ctx.config ? null : ctx.config.get("needs");
      }
      List<Object> listed = needs instanceof List ? new ArrayList<Object>((List<?>) needs) : new ArrayList<Object>();
      List<Object> unset = new ArrayList<>();
      for (Object need : listed) {
        Object value = Option.optionAt(ctx, String.valueOf(need));
        if (!(value instanceof String) || ((String) value).isEmpty()) {
          unset.add(need);
        }
      }
      mark.put("off", Boolean.FALSE.equals(Option.option(ctx, Option.OPTION.get("auth.active"))));
      mark.put("needs", listed);
      mark.put("unset", unset);
    }
    ctx.out.put("credential", mark);
  }
${cookie ? COOKIE_HELPER : ''}
  static Spec prepareAuth(Context ctx) {
    Spec spec = ctx.spec;
    if (spec == null) {
      throw ctx.makeError("auth_no_spec",
          "Expected context spec property to be defined.");
    }

    Map<String, Object> ${bag} = spec.${bag};
${!header ? '' : `
    // A call passing the credential header as an argument its operation
    // declares sends that value, under the declared or the run-time name.
    String declared = authName(ctx);
    List<Object> own = new ArrayList<>();
    for (Param.CallArg arg : Param.callArgs(ctx, "header")) {
      String wire = arg.wire().toLowerCase(java.util.Locale.ROOT);
      if (arg.val() != null && (wire.equals(CRED_NAME) || wire.equals(declared))) {
        own.add(arg.val());
      }
    }
    // A call's own header of that name is the caller's credential too.
    Map<String, Object> call = null == ctx.ctrl ? null : ctx.ctrl.headers;
    if (null != call) {
      for (Map.Entry<String, Object> e : call.entrySet()) {
        String key = String.valueOf(e.getKey()).toLowerCase(java.util.Locale.ROOT);
        if (e.getValue() != null && (key.equals(CRED_NAME) || key.equals(declared))) {
          own.add(e.getValue());
        }
      }
    }
    if (!own.isEmpty()) {
      // A redirect to another origin drops what the registry knows.
      for (Object val : own) {
        ctx.utility.cleanAdd.apply(ctx, Struct.stringify(val));
      }
      credentialMark(ctx, true);
      return spec;
    }
`}
    // A client with auth switched off sends no credential.
    if (Boolean.FALSE.equals(Option.option(ctx, Option.OPTION.get("auth.active")))) {
${clear(spec.where, 'CRED_NAME')}      credentialMark(ctx, false);
      return spec;
    }

    Map<String, Object> scheme = Option.authScheme(ctx);
${spec.signed ? `
    // The hmac feature writes a signing scheme's credential on each attempt.
    if (null != scheme && "hmac".equals(scheme.get("kind"))) {
${clear(spec.where, 'CRED_NAME')}      return spec;
    }
` : ''}${header ? `
    Object ap = Option.option(ctx, Option.OPTION.get("auth.prefix"));
    String prefix = ap instanceof String ? (String) ap : "";
` : ''}
    String name = authName(ctx);
${header ? '' : `
    // A credential left under the declared name would travel beside the renamed one.
    if (!name.equals(CRED_NAME)) {
${clear(spec.where, 'CRED_NAME')}    }
`}
    Object given = Option.slotOption(ctx, scheme, null);
    String cred = given instanceof String ? (String) given : "";
    boolean sent = !cred.isEmpty();
${basicBlock}
    if (sent) {
${place(spec.where, 'name')}
    }
${header ? '' : `    else {
${clear(spec.where, 'name')}    }
`}
    credentialMark(ctx, sent);
    return spec;
  }
}
`
}


function credName(where: string, name: string): string {
  return 'header' === where ? name.toLowerCase() : name
}


// A cookie has no header of its own: place() writes it into `cookie` as
// `name=value`, so clear() frees that pair, not a header of that name. A
// header under the scheme's name is the caller's, and goes out.
function clear(where: string, name: string): string {
  if ('cookie' === where) {
    return `      applyCookie(headers, ${name}, null);\n`
  }
  if ('query' === where) {
    return `      query.remove(${name});\n`
  }
  return 'header' === where ? '' : `      headers.remove(${name});\n`
}


// The credential replaces the caller's header under either name, in any case.
function unspell(indent: number): string {
  const pad = ' '.repeat(indent)
  return `${pad}headers.keySet().removeIf((key) -> !key.equals(name)
${pad}    && (key.toLowerCase(java.util.Locale.ROOT).equals(CRED_NAME)
${pad}      || key.toLowerCase(java.util.Locale.ROOT).equals(declared)));
`
}


// The cookie header is shared with whatever cookies the caller set, so the
// credential's pair is spliced in and out rather than appended.
const COOKIE_HELPER = `
  // Rewrites the cookie header with the named pair removed, then set to the
  // value when it is not null; every other cookie is kept in order.
  static void applyCookie(Map<String, Object> headers, String name, String value) {
    Object existing = headers.get(COOKIE_HEADER);
    String cookie = existing instanceof String ? (String) existing : "";
    List<String> kept = PrepareHeaders.cookieKeep(cookie, List.of(name));
    if (value != null) {
      kept.add(name + "=" + value);
    }
    if (kept.isEmpty()) {
      headers.remove(COOKIE_HEADER);
    }
    else {
      headers.put(COOKIE_HEADER, String.join("; ", kept));
    }
  }
`


function place(where: string, name: string): string {
  if ('query' === where) {
    return `      // NO PREFIX IN A QUERY STRING: ?name=Bearer%20abc is not a thing any
      // API reads, so the auth.prefix option is dropped here deliberately.
      query.put(${name}, cred);`
  }

  if ('cookie' === where) {
    return `      // Spliced in, replacing an earlier pair of the same name, beside any
      // cookie the caller set. No prefix, for the same reason a query
      // parameter carries none.
      applyCookie(headers, ${name}, cred);`
  }

  return `${'header' === where ? unspell(6) : ''}      // A raw credential (empty prefix, e.g. an apiKey scheme) must go in
      // as-is; only a non-empty prefix (Bearer/Basic/OAuth) is space-joined.
      if ("".equals(prefix)) {
        headers.put(${name}, cred);
      }
      else {
        headers.put(${name}, prefix + " " + cred);
      }`
}


function javastr(s: string): string {
  return String(s).replace(/\\/g, '\\\\').replace(/"/g, '\\"')
}


export {
  PrepareAuth
}
