// ProjectName SDK - the mock of test mode as the binary feature's plugins see
// it, and the far ends that they play in it. The mock itself knows no dialect.

namespace ProjectNameSdk;

internal interface IBinaryMock
{
    // The records of an entity by id, which a far end may change.
    Dictionary<string, object?> Records(string entity);

    // The parts of each upload, by a key of the far end's own: null once it has ended.
    Dictionary<string, List<Dictionary<string, object?>?>?> Parts { get; }

    Dictionary<string, object?> Respond(Context ctx, int status, object? data, Dictionary<string, object?>? extra);

    // Puts the links that a point hands out into a record, and gives those of its headers.
    Dictionary<string, object?> Linked(Context ctx, object? answer);

    // The file that a write carries, or null where its form has none of that field.
    SentFile? Sent(Dictionary<string, object?> fetchdef, byte[] body, string? field);

    // Makes bytes the file of a slot.
    void Store(string entity, object? id, string slot, byte[] data);
}

internal sealed record SentFile(byte[] Data, string Type, string Etag);

// The far end of an upload session at a link.
internal interface ISessionFar
{
    // Whether the dialect says completion itself.
    bool Signals { get; }

    FarAsked? Asked(string method, Dictionary<string, string> headers);

    FarAnswer Answer(FarHeld held);
}

// What a request asks: a phase is `offset`, `append` or `abandon`.
internal sealed record FarAsked(string Phase, long Offset = 0);

// A session as it stands when its far end answers. `Record` is what one that is
// complete answers with.
internal sealed record FarHeld(string Phase, long Offset, long? Size, bool Complete, string? Expires, object? Record);

internal sealed record FarAnswer(int Status, Dictionary<string, object?>? Headers = null, object? Json = null);

// The far end of uploads in parts.
internal interface IPartsFar
{
    // Null where the call is none of an upload's.
    PartsTold? Answer(IBinaryMock mock, Context ctx, Dictionary<string, object?> fetchdef, byte[]? body);

    // A create made a record.
    void Opened(IBinaryMock mock, Context ctx, Dictionary<string, object?> record);

    // The headers that answer the bytes of a part at its link: null where they are of none.
    Dictionary<string, object?>? Takes(IBinaryMock mock, Context ctx, SentFile sent);
}

// An answer. Null in it asks for the request's body first.
internal sealed record PartsTold(Dictionary<string, object?>? Answer);
