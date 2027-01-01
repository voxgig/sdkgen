// ProjectName SDK - operation result.

using Voxgig.Struct;

namespace ProjectNameSdk;

public class Result
{
    public bool Ok;
    public int Status = -1;
    public string StatusText = "";
    public Dictionary<string, object?> Headers = new();
    public object? Body;
    // The body verbatim, where the transport read it as text.
    public string? Text;
    public Exception? Err;
    public object? Resdata;
    public Dictionary<string, object?>? Resmatch;

    // Feature extensions, set only while their feature is active: pagination
    // signals (paging) and the incremental item iterator (streaming).
    public Dictionary<string, object?>? Paging;
    public bool Streaming;
    public Func<IEnumerable<object?>>? Stream;

    // Takes the place of another: whoever holds this one sees what that one holds.
    internal void Take(Result other)
    {
        Ok = other.Ok;
        Status = other.Status;
        StatusText = other.StatusText;
        Headers = other.Headers;
        Body = other.Body;
        Text = other.Text;
        Err = other.Err;
        Resdata = other.Resdata;
        Resmatch = other.Resmatch;
        Paging = other.Paging;
        Streaming = other.Streaming;
        Stream = other.Stream;
    }

    // This result, with data of its own.
    internal Result Detached()
    {
        var copy = (Result)MemberwiseClone();
        copy.Body = Helpers.Copy(Body);
        copy.Resdata = Helpers.Copy(Resdata);
        return copy;
    }

    public Result(Dictionary<string, object?>? resmap)
    {
        resmap ??= new Dictionary<string, object?>();

        if (StructUtils.GetProp(resmap, "ok") is bool b)
        {
            Ok = b;
        }

        var s = StructUtils.GetProp(resmap, "status");
        if (s != null)
        {
            Status = Helpers.ToInt(s);
        }

        if (StructUtils.GetProp(resmap, "statusText") is string st)
        {
            StatusText = st;
        }

        if (StructUtils.GetProp(resmap, "headers") is Dictionary<string, object?> hm)
        {
            Headers = hm;
        }

        Body = StructUtils.GetProp(resmap, "body");
        Text = StructUtils.GetProp(resmap, "text") as string;

        if (StructUtils.GetProp(resmap, "err") is Exception er)
        {
            Err = er;
        }

        Resdata = StructUtils.GetProp(resmap, "resdata");

        if (StructUtils.GetProp(resmap, "resmatch") is Dictionary<string, object?> rmm)
        {
            Resmatch = rmm;
        }
    }
}
