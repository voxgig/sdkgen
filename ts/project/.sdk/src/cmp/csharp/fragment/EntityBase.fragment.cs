// ProjectNameEntityBase - shared entity behaviour: construction, data/match
// state (with feature hooks), the operation pipeline (RunOp) and default
// unsupported-op implementations of every CRUD method. Generated entity
// classes derive from this and override the operations their API defines.

using System.Reflection;
using System.Runtime.CompilerServices;

using Voxgig.Struct;

namespace ProjectNameSdk;

public abstract class ProjectNameEntityBase : IEntity
{
    protected string name;
    protected ProjectNameSDK client;
    protected Utility utility;
    protected Dictionary<string, object?> entopts;
    protected object? data = new Dictionary<string, object?>();
    protected Dictionary<string, object?> match = new();
    protected Context entctx;

    // Every operation resolves to the entity; a remove additionally marks it
    // deleted. The instance KEEPS the data it held — a caller can still read
    // what was deleted — but it is no longer a live record.
    private bool _deleted = false;

    public void MarkDeleted()
    {
        this._deleted = true;
    }

    public bool Deleted()
    {
        return this._deleted;
    }


    // `active` is the one entity option; any other member of the accessor's
    // argument starts the match, so `client.Moon(new() { ["planet_id"] = ... })`
    // names the parent.
    protected ProjectNameEntityBase(ProjectNameSDK client,
        Dictionary<string, object?>? entarg, string name)
    {
        var entopts = new Dictionary<string, object?>();
        var start = new Dictionary<string, object?>();
        foreach (var kv in entarg ?? new Dictionary<string, object?>())
        {
            if ("active" == kv.Key)
            {
                entopts[kv.Key] = kv.Value;
            }
            else
            {
                start[kv.Key] = kv.Value;
            }
        }
        match = Helpers.ToMapAny(StructUtils.Clone(global::ProjectNameSdk.Util.SdkUtility.MatchForm(start))) ?? start;
        if (!entopts.ContainsKey("active"))
        {
            entopts["active"] = true;
        }
        else if (!Equals(entopts["active"], false))
        {
            entopts["active"] = true;
        }

        this.name = name;
        this.client = client;
        // The client's own utility, as every context of the client holds it.
        this.utility = client.GetRootCtx().Utility!;
        this.entopts = entopts;

        this.entctx = utility.MakeContext(new Dictionary<string, object?>
        {
            ["entity"] = this,
            ["entopts"] = entopts,
        }, client.GetRootCtx());

        utility.FeatureHook(this.entctx, "PostConstructEntity");
    }

    public string GetName() => name;

    object? IEntity.HeldData() => data;

    object? IEntity.HeldMatch() => match;

    void IEntity.Hold(object? data, object? match)
    {
        this.data = data;
        this.match = match as Dictionary<string, object?> ?? new Dictionary<string, object?>();
    }

    internal ProjectNameSDK GetClient() => client;

    internal Context SessionContext() => entctx;

    public abstract IEntity Make();

    protected Dictionary<string, object?> CloneOpts()
    {
        return new Dictionary<string, object?>(entopts);
    }

    public object? Data(object? newdata = null)
    {
        if (newdata != null)
        {
            // A record never holds bytes or a source: they move with an operation.
            var stray = global::ProjectNameSdk.Util.SdkUtility.SourceIn(newdata);
            if (stray != null)
            {
                throw entctx.MakeError("binary_source_refused", "A binary source was passed to " +
                    "Data() in \"" + stray + "\": a record never holds one. Send it with the " +
                    "operation that declares the field, or with entity.Binary(slot).Put().");
            }
            var cloned = StructUtils.Clone(newdata);
            data = (object?)Helpers.ToMapAny(cloned) ?? cloned;
            utility.FeatureHook(entctx, "SetData");
        }

        utility.FeatureHook(entctx, "GetData");
        return StructUtils.Clone(data);
    }

    public object? Match(object? newmatch = null)
    {
        if (newmatch != null)
        {
            match = Helpers.ToMapAny(StructUtils.Clone(global::ProjectNameSdk.Util.SdkUtility.MatchForm(newmatch)))
                ?? new Dictionary<string, object?>();
            utility.FeatureHook(entctx, "SetMatch");
        }

        utility.FeatureHook(entctx, "GetMatch");
        return StructUtils.Clone(match);
    }

    public virtual object? Load(Dictionary<string, object?>? reqmatch,
        Dictionary<string, object?>? ctrl = null)
        => throw Helpers.UnsupportedOp("load", name);

    public virtual object? List(Dictionary<string, object?>? reqmatch,
        Dictionary<string, object?>? ctrl = null)
        => throw Helpers.UnsupportedOp("list", name);

    public virtual object? Create(Dictionary<string, object?>? reqdata,
        Dictionary<string, object?>? ctrl = null)
        => throw Helpers.UnsupportedOp("create", name);

    public virtual object? Update(Dictionary<string, object?>? reqdata,
        Dictionary<string, object?>? ctrl = null)
        => throw Helpers.UnsupportedOp("update", name);

    public virtual object? Patch(Dictionary<string, object?>? reqdata,
        Dictionary<string, object?>? ctrl = null)
        => throw Helpers.UnsupportedOp("patch", name);

    public virtual object? Remove(Dictionary<string, object?>? reqmatch,
        Dictionary<string, object?>? ctrl = null)
        => throw Helpers.UnsupportedOp("remove", name);

    protected object? RunOp(Context ctx, Action postDone)
    {
        var predone = false;
        try
        {
            return RunPipeline(ctx, postDone, ref predone);
        }
        catch (Exception err) when (!ReferenceEquals(err, ctx.Ctrl.Err))
        {
            return Unexpected(ctx, err);
        }
        finally
        {
            // A refusal, a failed step or a throw left before PreDone.
            if (!predone)
            {
                LateDone(ctx);
            }
        }
    }

    // PreDone on an exit that left before it. What the hook throws leaves
    // cleaned, in place of the error already on its way out.
    private void LateDone(Context ctx)
    {
        try
        {
            utility.FeatureHook(ctx, "PreDone");
        }
        catch (Exception err) when (ctx.Ctrl.Throw != false)
        {
            var cause = Unwrapped(err);
            throw utility.Clean(ctx, cause) as Exception ?? cause;
        }
        catch (Exception)
        {
        }
    }

    // The catch path. A hook's exception never passed through MakeError, and
    // can quote the request. FeatureHook invokes by reflection, which wraps it.
    // MakeError fires PreUnexpected; an error a hook throws there escapes it,
    // even under throw false, so it is cleaned here.
    private object? Unexpected(Context ctx, Exception err)
    {
        try
        {
            return utility.MakeError(ctx, Unwrapped(err));
        }
        catch (Exception thrown) when (!ReferenceEquals(thrown, ctx.Ctrl.Err))
        {
            var cause = Unwrapped(thrown);
            throw utility.Clean(ctx, cause) as Exception ?? cause;
        }
    }

    private static Exception Unwrapped(Exception err) =>
        err is TargetInvocationException { InnerException: { } inner } ? inner : err;

    private object? RunPipeline(Context ctx, Action postDone, ref bool predone)
    {
        // #PrePoint-Hook

        try
        {
            var point = utility.MakePoint(ctx);
            ctx.Out["point"] = point;
        }
        catch (Exception err)
        {
            return utility.MakeError(ctx, err);
        }

        // #PreSpec-Hook

        try
        {
            var spec = utility.MakeSpec(ctx);
            ctx.Out["spec"] = spec;
        }
        catch (Exception err)
        {
            return utility.MakeError(ctx, err);
        }

        // #PreRequest-Hook

        try
        {
            var resp = utility.MakeRequest(ctx);
            ctx.Out["request"] = resp;
        }
        catch (Exception err)
        {
            return utility.MakeError(ctx, err);
        }

        // #PreResponse-Hook

        try
        {
            var resp2 = utility.MakeResponse(ctx);
            ctx.Out["response"] = resp2;
        }
        catch (Exception err)
        {
            return utility.MakeError(ctx, err);
        }

        // #PreResult-Hook

        try
        {
            var result = utility.MakeResult(ctx);
            ctx.Out["result"] = result;
        }
        catch (Exception err)
        {
            return utility.MakeError(ctx, err);
        }

        predone = true;
        // #PreDone-Hook

        postDone();

        var outv = utility.Done(ctx);

        // An operation resolves to the ENTITY, not the raw data. Entities are
        // stateful: postDone has just absorbed Resdata/Resmatch into this
        // instance, and the caller reaches the record through Data(). Two
        // structural exceptions: `list` resolves to the ARRAY of entity
        // instances MakeResult built, and a failed op with throwing disabled
        // hands back the error payload unchanged. A remove additionally marks
        // the entity deleted; it KEEPS its data, so a caller can still read
        // what was removed.
        var opname = ctx.Op?.Name;

        if (ctx.Result != null && ctx.Result.Ok && "list" != opname)
        {
            if ("remove" == opname)
            {
                this.MarkDeleted();
            }
            return this;
        }

        return outv;
    }

    // Streaming operations. Runs `action` through the full pipeline and returns
    // an async iterator over result items, so the `streaming` feature's
    // incremental output, when that feature is active, is reachable from a
    // generated entity (a normal op call materialises the whole result).
    // `callopts` parameterises the call:
    //   - inbound (download): iterate the yielded items/chunks (from the
    //     streaming feature when active, else the materialised items);
    //   - callopts["ctrl"] threads pipeline control and callopts["signal"] (a
    //     CancellationToken) is honoured between yields.
    public async IAsyncEnumerable<object?> Stream(
        string action,
        Dictionary<string, object?>? args = null,
        Dictionary<string, object?>? callopts = null,
        [EnumeratorCancellation] CancellationToken cancel = default)
    {
        callopts ??= new Dictionary<string, object?>();

        // Read between yields only: the request itself is not cancelled,
        // where ts and js cancel it in flight.
        var signal =
            StructUtils.GetProp(callopts, "signal") is CancellationToken sigTok
                ? sigTok
                : CancellationToken.None;

        // A copy: the caller's ctrl gains no key, and explain stays its own record.
        var callerCtrl = Helpers.ToMapAny(StructUtils.GetProp(callopts, "ctrl"));
        var ctrl = callerCtrl == null
            ? new Dictionary<string, object?>()
            : new Dictionary<string, object?>(callerCtrl);
        ctrl["stream"] = callopts;

        var ctxmap = new Dictionary<string, object?>
        {
            ["opname"] = action,
            ["ctrl"] = ctrl,
            ["match"] = match,
            ["data"] = data,
        };
        if (args != null)
        {
            foreach (var kv in args)
            {
                ctxmap[kv.Key] = kv.Value;
            }
        }

        var ctx = utility.MakeContext(ctxmap, entctx);

        // Run the same pipeline the op methods run.
        var materialised = RunOp(ctx, () =>
        {
            if (ctx.Result?.Resmatch != null)
            {
                match = ctx.Result.Resmatch;
            }
        });

        await Task.CompletedTask;

        // Inbound: prefer the streaming feature's incremental iterator; else
        // fall back to the materialised items so `stream` always yields.
        var stream = ctx.Result?.Stream;
        if (stream != null)
        {
            // The caller iterates after RunOp has returned, so a failing source
            // takes the catch path here; under throw false the stream ends. A
            // yield cannot sit in a try with a catch: the source is driven by hand.
            IEnumerator<object?>? source = null;
            try
            {
                while (true)
                {
                    var more = false;
                    object? item = null;
                    try
                    {
                        source ??= stream().GetEnumerator();
                        more = source.MoveNext();
                        item = more ? source.Current : null;
                    }
                    catch (Exception err) when (!ReferenceEquals(err, ctx.Ctrl.Err))
                    {
                        more = false;
                        Unexpected(ctx, err);
                    }
                    if (!more || cancel.IsCancellationRequested || signal.IsCancellationRequested)
                    {
                        yield break;
                    }
                    yield return item;
                }
            }
            finally
            {
                try
                {
                    source?.Dispose();
                }
                catch (Exception err) when (!ReferenceEquals(err, ctx.Ctrl.Err))
                {
                    Unexpected(ctx, err);
                }
            }
        }
        else
        {
            var items = materialised is List<object?> list
                ? list
                : (materialised == null
                    ? new List<object?>()
                    : new List<object?> { materialised });
            foreach (var item in items)
            {
                if (cancel.IsCancellationRequested || signal.IsCancellationRequested)
                {
                    yield break;
                }
                yield return item;
            }
        }
    }
}
