// ProjectName SDK codec: handle - an entity's named bytes.

using ProjectNameSdk.Util;

namespace ProjectNameSdk;

// The operation that hands out a link to a slot's bytes. `Session` names the
// kinds of upload session that the link to a write can open.
public sealed record ProjectNameBinaryLink(string Op, string Action, string[]? Session = null);

// A slot the entity component derived from the model: the action whose
// points move its bytes ("" for the entity's own), and the operations that
// read and write them.
public sealed record ProjectNameBinarySlot(string Action, string? Read, string? Write)
{
    // The most bytes that the write takes, null where the API states no limit.
    public long? Max { get; init; }

    // By direction, the operation that hands out a link to the bytes.
    public IReadOnlyDictionary<string, ProjectNameBinaryLink> Link { get; init; } =
        new Dictionary<string, ProjectNameBinaryLink>();

    internal string? Op(string way) => "read" == way ? Read : Write;
}

// Each call is one run of the entity's own operation on the slot's point. In
// core only whole, in-memory bodies move; with the binary feature active,
// every call is the feature's.
public class ProjectNameBinaryHandle<E> : IBinaryHandle where E : ProjectNameEntityBase
{
    private readonly E _entity;
    private readonly Context _ctx;
    private readonly string _slot;
    private readonly ProjectNameBinarySlot? _def;

    public ProjectNameBinaryHandle(E entity, Context ctx,
        IReadOnlyDictionary<string, ProjectNameBinarySlot> slots, string? slot = null)
    {
        _entity = entity;
        _ctx = ctx;
        _slot = slot ?? "";
        _def = slots.TryGetValue(_slot, out var def) ? def : null;
    }

    public string Name => _slot;

    // The whole body, or one range of it, within maxBuffer.
    public byte[] Bytes(Dictionary<string, object?>? opts = null, Dictionary<string, object?>? ctrl = null)
    {
        var call = Call("read");
        var feature = Feature();
        if (feature != null)
        {
            return feature.Bytes(call, opts, ctrl);
        }
        if (opts != null && opts.TryGetValue("range", out var range) && range != null)
        {
            throw Inactive("read a range");
        }
        var transfer = new Dictionary<string, object?> { ["slot"] = _slot, ["direction"] = "read" };
        call.Run(call.Select, WithTransfer(ctrl, transfer));
        return transfer.TryGetValue("bytes", out var bytes) && bytes is byte[] read ? read : Array.Empty<byte>();
    }

    // Sends a source as the slot's body, or the rest of it to the upload session
    // of the token given as `resume`; resolves to the entity.
    public E Put(object? source, Dictionary<string, object?>? opts = null,
        Dictionary<string, object?>? ctrl = null)
    {
        var call = opts?.GetValueOrDefault("resume") == null ? Call("write", source, opts) : Resumed();
        var feature = Feature();
        if (feature != null)
        {
            feature.Put(call, source, opts, ctrl);
            return _entity;
        }
        var transfer = new Dictionary<string, object?> { ["slot"] = _slot, ["direction"] = "write" };
        var reqdata = new Dictionary<string, object?>(call.Select) { ["$body"] = source };
        call.Run(reqdata, WithTransfer(ctrl, transfer));
        return _entity;
    }

    // Where the slot's bytes move, for a caller that moves them itself: a
    // capability, so a secret. The entity's record is left as it is.
    public Dictionary<string, object?> Link(string way, Dictionary<string, object?>? opts = null,
        Dictionary<string, object?>? ctrl = null)
    {
        var call = Linked(way);
        return Feature()!.Link(call, opts, ctrl);
    }

    // The body as it arrives, at constant memory. A broken body fails once:
    // only Save() resumes.
    public System.IO.Stream Stream(Dictionary<string, object?>? opts = null,
        Dictionary<string, object?>? ctrl = null)
    {
        return Feature("stream").Stream(Call("read"), opts, ctrl);
    }

    public System.IO.Stream Open(Dictionary<string, object?>? opts = null,
        Dictionary<string, object?>? ctrl = null)
    {
        return Feature("open").Stream(Call("read"), opts, ctrl);
    }

    // The body copied into a writable stream or an Action<byte[]>; resolves to the entity.
    public E Pipe(object? sink, Dictionary<string, object?>? opts = null,
        Dictionary<string, object?>? ctrl = null)
    {
        Feature("pipe").Pipe(Call("read"), sink, opts, ctrl);
        return _entity;
    }

    // The body written to the caller's path, asked again from where it broke
    // where the resume plugin is; resolves to the entity.
    public E Save(string path, Dictionary<string, object?>? opts = null,
        Dictionary<string, object?>? ctrl = null)
    {
        Feature("save").Save(Call("read"), path, opts, ctrl);
        return _entity;
    }

    // Under the server's name, once made safe; resolves to the entity.
    public E SaveInto(string dir, Dictionary<string, object?>? opts = null,
        Dictionary<string, object?>? ctrl = null)
    {
        Feature("saveInto").SaveInto(Call("read"), dir, opts, ctrl);
        return _entity;
    }

    // What the server said of the last completed transfer of this slot.
    public Dictionary<string, object?>? Info()
    {
        Known();
        return _entity.GetClient()._binary?.Info(_entity, _slot);
    }

    // What resumes this slot's last partial download or session upload: a secret.
    public Dictionary<string, object?>? Token()
    {
        Known();
        return _entity.GetClient()._binary?.Token(_entity, _slot);
    }

    IEntity IBinaryHandle.Put(object? source, Dictionary<string, object?>? opts,
        Dictionary<string, object?>? ctrl) => Put(source, opts, ctrl);

    IEntity IBinaryHandle.Pipe(object? sink, Dictionary<string, object?>? opts,
        Dictionary<string, object?>? ctrl) => Pipe(sink, opts, ctrl);

    IEntity IBinaryHandle.Save(string path, Dictionary<string, object?>? opts,
        Dictionary<string, object?>? ctrl) => Save(path, opts, ctrl);

    IEntity IBinaryHandle.SaveInto(string dir, Dictionary<string, object?>? opts,
        Dictionary<string, object?>? ctrl) => SaveInto(dir, opts, ctrl);

    private IBinaryTransfers? Feature()
    {
        return _entity.GetClient()._binary;
    }

    private IBinaryTransfers Feature(string what)
    {
        return Feature() ?? throw (_def is { Read: null } def && def.Link.ContainsKey("read")
            ? Unlinked("read") : Inactive(what));
    }

    private BinaryCall Call(string way, object? source = null, Dictionary<string, object?>? opts = null)
    {
        var def = Known();
        if (def.Link.ContainsKey(way) && (def.Op(way) == null || Over(def, source, opts)))
        {
            return Linked(way);
        }
        return Of(way, def.Op(way) ?? throw Refused(way, "."), def.Action);
    }

    private BinaryCall Resumed()
    {
        var def = Known();
        var link = def.Link.GetValueOrDefault("write");
        if (link?.Session == null && (def.Write != null || link != null))
        {
            throw _ctx.MakeError("binary_resume_invalid", "The binary slot \"" + _slot + "\" of entity \"" +
                _entity.GetName() + "\" is not written in an upload session, so no token resumes a write of it.");
        }
        return Linked("write");
    }

    // More than the direct write takes, which goes by the link where this SDK can.
    private bool Over(ProjectNameBinarySlot def, object? source, Dictionary<string, object?>? opts)
    {
        if (def.Max == null)
        {
            return false;
        }
        var size = SdkUtility.AsSource(source)?.Size ?? (def.Link.GetValueOrDefault("write")?.Session == null ? 0
            : SdkUtility.NumericOption(opts?.GetValueOrDefault("size"), 0));
        return def.Max < size && Links();
    }

    private bool Links() => Feature()?.Has("indirect") == true;

    // The call that gets the slot's link, filed as the one it stands for.
    private BinaryCall Linked(string? way)
    {
        var def = Known();
        if (way == null || !def.Link.TryGetValue(way, out var link))
        {
            throw Refused(way, " by a link.");
        }
        if (!Links())
        {
            throw Unlinked(way);
        }
        var writes = link.Op is "create" or "update" or "patch" ? link.Op : "update";
        return Of(way, link.Op, link.Action) with
        {
            Filed = new Filed(def.Op(way) ?? ("read" == way ? "load" : writes), _slot),
        };
    }

    private BinaryCall Of(string way, string op, string action)
    {
        var select = "" == action ? new Dictionary<string, object?>()
            : new Dictionary<string, object?> { ["$action"] = action };
        return new BinaryCall(_entity, _ctx, _slot, way, select, (args, ctrl) => Run(op, args, ctrl)) { Op = op };
    }

    private object? Run(string op, Dictionary<string, object?> args, Dictionary<string, object?> ctrl)
    {
        return op switch
        {
            "load" => _entity.Load(args, ctrl),
            "create" => _entity.Create(args, ctrl),
            "update" => _entity.Update(args, ctrl),
            "patch" => _entity.Patch(args, ctrl),
            _ => throw Helpers.UnsupportedOp(op, _entity.GetName()),
        };
    }

    private static Dictionary<string, object?> WithTransfer(Dictionary<string, object?>? ctrl,
        Dictionary<string, object?> transfer)
    {
        var merged = ctrl == null
            ? new Dictionary<string, object?>()
            : new Dictionary<string, object?>(ctrl);
        merged["transfer"] = transfer;
        return merged;
    }

    private ProjectNameBinarySlot Known()
    {
        return _def ?? throw _ctx.MakeError("binary_slot_unknown", "Entity \"" + _entity.GetName() +
            "\" has no binary slot \"" + _slot + "\".");
    }

    private ProjectNameError Refused(string? way, string why)
    {
        return _ctx.MakeError("binary_slot_direction", "The binary slot \"" + _slot +
            "\" of entity \"" + _entity.GetName() + "\" cannot be " +
            ("read" == way ? "read" : "written") + why);
    }

    private ProjectNameError Unlinked(string way)
    {
        return _ctx.MakeError("binary_feature_inactive", "The binary slot \"" + _slot +
            "\" of entity \"" + _entity.GetName() + "\" is " + ("read" == way ? "read" : "written") +
            " by a link: that needs the binary feature's indirect plugin, which this SDK does not have active.");
    }

    private ProjectNameError Inactive(string what)
    {
        return _ctx.MakeError("binary_feature_inactive", "The binary slot \"" + _slot +
            "\" of entity \"" + _entity.GetName() + "\" cannot " +
            ("a range" == what ? "read a range" : what) +
            " without the binary feature; in core it answers Bytes() and Put().");
    }
}
