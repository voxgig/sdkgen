// ProjectName SDK codec: raw - a response body that is not JSON, read to a bound.

using System.Text;
using System.Text.RegularExpressions;

using Voxgig.Struct;

namespace ProjectNameSdk.Util;

public static partial class SdkUtility
{
    private static void RawCancel(object? body)
    {
        try
        {
            (body as IDisposable)?.Dispose();
        }
        catch (Exception)
        {
        }
    }

    private static ProjectNameError RawTooLarge(Context ctx, string code, long max, long? declared)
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
            RawCancel(body);
            throw ctx.MakeError(code, "response: body declares a length that does not fit a safe integer");
        }

        if (declared != null && max < declared)
        {
            RawCancel(body);
            throw RawTooLarge(ctx, code, max, declared);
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
                        throw RawTooLarge(ctx, code, max, null);
                    }
                    out_.Write(chunk, 0, read);
                }
                bytes = out_.ToArray();
            }
            finally
            {
                RawCancel(stream);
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
                throw RawTooLarge(ctx, code, max, null);
            }
        }
        if (LengthFailure(ctx, bytes.LongLength, length, true) is { } shorter)
        {
            throw shorter;
        }
        return bytes;
    }

    // Only a 200, or a 206 to a range, carries a file; any other status is
    // its own error, before a byte is taken.
    internal static void FileStatus(Context ctx, Response response, bool ranged)
    {
        var status = response.Status;
        if (200 != status && !(206 == status && ranged))
        {
            RawCancel(response.Stream ?? response.Body);
            throw ctx.MakeError("request_status", "request: " + status + ": " + response.StatusText);
        }
    }

    // A raw success body: text into the record under `$body`, and as the
    // result's text; bytes only into a binary handle's read, never into the record.
    internal static void ReadRawUtil(Context ctx)
    {
        var response = ctx.Response;
        var result = ctx.Result!;
        var transfer = ctx.Ctrl.Transfer;
        var max = MaxBuffer(ctx);

        if (StructUtils.GetProp(StructUtils.GetProp(ctx.Point, "response"), "binary") is true)
        {
            result.Body = null;
            if (transfer?.GetValueOrDefault("receive") is Action<Context, Response> receive && response != null)
            {
                receive(ctx, response);
            }
            else if (transfer != null && "read".Equals(transfer.GetValueOrDefault("direction")) &&
                response != null)
            {
                FileStatus(ctx, response, false);
                try
                {
                    AnsweredFile(ctx, response.Headers, true);
                }
                catch (Exception)
                {
                    RawCancel(response.Stream ?? response.Body);
                    throw;
                }
                transfer["bytes"] = ReadBounded(ctx, response, max, "binary_too_large", true);
            }
            else
            {
                RawCancel(response?.Body);
            }
            return;
        }

        var read = Encoding.UTF8.GetString(ReadBounded(ctx, response, max, "response_too_large"));
        var text = read.StartsWith('﻿') ? read.Substring(1) : read;
        result.Body = new Dictionary<string, object?>
        {
            [RawBody] = text,
        };
        result.Text = text;
    }
}
