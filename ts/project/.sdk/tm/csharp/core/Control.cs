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
