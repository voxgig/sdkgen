// ProjectName SDK utility: resultBasic - status/statusText plus 4xx/5xx
// error shaping.

namespace ProjectNameSdk.Util;

public static partial class SdkUtility
{
    internal static Result ResultBasicUtil(Context ctx)
    {
        var response = ctx.Response;
        var result = ctx.Result;

        if (result != null && response != null)
        {
            result.Status = response.Status;
            result.StatusText = response.StatusText;

            if (result.Status >= 400)
            {
                var msg = "request: " + result.Status + ": " + result.StatusText +
                    CredentialHint(ctx, result.Status);
                if (result.Err != null)
                {
                    var prevmsg = result.Err.Message;
                    result.Err = ctx.MakeError("request_status", prevmsg + ": " + msg);
                }
                else
                {
                    result.Err = ctx.MakeError("request_status", msg);
                }
            }
            else if (response.Err != null)
            {
                result.Err = response.Err;
            }
        }

        return result!;
    }

    // A 401 or 403 to a request the auth step marked as sent without a
    // credential names the options the scheme takes that the client has not
    // set, or says auth is switched off. No mark, no hint.
    private static string CredentialHint(Context ctx, int status)
    {
        var mark = ctx.Out?.GetValueOrDefault("credential") as Dictionary<string, object?>
            ?? new Dictionary<string, object?>();
        var needs = mark.GetValueOrDefault("needs") as System.Collections.IList ?? new List<object?>();
        var unset = mark.GetValueOrDefault("unset") as System.Collections.IList ?? new List<object?>();
        if ((401 != status && 403 != status) || mark.GetValueOrDefault("sent") is not false || 0 == needs.Count)
        {
            return "";
        }
        if (mark.GetValueOrDefault("off") is true)
        {
            return ": auth is switched off for this client";
        }
        return 0 == unset.Count ? "" : ": the " + string.Join(" and ", unset.Cast<object?>()) +
            (1 < unset.Count ? " options are" : " option is") + " not set";
    }
}
