// ProjectName SDK - operation context.

using System.Collections.Concurrent;

using ProjectNameSdk.Util;

using Voxgig.Struct;

namespace ProjectNameSdk;

public class Context
{
    public string Id = "";
    public Dictionary<string, object?> Out = new();
    public Control Ctrl;
    public Dictionary<string, object?> Meta;
    public ProjectNameSDK? Client;
    public Utility? Utility;
    public Operation? Op;
    public Dictionary<string, object?>? Point;
    public Dictionary<string, object?>? Config;
    public Dictionary<string, object?>? Entopts;
    // Read-only outside this SDK. The root context's is a copy, so a write
    // into it reaches no request.
    public Dictionary<string, object?>? Options { get; internal set; }
    // The option table make-options builds; read it through SdkOption.
    public object?[]? Optable;
    // The clean registry, beside the options rather than in them.
    public ProjectNameSdk.Util.CleanConfig? CleanCfg;
    // The links a call held when it was copied for work that may outlive it.
    internal CleanLinks? Links;
    public ConcurrentDictionary<string, Operation> Opmap;
    public Response? Response;
    public Result? Result;
    public Spec? Spec;
    public Dictionary<string, object?> Data;
    public Dictionary<string, object?> Reqdata;
    public Dictionary<string, object?> Match;
    public Dictionary<string, object?> Reqmatch;
    // The values of the point's binary fields, lifted out of Reqdata.
    public Dictionary<string, object?>? Sources;
    // A binary handle's transfer: the control's own record, counted in place.
    public Dictionary<string, object?>? Transfer;
    public IEntity? Entity;
    public Dictionary<string, object?>? Shared;

    public Context(Dictionary<string, object?>? ctxmap, Context? basectx)
    {
        Id = "C" + (Random.Shared.Next(90000000) + 10000000);

        // Client
        if (Helpers.GetCtxProp(ctxmap, "client") is ProjectNameSDK sdk)
        {
            Client = sdk;
        }
        if (Client == null && basectx != null)
        {
            Client = basectx.Client;
        }

        // Utility
        if (Helpers.GetCtxProp(ctxmap, "utility") is Utility util)
        {
            Utility = util;
        }
        if (Utility == null && basectx != null)
        {
            Utility = basectx.Utility;
        }

        // A control, meta or op map is made only where the base's is not
        // taken: an entity's context, made for every listed record, takes all
        // three.
        var rawctrl = Helpers.GetCtxProp(ctxmap, "ctrl");
        if (rawctrl is Dictionary<string, object?> cm)
        {
            Ctrl = new Control();
            if (cm.TryGetValue("throw", out var t) && t is bool tb)
            {
                Ctrl.Throw = tb;
            }
            if (cm.TryGetValue("explain", out var e) && e is Dictionary<string, object?> em)
            {
                Ctrl.Explain = em;
            }
            if (cm.TryGetValue("actor", out var a) && a is string actor)
            {
                Ctrl.Actor = actor;
            }
            if (cm.TryGetValue("accept", out var acc) && acc is string accs)
            {
                Ctrl.Accept = accs;
            }
            Ctrl.Headers = SdkUtility.NameMap(cm.GetValueOrDefault("headers"));
            if (cm.TryGetValue("paging", out var p) && p is Dictionary<string, object?> pm)
            {
                Ctrl.Paging = pm;
            }
            if (cm.TryGetValue("transfer", out var tr) && tr is Dictionary<string, object?> trm)
            {
                Ctrl.Transfer = trm;
            }
            Ctrl.Heard = cm.GetValueOrDefault("heard") as Heard;
            if (cm.TryGetValue("progress", out var pg) && pg is Action<Dictionary<string, object?>> pga)
            {
                Ctrl.Progress = pga;
            }
            if (cm.TryGetValue("signal", out var s) && s is CancellationToken token)
            {
                Ctrl.Signal = token;
            }
        }
        else if (rawctrl is Control ctrl)
        {
            Ctrl = ctrl;
        }
        else if (basectx?.Ctrl != null && Helpers.GetCtxProp(ctxmap, "opname") == null)
        {
            Ctrl = basectx.Ctrl;
        }
        else
        {
            Ctrl = new Control();
        }

        Transfer = Ctrl.Transfer;

        // Meta
        if (Helpers.GetCtxProp(ctxmap, "meta") is Dictionary<string, object?> mm)
        {
            Meta = mm;
        }
        else if (basectx?.Meta != null)
        {
            Meta = basectx.Meta;
        }
        else
        {
            Meta = new Dictionary<string, object?>();
        }

        // Config
        if (Helpers.GetCtxProp(ctxmap, "config") is Dictionary<string, object?> cfg)
        {
            Config = cfg;
        }
        if (Config == null && basectx != null)
        {
            Config = basectx.Config;
        }

        // Entopts
        if (Helpers.GetCtxProp(ctxmap, "entopts") is Dictionary<string, object?> eo)
        {
            Entopts = eo;
        }
        if (Entopts == null && basectx != null)
        {
            Entopts = basectx.Entopts;
        }

        // Options
        if (Helpers.GetCtxProp(ctxmap, "options") is Dictionary<string, object?> om)
        {
            Options = om;
        }
        if (Options == null && basectx != null)
        {
            Options = basectx.Options;
        }
        Optable = Helpers.GetCtxProp(ctxmap, "optable") as object?[] ?? basectx?.Optable;
        CleanCfg = Helpers.GetCtxProp(ctxmap, "cleancfg") as ProjectNameSdk.Util.CleanConfig
            ?? basectx?.CleanCfg;

        // Entity
        if (Helpers.GetCtxProp(ctxmap, "entity") is IEntity ent)
        {
            Entity = ent;
        }
        if (Entity == null && basectx != null)
        {
            Entity = basectx.Entity;
        }

        // Shared
        if (Helpers.GetCtxProp(ctxmap, "shared") is Dictionary<string, object?> sh)
        {
            Shared = sh;
        }
        if (Shared == null && basectx != null)
        {
            Shared = basectx.Shared;
        }

        // Opmap
        if (Helpers.GetCtxProp(ctxmap, "opmap") is ConcurrentDictionary<string, Operation> opm)
        {
            Opmap = opm;
        }
        else if (basectx?.Opmap != null)
        {
            Opmap = basectx.Opmap;
        }
        Opmap ??= new ConcurrentDictionary<string, Operation>();

        // Data maps
        Data = Helpers.ToMapAny(Helpers.GetCtxProp(ctxmap, "data")) ?? new Dictionary<string, object?>();
        Reqdata = Helpers.ToMapAny(SdkUtility.PlainRecord(Helpers.GetCtxProp(ctxmap, "reqdata"))) ?? new Dictionary<string, object?>();
        Match = Helpers.ToMapAny(Helpers.GetCtxProp(ctxmap, "match")) ?? new Dictionary<string, object?>();
        Reqmatch = Helpers.ToMapAny(SdkUtility.PlainRecord(Helpers.GetCtxProp(ctxmap, "reqmatch"))) ?? new Dictionary<string, object?>();

        // Point
        if (Helpers.GetCtxProp(ctxmap, "point") is Dictionary<string, object?> tm)
        {
            Point = tm;
        }
        if (Point == null && basectx != null)
        {
            Point = basectx.Point;
        }

        // Spec
        if (Helpers.GetCtxProp(ctxmap, "spec") is Spec sp)
        {
            Spec = sp;
        }
        if (Spec == null && basectx != null)
        {
            Spec = basectx.Spec;
        }

        // Result
        if (Helpers.GetCtxProp(ctxmap, "result") is Result res)
        {
            Result = res;
        }
        if (Result == null && basectx != null)
        {
            Result = basectx.Result;
        }

        // Response
        if (Helpers.GetCtxProp(ctxmap, "response") is Response resp)
        {
            Response = resp;
        }
        if (Response == null && basectx != null)
        {
            Response = basectx.Response;
        }

        // Resolve operation
        var opname = Helpers.GetCtxProp(ctxmap, "opname") as string ?? "";
        Op = ResolveOp(opname);
    }

    private Operation ResolveOp(string opname)
    {
        // Cache key is `<entity>:<opname>` so two entities with the same op
        // (e.g. both have a "list") get distinct cached Operations.
        var entname = Entity?.GetName() ?? "";
        var cacheKey = entname + ":" + opname;

        if (Opmap.TryGetValue(cacheKey, out var cached) && cached != null)
        {
            return cached;
        }

        if (opname == "")
        {
            return new Operation(new Dictionary<string, object?>());
        }

        var opcfg = StructUtils.GetPath(Config,
            StructUtils.Jt("entity", entname, "op", opname));

        var input = (opname == "update" || opname == "create" || opname == "patch") ? "data" : "match";

        List<object?>? points = null;
        if (opcfg is Dictionary<string, object?> ocm)
        {
            if (StructUtils.GetProp(ocm, "points") is List<object?> tl)
            {
                points = tl;
            }
        }
        points ??= new List<object?>();

        var op = new Operation(new Dictionary<string, object?>
        {
            ["entity"] = entname,
            ["name"] = opname,
            ["input"] = input,
            ["points"] = points,
        });

        // Requests on other threads share this cache; every one of them gets
        // the Operation stored first.
        return Opmap.GetOrAdd(cacheKey, op);
    }

    // Field for field: what a field holds is shared.
    internal Context Copy() => (Context)MemberwiseClone();

    public ProjectNameError MakeError(string code, string msg)
    {
        return new ProjectNameError(code, msg, this);
    }

    // The record form: what the context says about the operation, never its
    // client, options or config.
    internal Dictionary<string, object?> RawRecord()
    {
        return new Dictionary<string, object?>
        {
            ["id"] = Id,
            ["op"] = Op,
            ["spec"] = Spec,
            ["entity"] = Entity?.GetName(),
            ["result"] = Result,
            ["response"] = Response,
            ["meta"] = Meta,
        };
    }

    // The serialised context leaves the pipeline (a logger, an error dump), so
    // it is cleaned; the live fields stay raw for the pipeline's own use.
    public Dictionary<string, object?> ToRecord()
    {
        var record = RawRecord();
        var clean = Utility?.Clean;
        return clean == null
            ? record
            : clean(this, record) as Dictionary<string, object?> ?? record;
    }

    public override string ToString()
    {
        return "Context " + StructUtils.Jsonify(ToRecord(), 0);
    }
}
