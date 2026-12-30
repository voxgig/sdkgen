// ProjectName SDK utility: transformResponse - apply the point's response
// transform (when defined) to derive the result data.

using System.Text.RegularExpressions;

using Voxgig.Struct;

namespace ProjectNameSdk.Util;

public static partial class SdkUtility
{
    private static readonly Regex FormPathRef = new("^`([^`$.]+(?:\\.[^`$.]+)*)`\\z");

    // The path of a transform that is one plain path, else null: it reads a value
    // and shapes none, so its reader takes the value as it stands.
    private static string? FormPath(object? form)
    {
        var m = form is string text ? FormPathRef.Match(text) : null;
        return m is { Success: true } ? m.Groups[1].Value : null;
    }

    internal static object? TransformResponseUtil(Context ctx)
    {
        var spec = ctx.Spec;
        var result = ctx.Result;
        var point = ctx.Point;

        if (spec != null)
        {
            spec.Step = "resform";
        }

        if (result == null || !result.Ok)
        {
            return null;
        }

        if (IsEventRecord(ctx))
        {
            result.Resdata = result.Body;
            return result.Resdata;
        }

        var transform = Helpers.ToMapAny(StructUtils.GetProp(point, "transform"));
        if (transform == null)
        {
            return null;
        }

        var resform = StructUtils.GetProp(transform, "res");
        if (resform == null)
        {
            return null;
        }

        var data = new Dictionary<string, object?>
        {
            ["ok"] = result.Ok,
            ["status"] = result.Status,
            ["statusText"] = result.StatusText,
            ["headers"] = result.Headers,
            ["body"] = result.Body,
            ["err"] = result.Err,
            ["resdata"] = result.Resdata,
            ["resmatch"] = result.Resmatch,
        };

        var path = FormPath(resform);
        var resdata = path == null ? StructUtils.Transform(data, resform) : StructUtils.GetPath(data, path);

        result.Resdata = resdata;
        return resdata;
    }
}
