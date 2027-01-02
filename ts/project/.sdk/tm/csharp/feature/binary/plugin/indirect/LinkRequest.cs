// ProjectName SDK binary feature: a request at a link's URL - what it needs,
// how it goes out, and how it fails.

using System.Globalization;
using System.Text.RegularExpressions;

using ProjectNameSdk.Util;

namespace ProjectNameSdk.Feature;

internal static class LinkRequest
{
    // A number this large is a time, in milliseconds or seconds: a smaller one is
    // how long the link lasts.
    private const double EpochMs = 1e12;
    private const double EpochS = 1e9;

    // The furthest time from 1970 that every SDK of an API can hold, in milliseconds.
    private const double Furthest = 8.64e15;

    private const string Prefix = "ProjectNameSDK: direct: ";

    private static readonly Regex Count = new("^[0-9]+(?:\\.[0-9]+)?\\z");
    private static readonly Regex Iso = new("^([0-9]{4}-[0-9]{2}-[0-9]{2})" +
        "(?:[Tt ]([0-9]{2}:[0-9]{2}(?::[0-9]{2}(?:\\.[0-9]+)?)?)\\s*(?:[Zz]|UTC|GMT|([+-][0-9]{2}(?::?[0-9]{2})?))?)?\\z");
    private static readonly Regex Dated = new("^(?:[A-Za-z]+,\\s*)?" +
        "([0-9]{1,2} [A-Za-z]{3} [0-9]{4} [0-9]{2}:[0-9]{2}(?::[0-9]{2})?)\\s*(?:GMT|UTC|Z|([+-][0-9]{4}))\\z");

    // When a link ends. `Lasting` where it stated how long it lasts, not a time.
    internal sealed record End(long At, bool Lasting)
    {
        public string Text => SdkUtility.TimeText(At);

        public bool Before(long ms) => At - Now < ms;
    }

    // The form that a link takes its file in: the fields it states, then the file.
    internal sealed record Form(Dictionary<string, object?> Fields, string File);

    // A place that a file moves to or from. Its fact is what the model says of
    // it: where in an answer each of its parts stands.
    internal sealed class Link
    {
        public required Uri Url;
        // The request that answered it, where there was one.
        public Uri? From;
        public bool Relative;
        public Dictionary<string, object?> Fact = new();
        // That of a file's one request. An upload session's have their own.
        public string Method = "";
        public Dictionary<string, object?> Headers = new();
        public Form? Form;
        // What the operation that ends a write takes from the link's answer.
        public Dictionary<string, object?> Completes = new();
        public (string Algorithm, string Value, bool Invalid)? Digest;
        public End? Ends;
        public bool Used;
    }

    internal static long Now => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();

    internal static Dictionary<string, object?> HeaderTexts(object? given)
    {
        var texts = new Dictionary<string, object?>();
        foreach (var (name, value) in SdkUtility.NameMap(given) ?? new Dictionary<string, object?>())
        {
            if (value != null)
            {
                texts[name.ToLowerInvariant()] = SdkUtility.HeaderText(name, value);
            }
        }
        return texts;
    }

    // The client's base, which a link that no answer stated may be relative to.
    internal static Uri? BaseOf(Context ctx) =>
        SdkUtility.ReadUrl(null, SdkOption.Option(ctx, SdkOption.OPTION["base"]) as string);

    // When a link ends: at a time, one without an offset taken as UTC, or after
    // a number of seconds from now. Null where what is stated is neither, or is a
    // time that no date holds.
    internal static End? EndOf(object? stated)
    {
        var text = stated == null ? "" : SdkUtility.WireText(stated).Trim();
        double? at;
        if (Count.IsMatch(text))
        {
            var count = double.Parse(text, CultureInfo.InvariantCulture);
            if (count < EpochS)
            {
                return new End(Now + (long)(1000 * count), true);
            }
            at = EpochMs <= count ? count : 1000 * count;
        }
        else
        {
            at = stated switch
            {
                DateTimeOffset time => time.ToUnixTimeMilliseconds(),
                DateTime time => UtcMs(time),
                DateOnly day => UtcMs(day.ToDateTime(TimeOnly.MinValue)),
                _ => TimeOf(text),
            };
        }
        return at == null || Furthest < Math.Abs(at.Value) ? null : new End((long)at, false);
    }

    private static double UtcMs(DateTime time) =>
        ((DateTimeKind.Unspecified == time.Kind ? time : time.ToUniversalTime()) - DateTime.UnixEpoch).TotalMilliseconds;

    private static double? TimeOf(string text)
    {
        var iso = Iso.Match(text);
        var dated = Dated.Match(text);
        var said = iso.Success ? iso.Groups[1].Value + "T" +
                (iso.Groups[2].Success ? iso.Groups[2].Value : "00:00") + (iso.Groups[3].Success ? iso.Groups[3].Value : "Z")
            : dated.Success ? dated.Groups[1].Value + " " + (dated.Groups[2].Success ? dated.Groups[2].Value : "GMT") : "";
        return DateTimeOffset.TryParse(said, CultureInfo.InvariantCulture, DateTimeStyles.None, out var time)
            ? time.ToUnixTimeMilliseconds() : null;
    }

    // What must hold before a request goes to a link's URL. `unfit` is what the
    // call itself has against the link.
    internal static void Admit(Context ctx, Link link, string method, string? unfit = null)
    {
        SdkUtility.RegisterCapability(ctx, link.Url);
        SdkUtility.RegisterStated(ctx, link.Headers);
        SdkUtility.RegisterStated(ctx, link.Form?.Fields);

        if ((SdkUtility.LinkRefusal(ctx, link.From, link.Url) ?? unfit) is { } why)
        {
            throw ctx.MakeError("binary_link_refused", "The file transfer does not use its link: " + why + ".");
        }
        var allowed = SdkOption.Option(ctx, SdkOption.DERIVED.AllowMethod);
        // A HEAD asks for less than the GET does.
        if (!SdkOption.Allows(allowed, method) && !("HEAD" == method && SdkOption.Allows(allowed, "GET")))
        {
            throw ctx.MakeError("spec_method_allow", "Method \"" + method + "\" not allowed by SDK option " +
                SdkOption.Path("allow.method") + " value: \"" +
                SdkOption.ListText(SdkOption.Option(ctx, SdkOption.OPTION["allow.method"])) + "\"");
        }
        if (ctx.Ctrl.Cancelled)
        {
            throw SdkUtility.AbortError(ctx);
        }
    }

    // Sends the request as Direct() would to one of the API's origins, and bare to
    // any other.
    internal static object? Ask(Context ctx, Link link, Dictionary<string, object?> given) =>
        SdkUtility.ApiOrigin(ctx, link.Url.AbsoluteUri, link.Fact) ? Own(ctx, link.Url, given)
            : SdkUtility.BareRequest(ctx, link.Url.AbsoluteUri, given);

    private static object? Own(Context ctx, Uri url, Dictionary<string, object?> given)
    {
        var utility = ctx.Utility!;
        var transfer = (Dictionary<string, object?>)given["transfer"]!;
        var stated = (Dictionary<string, object?>)given["headers"]!;
        var path = url.AbsolutePath + url.Query.Replace("{", "%7B").Replace("}", "%7D");
        var made = utility.MakeContext(new Dictionary<string, object?>
        {
            ["opname"] = "direct",
            ["ctrl"] = new Dictionary<string, object?> { ["headers"] = ctx.Ctrl.Headers, ["signal"] = ctx.Ctrl.Signal },
        }, ctx.Client!.GetRootCtx());
        made.Out["direct"] = new Dictionary<string, object?> { ["path"] = path, ["headers"] = stated };

        var sent = utility.PrepareHeaders(made);
        SdkUtility.DropHeaders(sent, new[] { BinarySessions.KeyHeader(ctx) });
        if ("read".Equals(transfer.GetValueOrDefault("direction")) && "" == Response.HeaderValue(sent, "accept"))
        {
            sent["accept"] = ctx.Transfer?.GetValueOrDefault("media");
        }
        made.Spec = new Spec(new Dictionary<string, object?>
        {
            ["base"] = SdkUtility.OriginOf(url.AbsoluteUri),
            ["path"] = path,
            ["method"] = given["method"],
            ["headers"] = sent,
            ["step"] = "start",
        }) { Followed = true };
        utility.PrepareAuth(made);

        var def = new Dictionary<string, object?>(utility.MakeFetchDef(made));
        var headers = new Dictionary<string, object?>((Dictionary<string, object?>)def["headers"]!);
        SdkUtility.DropHeaders(headers, stated.Keys);
        transfer["names"] = SdkUtility.OwnNames(made);
        foreach (var (name, value) in stated)
        {
            headers[name] = value;
        }
        foreach (var (name, value) in given)
        {
            def[name] = value;
        }
        def["headers"] = headers;
        return utility.Fetcher(ctx, (string)def["url"]!, def);
    }

    // A transport that does not know of the signal may answer all the same.
    internal static Response Answered(Context ctx, object? fetched)
    {
        if (ctx.Ctrl.Cancelled)
        {
            SdkUtility.Release(fetched);
            throw SdkUtility.AbortError(ctx);
        }
        return fetched switch
        {
            null => throw ctx.MakeError("request_no_response", "response: undefined"),
            Dictionary<string, object?> answer => new Response(answer),
            _ => throw ctx.MakeError("request_invalid_response", "response: invalid type"),
        };
    }

    // The call's result takes an answer without its body, which is the far end's.
    internal static void Noted(Context ctx, Link link, Response response)
    {
        SdkUtility.RegisterLocation(ctx, link.Url.AbsoluteUri, response.Headers);
        ctx.Result!.Status = response.Status;
        ctx.Result.StatusText = response.StatusText;
        ctx.Response = new Response(new Dictionary<string, object?>
        {
            ["status"] = response.Status,
            ["statusText"] = response.StatusText,
            ["headers"] = response.Headers,
            ["body"] = null,
        });
    }

    // The error for a far end's refusal, with its status and the start of its text.
    internal static ProjectNameError Failed(Context ctx, Response response, string what,
        string code = "binary_link_failed")
    {
        var err = ctx.MakeError(code, what + " (" + SdkUtility.AnswerDetail(ctx, response) + ").");
        err.Status = response.Status;
        return err;
    }

    internal static void DirectAllowed(Context root)
    {
        if (!SdkOption.Allows(SdkOption.Option(root, SdkOption.DERIVED.AllowOp), "direct"))
        {
            throw new ProjectNameError("direct_allow", Prefix + "operation not allowed by SDK option " +
                SdkOption.Path("allow.op") + " value: \"" +
                SdkOption.ListText(SdkOption.Option(root, SdkOption.OPTION["allow.op"])) + "\"", null);
        }
    }

    // Runs a call that is no operation, so that has no hooks, and gives its
    // failure as Direct() does.
    internal static void Hookless(Context root, Dictionary<string, object?>? ctrl,
        Dictionary<string, object?> transfer, Action<Context> run)
    {
        var passed = ctrl == null ? new Dictionary<string, object?>() : new Dictionary<string, object?>(ctrl);
        passed["transfer"] = transfer;
        var ctx = root.Utility!.MakeContext(new Dictionary<string, object?>
        {
            ["opname"] = "direct",
            ["ctrl"] = passed,
        }, root);
        ctx.Result = new Result(null);
        transfer["via"] = "link";
        try
        {
            run(ctx);
            ctx.Result.Ok = true;
        }
        catch (Exception thrown)
        {
            var err = Refusal(ctx, SdkUtility.AbortError(ctx, thrown));
            ctx.Ctrl.Err = err;
            if (false != ctx.Ctrl.Throw)
            {
                throw err;
            }
        }
    }

    // One of this call's own: what was thrown may be the caller's.
    private static Exception Refusal(Context ctx, Exception thrown)
    {
        var met = thrown as ProjectNameError;
        var message = thrown.Message.StartsWith(Prefix, StringComparison.Ordinal) ? thrown.Message : Prefix + thrown.Message;
        var clean = ctx.Utility!.Clean;
        return (Exception)clean(ctx, new ProjectNameError(met?.Code ?? "", message, ctx, SdkUtility.CallerCause(ctx, thrown))
        {
            Status = ctx.Result!.Status,
            Resume = clean(ctx, met?.Resume) as Dictionary<string, object?>,
            Timeout = clean(ctx, met?.Timeout) as Dictionary<string, object?>,
        })!;
    }
}
