// ProjectName SDK binary feature plugin: resume - a Save() that survives a
// broken body, asked again from the verified offset with If-Range, appended
// where the answer is the same version, restarted from zero where it is not,
// and never a file that joins one version to another. Runs in the receive
// step, so the operation is still one. Everything it needs of the feature
// arrives in the call's BinaryResumeEnv.

using System.Globalization;
using System.Runtime.CompilerServices;
using System.Text;
using System.Text.RegularExpressions;

using ProjectNameSdk.Util;

namespace ProjectNameSdk.Feature;

public sealed class BinaryResumePlugin : IBinaryResumePlugin
{
    public static readonly BinaryResumePlugin Instance = new();

    private const long Attempts = 5;

    // Failures another attempt cannot mend.
    private static readonly string[] Final =
    {
        "binary_truncated", "binary_too_large", "binary_digest_mismatch", "binary_type_unexpected",
        "binary_changed", "binary_range_ignored", "binary_resume_invalid", "binary_path_refused",
        "binary_exists", "request_aborted",
    };

    private static readonly Regex StrongTag = new("^\"[^\"]*\"$");
    private static readonly Regex Sha256Value = new("^[A-Za-z0-9+/]{43}=$");

    // Only a strong validator names one version of a file.
    internal static bool Strong(object? etag) => etag is string tag && StrongTag.IsMatch(tag.Trim());

    private static string Header(Response? res, string name) => Response.HeaderValue(res?.Headers, name);

    // A partial answer that continues a partial file: the same strong
    // validator, from the offset, to the end of the file. The file's length, or
    // null where it does not continue; one not yet known is the answer's.
    internal static long? Continues(Response? res, long offset, long? total, string etag)
    {
        var range = SdkUtility.ContentRange(Header(res, "content-range"));
        if (res == null || 206 != res.Status || !Strong(etag) || Header(res, "etag").Trim() != etag ||
            range == null || range.First != offset)
        {
            return null;
        }
        var end = total ?? range.Total ?? range.Last + 1;
        return (total == null || range.Total == total) && range.Last == end - 1 ? end : null;
    }

    // A match compared whatever its keys' order and its numbers' types.
    private static string Canonical(object? val)
    {
        var out_ = new StringBuilder();
        void Walk(object? v)
        {
            switch (v)
            {
                case null:
                    out_.Append("null");
                    break;
                case string s:
                    out_.Append('"').Append(s.Replace("\\", "\\\\").Replace("\"", "\\\"")).Append('"');
                    break;
                case bool b:
                    out_.Append(b ? "true" : "false");
                    break;
                case System.Collections.IDictionary map:
                    out_.Append('{');
                    foreach (var key in map.Keys.Cast<object>().Select(k => Convert.ToString(k, CultureInfo.InvariantCulture)!)
                        .OrderBy(k => k, StringComparer.Ordinal))
                    {
                        Walk(key);
                        out_.Append(':');
                        Walk(map[key]);
                        out_.Append(',');
                    }
                    out_.Append('}');
                    break;
                case System.Collections.IEnumerable list:
                    out_.Append('[');
                    foreach (var item in list)
                    {
                        Walk(item);
                        out_.Append(',');
                    }
                    out_.Append(']');
                    break;
                case IConvertible n:
                    out_.Append(Convert.ToDecimal(n, CultureInfo.InvariantCulture).ToString(CultureInfo.InvariantCulture)
                        .TrimEnd('0').TrimEnd('.'));
                    break;
                default:
                    Walk(v.ToString());
                    break;
            }
        }
        Walk(val);
        return out_.ToString();
    }

    // A match as a token holds it, without what holds itself, which no call sends.
    private static Dictionary<string, object?> Sendable(object? match) =>
        (match as Dictionary<string, object?> ?? new Dictionary<string, object?>())
            .Where(kv => SdkUtility.RingAt(SdkUtility.SentForm(kv.Value)) == null)
            .ToDictionary(kv => kv.Key, kv => kv.Value);

    private static long? Whole(object? n) => n switch
    {
        int i => i,
        long l when Math.Abs(l) <= SdkUtility.MaxSafeInteger => l,
        double d when double.IsFinite(d) && d == Math.Truncate(d) && Math.Abs(d) <= SdkUtility.MaxSafeInteger => (long)d,
        _ => null,
    };

    private static ProjectNameError Invalid(Context ctx, string why) =>
        ctx.MakeError("binary_resume_invalid", "The resume token does not fit this download: " + why + ".");

    // A token the caller kept, checked against the call that would use it.
    public Dictionary<string, object?> Check(Context ctx, object? given, string entity, object? match, string slot)
    {
        if (given is not Dictionary<string, object?> token || !"resume".Equals(token.GetValueOrDefault("binary$")))
        {
            throw Invalid(ctx, "it is not a resume token");
        }
        if (!entity.Equals(token.GetValueOrDefault("entity")) || !slot.Equals(token.GetValueOrDefault("slot")))
        {
            throw Invalid(ctx, "it is for another entity or slot");
        }
        var theirs = token.GetValueOrDefault("match") ?? new Dictionary<string, object?>();
        var mine = Sendable(match);
        // The token an error carries is a cleaned copy, its match too.
        if (Canonical(theirs) != Canonical(mine) && Canonical(theirs) != Canonical(ctx.Utility?.Clean(ctx, mine)))
        {
            throw Invalid(ctx, "it is for another record");
        }
        if (!Strong(token.GetValueOrDefault("etag")))
        {
            throw Invalid(ctx, "it holds no strong validator");
        }
        if (Whole(token.GetValueOrDefault("offset")) is not long offset ||
            Whole(token.GetValueOrDefault("size")) is not long size || offset < 1 || size <= offset)
        {
            throw Invalid(ctx, "its offset is not within its size");
        }
        if (token.GetValueOrDefault("sha256") is not string sha || !Sha256Value.IsMatch(sha))
        {
            throw Invalid(ctx, "it does not bind its partial file's content");
        }
        return new Dictionary<string, object?>
        {
            ["binary$"] = "resume",
            ["entity"] = token["entity"],
            ["match"] = Voxgig.Struct.StructUtils.Clone(theirs),
            ["slot"] = token["slot"],
            ["part"] = Convert.ToString(token.GetValueOrDefault("part"), CultureInfo.InvariantCulture),
            ["offset"] = offset,
            ["size"] = size,
            ["etag"] = token["etag"],
            ["sha256"] = sha,
        };
    }

    public void Receive(BinaryResumeEnv env, Context ctx, Response response, Dictionary<string, object?> transfer,
        BinaryExpect expect, IBinaryPartSink out_)
    {
        new Run(env, ctx, response, transfer, expect, out_).Receive();
    }

    // One Save()'s receive step, its state carried across attempts.
    private sealed class Run
    {
        private readonly BinaryResumeEnv _env;
        private readonly Context _ctx;
        private readonly Dictionary<string, object?> _transfer;
        private readonly IBinaryPartSink _out;
        private readonly bool _restart;
        private readonly long _attempts;
        private readonly Dictionary<string, object?>? _from;
        private readonly ConditionalWeakTable<Exception, object> _shorts = new();

        private Response _res;
        private BinaryExpect _expect;
        private string _etag;
        private long? _total;
        private string? _algorithm;
        private string? _value;
        private long _offset;
        private IBinaryHasher? _hash;
        // A continuation's own digest: of its part, never of the file.
        private (string Algorithm, string Value)? _partDigest;
        private IBinaryHasher? _partHash;

        public Run(BinaryResumeEnv env, Context ctx, Response response, Dictionary<string, object?> transfer,
            BinaryExpect expect, IBinaryPartSink out_)
        {
            _env = env;
            _ctx = ctx;
            _transfer = transfer;
            _out = out_;
            _from = transfer.GetValueOrDefault("resumeFrom") as Dictionary<string, object?>;
            // A range the caller asked for is one answer, never resumed.
            _attempts = transfer.GetValueOrDefault("range") != null && _from == null ? 1 :
                SdkUtility.NumericOption(env.Options.GetValueOrDefault("attempts"), Attempts, 1);
            _restart = !Equals(env.Options.GetValueOrDefault("restart"), false);
            _res = response;
            _expect = expect;
            _etag = Header(response, "etag").Trim();
            _total = expect.Length;
            _algorithm = expect.Algorithm;
            _value = expect.Value;
        }

        private IBinaryHasher? Hasher(string? algorithm) =>
            algorithm == null || _env.Hasher == null ? null : _env.Hasher(algorithm);

        private bool Cancelled() => _ctx.Ctrl.Cancelled;

        // An answer the loop leaves behind is let go as it is replaced.
        private void Answer(Response next)
        {
            if (!ReferenceEquals(_res, next))
            {
                _env.CancelBody(_res);
            }
            _res = next;
        }

        private static string? Code(Exception? err) => (err as ProjectNameError)?.Code;

        // A final failure: the partial kept with its token where the caller
        // asked and a resume could continue it, else removed.
        private Exception Fail(Exception failure)
        {
            var err = SdkUtility.BodyFailure(_ctx, failure, _offset, _total);
            _env.CancelBody(_res);
            // A partial is kept only while it holds exactly the bytes its token binds.
            var keep = Equals(_transfer.GetValueOrDefault("keepPartial"), true) && 0 < _offset &&
                _offset == _out.Size && Strong(_etag) && _total != null && _offset < _total &&
                "binary_digest_mismatch" != err.Code;
            if (keep)
            {
                _out.Keep();
                var token = new Dictionary<string, object?>
                {
                    ["binary$"] = "resume",
                    ["entity"] = _env.Entity,
                    ["match"] = Voxgig.Struct.StructUtils.Clone(Sendable(_env.Match)),
                    ["slot"] = _transfer.GetValueOrDefault("slot"),
                    ["part"] = _out.Part,
                    ["offset"] = _offset,
                    ["size"] = _total,
                    ["etag"] = _etag,
                    ["sha256"] = _out.Sha256(),
                };
                _env.KeepToken(token);
                err.Resume = Voxgig.Struct.StructUtils.Clone(token) as Dictionary<string, object?>;
            }
            else
            {
                _out.Abort();
                _env.DropToken(_out.Part);
            }
            return err;
        }

        private ProjectNameError NotBase64(string algorithm) =>
            _ctx.MakeError("binary_digest_mismatch", "The server's " + algorithm + " digest is not a base64 value.");

        // The Content-Digest a continuation offers, checked over its own bytes.
        private void PartOf(Response answer)
        {
            var offered = "" != SdkUtility.ContentCoding(answer.Headers) || _env.Hasher == null ? null :
                _env.OfferedDigest(Header(answer, "content-digest"));
            if (offered is { Invalid: true } bad)
            {
                throw Fail(NotBase64(bad.Algorithm));
            }
            _partDigest = offered is { } o ? (o.Algorithm, o.Value) : null;
            _partHash = Hasher(_partDigest?.Algorithm);
        }

        // A whole answer (a 200) replaces whatever the partial held.
        private void Whole(Response answer, BinaryExpect ex)
        {
            _out.Truncate();
            _offset = 0;
            _total = ex.Length;
            _algorithm = ex.Algorithm;
            _value = ex.Value;
            _etag = Header(answer, "etag").Trim();
        }

        // A token's partial takes only its continuation, or a whole file where a
        // restart is allowed; anything else leaves it as it was.
        private void FromToken(Dictionary<string, object?> from)
        {
            var fo = Convert.ToInt64(from["offset"]);
            var fs = Convert.ToInt64(from["size"]);
            var fe = from["etag"] as string ?? "";
            if (Continues(_res, fo, fs, fe) != null)
            {
                _offset = fo;
                _total = fs;
                var digest = _expect.Coded ? null : _env.OfferedDigest(Header(_res, "repr-digest"));
                if (digest is { Invalid: true } bad)
                {
                    throw Fail(NotBase64(bad.Algorithm));
                }
                _algorithm = _env.Hasher == null ? null : digest?.Algorithm;
                _value = _env.Hasher == null ? null : digest?.Value;
                // Only a digest of the whole file can stand for it.
                if (_algorithm == null && Equals(_env.Options.GetValueOrDefault("requireDigest"), true))
                {
                    _env.CancelBody(_res);
                    _out.Keep();
                    throw _ctx.MakeError("binary_digest_required", "The server offered no digest of the whole " +
                        "file with the rest of it, and this SDK requires one (option " +
                        SdkOption.FeaturePath("binary", "requireDigest") + ").");
                }
                PartOf(_res);
                _transfer["restarted"] = false;
            }
            else if (206 == _res.Status || !_restart)
            {
                _env.CancelBody(_res);
                _out.Keep();
                throw 206 == _res.Status ? Invalid(_ctx, "the server answered a range other than the rest of " +
                    "the file") : _etag != fe ? _ctx.MakeError("binary_changed", "The file changed since the " +
                    "partial was kept.") : Invalid(_ctx, "the server answered the whole file where the rest " +
                    "was asked for");
            }
            else
            {
                try
                {
                    Whole(_res, _expect);
                }
                catch (Exception err)
                {
                    throw Fail(err);
                }
                _transfer["restarted"] = true;
            }
        }

        // One answer's body appended to the partial: null when it is whole. The
        // answer is let go however its body ends, before the rest is asked for:
        // the transport here cannot cancel a body it handed over.
        private Exception? Drain()
        {
            var answer = _res;
            var tick = _transfer.GetValueOrDefault("tick") as Action<bool>;
            try
            {
                foreach (var chunk in _env.BodyChunks(_ctx, answer))
                {
                    if (0 == chunk.Length)
                    {
                        continue;
                    }
                    if (_total != null && _total < _offset + chunk.Length)
                    {
                        throw _ctx.MakeError("binary_truncated", "The server sent more than the " + _total +
                            " bytes it declared.");
                    }
                    if (_expect.Cap != null && _expect.Cap < _offset + chunk.Length)
                    {
                        throw _ctx.MakeError("binary_too_large", "response: body is longer than " +
                            _expect.CapName + " (" + _expect.Cap + " bytes)");
                    }
                    _hash?.Update(chunk);
                    _partHash?.Update(chunk);
                    _out.Write(chunk);
                    _offset += chunk.Length;
                    _transfer["count"] = _offset;
                    tick?.Invoke(false);
                }
            }
            catch (Exception err)
            {
                return err;
            }
            finally
            {
                _env.CancelBody(answer);
            }
            if (_total != null && _offset != _total)
            {
                var cut = _ctx.MakeError("binary_truncated", "The server sent " + _offset + " of the " + _total +
                    " bytes it declared.");
                _shorts.Add(cut, true);
                return cut;
            }
            return null;
        }

        private bool Resumable(Exception? err) =>
            err != null && (_shorts.TryGetValue(err, out _) || Code(err) is not { } code || !Final.Contains(code)) &&
            !Cancelled();

        // The rest of the file asked again, from what is verified so far,
        // through the transport seam: retry, timeout, netsim and the test mock
        // all apply.
        private object? Again()
        {
            Dictionary<string, object?> def;
            try
            {
                def = _ctx.Utility!.MakeFetchDef(_ctx);
            }
            catch (Exception err)
            {
                return err;
            }
            var headers = new Dictionary<string, object?>();
            if (def.GetValueOrDefault("headers") is Dictionary<string, object?> given)
            {
                foreach (var kv in given)
                {
                    if (!"range".Equals(kv.Key, StringComparison.OrdinalIgnoreCase) &&
                        !"if-range".Equals(kv.Key, StringComparison.OrdinalIgnoreCase))
                    {
                        headers[kv.Key] = kv.Value;
                    }
                }
            }
            headers["range"] = "bytes=" + _offset + "-" + (_total == null ? "" : (_total - 1).ToString());
            headers["if-range"] = _etag;
            def["headers"] = headers;
            try
            {
                var got = _ctx.Utility!.Fetcher(_ctx, def.GetValueOrDefault("url") as string ?? "", def);
                if (got is Dictionary<string, object?> answer)
                {
                    var next = new Response(answer);
                    return next.Err ?? (object)next;
                }
                return got as Exception;
            }
            catch (Exception err)
            {
                return err;
            }
        }

        public void Receive()
        {
            if (_from != null)
            {
                FromToken(_from);
            }

            _hash = Hasher(_algorithm);
            if (_hash != null && 0 < _offset)
            {
                try
                {
                    foreach (var chunk in _out.Read())
                    {
                        _hash.Update(chunk);
                    }
                }
                catch (Exception)
                {
                    // Raised as it is, past Fail(): the answer in hand is still let go.
                    _env.CancelBody(_res);
                    throw;
                }
            }
            _transfer["total"] = _total;
            _transfer["count"] = _offset;

            long attempt = 1;
            _transfer["attempt"] = attempt;
            for (var failure = Drain(); failure != null; failure = Drain())
            {
                if (!Resumable(failure) || 0 == _offset || !Strong(_etag) || _attempts <= attempt)
                {
                    throw Fail(failure);
                }

                while (true)
                {
                    attempt++;
                    _transfer["attempt"] = attempt;
                    var got = Again();
                    if (got is not Response next)
                    {
                        var err = got as Exception;
                        if (_attempts <= attempt || (err != null && !Resumable(err)))
                        {
                            throw Fail(err ?? failure);
                        }
                        continue;
                    }

                    if (206 == next.Status)
                    {
                        Answer(next);
                        var end = Continues(next, _offset, _total, _etag);
                        if (end == null)
                        {
                            throw Fail(_ctx.MakeError("binary_truncated", "The server answered a resume with a " +
                                "range other than the rest of the file."));
                        }
                        _total = end;
                        _transfer["total"] = _total;
                        try
                        {
                            SdkUtility.AnsweredFile(_ctx, next.Headers,
                                !Equals(_env.Options.GetValueOrDefault("identity"), false));
                        }
                        catch (Exception err)
                        {
                            throw Fail(err);
                        }
                        PartOf(next);
                        _transfer["restarted"] = false;
                        break;
                    }

                    if (200 == next.Status)
                    {
                        Answer(next);
                        var answered = Header(next, "etag").Trim();
                        if (!_restart && answered != _etag)
                        {
                            throw Fail(_ctx.MakeError("binary_changed", "The file changed during the download, " +
                                "and this SDK does not restart one (option restart: false)."));
                        }
                        BinaryExpect ex;
                        var asked = _transfer.GetValueOrDefault("range");
                        _transfer.Remove("range");
                        try
                        {
                            ex = _env.Expect(_ctx, next, _transfer);
                        }
                        catch (Exception err)
                        {
                            throw Fail(err);
                        }
                        finally
                        {
                            if (asked != null)
                            {
                                _transfer["range"] = asked;
                            }
                        }
                        _partDigest = null;
                        _partHash = null;
                        try
                        {
                            Whole(next, ex);
                        }
                        catch (Exception)
                        {
                            // Raised as it is, past Fail(): the answer in hand and the
                            // partial are still let go.
                            _env.CancelBody(_res);
                            _out.Abort();
                            _env.DropToken(_out.Part);
                            throw;
                        }
                        _expect = ex;
                        _hash = Hasher(_algorithm);
                        _transfer["total"] = _total;
                        _transfer["count"] = 0L;
                        _transfer["restarted"] = true;
                        break;
                    }

                    Answer(next);
                    throw Fail(_ctx.MakeError("binary_truncated", "The download broke at " + _offset +
                        (_total == null ? "" : " of " + _total) + " bytes, and a resume was answered with status " +
                        next.Status + "."));
                }
            }

            if (_partHash != null && _partHash.Digest() != _partDigest!.Value.Value)
            {
                throw Fail(_ctx.MakeError("binary_digest_mismatch", "The rest of the file does not match its " +
                    _partDigest.Value.Algorithm + " digest."));
            }

            if (_transfer.GetValueOrDefault("info") is not Dictionary<string, object?> info)
            {
                info = new Dictionary<string, object?>();
                _transfer["info"] = info;
            }
            if (_hash != null)
            {
                if (_hash.Digest() != _value)
                {
                    throw Fail(_ctx.MakeError("binary_digest_mismatch", "The file does not match its " +
                        _algorithm + " digest."));
                }
                info["digest"] = new Dictionary<string, object?> { ["algorithm"] = _algorithm, ["verified"] = true };
            }
            else if (_algorithm != null)
            {
                info["digest"] = new Dictionary<string, object?> { ["algorithm"] = _algorithm, ["verified"] = false };
            }

            try
            {
                _out.Commit();
            }
            catch (Exception)
            {
                _out.Abort();
                throw;
            }
            _env.DropToken(_out.Part);
        }
    }
}
