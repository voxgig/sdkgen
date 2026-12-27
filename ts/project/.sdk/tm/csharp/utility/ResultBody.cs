// ProjectName SDK utility: resultBody.

using Voxgig.Struct;

namespace ProjectNameSdk.Util;

public static partial class SdkUtility
{
    internal static Result ResultBodyUtil(Context ctx)
    {
        var response = ctx.Response;
        var result = ctx.Result;

        if (result != null)
        {
            if (response != null && result.Err == null && response.Err == null && result.Status < 400 &&
                "raw".Equals(StructUtils.GetProp(StructUtils.GetProp(ctx.Point, "response"), "kind")) &&
                ctx.Utility?.Codec?.GetValueOrDefault("raw") is Action<Context> readRaw)
            {
                readRaw(ctx);
                return result;
            }
            if (response != null && 400 <= result.Status && IsBinaryPoint(ctx) &&
                (response.Stream ?? response.Body) is Stream failed)
            {
                var preview = BoundedText(failed, ErrorBodyMax);
                result.Text = preview;
                try
                {
                    result.Body = JsonToNative(System.Text.Json.JsonSerializer.Deserialize<System.Text.Json.JsonElement>(preview));
                }
                catch (System.Text.Json.JsonException)
                {
                }
                return result;
            }
            if (response?.JsonFunc != null && response.Body != null)
            {
                result.Body = response.JsonFunc();
            }
            else if (response != null && result.Err != null)
            {
                Release(response);
            }
            if (response?.Body is string text)
            {
                result.Text = text;
            }
            if (response is { Unreadable: true })
            {
                result.Err = Response.UnreadableBody(ctx, result.Status, result.Headers,
                    response.Body, ctx.Spec?.Headers, result.Err);
            }
        }

        return result!;
    }
}
