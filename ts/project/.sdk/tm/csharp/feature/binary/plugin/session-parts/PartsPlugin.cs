// ProjectName SDK binary feature plugin: session-parts - an entity whose upload
// goes in parts. Each append is one part, run as an operation of its own, and the
// last is followed by the operation that completes the file.

using System.Globalization;
using System.Runtime.ExceptionServices;
using System.Text.RegularExpressions;

using Voxgig.Struct;

using ProjectNameSdk.Util;

using static ProjectNameSdk.Feature.PartsFacts;

namespace ProjectNameSdk.Feature;

internal sealed class BinarySessionPartsPlugin : IBinaryPartsPlugin
{
    public static readonly BinarySessionPartsPlugin Instance = new();

    public IPartsFar Far => PartsFar.Instance;

    public IBinarySessionWay Way(BinarySending to) => new PartsWay(to);

    // An upload begins with a create, or goes on with the record that a load finds, and
    // its other operations take what either was given, but for the key of that call.
    public BinarySessionState Found(Context ctx, BinarySessionState state)
    {
        var op = ctx.Op?.Name;
        if (op is not ("create" or "load") || ActionOf(ctx.Point) != null)
        {
            return state;
        }
        var upload = new PartsUpload((ProjectNameEntityBase)ctx.Entity!);
        var key = SdkUtility.Plain(StructUtils.GetProp(ctx.Result?.Resdata, upload.Field));
        var of = Scalar(key) ? SdkUtility.WireText(key) : null;
        var given = new Dictionary<string, object?>(ctx.Spec?.Params ?? new());
        var keys = new List<string>();
        foreach (var kind in new[] { "query", "header", "cookie" })
        {
            foreach (var arg in SdkUtility.CallArgs(ctx, kind))
            {
                given[arg.Name] = arg.Val;
                if (arg.Wire.Equals(BinarySessions.KeyHeader(ctx), StringComparison.OrdinalIgnoreCase))
                {
                    keys.Add(arg.Name);
                }
            }
        }
        given = Kept(given, (name, value) => Scalar(value) && !keys.Contains(name));
        var next = new BinarySessionState { Of = of, Given = given };
        if ("create" == op)
        {
            // A match from before this create would name another record.
            if (of != null && StructUtils.GetProp(upload.Held.HeldMatch(), upload.Name) != null)
            {
                upload.Held.Hold(upload.Held.HeldData(),
                    Merged(Map(upload.Held.HeldMatch()), new() { [upload.Name] = key }));
            }
            next.Sent = new Dictionary<string, object?>();
            foreach (var name in upload.Operations().SelectMany(one => one.Args).Where(name => !keys.Contains(name)))
            {
                next.Sent[name] = SdkUtility.Plain(StructUtils.GetProp(ctx.Reqdata, name));
            }
            next.Sent = Kept(next.Sent, (_, value) => value != null);
            return next;
        }
        if (of != null && state.Of != null && of != state.Of)
        {
            return next;
        }
        state.Of ??= of;
        state.Given = Merged(state.Given ?? new(), given);
        return state;
    }

    // The count of an upload is that of one record: an entity that stands for another
    // begins afresh.
    public BinarySessionState Counted(ProjectNameEntityBase entity, BinarySessionState state)
    {
        var of = new PartsUpload(entity).Key() is { } key ? SdkUtility.WireText(key) : null;
        if (of != null && state.Of != null && of != state.Of)
        {
            return new BinarySessionState { Of = of };
        }
        state.Of ??= of;
        return state;
    }

    // What another client needs to go on: all that the operations take from this entity.
    public (Dictionary<string, object?> Token, object? Key) Token(ProjectNameEntityBase entity,
        BinarySessionState state)
    {
        var upload = new PartsUpload(entity);
        var ops = upload.Operations();
        var key = upload.Key();
        var match = new Dictionary<string, object?>();
        foreach (var op in ops)
        {
            op.Args.ForEach(name => match[name] = upload.Arg(state, op, name));
        }
        RecordPaths(ops).ForEach(path => match[path] = upload.Value(path));
        match[upload.Name] = key;
        match = Merged(match, Map(entity.Match())).ToDictionary(kv => kv.Key, kv => SdkUtility.Plain(kv.Value));

        var size = state.Size ?? (upload.Size("total") is string total ? PartsFacts.Counted(upload.Value(total)) : null);
        lock (state)
        {
            return (Kept(new()
            {
                ["match"] = Kept(match, (_, value) => Scalar(value)),
                ["offset"] = state.Offset ?? 0L,
                ["size"] = size,
                ["sha256"] = state.Sha256,
                ["part"] = state.Part ?? upload.Fixed(),
                ["parts"] = StructUtils.Clone(state.Parts),
            }, (_, value) => value != null), key);
        }
    }

    // The entity that a token stands for. Its match takes what found the upload alone, so
    // that a value of the record fills no argument that happens to have its name.
    public (ProjectNameEntityBase Next, BinarySessionState State, object? Key) Resume(ProjectNameEntityBase entity,
        Dictionary<string, object?> token, Func<string, ProjectNameError> invalid)
    {
        var upload = new PartsUpload(entity);
        var offset = BinarySessions.WholeOf(token.GetValueOrDefault("offset")) ?? 0;
        var size = BinarySessions.WholeOf(token.GetValueOrDefault("size"));
        var part = BinarySessions.WholeOf(token.GetValueOrDefault("part"));
        var held = token.GetValueOrDefault("parts");
        var parts = held as List<object?>;
        if (token.GetValueOrDefault("part") != null && part is null or < 1)
        {
            throw invalid("holds a size of its parts that is no whole number above 0");
        }
        if (part == null ? 0 < offset : 0 != offset % part && offset != size)
        {
            throw invalid("holds an offset that no part ends at");
        }
        if (held != null && (parts == null || parts.Contains(null)))
        {
            throw invalid("holds parts that are no list of what each was answered");
        }
        var sent = part == null ? 0 : CeilDiv(offset, part.Value);
        if (parts == null ? 0 < sent && upload.Completion("list") != null
            : sent != parts.Count && !(0 == size && part != null && 1 == parts.Count))
        {
            throw invalid("holds another number of parts than its offset says");
        }

        var ops = upload.Operations();
        var recorded = RecordPaths(ops)
            .Concat(ops.SelectMany(op => op.Args.Where(name => 0 == upload.Named(op, name).Count))).ToList();
        var match = Map(token.GetValueOrDefault("match"));
        var next = (ProjectNameEntityBase)entity.Make();
        next.Data(new Dictionary<string, object?>(match));
        next.Match(Kept(match, (name, _) => name == upload.Name || !recorded.Contains(name)));
        var state = new BinarySessionState
        {
            Offset = offset,
            Size = size,
            Sha256 = token.GetValueOrDefault("sha256") as string,
            Part = part,
            Parts = parts,
            Resumed = true,
        };
        return (next, Counted(next, state), new PartsUpload(next).Key());
    }
}

// One operation of a session, as the generated config resolves it.
internal sealed record PartsOp(string Role, string? Entity, string Op, string? Action, List<string> Args,
    Dictionary<string, object?> Fields, List<string> Text)
{
    public Dictionary<string, object?> Select => Action == null ? new() : new() { ["$action"] = Action };
}

// What the braces stand for: of one part, or of the whole file.
internal sealed record PartsValues(Dictionary<string, object?> Plain, Dictionary<string, IBinaryChecksum> Sums)
{
    public object? Filled(string text)
    {
        var lone = Lone.Match(text);
        return lone.Success ? Plain.GetValueOrDefault(lone.Groups[1].Value)
            : Braces.Replace(text, found => Hashes.Contains(found.Groups[1].Value)
                ? Sums[found.Groups[1].Value].Digest(found.Groups[2].Success)
                : SdkUtility.WireText(Plain.GetValueOrDefault(found.Groups[1].Value)));
    }
}

// What a model says of an upload in parts, and how its values are read.
internal static class PartsFacts
{
    // The values that the model names in braces. One alone is sent as the number it is.
    internal static readonly Regex Braces = new("\\{([A-Za-z0-9_]+)(:hex)?\\}");
    internal static readonly Regex Lone = new("^\\{(number|offset|size)\\}\\z");

    internal static readonly string[] Hashes = { "md5", "sha1", "sha256", "sha512" };

    // What an operation is to the upload.
    internal static readonly string[] Roles = { "part", "complete", "abort", "held" };

    private static readonly Regex Digits = new("^[0-9]{1,18}\\z");

    private static readonly Regex Quoted = new("^\"(.*)\"\\z");

    // The answers after which the same request can succeed, beside a 5xx and none.
    private static readonly int[] Again = { 408, 425, 429 };

    internal static bool Scalar(object? value) => value is IConvertible;

    internal static Dictionary<string, object?> Map(object? value) =>
        value as Dictionary<string, object?> ?? new Dictionary<string, object?>();

    internal static List<object?> Items(object? value) => value as List<object?> ?? new List<object?>();

    internal static Dictionary<string, object?> Merged(Dictionary<string, object?> first,
        Dictionary<string, object?> then)
    {
        var merged = new Dictionary<string, object?>(first);
        foreach (var (name, value) in then)
        {
            merged[name] = value;
        }
        return merged;
    }

    internal static Dictionary<string, object?> Kept(Dictionary<string, object?> from,
        Func<string, object?, bool> keeps) =>
        from.Where(kv => keeps(kv.Key, kv.Value)).ToDictionary(kv => kv.Key, kv => kv.Value);

    internal static string? ActionOf(object? point) =>
        StructUtils.GetPath(point, StructUtils.Jt("select", "$action")) as string;

    internal static long? Counted(object? value) => BinarySessions.WholeOf(value is not string text ? value
        : Digits.IsMatch(text) ? long.Parse(text, CultureInfo.InvariantCulture) : null);

    internal static long CeilDiv(long value, long by) => value / by + (0 == value % by ? 0 : 1);

    internal static bool Braced(string text) => Braces.IsMatch(text);

    internal static List<string> HashesIn(IEnumerable<string> texts)
    {
        var names = texts.SelectMany(text => Braces.Matches(text)).Select(found => found.Groups[1].Value).ToList();
        return Hashes.Where(names.Contains).ToList();
    }

    internal static List<string> TextsOf(object? item) =>
        (item is string ? new List<object?> { item } : item is List<object?> list ? list : Map(item).Values.ToList())
            .OfType<string>().ToList();

    // The paths of the values that operations take from the session's record.
    internal static List<string> RecordPaths(IEnumerable<PartsOp> ops) =>
        ops.SelectMany(op => TextsOf(op.Fields)).Where(path => !Braced(path)).ToList();

    internal static int StatusOf(Exception err) => err is ProjectNameError sdk ? sdk.Status : -1;

    // Whether another request can be answered otherwise: none answered this one, or
    // its answer says so.
    internal static bool Passing(Exception err)
    {
        var status = StatusOf(err);
        return Again.Contains(status) || 500 <= status || (status < 300 && !BinarySessions.Refusal(err));
    }

    // A value as it is compared: an entity tag without its quotes or its mark as weak.
    private static string Compared(object? value)
    {
        var text = SdkUtility.WireText(value);
        return Quoted.Replace(text.StartsWith("W/", StringComparison.Ordinal) ? text.Substring(2) : text, "$1");
    }

    private static IEnumerable<string> ValuesIn(object? record) =>
        (record is List<object?> list ? list : Map(record).Values.ToList()).SelectMany(value =>
            (value is Dictionary<string, object?> ? ValuesIn(value) : Array.Empty<string>()).Prepend(Compared(value)));

    // Whether a record of the API's own list is of the part that an entry names.
    internal static bool Lists(object? record, object? entry)
    {
        var values = ValuesIn(record).ToHashSet();
        return entry is not Dictionary<string, object?> named ? values.Contains(Compared(entry))
            : named.Where(one => one.Value != null).All(one => StructUtils.GetProp(record, one.Key) is { } stated
                ? Compared(stated) == Compared(one.Value) : values.Contains(Compared(one.Value)));
    }
}

// An entity as the upload's operations see it.
internal sealed class PartsUpload
{
    private static readonly string[] Arguments = { "params", "query", "header", "cookie" };

    private readonly ProjectNameEntityBase _entity;
    private readonly Dictionary<string, object?>? _config;

    // What the model says of the upload.
    public readonly Dictionary<string, object?> Session;

    // The name of the record's key in a match, and in the record.
    public readonly string Name;
    public readonly string Field;

    public PartsUpload(ProjectNameEntityBase entity)
    {
        _entity = entity;
        _config = entity.SessionContext().Config;
        var fact = StructUtils.GetPath(_config, StructUtils.Jt("entity", entity.GetName()));
        Session = Map(StructUtils.GetProp(fact, "session"));
        var id = StructUtils.GetProp(fact, "id");
        Name = StructUtils.GetProp(id, "name") is string { Length: > 0 } name ? name : "id";
        Field = StructUtils.GetProp(id, "field") is string { Length: > 0 } field ? field : Name;
    }

    // The entity's own record and match, in place of copies.
    public IEntity Held => _entity;

    public object? Completion(string name) => Map(Session.GetValueOrDefault("complete")).GetValueOrDefault(name);

    public object? Size(string name) => Map(Session.GetValueOrDefault("size")).GetValueOrDefault(name);

    // The operation that has this role in the upload, else null.
    public PartsOp? Op(string role)
    {
        var fact = Map(Session.GetValueOrDefault(role));
        return 0 == fact.Count ? null : new PartsOp(role, fact.GetValueOrDefault("entity") as string,
            (string)fact["op"]!, fact.GetValueOrDefault("action") as string, TextsOf(fact.GetValueOrDefault("args")),
            Map(fact.GetValueOrDefault("fields")), TextsOf(fact.GetValueOrDefault("text")));
    }

    private IEnumerable<Dictionary<string, object?>> PointsOf(PartsOp op) => Items(StructUtils.GetPath(_config,
        StructUtils.Jt("entity", op.Entity ?? _entity.GetName(), "op", op.Op, "points"))).Select(Map);

    // The arguments of an operation's endpoints.
    private IEnumerable<object?> ArgsOf(PartsOp op) => PointsOf(op)
        .Where(point => (op.Action ?? "") == (ActionOf(point) ?? ""))
        .SelectMany(point => Arguments.SelectMany(kind => SdkUtility.DeclaredArgs(point, kind)));

    private static bool Required(object? arg) => true.Equals(StructUtils.GetProp(arg, "reqd"));

    // The plain load of the entity, with every argument of it or those that it requires.
    public PartsOp Load(bool all)
    {
        var load = new PartsOp("load", null, "load", null, new(), new(), new());
        return load with
        {
            Args = ArgsOf(load).Where(arg => all || Required(arg))
                .Select(arg => (string)StructUtils.GetProp(arg, "name")!).ToList(),
        };
    }

    // The operations of an upload, and the plain load of its entity with what that requires.
    public List<PartsOp> Operations() => Roles.Select(Op).OfType<PartsOp>()
        .Append(Load(false)).ToList();

    // The key of the record that an entity stands for, which its match names first.
    public object? Key() => new[] { (Held.HeldMatch(), Name), (Held.HeldData(), Field) }
        .Select(at => SdkUtility.Plain(StructUtils.GetProp(at.Item1, at.Item2))).FirstOrDefault(Scalar);

    // The record that an entity holds, unless its match names another.
    private object? Record()
    {
        var record = Held.HeldData();
        var key = StructUtils.GetProp(record, Field);
        return !Scalar(key) || SdkUtility.WireText(key) == SdkUtility.WireText(Key()) ? record : null;
    }

    // The value at a path of the session's record, from the entity or else from what a
    // load told. A token holds each under the whole of its path.
    public object? Value(string path, object? told = null) =>
        (path == Field ? Key() : null) ?? new[] { Record(), told }
            .Select(from => StructUtils.GetProp(from, path) ?? BinarySessions.ValueAt(path, from, null))
            .FirstOrDefault(value => value != null);

    // The size of each part that the API fixes, by a number or in the session's record.
    public long? Fixed(object? told = null)
    {
        var size = Counted(Size("part") is string path ? Value(path, told) : Size("part"));
        return size is null or < 1 ? null : size;
    }

    // Whether a call must give an argument, for each endpoint that takes one of that name.
    public List<bool> Named(PartsOp op, string name) =>
        ArgsOf(op).Where(arg => name.Equals(StructUtils.GetProp(arg, "name"))).Select(Required).ToList();

    // What the caller gave for an argument that the session leaves open. One that the
    // operation requires can also stand in the record, or in what opened the upload.
    public object? Arg(BinarySessionState state, PartsOp op, string name)
    {
        if (name == Name)
        {
            return Key();
        }
        var given = StructUtils.GetProp(Held.HeldMatch(), name) ?? state.Given?.GetValueOrDefault(name);
        var required = Named(op, name);
        return given != null || (0 < required.Count && !required.Contains(true)) ? given
            : StructUtils.GetProp(Record(), name) ?? state.Sent?.GetValueOrDefault(name);
    }

    // A record without its link, which is a secret that no receipt holds.
    public object? Unlinked(PartsOp op, object? record)
    {
        var bare = StructUtils.Clone(record);
        foreach (var fact in PointsOf(op).SelectMany(point => Items(point.GetValueOrDefault("links"))))
        {
            var paths = TextsOf(StructUtils.GetProp(fact, "headers")).Concat(
                new[] { "url", "expires", "method", "fields", "digest" }
                    .Select(name => StructUtils.GetProp(fact, name)).OfType<string>());
            foreach (var path in paths)
            {
                var cut = path.LastIndexOf('.');
                Map(cut < 0 ? bare : StructUtils.GetPath(bare, path.Substring(0, cut))).Remove(path.Substring(cut + 1));
            }
        }
        return bare;
    }

    // An instance that runs an operation in the entity's place.
    public ProjectNameEntityBase Instance(PartsOp op) => op.Entity == null ? BinarySessions.CopyOf(_entity)
        : ((IBinarySession)_entity).SessionEntity(op.Entity) ?? throw Helpers.UnsupportedOp(op.Op, op.Entity);
}

// The third way of the loop: it counts for itself, and no request asks the API for it.
internal sealed class PartsWay : IBinarySessionWay
{
    private const long MaxBuffer = 16777216;

    // The refusals of a completion that no list of parts explains.
    private static readonly int[] Unexplained = { 401, 403, 404, 410 };

    private static readonly string[] Writes = { "create", "update", "patch" };

    private readonly BinarySending _to;
    private readonly BinarySessionState _state;
    private readonly PartsUpload _upload;
    private readonly PartsOp _part;
    private readonly PartsOp? _complete;
    private readonly Dictionary<string, object?> _bytes;
    private readonly long _first;
    private readonly long _most;
    private long _size;

    // The session's record as a load told it, for what the entity does not hold.
    private object? _record;
    private bool _ready;

    // The hashes of the whole file, once the first append has begun them.
    private Dictionary<string, IBinaryChecksum>? _sums;
    private Heard _heard = new();
    private int _failures;
    private bool _emptied;
    private ProjectNameEntityBase? _last;

    // The parts that the API does not hold, and those of them that are still to go again.
    private List<int> _lacked = new();
    private readonly Queue<int> _owed = new();

    public PartsWay(BinarySending to)
    {
        _to = to;
        _state = to.State;
        _upload = new PartsUpload(to.Entity);
        _part = _upload.Op("part")!;
        _complete = _upload.Op("complete");
        var stated = Map(_upload.Session.GetValueOrDefault("part"));
        _bytes = Map(stated.GetValueOrDefault("bytes"));
        _first = Counted(stated.GetValueOrDefault("first")) ?? 1;
        // What one array can hold, whatever the option says.
        _most = Math.Min(Array.MaxLength,
            SdkUtility.NumericOption(SdkOption.Option(Ctx, SdkOption.OPTION["limit.buffer"]), MaxBuffer));
    }

    public Context Ctx => _to.Entity.SessionContext();

    public string Call => "Send()";

    public bool Signals => true;

    private long Held => _state.Offset ?? 0;

    private bool Linked => "link".Equals(_bytes.GetValueOrDefault("kind"));

    // The size of the parts that an upload has begun with, which the rest of it keeps.
    private long? Begun => _state.Resumed || 0 < _state.Offset ? _state.Part : null;

    public BinaryRead Offset()
    {
        if (!_ready)
        {
            Plugins();
            var paths = RecordPaths(new[] { _part, _complete }.OfType<PartsOp>());
            if (Begun == null)
            {
                paths.AddRange(TextsOf(_upload.Size("part")));
            }
            if (_to.Source.Size == null && _state.Size == null)
            {
                paths.AddRange(TextsOf(_upload.Size("total")));
            }
            Reach(paths);
            _ready = true;
        }
        var total = _upload.Size("total") is string path ? _upload.Value(path, _record) : null;
        return new BinaryRead(Held, Counted(total), Own: true);
    }

    // The size of each part but the last: the token's, the one that the API fixes, or
    // one that its limits allow.
    public long? Cut(long size, long chunk)
    {
        var part = Begun ?? _upload.Fixed(_record) ?? Chosen(size, chunk);
        if (_most < Math.Min(part, size - Held) && !_to.Source.Replayable)
        {
            throw Ctx.MakeError("binary_source_refused", "A stream is sent in parts that " +
                SdkOption.Path("limit.buffer") + " (" + _most + " bytes) can hold, and each of this upload has " +
                part + ": raise it, or give a source that can be read again (bytes or a file).");
        }
        if (0 == size && StatedOfPart().Any(text => text.Contains("{range}")))
        {
            throw Ctx.MakeError("binary_source_refused", "This upload states the range of each part, and an " +
                "empty file has none.");
        }
        _size = size;
        _state.Part = part;
        return part;
    }

    public BinarySaid Append(SourceCursor cursor, long offset, long length, bool last)
    {
        _heard = new Heard();
        try
        {
            Sum(cursor, offset);
            if (0 < length || (0 == _size && !_emptied && _state.Parts is null or { Count: 0 }))
            {
                Send(cursor, checked((int)(offset / _state.Part!.Value)));
            }
            else if (!cursor.Again(offset))
            {
                cursor.Hold(Ctx, offset, 0);
            }
            if (last)
            {
                Finish(cursor);
            }
        }
        catch (Exception err) when (Mends(err))
        {
            _failures++;
            return new BinarySaid((null, true), null, err, Answered("retry-after"));
        }
        return new BinarySaid((offset + length, true), last);
    }

    // Whether another request can mend a failure, or the session is gone: the loop's to
    // judge. Any other ends the call, and the token stays as good as it was.
    private bool Mends(Exception err)
    {
        var link = err is ProjectNameError sdk && sdk.Code.StartsWith("binary_link_", StringComparison.Ordinal);
        return _heard.Sent && (Passing(err) || (!link && StatusOf(err) is 404 or 410));
    }

    private string Answered(string name) => Response.HeaderValue(_heard.Headers, name);

    // What the model says of one part, to its own operation and to the completion.
    private List<string> StatedOfPart() =>
        TextsOf(_part.Fields).Concat(TextsOf(_upload.Completion("item"))).ToList();

    private void Plugins()
    {
        var call = new BinaryCall(_to.Entity, Ctx, "", "write", new(), (_, _) => null);
        if (0 < HashesIn(StatedOfPart().Concat(TextsOf(_upload.Completion("fields")))).Count)
        {
            BinaryFeature.Plugin(call, _to.Feature.DigestPlugin, "digest", "An upload in parts that states a hash");
        }
        if (Linked)
        {
            BinaryFeature.Plugin(call, _to.Feature.IndirectPlugin, "indirect", "An upload whose parts go to a link");
        }
    }

    // Loads the session once where the entity lacks one of these values.
    private void Reach(List<string> paths)
    {
        if (true.Equals(_upload.Session.GetValueOrDefault("loads")) && paths.Any(path => _upload.Value(path) == null))
        {
            var load = _upload.Load(true);
            _record = ((IEntity)Ask(load, Args(load, null), Inner())).HeldData();
        }
    }

    private long Chosen(long size, long chunk)
    {
        long? Limit(string name) => Counted(_upload.Size(name));
        var max = Limit("max") ?? long.MaxValue;
        var multiple = Limit("multiple") ?? 1;
        var least = multiple * CeilDiv(Math.Max(Math.Max(Limit("min") ?? 1,
            CeilDiv(size, Limit("count") ?? long.MaxValue)), 1), multiple);
        var most = multiple * (max / multiple);
        if (least <= most)
        {
            return Math.Min(most, Math.Max(least, chunk - chunk % multiple));
        }
        if (size <= max)
        {
            return Math.Max(size, 1);
        }
        var limits = new[]
        {
            ("min", "at least ", " bytes"), ("max", "at most ", " bytes"),
            ("multiple", "a multiple of ", " bytes"), ("count", "at most ", " of them"),
        }.Where(one => Limit(one.Item1) != null).Select(one => one.Item2 + Limit(one.Item1) + one.Item3);
        throw Ctx.MakeError("binary_source_refused", "No size of a part suits a file of " + size +
            " bytes here: this upload takes parts of " + string.Join(", ", limits) + ".");
    }

    private Dictionary<string, IBinaryChecksum> Checksums(IEnumerable<string> names) =>
        names.ToDictionary(name => name, name => _to.Feature.DigestPlugin!.Checksum(name));

    // Begins the hashes of the whole file, of which another call can have sent the first parts.
    private void Sum(SourceCursor cursor, long offset)
    {
        if (_sums != null)
        {
            return;
        }
        _sums = Checksums(HashesIn(TextsOf(_upload.Completion("fields"))));
        cursor.Taps.AddRange(_sums.Values);
        if (0 < _sums.Count && 0 < offset)
        {
            Through(new SliceSource(cursor, 0, offset), Array.Empty<IBinaryChecksum>());
        }
    }

    private void Through(BinarySourceBase source, IReadOnlyCollection<IBinaryChecksum> sums)
    {
        foreach (var chunk in source.Open(Ctx))
        {
            foreach (var sum in sums)
            {
                sum.Update(chunk);
            }
        }
    }

    // Sends one part, from memory where it fits there. What it counts as it lands is
    // set at once, so that a token taken at any time is whole.
    private void Send(SourceCursor cursor, int index)
    {
        var source = _to.Source;
        var offset = index * _state.Part!.Value;
        var size = Math.Min(_state.Part.Value, _size - offset);
        var end = offset + size;
        _heard = new Heard();
        BinarySourceBase piece = size <= _most
            ? BinarySource.Bytes(cursor.Hold(Ctx, offset, size), source.Name, source.Type)
            : new SliceSource(cursor, offset, size);
        var sums = Checksums(HashesIn(StatedOfPart()));
        if (0 < sums.Count)
        {
            Through(piece, sums.Values);
        }
        var values = new PartsValues(new()
        {
            ["number"] = _first + index,
            ["offset"] = offset,
            ["size"] = size,
            ["range"] = "bytes " + offset + "-" + (end - 1) + "/" + _size,
        }, sums);
        var transfer = _to.Transfer;
        transfer["part"] = _first + index;
        transfer["count"] = Held;
        transfer["total"] = _size;
        transfer["attempt"] = 1L + _failures;
        ((Action<bool>)transfer["tick"]!)(true);

        var told = Ask(_part, Args(_part, values), Inner(), piece, index);
        var entry = _upload.Completion("list") == null ? null : Entry(values);
        var sha256 = Held < end ? cursor.Settled(Ctx, end) : null;
        lock (_state)
        {
            if (Held < end)
            {
                _state.Offset = end;
                _state.Sha256 = sha256;
            }
            if (entry != null)
            {
                var parts = new List<object?>(_state.Parts ?? new());
                while (parts.Count <= index)
                {
                    parts.Add(null);
                }
                parts[index] = entry;
                _state.Parts = parts;
            }
        }
        transfer.Remove("part");
        _last = told;
        _emptied = 0 == _size;
    }

    // What the completion will list of the part that has just been answered.
    private object Entry(PartsValues values)
    {
        var item = _upload.Completion("item");
        var record = _heard.Record;
        ProjectNameError Lacks(string what) => BinarySessions.Conflict(Ctx, "answered part " +
            values.Plain["number"] + " without " + what + ", which the completion lists");
        object At(string path) => (Braced(path) ? values.Filled(path)
            : BinarySessions.ValueAt(path, record, _heard.Headers)) ?? throw Lacks("its " + path);
        return item switch
        {
            string path => At(path),
            Dictionary<string, object?> named => named.ToDictionary(kv => kv.Key, kv => (object?)At((string)kv.Value!)),
            _ => _upload.Unlinked(_part, record) ?? throw Lacks("a record"),
        };
    }

    // What an operation is given: what found the upload, then what the model names.
    private Dictionary<string, object?> Args(PartsOp op, PartsValues? values)
    {
        var args = new Dictionary<string, object?>();
        op.Args.ForEach(name => args[name] = _upload.Arg(_state, op, name));
        foreach (var (name, stated) in op.Fields)
        {
            var text = SdkUtility.WireText(stated);
            var value = values != null && Braced(text) ? values.Filled(text) : _upload.Value(text, _record);
            args[name] = value != null && op.Text.Contains(name) ? SdkUtility.WireText(value) : value;
        }
        return Kept(args, (_, value) => value != null);
    }

    // Runs an operation of the upload on an instance of its own, which the caller's entity
    // learns nothing from: answers that instance, or the list of a list.
    private object Ask(PartsOp op, Dictionary<string, object?> args, Dictionary<string, object?> ctrl)
    {
        var told = Told(op, 0, ctrl);
        return BinarySessions.Run(told, op.Op, Merged(args, op.Select), ctrl) as List<object?> ?? (object)told;
    }

    private ProjectNameEntityBase Ask(PartsOp op, Dictionary<string, object?> args, Dictionary<string, object?> ctrl,
        BinarySourceBase piece, int index)
    {
        var told = Told(op, index, ctrl);
        var transfer = _to.Feature.NewTransfer("", "write", null, null);
        transfer["total"] = piece.Size;
        if (Linked)
        {
            _to.Feature.IndirectPlugin!.Write(_to.Feature, new BinaryCall(told, Ctx,
                _bytes.GetValueOrDefault("slot") as string ?? "", "write", op.Select,
                (given, passed) => BinarySessions.Run(told, op.Op, given, passed))
            {
                Op = op.Op,
                Filed = new Filed(Writes.Contains(op.Op) ? op.Op : "update", op.Action),
                Parts = true,
            }, piece, new() { ["args"] = args }, ctrl, transfer);
            return told;
        }
        var body = "raw".Equals(_bytes.GetValueOrDefault("kind")) ? SdkUtility.RawBody : (string)_bytes["field"]!;
        ctrl["transfer"] = transfer;
        BinarySessions.Run(told, op.Op, Merged(Merged(args, op.Select), new() { [body] = piece }), ctrl);
        return told;
    }

    // The instance for an operation of the upload, whose answer is heard.
    private ProjectNameEntityBase Told(PartsOp op, int index, Dictionary<string, object?> ctrl)
    {
        _heard = (Heard)ctrl["heard"]!;
        _heard.Of = new HeardOf(_to.Entity.GetName(), _upload.Key(), op.Role, index, Count);
        return _upload.Instance(op);
    }

    // How many parts the file has. An empty one is a part.
    private long Count => _state.Part is { } part ? Math.Max(1, CeilDiv(_size, part)) : 1;

    private Dictionary<string, object?> Inner()
    {
        var ctrl = BinarySessions.InnerCtrl(Ctx, _to.Ctrl);
        ctrl.Remove("paging");
        ctrl["throw"] = true;
        ctrl["heard"] = new Heard();
        if (_to.Ctrl?.GetValueOrDefault("explain") is { } explain)
        {
            ctrl["explain"] = explain;
        }
        return ctrl;
    }

    // The end of the upload: its completion where it has one, else its last part.
    private void Finish(SourceCursor cursor)
    {
        var told = _complete == null ? _last : null;
        while (_complete != null && told == null)
        {
            while (_owed.TryPeek(out var index))
            {
                Send(cursor, index);
                _owed.Dequeue();
            }
            try
            {
                told = Completed(_complete);
            }
            catch (Exception err)
            {
                Lack(cursor, err);
            }
        }
        if ((_complete ?? _part).Entity != null)
        {
            _state.Answer = _complete == null ? _to.Entity : told;
            return;
        }
        if (told != null)
        {
            var match = new Dictionary<string, object?>(Map(_upload.Held.HeldMatch()));
            if (_upload.Key() is { } key)
            {
                match[_upload.Name] = key;
            }
            _upload.Held.Hold(((IEntity)told).HeldData(), match);
        }
        _state.Answer = _to.Entity;
    }

    // An API that still puts the parts together says when to ask again.
    private ProjectNameEntityBase Completed(PartsOp complete)
    {
        var options = Map(_to.Feature.Options().GetValueOrDefault("session"));
        var attempts = SdkUtility.NumericOption(options.GetValueOrDefault("attempts"), BinarySessions.Attempts, 1);
        var args = Args(complete, new PartsValues(new() { ["size"] = _size }, _sums!));
        if (_upload.Completion("list") is string list)
        {
            args[list] = StructUtils.Clone(_state.Parts ?? new());
        }
        for (long asked = 1; ; asked++)
        {
            var told = (ProjectNameEntityBase)Ask(complete, args, Inner());
            var wait = 202 != _heard.Status ? -1
                : SdkUtility.RetryAfterMs(Answered("retry-after"), DateTimeOffset.UtcNow.ToUnixTimeMilliseconds());
            if (wait < 0)
            {
                return told;
            }
            if (attempts <= asked)
            {
                var err = BinarySessions.Conflict(Ctx, "holds every part, and the API still works on them: send " +
                    "again later, with the token, to ask it once more");
                err.Status = _heard.Status;
                throw err;
            }
            Pause(wait);
        }
    }

    // A call that was given up on meanwhile says so in its next request.
    private void Pause(long wait)
    {
        try
        {
            _to.Feature.Pause(Ctx, wait,
                _to.Ctrl?.GetValueOrDefault("signal") as CancellationToken? ?? CancellationToken.None);
        }
        catch (ProjectNameError)
        {
        }
    }

    // A completion that was refused goes again after the parts that the API's own list
    // lacks. Without one, or where it lacks none, the refusal stands.
    private void Lack(SourceCursor cursor, Exception refusal)
    {
        var status = StatusOf(refusal);
        if (status is < 400 or >= 500 || Passing(refusal) || Unexplained.Contains(status))
        {
            ExceptionDispatchInfo.Throw(refusal);
        }
        if (0 < _lacked.Count)
        {
            throw Incomplete(refusal, "also after they were sent again");
        }
        var heard = _heard;
        List<object?>? records = null;
        try
        {
            records = _upload.Op("held") is { } held ? Listed(held) : null;
        }
        catch (Exception err) when (!(_heard.Sent && Passing(err)))
        {
        }
        _heard = heard;
        _lacked = records == null ? _lacked : Enumerable.Range(0, checked((int)Count)).Where(index =>
            !records.Any(record => Lists(record,
                _upload.Completion("list") == null ? _first + index : _state.Parts![index]))).ToList();
        if (0 == _lacked.Count)
        {
            ExceptionDispatchInfo.Throw(refusal);
        }
        if (_lacked.Any(index => !cursor.Again(index * _state.Part!.Value)))
        {
            throw Incomplete(refusal, "and the source, a stream, cannot give them again");
        }
        _lacked.ForEach(_owed.Enqueue);
    }

    // The API's own list of the parts. Each page holds one at least, which bounds how
    // many are asked for.
    private List<object?> Listed(PartsOp held)
    {
        var ctrl = Inner();
        var paging = new Dictionary<string, object?>();
        ctrl["paging"] = paging;
        var args = Args(held, null);
        var records = new List<object?>();
        for (long asked = 0; asked < Count; asked++)
        {
            var page = Ask(held, args, ctrl);
            records.AddRange((page as List<object?> ?? new() { page }).Select(one => ((IEntity)one!).Data()));
            if (!true.Equals(paging.GetValueOrDefault("hasMore")))
            {
                break;
            }
        }
        return records;
    }

    private ProjectNameError Incomplete(Exception refusal, string why)
    {
        var status = StatusOf(refusal);
        return new ProjectNameError("binary_parts_incomplete", "The API does not hold these parts of the upload: " +
            string.Join(", ", _lacked.Select(index => _first + index)) + ". It refused to complete it (HTTP " + status +
            "), " + why + ".", Ctx) { Status = status, Cause = refusal };
    }
}
