// ProjectName SDK binary feature plugin: session-graph - Microsoft Graph's
// upload session: ranges put to the URL that createUploadSession answers, which
// says in JSON what it still expects.

using System.Text.RegularExpressions;

using Voxgig.Struct;

using ProjectNameSdk.Util;

namespace ProjectNameSdk.Feature;

public sealed class BinarySessionGraphPlugin : IBinaryLinkDialect
{
    public static readonly BinarySessionGraphPlugin Instance = new();

    private static readonly Regex Range = new("^\\s*([0-9]+)\\s*-\\s*[0-9]*\\s*\\z");

    public string Name => "session-graph";

    public string Dialect => "graph";

    public string Revision => "microsoft graph 1.0";

    public bool Signals => true;

    // Each append but the last is a multiple of this, and each is under 60 MiB.
    public long Grain => 327680;

    public long Most => 191 * Grain;

    public bool Empty => false;

    public bool Sized => true;

    public bool Bodied => true;

    BinaryAsked IBinaryLinkDialect.Offset(long? size) => new("GET", new());

    BinaryAsked IBinaryLinkDialect.Append(long offset, long length, long? size, bool last) =>
        new("PUT", new() { ["content-range"] = $"bytes {offset}-{offset + length - 1}/{size}" });

    BinaryAsked IBinaryLinkDialect.Abandon() => new("DELETE", new());

    // The lowest start of the ranges a session expects: its list need not name
    // each of them. Unfit where the answer holds no list that can be read.
    private static (long? Value, bool Fits) OffsetOf(object? record, long? size)
    {
        if (StructUtils.GetProp(record, "nextExpectedRanges") is not List<object?> ranges)
        {
            return (null, false);
        }
        long? least = null;
        foreach (var range in ranges)
        {
            var start = Range.Match(SdkUtility.WireText(range ?? ""));
            var (at, _) = SdkUtility.HeaderInteger(new Dictionary<string, object?> { ["at"] = start.Groups[1].Value }, "at");
            if (at == null)
            {
                return (null, false);
            }
            least = least == null ? at : Math.Min(least.Value, at.Value);
        }
        return (least ?? size, true);
    }

    // An offset read never completes an upload: the URL is gone once one is.
    BinaryTold IBinaryLinkDialect.Told(BinaryAnswer answer)
    {
        if ("append" == answer.Phase && answer.Status is 200 or 201)
        {
            return BinaryTold.Nothing with { Complete = true };
        }
        return answer.Status is not (>= 200 and < 300) ? BinaryTold.Nothing
            : BinaryTold.Nothing with
            {
                Offset = OffsetOf(answer.Record, answer.Size),
                Complete = false,
                Expires = StructUtils.GetProp(answer.Record, "expirationDateTime"),
            };
    }

    FarAsked ISessionFar.Asked(string method, Dictionary<string, string> headers) => method switch
    {
        "GET" => new("offset"),
        "DELETE" => new("abandon"),
        _ => new("append", SdkUtility.ContentRange(headers.GetValueOrDefault("content-range") ?? "")?.First ?? -1),
    };

    FarAnswer ISessionFar.Answer(FarHeld held)
    {
        var append = "append" == held.Phase;
        return "abandon" == held.Phase ? new(204)
            : held.Complete ? new(append ? 201 : 404, null, append ? held.Record : null)
            : new(append ? 202 : 200, null, new Dictionary<string, object?>
            {
                ["expirationDateTime"] = held.Expires,
                ["nextExpectedRanges"] = new List<object?> { held.Offset + "-" },
            });
    }
}
