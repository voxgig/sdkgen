// ProjectName SDK binary feature: an upload session at a link's URL. A token is
// the record of one that a slot can take up again: its URL is a capability, so
// the whole of it is a secret.

using System.Runtime.ExceptionServices;

using Voxgig.Struct;

using ProjectNameSdk.Util;

using static ProjectNameSdk.Feature.LinkRequest;

namespace ProjectNameSdk.Feature;

internal static class LinkSession
{
    private const string OctetMedia = "application/octet-stream";

    // The most that is read of the JSON in a far end's answer.
    private const int AnswerMax = 65536;

    // What a session that is no more answers a request to end it. A 499 is the
    // answer of one that has just been cancelled.
    private static readonly int[] Over = { 404, 410, 499 };

    private static ProjectNameError Invalid(Context ctx, string why) =>
        ctx.MakeError("binary_resume_invalid", "The resume token does not fit this upload: " + why + ".");

    // How the upload session that an entity is ends, by the operation that its API
    // has for it.
    private static string Ending(Context ctx, Dictionary<string, object?>? token)
    {
        var session = StructUtils.GetPath(ctx.Config,
            new List<object?> { "entity", token?.GetValueOrDefault("entity") as string ?? "", "session" });
        if (!BinarySessions.PartsDialect.Equals(StructUtils.GetProp(session, "dialect")))
        {
            return "call its Remove() to end it";
        }
        var abort = StructUtils.GetProp(session, "abort");
        if (StructUtils.GetProp(abort, "op") is not string { Length: > 0 } op)
        {
            return "its API has no operation that gives it up";
        }
        var action = StructUtils.GetProp(abort, "action");
        return "call its " + char.ToUpperInvariant(op[0]) + op.Substring(1) + "(" +
            (action == null ? "" : "new() { [\"$action\"] = \"" + action + "\" }") + ") to give it up";
    }

    // A slot's own session token; `rather` is what to do with an entity's.
    private static Dictionary<string, object?> SlotToken(Context ctx, Dictionary<string, object?>? token, string rather)
    {
        if (token == null || !BinarySessions.TokenKind.Equals(token.GetValueOrDefault("binary$")))
        {
            throw Invalid(ctx, "it is not an upload session's");
        }
        if (token.GetValueOrDefault("slot") is not string)
        {
            throw Invalid(ctx, "it is of an entity that is itself a session: " + rather);
        }
        return token;
    }

    private static Uri TokenUrl(Context ctx, Dictionary<string, object?> token)
    {
        var url = token.GetValueOrDefault("url") is string text ? SdkUtility.ReadUrl(null, text) : null;
        if (url == null || url.Scheme is not ("http" or "https"))
        {
            throw Invalid(ctx, "its URL is not one of http or https");
        }
        if ("" != url.UserInfo)
        {
            throw Invalid(ctx, "its URL holds a user name or a password");
        }
        return url;
    }

    // A token the caller kept, checked against the call that would use it.
    internal static Dictionary<string, object?> Resumed(Context ctx, object given, BinaryCall call,
        List<object?> dialects)
    {
        var token = SlotToken(ctx, SdkUtility.NameMap(given), "give it to that entity's Resume()");
        if (!call.Name.Equals(token.GetValueOrDefault("entity")) || !call.Slot.Equals(token["slot"]))
        {
            throw Invalid(ctx, "it is for another entity or slot");
        }
        if (!dialects.Contains(token.GetValueOrDefault("dialect")))
        {
            throw Invalid(ctx, 0 == dialects.Count ? "what it is given to is not written in an upload session"
                : "it is for another kind of upload session");
        }
        if (!SdkUtility.SameMatch(ctx, token.GetValueOrDefault("match"), call.Match))
        {
            throw Invalid(ctx, "it is for another record");
        }
        if (!BinarySessions.Whole(token.GetValueOrDefault("offset"), out var offset) ||
            !BinarySessions.Whole(token.GetValueOrDefault("size"), out var size) || size < offset)
        {
            throw Invalid(ctx, "it holds no whole offset within a whole size");
        }
        if (token.GetValueOrDefault("sha256") is { } sha &&
            !(sha is string digest && BinarySessions.DigestForm.IsMatch(digest)))
        {
            throw Invalid(ctx, "it holds a digest that is no SHA-256");
        }
        var url = TokenUrl(ctx, token).AbsoluteUri;
        if (call.Far != null && url != call.Far.Url)
        {
            throw Invalid(ctx, "it is of a session at another link");
        }
        if (EndOf(token.GetValueOrDefault("expires")) is { } end && end.At <= Now)
        {
            ((BinaryFeature)ctx.Client!._binary!).DropSession(url);
            throw ctx.MakeError("binary_session_expired", "The upload session ended at " + end.Text +
                ": open a new one.");
        }
        return new Dictionary<string, object?>(token) { ["url"] = url };
    }

    // The link that a token stands for, with the headers that the model states:
    // what an answer stated is no part of a token.
    internal static Link TokenLink(Dictionary<string, object?> token, Dictionary<string, object?> fact, Uri? from) =>
        new()
        {
            Url = SdkUtility.ReadUrl(null, (string)token["url"]!)!,
            From = from,
            Fact = fact,
            Headers = HeaderTexts(StructUtils.GetProp(fact.GetValueOrDefault("send"), "headers")),
            Completes = new Dictionary<string, object?>(
                token.GetValueOrDefault("completes") as Dictionary<string, object?> ?? new()),
        };

    // What an upload session's dialect puts on the wire at a URL, by its plugin.
    // It is asked for before any request, so that a file which it cannot take opens
    // no session. The source is null where the call was given up on.
    internal static IBinaryLinkDialect Dialect(BinaryFeature feature, BinaryCall call, Dictionary<string, object?> fact,
        BinarySourceBase? source, long? size)
    {
        var session = fact.GetValueOrDefault("session");
        var dialect = BinaryFeature.Plugin(call, feature.LinkDialect(session), BinarySessions.Plugin(session)!,
            "This upload session");
        if (source == null)
        {
            return dialect;
        }
        var why = size == null && dialect.Sized ? "Put() needs the size of what it sends to this upload session: give " +
                "a source that knows it, or the size option."
            : 0 == size && !dialect.Empty ? "This upload session takes no empty file." : null;
        return why == null ? dialect : throw call.Ctx.MakeError("binary_source_refused", why);
    }

    // One request at a session's URL, with a transfer record of its own: the call's
    // is the whole upload's, and `retry` reads here which request is an append.
    private static Response Request(Context ctx, Link link, BinaryAsked asked, BinarySourceBase? source = null,
        long? size = null)
    {
        Admit(ctx, link, asked.Method);
        var transfer = new Dictionary<string, object?>
        {
            ["slot"] = ctx.Transfer?.GetValueOrDefault("slot") ?? "",
            ["direction"] = "write",
            ["via"] = "link",
            ["link"] = link.Fact,
            ["leg"] = true,
            ["append"] = source != null,
            ["size"] = size,
            ["count"] = 0L,
            ["attempt"] = 0L,
        };
        var headers = new Dictionary<string, object?>(link.Headers);
        if (source != null)
        {
            headers.TryAdd("content-type", OctetMedia);
        }
        headers.Remove("content-length");
        foreach (var (name, value) in asked.Headers)
        {
            headers[name] = value;
        }
        var given = new Dictionary<string, object?>
        {
            ["method"] = asked.Method,
            ["signal"] = ctx.Ctrl.Signal,
            ["transfer"] = transfer,
            ["headers"] = headers,
        };

        var plan = source == null ? null
            : new BodyPlan(new List<object> { source }, SdkUtility.WireText(headers["content-type"]!));
        Response response;
        try
        {
            if (plan != null)
            {
                SdkUtility.PlanBody(ctx, plan, given, transfer);
            }
            response = Answered(ctx, Ask(ctx, link, given));
        }
        catch (Exception) when (plan?.Failure != null && !ctx.Ctrl.Cancelled)
        {
            ExceptionDispatchInfo.Throw(plan.Failure);
            throw;
        }
        finally
        {
            plan?.Release();
        }
        Noted(ctx, link, response);
        return response;
    }

    // The JSON of an answer as data, or null where it holds none, or more than is
    // read of one.
    private static object? JsonOf(Context ctx, Response response)
    {
        var type = Response.HeaderValue(response.Headers, "content-type");
        return "" != type && !SdkUtility.IsJsonMedia(type) ? null
            : SdkUtility.JsonOrNull(SdkUtility.BoundedText(response, AnswerMax));
    }

    // What an answer says of the session, with its refusal as `Err`.
    private sealed record Reply(BinaryTold Told, Exception? Err = null, string? After = null);

    // A session reached at the URL that an answer hands out. The dialect's plugin
    // says what each request is and reads what it is answered.
    internal sealed class LinkWay : IBinarySessionWay
    {
        private readonly BinaryFeature _feature;
        private readonly BinaryCall _of;
        private readonly Link _link;
        private readonly IBinaryLinkDialect _dialect;
        private readonly object? _match;
        private long? _size;
        // Whether this call opened the session, and has not asked it a thing yet.
        private bool _opened;
        private End? _ends;
        private bool _registered;

        public LinkWay(BinaryFeature feature, Context ctx, BinaryCall call, Link link, IBinaryLinkDialect dialect,
            long? size, Dictionary<string, object?>? token)
        {
            _feature = feature;
            Ctx = ctx;
            _of = call;
            _link = link;
            _dialect = dialect;
            _match = token == null ? call.Match : token.GetValueOrDefault("match");
            _size = size;
            _opened = token == null;
            _ends = token == null ? link.Ends : EndOf(token.GetValueOrDefault("expires"));
        }

        public Context Ctx { get; }

        public string Call => "Put()";

        public bool Signals => _dialect.Signals;

        public long Grain => _dialect.Grain;

        public long Most => _dialect.Most;

        public bool Empty => _dialect.Empty;

        // The answer by which the upload is complete, and the JSON that it held.
        public Response? Last { get; private set; }

        public object? Answer { get; private set; }

        public BinaryRead Offset()
        {
            var (told, err, _) = Asked("offset", _dialect.Offset(_size));
            if (err != null)
            {
                ExceptionDispatchInfo.Throw(err);
            }
            if (!told.Offset.Fits || told.Offset.Value is not { } offset || !told.Size.Fits)
            {
                throw BinarySessions.Unfit(Ctx);
            }
            if (_opened && 0 < offset)
            {
                Begun(offset, told.Size.Value ?? _size, told.Complete);
            }
            _opened = false;
            _size ??= told.Size.Value;
            return new BinaryRead(offset, told.Size.Value, told.Limit, told.Complete);
        }

        // A session that the API hands out with bytes in it. Nothing shows whose they
        // are, so this file follows them only where the caller resumes it.
        private void Begun(long offset, long? size, bool? complete)
        {
            if (true == complete || size <= offset)
            {
                throw BinarySessions.Conflict(Ctx, "held a whole file before this call sent any of its own: ask the " +
                    "API for another session");
            }
            // No token goes without a size, and neither does the upload.
            if (size != null)
            {
                Keep(new BinarySessionState { Size = size, Offset = offset }, true);
                throw BinarySessions.Conflict(Ctx, "held " + offset + " bytes before this call sent any: give Token() " +
                    "as the resume option to go on from there, or end it with BinarySource.Abort() and ask the API " +
                    "for another");
            }
        }

        public BinarySaid Append(SourceCursor cursor, long offset, long length, bool last)
        {
            var (told, err, after) = Asked("append", _dialect.Append(offset, length, _size, last),
                new SliceSource(cursor, offset, length));
            // An answer that does not say how far it got is as good as lost.
            return err == null && !told.Offset.Fits ? new BinarySaid(told.Offset, Err: BinarySessions.Unfit(Ctx))
                : new BinarySaid(told.Offset, told.Complete, err, after);
        }

        public void Keep(BinarySessionState state) => Keep(state, false);

        // The slot's token from now on. It outlives the call, so its URL is masked
        // for as long as the client lives.
        private void Keep(BinarySessionState state, bool begun)
        {
            if (!_registered)
            {
                _registered = true;
                foreach (var form in SdkUtility.CapabilityForms(Ctx, _link.Url))
                {
                    Ctx.Utility!.CleanAdd(Ctx, form);
                }
            }
            var token = new Dictionary<string, object?>
            {
                ["binary$"] = BinarySessions.TokenKind,
                ["entity"] = _of.Name,
                ["slot"] = _of.Slot,
                ["dialect"] = _link.Fact["session"],
                ["match"] = _match,
                ["url"] = _link.Url.AbsoluteUri,
                ["size"] = state.Size,
                ["offset"] = state.Offset,
            };
            if (state.Sha256 != null)
            {
                token["sha256"] = state.Sha256;
            }
            if (_ends != null)
            {
                token["expires"] = _ends.Text;
            }
            if (0 < _link.Completes.Count)
            {
                token["completes"] = _link.Completes;
            }
            _feature.KeepSession(_of.Owner, _of.Slot, token, begun);
        }

        // A refusal of the SDK's own ends the upload.
        private Reply Asked(string phase, BinaryAsked asked, BinarySourceBase? source = null)
        {
            Response response;
            try
            {
                response = Request(Ctx, _link, asked, source, _size);
            }
            catch (Exception err) when (!BinarySessions.Refusal(err))
            {
                return new Reply(BinaryTold.Nothing, err);
            }

            var status = response.Status;
            var headers = SdkUtility.HeaderMap(response.Headers) ?? new();
            var taken = status is >= 200 and < 300 || _dialect.Partial(status);
            var record = taken && _dialect.Bodied ? JsonOf(Ctx, response) : null;
            var told = _dialect.Told(new BinaryAnswer(phase, status, headers, record, _size));
            if (!taken)
            {
                return new Reply(told, Failed(Ctx, response, "The file could not be written in its upload session"),
                    Response.HeaderValue(headers, "retry-after"));
            }
            if (told.Complete ?? (_size != null && told.Offset.Value == _size))
            {
                Last = response;
                Answer = _dialect.Bodied ? record : JsonOf(Ctx, response);
            }
            SdkUtility.Release(response);
            _ends = EndOf(told.Expires) ?? _ends;
            return new Reply(told);
        }
    }

    // The link that a token's session was handed out by, and the point that states
    // it. A session has no operation of its own to end it: one that hands it out
    // says whether it may be.
    private static (Dictionary<string, object?> Fact, Dictionary<string, object?>? Point) HandedBy(Context ctx,
        Dictionary<string, object?> token)
    {
        static List<object?> ListOf(object? value) => value as List<object?> ?? new List<object?>();

        var entity = token.GetValueOrDefault("entity") as string ?? "";
        var dialect = token.GetValueOrDefault("dialect");
        var ops = StructUtils.GetPath(ctx.Config, new List<object?> { "entity", entity, "op" })
            as Dictionary<string, object?> ?? new();
        var ways = (from op in ops
                    from point in ListOf(StructUtils.GetProp(op.Value, "points")).OfType<Dictionary<string, object?>>()
                    from fact in ListOf(point.GetValueOrDefault("links")).OfType<Dictionary<string, object?>>()
                    where "write".Equals(fact.GetValueOrDefault("dir")) && token["slot"]!.Equals(fact.GetValueOrDefault("slot")) &&
                        fact.GetValueOrDefault("session") is { } session && session.Equals(dialect)
                    let action = StructUtils.GetProp(point.GetValueOrDefault("select"), "$action") as string
                    select (By: new Filed(op.Key, "" == action ? null : action), Fact: fact, Point: point)).ToList();
        if (0 == ways.Count)
        {
            if ("link" != entity || !"".Equals(token["slot"]) || BinarySessions.Plugin(dialect) == null)
            {
                throw Invalid(ctx, "it is of no slot that this SDK writes in an upload session");
            }
            DirectAllowed(ctx);
            return (BinaryLink.FactOf("write", null, dialect), null);
        }
        var allowed = SdkOption.Option(ctx, SdkOption.DERIVED.AllowOp);
        foreach (var way in ways)
        {
            if (SdkUtility.OpKeys(entity, way.By).Any(key => SdkOption.Allows(allowed, key)))
            {
                return (way.Fact, way.Point);
            }
        }
        var by = ways[0].By;
        throw ctx.MakeError("point_op_allow", "Operation \"" + by.Op + (by.Action == null ? "" : ":" + by.Action) +
            "\" not allowed by SDK option " + SdkOption.Path("allow.op") + " value: \"" +
            SdkOption.ListText(SdkOption.Option(ctx, SdkOption.OPTION["allow.op"])) + "\"");
    }

    // Ends an upload session at its URL, by a request of no operation.
    internal static void Abandon(Context root, object? given, Dictionary<string, object?>? ctrl)
    {
        var feature = (BinaryFeature)root.Client!._binary!;
        var transfer = new Dictionary<string, object?> { ["slot"] = "", ["direction"] = "write", ["count"] = 0L };
        Hookless(root, ctrl, transfer, ctx =>
        {
            if (false.Equals(feature.Options().GetValueOrDefault("write")))
            {
                throw BinaryFeature.Denied(ctx, "write");
            }
            var read = SdkUtility.NameMap(given);
            var token = new Dictionary<string, object?>(SlotToken(ctx, read, Ending(ctx, read)));
            var (fact, point) = HandedBy(ctx, token);
            ctx.Point = point;
            token["url"] = TokenUrl(ctx, token).AbsoluteUri;
            var link = TokenLink(token, fact, BaseOf(ctx));
            var dialect = Dialect(feature, new BinaryCall(null, ctx, "", "write", new(), (_, _) => null), fact, null, null);
            var response = Request(ctx, link, dialect.Abandon());
            if (response.Status is not (>= 200 and < 300) && !Over.Contains(response.Status))
            {
                throw Failed(ctx, response, "The upload session could not be ended");
            }
            SdkUtility.Release(response);
            feature.DropSession(link.Url.AbsoluteUri);
        });
    }
}
