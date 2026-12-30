// ProjectName SDK utility: makePoint - endpoint resolution.

using System.Text.RegularExpressions;

using Voxgig.Struct;

namespace ProjectNameSdk.Util;

public static partial class SdkUtility
{
    // How many path segments a point has.
    private static int PartsLen(Dictionary<string, object?>? point)
    {
        return StructUtils.GetProp(point, "parts") is List<object?> parts ? parts.Count : 0;
    }

    // Does this point's path end in a parameter? A record route ends in the
    // record's identifier (/boards/{id}); a cross-reference that also returns
    // the entity ends in the relationship's name (/posts/{id}/author). That,
    // then fewest segments, is what tells the entity's own route from a
    // cross-reference. The same rule runs at generation time, in
    // helpers/opShape.ts — both sides must move together.
    private static bool TerminalParam(Dictionary<string, object?>? point)
    {
        if (StructUtils.GetProp(point, "parts") is not List<object?> parts || parts.Count == 0)
        {
            return false;
        }
        return parts[parts.Count - 1] is string last && last.StartsWith('{');
    }

    private static readonly Regex PathParamRe = new Regex("^\\{([^{}/]+)\\}\\z");

    private static Dictionary<string, object?>? OwnPoint(List<Dictionary<string, object?>> points)
    {
        var best = points[0];
        foreach (var candidate in points)
        {
            var candTerm = TerminalParam(candidate);
            var bestTerm = TerminalParam(best);
            if (candTerm != bestTerm)
            {
                if (candTerm)
                {
                    best = candidate;
                }
            }
            else if (PartsLen(candidate) < PartsLen(best))
            {
                best = candidate;
            }
        }
        return best;
    }

    // The path parameters of a point that neither the call nor the entity
    // gives a value for, looked up as ParamUtil looks them up.
    private static List<string> UnfilledParams(Context ctx, Dictionary<string, object?>? point)
    {
        var missing = new List<string>();
        if (StructUtils.GetProp(point, "parts") is not List<object?> parts)
        {
            return missing;
        }
        foreach (var part in parts)
        {
            var found = PathParamRe.Match(part as string ?? "");
            if (found.Success && ParamValue(ctx, point, found.Groups[1].Value) == null)
            {
                missing.Add(found.Groups[1].Value);
            }
        }
        return missing;
    }

    // Whether the call or its entity holds a select.exist key of a point: one
    // of the point's path parameters wherever ParamUtil would find it, any
    // other key in the call's argument, the entity's selector or what a
    // handle's call takes.
    private static bool PointHas(Context ctx, Dictionary<string, object?>? reqselector,
        Dictionary<string, object?>? selector, Dictionary<string, object?>? point, string key)
    {
        if (ParamDef.List(point).Any(pd => key == pd.Name))
        {
            return ParamValue(ctx, point, key) != null;
        }
        return StructUtils.GetProp(reqselector, key) != null || StructUtils.GetProp(selector, key) != null ||
            new[] { "query", "header", "cookie" }.Any(kind => DeclaredArgs(point, kind).Any(arg =>
                key == ArgText(arg, "name") && HandleArg(ctx, point, kind, arg) != null));
    }

    // Whether the call gives what another point asks for beyond all this one does.
    private static bool PointOutdone(Context ctx, Dictionary<string, object?>? reqselector,
        Dictionary<string, object?>? point)
    {
        return StructUtils.GetProp(StructUtils.GetProp(point, "select"), "unless") is List<object?> others &&
            others.OfType<List<object?>>().Any(names =>
                names.All(name => PointHas(ctx, reqselector, null, point, name as string ?? "")));
    }

    // How many of a point's path parameters the call's own argument names,
    // under the parameter's name or the point's alias for it.
    private static int PointNamed(Dictionary<string, object?>? reqselector, Dictionary<string, object?>? point)
    {
        var count = 0;
        foreach (var pd in ParamDef.List(point))
        {
            if (pd.Name is not string name)
            {
                continue;
            }
            var akey = ParamAlias(point, name);
            if (StructUtils.GetProp(reqselector, name) != null ||
                ("" != akey && StructUtils.GetProp(reqselector, akey) != null))
            {
                count++;
            }
        }
        return count;
    }

    // Once the point is known, a body of bytes it answers is refused and the
    // sources its binary fields carry are lifted out of the data.
    internal static Dictionary<string, object?>? MakePointUtil(Context ctx)
    {
        var point = SelectPoint(ctx);
        BytesRefused(ctx);
        LiftSources(ctx);
        return point;
    }

    private static Dictionary<string, object?>? SelectPoint(Context ctx)
    {
        if (ctx.Out.TryGetValue("point", out var outPoint) && outPoint != null)
        {
            // A PrePoint feature hook (e.g. rbac) may short-circuit the
            // operation by storing an error here; surface it before any
            // endpoint resolution or network activity.
            if (outPoint is Exception err)
            {
                throw err;
            }
            if (outPoint is Dictionary<string, object?> tm)
            {
                ctx.Point = tm;
                return tm;
            }
        }

        var op = ctx.Op!;

        var allowOps = SdkOption.Option(ctx, SdkOption.DERIVED.AllowOp);
        if (!OpKeys(ctx).Any(key => SdkOption.Allows(allowOps, key)))
        {
            var action = OpAction(ctx);
            var allowOp = SdkOption.ListText(SdkOption.Option(ctx, SdkOption.OPTION["allow.op"]));
            throw ctx.MakeError("point_op_allow",
                "Operation \"" + op.Name + (action == null ? "" : ":" + action) +
                "\" not allowed by SDK option " + SdkOption.Path("allow.op") + " value: \"" + allowOp + "\"");
        }

        if (op.Points.Count == 0)
        {
            throw ctx.MakeError("point_no_points",
                "Operation \"" + op.Name + "\" has no endpoint definitions.");
        }

        Dictionary<string, object?>? reqselector;
        Dictionary<string, object?>? selector;

        if (op.Input == "data")
        {
            reqselector = ctx.Reqdata;
            selector = ctx.Data;
        }
        else
        {
            reqselector = ctx.Reqmatch;
            selector = ctx.Match;
        }

        // A lone point still needs the call's action to agree with its own;
        // the selection below refuses a mismatch either way.
        if (op.Points.Count == 1 && Equals(
            StructUtils.GetProp(reqselector, "$action"),
            StructUtils.GetProp(Helpers.ToMapAny(StructUtils.GetProp(op.Points[0], "select")), "$action")))
        {
            ctx.Point = op.Points[0];
        }
        else
        {
            // Of the points the call satisfies, the one whose path it names
            // most closely; the first of equals.
            Dictionary<string, object?>? point = null;
            var best = -1;
            foreach (var candidate in op.Points)
            {
                var selectDef = Helpers.ToMapAny(StructUtils.GetProp(candidate, "select"));
                var found = true;

                if (selector != null && selectDef != null)
                {
                    if (StructUtils.GetProp(selectDef, "exist") is List<object?> existList)
                    {
                        foreach (var ek in existList)
                        {
                            if (!PointHas(ctx, reqselector, selector, candidate, ek as string ?? ""))
                            {
                                found = false;
                                break;
                            }
                        }
                    }
                }

                if (found)
                {
                    var reqAction = StructUtils.GetProp(reqselector, "$action");
                    var selectAction = StructUtils.GetProp(selectDef, "$action");
                    if (!Equals(reqAction, selectAction))
                    {
                        found = false;
                    }
                }

                if (found && !PointOutdone(ctx, reqselector, candidate))
                {
                    var score = PointNamed(reqselector, candidate);
                    if (best < score)
                    {
                        point = candidate;
                        best = score;
                    }
                }
            }
            var matched = -1 < best;

            // select.exist can list more than the params needed to pick a
            // point, so nothing matches — fall back to the entity's own
            // route rather than the last point.
            if (!matched)
            {
                // A request naming an action reaches here only because that
                // action's own point failed its exist test, so it is
                // unbuildable whatever we pick. Refuse it BEFORE choosing a
                // fallback: the guard below compares the chosen point's
                // $action and would wave the request through whenever the
                // fallback lands on the action point itself.
                var unmatchedAction = reqselector != null
                    ? StructUtils.GetProp(reqselector, "$action") : null;
                var acting = op.Points.Where(cand => unmatchedAction != null && Equals(unmatchedAction,
                    StructUtils.GetProp(Helpers.ToMapAny(StructUtils.GetProp(cand, "select")), "$action")))
                    .ToList();
                if (0 < acting.Count)
                {
                    var missing = new List<string>();
                    foreach (var cand in acting)
                    {
                        var exist = StructUtils.GetProp(Helpers.ToMapAny(StructUtils.GetProp(cand, "select")), "exist");
                        foreach (var ek in exist as List<object?> ?? new List<object?>())
                        {
                            var key = ek?.ToString() ?? "";
                            if (!PointHas(ctx, reqselector, selector, cand, key) && !missing.Contains(key))
                            {
                                missing.Add(key);
                            }
                        }
                    }
                    throw ctx.MakeError("point_no_match", "Operation \"" + op.Name + "\" action \"" +
                        StructUtils.Stringify(unmatchedAction) +
                        "\" has no endpoint whose required fields are all given (missing: " +
                        string.Join(", ", missing) + ").");
                }
                if (unmatchedAction != null)
                {
                    throw ctx.MakeError("point_action_invalid",
                        "Operation \"" + op.Name +
                        "\" action \"" + StructUtils.Stringify(unmatchedAction) +
                        "\" is not valid.");
                }

                // A call without an action falls back to a point without one,
                // as generation does, and only to a route the call can fill.
                var plain = op.Points.Where(candidate => StructUtils.GetProp(
                    Helpers.ToMapAny(StructUtils.GetProp(candidate, "select")), "$action") == null).ToList();
                if (plain.Count == 0)
                {
                    throw ctx.MakeError("point_action_required",
                        "Operation \"" + op.Name +
                        "\" has only action endpoints; pass $action to choose one.");
                }
                var fillable = plain.Where(candidate => UnfilledParams(ctx, candidate).Count == 0).ToList();

                if (fillable.Count == 0)
                {
                    throw ctx.MakeError("point_no_match",
                        "Operation \"" + op.Name +
                        "\" has no endpoint whose path parameters are all given (missing: " +
                        string.Join(", ", UnfilledParams(ctx, OwnPoint(plain))) + ").");
                }

                point = OwnPoint(fillable);
            }

            if (reqselector != null)
            {
                var reqAction = StructUtils.GetProp(reqselector, "$action");
                if (reqAction != null && point != null)
                {
                    var pointSelect = Helpers.ToMapAny(StructUtils.GetProp(point, "select"));
                    var pointAction = StructUtils.GetProp(pointSelect, "$action");
                    if (!Equals(reqAction, pointAction))
                    {
                        throw ctx.MakeError("point_action_invalid",
                            "Operation \"" + op.Name +
                            "\" action \"" + StructUtils.Stringify(reqAction) +
                            "\" is not valid.");
                    }
                }
            }

            ctx.Point = point;
        }

        return ctx.Point;
    }
}
