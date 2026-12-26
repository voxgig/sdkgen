// ProjectName SDK codec: raw - a response body that is not JSON.

using Voxgig.Struct;

namespace ProjectNameSdk.Util;

public static partial class SdkUtility
{
    // Only a 200, or a 206 to a range, carries a file; any other status is
    // its own error, before a byte is taken.
    internal static void FileStatus(Context ctx, Response response, bool ranged)
    {
        var status = response.Status;
        if (200 != status && !(206 == status && ranged))
        {
            CancelBody(response.Stream ?? response.Body);
            throw ctx.MakeError("request_status", "request: " + status + ": " + response.StatusText);
        }
    }

    // A raw success body: text into the record under `$body`, and as the
    // result's text; bytes only into a binary handle's read, never into the record.
    internal static void ReadRawUtil(Context ctx)
    {
        var response = ctx.Response;
        var result = ctx.Result!;
        var transfer = ctx.Ctrl.Transfer;

        if (StructUtils.GetProp(StructUtils.GetProp(ctx.Point, "response"), "binary") is true)
        {
            result.Body = null;
            if (transfer?.GetValueOrDefault("receive") is Action<Context, Response> receive && response != null)
            {
                receive(ctx, response);
            }
            else if (transfer != null && "read".Equals(transfer.GetValueOrDefault("direction")) &&
                response != null)
            {
                FileStatus(ctx, response, false);
                try
                {
                    AnsweredFile(ctx, response.Headers, true);
                }
                catch (Exception)
                {
                    CancelBody(response.Stream ?? response.Body);
                    throw;
                }
                transfer["bytes"] = ReadBounded(ctx, response, MaxBuffer(ctx), "binary_too_large", true);
            }
            else
            {
                CancelBody(response?.Body);
            }
            return;
        }

        result.Text = ReadText(ctx, response);
        result.Body = new Dictionary<string, object?>
        {
            [RawBody] = result.Text,
        };
    }
}
