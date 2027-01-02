// ProjectName SDK binary feature plugin: indirect - a slot whose bytes move by
// a link that an operation answers, files at links of the caller's own, and the
// upload sessions that links open.

using System.Runtime.ExceptionServices;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

using Voxgig.Struct;

using ProjectNameSdk.Util;

using static ProjectNameSdk.Feature.LinkRequest;

namespace ProjectNameSdk.Feature;

public sealed class BinaryIndirectPlugin : IBinaryIndirectPlugin
{
    public static readonly BinaryIndirectPlugin Instance = new();

    public IBinaryFar Source(Context ctx, object? url, Dictionary<string, object?>? opts) =>
        new BinaryLink(ctx, url, opts);

    public void Read(BinaryFeature feature, BinaryCall call, Dictionary<string, object?>? opts,
        Dictionary<string, object?>? ctrl, Dictionary<string, object?> transfer) =>
        new LinkCall(feature, call, transfer).Run(opts, ctrl);

    public void Write(BinaryFeature feature, BinaryCall call, object? source, Dictionary<string, object?>? opts,
        Dictionary<string, object?>? ctrl, Dictionary<string, object?> transfer) =>
        new LinkCall(feature, call, transfer).Write(source, opts, ctrl);

    public void Show(BinaryFeature feature, BinaryCall call, Dictionary<string, object?>? opts,
        Dictionary<string, object?>? ctrl, Dictionary<string, object?> transfer) =>
        new LinkCall(feature, call, transfer, true).Run(opts, ctrl);

    public void Abort(Context ctx, object? token, Dictionary<string, object?>? ctrl) =>
        LinkSession.Abandon(ctx, token, ctrl);
}

// One call by a link: the operation that hands the link out, and within its
// run the leg, the request at the link's URL, or the requests of the upload
// session that it opens.
internal sealed class LinkCall
{
    // This near its end, a link that has been used, or that a record held, is
    // asked for again.
    private const long Margin = 60000;

    // Another link would be answered the same: too large, a wrong range, too often.
    private static readonly int[] Standing = { 413, 416, 429 };

    private static readonly int[] Gone = { 401, 403, 410 };

    // The methods that move a file, by its direction.
    private static readonly Dictionary<string, string[]> Methods = new()
    {
        ["read"] = new[] { "GET" },
        ["write"] = new[] { "PUT", "POST", "PATCH" },
    };

    private const string FormFile = "file";

    // A URL, or a path from the root of its server: any other text is relative to
    // the path of the answer that it stands in.
    private static readonly Regex Rooted =
        new("^\\s*(?:[a-z][a-z0-9+.-]*:)?[/\\\\]", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    private const string OctetMedia = "application/octet-stream";

    private static readonly Dictionary<int, string> Hex = new() { [64] = "sha-256", [128] = "sha-512" };
    private static readonly Dictionary<int, string> Base64 = new() { [43] = "sha-256", [86] = "sha-512" };
    private static readonly Regex HexText = new("^[0-9A-Fa-f]+\\z");
    private static readonly Regex Base64Text = new("^[A-Za-z0-9+/]+\\z");
    private static readonly Regex DigestField = new("^sha-(?:256|512)=:([A-Za-z0-9+/]+={0,2}):\\z",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    private readonly BinaryFeature _feature;
    private readonly BinaryCall _call;
    private readonly Dictionary<string, object?> _transfer;
    private readonly bool _peek;
    private Link? _link;
    // Whether the link is one the entity's record held before the call.
    private bool _held;
    private int _links;
    private int _legs;
    // The operation's run, whose control holds a failure that is not thrown.
    private Context? _ran;
    private BinarySourceBase? _source;
    // What a write was given for an upload session: its options, and the token of
    // one that it takes up again.
    private Dictionary<string, object?>? _opts;
    private Dictionary<string, object?>? _token;

    public LinkCall(BinaryFeature feature, BinaryCall call, Dictionary<string, object?> transfer, bool peek = false)
    {
        _feature = feature;
        _call = call;
        _transfer = transfer;
        _peek = peek;
    }

    public void Run(Dictionary<string, object?>? opts, Dictionary<string, object?>? ctrl)
    {
        if (_call.Far is BinaryLink far)
        {
            Alone(far, ctrl);
        }
        else
        {
            Operate(opts, ctrl);
        }
    }

    public void Write(object? given, Dictionary<string, object?>? opts, Dictionary<string, object?>? ctrl)
    {
        _opts = opts;
        _source = SourceOf(given, ctrl?.GetValueOrDefault("signal") as CancellationToken? ?? CancellationToken.None);
        _transfer["total"] = _source?.Size;
        try
        {
            Sessions();
            Run(opts, ctrl);
        }
        finally
        {
            // A stream that no request came to read is let go all the same.
            if (_source != null)
            {
                new SourceCursor(_source).Release();
            }
        }
    }

    // What a write was handed, checked before a link to it is asked for. Null
    // where the call is given up on as its stream is read: its run then says so.
    private BinarySourceBase? SourceOf(object? given, CancellationToken signal)
    {
        var ctx = _call.Ctx;
        if (_opts?.GetValueOrDefault("digest") != null)
        {
            throw ctx.MakeError("binary_link_refused", "The digest option sends a header, and a file sent to a " +
                "link goes with none but those that the link states.");
        }
        object? read;
        try
        {
            read = SdkUtility.IsRead(given) ? SdkUtility.RawContent(ctx, given, signal) : given;
        }
        catch (Exception) when (signal.IsCancellationRequested)
        {
            return null;
        }
        var source = SdkUtility.AsSource(read) ?? throw ctx.MakeError("binary_source_refused",
            "Put() takes bytes, a string, a stream or a source built by BinarySource.");
        if (source.Spent)
        {
            throw ctx.MakeError("binary_source_spent", "A stream source is read once, and this one " +
                "has been: build a new one to send it again.");
        }
        return source;
    }

    // What the upload sessions that this call may open ask of it, checked before
    // any request: a file that none of its links takes is refused at once.
    private void Sessions()
    {
        if (_opts?.GetValueOrDefault("resume") is { } resume)
        {
            _token = LinkSession.Resumed(_call.Ctx, resume, _call,
                Stated().Select(fact => fact.GetValueOrDefault("session")).Where(session => session != null).ToList());
        }
        Exception? refusal = null;
        foreach (var fact in Stated())
        {
            try
            {
                if (fact.GetValueOrDefault("session") != null)
                {
                    Dialect(fact);
                }
                return;
            }
            catch (ProjectNameError err)
            {
                refusal ??= err;
            }
        }
        if (refusal != null)
        {
            ExceptionDispatchInfo.Throw(refusal);
        }
    }

    // The links of every point that this call may go to.
    private List<Dictionary<string, object?>> Stated()
    {
        if (_call.Far is BinaryLink far)
        {
            return Facts(new Dictionary<string, object?> { ["links"] = new List<object?> { far.Fact("write") } });
        }
        var action = Text(_call.Select.GetValueOrDefault("$action"));
        return ListOf(StructUtils.GetPath(_call.Ctx.Config,
                new List<object?> { "entity", _call.Name, "op", _call.Op, "points" }))
            .Where(point => action == Text(StructUtils.GetProp(StructUtils.GetProp(point, "select"), "$action")))
            .SelectMany(Facts).ToList();
    }

    private IBinaryLinkDialect Dialect(Dictionary<string, object?> fact) =>
        LinkSession.Dialect(_feature, _call, fact, _source, Size());

    private long? Size() => new[] { _opts?.GetValueOrDefault("size"), _source?.Size, _token?.GetValueOrDefault("size") }
        .Select(BinarySessions.WholeOf).FirstOrDefault(size => size != null);

    // The run of the link's own operation, which the leg is a part of.
    private void Operate(Dictionary<string, object?>? opts, Dictionary<string, object?>? ctrl)
    {
        var args = opts?.GetValueOrDefault("args");
        if (args != null && args is not IDictionary<string, object?>)
        {
            throw _call.Ctx.MakeError("request_args_invalid", "The args option is a dictionary: the fields that the " +
                "operation which answers the link takes.");
        }
        _transfer["via"] = "link";
        _transfer["filed"] = _call.Filed;
        _transfer["held"] = _token != null || !Asks;
        _transfer["linking"] = (Func<Dictionary<string, object?>, bool>)(point => 0 < Facts(point).Count);
        _transfer["before"] = (Action<Context>)Before;
        _transfer["answered"] = (Action<Context>)Answered;
        _transfer["again"] = Again;
        var passed = new Dictionary<string, object?>(ctrl ?? new()) { ["transfer"] = _transfer };
        var asked = new Dictionary<string, object?>(args as IDictionary<string, object?> ?? _call.Select);
        foreach (var (name, value) in _call.Select)
        {
            asked[name] = value;
        }
        _call.Run(asked, passed);
        if (Writes && !_peek && _ran != null && _ran.Ctrl.Err == null && Complete(ctrl))
        {
            Ended();
        }
    }

    private Func<Context, Dictionary<string, string>, Response> Again => (ctx, headers) => Fetch(ctx, Asking(headers));

    // A session that has done all it was opened for leaves no token.
    private void Ended()
    {
        if (_link?.Fact.GetValueOrDefault("session") != null)
        {
            _feature.DropSession(_link.Url.AbsoluteUri);
        }
    }

    // The operation that tells the API its bytes have arrived, as any other call
    // of it: false where that fails without a throw. The entity takes the answer
    // only where that is its own record.
    private bool Complete(Dictionary<string, object?>? ctrl)
    {
        if (_link?.Fact.GetValueOrDefault("complete") is not { } complete)
        {
            return true;
        }
        var ctx = _call.Ctx;
        var entity = (ProjectNameEntityBase)_call.Entity!;
        var told = BinarySessions.CopyOf(entity);
        var passed = BinarySessions.InnerCtrl(ctx, ctrl);
        var throwing = !false.Equals(passed.GetValueOrDefault("throw"));
        passed["throw"] = true;
        try
        {
            BinarySessions.Run(told, Text(StructUtils.GetProp(complete, "op")), EndArgs(_link), passed);
        }
        catch (Exception) when (!throwing)
        {
            return false;
        }

        IEntity own = entity;
        IEntity answer = told;
        var field = StructUtils.GetPath(ctx.Config, new List<object?> { "entity", entity.GetName(), "id", "field" });
        string Id(object? record) => Text(StructUtils.GetProp(record, field));
        var id = Text(Id(own.HeldData()), Id(own.HeldMatch()));
        if ("" != id && id == Id(answer.HeldData()))
        {
            own.Hold(answer.HeldData(), answer.HeldMatch());
        }
        return true;
    }

    // A link the caller gave: no operation, so no hooks, and held by the
    // client's allow options as Direct() is.
    private void Alone(BinaryLink far, Dictionary<string, object?>? ctrl)
    {
        var root = _call.Ctx.Client!.GetRootCtx();
        DirectAllowed(root);
        _transfer["owner"] = far;
        _transfer["again"] = Again;
        Hookless(root, ctrl, _transfer, ctx =>
        {
            if (Conditional)
            {
                throw ctx.MakeError("binary_link_refused", "ifMatch and ifNoneMatch go with the request for a " +
                    "link, and none is asked for here.");
            }
            Take(far.Link(ctx, _call.Direction, _token != null));
            Move(ctx);
            Ended();
        });
    }

    private bool Writes => "write" == _call.Direction;

    private bool Plain => _call.Select.GetValueOrDefault("$action") == null;

    private bool Conditional =>
        _transfer.GetValueOrDefault("ifMatch") != null || _transfer.GetValueOrDefault("ifNoneMatch") != null;

    // Whether asking again changes nothing at the API: an action hands out
    // links, and a plain load reads. A part's operation is asked for each part.
    private bool Asks => _call.Parts || !Plain || "load" == _call.Op;

    // Another link and its leg stay within the attempts a transfer has.
    private bool Renewable => Asks && Math.Max(_links, _legs) < SdkUtility.NumericOption(
        _feature.Options().GetValueOrDefault("attempts"), BinarySessions.Attempts, 1);

    // The URL of the operation's own request, which a link in its answer may be
    // relative to.
    private static string AskedAt(Context ctx)
    {
        var result = ctx.Result;
        ctx.Result = new Result(null);
        try
        {
            return ctx.Utility!.MakeUrl(ctx);
        }
        catch (ProjectNameError)
        {
            throw ctx.MakeError("binary_link_refused", "The file transfer does not use its link: it is relative to " +
                "the URL of an answer, and the entity does not hold what that URL is made of.");
        }
        finally
        {
            ctx.Result = result;
        }
    }

    // Before the operation's request: the entity's record may hold the link, and
    // a token does. Then nothing is asked, and the answer the steps after it read
    // is empty. A refusal is that request's answer, as any of a hook is.
    private void Before(Context ctx)
    {
        _ran = ctx;
        if ((_token == null && (_call.Parts || !Plain)) || ctx.Out.GetValueOrDefault("request") != null)
        {
            return;
        }
        try
        {
            if (HeldBy(ctx) is not { } link)
            {
                return;
            }
            Take(link);
            _held = true;
            ctx.Result = new Result(null);
            ctx.Response = new Response(new Dictionary<string, object?> { ["status"] = 200, ["body"] = null });
            ctx.Out["request"] = ctx.Response;
        }
        catch (ProjectNameError err)
        {
            ctx.Out["request"] = err;
        }
    }

    // The link that a token or the entity's record holds, or null where one is to
    // be asked for.
    private Link? HeldBy(Context ctx)
    {
        var asks = _token == null && Asks;
        if (Conditional)
        {
            return asks ? null : throw ctx.MakeError("binary_link_refused", "ifMatch and ifNoneMatch go with the " +
                "request for a link, and this link is one the entity holds already.");
        }
        var record = ctx.Entity!.HeldData();
        Link? Read(string from) => _token == null ? ReadLink(ctx, record, null, from)
            : LinkSession.TokenLink(_token, Facts(ctx.Point)[0], SdkUtility.ReadUrl(null, from));
        var link = Read(ctx.Spec!.Base);
        // Which answer a record came from is not known: a list's has another URL.
        if (asks && (link == null || link.Relative || !Fresh(link, record)))
        {
            return null;
        }
        if (link == null)
        {
            throw Missing(ctx);
        }
        return link.Relative ? Read(AskedAt(ctx)) : link;
    }

    private void Answered(Context ctx)
    {
        var kept = false;
        try
        {
            if (!_held)
            {
                Take(Given(ctx));
            }
            if (_peek)
            {
                _transfer["stated"] = Shown(_link!);
                return;
            }
            Move(ctx);
            // The answer to a plain load is the entity's record, and that to a
            // part's operation the part's.
            kept = !_held && (_call.Parts || (Plain && "load" == ctx.Op.Name));
        }
        finally
        {
            if (!kept)
            {
                var result = ctx.Result!;
                result.Body = null;
                result.Text = null;
                result.Resdata = null;
                result.Resmatch = null;
                ctx.Out["result"] = result;
            }
        }
    }

    private void Move(Context ctx)
    {
        try
        {
            if (_link!.Fact.GetValueOrDefault("session") != null)
            {
                Session(ctx);
                return;
            }
            var response = Fetch(ctx, Asking());
            if (Writes)
            {
                SdkUtility.Release(response);
                BinaryFeature.Stored(_transfer, response.Status, response.Headers);
                return;
            }
            // The reader counts the body it reads as an attempt.
            _transfer["attempt"] = _legs - 1L;
            ((Action<Context, Response>)_transfer["receive"]!)(ctx, response);
        }
        finally
        {
            _transfer["leg"] = false;
        }
    }

    // The file goes to an upload session in appends. All of them are this one
    // transfer, and one that fails for good leaves the slot its token.
    private void Session(Context ctx)
    {
        var state = new BinarySessionState();
        if (_token != null)
        {
            state.Size = BinarySessions.WholeOf(_token["size"]);
            state.Offset = BinarySessions.WholeOf(_token["offset"]);
            state.Sha256 = _token.GetValueOrDefault("sha256") as string;
            state.Resumed = true;
        }
        var way = new LinkSession.LinkWay(_feature, ctx, _call, _link!, Dialect(_link!.Fact), Size(), _token);
        _transfer["link"] = _link.Fact;
        _transfer["leg"] = true;
        try
        {
            _feature.Sessions.Drive(way, state, _source!, _transfer, _opts,
                new Dictionary<string, object?> { ["signal"] = ctx.Ctrl.Signal });
        }
        catch (Exception err)
        {
            var known = err as ProjectNameError;
            ctx.Result!.Status = known?.Status ?? -1;
            if (state.Refused != null || "binary_session_expired" == known?.Code)
            {
                Ended();
            }
            throw;
        }
        BinaryFeature.Stored(_transfer, way.Last?.Status, way.Last?.Headers);
        if (way.Answer != null)
        {
            ((Dictionary<string, object?>)_transfer["info"]!)["answer"] = way.Answer;
        }
    }

    // What a read's leg asks of the file, a resume's own part and validator over
    // the call's.
    private Dictionary<string, string> Asking(Dictionary<string, string>? over = null)
    {
        var headers = Writes ? new Dictionary<string, string>() : _feature.FileHeaders(_transfer);
        foreach (var (name, value) in Writes || over == null ? new Dictionary<string, string>() : over)
        {
            headers[name] = value;
        }
        return headers;
    }

    // The link in the answer the operation has just had.
    private Link Given(Context ctx)
    {
        var result = ctx.Result!;
        if (300 <= result.Status)
        {
            throw ctx.MakeError("request_status", "request: " + result.Status + ": " + result.StatusText);
        }
        result.Ok = true;
        ctx.Utility!.TransformResponse(ctx);
        result.Ok = false;
        var record = result.Resdata is List<object?> list ? list.FirstOrDefault() : result.Resdata;
        return ReadLink(ctx, record, result.Headers, Text(ctx.Out.GetValueOrDefault("answerUrl"), ctx.Spec!.Url)) ??
            throw Missing(ctx);
    }

    // The links a point states for this slot, in this direction: to the file,
    // then to an upload session that the SDK knows. A token goes by one of its own
    // kind alone.
    private List<Dictionary<string, object?>> Facts(object? point)
    {
        var facts = ListOf(StructUtils.GetProp(point, "links")).OfType<Dictionary<string, object?>>()
            .Where(fact => _call.Slot.Equals(fact.GetValueOrDefault("slot")) &&
                _call.Direction.Equals(fact.GetValueOrDefault("dir"))).ToList();
        var sessions = facts.Where(fact =>
            Writes && BinarySessions.Plugin(fact.GetValueOrDefault("session")) != null);
        return (_token == null ? facts.Where(fact => fact.GetValueOrDefault("session") == null).Concat(sessions)
            : sessions.Where(fact => Equals(_token["dialect"], fact["session"]))).ToList();
    }

    // The first of them that the record holds.
    private Link? ReadLink(Context ctx, object? record, object? headers, string from)
    {
        object? Stated(object? path) => BinarySessions.ValueAt(path, record, headers);
        Dictionary<string, object?> Each(object? paths) =>
            (paths as Dictionary<string, object?> ?? new()).Where(path => Stated(path.Value) != null)
                .ToDictionary(path => path.Key, path => Stated(path.Value));
        foreach (var fact in Facts(ctx.Point))
        {
            var url = Stated(fact.GetValueOrDefault("url"));
            if (url == null || "".Equals(url))
            {
                continue;
            }
            var send = fact.GetValueOrDefault("send");
            var at = SdkUtility.ReadUrl(null, from);
            var form = Writes && fact.GetValueOrDefault("session") == null
                ? FormOf(Stated(fact.GetValueOrDefault("fields")), StructUtils.GetProp(send, "file") as string) : null;
            var texts = HeaderTexts(StructUtils.GetProp(send, "headers"));
            var given = fact.GetValueOrDefault("headers");
            foreach (var (name, value) in HeaderTexts(given is string ? Stated(given) : Each(given)))
            {
                texts[name] = value;
            }
            return new Link
            {
                Url = UrlOf(ctx, url, at),
                From = at,
                Relative = !Rooted.IsMatch(SdkUtility.WireText(url)),
                Fact = fact,
                Method = Text(Stated(fact.GetValueOrDefault("method")), StructUtils.GetProp(send, "method"),
                    !Writes ? "GET" : form == null ? "PUT" : "POST").ToUpperInvariant(),
                Headers = texts,
                Form = form,
                Completes = Each(StructUtils.GetProp(fact.GetValueOrDefault("complete"), "fields")),
                Digest = DigestOf(Stated(fact.GetValueOrDefault("digest"))),
                Ends = EndOf(Stated(fact.GetValueOrDefault("expires"))),
            };
        }
        return null;
    }

    private ProjectNameError Missing(Context ctx)
    {
        var action = Text(_call.Select.GetValueOrDefault("$action"));
        return ctx.MakeError("binary_link_missing", "The binary slot \"" + _call.Slot + "\" of entity \"" +
            _call.Name + "\" is " + (Writes ? "written" : "read") + " by a link, and " +
            (Asks ? "the answer to " : "the record that the entity has from ") + _call.Op +
            ("" == action ? "" : " (" + action + ")") + " holds none at " +
            Text(string.Join(" or ", Facts(ctx.Point).Select(fact => fact.GetValueOrDefault("url"))),
                "the place the model names") + ".");
    }

    private void Take(Link link)
    {
        _links++;
        _link = link;
        _transfer["media"] = Text(link.Fact.GetValueOrDefault("media"), "*/*");
        _transfer["digest"] = link.Digest;
    }

    // Asks the link's operation again, for a link under a key of its own.
    private void Renew(Context ctx)
    {
        var utility = ctx.Utility!;
        var result = ctx.Result!;
        _transfer["leg"] = false;
        _transfer.Remove("link");
        Rekey(ctx);
        ctx.Out.Remove("request");
        ctx.Out["request"] = utility.MakeRequest(ctx);
        // The step that waits on this one holds the call's result.
        result.Take(ctx.Result!);
        ctx.Result = result;
        utility.ResultBasic(ctx);
        utility.ResultHeaders(ctx);
        utility.ResultBody(ctx);
        utility.GraphqlErrors(ctx);
        if (result.Err != null)
        {
            ExceptionDispatchInfo.Throw(result.Err);
        }
        _held = false;
        Take(Given(ctx));
    }

    // The answer that carries the file, or takes it, by a new link where one used
    // before is about to end or the far end refuses the one in hand: once each.
    private Response Fetch(Context ctx, Dictionary<string, string> headers)
    {
        if (_link!.Used && Due(_link) && Renewable)
        {
            Renew(ctx);
        }
        for (var renewed = false; ; renewed = true)
        {
            var response = Leg(ctx, headers);
            var status = response.Status;
            if (status is 200 or 206 || (Writes && status is >= 200 and < 300))
            {
                return response;
            }
            if (!renewed && status is >= 400 and < 500 && !Standing.Contains(status) && Renewable &&
                (!Writes || _source!.Replayable))
            {
                SdkUtility.Release(response);
                Renew(ctx);
                continue;
            }
            throw Gone.Contains(status)
                ? Failed(ctx, response, "The link to the file is no longer accepted", "binary_link_expired")
                : Failed(ctx, response, "The file could not be " + (Writes ? "written" : "read") + " by its link");
        }
    }

    private Response Leg(Context ctx, Dictionary<string, string> headers)
    {
        var link = _link!;
        var moving = Methods[_call.Direction];
        Admit(ctx, link, link.Method, moving.Contains(link.Method) ? null : "it is for a " + link.Method +
            ", and a file is " + (Writes ? "written" : "read") + " with " + string.Join(" or ", moving));

        link.Used = true;
        _legs++;
        _transfer["link"] = link.Fact;
        _transfer["leg"] = true;
        ctx.Result!.Status = -1;

        var all = new Dictionary<string, object?>(link.Headers);
        foreach (var (name, value) in headers)
        {
            all[name] = value;
        }
        var sent = new Dictionary<string, object?>
        {
            ["method"] = link.Method,
            ["signal"] = ctx.Ctrl.Signal,
            ["transfer"] = Record(link),
            ["headers"] = all,
        };
        BodyPlan? plan = null;
        Response response;
        try
        {
            if (Writes)
            {
                plan = Load(ctx, link, sent);
            }
            else
            {
                _transfer["attempt"] = (long)_legs;
            }
            response = LinkRequest.Answered(ctx,
                _feature.Ready(ctx, _transfer, link.Method, () => Ask(ctx, link, sent)));
        }
        catch (Exception) when (plan?.Failure != null && !ctx.Ctrl.Cancelled)
        {
            // A source that failed as it was read says why; the transport names itself.
            ExceptionDispatchInfo.Throw(plan.Failure);
            throw;
        }
        finally
        {
            plan?.Release();
        }
        if (Writes && plan == null)
        {
            _transfer["count"] = _transfer["total"];
        }
        Noted(ctx, link, response);
        return response;
    }

    // A request's own: what a late answer to it reads is not what the call has
    // come to by then.
    private Dictionary<string, object?> Record(Link link) => new()
    {
        ["slot"] = _call.Slot,
        ["direction"] = _call.Direction,
        ["via"] = "link",
        ["filed"] = _call.Filed,
        ["leg"] = true,
        ["link"] = link.Fact,
    };

    // Puts the file into a write's request, as it is or in the link's form.
    // A source read as it is sent goes by a plan, any other from memory.
    private BodyPlan? Load(Context ctx, Link link, Dictionary<string, object?> sent)
    {
        var headers = (Dictionary<string, object?>)sent["headers"]!;
        var media = Media(ctx, link.Fact);
        object body;
        if (link.Form == null)
        {
            var type = Text(headers.GetValueOrDefault("content-type"), _source!.Type, media, OctetMedia);
            headers["content-type"] = type;
            body = _source is BinarySource held ? held.Data : new BodyPlan(new List<object> { _source }, type);
        }
        else
        {
            var encoded = EncodeForm(ctx, link.Form, _source!, media);
            headers["content-type"] = encoded.Type;
            body = encoded.Body;
        }
        headers.Remove("content-length");
        if (body is BodyPlan plan)
        {
            SdkUtility.PlanBody(ctx, plan, sent, _transfer);
            return plan;
        }
        _transfer["attempt"] = Convert.ToInt64(_transfer["attempt"]) + 1;
        _transfer["count"] = 0L;
        sent["body"] = body;
        return null;
    }

    // The type the model declares for the slot, where it is one and no pattern:
    // that of the operation that writes it directly, else the link's.
    private string? Media(Context ctx, Dictionary<string, object?> fact)
    {
        var direct = ListOf(StructUtils.GetPath(ctx.Config,
                new List<object?> { "entity", _call.Name, "op", _call.Filed!.Op, "points" }))
            .FirstOrDefault(point => "raw".Equals(StructUtils.GetProp(StructUtils.GetProp(point, "body"), "kind")) &&
                _call.Slot == Text(StructUtils.GetProp(StructUtils.GetProp(point, "select"), "$action")));
        return new[] { StructUtils.GetProp(StructUtils.GetProp(direct, "body"), "media"), fact.GetValueOrDefault("media") }
            .OfType<string>().FirstOrDefault(media => "" != media && !media.Contains('*'));
    }

    private static List<object?> ListOf(object? value) => value as List<object?> ?? new List<object?>();

    // The first of these that is some text.
    internal static string Text(params object?[] given) => given.Where(one => one != null)
        .Select(SdkUtility.WireText).FirstOrDefault(text => "" != text) ?? "";

    // Null where the link states no field, and names none for the file.
    private static Form? FormOf(object? stated, string? named)
    {
        var file = string.IsNullOrEmpty(named) ? FormFile : named;
        var fields = (SdkUtility.NameMap(stated) ?? new()).Where(field => field.Value != null && file != field.Key)
            .ToDictionary(field => field.Key, field => field.Value);
        return named == null && 0 == fields.Count ? null : new Form(fields, file);
    }

    // The form that a link takes its file in, by the encoder that the SDK's own
    // multipart bodies have.
    private static BodyEncoded EncodeForm(Context ctx, Form form, BinarySourceBase source, string? media)
    {
        if (ctx.Utility!.Codec.GetValueOrDefault("multipart") is not BodyEncoder encode)
        {
            throw ctx.MakeError("body_codec_missing", "This SDK was generated without a multipart encoder.");
        }
        var fields = form.Fields.Keys.Select(name => (object?)new Dictionary<string, object?> { ["name"] = name }).ToList();
        fields.Add(new Dictionary<string, object?> { ["name"] = form.File, ["binary"] = true, ["media"] = media });
        var formed = ctx.Copy();
        formed.Point = new Dictionary<string, object?>
        {
            ["body"] = new Dictionary<string, object?> { ["kind"] = "multipart", ["fields"] = fields },
        };
        return encode(formed, form.Fields, new Dictionary<string, object?> { [form.File] = source });
    }

    // A SHA-256 or SHA-512 as hexadecimal, as base64 or as a digest field.
    // Anything else counts as none.
    internal static (string Algorithm, string Value, bool Invalid)? DigestOf(object? stated)
    {
        var text = (stated as string ?? "").Trim();
        var field = DigestField.Match(text);
        if (!field.Success && HexText.IsMatch(text) && Hex.TryGetValue(text.Length, out var hexed))
        {
            return (hexed, Convert.ToBase64String(Convert.FromHexString(text)), false);
        }
        var bare = (field.Success ? field.Groups[1].Value : text).TrimEnd('=');
        return Base64Text.IsMatch(bare) && Base64.TryGetValue(bare.Length, out var algorithm) &&
            (!field.Success || text.StartsWith(algorithm, StringComparison.OrdinalIgnoreCase))
                ? (algorithm, bare + new string('=', (4 - bare.Length % 4) % 4), false) : null;
    }

    internal static Uri UrlOf(Context ctx, object given, Uri? at) =>
        SdkUtility.ReadUrl(at, given is Uri url ? url.OriginalString : SdkUtility.WireText(given)) ??
            throw ctx.MakeError("binary_link_refused", "The file transfer does not use its link: it is not a URL.");

    // Whether a link the entity's record held can still be used: it states no end,
    // or a time that is not near. A lifetime counts from an answer long past, and an
    // end in a header went with that answer.
    private static bool Fresh(Link link, object? record)
    {
        var expires = link.Fact.GetValueOrDefault("expires");
        return link.Ends != null ? !link.Ends.Lasting && !Due(link)
            : !Text(expires).StartsWith(BinarySessions.Header, StringComparison.Ordinal) &&
                BinarySessions.ValueAt(expires, record, null) == null;
    }

    private static bool Due(Link link) => link.Ends?.Before(Margin) == true;

    private static Dictionary<string, object?> Shown(Link link)
    {
        var info = new Dictionary<string, object?> { ["url"] = link.Url.AbsoluteUri };
        if (link.Fact.GetValueOrDefault("session") is { } session)
        {
            info["session"] = session;
        }
        else
        {
            info["method"] = link.Method;
        }
        info["headers"] = new Dictionary<string, object?>(link.Headers);
        if (link.Form != null)
        {
            info["fields"] = new Dictionary<string, object?>(link.Form.Fields);
            info["file"] = link.Form.File;
        }
        if (link.Ends != null)
        {
            info["expires"] = link.Ends.Text;
        }
        if ("write".Equals(link.Fact.GetValueOrDefault("dir")) && link.Fact.GetValueOrDefault("complete") != null)
        {
            info["complete"] = EndArgs(link);
        }
        return info;
    }

    // What the operation that ends a write takes beside the arguments of the match.
    private static Dictionary<string, object?> EndArgs(Link link)
    {
        var args = new Dictionary<string, object?>();
        if (StructUtils.GetProp(link.Fact.GetValueOrDefault("complete"), "action") is { } action)
        {
            args["$action"] = action;
        }
        foreach (var (name, value) in link.Completes)
        {
            args[name] = value;
        }
        return args;
    }

    // A server that honours the first request's key would answer it again, with
    // the link that has just been refused.
    private static void Rekey(Context ctx)
    {
        var name = BinarySessions.KeyHeader(ctx);
        var spec = ctx.Spec!;
        var sent = spec.Headers.Keys.FirstOrDefault(key => name.Equals(key, StringComparison.OrdinalIgnoreCase));
        if (sent == null)
        {
            return;
        }
        spec.Headers = new Dictionary<string, object?>(spec.Headers);
        SdkUtility.DropHeaders(spec.Headers, new[] { name });
        ctx.Client!.Features.FirstOrDefault(feature => "idempotency" == feature.GetName())?.PreRequest(ctx);
        if ("" == Response.HeaderValue(spec.Headers, name))
        {
            spec.Headers[sent] = Convert.ToHexString(RandomNumberGenerator.GetBytes(12)).ToLowerInvariant();
        }
    }
}

// A file at a URL the caller holds, with a slot handle's methods. There is no
// operation to ask for another link, so its first refusal fails.
[JsonConverter(typeof(BinaryLinkJson))]
internal sealed class BinaryLink : IBinaryFar
{
    private readonly Context _ctx;
    private readonly Uri _url;
    private readonly Dictionary<string, object?> _opts;
    // A number of seconds counts from here, not from each call.
    private readonly End? _ends;

    public BinaryLink(Context ctx, object? url, Dictionary<string, object?>? opts)
    {
        _ctx = ctx.Utility!.MakeContext(new Dictionary<string, object?> { ["opname"] = "direct" }, ctx);
        _url = LinkCall.UrlOf(_ctx, url ?? "", url == null ? null : BaseOf(_ctx));
        _opts = new Dictionary<string, object?>(opts ?? new());
        if (_opts.GetValueOrDefault("session") is { } session && BinarySessions.Plugin(session) == null)
        {
            throw _ctx.MakeError("binary_link_refused", "The session option of BinarySource.Link() names no " +
                "upload session that this SDK knows.");
        }
        _ends = EndOf(_opts.GetValueOrDefault("expires")) is { } end ? end with { Lasting = false } : null;
        SdkUtility.RegisterCapability(_ctx, _url);
    }

    public byte[] Bytes(Dictionary<string, object?>? opts = null, Dictionary<string, object?>? ctrl = null) =>
        Feature.Bytes(Call("read"), opts, ctrl);

    public IBinaryFar Put(object? source, Dictionary<string, object?>? opts = null,
        Dictionary<string, object?>? ctrl = null)
    {
        Feature.Put(Call("write"), source, opts, ctrl);
        return this;
    }

    public System.IO.Stream Stream(Dictionary<string, object?>? opts = null,
        Dictionary<string, object?>? ctrl = null) => Feature.Stream(Call("read"), opts, ctrl);

    public System.IO.Stream Open(Dictionary<string, object?>? opts = null,
        Dictionary<string, object?>? ctrl = null) => Stream(opts, ctrl);

    public IBinaryFar Pipe(object? sink, Dictionary<string, object?>? opts = null,
        Dictionary<string, object?>? ctrl = null)
    {
        Feature.Pipe(Call("read"), sink, opts, ctrl);
        return this;
    }

    public IBinaryFar Save(string path, Dictionary<string, object?>? opts = null,
        Dictionary<string, object?>? ctrl = null)
    {
        Feature.Save(Call("read"), path, opts, ctrl);
        return this;
    }

    public IBinaryFar SaveInto(string dir, Dictionary<string, object?>? opts = null,
        Dictionary<string, object?>? ctrl = null)
    {
        Feature.SaveInto(Call("read"), dir, opts, ctrl);
        return this;
    }

    public Dictionary<string, object?>? Info() => Feature.Info(this, "");

    public Dictionary<string, object?>? Token() => Feature.Token(this, "");

    string? IBinaryFar.Url => _url.AbsoluteUri;

    // What is known of a file at a link that no answer stated.
    internal static Dictionary<string, object?> FactOf(string dir, object? media, object? session) => new()
    {
        ["url"] = "",
        ["slot"] = "",
        ["dir"] = dir,
        ["media"] = media,
        ["session"] = session,
    };

    public Dictionary<string, object?> Fact(string dir) =>
        FactOf(dir, _opts.GetValueOrDefault("type"), _opts.GetValueOrDefault("session"));

    // The link as a call uses it, one past the end its caller stated refused: an
    // upload that is taken up again goes by the end in its token. The method
    // given is that of a write.
    public Link Link(Context ctx, string dir, bool resumes)
    {
        var session = _opts.GetValueOrDefault("session");
        if (session != null && "read" == dir)
        {
            throw ctx.MakeError("binary_link_refused", "The file transfer does not use its link: it opens an upload " +
                "session, which is written and never read.");
        }
        if (!resumes && _ends != null && _ends.At <= Now)
        {
            throw ctx.MakeError("binary_link_expired", "The link to the file ended at " + _ends.Text + ".");
        }
        return new Link
        {
            Url = _url,
            From = BaseOf(ctx),
            Fact = Fact(dir),
            Method = "read" == dir ? "GET" : LinkCall.Text(_opts.GetValueOrDefault("method"), "PUT").ToUpperInvariant(),
            Headers = HeaderTexts(_opts.GetValueOrDefault("headers")),
            Digest = LinkCall.DigestOf(_opts.GetValueOrDefault("digest")),
            Ends = session == null ? null : _ends,
        };
    }

    // Never the URL, which is a secret.
    public override string ToString() => JsonSerializer.Serialize(this);

    private IBinaryTransfers Feature => _ctx.Client!._binary!;

    private BinaryCall Call(string direction) => new(null, _ctx, "", direction, new Dictionary<string, object?>(),
        (_, _) => null) { Op = "direct", Far = this, Filed = new Filed("", null) };
}

internal sealed class BinaryLinkJson : JsonConverter<BinaryLink>
{
    public override BinaryLink Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options) =>
        throw new JsonException("A link is not read from JSON.");

    public override void Write(Utf8JsonWriter writer, BinaryLink value, JsonSerializerOptions options) =>
        JsonSerializer.Serialize(writer, new Dictionary<string, object?> { ["binary$"] = "link" }, options);
}
