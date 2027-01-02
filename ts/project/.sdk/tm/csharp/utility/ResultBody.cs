// ProjectName SDK utility: resultBody.

using System.Runtime.ExceptionServices;
using System.Text;
using System.Text.Json;

using Voxgig.Struct;

namespace ProjectNameSdk.Util;

public static partial class SdkUtility
{
    internal static Result ResultBodyUtil(Context ctx)
    {
        var response = ctx.Response;
        var result = ctx.Result;

        if (result != null)
        {
            var reader = response == null ? "" : AnswerReader(ctx, result.Status, response.Headers).Reader;
            if (response != null && result.Err == null && response.Err == null && reader is "text" or "file" &&
                ctx.Utility?.Codec?.GetValueOrDefault("raw") is Action<Context> readRaw)
            {
                readRaw(ctx);
                return result;
            }
            if ("failed" == reader && (response?.Stream ?? response?.Body) is Stream)
            {
                var preview = BoundedText(response!, ErrorBodyMax);
                result.Text = preview;
                result.Body = JsonOrNull(preview);
                return result;
            }
            if (response != null && (response.Stream ?? response.Body) != null && result.Err == null &&
                "events" == reader)
            {
                ReadEvents(ctx, response, result);
                return result;
            }
            var read = true;
            if (response?.JsonFunc != null && (response.Body != null || response.JsonOnly))
            {
                try
                {
                    result.Body = response.JsonFunc();
                }
                catch (Exception err)
                {
                    read = false;
                    result.Err = Response.BodyError(ctx, result.Status, result.Headers,
                        ctx.Spec?.Headers, result.Err, err);
                }
            }
            else if (response != null && result.Err != null)
            {
                Release(response);
            }
            if (response?.Body is string text)
            {
                result.Text = text;
            }
            if (response is { Unreadable: true } && read)
            {
                result.Err = Response.UnreadableBody(ctx, result.Status, result.Headers,
                    response.Body, ctx.Spec?.Headers, result.Err);
            }
        }

        return result!;
    }

    // A body's first `max` bytes, or those that came before it failed. Nothing is
    // read past them: a server that has sent them may send no more.
    internal static byte[] Head(object? body, int max)
    {
        if (body is not Stream stream)
        {
            return body == null ? Array.Empty<byte>() : ToBytes(body).Take(max).ToArray();
        }
        var head = new byte[max];
        var count = 0;
        try
        {
            for (var n = 1; 0 < n && count < max; count += Math.Max(0, n))
            {
                n = stream.Read(head, count, max - count);
            }
        }
        catch (Exception)
        {
            // What came before the failure stands.
        }
        finally
        {
            CancelBody(stream);
        }
        return head[..count];
    }

    // A body's first `max` bytes as text; the rest is never read.
    internal static string BoundedText(Response response, int max) =>
        Encoding.UTF8.GetString(Head(response.Stream ?? response.Body, max));

    // What an answer that carries no file says of it: the start of a text body, and
    // none of any other.
    internal static string AnswerDetail(Context ctx, Response response)
    {
        var type = Response.HeaderValue(response.Headers, "content-type");
        var text = "";
        if (Response.IsBinary(null, type))
        {
            Release(response);
        }
        else
        {
            text = BoundedText(response, ErrorBodyMax);
        }
        return "HTTP " + response.Status + ", content-type " + (type == "" ? "none" : type) +
            (string.IsNullOrWhiteSpace(text) ? "" : ", body: " + Response.Preview(ctx, text));
    }

    internal static object? JsonOrNull(string text)
    {
        try
        {
            return ReadJson(text);
        }
        catch (JsonException)
        {
            return null;
        }
    }

    private readonly record struct Reading(string Reader, long Takes);

    // Which reader takes an answer's body, and the most bytes it takes: none of
    // a text whose stated length is past the bound, and of a longer one the byte
    // that refuses it. A raw request reads every answer whole.
    private static Reading AnswerReader(Context ctx, int status, object? headers)
    {
        var raw = "raw".Equals(StructUtils.GetProp(StructUtils.GetProp(ctx.Point, "response"), "kind"));
        if (IsBinaryPoint(ctx))
        {
            return 400 <= status ? new Reading("failed", ErrorBodyMax) : new Reading("file", 0);
        }
        var text = raw && status < 400;
        if (!text && (ctx.Out.ContainsKey("direct") || !IsEventAnswer(ctx, status, headers)))
        {
            return new Reading("json", long.MaxValue);
        }
        var max = MaxBuffer(ctx);
        var (declared, fits) = HeaderInteger(headers, "content-length");
        return new Reading(text ? "text" : "events", !fits || max < declared ? 0 : max + 1);
    }

    // An answer whose body is read now, as far as its reader takes it, and read
    // again by whoever comes next, the failure of this read included. The body
    // is let go once: with the answer, or when lapse is cancelled.
    internal static object? ReadAhead(Context ctx, object? res, CancellationToken lapse)
    {
        var answer = Helpers.ToMapAny(res);
        if (answer == null || lapse.IsCancellationRequested || TextJson.Unread(answer))
        {
            return res;
        }
        var status = Helpers.ToInt(answer.GetValueOrDefault("status"));
        var headers = answer.GetValueOrDefault("headers");
        var (reader, takes) = AnswerReader(ctx, status, headers);
        var source = answer.GetValueOrDefault("stream") as Stream ?? answer.GetValueOrDefault("body") as Stream;
        if (204 == status || 304 == status || 0 == HeaderInteger(headers, "content-length").Value ||
            "file" == reader || (source != null && 0 == takes))
        {
            return res;
        }

        var again = new Dictionary<string, object?>(answer, answer.Comparer);
        if (source != null)
        {
            var held = new HeldBody(source);
            // On its own task: a stream's dispose may wait for the read it would end.
            lapse.Register(() => { _ = Task.Run(() => held.Dispose()); });
            foreach (var name in new[] { "stream", "body" })
            {
                if (ReferenceEquals(source, answer.GetValueOrDefault(name)))
                {
                    again[name] = held;
                }
            }
            if ("json" != reader)
            {
                held.Fill(takes);
                return again;
            }
        }
        if ("text" != reader && Response.HasBody(answer) && answer.GetValueOrDefault("json") is Func<object?> read)
        {
            var value = new Lazy<object?>(read);
            again["json"] = (Func<object?>)(() => value.Value);
            try
            {
                _ = value.Value;
            }
            catch (Exception)
            {
                // The pipeline meets it when it asks for the value.
            }
        }
        return again;
    }

    // What was read of a body, then the failure that came or what is still
    // unread. Its source is let go once.
    private sealed class HeldBody : Stream
    {
        private readonly Stream _source;
        private MemoryStream _ahead = new();
        private Exception? _failed;
        private bool _ended;
        private int _released;

        public HeldBody(Stream source)
        {
            _source = source;
        }

        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => throw new NotSupportedException();
        public override long Position
        {
            get => throw new NotSupportedException();
            set => throw new NotSupportedException();
        }

        public void Fill(long max)
        {
            _ahead = new MemoryStream();
            var chunk = new byte[8192];
            try
            {
                while (!_ended && _ahead.Length < max)
                {
                    var n = _source.Read(chunk, 0, chunk.Length);
                    _ended = n <= 0;
                    _ahead.Write(chunk, 0, Math.Max(0, n));
                }
            }
            catch (Exception err)
            {
                _failed = err;
            }
            _ahead.Position = 0;
        }

        public override int Read(byte[] buffer, int offset, int count)
        {
            var n = _ahead.Read(buffer, offset, count);
            while (0 == n && 0 < count && !_ended)
            {
                if (_failed != null)
                {
                    ExceptionDispatchInfo.Throw(_failed);
                }
                Fill(1);
                n = _ahead.Read(buffer, offset, count);
            }
            return n;
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing && 0 == Interlocked.Exchange(ref _released, 1))
            {
                CancelBody(_source);
            }
            base.Dispose(disposing);
        }

        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }

    // An event stream where the model gives JSON. A list keeps its error: a
    // stream is no list of records.
    private static bool IsEventAnswer(Context ctx, int status, object? headers)
    {
        return "list" != ctx.Op?.Name &&
            !"raw".Equals(StructUtils.GetProp(StructUtils.GetProp(ctx.Point, "response"), "kind")) &&
            IsEventStream(status, headers);
    }

    // An event stream's text as the record. JSON sent under this type is read
    // as JSON. A stream is read once, so its text comes first.
    private static void ReadEvents(Context ctx, Response response, Result result)
    {
        if (response.Stream == null && response.JsonFunc != null)
        {
            try
            {
                result.Body = response.JsonFunc();
            }
            catch (Exception err)
            {
                if (!Response.IsJsonFailure(err))
                {
                    result.Err = Response.ReadError(ctx, response.Status, response.Headers, err);
                    return;
                }
                result.Body = null;
            }
        }
        if (result.Body != null)
        {
            result.Text = response.Body as string;
            return;
        }
        string text;
        try
        {
            text = ReadText(ctx, response);
        }
        catch (ProjectNameError err)
        {
            result.Err = err;
            return;
        }
        result.Text = text;
        result.Body = JsonOrNull(text) ?? new Dictionary<string, object?> { [RawBody] = text };
    }

    // Whether the record is an event stream's text, which no response transform reads.
    internal static bool IsEventRecord(Context ctx)
    {
        return ctx.Response != null && ctx.Result?.Body is Dictionary<string, object?> record &&
            record.GetValueOrDefault(RawBody) is string &&
            IsEventAnswer(ctx, ctx.Result.Status, ctx.Response.Headers);
    }

    // The whole body as text, within the bound.
    internal static string ReadText(Context ctx, Response? response)
    {
        try
        {
            var text = Encoding.UTF8.GetString(ReadBounded(ctx, response, MaxBuffer(ctx), "response_too_large"));
            return text.StartsWith('\uFEFF') ? text.Substring(1) : text;
        }
        catch (Exception err)
        {
            throw Response.ReadError(ctx, response?.Status ?? -1, response?.Headers, err);
        }
    }

    private static void CancelBody(object? body)
    {
        try
        {
            (body as IDisposable)?.Dispose();
        }
        catch (Exception)
        {
        }
    }

    private static ProjectNameError BodyTooLarge(Context ctx, string code, long max, long? declared)
    {
        return ctx.MakeError(code, "response: body " + (declared == null ? "is longer than" :
            "of " + declared + " bytes exceeds") + " " + SdkOption.Path("limit.buffer") + " (" + max + " bytes)");
    }

    // The whole body, refused past the bound: by its declared length before a
    // byte is read, else by the count as it arrives. A file is also held to
    // its declared length, and a read that fails is a truncated transfer.
    internal static byte[] ReadBounded(Context ctx, Response? response, long max, string code, bool file = false)
    {
        object? body = response?.Stream ?? response?.Body;
        var (declared, fits) = HeaderInteger(response?.Headers, "content-length");
        if (!fits)
        {
            CancelBody(body);
            throw ctx.MakeError(code, "response: body declares a length that does not fit a safe integer");
        }

        if (declared != null && max < declared)
        {
            CancelBody(body);
            throw BodyTooLarge(ctx, code, max, declared);
        }
        var length = file ? declared : null;

        byte[] bytes;
        if (body is Stream stream)
        {
            try
            {
                using var out_ = new MemoryStream();
                var chunk = new byte[8192];
                long count = 0;
                while (true)
                {
                    int read;
                    try
                    {
                        read = stream.Read(chunk, 0, chunk.Length);
                    }
                    catch (Exception err) when (file)
                    {
                        throw BodyFailure(ctx, err, count, length);
                    }
                    if (read <= 0)
                    {
                        break;
                    }
                    count += read;
                    if (LengthFailure(ctx, count, length, false) is { } longer)
                    {
                        throw longer;
                    }
                    if (max < count)
                    {
                        throw BodyTooLarge(ctx, code, max, null);
                    }
                    out_.Write(chunk, 0, read);
                }
                bytes = out_.ToArray();
            }
            finally
            {
                CancelBody(stream);
            }
        }
        else
        {
            bytes = body switch
            {
                null => Array.Empty<byte>(),
                string text => Encoding.UTF8.GetBytes(text),
                _ when IsBytes(body) => ToBytes(body),
                _ => Encoding.UTF8.GetBytes(StructUtils.IsNode(body) ? StructUtils.Jsonify(body, 0)
                    : Convert.ToString(body, System.Globalization.CultureInfo.InvariantCulture) ?? ""),
            };
            if (LengthFailure(ctx, bytes.LongLength, length, false) is { } longer)
            {
                throw longer;
            }
            if (max < bytes.LongLength)
            {
                throw BodyTooLarge(ctx, code, max, null);
            }
        }
        if (LengthFailure(ctx, bytes.LongLength, length, true) is { } shorter)
        {
            throw shorter;
        }
        return bytes;
    }
}
