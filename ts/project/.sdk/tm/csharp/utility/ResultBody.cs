// ProjectName SDK utility: resultBody.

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
            if (response != null && result.Err == null && response.Err == null && result.Status < 400 &&
                "raw".Equals(StructUtils.GetProp(StructUtils.GetProp(ctx.Point, "response"), "kind")) &&
                ctx.Utility?.Codec?.GetValueOrDefault("raw") is Action<Context> readRaw)
            {
                readRaw(ctx);
                return result;
            }
            if (response != null && 400 <= result.Status && IsBinaryPoint(ctx) &&
                (response.Stream ?? response.Body) is Stream failed)
            {
                var preview = BoundedText(failed, ErrorBodyMax);
                result.Text = preview;
                result.Body = JsonOrNull(preview);
                return result;
            }
            if (response != null && (response.Stream ?? response.Body) != null && result.Err == null &&
                IsEventAnswer(ctx, result.Status, response.Headers))
            {
                ReadEvents(ctx, response, result);
                return result;
            }
            if (response?.JsonFunc != null && response.Body != null)
            {
                result.Body = response.JsonFunc();
            }
            else if (response != null && result.Err != null)
            {
                Release(response);
            }
            if (response?.Body is string text)
            {
                result.Text = text;
            }
            if (response is { Unreadable: true })
            {
                result.Err = Response.UnreadableBody(ctx, result.Status, result.Headers,
                    response.Body, ctx.Spec?.Headers, result.Err);
            }
        }

        return result!;
    }

    private static object? JsonOrNull(string text)
    {
        try
        {
            return JsonToNative(JsonSerializer.Deserialize<JsonElement>(text));
        }
        catch (JsonException)
        {
            return null;
        }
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
            catch (Exception)
            {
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
        catch (ProjectNameError refused)
        {
            result.Err = refused;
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
        var text = Encoding.UTF8.GetString(ReadBounded(ctx, response, MaxBuffer(ctx), "response_too_large"));
        return text.StartsWith('\uFEFF') ? text.Substring(1) : text;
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
