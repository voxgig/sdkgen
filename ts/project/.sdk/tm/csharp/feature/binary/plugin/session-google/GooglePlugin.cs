// ProjectName SDK binary feature plugin: session-google - Google's resumable
// upload: ranges put to the URL that opening one answers. Its status says
// whether the file is there, and a header how much of it is until then.

using System.Text.RegularExpressions;

using ProjectNameSdk.Util;

namespace ProjectNameSdk.Feature;

public sealed class BinarySessionGooglePlugin : IBinaryLinkDialect
{
    public static readonly BinarySessionGooglePlugin Instance = new();

    private const int Half = 308;

    private static readonly Regex Range =
        new("^\\s*bytes=0-([0-9]+)\\s*\\z", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    private static readonly Regex Start = new("^bytes ([0-9]+)-");

    public string Name => "session-google";

    public string Dialect => "google";

    public string Revision => "google resumable upload";

    public bool Signals => true;

    // Each append but the last is a multiple of this.
    public long Grain => 262144;

    public bool Sized => true;

    public bool Partial(int status) => Half == status;

    BinaryAsked IBinaryLinkDialect.Offset(long? size) =>
        new("PUT", new() { ["content-length"] = "0", ["content-range"] = "bytes */" + size });

    BinaryAsked IBinaryLinkDialect.Append(long offset, long length, long? size, bool last) => new("PUT", new()
    {
        ["content-range"] = "bytes " + (0 == length ? "*" : offset + "-" + (offset + length - 1)) + "/" + size,
    });

    BinaryAsked IBinaryLinkDialect.Abandon() => new("DELETE", new() { ["content-length"] = "0" });

    // How many bytes are held: none where the answer names no range.
    private static (long? Value, bool Fits) OffsetOf(Dictionary<string, object?> headers)
    {
        var range = Response.HeaderValue(headers, "range");
        if ("" == range)
        {
            return (0, true);
        }
        var (last, _) = SdkUtility.HeaderInteger(
            new Dictionary<string, object?> { ["at"] = Range.Match(range).Groups[1].Value }, "at");
        return last == null ? (null, false) : (last + 1, true);
    }

    BinaryTold IBinaryLinkDialect.Told(BinaryAnswer answer) => answer.Status switch
    {
        Half => BinaryTold.Nothing with { Offset = OffsetOf(answer.Headers), Complete = false },
        200 or 201 => BinaryTold.Nothing with
        {
            Offset = ("offset" == answer.Phase ? answer.Size : null, true),
            Complete = true,
        },
        _ => BinaryTold.Nothing,
    };

    FarAsked ISessionFar.Asked(string method, Dictionary<string, string> headers)
    {
        var range = headers.GetValueOrDefault("content-range") ?? "";
        var start = Start.Match(range);
        return "DELETE" == method ? new("abandon")
            : start.Success ? new("append", long.Parse(start.Groups[1].Value))
            : new(range.EndsWith("/0", StringComparison.Ordinal) ? "append" : "offset");
    }

    FarAnswer ISessionFar.Answer(FarHeld held) => "abandon" == held.Phase ? new(499)
        : held.Complete ? new(200, null, held.Record)
        : new(Half, 0 == held.Offset ? null : new() { ["range"] = "bytes=0-" + (held.Offset - 1) });
}
