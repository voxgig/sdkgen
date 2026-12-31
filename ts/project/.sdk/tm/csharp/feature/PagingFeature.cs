// Pagination support for list operations. On the way out (PreRequest) it
// stamps page/limit (or a cursor) into the request query; on the way back
// (PreResult) it reads the server's pagination signals - a `Link:
// rel="next"` header, `X-Page`/`X-Next-Page`/`X-Total-Count` headers, or
// `next`/`cursor`/`nextCursor`/`hasMore` fields in the body (snake_case
// forms too) - and records them on `ctx.Result.Paging` and `Ctrl.Paging`. A per-call cursor/page from ctrl takes
// priority (used by auto-iteration). Parameter names (`pageParam`,
// `limitParam`, `cursorParam`) and the start page (`startPage`) are the
// model's where no option sets them.

using System.Text.RegularExpressions;

using Voxgig.Struct;

using ProjectNameSdk.Util;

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

    // What the next page can be asked for with, best first.
    private static readonly string[] Parts = { "cursor", "next", "nextPage" };

    // The places of a next page in a body. A body with one of them, even an
    // empty one, says there whether a page follows, and its counts are not read.
    private static readonly string[] Places =
    {
        "next", "cursor", "nextCursor", "next_cursor", "nextPage", "next_page", "hasMore", "has_more",
    };

    private static readonly string[] Pages =
    {
        "totalPages", "total_pages", "pageCount", "page_count", "lastPage", "last_page",
        "numPages", "num_pages", "pages",
    };

    private static readonly string[] Sizes =
    {
        "pageSize", "page_size", "perPage", "per_page", "itemsPerPage", "items_per_page", "limit",
    };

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

        // A per-call cursor/page from ctrl takes priority (auto-iteration).
        var paging = ctx.Ctrl?.Paging;

        // GraphQL paginates through operation VARIABLES, not the query
        // string. This hook runs after MakeSpec, so spec.Body already holds
        // the { query, variables } envelope, and before MakeFetchDef
        // serialises it.
        if (Graphql(ctx.Point))
        {
            GraphqlPreRequest(ctx, paging);
            return;
        }

        var linked = Opt(paging, "next") is string link && !Foreign(ctx, link) ? link : null;
        var part = Order(ctx.Point).Find(one => null != ("next" == one ? linked : Opt(paging, one)));

        if ("cursor" == part)
        {
            var name = ParamOf(ctx.Point, "cursor");
            Place(ctx, name)[name] = Opt(paging, "cursor");
        }
        else if ("next" == part)
        {
            ctx.Out["paging"] = new Dictionary<string, object?> { ["origin"] = Util.SdkUtility.OriginOf(spec.Base ?? "") };
            Follow(spec, linked!);
        }
        else
        {
            // A record written back by PreResult holds the page just fetched
            // as "page" and the one to fetch as "nextPage", so nextPage wins.
            var pageParam = ParamOf(ctx.Point, "nextPage");
            var page = Opt(paging, "nextPage") ?? Opt(paging, "page") ?? First(ctx.Point);
            Fill(ctx, pageParam, page);
        }

        if (Opt(_options, "limit") != null)
        {
            Fill(ctx, ParamOf(ctx.Point, "limit"), FoptInt(_options, "limit", 0));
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
        Read(ctx, false);
    }

    // Only now are the records of a page unwrapped, and one without any ends a
    // scroll.
    public override void PreDone(Context ctx)
    {
        if (ctx.Result?.Paging != null && ctx.Result.Resdata is List<object?> list && list.Count == 0)
        {
            Read(ctx, true);
        }
    }

    private void Read(Context ctx, bool empty)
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
        Set(paging, "nextPage", Next(Opt(paging, "nextPage")));

        // Link: <...>; rel="next"
        var (link, hasLink) = FheaderGet(headers, "link");
        if (hasLink && link is string ls)
        {
            var m = LinkNextRe.Match(ls);
            if (m.Success && !None(m.Groups[1].Value))
            {
                paging["next"] = m.Groups[1].Value;
            }
        }

        // Whether another page follows, where the answer states it.
        bool? explicitMore = null;

        // Relay connections carry the cursor in pageInfo, at the path the
        // model recorded for this op.
        if (StructUtils.GetPath(ctx.Point, StructUtils.Jt("graphql", "page"))
                is Dictionary<string, object?> places
            && body is Dictionary<string, object?>)
        {
            // `connpath` locates the connection object inside the response
            // envelope (data.<field>); the cursor/more paths are relative
            // to it.
            var conn = Held(body, Opt(places, "connpath")) ?? body;
            if (Opt(places, "cursor") != null)
            {
                Set(paging, "cursor", Mark(Held(conn, Opt(places, "cursor"))));
            }
            explicitMore = Flag(Held(conn, Opt(places, "more")), explicitMore);
        }

        // A `next` is a link, the number of a page, a cursor, or whether one follows.
        var mode = FoptStr(_options, "next", "auto");
        var bm = body as Dictionary<string, object?>;
        var held = Opt(form, "next") == null ? Opt(bm, "next") : At(result, Opt(form, "next"));
        var next = Cursor(ctx.Point, held);
        var href = Link(held, mode);
        if (href != null)
        {
            if (Opt(form, "next") != null || Opt(paging, "next") == null)
            {
                paging["next"] = href;
            }
        }
        else if (Whole(next) != null && ByNumber(ctx.Point))
        {
            paging.TryAdd("nextPage", Fit(Whole(next)));
        }
        else if (next != null)
        {
            paging["cursor"] = next;
        }
        if (Opt(form, "cursor") != null)
        {
            Set(paging, "cursor", Cursor(ctx.Point, At(result, Opt(form, "cursor"))));
        }
        explicitMore = Flag(Opt(form, "more") == null ? held : At(result, Opt(form, "more")), explicitMore);

        // Body-level signals; snake_case forms are read first so camelCase wins.
        if (Opt(form, "cursor") == null)
        {
            // Beside a next cursor, even an empty one, `cursor` names the page at hand.
            var beside = bm != null && (bm.ContainsKey("nextCursor") || bm.ContainsKey("next_cursor"));
            foreach (var name in beside ? new[] { "next_cursor", "nextCursor" } : new[] { "cursor" })
            {
                Set(paging, "cursor", Cursor(ctx.Point, Opt(bm, name)) ?? Opt(paging, "cursor"));
            }
        }
        var number = Next(Opt(bm, "nextPage")) ?? Next(Opt(bm, "next_page"));
        var along = Whole(number) != null ? null : Link(Opt(bm, "nextPage"), mode) ?? Link(Opt(bm, "next_page"), mode);
        if (along == null)
        {
            var given = number is not string && Whole(number) != null ? Fit(Whole(number)) : number;
            Set(paging, "nextPage", Opt(paging, "nextPage") ?? given);
        }
        else if (Opt(form, "next") == null)
        {
            paging.TryAdd("next", along);
        }
        if (Opt(form, "more") == null)
        {
            explicitMore = Flag(Opt(bm, "hasMore"), Flag(Opt(bm, "has_more"), explicitMore));
        }

        // A link to an origin that is not the API's is recorded, never followed,
        // and ends the walk.
        if (paging.TryGetValue("next", out var rl) && rl is string rawNext && ctx.Spec != null)
        {
            paging["next"] = Resolve(rawNext, ctx.Spec.Url, Home(ctx));
        }
        if (paging.TryGetValue("next", out var nl) && nl is string nextUrl && Foreign(ctx, nextUrl))
        {
            paging["foreign"] = nextUrl;
            paging.Remove("next");
        }

        // An unchanged cursor is no next one where no record came with it, or
        // where the link that was followed held it.
        if ((empty || ctx.Spec?.Followed == true) && Same(ctx, "cursor", Opt(paging, "cursor")))
        {
            paging.Remove("cursor");
        }

        // What the server states wins over what a cursor implies: a last page
        // normally carries both an end cursor and `hasNextPage: false`.
        var found = paging.ContainsKey("foreign") || Parts.Any(one => Opt(paging, one) != null);
        if (explicitMore ?? (found || (!empty && Counts(ctx, paging))))
        {
            if (!found)
            {
                Set(paging, "nextPage", PageAfter(ctx));
            }
            Advance(ctx, paging);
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

    // The walk goes on with the first part that asks for something new, else
    // with the cursor of a scroll. A part that comes before it leaves the record.
    private void Advance(Context ctx, Dictionary<string, object?> paging)
    {
        var order = Order(ctx.Point);
        var at = order.FindIndex(one => Opt(paging, one) != null && !Same(ctx, one, Opt(paging, one)));
        if (at < 0 && Opt(paging, "cursor") != null && Declares(ctx.Point, ParamOf(ctx.Point, "cursor")))
        {
            at = order.IndexOf("cursor");
        }
        paging["hasMore"] = 0 <= at;
        if (at < 0)
        {
            paging["unreachable"] = true;
            return;
        }
        foreach (var one in order.Take(at))
        {
            paging.Remove(one);
        }
    }

    internal static bool Graphql(object? point) => "graphql" == StructUtils.GetProp(point, "kind") as string;

    // The parts a route can be asked with, best first. A link holds its own
    // request, and a server may ignore a name that its route does not declare.
    private List<string> Order(object? point)
    {
        var declared = Parts.Where(one => "next" == one || Declares(point, ParamOf(point, one))).ToList();
        return Graphql(point) ? declared.FindAll(one => "cursor" == one)
            : declared.Concat(Parts.Except(declared)).ToList();
    }

    // What a route calls a part: an option's name for it, else the model's.
    private string ParamOf(object? point, string part)
    {
        if ("cursor" == part && Graphql(point))
        {
            return FoptStr(_options, "afterVar", "after");
        }
        var kind = "nextPage" == part ? "page" : part;
        return FoptStr(_options, kind + "Param", FoptStr(FoptMap(Form(point), "param"), kind, kind));
    }

    private int Start(object? point) =>
        FoptInt(_options, "startPage", FoptInt(Form(point), "start", 1));

    // The number that asks for the first page, where the route declares one or an
    // option does. Else none, as a server may refuse what it does not declare.
    private int? First(object? point)
    {
        var cursor = Opt(Form(point), "cursor") != null || Declares(point, ParamOf(point, "cursor"));
        var set = Opt(_options, "pageParam") != null || Opt(_options, "startPage") != null;
        return Declares(point, ParamOf(point, "nextPage")) || (set && !cursor) ? (int?)Start(point) : null;
    }

    // Whether a part holds what the request just answered was asked for with.
    private bool Same(Context ctx, string part, object? val)
    {
        if ("next" == part && val is string link)
        {
            return Repeats(ctx, link);
        }
        var asked = Asked(ctx, part);
        return asked != null && val != null && Text(asked) == Text(val);
    }

    // A cursor's text, whatever the order of the names in one that is a map.
    private static string Text(object val) => StructUtils.IsNode(val) ? StructUtils.Stringify(val) : SdkUtility.WireText(val);

    private object? Asked(Context ctx, string part)
    {
        var name = ParamOf(ctx.Point, part);
        if (Graphql(ctx.Point))
        {
            return Opt(Held(ctx.Spec?.Body, "variables") as Dictionary<string, object?>, name);
        }
        return InBody(ctx.Point, name) && ctx.Spec?.Body is Dictionary<string, object?> body
            ? Opt(body, name) : Opt(ctx.Spec?.Query, name);
    }

    // The page after the one asked for, on a route that takes a page number.
    private int? PageAfter(Context ctx)
    {
        if (Graphql(ctx.Point) || !Declares(ctx.Point, ParamOf(ctx.Point, "nextPage")))
        {
            return null;
        }
        var asked = new Dictionary<string, object?>();
        Num(Asked(ctx, "nextPage"), asked, "page");
        return Opt(asked, "page") is int page ? (int?)(page + 1) : null;
    }

    // Whether the counts in an answer leave a page after this one: the number
    // of pages, else a page's size and the total.
    private bool Counts(Context ctx, Dictionary<string, object?> paging)
    {
        var form = Form(ctx.Point);
        var body = ctx.Result!.Body as Dictionary<string, object?>;
        var headers = ctx.Result.Headers;
        var after = PageAfter(ctx);
        if (after == null || Opt(form, "cursor") != null || Opt(form, "next") != null ||
            Opt(form, "more") != null || (body != null && Places.Any(body.ContainsKey)) ||
            FheaderGet(headers, "link").has || FheaderGet(headers, "x-next-page").has)
        {
            return false;
        }
        var asked = (long)after - Start(ctx.Point);
        var pages = Count(ctx, "pages", Pages);
        if (pages != null)
        {
            return asked < pages;
        }
        var size = Count(ctx, "size", Sizes);
        var total = Opt(paging, "totalCount") is int count ? count : 0;
        return 0 < size && asked * size < total;
    }

    private static long? Count(Context ctx, string part, string[] names)
    {
        var path = Opt(Form(ctx.Point), part);
        if (path != null)
        {
            return Whole(At(ctx.Result!, path));
        }
        return names.Select(name => Whole(StructUtils.GetProp(ctx.Result!.Body, name)))
            .FirstOrDefault(count => count != null);
    }

    // Text or a number, and an object or a list too where the body carries it.
    private object? Cursor(object? point, object? val) =>
        StructUtils.IsNode(val) && !StructUtils.IsEmpty(val) && InBody(point, ParamOf(point, "cursor"))
            ? val : Next(val);

    // Whether a number in `next` is that of a page: the route takes one, and no
    // cursor.
    private bool ByNumber(object? point) =>
        "cursor" != FoptStr(_options, "next", "auto") && Declares(point, ParamOf(point, "nextPage")) &&
        !Declares(point, ParamOf(point, "cursor"));

    // The operation's own origin, on a request that followed a link.
    private static string? Home(Context ctx) =>
        StructUtils.GetProp(ctx.Out.GetValueOrDefault("paging"), "origin") is string origin && origin != "" ? origin : null;

    // Whether following a link would send the request just answered once more,
    // with the credential and the page size a followed link is given. One that
    // names no origin is on the base's own.
    private bool Repeats(Context ctx, string link)
    {
        if (string.IsNullOrEmpty(ctx.Spec?.Url))
        {
            return false;
        }
        var home = Home(ctx) ?? Util.SdkUtility.OriginOf(ctx.Spec.Url);
        return Own(ctx, link, home).SequenceEqual(Own(ctx, ctx.Spec.Url, home));
    }

    private List<string> Own(Context ctx, string text, string home)
    {
        var (path, query) = Split(text);
        var limitParam = ParamOf(ctx.Point, "limit");
        if (Opt(_options, "limit") != null && query.TrueForAll(pair => limitParam != pair.Key))
        {
            query.Add((limitParam, StructUtils.Stringify(FoptInt(_options, "limit", 0))));
        }
        var own = query.Where(pair => !ctx.Spec!.AuthQuery.Contains(pair.Key))
            .Select(pair => pair.Key + "=" + pair.Val).ToList();
        own.Sort(StringComparer.Ordinal);
        own.Add(path.TrimStart('/'));
        var origin = Util.SdkUtility.OriginOf(text);
        own.Add(origin == "" ? home : origin);
        return own;
    }

    // Where the model says a list on this point puts the parts of a page.
    internal static Dictionary<string, object?>? Form(object? point) =>
        StructUtils.GetPath(point, StructUtils.Jt("transform", "page")) as Dictionary<string, object?>;

    // What the answer holds at a path the model writes between backticks. The last
    // name can hold dots, as `@odata.nextLink` does.
    internal static object? At(Result result, object? path)
    {
        if (path is not string text)
        {
            return null;
        }
        object? held = new Dictionary<string, object?>
        {
            ["headers"] = result.Headers,
            ["body"] = result.Body,
        };
        var rest = text.Replace("`", "");
        while (StructUtils.GetProp(held, rest) == null && rest.Contains('.'))
        {
            var dot = rest.IndexOf('.');
            held = StructUtils.GetProp(held, rest.Substring(0, dot));
            rest = rest.Substring(dot + 1);
        }
        return StructUtils.GetProp(held, rest);
    }

    // What a value holds at a path.
    private static object? Held(object? val, object? path) =>
        path is string text && "" != text ? StructUtils.GetPath(val, text) : null;

    // A last page often holds blank text where the others hold a cursor.
    private static bool None(object? val) => val == null || (val is string s && string.IsNullOrWhiteSpace(s));

    // A link, a page number or a count is text or a number.
    internal static object? Mark(object? val) =>
        (val is string or int or long or double or decimal) && !None(val) ? val : null;

    // What stands for a next page. A scan that is over holds 0 there.
    private static object? Next(object? val) => "0" == SdkUtility.WireText(Mark(val)) ? null : Mark(val);

    // A whole number, or text of digits alone.
    private static long? Whole(object? val)
    {
        var text = Mark(val) == null ? "" : SdkUtility.WireText(val);
        return text.Length is > 0 and <= 18 && text.All(char.IsAsciiDigit)
            ? long.Parse(text, System.Globalization.CultureInfo.InvariantCulture) : null;
    }

    // A record holds an int where the number is one.
    private static object? Fit(long? num) => num <= int.MaxValue ? (object?)(int)num : num;

    // The link a value holds. HAL writes one as an object.
    private static string? Link(object? val, string mode)
    {
        if (val is Dictionary<string, object?> holder)
        {
            return new[] { Opt(holder, "href"), Opt(holder, "url"), Opt(holder, "uri") }
                .FirstOrDefault(one => one is string && !None(one)) as string;
        }
        return Next(val) is string text && IsLink(text, mode) ? text : null;
    }

    private static bool? Flag(object? val, bool? before) => val is bool more ? more : before;

    // A part that is none is not in the record.
    private static void Set(Dictionary<string, object?> paging, string part, object? val)
    {
        if (val == null)
        {
            paging.Remove(part);
        }
        else
        {
            paging[part] = val;
        }
    }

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
        InBody(point, name) || new[] { "args.query", "graphql.vars" }.Any(path =>
            StructUtils.GetPath(point, path) is List<object?> args &&
            args.Any(arg => name.Equals(StructUtils.GetProp(arg, "name")) ||
                name.Equals(StructUtils.GetProp(arg, "orig"))));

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

    internal static bool Foreign(Context ctx, string link) =>
        OriginOf(link) != "" && !Util.SdkUtility.ApiOrigin(ctx, link);

    private static readonly Regex Scheme = new Regex("^[a-z][a-z0-9+.-]*:", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    // RFC 3986 reference resolution against the URL of the request that
    // returned the link. A link on the operation's own origin, which a followed
    // request passes as own, comes back as its path and query, any other whole;
    // an absolute link is left as the server wrote it.
    internal static string Resolve(string link, string? url, string? own = null)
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
        var mine = bare || string.IsNullOrEmpty(own)
            ? to.GetLeftPart(System.UriPartial.Authority) == from.GetLeftPart(System.UriPartial.Authority)
            : Util.SdkUtility.OriginOf(to.AbsoluteUri) == own;
        if (!mine)
        {
            return to.GetComponents(System.UriComponents.HttpRequestUrl, System.UriFormat.UriEscaped);
        }
        return to.GetComponents(System.UriComponents.PathAndQuery, System.UriFormat.UriEscaped);
    }

    // A URL's path as it is written, and the pairs of its query decoded.
    private static (string Path, List<(string Key, string Val)> Query) Split(string text)
    {
        var rest = Origin.Replace(text, "", 1);
        var hash = rest.IndexOf('#');
        if (hash >= 0)
        {
            rest = rest.Substring(0, hash);
        }
        var mark = rest.IndexOf('?');
        var path = mark < 0 ? rest : rest.Substring(0, mark);
        var rawquery = mark < 0 ? "" : rest.Substring(mark + 1);

        var query = new List<(string Key, string Val)>();
        foreach (var pair in rawquery.Split('&'))
        {
            if (pair.Length == 0)
            {
                continue;
            }
            var eq = pair.IndexOf('=');
            var key = eq < 0 ? pair : pair.Substring(0, eq);
            var val = eq < 0 ? "" : pair.Substring(eq + 1);
            query.Add((Unescape(key), Unescape(val)));
        }
        return (path, query);
    }

    // The request goes to the link's path and query, on its base's origin
    // unless the link names another of the API's. A name that the link repeats
    // holds a list.
    internal static void Follow(Spec spec, string next)
    {
        var (path, pairs) = Split(next);
        var query = new Dictionary<string, object?>();
        foreach (var named in pairs.GroupBy(pair => pair.Key, pair => (object?)pair.Val))
        {
            var vals = named.ToList();
            query[named.Key] = 1 == vals.Count ? vals[0] : vals;
        }
        foreach (var key in spec.AuthQuery)
        {
            query[key] = spec.Query.TryGetValue(key, out var v) ? v : null;
        }

        var origin = Origin.Match(spec.Base ?? "");
        var other = Util.SdkUtility.OriginOf(next);
        spec.Base = other != "" && other != Util.SdkUtility.OriginOf(spec.Base ?? "") ? other
            : origin.Success ? origin.Value : "";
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
