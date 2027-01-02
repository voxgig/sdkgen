// The far end of uploads in parts, as the mock of test mode stands for it.

using Voxgig.Struct;

using ProjectNameSdk.Util;

using static ProjectNameSdk.Feature.PartsFacts;

namespace ProjectNameSdk.Feature;

internal sealed class PartsFar : IPartsFar
{
    internal static readonly PartsFar Instance = new();

    // How large the parts are of an upload whose create says nothing of it.
    private const long PartSize = 8388608;

    // What the way says of its call, with what the mock has of the upload. A part has no
    // bytes while only its link has been asked for.
    private sealed record Upload(HeardOf Of, string At, Dictionary<string, object?> Record,
        Dictionary<string, object?> Session, List<Dictionary<string, object?>?> Parts)
    {
        public Dictionary<string, object?> Op(string role) => Map(Session.GetValueOrDefault(role));

        public object? Told => Of.Index < Parts.Count ? Parts[Of.Index]?.GetValueOrDefault("record") : null;

        public void Put(Dictionary<string, object?> part)
        {
            while (Parts.Count <= Of.Index)
            {
                Parts.Add(null);
            }
            Parts[Of.Index] = part;
        }

        public List<Dictionary<string, object?>> There() => Parts.Where((_, index) => index < Of.Count)
            .OfType<Dictionary<string, object?>>().Where(part => part.ContainsKey("data")).ToList();
    }

    private static Dictionary<string, object?> Fact(Context ctx, string entity) =>
        Map(StructUtils.GetPath(ctx.Config, StructUtils.Jt("entity", entity)));

    // An entity's key: its "name" in a match, and its "field" in a record.
    private static string IdOf(Dictionary<string, object?> fact, string part) =>
        Map(fact.GetValueOrDefault("id")).GetValueOrDefault(part) as string ?? "id";

    private static string UploadKey(string entity, object? key) => entity + "\0" + SdkUtility.WireText(key);

    // None where the upload has ended, or its record is gone.
    private static Upload? UploadOf(IBinaryMock mock, Context ctx, HeardOf of)
    {
        var fact = Fact(ctx, of.Entity);
        var at = UploadKey(of.Entity, of.Key);
        var field = IdOf(fact, "field");
        var record = mock.Records(of.Entity).Values.OfType<Dictionary<string, object?>>()
            .FirstOrDefault(one => SdkUtility.WireText(of.Key) == SdkUtility.WireText(one.GetValueOrDefault(field)));
        mock.Parts.TryAdd(at, new());
        return record != null && mock.Parts[at] is { } parts
            ? new Upload(of, at, record, Map(fact.GetValueOrDefault("session")), parts) : null;
    }

    // The paths that an operation, or an entry of a list, takes its values from.
    private static List<string> PathsIn(object? texts) =>
        TextsOf(texts).Where(path => !path.Contains('{')).ToList();

    // Puts a value at each of these paths where the record has none, as the API would.
    private static void Fill(Dictionary<string, object?> record, IEnumerable<string> paths, object? value = null)
    {
        foreach (var path in paths.Where(path => !path.StartsWith(BinarySessions.Header, StringComparison.Ordinal)))
        {
            if (BinarySessions.ValueAt(path, record, null) == null)
            {
                StructUtils.SetPath(record, path, value ?? SdkUtility.WireText(record.GetValueOrDefault("id")) + "-" + path);
            }
        }
    }

    // The record of another entity that an upload's own names, else the first there is.
    private static Dictionary<string, object?>? Beside(IBinaryMock mock, string entity, Dictionary<string, object?> record)
    {
        var all = mock.Records(entity);
        return (all.GetValueOrDefault(SdkUtility.WireText(record.GetValueOrDefault(entity + "_id"))) ??
            all.OrderBy(one => one.Key, StringComparer.Ordinal).FirstOrDefault().Value) as Dictionary<string, object?>;
    }

    // Answers a call of the way's. Any other is the mock's to answer.
    public PartsTold? Answer(IBinaryMock mock, Context ctx, Dictionary<string, object?> fetchdef, byte[]? body)
    {
        if (ctx.Ctrl.Heard?.Of is not { } of)
        {
            Ended(mock, ctx);
            return null;
        }
        if (UploadOf(mock, ctx, of) is not { } upload)
        {
            return new(mock.Respond(ctx, 404, null, new() { ["statusText"] = "Not found" }));
        }
        return of.Role switch
        {
            "part" => Part(mock, ctx, upload, fetchdef, body),
            "complete" => new(Complete(mock, ctx, upload)),
            "held" => new(mock.Respond(ctx, 200, upload.There().Select(part => part["record"]).ToList(), null)),
            _ => null,
        };
    }

    // The call with which the model gives an upload up is the caller's own.
    private static void Ended(IBinaryMock mock, Context ctx)
    {
        var fact = Fact(ctx, ctx.Op!.Entity);
        var abort = Map(Map(fact.GetValueOrDefault("session")).GetValueOrDefault("abort"));
        if (ctx.Op.Name.Equals(abort.GetValueOrDefault("op")) && abort.GetValueOrDefault("entity") == null &&
            ActionOf(ctx.Point) == abort.GetValueOrDefault("action") as string)
        {
            mock.Parts[UploadKey(ctx.Op.Entity, SdkUtility.ParamValue(ctx, ctx.Point, IdOf(fact, "name")))] = null;
        }
    }

    // An upload begins with its record, which has what its operations take from it.
    public void Opened(IBinaryMock mock, Context ctx, Dictionary<string, object?> record)
    {
        var fact = Fact(ctx, ctx.Op!.Entity);
        var session = Map(fact.GetValueOrDefault("session"));
        if (!BinarySessions.PartsDialect.Equals(session.GetValueOrDefault("dialect")) || ActionOf(ctx.Point) != null)
        {
            return;
        }
        mock.Parts.Remove(UploadKey(ctx.Op.Entity, record.GetValueOrDefault(IdOf(fact, "field"))));
        foreach (var role in Roles)
        {
            Fill(record, PathsIn(Map(session.GetValueOrDefault(role)).GetValueOrDefault("fields")));
        }
        var size = Map(session.GetValueOrDefault("size"));
        Fill(record, PathsIn(size.GetValueOrDefault("part")),
            Math.Min(Counted(size.GetValueOrDefault("max")) ?? PartSize, PartSize));
    }

    private static PartsTold Part(IBinaryMock mock, Context ctx, Upload upload, Dictionary<string, object?> fetchdef,
        byte[]? body)
    {
        var stated = upload.Op("part");
        var bytes = Map(stated.GetValueOrDefault("bytes"));
        var link = "link".Equals(bytes.GetValueOrDefault("kind"));
        if (!link && body == null)
        {
            return new(null);
        }
        var number = (Counted(stated.GetValueOrDefault("first")) ?? 1) + upload.Of.Index;
        var complete = upload.Op("complete");
        var told = 0 == complete.Count && stated.GetValueOrDefault("entity") == null
            ? Map(StructUtils.Clone(upload.Record))
            : new() { ["id"] = SdkUtility.WireText(upload.Record.GetValueOrDefault("id")) + "-" + number };
        Fill(told, PathsIn(complete.GetValueOrDefault("item")));
        upload.Put(new() { ["record"] = Merged(new() { ["number"] = number }, told) });
        var headers = link ? mock.Linked(ctx, told)
            : Keep(mock, upload, mock.Sent(fetchdef, body!, bytes.GetValueOrDefault("field") as string));
        return new(mock.Respond(ctx, 200, told, new() { ["headers"] = headers }));
    }

    // Takes the bytes of a part at its link. Null where they are of no part.
    public Dictionary<string, object?>? Takes(IBinaryMock mock, Context ctx, SentFile sent) =>
        ctx.Ctrl.Heard?.Of is not { } of ? null
            : UploadOf(mock, ctx, of) is { } upload ? Keep(mock, upload, sent) : new();

    // The last part ends an upload that no operation completes.
    private static Dictionary<string, object?> Keep(IBinaryMock mock, Upload upload, SentFile? sent)
    {
        var headers = PathsIn(upload.Op("complete").GetValueOrDefault("item"))
            .Where(path => path.StartsWith(BinarySessions.Header, StringComparison.Ordinal))
            .ToDictionary(path => path.Substring(BinarySessions.Header.Length).ToLowerInvariant(), _ => (object?)sent?.Etag);
        upload.Put(new()
        {
            ["data"] = sent?.Data ?? Array.Empty<byte>(), ["record"] = Merged(Map(upload.Told), headers),
        });
        if (0 == upload.Op("complete").Count && upload.Of.Index + 1 == upload.Of.Count &&
            upload.Of.Count == upload.There().Count)
        {
            Join(mock, upload);
            mock.Parts.Remove(upload.At);
        }
        return headers;
    }

    private static Dictionary<string, object?> Complete(IBinaryMock mock, Context ctx, Upload upload)
    {
        var entity = upload.Op("complete").GetValueOrDefault("entity") as string;
        var (has, count) = (upload.There().Count, upload.Of.Count);
        var made = entity == null ? upload.Record : Beside(mock, entity, upload.Record);
        if (has < count || made == null)
        {
            return mock.Respond(ctx, 400, null, new()
            {
                ["statusText"] = has < count ? "The upload has " + has + " of its " + count + " parts"
                    : "The mock has no " + entity + " for the upload to go to",
            });
        }
        Join(mock, upload);
        mock.Parts[upload.At] = null;
        return mock.Respond(ctx, 200, StructUtils.Clone(made), null);
    }

    private static void Join(IBinaryMock mock, Upload upload)
    {
        var slot = upload.Op("slot");
        var entity = slot.GetValueOrDefault("entity") as string ?? upload.Of.Entity;
        var made = entity == upload.Of.Entity ? upload.Record : Beside(mock, entity, upload.Record);
        if (0 < slot.Count && made != null)
        {
            mock.Store(entity, made.GetValueOrDefault("id"), slot.GetValueOrDefault("action") as string ?? "",
                upload.There().SelectMany(part => (byte[])part["data"]!).ToArray());
        }
    }
}
