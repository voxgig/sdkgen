// ProjectName SDK - per-call control block.

namespace ProjectNameSdk;

public class Control
{
    public bool? Throw;
    public Exception? Err;
    public Dictionary<string, object?>? Explain;
    public string Actor = "";
    public Dictionary<string, object?>? Paging;
    // Set by an entity's binary handle: the slot, the direction its bytes
    // move, and the bytes a read leaves.
    public Dictionary<string, object?>? Transfer;
    // Set by an upload in parts on the calls that it makes, and told their answers.
    internal Heard? Heard;
    // Called as a binary transfer moves, at most every 100 ms and once at the end.
    public Action<Dictionary<string, object?>>? Progress;

    // Cancels the request: the transport, every wait and a binary transfer's
    // body in flight end with it.
    public CancellationToken? Signal;

    public bool Cancelled => Signal?.IsCancellationRequested == true;
    // One of the point's declared response types, sent as Accept.
    public string? Accept;
    // Headers for this call alone, over the client's headers option.
    public Dictionary<string, object?>? Headers;

    // Field for field: what a field holds is shared.
    internal Control Copy() => (Control)MemberwiseClone();
}

// What a call is to the upload in parts that makes it, which the mock of test
// mode reads, whether its request went out, and what it was answered.
internal sealed class Heard
{
    public HeardOf? Of;
    public bool Sent;
    public int Status = -1;
    public object? Record;
    public object? Headers;
}

// The upload's record, and which of how many parts the call is for.
internal sealed record HeardOf(string Entity, object? Key, string Role, int Index = 0, long Count = 0)
{
    // The key is a secret of the client's.
    public override string ToString() => "HeardOf[" + Entity + ", " + Role + "]";
}
