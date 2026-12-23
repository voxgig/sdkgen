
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

  const active = !authFact.suppressed
  const where = authFact.in
  const name = authFact.name
  // A scheme the caller may choose instead of the primary needs its branch too.
  const schemes = fact(model.main[KIT], 'schemes')
  const basic = authFact.basic || schemes.some((s: any) => 'basic' === s.kind)
  const signed = schemes.some((s: any) => 'hmac' === s.kind)

  Folder({ name: 'utility' }, () => {
    File({ name: 'PrepareAuth.' + target.ext }, () => {
      Content(render({
        Name: model.const.Name,
        active,
        where,
        name,
        basic,
        signed,
      }))
    })
  })
})


function render(spec: {
  Name: string, active: boolean, where: string, name: string, basic: boolean, signed: boolean
}): string {
  const Name = spec.Name

  if (!spec.active) {
    return `// ${Name} SDK utility: prepareAuth - this SDK is built with auth
// switched off, so there is no credential to place.

namespace ${Name}Sdk.Util;

public static partial class SdkUtility
{
    // Still in the pipeline: MakeSpec calls PrepareAuth unconditionally, and
    // a missing spec is still the same error it always was.
    internal static Spec PrepareAuthUtil(Context ctx)
    {
        return ctx.Spec ?? throw ctx.MakeError("auth_no_spec",
            "Expected context spec property to be defined.");
    }
}
`
  }

  if ('query' === spec.where) {
    return renderQuery(Name, csstr(spec.name), spec.signed)
  }

  if ('cookie' === spec.where) {
    return renderCookie(Name, csstr(spec.name), spec.signed)
  }

  return renderHeader(Name, csstr(String(spec.name).toLowerCase()), spec.basic, spec.signed)
}


function renderHeader(Name: string, cred: string, basic: boolean, signed: boolean): string {
  // HTTP Basic is header-only by definition (`Authorization: Basic
  // base64(user:pass)`), so the branch is emitted only here, and only when
  // the model says this API uses it.
  const basicBlock = basic ? `
        // HTTP Basic joins the user and the password, base64-encoded. The
        // password may be empty (RFC 7617): Lob, for one, documents the key
        // as the user with a blank password (\`curl -u key:\`).
        if ("basic".Equals(scheme?.GetValueOrDefault("kind")))
        {
            var pass = SdkOption.SlotOption(ctx, scheme, "pass");
            var none = cred == null || (cred is string userStr && userStr == "");

            if (!none)
            {
                var basicPrefix = "";
                if (SdkOption.Option(ctx, SdkOption.OPTION["auth.prefix"]) is string bp)
                {
                    basicPrefix = bp;
                }
                var b64 = Convert.ToBase64String(System.Text.Encoding.UTF8.GetBytes(
                    (cred as string ?? "") + ":" + (pass as string ?? "")));
                // The joined, encoded pair is a wire form neither credential's
                // own registration covers.
                ctx.Utility!.CleanAdd(ctx, b64);
${unspell(16)}                headers[name] = basicPrefix == ""
                    ? b64
                    : basicPrefix + " " + b64;
            }

            CredentialMark(ctx, !none);
            return spec;
        }
` : ''

  return `// ${Name} SDK utility: prepareAuth - shape the ${cred} header
// from the client options.

using Voxgig.Struct;

namespace ${Name}Sdk.Util;

public static partial class SdkUtility
{
    private const string HeaderAuth = "${cred}";
${authName('HeaderAuth', true)}
    internal static Spec PrepareAuthUtil(Context ctx)
    {
        var spec = ctx.Spec ?? throw ctx.MakeError("auth_no_spec",
            "Expected context spec property to be defined.");

        var headers = spec.Headers;

        // A call passing the credential header as an argument its operation
        // declares sends that value, under the declared or the run-time name.
        var declared = PrepareAuthName(ctx);
        var own = new List<object?>();
        foreach (var arg in CallArgs(ctx, "header"))
        {
            var wire = arg.Wire.ToLowerInvariant();
            if (arg.Val != null && (wire == HeaderAuth.ToLowerInvariant() || wire == declared))
            {
                own.Add(arg.Val);
            }
        }
        // A call's own header of that name is the caller's credential too.
        foreach (var kv in ctx.Ctrl?.Headers ?? new Dictionary<string, object?>())
        {
            var key = kv.Key.ToLowerInvariant();
            if (kv.Value != null && (key == HeaderAuth.ToLowerInvariant() || key == declared))
            {
                own.Add(kv.Value);
            }
        }
        if (0 < own.Count)
        {
            // A redirect to another origin drops what the registry knows.
            foreach (var val in own)
            {
                ctx.Utility!.CleanAdd(ctx, StructUtils.Stringify(val));
            }
            CredentialMark(ctx, true);
            return spec;
        }

        // A client with auth switched off sends no credential.
        if (SdkOption.Option(ctx, SdkOption.OPTION["auth.active"]) is false)
        {
            CredentialMark(ctx, false);
            return spec;
        }

        var scheme = SdkOption.AuthScheme(ctx);
${signedBlock(signed, '')}
        var name = PrepareAuthName(ctx);

        var cred = SdkOption.SlotOption(ctx, scheme);
${basicBlock}
        var skip = cred == null || (cred is string credStr && credStr == "");

        if (!skip)
        {
            var authPrefix = "";
            if (SdkOption.Option(ctx, SdkOption.OPTION["auth.prefix"]) is string ap)
            {
                authPrefix = ap;
            }
            var credVal = cred as string ?? "";
${unspell(12)}            // Empty prefix (raw apiKey credential) must not add a leading space.
            headers[name] = authPrefix == ""
                ? credVal
                : authPrefix + " " + credVal;
        }

        CredentialMark(ctx, !skip);
        return spec;
    }
}
`
}


// QUERY. MakeSpec fills spec.Query before it calls PrepareAuth, and MakeUrl
// reads spec.Query afterwards (via MakeFetchDef), url-escaping every key and
// value - so the credential placed here reaches the wire as `?name=value`.
// A signing scheme's credential is the signature the hmac feature writes on
// each attempt, so nothing is placed here.
function signedBlock(signed: boolean, clear: string): string {
  return !signed ? '' : `
        if ("hmac".Equals(scheme?.GetValueOrDefault("kind")))
        {
${'' === clear ? '' : '            ' + clear + '\n'}            return spec;
        }
`
}


// The credential replaces the caller's header under either name, in any case.
function unspell(indent: number): string {
  const pad = ' '.repeat(indent)
  return `${pad}foreach (var key in headers.Keys.ToList())
${pad}{
${pad}    var lower = key.ToLowerInvariant();
${pad}    if (key != name && (lower == HeaderAuth || lower == declared))
${pad}    {
${pad}        headers.Remove(key);
${pad}    }
${pad}}
`
}


function renderQuery(Name: string, cred: string, signed: boolean): string {
  return `// ${Name} SDK utility: prepareAuth - carry the API credential in the
// ${cred} query parameter, from the client options.

using Voxgig.Struct;

namespace ${Name}Sdk.Util;

public static partial class SdkUtility
{
    private const string QueryAuth = "${cred}";
${authName('QueryAuth', false)}
    internal static Spec PrepareAuthUtil(Context ctx)
    {
        var spec = ctx.Spec ?? throw ctx.MakeError("auth_no_spec",
            "Expected context spec property to be defined.");

        var query = spec.Query;

        // A client with auth switched off sends no credential.
        if (SdkOption.Option(ctx, SdkOption.OPTION["auth.active"]) is false)
        {
            query.Remove(QueryAuth);
            CredentialMark(ctx, false);
            return spec;
        }

        var scheme = SdkOption.AuthScheme(ctx);
${signedBlock(signed, 'query.Remove(QueryAuth);')}
        var name = PrepareAuthName(ctx);

        // A credential left under the declared name would travel beside the renamed one.
        if (name != QueryAuth)
        {
            query.Remove(QueryAuth);
        }

        var cred = SdkOption.SlotOption(ctx, scheme);

        var skip = cred == null || (cred is string credStr && credStr == "");

        if (skip)
        {
            query.Remove(name);
        }
        else
        {
            var credVal = cred as string ?? "";
            // NO PREFIX IN A QUERY STRING. \`?token=Bearer%20abc\` is not a thing
            // any API reads; the prefix is a header convention, so
            // options.auth.prefix is dropped here deliberately rather than
            // silently concatenated.
            query[name] = credVal;
        }

        CredentialMark(ctx, !skip);
        return spec;
    }
}
`
}


function renderCookie(Name: string, cred: string, signed: boolean): string {
  return `// ${Name} SDK utility: prepareAuth - carry the API credential in the
// ${cred} cookie, from the client options.

using Voxgig.Struct;

namespace ${Name}Sdk.Util;

public static partial class SdkUtility
{
    private const string CookieAuth = "${cred}";
    private const string HeaderCookie = "cookie";
${authName('CookieAuth', false)}
    // Rewrites the cookie header with the named pair removed, then set to the
    // value when it is not null; every other cookie is kept in order.
    private static void PrepareAuthCookie(Dictionary<string, object?> headers, string name, string? value)
    {
        var existing = headers.TryGetValue(HeaderCookie, out var current) ? current as string : null;
        var kept = CookieKeep(existing ?? "", new List<string> { name });
        if (value != null)
        {
            kept.Add(name + "=" + value);
        }
        if (kept.Count == 0)
        {
            headers.Remove(HeaderCookie);
        }
        else
        {
            headers[HeaderCookie] = string.Join("; ", kept);
        }
    }

    internal static Spec PrepareAuthUtil(Context ctx)
    {
        var spec = ctx.Spec ?? throw ctx.MakeError("auth_no_spec",
            "Expected context spec property to be defined.");

        var headers = spec.Headers;

        // A client with auth switched off sends no credential.
        if (SdkOption.Option(ctx, SdkOption.OPTION["auth.active"]) is false)
        {
            PrepareAuthCookie(headers, CookieAuth, null);
            CredentialMark(ctx, false);
            return spec;
        }

        var scheme = SdkOption.AuthScheme(ctx);
${signedBlock(signed, 'PrepareAuthCookie(headers, CookieAuth, null);')}
        var name = PrepareAuthName(ctx);

        // A credential left under the declared name would travel beside the renamed one.
        if (name != CookieAuth)
        {
            PrepareAuthCookie(headers, CookieAuth, null);
        }

        var cred = SdkOption.SlotOption(ctx, scheme);

        var skip = cred == null || (cred is string credStr && credStr == "");

        // Spliced in, replacing an earlier pair of the same name, beside any
        // cookie the caller set. No prefix - a cookie value is the credential
        // itself.
        PrepareAuthCookie(headers, name, skip ? null : cred as string ?? "");

        CredentialMark(ctx, !skip);
        return spec;
    }
}
`
}


// The client's `auth.name` option, when set, replaces the declared name; a
// header name travels lower-cased.
function authName(declared: string, header: boolean): string {
  return `
    // The client's auth.name option, when set, replaces the name the API declares.
    private static string PrepareAuthName(Context ctx) =>
        SdkOption.Option(ctx, SdkOption.OPTION["auth.name"]) is string name && name != ""
            ? ${header ? 'name.ToLowerInvariant()' : 'name'} : ${declared};

${!header ? '' : `    // A header the caller set under the scheme's name, in any case, goes out
    // where no credential is placed, and is replaced where one is.
    private static bool OwnSpelled(Context ctx, IDictionary<string, object?>? headers)
    {
        var named = new[] { ${declared}.ToLowerInvariant(), PrepareAuthName(ctx) };
        return headers != null && headers.Keys.Any(key => named.Contains(key.ToLowerInvariant()));
    }

`}    // Whether a credential went onto this request under the scheme's name, kept on
    // the call's context for the error a 401 or 403 becomes. None where the secrets
    // feature places the credential, later and perhaps on another thread.
    private static void CredentialMark(Context ctx, bool sent)
    {
        if (ctx.Out == null || SdkOption.SecretsActive(ctx))
        {
            return;
        }
${!header ? '' : `        if (!sent && OwnSpelled(ctx, ctx.Spec?.Headers))
        {
            return;
        }
`}        if (sent)
        {
            ctx.Out["credential"] = new Dictionary<string, object?> { ["sent"] = sent };
            return;
        }
        var needs = SdkOption.AuthScheme(ctx)?.GetValueOrDefault("needs") as System.Collections.IList
            ?? ctx.Config?.GetValueOrDefault("needs") as System.Collections.IList;
        var listed = null == needs ? new List<object?>() : needs.Cast<object?>().ToList();
        ctx.Out["credential"] = new Dictionary<string, object?>
        {
            ["sent"] = sent,
            ["off"] = SdkOption.Option(ctx, SdkOption.OPTION["auth.active"]) is false,
            ["needs"] = listed,
            ["unset"] = listed.Where(need =>
                !(SdkOption.OptionAt(ctx, need?.ToString() ?? "") is string value && 0 < value.Length)).ToList(),
        };
    }
`
}


function csstr(s: string): string {
  return String(s).replace(/\\/g, '\\\\').replace(/"/g, '\\"')
}


export {
  PrepareAuth
}
