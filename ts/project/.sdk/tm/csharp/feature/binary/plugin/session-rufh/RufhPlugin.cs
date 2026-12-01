// ProjectName SDK binary feature plugin: session-rufh - "Resumable Uploads
// for HTTP", pinned to draft-ietf-httpbis-resumable-upload-15 (interop
// version 10): appends carry Upload-Offset and Upload-Complete, the last one
// true, and a server's Upload-Limit max-append-size bounds each.

using System.Globalization;
using System.Text.RegularExpressions;

using ProjectNameSdk.Util;

namespace ProjectNameSdk.Feature;

public sealed class BinarySessionRufhPlugin : IBinarySessionDialect
{
    public static readonly BinarySessionRufhPlugin Instance = new();

    private const string InteropVersion = "10";

    private const string AppendType = "application/partial-upload";

    private static readonly Regex MaxAppend = new("^\\s*max-append-size\\s*=\\s*([0-9]+)\\s*$");

    public string Name => "session-rufh";

    public string Dialect => "ietf";

    public string Revision => "draft-ietf-httpbis-resumable-upload-15";

    public Dictionary<string, string> OffsetHeaders() => new() { ["upload-draft-interop-version"] = InteropVersion };

    public Dictionary<string, string> AppendHeaders(long offset, long length, bool last) => new()
    {
        ["upload-draft-interop-version"] = InteropVersion,
        ["upload-offset"] = offset.ToString(CultureInfo.InvariantCulture),
        ["upload-complete"] = last ? "?1" : "?0",
        ["content-type"] = AppendType,
    };

    public (long? Value, bool Fits) OffsetOf(Dictionary<string, object?> headers) =>
        SdkUtility.HeaderInteger(headers, "upload-offset");

    public (long? Value, bool Fits) SizeOf(Dictionary<string, object?> headers) =>
        SdkUtility.HeaderInteger(headers, "upload-length");

    // Upload-Limit is a structured dictionary; only max-append-size bounds an append.
    public long? LimitOf(Dictionary<string, object?> headers)
    {
        foreach (var item in Response.HeaderValue(headers, "upload-limit").Split(','))
        {
            var m = MaxAppend.Match(item);
            if (m.Success && long.TryParse(m.Groups[1].Value, NumberStyles.None, CultureInfo.InvariantCulture,
                out var n) && 0 < n && n <= SdkUtility.MaxSafeInteger)
            {
                return n;
            }
        }
        return null;
    }

    public bool Signals => true;

    // Upload-Complete is a structured boolean; anything else says nothing.
    public bool? CompleteOf(Dictionary<string, object?> headers)
    {
        var text = Response.HeaderValue(headers, "upload-complete").Trim();
        return "?1" == text ? true : "?0" == text ? false : null;
    }
}
