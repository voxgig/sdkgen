// ProjectName SDK utility: makeRequest - build the fetch definition and
// call the transport. Transport failures are carried on the returned
// Response (Err) rather than thrown, mirroring the go pipeline.

namespace ProjectNameSdk.Util;

public static partial class SdkUtility
{
    internal static Response MakeRequestUtil(Context ctx)
    {
        if (ctx.Out.TryGetValue("request", out var outReq))
        {
            // A PreRequest hook (the binary feature's switches) refuses the
            // request by placing its error here.
            if (outReq is Exception refused)
            {
                throw refused;
            }
            if (outReq is Response cached)
            {
                return cached;
            }
        }

        var spec = ctx.Spec;
        var utility = ctx.Utility!;

        var response = new Response(new Dictionary<string, object?>());
        var result = new Result(new Dictionary<string, object?>());
        ctx.Result = result;

        if (spec == null)
        {
            throw ctx.MakeError("request_no_spec",
                "Expected context spec property to be defined.");
        }

        Dictionary<string, object?> fetchdef;
        try
        {
            fetchdef = utility.MakeFetchDef(ctx);
        }
        catch (Exception err)
        {
            response.Err = err;
            ctx.Response = response;
            spec.Step = "postrequest";
            return response;
        }

        // The transfer record comes to hold a download's bytes.
        if (ctx.Ctrl.Explain != null)
        {
            var shown = new Dictionary<string, object?>(fetchdef);
            shown.Remove("transfer");
            shown.Remove("reopen");
            ctx.Ctrl.Explain["fetchdef"] = shown;
        }

        // What the transport is handed, for the hooks after this step.
        ctx.Out["fetchdef"] = fetchdef;

        spec.Step = "prerequest";

        var url = fetchdef.TryGetValue("url", out var u) ? u as string ?? "" : "";

        object? fetched = null;
        Exception? fetchErr = null;
        try
        {
            if (ctx.Ctrl.Cancelled)
            {
                throw ctx.MakeError("request_aborted", "request aborted");
            }
            if (spec.Body is BodyPlan sent && fetchdef["body"] is System.IO.Stream body)
            {
                sent.CheckEmpty(ctx, body, ctx.Ctrl.Signal ?? CancellationToken.None);
            }
            fetched = utility.Fetcher(ctx, url, fetchdef);
        }
        catch (Exception ex)
        {
            fetchErr = ex;
        }

        // A request that failed once its signal was cancelled failed because
        // of it, whatever the transport threw for it.
        if (fetchErr != null && ctx.Ctrl.Cancelled)
        {
            response.Err = ctx.MakeError("request_aborted", "request aborted");
        }
        else if (fetchErr != null)
        {
            response.Err = fetchErr;
        }
        else if (fetched == null)
        {
            response = new Response(new Dictionary<string, object?>
            {
                ["err"] = ctx.MakeError("request_no_response", "response: undefined"),
            });
        }
        else if (fetched is Dictionary<string, object?> fm)
        {
            RegisterLocation(ctx, url, fm.GetValueOrDefault("headers"));
            response = new Response(fm);
        }
        else
        {
            response.Err = ctx.MakeError("request_invalid_response", "response: invalid type");
        }

        // A source that failed while the transport read it says why; the
        // transport's own report names only itself.
        if (spec.Body is BodyPlan plan && plan.Failure != null && response.Err != null &&
            !ctx.Ctrl.Cancelled)
        {
            response.Err = plan.Failure;
        }

        if (spec.Body is BodyPlan ended)
        {
            ended.Release();
        }

        spec.Step = "postrequest";
        ctx.Response = response;

        return response;
    }
}
