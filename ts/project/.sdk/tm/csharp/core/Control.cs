// ProjectName SDK - per-call control block.

namespace ProjectNameSdk;

public class Control
{
    public bool? Throw;
    public Exception? Err;
    public Dictionary<string, object?>? Explain;
    public string Actor = "";
    public Dictionary<string, object?>? Paging;
    // Cancels the request: the transport and every wait end with it.
    public CancellationToken? Signal;

    public bool Cancelled => Signal?.IsCancellationRequested == true;
    // One of the point's declared response types, sent as Accept.
    public string? Accept;
}
