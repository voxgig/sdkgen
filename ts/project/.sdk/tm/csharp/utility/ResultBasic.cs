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
    // credential names the options the set takes that the client has not set,
    // and the feature it lacked, or says auth is switched off. No mark, no hint.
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
        var names = unset.Cast<object?>().Select(name => Convert.ToString(name, System.Globalization.CultureInfo.InvariantCulture) ?? "").ToList();
        var last = names.Count - 1;
        var named = 1 < last ? string.Join(", ", names.Take(last)) + " and " + names[last]
            : string.Join(" and ", names);
        var missing = new List<string>();
        if (0 < names.Count)
        {
            missing.Add("the " + named + (1 < names.Count ? " options are" : " option is") + " not set");
        }
        if (mark.GetValueOrDefault("feature") is string feature)
        {
            missing.Add("the " + feature + " feature is not active");
        }
        return 0 == missing.Count ? "" : ": " + string.Join(1 < names.Count ? ", and " : " and ", missing);
    }
}
