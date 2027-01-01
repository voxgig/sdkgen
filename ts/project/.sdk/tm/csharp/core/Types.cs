// ProjectName SDK - core contracts.

namespace ProjectNameSdk;

// The minimal entity contract the pipeline depends on (list-wrapping in
// MakeResult, feature hooks). Concrete entity classes derive from
// ProjectNameEntityBase which implements this.
public interface IEntity
{
    string GetName();
    IEntity Make();
    object? Data(object? data = null);
    object? Match(object? match = null);

    // The record and the match as they are held, for the SDK's own use: no hook
    // runs, and nothing is copied.
    internal object? HeldData() => null;
    internal object? HeldMatch() => null;
    internal void Hold(object? data, object? match)
    {
    }

    // Every operation resolves to the entity; Remove additionally marks it.
    // The instance keeps the data it held - a caller can still read what was
    // deleted - but it is no longer a live record.
    void MarkDeleted();
    bool Deleted();
}

// Transport function: performs the HTTP (or mock) request. Returns a
// transport-shaped response map:
//   { status, statusText, headers, json: Func<object?>, body }
// Throws (typically ProjectNameError) on transport-level failure - the C#
// twin of go's (any, error) return.
public delegate object? FetcherFunc(Context ctx, string fullurl, Dictionary<string, object?> fetchdef);

// A slot of the table make-options builds. A value make-options derives has
// a slot after the options, and how to derive it from a hand-built options map.
public class OptionSlot
{
    public int Slot { get; init; }
    public Func<object?, object?>? Derive { get; init; }
}

// One option of the table: the path a caller sets it at, the earlier paths
// and form a caller is refused at, its flags, and why no scheme of the SDK
// reads it, where none does.
public sealed class OptionEntry : OptionSlot
{
    public string Path { get; init; } = "";
    public string? Home { get; init; }
    public IReadOnlyList<string> Was { get; init; } = Array.Empty<string>();
    public bool Active { get; init; }
    public bool Required { get; init; }
    public bool Secret { get; init; }
    public string? Retired { get; init; }
    public OptionEarlier? Earlier { get; init; }
    public object? Default { get; init; }
    public object? Example { get; init; }
    public string? Feature { get; init; }
    public string? Key { get; init; }
    public string? Unused { get; init; }
}

// A former form of an option, refused before validation: where, what kind, and the words.
public sealed class OptionEarlier
{
    public string At { get; init; } = "";
    public string From { get; init; } = "";
    public string Code { get; init; } = "";
    public string Text { get; init; } = "";
}
