// ProjectName SDK codec: handle - an entity's named bytes.

namespace ProjectNameSdk;

// A slot the entity component derived from the model: the action whose
// points move its bytes ("" for the entity's own), and the operations that
// read and write them.
public sealed record ProjectNameBinarySlot(string Action, string? Read, string? Write);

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

    // Sends a source as the slot's body; resolves to the entity.
    public E Put(object? source, Dictionary<string, object?>? opts = null,
        Dictionary<string, object?>? ctrl = null)
    {
        var call = Call("write");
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

    // The resume token of this slot's last download kept partial, if any.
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
        return Feature() ?? throw Inactive(what);
    }

    private BinaryCall Call(string way)
    {
        var def = Direction(way);
        var op = ("read" == way ? def.Read : def.Write)!;
        return new BinaryCall(_entity, _ctx, _slot, way, Select(def), (args, ctrl) => Run(op, args, ctrl));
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

    private static Dictionary<string, object?> Select(ProjectNameBinarySlot def)
    {
        return "" == def.Action
            ? new Dictionary<string, object?>()
            : new Dictionary<string, object?> { ["$action"] = def.Action };
    }

    private ProjectNameBinarySlot Known()
    {
        return _def ?? throw _ctx.MakeError("binary_slot_unknown", "Entity \"" + _entity.GetName() +
            "\" has no binary slot \"" + _slot + "\".");
    }

    private ProjectNameBinarySlot Direction(string way)
    {
        var def = Known();
        if (("read" == way ? def.Read : def.Write) == null)
        {
            throw _ctx.MakeError("binary_slot_direction", "The binary slot \"" + _slot +
                "\" of entity \"" + _entity.GetName() + "\" cannot be " +
                ("read" == way ? "read" : "written") + ".");
        }
        return def;
    }

    private ProjectNameError Inactive(string what)
    {
        return _ctx.MakeError("binary_feature_inactive", "The binary slot \"" + _slot +
            "\" of entity \"" + _entity.GetName() + "\" cannot " +
            ("a range" == what ? "read a range" : what) +
            " without the binary feature; in core it answers Bytes() and Put().");
    }
}
