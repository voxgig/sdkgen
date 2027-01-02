// ProjectName SDK binary feature plugin: session-tus - upload sessions in
// tus 1.0.0, the core protocol: the client sends Tus-Resumable on every
// request, appends with Upload-Offset, and reads the offset back from the
// answer. No extension is asked for.

using System.Globalization;

using ProjectNameSdk.Util;

namespace ProjectNameSdk.Feature;

public sealed class BinarySessionTusPlugin : IBinarySessionDialect, IBinaryLinkDialect
{
    public static readonly BinarySessionTusPlugin Instance = new();

    private const string TusVersion = "1.0.0";

    private const string AppendType = "application/offset+octet-stream";

    public string Name => "session-tus";

    public string Dialect => "tus";

    public string Revision => "tus 1.0.0";

    public Dictionary<string, string> OffsetHeaders() => new() { ["tus-resumable"] = TusVersion };

    public Dictionary<string, string> AppendHeaders(long offset, long length, bool last) => new()
    {
        ["tus-resumable"] = TusVersion,
        ["upload-offset"] = offset.ToString(CultureInfo.InvariantCulture),
        ["content-type"] = AppendType,
    };

    public (long? Value, bool Fits) OffsetOf(Dictionary<string, object?> headers) =>
        SdkUtility.HeaderInteger(headers, "upload-offset");

    public (long? Value, bool Fits) SizeOf(Dictionary<string, object?> headers) =>
        SdkUtility.HeaderInteger(headers, "upload-length");

    public long? LimitOf(Dictionary<string, object?> headers) => null;

    public bool Signals => false;

    public bool? CompleteOf(Dictionary<string, object?> headers) => null;

    BinaryAsked IBinaryLinkDialect.Offset(long? size) => new("HEAD", OffsetHeaders());

    BinaryAsked IBinaryLinkDialect.Append(long offset, long length, long? size, bool last) =>
        new("PATCH", AppendHeaders(offset, length, last));

    BinaryAsked IBinaryLinkDialect.Abandon() => new("DELETE", OffsetHeaders());

    BinaryTold IBinaryLinkDialect.Told(BinaryAnswer answer) => new(OffsetOf(answer.Headers), SizeOf(answer.Headers));

    FarAsked ISessionFar.Asked(string method, Dictionary<string, string> headers) => "PATCH" == method
        ? new("append", OffsetOf(SdkUtility.HeaderMap(headers)!).Value ?? -1) : new("HEAD" == method ? "offset" : "abandon");

    FarAnswer ISessionFar.Answer(FarHeld held)
    {
        var headers = new Dictionary<string, object?> { ["tus-resumable"] = TusVersion };
        if ("abandon" != held.Phase)
        {
            headers["upload-offset"] = held.Offset.ToString(CultureInfo.InvariantCulture);
        }
        var asked = "offset" == held.Phase;
        if (asked && held.Size is { } size)
        {
            headers["upload-length"] = size.ToString(CultureInfo.InvariantCulture);
        }
        return new FarAnswer(asked ? 200 : 204, headers);
    }
}
