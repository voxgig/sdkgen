// ProjectName SDK utility: fetcher - the default HttpClient transport,
// mode/test blocking, and the injectable system.fetch override.

using System.IO.Compression;
using System.Net;
using System.Net.Http;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

using Voxgig.Struct;

namespace ProjectNameSdk.Util;

public static partial class SdkUtility
{
    // Cookies OFF on every handler. The clients are process-wide, so a
    // CookieContainer would send one call's Set-Cookie on the next, under a
    // different credential — and .NET ADDS container cookies to a request
    // that already carries a Cookie header, which an `apiKey in: cookie`
    // scheme does. Pooling is the handler's own and is unaffected. No handler
    // follows a redirect: DefaultHttpFetch does. A gzip or deflate body is
    // decoded, which .NET leaves to the handler to ask for: a server may
    // compress its answer whatever the request asked for.
    private static HttpClientHandler CookielessHandler() =>
        new HttpClientHandler
        {
            AllowAutoRedirect = false,
            UseCookies = false,
            AutomaticDecompression = DecompressionMethods.GZip | DecompressionMethods.Deflate,
        };

    // HttpClient reads the body of a record request whole before it answers.
    // Whoever sent the request sees the headers first, and may take the body
    // from it unread.
    private sealed class ArrivalHandler : DelegatingHandler
    {
        public static readonly HttpRequestOptionsKey<Action<HttpResponseMessage>> Arrived = new("arrived");

        public ArrivalHandler(HttpMessageHandler inner) : base(inner)
        {
        }

        protected override HttpResponseMessage Send(HttpRequestMessage req, CancellationToken token)
        {
            var resp = base.Send(req, token);
            if (req.Options.TryGetValue(Arrived, out var arrived))
            {
                arrived(resp);
            }
            return resp;
        }
    }

    private static readonly HttpClient DefaultHttpClient = new(new ArrivalHandler(CookielessHandler()));

    // The same for a request that carries a file, over a connection that can
    // answer an upload early, and with no trace header on a bare one. A file
    // transfer is sent and read as the bytes are stored: no decoding, so the
    // binary feature sees an encoded answer and refuses it.
    private static SocketsHttpHandler FileHandler(bool transfer, bool bare)
    {
        var handler = new SocketsHttpHandler
        {
            AllowAutoRedirect = false,
            UseCookies = false,
            AutomaticDecompression = transfer ? DecompressionMethods.None
                : DecompressionMethods.GZip | DecompressionMethods.Deflate,
            ConnectCallback = KeptStream.Connect,
        };
        if (bare)
        {
            handler.ActivityHeadersPropagator = null;
        }
        return handler;
    }

    private static readonly HttpClient TransferHttpClient = Sending(FileHandler(true, false), true);

    // A file transfer's connect and idle limits replace HttpClient's deadline on
    // the whole exchange, which a large file would outlast; a record request keeps it.
    private static HttpClient Sending(HttpMessageHandler handler, bool transfer)
    {
        var client = new HttpClient(new ArrivalHandler(handler));
        if (transfer)
        {
            client.Timeout = Timeout.InfiniteTimeSpan;
        }
        return client;
    }

    // Clients cached per proxy URL (see the proxy feature's fetchdef annotation),
    // TLS trust and what they carry.
    private static readonly Dictionary<string, HttpClient> HttpClients = new();

    private static HttpClient ClientFor(Dictionary<string, object?> fetchdef, (string Pin, string Ca)? trust,
        bool filed)
    {
        var proxy = fetchdef.TryGetValue("proxy", out var raw) && raw is string given ? given : "";
        var transfer = fetchdef.GetValueOrDefault("transfer") != null;
        var bare = IsBare(fetchdef);
        filed = filed || transfer || bare;
        if (proxy == "" && trust == null && !bare && filed == transfer)
        {
            return transfer ? TransferHttpClient : DefaultHttpClient;
        }
        var key = string.Join("\n", proxy, trust?.Pin, trust?.Ca, filed, transfer, bare);
        lock (HttpClients)
        {
            if (!HttpClients.TryGetValue(key, out var client))
            {
                var check = trust is (string pin, string ca) ? TrustCheck(pin, ca) : null;
                var through = proxy == "" ? null : new WebProxy(proxy);
                client = Sending(filed ? Trusting(FileHandler(transfer, bare), through, check)
                    : Trusting(CookielessHandler(), through, check), transfer);
                HttpClients[key] = client;
            }
            return client;
        }
    }

    private static HttpMessageHandler Trusting(HttpClientHandler handler, WebProxy? through,
        Func<object?, X509Certificate2?, X509Chain?, SslPolicyErrors, bool>? check)
    {
        handler.Proxy = through;
        if (check != null)
        {
            handler.ServerCertificateCustomValidationCallback = check;
        }
        return handler;
    }

    private static HttpMessageHandler Trusting(SocketsHttpHandler handler, WebProxy? through,
        Func<object?, X509Certificate2?, X509Chain?, SslPolicyErrors, bool>? check)
    {
        handler.Proxy = through;
        if (check != null)
        {
            handler.SslOptions.RemoteCertificateValidationCallback = (sender, cert, chain, errors) => check(sender,
                cert as X509Certificate2 ?? (cert == null ? null : new X509Certificate2(cert)), chain, errors);
        }
        return handler;
    }

    // HttpClient reads an answer once it has written the whole request, and never
    // where a write fails, as it does once the server has answered an upload and
    // closed. What is written from then on is dropped instead, and where no answer
    // waits, the read of it fails as the write did.
    private sealed class KeptStream : Stream
    {
        private readonly NetworkStream _inner;
        private volatile IOException? _broke;

        // Whether the last write of this thread went nowhere, for what reads the body.
        [ThreadStatic]
        public static bool Lost;

        private KeptStream(Socket socket)
        {
            _inner = new NetworkStream(socket, true);
        }

        public static async ValueTask<Stream> Connect(SocketsHttpConnectionContext context, CancellationToken token)
        {
            var socket = new Socket(SocketType.Stream, ProtocolType.Tcp) { NoDelay = true };
            try
            {
                await socket.ConnectAsync(context.DnsEndPoint, token).ConfigureAwait(false);
                return new KeptStream(socket);
            }
            catch
            {
                socket.Dispose();
                throw;
            }
        }

        private bool Broke(Exception err)
        {
            _broke = err as IOException;
            return _broke != null;
        }

        private int Came(int n) => 0 == n && _broke is { } broke ? throw new IOException(broke.Message, broke) : n;

        public override void Write(ReadOnlySpan<byte> buffer)
        {
            try
            {
                if (_broke == null)
                {
                    _inner.Write(buffer);
                }
            }
            catch (IOException err) when (Broke(err))
            {
            }
            Lost = _broke != null;
        }

        public override async ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken token = default)
        {
            try
            {
                if (_broke == null)
                {
                    await _inner.WriteAsync(buffer, token).ConfigureAwait(false);
                }
            }
            catch (IOException err) when (Broke(err))
            {
            }
        }

        public override int Read(Span<byte> buffer)
        {
            try
            {
                return Came(_inner.Read(buffer));
            }
            catch (IOException) when (_broke != null)
            {
                return Came(0);
            }
        }

        public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken token = default)
        {
            try
            {
                return Came(await _inner.ReadAsync(buffer, token).ConfigureAwait(false));
            }
            catch (IOException) when (_broke != null)
            {
                return Came(0);
            }
        }

        public override void Write(byte[] buffer, int offset, int count) => Write(buffer.AsSpan(offset, count));

        public override Task WriteAsync(byte[] buffer, int offset, int count, CancellationToken token) =>
            WriteAsync(buffer.AsMemory(offset, count), token).AsTask();

        public override int Read(byte[] buffer, int offset, int count) => Read(buffer.AsSpan(offset, count));

        public override Task<int> ReadAsync(byte[] buffer, int offset, int count, CancellationToken token) =>
            ReadAsync(buffer.AsMemory(offset, count), token).AsTask();

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                _inner.Dispose();
            }
            base.Dispose(disposing);
        }

        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => true;
        public override void Flush() { }
        public override Task FlushAsync(CancellationToken token) => Task.CompletedTask;
        public override long Length => throw new NotSupportedException();
        public override long Position
        {
            get => throw new NotSupportedException();
            set => throw new NotSupportedException();
        }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
    }

    // A body that is a file, in pieces: each that a file transfer holds in memory
    // is told to its clock, and no more is read once its connection is lost.
    // HttpClient takes it once: a stream cannot be sent again from its start.
    private sealed class PiecedContent : HttpContent
    {
        private readonly Stream _body;
        private readonly long? _size;
        private readonly Action? _moved;
        private bool _taken;

        public PiecedContent(Stream body)
        {
            _body = body;
        }

        public PiecedContent(byte[] body, TransferClock? clock)
        {
            _body = new MemoryStream(body, false);
            _size = body.LongLength;
            _moved = clock?.Moved;
        }

        protected override bool TryComputeLength(out long length)
        {
            length = _size ?? 0;
            return _size != null;
        }

        protected override void SerializeToStream(Stream stream, TransportContext? context, CancellationToken token)
        {
            if (_taken)
            {
                throw new InvalidOperationException("The body of a request is sent once.");
            }
            _taken = true;
            KeptStream.Lost = false;
            var piece = new byte[Piece];
            long sent = 0;
            for (int n; !KeptStream.Lost && 0 < (n = _body.Read(piece, 0, piece.Length)); sent += n)
            {
                stream.Write(piece, 0, n);
                _moved?.Invoke();
            }
            // HttpClient counts what was declared, whether or not it goes anywhere.
            for (var left = (Headers.ContentLength ?? 0) - sent; KeptStream.Lost && 0 < left; left -= piece.Length)
            {
                stream.Write(piece, 0, (int)Math.Min(left, piece.Length));
            }
        }

        protected override Task SerializeToStreamAsync(Stream stream, TransportContext? context)
        {
            SerializeToStream(stream, context, CancellationToken.None);
            return Task.CompletedTask;
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                _body.Dispose();
            }
            base.Dispose(disposing);
        }
    }

    // The tls option: a SHA-256 pin, bare or colon-paired, and a PEM trusted
    // as the authority. Empty is unset; null for neither.
    internal static (string Pin, string Ca)? TlsTrust(Context? ctx)
    {
        if (ctx?.Client == null)
        {
            return null;
        }
        var fingerprint = (SdkOption.Option(ctx, SdkOption.OPTION["tls.fingerprint"]) as string ?? "").Trim();
        var ca = (SdkOption.Option(ctx, SdkOption.OPTION["tls.ca"]) as string ?? "").Trim();
        if (fingerprint == "" && ca == "")
        {
            return null;
        }
        var pin = fingerprint.ToLowerInvariant();
        pin = (pin.StartsWith("sha256:", StringComparison.Ordinal) ? pin.Substring(7) : pin).Replace(":", "");
        if (fingerprint != "" && !Regex.IsMatch(pin, "^[0-9a-f]{64}$"))
        {
            throw ctx.MakeError("fetch_tls",
                SdkOption.Path("tls.fingerprint") + " is not a SHA-256 fingerprint of 64 hex digits");
        }
        return (fingerprint == "" ? "" : pin, ca);
    }

    // Verification is replaced, never dropped: under a pin the certificate
    // presented must be the pinned one, which stands in for the trust store,
    // and its name and dates are still checked; a ca is the only authority.
    private static Func<object?, X509Certificate2?, X509Chain?, SslPolicyErrors, bool> TrustCheck(
        string pin, string ca)
    {
        X509Certificate2Collection? roots = null;
        if (ca != "")
        {
            roots = new X509Certificate2Collection();
            roots.ImportFromPem(ca);
        }
        return (_, cert, chain, errors) =>
        {
            if (cert == null || (errors & (SslPolicyErrors.RemoteCertificateNotAvailable |
                SslPolicyErrors.RemoteCertificateNameMismatch)) != 0)
            {
                return false;
            }
            if (roots != null)
            {
                using var anchored = new X509Chain();
                anchored.ChainPolicy.TrustMode = X509ChainTrustMode.CustomRootTrust;
                anchored.ChainPolicy.CustomTrustStore.AddRange(roots);
                anchored.ChainPolicy.RevocationMode = X509RevocationMode.NoCheck;
                if (chain != null)
                {
                    foreach (var element in chain.ChainElements)
                    {
                        anchored.ChainPolicy.ExtraStore.Add(element.Certificate);
                    }
                }
                if (!anchored.Build(cert))
                {
                    return false;
                }
            }
            if (pin == "")
            {
                return true;
            }
            var now = DateTime.Now;
            return pin == Convert.ToHexString(SHA256.HashData(cert.RawData)).ToLowerInvariant() &&
                cert.NotBefore <= now && now <= cert.NotAfter;
        };
    }

    internal static ProjectNameError AbortError(Context? ctx)
    {
        return ctx?.MakeError("request_aborted", "request aborted") ??
            new ProjectNameError("request_aborted", "request aborted", null);
    }

    // A request that failed once its signal was cancelled failed because of it,
    // whatever the transport threw for it.
    internal static Exception AbortError(Context ctx, Exception err) => ctx.Ctrl.Cancelled ? AbortError(ctx) : err;

    internal const string GetOnlyEnv = "VOXGIG_GETONLY_GUARD";

    // A GET-only live run refuses any other method before it is sent. The
    // error names the path alone: the query can carry a credential.
    internal static ProjectNameError? GetOnlyRefusal(string fullurl, string method)
    {
        var upper = method.ToUpperInvariant();
        if (Environment.GetEnvironmentVariable(GetOnlyEnv) != "TRUE" || upper == "GET")
        {
            return null;
        }
        var rest = fullurl;
        var scheme = rest.IndexOf("://", StringComparison.Ordinal);
        if (scheme >= 0)
        {
            rest = Regex.Replace(rest.Substring(scheme + 3), "^[^/?#]*", "");
        }
        var path = rest.Split(new[] { '?', '#' }, 2)[0];
        return new ProjectNameError("fetch_getonly_block",
            "[GET-ONLY GUARD] blocked " + upper + " " + (path == "" ? "/" : path), null);
    }

    // 300 as HttpClient followed it, beside the statuses every target follows.
    private static readonly int[] RedirectStatus = { 300, 301, 302, 303, 307, 308 };
    private const int RedirectMax = 5;
    private static readonly string[] CredentialHeaders =
    {
        "authorization", "cookie", "proxy-authorization",
    };

    // What another origin is not sent: the names every client drops, and
    // whatever the SDK holds as a secret, by its name or by its value. A call
    // with no context is answered from the schema's sensitive names.
    private static bool IsCredential(Context? ctx, string name, object? value)
    {
        return CredentialHeaders.Contains(name.ToLowerInvariant()) ||
            (ctx?.Utility?.CleanSecret ?? CleanSecretUtil)(ctx!, name, value);
    }

    internal static bool SameOrigin(Uri here, Uri next)
    {
        return here.Scheme == next.Scheme && here.Port == next.Port && HostOf(here) == HostOf(next);
    }

    // A host as a URL's origin has it: an international name in its ASCII form.
    private static string HostOf(Uri url) =>
        (UriHostNameType.IPv6 == url.HostNameType ? url.Host : url.IdnHost).ToLowerInvariant();

    // A reference's scheme, authority, path and query.
    private static readonly Regex Reference = new(
        @"^(?:([a-z][a-z0-9+.-]*):)?(?:[/\\]{2}([^/\\?#]*))?([^?#]*)(\?[^#]*)?(?:#.*)?\z",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Singleline);

    private static readonly Regex UserNamed = new("^[^:/]+://[^/?]*@", RegexOptions.CultureInvariant);

    // A URL, or a reference from another one, with its text as a browser reads
    // it, or null for none. System.Uri rewrites what it is given, `%7E` to `~`, as
    // no signature over it allows. An http URL without its two slashes is none.
    internal static Uri? ReadUrl(Uri? from, string? text)
    {
        var said = Reference.Match(Regex.Replace(text ?? "", "^[\0- ]+|[\0- ]+\\z|[\t\n\r]", ""));
        var scheme = (said.Groups[1].Success ? said.Groups[1].Value : from?.Scheme ?? "").ToLowerInvariant();
        if (scheme != Uri.UriSchemeHttp && scheme != Uri.UriSchemeHttps)
        {
            return "" == scheme ? null : said.Groups[1].Success
                ? Uri.TryCreate(said.Value, UriKind.Absolute, out var other) ? other : null
                : Uri.TryCreate(from!, said.Value, out var along) ? along : null;
        }

        var user = "";
        var at = from;
        var path = Escaped(said.Groups[3].Value.Replace('\\', '/'), "\"<>^`{}");
        var query = Escaped(said.Groups[4].Value, "\"'<>");
        if (said.Groups[2].Success)
        {
            var named = said.Groups[2].Value;
            user = named.Substring(0, named.LastIndexOf('@') + 1);
            if (!Uri.TryCreate(scheme + "://" + named.Substring(user.Length) + "/", UriKind.Absolute, out at))
            {
                return null;
            }
        }
        else if (said.Groups[1].Success)
        {
            return null;
        }
        else
        {
            user = "" == from!.UserInfo ? "" : from.UserInfo + "@";
            query = "" == path + query ? from.Query : query;
            path = path.StartsWith('/') ? path : "" == path ? from.AbsolutePath
                : from.AbsolutePath.Substring(0, from.AbsolutePath.LastIndexOf('/') + 1) + path;
        }
        return "" != at!.Host && Uri.TryCreate(scheme + "://" + user + HostOf(at) +
            (at.IsDefaultPort ? "" : ":" + at.Port) + Dotless(path) + query,
            new UriCreationOptions { DangerousDisablePathAndQueryCanonicalization = true }, out var made) ? made : null;
    }

    private static bool NamesUser(Uri url) => UserNamed.IsMatch(url.OriginalString);

    private static string Escaped(string text, string refused)
    {
        var out_ = new StringBuilder();
        foreach (var one in Encoding.UTF8.GetBytes(text))
        {
            out_.Append(one <= ' ' || 0x7f <= one || refused.Contains((char)one)
                ? "%" + one.ToString("X2") : ((char)one).ToString());
        }
        return out_.ToString();
    }

    private static string Dotless(string path)
    {
        var kept = new List<string>();
        var parts = (path.StartsWith('/') ? path.Substring(1) : path).Split('/');
        for (var i = 0; i < parts.Length; i++)
        {
            var part = parts[i].Replace("%2e", ".", StringComparison.OrdinalIgnoreCase);
            if (".." == part && 0 < kept.Count)
            {
                kept.RemoveAt(kept.Count - 1);
            }
            if (part is not (".." or "."))
            {
                kept.Add(parts[i]);
            }
            else if (i == parts.Length - 1)
            {
                kept.Add("");
            }
        }
        return "/" + string.Join("/", kept);
    }

    // Left to follow, HttpClient sends another origin every header but
    // Authorization, and a 307's body with them. Followed here instead: each
    // hop passes the GET-only guard; past RedirectMax hops, or where a body
    // would go to another origin, the 3xx is the answer.
    internal static Dictionary<string, object?> DefaultHttpFetch(
        string fullurl, Dictionary<string, object?> fetchdef, Context? ctx = null, TransferClock? clock = null)
    {
        // "manual" (set by the station feature's middleware under a hosts
        // policy) is answered by the 3xx, like any other response.
        var manual = "manual".Equals(fetchdef.GetValueOrDefault("redirect"));
        var trust = TlsTrust(ctx);
        var url = fullurl;
        var def = fetchdef;
        var left = false;

        for (var hops = 0; ; hops++)
        {
            var method = def.GetValueOrDefault("method") is string given && given != "" ? given : "GET";
            var refused = GetOnlyRefusal(url, method);
            if (refused != null)
            {
                throw refused;
            }

            var own = trust != null && TrustHolds(ctx, url, fullurl, def);
            var res = SendOnce(url, method, def, own ? trust : null, ctx, clock);
            if (manual || RedirectMax <= hops || res["status"] is not int status ||
                !RedirectStatus.Contains(status) ||
                StructUtils.GetProp(res["headers"], "location") is not string location ||
                ReadUrl(null, url) is not { } here || ReadUrl(here, location) is not { } next)
            {
                return res;
            }

            // As HttpClient rewrote it: a 303, and any other but a 307 or 308
            // answering a POST, become a GET without the body.
            method = method.ToUpperInvariant();
            var toget = 303 == status ? "HEAD" != method && "GET" != method
                : "POST" == method && 307 != status && 308 != status;
            var cross = !SameOrigin(here, next);
            // A credential crosses origins only between two of the API's own.
            var link = LinkOf(ctx, def);
            var leaves = cross && !(ApiOrigin(ctx, url, link) && ApiOrigin(ctx, next.AbsoluteUri, link));
            var body = toget ? null : def.GetValueOrDefault("body");

            // As HttpClient refused to: from https to any other scheme.
            if (here.Scheme == Uri.UriSchemeHttps && next.Scheme != Uri.UriSchemeHttps)
            {
                return res;
            }

            // A stream is read once, so it cannot be sent again either.
            if (body != null && (cross || body is Stream))
            {
                return res;
            }
            Release(res);

            var headers = new Dictionary<string, object?>();
            if (def.GetValueOrDefault("headers") is Dictionary<string, object?> held)
            {
                foreach (var kv in held)
                {
                    var dropped =
                        (toget && kv.Key.StartsWith("content-", StringComparison.OrdinalIgnoreCase)) ||
                        (leaves && IsCredential(ctx, kv.Key, kv.Value));
                    if (!dropped)
                    {
                        headers[kv.Key] = kv.Value;
                    }
                }
            }

            def = new Dictionary<string, object?>(def)
            {
                ["method"] = toget ? "GET" : method,
                ["headers"] = headers,
            };
            if (body == null)
            {
                def.Remove("body");
            }
            else
            {
                def["body"] = body;
            }

            // A signature covers one request, so a hop is signed afresh while the
            // chain stays on the API's origins; once it has left them, no hop is
            // signed, and a bare request never is. A hop the GET-only guard refuses
            // is refused unsigned, as it is sent.
            left = left || leaves;
            var signer = IsBare(def) ? null : ctx?.Client?.Signer;
            if (!left && null != signer && null == GetOnlyRefusal(next.AbsoluteUri, (string)def["method"]!))
            {
                def = signer(ctx!, next.AbsoluteUri, def);
            }
            url = next.AbsoluteUri;
        }
    }

    // A body that is not read is let go, whatever carries it, from the answer
    // the transport gave or a Response: a reader held as both its stream and
    // its body is disposed once.
    internal static void Release(object? answer)
    {
        object? stream;
        object? body;
        if (answer is Response response)
        {
            stream = response.Stream;
            body = response.Body;
        }
        else if (answer is Dictionary<string, object?> res)
        {
            stream = res.GetValueOrDefault("stream");
            body = res.GetValueOrDefault("body");
        }
        else
        {
            return;
        }
        LetGo(stream);
        if (!ReferenceEquals(body, stream))
        {
            LetGo(body);
        }
    }

    private static void LetGo(object? body)
    {
        try
        {
            (body as IDisposable)?.Dispose();
        }
        catch (Exception)
        {
        }
    }

    private static readonly int[] FileRedirect = { 301, 302, 307, 308 };

    // A transfer, or a request whose body was built from a binary source.
    private static bool Governed(Context? ctx, Dictionary<string, object?> fetchdef)
    {
        return TransferOf(ctx, fetchdef) != null || CarriesFile(ctx);
    }

    private static bool CarriesFile(Context? ctx)
    {
        return 0 < (ctx?.Sources?.Count ?? 0);
    }

    // Whether a request's body is a file, its operation's or one written by a link.
    private static bool SendsFile(Context? ctx, Dictionary<string, object?> fetchdef)
    {
        return CarriesFile(ctx) || (fetchdef.GetValueOrDefault("body") != null &&
            "write".Equals(TransferOf(ctx, fetchdef)?.GetValueOrDefault("direction")));
    }

    // Followed here, whatever fetch sends the request, for a transfer or a
    // request carrying a file: each hop passes the transfer's rule and the
    // GET-only guard; a redirect the fetch followed itself is refused, and one
    // that leaves a file behind is never the answer.
    private static object? FollowRedirects(Context ctx,
        Func<Context, string, Dictionary<string, object?>, object?> fetch,
        string fullurl, Dictionary<string, object?> fetchdef)
    {
        var current = fullurl;
        var def = new Dictionary<string, object?>(fetchdef) { ["redirect"] = "manual" };
        var left = false;

        for (var hops = 0; ; hops++)
        {
            var got = fetch(ctx, current, def);
            if (got is not Dictionary<string, object?> res)
            {
                return got;
            }
            var status = Helpers.ToInt(res.GetValueOrDefault("status"));
            ProjectNameError Refuse(string why)
            {
                Release(res);
                return RedirectRefused(ctx, status, why);
            }

            if (true.Equals(res.GetValueOrDefault("redirected")) ||
                (res.GetValueOrDefault("url") is string final && "" != final &&
                    OriginOf(final) != OriginOf(current)))
            {
                throw Refuse("the transport followed a redirect itself");
            }

            var filed = TransferOf(ctx, def) == null && CarriesFile(ctx) && FileRedirect.Contains(status);
            var location = Response.HeaderValue(res.GetValueOrDefault("headers"), "location");
            if ("" == location || !RedirectStatus.Contains(status) || 300 == status || RedirectMax <= hops)
            {
                if (!filed)
                {
                    return res;
                }
                throw Refuse("" == location ? "it names no location" : "it is past the redirect limit");
            }

            if (ReadUrl(null, current) is not { } here || ReadUrl(here, location) is not { } next)
            {
                if (!filed)
                {
                    return res;
                }
                throw Refuse("its location is not a URL");
            }

            // As the platform does: a 303, or a 301 or 302 to a POST, becomes a GET.
            var method = (def.GetValueOrDefault("method") as string is { Length: > 0 } m ? m : "GET")
                .ToUpperInvariant();
            var toget = 303 == status ? "HEAD" != method && "GET" != method
                : "POST" == method && 307 != status && 308 != status;
            var cross = !SameOrigin(here, next);
            // A credential crosses origins only between two of the API's own.
            var link = LinkOf(ctx, def);
            var leaves = cross && !(ApiOrigin(ctx, current, link) && ApiOrigin(ctx, next.AbsoluteUri, link));
            var body = toget ? null : def.GetValueOrDefault("body");

            if (toget && 303 != status && SendsFile(ctx, def))
            {
                throw Refuse("it would send the request again without its file");
            }

            var transfer = TransferOf(ctx, def);
            if (transfer == null && body != null && CarriesFile(ctx))
            {
                transfer = new Dictionary<string, object?> { ["direction"] = "write" };
            }
            if (transfer != null)
            {
                if (cross)
                {
                    RegisterCapability(ctx, next);
                }
                var resent = body == null ? (Body: (object?)null, Spent: false) : ResendBody(def);
                var why = HopRefusal(ctx, transfer, def, here, next) ??
                    (resent.Spent ? "its body, a stream, cannot be sent again" : null);
                if (why != null)
                {
                    throw Refuse(why);
                }
                body = resent.Body;
            }
            else if (body != null && (cross || body is Stream))
            {
                return res;
            }

            var headers = new Dictionary<string, object?>();
            if (def.GetValueOrDefault("headers") is Dictionary<string, object?> held)
            {
                foreach (var kv in held)
                {
                    var dropped =
                        (toget && kv.Key.StartsWith("content-", StringComparison.OrdinalIgnoreCase)) ||
                        (leaves && IsCredential(ctx, kv.Key, kv.Value));
                    if (!dropped)
                    {
                        headers[kv.Key] = kv.Value;
                    }
                }
            }

            var nextdef = new Dictionary<string, object?>(def)
            {
                ["method"] = toget ? "GET" : method,
                ["headers"] = headers,
            };
            if (body == null)
            {
                nextdef.Remove("body");
                nextdef.Remove("reopen");
            }
            else
            {
                nextdef["body"] = body;
            }

            var refused = GetOnlyRefusal(next.AbsoluteUri, (string)nextdef["method"]!);
            Release(res);
            if (refused != null)
            {
                throw refused;
            }

            // As in DefaultHttpFetch: a hop is signed afresh while the chain stays
            // on the API's origins, and a bare request never is.
            left = left || leaves;
            var signer = IsBare(def) ? null : ctx?.Client?.Signer;
            if (!left && null != signer)
            {
                nextdef = signer(ctx!, next.AbsoluteUri, nextdef);
            }
            current = next.AbsoluteUri;
            def = nextdef;
        }
    }

    private static bool Redirects(int status, object? headers) =>
        RedirectStatus.Contains(status) && "" != Response.HeaderValue(headers, "location");

    private static Dictionary<string, object?> SendOnce(
        string fullurl, string method, Dictionary<string, object?> fetchdef, (string Pin, string Ca)? trust,
        Context? ctx, TransferClock? clock)
    {
        using var req = ReadUrl(null, fullurl) is { } at ? new HttpRequestMessage(new HttpMethod(method), at)
            : new HttpRequestMessage(new HttpMethod(method), fullurl);

        if (fetchdef.TryGetValue("body", out var braw))
        {
            if (braw is string body && body != "")
            {
                req.Content = new PiecedContent(Encoding.UTF8.GetBytes(body), clock);
                if (!IsBare(fetchdef))
                {
                    req.Content.Headers.TryAddWithoutValidation("Content-Type", "application/json; charset=utf-8");
                }
            }
            else if (braw is byte[] bytes)
            {
                req.Content = new PiecedContent(bytes, clock);
            }
            else if (braw is Stream stream)
            {
                req.Content = new PiecedContent(stream);
            }
            else if (braw is not (null or string))
            {
                throw new ProjectNameError("request_body_encode", Formless(braw), null);
            }
        }

        var hasUA = false;
        if (fetchdef.TryGetValue("headers", out var hraw) &&
            hraw is Dictionary<string, object?> headers)
        {
            foreach (var kv in headers)
            {
                if (kv.Value != null)
                {
                    var sv = HeaderText(kv.Key, kv.Value);
                    if (string.Equals(kv.Key, "user-agent", StringComparison.OrdinalIgnoreCase))
                    {
                        hasUA = true;
                    }
                    if (string.Equals(kv.Key, "content-length", StringComparison.OrdinalIgnoreCase) &&
                        long.TryParse(sv, out var length) && (req.Content != null || 0 == length))
                    {
                        // HttpClient has no place for it but on a body, one of nothing too.
                        req.Content ??= new ByteArrayContent(Array.Empty<byte>());
                        req.Content.Headers.ContentLength = length;
                        continue;
                    }
                    if (string.Equals(kv.Key, "content-type", StringComparison.OrdinalIgnoreCase))
                    {
                        // Content headers live on the content object.
                        req.Content ??= new StringContent("", Encoding.UTF8);
                        req.Content.Headers.Remove("Content-Type");
                        req.Content.Headers.TryAddWithoutValidation("Content-Type", sv);
                        continue;
                    }
                    if (!req.Headers.TryAddWithoutValidation(kv.Key, sv))
                    {
                        // One that .NET counts to the content, as `content-range`.
                        req.Content ??= new ByteArrayContent(Array.Empty<byte>());
                        req.Content.Headers.TryAddWithoutValidation(kv.Key, sv);
                    }
                }
            }
        }
        // Default User-Agent - some CDNs block requests without one. Use the
        // project's agent (main.kit.http.useragent, browser-shaped by default)
        // unless the caller already set one or the request is bare, and record
        // it with the headers the request sent.
        if (!hasUA && !IsBare(fetchdef))
        {
            var agent = "PROJECTUSERAGENT";
            req.Headers.TryAddWithoutValidation("User-Agent", agent);
            if (hraw is Dictionary<string, object?> sent)
            {
                sent["user-agent"] = agent;
            }
        }

        // A bound in milliseconds, for a caller beneath the timeout feature.
        var signal = fetchdef.GetValueOrDefault("signal") is CancellationToken caller
            ? caller : CancellationToken.None;
        using var bound = CancellationTokenSource.CreateLinkedTokenSource(signal);
        if (Helpers.ToInt(fetchdef.GetValueOrDefault("timeout")) is var ms && 0 < ms)
        {
            bound.CancelAfter(ms);
        }

        // A raw response is left unread for the raw codec, which reads it to
        // maxBuffer and disposes it. So is a file's refusal, whose status stands
        // however its text ends; that of a raw text is read here.
        var raw = Unread(ctx, fetchdef);
        // So is an event stream to a JSON call, by the result step, and the body of
        // a redirect, which whoever follows it lets go.
        HttpContent? unread = null;
        if (!raw)
        {
            req.Options.Set(ArrivalHandler.Arrived, answer =>
            {
                var (code, told) = ((int)answer.StatusCode, HeadersOf(answer, answer.Content));
                if (Redirects(code, told) || (ctx != null && "events" == AnswerReader(ctx, code, told).Reader))
                {
                    unread = answer.Content;
                    answer.Content = new ByteArrayContent(Array.Empty<byte>());
                }
            });
        }
        HttpResponseMessage resp;
        try
        {
            resp = ClientFor(fetchdef, trust, CarriesFile(ctx)).Send(req, raw
                ? HttpCompletionOption.ResponseHeadersRead : HttpCompletionOption.ResponseContentRead, bound.Token);
        }
        catch (Exception) when (signal.IsCancellationRequested)
        {
            throw AbortError(ctx);
        }

        var resheaders = HeadersOf(resp, unread ?? resp.Content);
        var status = (int)resp.StatusCode;
        var answer = new Dictionary<string, object?>
        {
            ["status"] = status,
            ["statusText"] = resp.ReasonPhrase ?? "",
            ["headers"] = resheaders,
            // Where the answer came from, which the cost feature checks before it reads a price.
            ["url"] = fullurl,
        };
        if (unread != null || raw && (200 <= status && status < 300 || IsBinaryPoint(ctx) || IsLeg(ctx, fetchdef) ||
            Redirects(status, resheaders)))
        {
            answer["body"] = Decoded((unread ?? resp.Content).ReadAsStream(), resheaders);
            return answer;
        }

        using var held = resp;
        return Told(answer, resp.Content.ReadAsStringAsync().GetAwaiter().GetResult());
    }

    private static bool IsLeg(Context? ctx, Dictionary<string, object?> fetchdef) =>
        TransferOf(ctx, fetchdef)?.GetValueOrDefault("leg") is true;

    // Whether the pipeline reads a request's answer itself: a raw one, and each
    // at a link, whose operation answers JSON.
    private static bool Unread(Context? ctx, Dictionary<string, object?> fetchdef) => IsLeg(ctx, fetchdef) ||
        "raw".Equals(StructUtils.GetProp(StructUtils.GetProp(ctx?.Point, "response"), "kind"));

    // An answer with its body's text and the JSON in it.
    private static Dictionary<string, object?> Told(Dictionary<string, object?> answer, string text)
    {
        object? json = null;
        var unreadable = false;
        try
        {
            json = ReadJson(text);
        }
        catch (JsonException)
        {
            unreadable = true;
        }
        answer["json"] = TextJson.Of(text, json);
        answer["body"] = text;
        answer["unreadable"] = unreadable;
        return answer;
    }

    private static readonly Dictionary<string, Func<Stream, Stream>> Decoders = new()
    {
        ["gzip"] = body => new GZipStream(body, CompressionMode.Decompress),
        ["x-gzip"] = body => new GZipStream(body, CompressionMode.Decompress),
        ["deflate"] = body => new ZLibStream(body, CompressionMode.Decompress),
        ["br"] = body => new BrotliStream(body, CompressionMode.Decompress),
    };

    // What a file transfer's answer lists as its codings, undone last first as it
    // is read: its client undoes none, and the header says so.
    private static Stream Decoded(Stream body, object? headers)
    {
        var codings = ContentCoding(headers).Split(", ", StringSplitOptions.RemoveEmptyEntries);
        return codings.All(Decoders.ContainsKey)
            ? codings.Reverse().Aggregate(body, (coded, coding) => Decoders[coding](coded)) : body;
    }

    private static Dictionary<string, object?> HeadersOf(HttpResponseMessage resp, HttpContent content)
    {
        var headers = new Dictionary<string, object?>();
        foreach (var kv in resp.Headers.Concat(content.Headers))
        {
            var vals = kv.Value.ToList();
            headers[kv.Key.ToLowerInvariant()] = vals.Count == 1 ? vals[0] : string.Join(", ", vals);
        }
        return headers;
    }

    // ReadJson reads the text of a body, past a byte-order mark at its start: a
    // blank one gives none.
    public static object? ReadJson(string text)
    {
        var json = text.StartsWith('\uFEFF') ? text[1..] : text;
        return string.IsNullOrWhiteSpace(json)
            ? null : JsonToNative(JsonSerializer.Deserialize<JsonElement>(json));
    }

    // JsonToNative converts a JsonElement tree into the loose object model
    // (Dictionary<string, object?> / List<object?> / string / long / double
    // / bool / null) the vendored struct utility manipulates.
    public static object? JsonToNative(JsonElement el)
    {
        return el.ValueKind switch
        {
            JsonValueKind.Object => el.EnumerateObject()
                .ToDictionary(p => p.Name, p => JsonToNative(p.Value)),
            JsonValueKind.Array => el.EnumerateArray()
                .Select(JsonToNative)
                .ToList(),
            JsonValueKind.String => el.GetString(),
            JsonValueKind.Number => el.TryGetInt64(out var l) ? l : el.GetDouble(),
            JsonValueKind.True => true,
            JsonValueKind.False => false,
            _ => null,
        };
    }

    internal static object? FetcherUtil(Context ctx, string fullurl,
        Dictionary<string, object?> fetchdef)
    {
        fetchdef = BareChecked(ctx, fullurl, fetchdef);

        if (ctx.Client!.Mode != "live")
        {
            throw ctx.MakeError("fetch_mode_block",
                "Request blocked by mode: \"" + ctx.Client.Mode +
                "\" (URL was: \"" + fullurl + "\")");
        }

        if (SdkOption.FeatureOption(ctx, "test", "active") is true)
        {
            throw ctx.MakeError("fetch_test_block",
                "Request blocked as test feature is active" +
                " (URL was: \"" + fullurl + "\")");
        }

        var sysFetch = SdkOption.Option(ctx, SdkOption.OPTION["system.fetch"]);

        // Only the SDK's own transport sees how far a body held in memory has got.
        var clock = sysFetch == null ? new TransferClock() : null;
        Func<Context, string, Dictionary<string, object?>, object?> sender;
        if (sysFetch == null)
        {
            sender = (ctx, url, def) => DefaultHttpFetch(url, def, ctx, clock);
        }
        else if (sysFetch is Func<string, Dictionary<string, object?>, Dictionary<string, object?>> fetchFunc)
        {
            sender = (_, url, def) => fetchFunc(url, def);
        }
        else if (sysFetch is Func<string, Dictionary<string, object?>, object?> fetchFuncAny)
        {
            sender = (_, url, def) => fetchFuncAny(url, def);
        }
        else
        {
            throw ctx.MakeError("fetch_invalid", SdkOption.Path("system.fetch") + " is not a valid function");
        }

        // Every attempt and every hop: a file can have grown since the last one.
        Func<Context, string, Dictionary<string, object?>, object?> fetch = (ctx, url, def) =>
        {
            CheckEmpty(ctx, def);
            return sender(ctx, url, def);
        };

        // A transfer, or a request carrying a file, is held to the hop rule
        // whatever fetch sends it; a supplied fetch is asked not to follow.
        var redirect = fetchdef.GetValueOrDefault("redirect") as string ?? "";
        var follows = Governed(ctx, fetchdef) && ("" == redirect || "follow" == redirect);
        object? Send(Context ctx, Dictionary<string, object?> def)
        {
            var got = follows ? FollowRedirects(ctx, fetch, fullurl, def) : fetch(ctx, fullurl, def);
            if (sysFetch != null || Unread(ctx, def) || got is not Dictionary<string, object?> res ||
                res["body"] is not Stream body || !Redirects((int)res["status"]!, res["headers"]))
            {
                return got;
            }
            // A redirect that no one followed is an answer like any other.
            using var text = new MemoryStream();
            body.CopyTo(text);
            return Told(res, Encoding.UTF8.GetString(text.ToArray()));
        }

        return TransferOf(ctx, fetchdef) == null ? Send(ctx, fetchdef)
            : TimedTransfer(ctx, fetchdef, Send, clock);
    }

    // The one way to send a request to another origin: bare, with the headers
    // given and nothing of the client's. A credential among them is the link's
    // own, sent as stated and masked for its call.
    public static object? BareRequest(Context ctx, string url, Dictionary<string, object?>? spec)
    {
        var given = spec ?? new Dictionary<string, object?>();
        var headers = new Dictionary<string, object?>();
        if (given.GetValueOrDefault("headers") is System.Collections.IDictionary held)
        {
            foreach (System.Collections.DictionaryEntry kv in held)
            {
                var name = kv.Key.ToString()!;
                var value = kv.Value == null ? "null" : HeaderText(name, kv.Value);
                headers[name.ToLowerInvariant()] = value;
                if (IsCredential(ctx, name, value))
                {
                    Stated(ctx, value);
                }
            }
        }
        var fetchdef = new Dictionary<string, object?>
        {
            ["method"] = (given.GetValueOrDefault("method") as string is { Length: > 0 } m ? m : "GET")
                .ToUpperInvariant(),
            ["headers"] = headers,
        };
        foreach (var key in new[] { "body", "signal", "transfer", "reopen" })
        {
            if (null != given.GetValueOrDefault(key))
            {
                fetchdef[key] = given[key];
            }
        }
        var record = (IReadOnlyDictionary<string, object?>)MarkBare(url, fetchdef)["bare"]!;
        BareSent(ctx, record, false);
        try
        {
            return ctx.Utility!.Fetcher(ctx, url, fetchdef);
        }
        finally
        {
            BareSent(ctx, record, true);
        }
    }

    private static readonly Regex SchemeToken =
        new(@"^[A-Za-z][\w.+-]*\s+(\S+)$", RegexOptions.ECMAScript);

    // The whole value, and the token after a scheme word.
    private static void Stated(Context ctx, string value)
    {
        if (ctx.Utility?.CleanAddCall is not { } add)
        {
            return;
        }
        add(ctx, value);
        var token = SchemeToken.Match(value.Trim());
        if (token.Success)
        {
            add(ctx, token.Groups[1].Value);
        }
    }
}
