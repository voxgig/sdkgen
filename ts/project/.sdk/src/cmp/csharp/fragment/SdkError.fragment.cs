// ProjectNameError - the SDK error type. Carries the pipeline error code,
// the originating context and cleaned result/spec snapshots.

using System.Text.Json.Serialization;

using Voxgig.Struct;

namespace ProjectNameSdk;

public class ProjectNameError : Exception
{
    public bool IsProjectNameError = true;
    public string Sdk = "ProjectName";
    public string Code;

    // Reachable for a debugger, out of every serialiser: the context holds
    // the live spec and options, and an error is what gets logged.
    [JsonIgnore]
    public Context? Ctx;

    // The HTTP status, -1 when there was no response.
    public int Status = -1;

    public object? ResultVal;
    public object? SpecVal;

    // A file transfer's lapsed limit: { kind: connect | idle, ms }.
    public Dictionary<string, object?>? Timeout;

    // A failed download's resume token, where its partial was kept: plain
    // data, never a path or bytes. Not `token`, a name the clean sweep masks.
    public Dictionary<string, object?>? Resume;

    // What failed beneath this error: an exception or a response.
    [JsonIgnore]
    public object? Cause;

    private string _message;

    public ProjectNameError(string code, string msg, Context? ctx)
        : base(msg)
    {
        Code = code;
        Ctx = ctx;
        _message = msg;
    }

    // The inner exception is one the caller's own fetcher threw, raw.
    public ProjectNameError(string code, string msg, Context? ctx, Exception? inner)
        : base(msg, inner)
    {
        Code = code;
        Ctx = ctx;
        _message = msg;
    }

    public override string Message => _message;

    // A GraphQL server says so in its errors, under any status.
    public bool NotFound => 404 == Status || "request_notfound" == Code;

    // Clean rewrites the message in place, since the error is about to be
    // thrown; Exception's own is read-only.
    internal void SetMessage(string msg)
    {
        _message = msg;
    }

    // What MakeError attached is already cleaned; the context is not part of
    // the record.
    public Dictionary<string, object?> ToRecord()
    {
        var record = new Dictionary<string, object?>
        {
            ["sdk"] = Sdk,
            ["code"] = Code,
            ["message"] = Message,
            ["status"] = Status,
            ["result"] = ResultVal,
            ["spec"] = SpecVal,
        };
        if (Resume != null)
        {
            record["resume"] = Resume;
        }
        if (Timeout != null)
        {
            record["timeout"] = Timeout;
        }
        return record;
    }

    public override string ToString()
    {
        var text = GetType().FullName + ": [" + Code + "] " + Message +
            " (status " + Status + ") spec=" + StructUtils.Jsonify(SpecVal, 0);
        var stack = StackTrace;
        return null == stack ? text : text + "\n" + stack;
    }
}
