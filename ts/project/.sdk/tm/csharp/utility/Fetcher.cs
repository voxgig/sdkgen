// ProjectName SDK utility: fetcher - the default HttpClient transport,
// mode/test blocking, and the injectable system.fetch override.

using System.Net.Http;
using System.Net.Security;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Text.Json;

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
            AutomaticDecompression =
                System.Net.DecompressionMethods.GZip | System.Net.DecompressionMethods.Deflate,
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

    // A file transfer is sent and read as the bytes are stored: no decoding,
    // so the binary feature sees an encoded answer and refuses it. Its
    // connect and idle limits replace HttpClient's deadline on the whole
    // exchange, which a large file would outlast; a record request keeps it.
    private static HttpClientHandler TransferHandler() =>
        new HttpClientHandler
        {
            AllowAutoRedirect = false,
            UseCookies = false,
        };

    private static readonly HttpClient TransferHttpClient = new(new ArrivalHandler(TransferHandler()))
    {
        Timeout = System.Threading.Timeout.InfiniteTimeSpan,
    };

    // Clients cached per proxy URL (see the proxy feature's fetchdef
    // annotation), TLS trust and whether they carry a file transfer.
    private static readonly Dictionary<string, HttpClient> ProxyClients = new();
    private static readonly object ProxyClientsLock = new();

    private static HttpClient ClientFor(Dictionary<string, object?> fetchdef, (string Pin, string Ca)? trust)
    {
        var proxy = fetchdef.TryGetValue("proxy", out var raw) && raw is string given ? given : "";
        var transfer = fetchdef.GetValueOrDefault("transfer") != null;
        if (proxy == "" && trust == null)
        {
            return transfer ? TransferHttpClient : DefaultHttpClient;
        }
        var key = proxy + "\n" + trust?.Pin + "\n" + trust?.Ca + "\n" + transfer;
        lock (ProxyClientsLock)
        {
            if (!ProxyClients.TryGetValue(key, out var client))
            {
                var handler = transfer ? TransferHandler() : CookielessHandler();
                if (proxy != "")
                {
                    handler.Proxy = new System.Net.WebProxy(proxy);
                    handler.UseProxy = true;
                }
                if (trust is (string pin, string ca))
                {
                    handler.ServerCertificateCustomValidationCallback = TrustCheck(pin, ca);
                }
                client = new HttpClient(new ArrivalHandler(handler));
                if (transfer)
                {
                    client.Timeout = System.Threading.Timeout.InfiniteTimeSpan;
                }
                ProxyClients[key] = client;
            }
            return client;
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
        if (fingerprint != "" && !System.Text.RegularExpressions.Regex.IsMatch(pin, "^[0-9a-f]{64}$"))
        {
            throw ctx.MakeError("fetch_tls",
                SdkOption.Path("tls.fingerprint") + " is not a SHA-256 fingerprint of 64 hex digits");
        }
        return (fingerprint == "" ? "" : pin, ca);
    }

    // Verification is replaced, never dropped: under a pin the certificate
    // presented must be the pinned one, which stands in for the trust store,
    // and its name and dates are still checked; a ca is the only authority.
    private static Func<HttpRequestMessage, X509Certificate2?, X509Chain?, SslPolicyErrors, bool> TrustCheck(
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
        return ctx?.MakeError("request_aborted", "The request was aborted.") ??
            new ProjectNameError("request_aborted", "The request was aborted.", null);
    }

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
            rest = System.Text.RegularExpressions.Regex.Replace(rest.Substring(scheme + 3), "^[^/?#]*", "");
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

    private static bool SameOrigin(Uri here, Uri next)
    {
        return here.Scheme == next.Scheme && here.Port == next.Port &&
            string.Equals(here.Host, next.Host, StringComparison.OrdinalIgnoreCase);
    }

    // Left to follow, HttpClient sends another origin every header but
    // Authorization, and a 307's body with them. Followed here instead: each
    // hop passes the GET-only guard; past RedirectMax hops, or where a body
    // would go to another origin, the 3xx is the answer.
    internal static Dictionary<string, object?> DefaultHttpFetch(
        string fullurl, Dictionary<string, object?> fetchdef, Context? ctx = null)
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
            var res = SendOnce(url, method, def, own ? trust : null, ctx);
            if (manual || RedirectMax <= hops || res["status"] is not int status ||
                !RedirectStatus.Contains(status) ||
                StructUtils.GetProp(res["headers"], "location") is not string location ||
                !Uri.TryCreate(url, UriKind.Absolute, out var here) ||
                !Uri.TryCreate(here, location, out var next))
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
            var leaves = cross && !(ApiOrigin(ctx, url) && ApiOrigin(ctx, next.AbsoluteUri));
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

            if (!Uri.TryCreate(current, UriKind.Absolute, out var here) ||
                !Uri.TryCreate(here, location, out var next))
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
            var leaves = cross && !(ApiOrigin(ctx, current) && ApiOrigin(ctx, next.AbsoluteUri));
            var body = toget ? null : def.GetValueOrDefault("body");

            if (toget && 303 != status && CarriesFile(ctx))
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

    private static Dictionary<string, object?> SendOnce(
        string fullurl, string method, Dictionary<string, object?> fetchdef, (string Pin, string Ca)? trust,
        Context? ctx)
    {
        using var req = new HttpRequestMessage(new HttpMethod(method), fullurl);

        if (fetchdef.TryGetValue("body", out var braw))
        {
            if (braw is string body && body != "")
            {
                req.Content = new StringContent(body, Encoding.UTF8, "application/json");
            }
            else if (braw is byte[] bytes)
            {
                req.Content = new ByteArrayContent(bytes);
            }
            else if (braw is Stream stream)
            {
                req.Content = new StreamContent(stream);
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
                    if (req.Content != null &&
                        string.Equals(kv.Key, "content-length", StringComparison.OrdinalIgnoreCase) &&
                        long.TryParse(sv, out var length))
                    {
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
                    req.Headers.TryAddWithoutValidation(kv.Key, sv);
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
        // maxBuffer and disposes it; a failure is read as text, as ever.
        var raw = "raw".Equals(StructUtils.GetProp(StructUtils.GetProp(ctx?.Point, "response"), "kind"));
        // So is an event stream to a JSON call, by the result step.
        HttpContent? events = null;
        if (!raw && ctx != null)
        {
            req.Options.Set(ArrivalHandler.Arrived, answer =>
            {
                if ("events" == AnswerReader(ctx, (int)answer.StatusCode, HeadersOf(answer, answer.Content)).Reader)
                {
                    events = answer.Content;
                    answer.Content = new ByteArrayContent(Array.Empty<byte>());
                }
            });
        }
        HttpResponseMessage resp;
        try
        {
            resp = ClientFor(fetchdef, trust).Send(req, raw
                ? HttpCompletionOption.ResponseHeadersRead : HttpCompletionOption.ResponseContentRead, bound.Token);
        }
        catch (OperationCanceledException) when (signal.IsCancellationRequested)
        {
            throw AbortError(ctx);
        }

        var resheaders = HeadersOf(resp, events ?? resp.Content);
        var status = (int)resp.StatusCode;
        if (events != null || raw && 200 <= status && status < 300)
        {
            return new Dictionary<string, object?>
            {
                ["status"] = status,
                ["statusText"] = resp.ReasonPhrase ?? "",
                ["headers"] = resheaders,
                ["body"] = (events ?? resp.Content).ReadAsStream(),
                ["url"] = fullurl,
            };
        }

        using var held = resp;
        var bodyText = raw && 400 <= status && IsBinaryPoint(ctx)
            ? BoundedText(resp.Content.ReadAsStream(), ErrorBodyMax)
            : resp.Content.ReadAsStringAsync().GetAwaiter().GetResult();

        object? jsonBody = null;
        var unreadable = false;
        try
        {
            jsonBody = ReadJson(bodyText);
        }
        catch (JsonException)
        {
            unreadable = true;
        }

        var statusText = resp.ReasonPhrase ?? "";

        return new Dictionary<string, object?>
        {
            ["status"] = (int)resp.StatusCode,
            ["statusText"] = statusText,
            ["headers"] = resheaders,
            ["json"] = TextJson.Of(bodyText, jsonBody),
            ["body"] = bodyText,
            ["unreadable"] = unreadable,
            // Where the answer came from, which the cost feature checks before it reads a price.
            ["url"] = fullurl,
        };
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

        Func<Context, string, Dictionary<string, object?>, object?> sender;
        if (sysFetch == null)
        {
            sender = (ctx, url, def) => DefaultHttpFetch(url, def, ctx);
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
        Func<Context, Dictionary<string, object?>, object?> send = (ctx, def) =>
            follows ? FollowRedirects(ctx, fetch, fullurl, def) : fetch(ctx, fullurl, def);

        return TransferOf(ctx, fetchdef) == null ? send(ctx, fetchdef) : TimedTransfer(ctx, fetchdef, send);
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
        foreach (var key in new[] { "body", "signal", "transfer" })
        {
            if (null != given.GetValueOrDefault(key))
            {
                fetchdef[key] = given[key];
            }
        }
        var record = MarkBare(url, fetchdef)["bare"];
        var calls = ctx.Out.GetValueOrDefault("bare") as List<object?> ?? new List<object?>();
        ctx.Out["bare"] = calls;
        lock (calls)
        {
            calls.Add(record);
        }
        try
        {
            return ctx.Utility!.Fetcher(ctx, url, fetchdef);
        }
        finally
        {
            lock (calls)
            {
                calls.RemoveAll(one => ReferenceEquals(one, record));
            }
        }
    }

    private static readonly System.Text.RegularExpressions.Regex SchemeToken =
        new(@"^[A-Za-z][\w.+-]*\s+(\S+)$", System.Text.RegularExpressions.RegexOptions.ECMAScript);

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
