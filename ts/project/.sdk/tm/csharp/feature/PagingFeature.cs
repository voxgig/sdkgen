// Pagination support for list operations. On the way out (PreRequest) it
// stamps page/limit (or a cursor) into the request query; on the way back
// (PreResult) it reads the server's pagination signals - a `Link:
// rel="next"` header, `X-Page`/`X-Next-Page`/`X-Total-Count` headers, or
// `next`/`cursor`/`nextCursor`/`hasMore` fields in the body (snake_case
// forms too) - and records them on `ctx.Result.Paging` and `Ctrl.Paging`. A per-call cursor/page from ctrl takes
// priority (used by auto-iteration). Parameter names (`pageParam`,
// `limitParam`, `cursorParam`), the page size (`limit`) and the start page
// (`startPage`, default 1) are configurable.

using System.Text.RegularExpressions;

using Voxgig.Struct;

using static ProjectNameSdk.Feature.FeatureOptions;

namespace ProjectNameSdk.Feature;

public class PagingFeature : BaseFeature
{
    private ProjectNameSDK? _client;
    private Dictionary<string, object?>? _options;
    private readonly object _lock = new();

    // Activity tracking (mirrors the ts client._paging record).
    public Dictionary<string, object?>? Last;

    private static readonly Regex LinkNextRe =
        new(@"<([^>]+)>\s*;\s*rel=""?next""?", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    public PagingFeature()
    {
        Version = "0.0.1";
        Name = "paging";
        Active = true;
    }

    public override void Init(Context ctx, Dictionary<string, object?> options)
    {
        _client = ctx.Client;
        _options = options;
        Active = FoptBool(options, "active", false);
    }

    public override void PreRequest(Context ctx)
    {
        if (!Active || !IsList(ctx))
        {
            return;
        }
        var spec = ctx.Spec;
        if (spec == null)
        {
            return;
        }
        spec.Query ??= new Dictionary<string, object?>();

        var pageParam = FoptStr(_options, "pageParam", "page");
        var limitParam = FoptStr(_options, "limitParam", "limit");
        var cursorParam = FoptStr(_options, "cursorParam", "cursor");

        // A per-call cursor/page from ctrl takes priority (auto-iteration).
        var paging = ctx.Ctrl?.Paging;

        // GraphQL paginates through operation VARIABLES, not the query
        // string. This hook runs after MakeSpec, so spec.Body already holds
        // the { query, variables } envelope, and before MakeFetchDef
        // serialises it.
        if ("graphql" == StructUtils.GetProp(ctx.Point, "kind") as string)
        {
            GraphqlPreRequest(ctx, paging);
            return;
        }

        object? cursor = null;
        var hasCursor = paging != null && paging.TryGetValue("cursor", out cursor) && cursor != null;
        object? nextLink = null;
        if (hasCursor)
        {
            Place(ctx, cursorParam)[cursorParam] = cursor;
        }
        else if (paging != null && paging.TryGetValue("next", out nextLink) && nextLink is string link &&
            !Foreign(link, spec.Base))
        {
            Follow(spec, (string)nextLink!);
        }
        else
        {
            // A record written back by PreResult holds the page just fetched
            // as "page" and the one to fetch as "nextPage", so nextPage wins.
            var page = Opt(paging, "nextPage") ?? Opt(paging, "page");
            if (page == null && !ByCursor(ctx.Point, cursorParam, pageParam))
            {
                page = FoptInt(_options, "startPage", 1);
            }
            Fill(ctx, pageParam, page);
        }

        if (Opt(_options, "limit") != null)
        {
            Fill(ctx, limitParam, FoptInt(_options, "limit", 0));
        }
    }

    // Relay pagination: the cursor is the `after` variable (or whatever the
    // model named it), and the page size is `first`.
    private void GraphqlPreRequest(Context ctx, Dictionary<string, object?>? paging)
    {
        if (ctx.Spec?.Body is not Dictionary<string, object?> body)
        {
            return;
        }

        if (body.TryGetValue("variables", out var vv) &&
            vv is Dictionary<string, object?> existing)
        {
            // reuse
            vv = existing;
        }
        else
        {
            vv = new Dictionary<string, object?>();
            body["variables"] = vv;
        }
        var variables = (Dictionary<string, object?>)vv;

        var afterVar = FoptStr(_options, "afterVar", "after");
        var firstVar = FoptStr(_options, "firstVar", "first");

        // Only bind variables the operation actually declares, or the server
        // rejects the document.
        var declared = new HashSet<string>();
        if (StructUtils.GetPath(ctx.Point, StructUtils.Jt("graphql", "vars"))
            is List<object?> varlist)
        {
            foreach (var v in varlist)
            {
                if (StructUtils.GetProp(v, "name") is string name)
                {
                    declared.Add(name);
                }
            }
        }

        object? cursor = null;
        if (paging != null && paging.TryGetValue("cursor", out cursor) &&
            cursor != null && declared.Contains(afterVar))
        {
            variables[afterVar] = cursor;
        }

        if (Opt(_options, "limit") != null && declared.Contains(firstVar) &&
            (!variables.TryGetValue(firstVar, out var fv) || fv == null))
        {
            variables[firstVar] = FoptInt(_options, "limit", 0);
        }
    }

    public override void PreResult(Context ctx)
    {
        if (!Active || !IsList(ctx))
        {
            return;
        }
        var result = ctx.Result;
        if (result == null)
        {
            return;
        }

        var headers = result.Headers;
        var body = result.Body;

        // The parts of a page the model finds in the answer. Each is read at
        // its path alone, and the others under their usual names in the body.
        var form = Form(ctx.Point);

        var paging = new Dictionary<string, object?>
        {
            ["hasMore"] = false,
        };
        HeaderNum(headers, "x-page", paging, "page");
        Num(At(result, Opt(form, "total")), paging, "totalCount");
        HeaderNum(headers, "x-total-count", paging, "totalCount");
        HeaderNum(headers, "x-next-page", paging, "nextPage");

        // Link: <...>; rel="next"
        var (link, hasLink) = FheaderGet(headers, "link");
        if (hasLink && link is string ls)
        {
            var m = LinkNextRe.Match(ls);
            if (m.Success)
            {
                paging["next"] = m.Groups[1].Value;
            }
        }

        // Set when the response states hasMore outright, rather than leaving
        // it to be inferred from the presence of a cursor.
        var explicitMore = false;

        // Relay connections carry the cursor in pageInfo, at the path the
        // model recorded for this op.
        if (StructUtils.GetPath(ctx.Point, StructUtils.Jt("graphql", "page"))
                is Dictionary<string, object?> page
            && body is Dictionary<string, object?>)
        {
            // `connpath` locates the connection object inside the response
            // envelope (data.<field>); the cursor/more paths are relative
            // to it.
            object? conn = body;
            if (page.TryGetValue("connpath", out var cpv) &&
                cpv is string connpath && "" != connpath)
            {
                var sub = StructUtils.GetPath(body, connpath);
                if (sub != null)
                {
                    conn = sub;
                }
            }

            if (page.TryGetValue("cursor", out var curv) &&
                curv is string cursorpath && "" != cursorpath)
            {
                var c = StructUtils.GetPath(conn, cursorpath);
                if (c != null)
                {
                    paging["cursor"] = c;
                }
            }

            if (page.TryGetValue("more", out var mv) &&
                mv is string morepath && "" != morepath)
            {
                if (StructUtils.GetPath(conn, morepath) is bool more)
                {
                    paging["hasMore"] = more;
                    explicitMore = true;
                }
            }
        }

        var mode = FoptStr(_options, "next", "auto");
        var next = Mark(At(result, Opt(form, "next")));
        if (next != null)
        {
            paging[IsLink(next, mode) ? "next" : "cursor"] = next;
        }
        if (Opt(form, "cursor") != null)
        {
            paging.Remove("cursor");
            var cursor = Mark(At(result, Opt(form, "cursor")));
            if (cursor != null)
            {
                paging["cursor"] = cursor;
            }
        }
        if (At(result, Opt(form, "more")) is bool flag)
        {
            paging["hasMore"] = flag;
            explicitMore = true;
        }

        // Body-level signals; snake_case forms are read first so camelCase wins.
        if (body is Dictionary<string, object?> bm)
        {
            if (Opt(form, "next") == null && Opt(bm, "next") != null)
            {
                if (IsLink(Opt(bm, "next"), mode))
                {
                    paging.TryAdd("next", Opt(bm, "next"));
                }
                else if (Opt(form, "cursor") == null)
                {
                    paging["cursor"] = Opt(bm, "next");
                }
            }
            if (Opt(form, "cursor") == null)
            {
                foreach (var name in new[] { "next_cursor", "cursor", "nextCursor" })
                {
                    if (Opt(bm, name) != null)
                    {
                        paging["cursor"] = Opt(bm, name);
                    }
                }
            }
            if (!paging.TryGetValue("nextPage", out var np0) || np0 == null)
            {
                bm.TryGetValue("nextPage", out var np);
                if (np == null)
                {
                    bm.TryGetValue("next_page", out np);
                }
                switch (np)
                {
                    case int n:
                        paging["nextPage"] = n;
                        break;
                    case long n:
                        paging["nextPage"] = (int)n;
                        break;
                    case double n:
                        paging["nextPage"] = (int)n;
                        break;
                    case string s:
                        paging["nextPage"] = s;
                        break;
                }
            }
            foreach (var name in new[] { "has_more", "hasMore" })
            {
                if (Opt(form, "more") == null && Opt(bm, name) is bool more)
                {
                    paging["hasMore"] = more;
                    explicitMore = true;
                }
            }
        }

        // A link to another origin is recorded, never followed, and ends the walk.
        var baseUrl = ctx.Spec?.Base ?? Util.SdkOption.Option(ctx, Util.SdkOption.OPTION["base"]) as string;
        if (paging.TryGetValue("next", out var rl) && rl is string rawNext && ctx.Spec != null)
        {
            paging["next"] = Resolve(rawNext, ctx.Spec.Url);
        }
        if (paging.TryGetValue("next", out var nl) && nl is string nextUrl && Foreign(nextUrl, baseUrl))
        {
            paging["foreign"] = nextUrl;
            paging.Remove("next");
        }

        // Cursor presence only INFERS another page. When the server stated
        // the answer outright - relay's `hasNextPage: false`, or a body
        // `hasMore` - that wins: a final page normally carries both an end
        // cursor and hasNextPage false, and inferring from the cursor there
        // would send the caller back for a page that does not exist, forever.
        if (!explicitMore && !Equals(paging["hasMore"], true) &&
            ((paging.TryGetValue("next", out var n2) && n2 != null) ||
             (paging.TryGetValue("cursor", out var c2) && c2 != null) ||
             (paging.TryGetValue("nextPage", out var np2) && np2 != null)))
        {
            paging["hasMore"] = true;
        }

        if (paging.ContainsKey("foreign") &&
            (!paging.TryGetValue("cursor", out var c3) || c3 == null) &&
            (!paging.TryGetValue("nextPage", out var np3) || np3 == null))
        {
            paging["hasMore"] = false;
        }

        result.Paging = paging;
        lock (_lock)
        {
            Last = paging;
        }

        if (ctx.Ctrl != null)
        {
            // The Context shares the caller's paging map by reference, so
            // refill it in place; a fresh map on Ctrl never reaches the caller.
            if (ctx.Ctrl.Paging != null)
            {
                ctx.Ctrl.Paging.Clear();
                foreach (var kv in paging)
                {
                    ctx.Ctrl.Paging[kv.Key] = kv.Value;
                }
            }
            else
            {
                ctx.Ctrl.Paging = paging;
            }
        }
    }

    // Where the model says a list on this point puts the parts of a page.
    internal static Dictionary<string, object?>? Form(object? point) =>
        StructUtils.GetPath(point, StructUtils.Jt("transform", "page")) as Dictionary<string, object?>;

    // What the answer holds at a path the model writes between backticks.
    internal static object? At(Result result, object? path) =>
        path is not string text ? null : StructUtils.GetPath(new Dictionary<string, object?>
        {
            ["headers"] = result.Headers,
            ["body"] = result.Body,
        }, text.Replace("`", ""));

    // A cursor or a link is text or a number. An empty text is none, as a last
    // page's cursor often is.
    internal static object? Mark(object? val) =>
        val is int or long or double or decimal || (val is string s && "" != s) ? val : null;

    // Where a name travels: in the body where the route's body declares it,
    // else in the query.
    internal static Dictionary<string, object?> Place(Context ctx, string name)
    {
        var spec = ctx.Spec!;
        if (!InBody(ctx.Point, name))
        {
            return spec.Query;
        }
        spec.Body ??= new Dictionary<string, object?>();
        return spec.Body as Dictionary<string, object?> ?? spec.Query;
    }

    internal static void Fill(Context ctx, string name, object? val)
    {
        var place = Place(ctx, name);
        if (val != null && Opt(place, name) == null)
        {
            place[name] = val;
        }
    }

    internal static bool InBody(object? point, string name) =>
        StructUtils.GetProp(point, "fields") is List<object?> fields && fields.Contains(name);

    internal static bool Declares(object? point, string name) =>
        InBody(point, name) ||
        (StructUtils.GetPath(point, StructUtils.Jt("args", "query")) is List<object?> query &&
            query.Any(arg => name.Equals(StructUtils.GetProp(arg, "name")) ||
                name.Equals(StructUtils.GetProp(arg, "orig"))));

    // A route that takes or answers a cursor and declares no page number starts
    // without one, since its server may refuse a parameter it does not declare.
    internal static bool ByCursor(object? point, string cursorParam, string pageParam) =>
        !Declares(point, pageParam) &&
        (Opt(Form(point), "cursor") != null || Declares(point, cursorParam));

    private static readonly Regex Origin =
        new(@"^[a-z][a-z0-9+.-]*://[^/?#]*", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    // Under the `next` option's default, a URL or an absolute path is a link
    // and anything else a cursor; `cursor` and `url` pin the reading.
    internal static bool IsLink(object? next, string mode) =>
        next is string s && (mode == "url" ||
            (mode != "cursor" && (Origin.IsMatch(s) || s.StartsWith('/'))));

    private static string OriginOf(string? text)
    {
        var m = Origin.Match(text ?? "");
        return m.Success ? m.Value.ToLowerInvariant() : "";
    }

    internal static bool Foreign(string link, string? baseUrl)
    {
        var origin = OriginOf(link);
        return origin != "" && origin != OriginOf(baseUrl);
    }

    private static readonly Regex Scheme = new Regex("^[a-z][a-z0-9+.-]*:", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    // RFC 3986 reference resolution against the URL of the request that
    // returned the link. A link on that URL's origin comes back as its path and
    // query; an absolute link is left as the server wrote it.
    internal static string Resolve(string link, string? url)
    {
        if (string.IsNullOrEmpty(url) || Scheme.IsMatch(link))
        {
            return link;
        }
        var bare = !Origin.IsMatch(url);
        var holder = "http://placeholder.invalid" + (url.StartsWith('/') ? "" : "/");
        if (!System.Uri.TryCreate(bare ? holder + url : url, System.UriKind.Absolute, out var from) ||
            !System.Uri.TryCreate(from, link, out var to))
        {
            return link;
        }
        if (to.GetLeftPart(System.UriPartial.Authority) != from.GetLeftPart(System.UriPartial.Authority))
        {
            return to.GetComponents(System.UriComponents.HttpRequestUrl, System.UriFormat.UriEscaped);
        }
        return to.GetComponents(System.UriComponents.PathAndQuery, System.UriFormat.UriEscaped);
    }

    // The request goes to the link's path and query, on the SDK's own origin.
    internal static void Follow(Spec spec, string next)
    {
        var rest = Origin.Replace(next, "", 1);
        var hash = rest.IndexOf('#');
        if (hash >= 0)
        {
            rest = rest.Substring(0, hash);
        }
        var mark = rest.IndexOf('?');
        var path = mark < 0 ? rest : rest.Substring(0, mark);
        var rawquery = mark < 0 ? "" : rest.Substring(mark + 1);

        var query = new Dictionary<string, object?>();
        foreach (var pair in rawquery.Split('&'))
        {
            if (pair.Length == 0)
            {
                continue;
            }
            var eq = pair.IndexOf('=');
            var key = eq < 0 ? pair : pair.Substring(0, eq);
            var val = eq < 0 ? "" : pair.Substring(eq + 1);
            query[Unescape(key)] = Unescape(val);
        }
        foreach (var key in spec.AuthQuery)
        {
            query[key] = spec.Query.TryGetValue(key, out var v) ? v : null;
        }

        var origin = Origin.Match(spec.Base ?? "");
        spec.Base = origin.Success ? origin.Value : "";
        spec.Prefix = "";
        spec.Path = path;
        spec.Suffix = "";
        spec.Followed = true;
        spec.Query = query;
    }

    private static string Unescape(string text)
    {
        try
        {
            return System.Uri.UnescapeDataString(text.Replace('+', ' '));
        }
        catch (System.UriFormatException)
        {
            return text;
        }
    }

    private bool IsList(Context ctx)
    {
        var opname = ctx.Op?.Name ?? "";
        var ops = FoptStrList(_options, "ops") ?? new List<string> { "list" };
        return ops.Contains(opname);
    }

    private static void HeaderNum(Dictionary<string, object?>? headers, string name,
        Dictionary<string, object?> paging, string key)
    {
        var (v, _) = FheaderGet(headers, name);
        Num(v, paging, key);
    }

    private static void Num(object? v, Dictionary<string, object?> paging, string key)
    {
        if (v is string s)
        {
            var n = FparseInt(s, -1);
            if (n >= 0)
            {
                paging[key] = n;
            }
            return;
        }
        switch (v)
        {
            case int n:
                paging[key] = n;
                break;
            case long n:
                paging[key] = (int)n;
                break;
            case double n:
                paging[key] = (int)n;
                break;
        }
    }
}
