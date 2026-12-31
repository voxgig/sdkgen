package JAVAPACKAGE.utility;

import java.net.URI;
import java.net.URISyntaxException;
import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.TreeSet;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.core.Utility;
import JAVAPACKAGE.utility.struct.Struct;

/** The API's origins, and the bare request sent to any other. */
@SuppressWarnings({"unchecked"})
public final class Origin {

  private Origin() {}

  private static final Map<String, Integer> DEFAULT_PORT =
      Map.of("http", 80, "https", 443, "ws", 80, "wss", 443, "ftp", 21);

  // As a URL's origin is written: the scheme and host in lower case, and the
  // port where it is not the scheme's own. A URL that does not parse, or is
  // relative, names none; one of a scheme without an origin names "null".
  public static String originOf(String url) {
    if (null == url) {
      return "";
    }
    URI uri;
    try {
      uri = new URI(url.trim());
    }
    catch (URISyntaxException e) {
      return "";
    }
    if (null == uri.getScheme()) {
      return "";
    }
    String scheme = uri.getScheme().toLowerCase(Locale.ROOT);
    Integer own = DEFAULT_PORT.get(scheme);
    if (null == own || null == uri.getHost() || uri.getHost().isEmpty()) {
      return "null";
    }
    int port = uri.getPort();
    return scheme + "://" + uri.getHost().toLowerCase(Locale.ROOT)
        + (port < 0 || port == own ? "" : ":" + port);
  }

  // The origins a link declares for itself; the model's bn.link.origins.
  public static List<Object> linkOrigins(Object link) {
    Object origins = Struct.getprop(link, "origins", null);
    return origins instanceof List ? (List<Object>) origins : List.of();
  }

  private static final Pattern SERVER_VARIABLE = Pattern.compile("\\{([^{}]+)\\}");
  // A variable that opens the URL stands for its origin, as apidef reads it.
  private static final Pattern ORIGIN_VARIABLE = Pattern.compile("^\\{[^{}]+\\}($|[/?#])");
  private static final Pattern NETWORK =
      Pattern.compile("^([a-z][a-z0-9+.-]*:)?//", Pattern.CASE_INSENSITIVE);
  private static final Pattern SCHEME =
      Pattern.compile("^[a-z][a-z0-9+.-]*:", Pattern.CASE_INSENSITIVE);

  private static String text(Object value) {
    return value instanceof String ? (String) value : "";
  }

  private static String own(Object map, String name) {
    return map instanceof Map ? text(((Map<String, Object>) map).get(name)) : "";
  }

  /** A server's URL as the client reaches it, and the variables left without a value. */
  public record ServerUrl(String url, List<String> missing) {}

  // A point's server as the client reaches it: each variable at the caller's
  // value by its name, else its default, else, in test mode, a stand-in.
  public static ServerUrl serverUrl(Context ctx, Object server) {
    Object given = Struct.getprop(Option.option(ctx, Option.DERIVED.server), "variable", null);
    boolean testmode = Boolean.TRUE.equals(Option.option(ctx, Option.DERIVED.testmode));
    List<String> missing = new ArrayList<>();
    String template = text(Struct.getprop(server, "template", null));
    String declared = !"".equals(template) ? template : text(Struct.getprop(server, "url", null));
    Matcher found = SERVER_VARIABLE.matcher(declared);
    StringBuilder filled = new StringBuilder();
    int at = 0;
    while (found.find()) {
      String name = found.group(1);
      String value = own(given, name);
      if ("".equals(value)) {
        value = own(Struct.getprop(server, "variables", null), name);
      }
      if ("".equals(value) && testmode) {
        value = "test-" + name;
      }
      if ("".equals(value)) {
        missing.add(name);
        value = found.group();
      }
      filled.append(declared, at, found.start()).append(value);
      at = found.end();
    }
    filled.append(declared.substring(at));
    String url = filled.toString();
    if (!missing.isEmpty()) {
      return new ServerUrl(url, missing);
    }
    if (ORIGIN_VARIABLE.matcher(declared).find() && !NETWORK.matcher(url).find()
        && !url.startsWith("/")) {
      url = "https://" + url;
    }
    String base = text(Option.option(ctx, Option.OPTION.get("base")));
    if (!"".equals(url) && !SCHEME.matcher(url).find() && !"".equals(base)) {
      url = resolve(base, url);
    }
    return new ServerUrl(url, missing);
  }

  // RFC 3986 resolution; java.net.URI drops the slash a base with an empty
  // path stands for.
  private static String resolve(String base, String ref) {
    try {
      URI from = new URI(base);
      if (null != from.getRawAuthority() && (null == from.getRawPath() || from.getRawPath().isEmpty())) {
        from = new URI(base + "/");
      }
      return Fetcher.resolveLocation(from, ref).toString();
    }
    catch (URISyntaxException | IllegalArgumentException e) {
      return ref;
    }
  }

  public static boolean apiOrigin(Context ctx, Object url) {
    return apiOrigin(ctx, url, null);
  }

  // The API's origins: the client's base, a server the point declares, an
  // origin the link declares, and, without a base, a direct() call's URL. A
  // server with a variable left names none.
  public static boolean apiOrigin(Context ctx, Object url, Object link) {
    String origin = url instanceof String ? originOf((String) url) : "";
    if ("".equals(origin) || "null".equals(origin)) {
      return false;
    }
    Object base = null == ctx ? null : Option.option(ctx, Option.OPTION.get("base"));
    List<Object> declared = new ArrayList<>();
    declared.add(base);
    Object servers = null == ctx ? null : Struct.getprop(ctx.point, "servers", null);
    if (servers instanceof List) {
      for (Object server : (List<Object>) servers) {
        ServerUrl filled = serverUrl(ctx, server);
        if (filled.missing().isEmpty()) {
          declared.add(filled.url());
        }
      }
    }
    declared.addAll(linkOrigins(link));
    if ("".equals(text(base)) && null != ctx && null != ctx.out) {
      declared.add(Struct.getprop(ctx.out.get("direct"), "path", null));
    }
    for (Object one : declared) {
      if (one instanceof String && ((String) one).indexOf('{') < 0
          && ((String) one).indexOf('}') < 0 && origin.equals(originOf((String) one))) {
        return true;
      }
    }
    return false;
  }

  // A bare request's "bare" key holds its URL, method and headers as built,
  // and bareRequest records the same on its call, so a wrapper that rebuilds
  // the definition does not lose it. No wrapper signs it or adds to it, and it
  // is refused unless all three still read as built.
  public static Map<String, Object> markBare(String url, Map<String, Object> fetchdef) {
    Map<String, Object> headers = headerRecord(fetchdef.get("headers"));
    Map<String, Object> record = new LinkedHashMap<>();
    record.put("url", url);
    record.put("method", methodOf(fetchdef));
    record.put("headers", Collections.unmodifiableMap(
        null == headers ? new LinkedHashMap<String, Object>() : headers));
    fetchdef.put("bare", Collections.unmodifiableMap(record));
    return fetchdef;
  }

  public static boolean isBare(Object fetchdef) {
    return fetchdef instanceof Map && ((Map<String, Object>) fetchdef).get("bare") instanceof Map;
  }

  // The client's own tls trust judges the API's origins, and where a request
  // that is not bare began, as its credentials went there.
  public static boolean trustHolds(Context ctx, String url, String first, Object fetchdef) {
    return (!isBare(fetchdef) && originOf(first).equals(originOf(url))) || apiOrigin(ctx, url);
  }

  // The record of a bare request: its definition's, else its call's for the URL.
  // While a call has one on its way, a request to neither its URL nor one of
  // the API's origins is that request with its URL changed.
  public static Map<String, Object> bareOf(Context ctx, String url, Object fetchdef) {
    if (isBare(fetchdef)) {
      return (Map<String, Object>) ((Map<String, Object>) fetchdef).get("bare");
    }
    Object calls = null == ctx || null == ctx.out ? null : ctx.out.get("bare");
    Map<String, Object> newest = null;
    if (calls instanceof List) {
      for (Object record : (List<Object>) calls) {
        newest = (Map<String, Object>) record;
        if (Objects.equals(url, newest.get("url"))) {
          return newest;
        }
      }
    }
    return null == newest || apiOrigin(ctx, url) ? null : newest;
  }

  private static String methodOf(Map<String, Object> fetchdef) {
    Object method = fetchdef.get("method");
    return (method instanceof String && !"".equals(method) ? (String) method : "GET")
        .toUpperCase(Locale.ROOT);
  }

  // As the JDK transport reads headers, where ts reads them as fetch does: a
  // map, each name in lower case and the last of its spellings winning, a null
  // value left unsent, any other as the text that goes out. A container that is
  // not a map cannot be read.
  static Map<String, Object> headerRecord(Object headers) {
    Map<String, Object> out = new LinkedHashMap<>();
    if (null == headers) {
      return out;
    }
    if (!(headers instanceof Map)) {
      return null;
    }
    for (Map.Entry<?, ?> h : ((Map<?, ?>) headers).entrySet()) {
      String name = String.valueOf(h.getKey()).toLowerCase(Locale.ROOT);
      out.remove(name);
      if (null != h.getValue()) {
        out.put(name, Plain.headerText(name, h.getValue()));
      }
    }
    return out;
  }

  public static SdkError bareRefusal(Context ctx, String url, Map<String, Object> fetchdef,
      Map<String, Object> built) {
    String changed = !Objects.equals(url, built.get("url")) ? "URL"
        : !methodOf(fetchdef).equals(built.get("method")) ? "method" : null;
    if (null != changed) {
      return ctx.makeError("binary_link_refused",
          "a request to another origin had its " + changed + " changed after it was built");
    }
    Map<String, Object> was = (Map<String, Object>) built.get("headers");
    Map<String, Object> now = headerRecord(fetchdef.get("headers"));
    if (null == now) {
      return ctx.makeError("binary_link_refused",
          "a request to another origin carries headers that cannot be read");
    }
    TreeSet<String> names = new TreeSet<>();
    for (String name : was.keySet()) {
      if (!Objects.equals(was.get(name), now.get(name))) {
        names.add(name);
      }
    }
    for (String name : now.keySet()) {
      if (!Objects.equals(was.get(name), now.get(name))) {
        names.add(name);
      }
    }
    return names.isEmpty() ? null : ctx.makeError("binary_link_refused",
        "a request to another origin had its headers changed after it was built: "
            + String.join(", ", names));
  }

  // A bare request as sent, with its own headers, else refused; any other
  // request as it is. The JDK client keeps no cookie or credential of its
  // own, so there is nothing further to leave out.
  public static Map<String, Object> bareChecked(Context ctx, String url,
      Map<String, Object> fetchdef) {
    Map<String, Object> bare = bareOf(ctx, url, fetchdef);
    if (null == bare) {
      return fetchdef;
    }
    SdkError refused = bareRefusal(ctx, url, fetchdef, bare);
    if (null != refused) {
      throw refused;
    }
    Map<String, Object> checked = new LinkedHashMap<>(fetchdef);
    checked.put("headers", new LinkedHashMap<>((Map<String, Object>) bare.get("headers")));
    checked.put("bare", bare);
    return checked;
  }

  // The check in front of the transport the client installed: its own, the
  // test feature's mock or a caller's fetcher.
  public static Utility.FetcherFn bareGuard(Utility.FetcherFn inner) {
    return (ctx, url, fetchdef) -> inner.fetch(ctx, url, bareChecked(ctx, url, fetchdef));
  }
}
