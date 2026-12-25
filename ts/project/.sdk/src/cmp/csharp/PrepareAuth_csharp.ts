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

  // Every scheme a set names is placed as its entry says, so each placement
  // one of them uses needs its code. A project's auth alone is the primary's.
  const placed = fact(model.main[KIT], 'schemes').filter((s: any) => 'hmac' !== s.kind)
  const wheres = [...new Set([authFact.in, ...placed.map((s: any) => s.in)])]
  const basic = (authFact.basic && 'header' === authFact.in) ||
    placed.some((s: any) => 'basic' === s.kind && 'header' === s.in)

  Folder({ name: 'utility' }, () => {
    File({ name: 'PrepareAuth.' + target.ext }, () => {
      Content(render({ Name: model.const.Name, suppressed: authFact.suppressed, wheres, basic }))
    })
  })
})


function render(spec: { Name: string, suppressed: boolean, wheres: string[], basic: boolean }): string {
  const Name = spec.Name
  const header = spec.wheres.includes('header')
  const query = spec.wheres.includes('query')
  const cookie = spec.wheres.includes('cookie')

  if (spec.suppressed) {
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

  return `// ${Name} SDK utility: prepareAuth - place each credential of the client's
// set of schemes where its scheme declares it, from the client options.

using Voxgig.Struct;

namespace ${Name}Sdk.Util;

public static partial class SdkUtility
{${cookie ? `
    private const string HeaderCookie = "cookie";
` : ''}
    private sealed record AuthPlacement(string Where, string Declared, string Name, string Prefix);

    // Where a scheme sends its credential, and under what name. A set of one
    // scheme takes the client's auth.name and auth.prefix options, beneath which
    // make-options sets the scheme's own.
    private static AuthPlacement PlacementOf(Context ctx, Dictionary<string, object?>? scheme, bool lone)
    {
        var auth = StructUtils.GetProp(scheme, "auth");
        var where = StructUtils.GetProp(auth, "in") as string ?? "header";
        string Fold(string name) => "header" == where ? name.ToLowerInvariant() : name;
        var declared = Fold(StructUtils.GetProp(auth, "name") as string ?? "");
        var asked = lone ? SdkOption.Option(ctx, SdkOption.OPTION["auth.name"]) : null;
        var prefix = lone ? SdkOption.Option(ctx, SdkOption.OPTION["auth.prefix"]) : StructUtils.GetProp(auth, "prefix");
        return new AuthPlacement(where, declared, asked is string given && "" != given ? Fold(given) : declared,
            prefix as string ?? "");
    }

    // The names a scheme's credential may sit under: the declared one and the
    // client's own; a signature's header, which the hmac feature writes.
    private static List<(string Where, string Name)> AuthNames(Context ctx, Dictionary<string, object?>? scheme,
        bool lone)
    {
        if ("hmac".Equals(StructUtils.GetProp(scheme, "kind")))
        {
            return StructUtils.GetPath(scheme, StructUtils.Jt("hmac", "header")) is string name && "" != name
                ? new List<(string, string)> { ("header", name.ToLowerInvariant()) }
                : new List<(string, string)>();
        }
        var at = PlacementOf(ctx, scheme, lone);
        return new List<(string, string)> { (at.Where, at.Declared), (at.Where, at.Name) };
    }

    // Sets the credential under a name, or with none removes it.
    private static void AuthPlace(Spec spec, string where, string name, string? value)
    {${query ? `
        if ("query" == where)
        {
            if (null == value)
            {
                spec.Query.Remove(name);
            }
            else
            {
                spec.Query[name] = value;
            }
            return;
        }
` : ''}${cookie ? `
        // A cookie has no header of its own: its pair sits in the cookie header.
        if ("cookie" == where)
        {
            var kept = CookieKeep(spec.Headers.GetValueOrDefault(HeaderCookie) as string ?? "",
                new List<string> { name });
            if (null != value)
            {
                kept.Add(name + "=" + value);
            }
            if (0 == kept.Count)
            {
                spec.Headers.Remove(HeaderCookie);
            }
            else
            {
                spec.Headers[HeaderCookie] = string.Join("; ", kept);
            }
            return;
        }
` : ''}
        if (null == value)
        {
            spec.Headers.Remove(name);
        }
        else
        {
            spec.Headers[name] = value;
        }
    }

    // What a scheme sends, from the option of its record. Not the held value, as
    // in ts: the secrets feature resolves at the transport, after this step, and
    // places there what it holds.
    private static string? SchemeCredential(Context ctx, Dictionary<string, object?>? scheme)
    {${spec.basic ? `
        // HTTP Basic joins the user and the password, base64-encoded. The password
        // may be empty (RFC 7617): Lob, for one, documents the key as the user with
        // a blank password (\`curl -u key:\`).
        if ("basic".Equals(StructUtils.GetProp(scheme, "kind")))
        {
            if (SdkOption.SlotOption(ctx, scheme, "user") is not string user || "" == user)
            {
                return null;
            }
            var pass = SdkOption.SlotOption(ctx, scheme, "pass") as string ?? "";
            var b64 = Convert.ToBase64String(System.Text.Encoding.UTF8.GetBytes(user + ":" + pass));
            // The joined, encoded pair is a wire form neither credential's own
            // registration covers.
            ctx.Utility!.CleanAdd(ctx, b64);
            return b64;
        }
` : ''}
        return SdkOption.SlotOption(ctx, scheme) as string;
    }
${header ? `
    // The header names of a set's schemes, declared and the client's own.
    private static List<string> AuthHeaderNames(Context ctx, List<Dictionary<string, object?>> schemes) =>
        schemes.SelectMany(scheme => AuthNames(ctx, scheme, 1 == schemes.Count))
            .Where(at => "header" == at.Where).Select(at => at.Name).ToList();

    // A call's own header under a scheme's name is the caller's credential: each
    // is registered, since a redirect to another origin drops what the registry knows.
    private static List<string> OwnHeaders(Context ctx, List<Dictionary<string, object?>> schemes)
    {
        var named = AuthHeaderNames(ctx, schemes);
        var own = new List<string>();
        void Keep(string name, object? val)
        {
            if (null != val && named.Contains(name))
            {
                own.Add(name);
                ctx.Utility!.CleanAdd(ctx, StructUtils.Stringify(val));
            }
        }
        foreach (var arg in CallArgs(ctx, "header"))
        {
            Keep(arg.Wire.ToLowerInvariant(), arg.Val);
        }
        foreach (var kv in ctx.Ctrl?.Headers ?? new Dictionary<string, object?>())
        {
            Keep(kv.Key.ToLowerInvariant(), kv.Value);
        }
        return own;
    }

    // The header names the request carries before this step places a credential:
    // a caller's header under a scheme's name in another case is not cleared, and
    // goes out.
    private static List<string> CarriedHeaders(Context ctx) =>
        (ctx.Spec?.Headers.Keys ?? Enumerable.Empty<string>()).Select(key => key.ToLowerInvariant()).ToList();
` : ''}
    // Whether the set's credential went onto this request, kept on the call's
    // context for the error a 401 or 403 becomes, with the feature it needed and
    // lacked. A scheme this step did not place counts as sent where the caller's
    // own header carries it, and with every one so carried there is no mark. None
    // where the secrets or station feature places the credential, later and
    // perhaps on another thread.
    private static void CredentialMark(Context ctx, Dictionary<string, object?>? set,
        List<Dictionary<string, object?>> lacking, List<string> carried, string? feature)
    {
        if (ctx.Out == null || SdkOption.SecretsActive(ctx))
        {
            return;
        }
        var lone = 1 == SdkOption.SetSchemes(set).Count;
        var missing = lacking.Where(scheme => !AuthNames(ctx, scheme, lone)
            .Any(at => "header" == at.Where && carried.Contains(at.Name))).ToList();
        if (0 == missing.Count)
        {
            if (0 == lacking.Count)
            {
                ctx.Out["credential"] = new Dictionary<string, object?> { ["sent"] = true };
            }
            return;
        }
        var needs = (StructUtils.GetProp(set, "option") as System.Collections.IList)?.Cast<object?>()
            .OfType<string>().Select(SdkOption.Path).ToList() ?? new List<string>();
        var theirs = missing.SelectMany(scheme =>
            (StructUtils.GetProp(scheme, "slot") as Dictionary<string, object?>)?.Values.OfType<string>()
                ?? Enumerable.Empty<string>()).Select(SdkOption.Path).ToList();
        var mark = new Dictionary<string, object?>
        {
            ["sent"] = false,
            ["off"] = SdkOption.Option(ctx, SdkOption.OPTION["auth.active"]) is false,
            ["needs"] = needs.Cast<object?>().ToList(),
            ["unset"] = needs.Where(need => theirs.Contains(need) &&
                !(SdkOption.OptionAt(ctx, need) is string value && "" != value)).Cast<object?>().ToList(),
        };
        if (null != feature)
        {
            mark["feature"] = feature;
        }
        ctx.Out["credential"] = mark;
    }

    internal static Spec PrepareAuthUtil(Context ctx)
    {
        var spec = ctx.Spec ?? throw ctx.MakeError("auth_no_spec",
            "Expected context spec property to be defined.");

        var set = SdkOption.DeclaredSet(ctx);
        var schemes = SdkOption.SetSchemes(set);
        var lone = 1 == schemes.Count;
        var off = SdkOption.Option(ctx, SdkOption.OPTION["auth.active"]) is false;
        var own = ${header ? 'OwnHeaders(ctx, schemes)' : 'new List<string>()'};

        // Every name the API's first set and this set send under is this step's,
        // and what it does not send there goes: a credential left under one would
        // travel beside the set's.
        var first = SdkOption.SetSchemes((StructUtils.GetProp(ctx.Config, "sets") as System.Collections.IList)?
            .Cast<object?>().FirstOrDefault());
        foreach (var scheme in first.Concat(schemes))
        {
            foreach (var at in AuthNames(ctx, scheme, lone && schemes.Contains(scheme)))
            {
                if (!("header" == at.Where && own.Contains(at.Name)))
                {
                    AuthPlace(spec, at.Where, at.Name, null);
                }
            }
        }

        var carried = ${header ? 'CarriedHeaders(ctx)' : 'new List<string>()'};
        // A call's own header under the scheme's name is its credential.
        bool OwnCarries(Dictionary<string, object?> scheme) =>
            AuthNames(ctx, scheme, lone).Any(at => "header" == at.Where && own.Contains(at.Name));

        // A client with auth switched off sends no credential, and is marked
        // before its set is read.
        var marked = off;
        var lacking = off ? schemes.Where(scheme => !OwnCarries(scheme)).ToList()
            : new List<Dictionary<string, object?>>();
        string? feature = null;
        foreach (var scheme in off ? new List<Dictionary<string, object?>>() : schemes)
        {
            if (OwnCarries(scheme))
            {
                marked = true;
                continue;
            }

            // The hmac feature writes the signature on each attempt, after this step.
            if ("hmac".Equals(StructUtils.GetProp(scheme, "kind")))
            {
                if (SdkOption.FeatureOption(ctx, "hmac", "active") is not true)
                {
                    marked = true;
                    lacking.Add(scheme);
                    feature ??= "hmac";
                }
                continue;
            }

            marked = true;
            var at = PlacementOf(ctx, scheme, lone);
            var cred = SchemeCredential(ctx, scheme);
            if (string.IsNullOrEmpty(cred))
            {
                lacking.Add(scheme);
                // A token is bought by the secrets feature where the caller holds none.
                feature ??= "secrets".Equals(StructUtils.GetProp(scheme, "feature")) ? "secrets" : null;
            }
            else
            {
                // A raw credential (empty prefix, e.g. an apiKey scheme) goes in as-is;
                // only a non-empty prefix (Bearer/Basic/OAuth) is space-joined.
                AuthPlace(spec, at.Where, at.Name, "header" == at.Where && "" != at.Prefix ? at.Prefix + " " + cred : cred);
            }
        }

        if (marked)
        {
            CredentialMark(ctx, set, lacking, carried, feature);
        }
        return spec;
    }
}
`
}


export {
  PrepareAuth
}
