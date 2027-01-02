// What the runners of the binary feature's shared cases have in common. A case is a
// conversation: calls, and for each the requests that it sends, with their answers.
// What one kind of case says for itself is abstract.

using System.Diagnostics;

using Xunit;

using ProjectNameSdk.Util;

using static ProjectNameSdk.Test.CorpusCase;

namespace ProjectNameSdk.Test;

internal abstract class CorpusSupport : CorpusWire
{
    internal static readonly Dictionary<string, object?> Config = SdkConfig.SharedConfig();

    protected ProjectNameSDK? Client;
    protected ProjectNameEntityBase? Ent;
    protected Dictionary<string, object?>? Last;
    // Whether a client of this case holds no credential.
    protected virtual bool Open => false;

    protected CorpusSupport(Dictionary<string, object?> held) : base(held)
    {
    }

    // The entity that a new client's calls are made on, and what a mock holds in test mode.
    protected abstract void Begin();

    protected abstract Dictionary<string, object?> Mocked(Dictionary<string, object?> options);

    // Makes a step's call. The token that this leaves, and how its outcome differs.
    protected abstract object? Call(Dictionary<string, object?> step, Dictionary<string, object?> ctrl);

    protected abstract Dictionary<string, object?>? Token();

    protected abstract List<string> Outcome(Dictionary<string, object?> told, object? got, Dictionary<string, object?>? token);

    // Calls an operation of an entity by its name.
    internal static object? Operate(ProjectNameEntityBase ent, string op, Dictionary<string, object?> args,
        Dictionary<string, object?>? ctrl) =>
        typeof(ProjectNameEntityBase).GetMethod(char.ToUpperInvariant(op[0]) + op[1..],
            new[] { typeof(Dictionary<string, object?>), typeof(Dictionary<string, object?>) })!
            .Invoke(ent, new object?[] { args, ctrl });

    internal static bool Featured(string name) => MapOf(Config, "feature").ContainsKey(name);

    private void OpenClient(Dictionary<string, object?> how)
    {
        object? Stated(string name) => how.GetValueOrDefault(name) ?? Case.GetValueOrDefault(name);
        var features = new Dictionary<string, Dictionary<string, object?>>();
        foreach (var one in ListOf(Stated("feature")).OfType<Dictionary<string, object?>>())
        {
            var name = (string)one["name"]!;
            features[name] = "test" == name ? Mocked(one) : one;
        }
        var known = MapOf(Config, "feature").Keys.ToList();
        if (known.Contains("log"))
        {
            features["log"] = Map(("name", "log"), ("active", true),
                ("logger", (Action<string, string, Dictionary<string, object?>>)((level, msg, attrs) =>
                {
                    lock (Lines)
                    {
                        Lines.Append(level).Append(' ').Append(msg).Append(' ').AppendLine(Text(attrs));
                    }
                })));
        }
        // What the project starts for every client would add to the requests of a case.
        foreach (var name in known.Where(name => TestRunner.TurnedOn(new(), name)))
        {
            features.TryAdd(name, Map(("name", name), ("active", false)));
        }
        var options = Map(("base", Member(Case["origin"], "api")), ("path", Map(("prefix", ""), ("suffix", ""))),
            ("system", Map(("fetch", (Func<string, Dictionary<string, object?>, object?>)Answer))),
            ("headers", Map(("x-canary", Canary), ("cookie", "sid=" + Cookie))));
        if (!Open && TestRunner.AtHome(MapOf(Config, "options"))?.GetValueOrDefault("auth") != null)
        {
            options = Merged(options, TestRunner.Credential(Key, Secret));
            TestRunner.Place(options, "auth.active", true);
        }
        options = Merged(options, Stated("options"));
        options["feature"] = features.Values.ToList<object?>();
        Client = new ProjectNameSDK(TestRunner.Filled(TestRunner.Translated(options)));
        Begin();
    }

    private void RunStep(Dictionary<string, object?> step)
    {
        lock (Found)
        {
            Step++;
            Request = 0;
            Wire = ListOf(step.GetValueOrDefault("wire"));
        }
        if (Client == null || step.GetValueOrDefault("client") != null)
        {
            OpenClient(MapOf(step, "client"));
        }
        var explain = new Dictionary<string, object?>();
        var ctrl = Merged(Map(("explain", explain)), step.GetValueOrDefault("ctrl"));
        var began = Stopwatch.StartNew();
        object? got = null;
        Exception? err = null;
        var running = Task.Run(() => Call(step, ctrl));
        try
        {
            Assert.True(running.Wait(20000), "the call goes on");
            got = running.Result;
        }
        catch (AggregateException failure)
        {
            err = BinaryTest.Unwrapped(failure.InnerException!);
        }
        var took = began.ElapsedMilliseconds;

        var told = MapOf(step, "out");
        var want = MapOf(told, "err");
        var token = Token();
        Last = token ?? Last;
        var wrong = new List<string>();
        Note("wire", 0 == Wire.Count ? wrong : new List<string> { Wire.Count + " more were to follow" });
        if (took < Count(told.GetValueOrDefault("took")))
        {
            wrong.Add("it took no more than " + took + " ms");
        }
        if (told.GetValueOrDefault("err") != null && err == null)
        {
            wrong.Add("the call was to fail");
        }
        if (told.GetValueOrDefault("err") == null && err != null)
        {
            wrong.Add("the call failed: " + Quoted(err));
        }
        foreach (var name in new[] { "code", "status" })
        {
            wrong.AddRange(Differs(Member(err as ProjectNameError, name), want.GetValueOrDefault(name, Unsaid), "the error." + name));
        }
        wrong.AddRange(Misses(err?.Message ?? "", want.GetValueOrDefault("has"), want.GetValueOrDefault("lacks"),
            "the message " + err?.Message));
        foreach (var (name, kept) in MapOf(told, "kept"))
        {
            wrong.AddRange(Differs(Client!.Features.Find(one => name == one.GetName()), kept, name));
        }
        wrong.AddRange(Outcome(told, got, token));
        Note("out", wrong);

        // A token's own URL is all that shows a link.
        var lacks = Own.Append(Stem).Concat(ListOf(Case.GetValueOrDefault("secret"))).ToList();
        var shown = new Dictionary<string, string>
        {
            ["error"] = err == null ? "" : Quoted(err),
            ["explain"] = Text(explain),
            ["log"] = Lines.ToString(),
            ["token"] = Text(Merged(token, Map(("url", "")))),
        };
        foreach (var feature in Client!.Features)
        {
            shown["feature " + feature.GetName()] = Text(feature);
        }
        foreach (var (name, text) in shown)
        {
            Note("secret", Misses(text, null, lacks, "its " + name));
        }
    }

    // Runs the steps of a case. What is wrong with it: a control must have a finding of
    // its own, and no other case has any.
    internal List<string> RunSteps()
    {
        try
        {
            foreach (var step in ListOf(Case["steps"]))
            {
                RunStep((Dictionary<string, object?>)step!);
            }
        }
        catch (Exception err)
        {
            return new() { "threw: " + Quoted(err) };
        }
        var control = Case.GetValueOrDefault("control");
        lock (Found)
        {
            var other = Found.Where(what => !what.StartsWith(control + ": ", StringComparison.Ordinal)).ToList();
            return control == null || other.Count < Found.Count ? other
                : new() { "the check that it is a control of found nothing" };
        }
    }

    // The first plugin, feature or option of a case that this SDK does not have.
    internal static string? LacksOf(Dictionary<string, object?> held, params string[] plugins)
    {
        var clients = ListOf(held.GetValueOrDefault("steps")).Select(step => MapOf(step, "client")).Prepend(held).ToList();
        return plugins.Concat(ListOf(held.GetValueOrDefault("plugin")).Cast<string>())
                .FirstOrDefault(plugin => !BinaryTest.Has(plugin)) ??
            clients.SelectMany(client => ListOf(client.GetValueOrDefault("feature")).Select(one => (string)Member(one, "name")!))
                .FirstOrDefault(name => !Featured(name)) ??
            clients.SelectMany(client => MapOf(client, "options").Keys)
                .FirstOrDefault(id => SdkOption.OPTION[id]?.Retired != null);
    }

    // Runs each case of a section that this SDK can drive, and says how many that were.
    internal static void RunSection(string name, Action<string> line, Func<Dictionary<string, object?>, string?> missing,
        Func<Dictionary<string, object?>, List<string>> runCase)
    {
        var section = "feature.binary." + name;
        var held = MapOf(MapOf(MapOf(TestRunner.LoadTestSpec(), "feature"), "binary"), name);
        if (0 == held.Count)
        {
            line(section + ": no such section in this project's corpus");
            return;
        }
        var cases = ListOf(held.GetValueOrDefault("set"));
        Assert.False(0 == cases.Count, "corpus section " + section + " holds ZERO cases");

        var failed = new List<string>();
        var ran = 0;
        foreach (var one in cases.Cast<Dictionary<string, object?>>())
        {
            if (missing(one) is { } lacking)
            {
                line("skip \"" + one["name"] + "\": needs " + lacking + ", which this SDK does not have");
                continue;
            }
            ran++;
            failed.AddRange(runCase(one).Select(what => one["name"] + ": " + what));
        }
        line(section + ": ran " + ran + " of " + cases.Count + " case(s)");
        Assert.True(0 == failed.Count, section + ": " + failed.Count + " finding(s)\n" + string.Join("\n", failed));
    }
}
