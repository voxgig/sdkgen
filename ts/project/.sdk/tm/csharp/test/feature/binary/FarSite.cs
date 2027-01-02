// What a case has whose file goes to far ends on sockets of their own: the ends, a
// directory, a signal that it gives a call up by, and what it makes and looks at.

using System.Collections.ObjectModel;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

using Xunit;
using Xunit.Abstractions;

using ProjectNameSdk.Feature;

using static ProjectNameSdk.Test.CorpusCase;

namespace ProjectNameSdk.Test;

internal abstract class FarSite : IDisposable
{
    internal const string Canary = CorpusWire.Canary;

    // What .NET's own HTTP client adds to a request.
    private static readonly string[] Platform = { "host" };

    private static readonly string[] Stages =
        { "PrePoint", "PreSpec", "PreRequest", "PreResponse", "PreResult", "PreDone" };

    // A wrapper of the program's own around the transport that it is given.
    internal delegate object? Wrap(FetcherFunc fetch, Context ctx, string url, Dictionary<string, object?> def);

    // A thing that holds a file: whether it can be sent again, and states a length.
    internal sealed record Source(string Name, Func<object> Make, bool Again, bool Sized)
    {
        internal bool InMemory => Name.EndsWith("bytes", StringComparison.Ordinal);
    }

    // What a case needs that only its run can tell is not there.
    internal sealed class LeftOut : Exception
    {
        internal LeftOut(string why) : base(why)
        {
        }
    }

    internal readonly LinkFar Net;
    internal readonly string Dir = Directory.CreateTempSubdirectory("binary-far-").FullName;
    internal CancellationTokenSource Signal = new();

    // The storage's answers, where a case has its own kind of them.
    internal LinkFar.Answer Stores;

    protected FarSite()
    {
        Stores = Store;
        Net = new LinkFar(req => Hand(req), req => Stores(req));
    }

    // What the API, and the storage, answer where a case has no rule of its own.
    protected abstract void Hand(LinkFar.Req req);

    internal abstract void Store(LinkFar.Req req);

    public void Dispose()
    {
        Net.Dispose();
        Directory.Delete(Dir, true);
    }

    internal string At(string name) => Path.Combine(Dir, name);

    // The caller's signal is set, and then comes another answer.
    internal LinkFar.Answer Signalled(LinkFar.Answer next) => req =>
    {
        GiveUp();
        next(req);
    };

    // The same, where the signal comes a while after.
    internal LinkFar.Answer Soon(LinkFar.Answer next) => req =>
    {
        Signal.CancelAfter(100);
        next(req);
    };

    internal void GiveUp() => Signal.Cancel();

    internal Dictionary<string, object?> Ctrl() => Map(("signal", Signal.Token));

    // A client that tells each stage of a call before its features see it.
    internal static ProjectNameSDK Hooked(ProjectNameSDK client, Action<string, Context> saw)
    {
        var utility = client.GetRootCtx().Utility!;
        var hook = utility.FeatureHook;
        utility.FeatureHook = (ctx, name) =>
        {
            if (Stages.Contains(name))
            {
                saw(name, ctx);
            }
            hook(ctx, name);
        };
        return client;
    }

    internal static ProjectNameSDK Wrapped(ProjectNameSDK client, Wrap wrap)
    {
        var utility = client.GetRootCtx().Utility!;
        var fetch = utility.Fetcher;
        utility.Fetcher = (ctx, url, def) => wrap(fetch, ctx, url, def);
        return client;
    }

    // A stream of these pieces, in which a call makes its piece and an error ends it.
    internal sealed class Let : Stream
    {
        private readonly Queue<object> _pieces;
        private Stream _now = Null;
        internal volatile bool Closed;

        internal Let(params object[] pieces) => _pieces = new(pieces);

        public override int Read(byte[] buffer, int offset, int count)
        {
            var n = _now.Read(buffer, offset, count);
            while (0 == n && 0 < count && 0 < _pieces.Count)
            {
                var next = _pieces.Dequeue();
                next = next is Func<object> makes ? makes() : next;
                if (next is Exception err)
                {
                    throw err;
                }
                _now = new MemoryStream(next as byte[] ?? Encoding.UTF8.GetBytes((string)next));
                n = _now.Read(buffer, offset, count);
            }
            return n;
        }

        protected override void Dispose(bool disposing)
        {
            Closed = true;
            base.Dispose(disposing);
        }

        public override bool CanRead => !Closed;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => throw new NotSupportedException();

        public override long Position
        {
            get => throw new NotSupportedException();
            set => throw new NotSupportedException();
        }

        public override void Flush()
        {
        }

        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }

    internal static TestFeature Mock(ProjectNameSDK client) => client.Features.OfType<TestFeature>().First();

    // Waits for what goes on beside a call that is over.
    internal static bool Until(Func<bool> is_)
    {
        for (var i = 0; i < 2000 && !is_(); i++)
        {
            Thread.Sleep(10);
        }
        return is_();
    }

    internal static ProjectNameError Refused(Action run, string? code = null)
    {
        try
        {
            run();
        }
        catch (Exception err) when (BinaryTest.Unwrapped(err) is ProjectNameError met)
        {
            Assert.True(code == null || code == met.Code, code + " was to come, not " + Quoted(met));
            return met;
        }
        throw new InvalidOperationException("the call was to fail" + (code == null ? "" : " with " + code));
    }

    // A token in each form that a program's store can give it back in.
    internal static object[] Forms(Dictionary<string, object?> token) =>
        new[] { JsonDocument.Parse(Text(token)).RootElement, JsonNode.Parse(Text(token))!, Fixed(token)! };

    private static object? Fixed(object? value) => value switch
    {
        Dictionary<string, object?> map =>
            new ReadOnlyDictionary<string, object?>(map.ToDictionary(one => one.Key, one => Fixed(one.Value))),
        List<object?> list => Array.AsReadOnly(list.Select(Fixed).ToArray()),
        _ => value,
    };

    // Gives on a token with something else in the place of each member: what refuses that is
    // an error of the SDK's.
    internal static void Spoils(Dictionary<string, object?> token, Action<Dictionary<string, object?>> use)
    {
        foreach (var name in token.Keys)
        {
            foreach (var other in new object?[] { null, 7, -1.5, true, "take", new List<object?> { 1 }, Map(("a", 1)) })
            {
                try
                {
                    use(Merged(token, Map((name, other))));
                }
                catch (Exception err)
                {
                    Assert.True(BinaryTest.Unwrapped(err) is ProjectNameError { Code.Length: > 0 },
                        name + " as " + Text(other) + ": " + err);
                }
            }
        }
    }

    internal List<Source> Sources(ProjectNameSDK client, byte[] file)
    {
        var out_ = new List<Source>
        {
            new("bytes", () => file, true, true),
            new("typed bytes", () => BinarySource.Bytes(file, null, "audio/x-take"), true, true),
        };
        if (BinaryTest.Has("fs"))
        {
            File.WriteAllBytes(At("take.wav"), file);
            out_.Add(new("a path", () => BinarySource.Path(client, At("take.wav")), true, true));
        }
        if (BinaryTest.Has("stream"))
        {
            out_.Add(new("a stream of its size",
                () => BinarySource.Stream(client, new MemoryStream(file), file.Length), false, true));
            out_.Add(new("a stream", () => BinarySource.Stream(client, new Let(file[..9], file[9..])), false, false));
        }
        return out_;
    }

    // A file of 64 MB on the disk.
    internal string Huge()
    {
        using var into = File.Create(At("huge.wav"));
        LinkFar.Pieces(LinkFar.Huge).CopyTo(into);
        return At("huge.wav");
    }

    // What calls answer that go at the same time, each in a thread of its own.
    internal static List<T> AtOnce<T>(IEnumerable<Func<T>> calls) =>
        Task.WhenAll(calls.Select(call => Task.Factory.StartNew(call, CancellationToken.None,
            TaskCreationOptions.LongRunning, TaskScheduler.Default)).ToList()).GetAwaiter().GetResult().ToList();

    // A request at the storage has these headers and those of .NET's client, each once, and
    // nothing of the SDK's client.
    internal static void Bare(LinkFar.Req req, params string[] names)
    {
        Assert.Equal(Array.Empty<string>(), req.Names.Except(Platform).Except(names));
        Assert.Equal(req.Names.Distinct(), req.Names);
        Assert.DoesNotContain(Canary, req.Url + Text(req.Headers));
    }

    // Runs the cases of a block, or says why it is left out.
    internal static void RunBlock(string block, string? lacking, Func<IEnumerable<(string Name, Action Run)>> cases,
        ITestOutputHelper output)
    {
        void Line(string line)
        {
            Console.WriteLine(line);
            output.WriteLine(line);
        }
        if (lacking != null)
        {
            Line("binary: " + block + " skipped, " + lacking);
        }
        var ran = 0;
        var failed = new List<string>();
        foreach (var (name, run) in lacking == null ? cases() : Array.Empty<(string, Action)>())
        {
            try
            {
                run();
                output.WriteLine("ok " + name);
            }
            catch (LeftOut none)
            {
                Line("skip \"" + name + "\": " + none.Message);
                continue;
            }
            catch (Exception err)
            {
                failed.Add(name + ": " + BinaryTest.Unwrapped(err));
            }
            ran++;
        }
        Line("binary: " + block + " ran " + ran + " case(s), " + failed.Count + " failed");
        Assert.True(0 == failed.Count, block + ": " + failed.Count + " failed\n" + string.Join("\n", failed));
    }
}
