// ProjectName SDK binary feature plugin: session-tus - upload sessions in
// tus 1.0.0, the core protocol: the client sends Tus-Resumable on every
// request, appends with Upload-Offset, and reads the offset back from the
// answer. No extension is asked for.

using ProjectNameSdk.Util;

namespace ProjectNameSdk.Feature;

public sealed class BinarySessionTusPlugin : IBinarySessionDialect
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
        ["upload-offset"] = offset.ToString(System.Globalization.CultureInfo.InvariantCulture),
        ["content-type"] = AppendType,
    };

    public (long? Value, bool Fits) OffsetOf(Dictionary<string, object?> headers) =>
        SdkUtility.HeaderInteger(headers, "upload-offset");

    public (long? Value, bool Fits) SizeOf(Dictionary<string, object?> headers) =>
        SdkUtility.HeaderInteger(headers, "upload-length");

    public long? LimitOf(Dictionary<string, object?> headers) => null;

    public bool Signals => false;

    public bool? CompleteOf(Dictionary<string, object?> headers) => null;
}
