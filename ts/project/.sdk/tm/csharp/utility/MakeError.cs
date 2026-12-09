// ProjectName SDK utility: makeError - the single error surface of the
// pipeline. Throws the wrapped ProjectNameError unless the per-call ctrl
// disables throwing (ctrl.throw == false), in which case it returns the
// (possibly nil) result data instead.

namespace ProjectNameSdk.Util;

public static partial class SdkUtility
{
    internal static object? MakeErrorUtil(Context ctx, Exception? err)
    {
        ctx ??= new Context(new Dictionary<string, object?>(), null);

        var op = ctx.Op ?? new Operation(new Dictionary<string, object?>());
        var opname = op.Name;
        if (opname == "" || opname == "_")
        {
            opname = "unknown operation";
        }

        var result = ctx.Result ?? new Result(new Dictionary<string, object?>());
        result.Ok = false;

        err ??= result.Err;
        err ??= ctx.MakeError("unknown", "unknown error");

        var errmsg = err.Message;
        // .NET's transport exceptions end in "see inner exception", so the
        // chain's messages follow: a refused certificate names its reason.
        for (var inner = err is ProjectNameError ? null : err.InnerException;
            inner != null; inner = inner.InnerException)
        {
            errmsg += " (" + inner.Message + ")";
        }
        var msg = "ProjectNameSDK: " + opname + ": " + errmsg;

        result.Err = null;

        var spec = ctx.Spec;

        // The context stays reachable on the error for a debugger; the error
        // type keeps it out of every serialiser.
        var sdkErr = new ProjectNameError(
            err is ProjectNameError se ? se.Code : "", msg, ctx, CallerCause(ctx, err));

        CleanUtil(ctx, sdkErr);

        if (err is ProjectNameError raised)
        {
            sdkErr.Timeout = raised.Timeout;
            sdkErr.Cause = raised.Cause;
            sdkErr.Resume = CleanUtil(ctx, raised.Resume) as Dictionary<string, object?>;
        }

        // Promote the HTTP status to the top level, so a consumer can branch on
        // err.Status instead of reaching into err.ResultVal.
        sdkErr.Status = result.Status;

        // Reached from RunOp's catch as well as from Done, and a stage that
        // throws never reaches Done's cleaning.
        if (ctx.Ctrl.Explain != null)
        {
            CleanExplainUtil(ctx);
            ctx.Ctrl.Explain["err"] = new Dictionary<string, object?>
            {
                ["code"] = sdkErr.Code,
                ["message"] = sdkErr.Message,
                ["status"] = sdkErr.Status,
            };
        }

        sdkErr.ResultVal = CleanUtil(ctx, result);
        sdkErr.SpecVal = CleanUtil(ctx, spec);

        ctx.Ctrl.Err = sdkErr;

        // Fire PreUnexpected so features hooked on it close/record error paths
        // that never reach PreDone (e.g. a PrePoint short-circuit). Fires after
        // ctx.Ctrl.Err is set so hooks can read the error; features guard
        // against double-recording when PreDone already fired.
        if (ctx.Utility?.FeatureHook != null)
        {
            ctx.Utility.FeatureHook(ctx, "PreUnexpected");
        }

        if (ctx.Ctrl.Throw == false)
        {
            return result.Resdata;
        }

        throw sdkErr;
    }
}
