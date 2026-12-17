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

import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.SdkError;
import JAVAPACKAGE.utility.struct.Struct;

/** The API's origins, and the bare request sent to any other. */
@SuppressWarnings({"unchecked"})
public final class Origin {

  private Origin() {}

  private static final Map<String, Integer> DEFAULT_PORT =
      Map.of("http", 80, "https", 443, "ws", 80, "wss", 443, "ftp", 21);

  // As a URL's origin is written: the scheme and host in lower case, and the
  // port where it is not the scheme's own. A URL that does not parse, and one
  // of a scheme that has no origin, name none.
  public static String originOf(String url) {
    if (null == url) {
      return "";
    }
    try {
      URI uri = new URI(url.trim());
      String scheme = null == uri.getScheme() ? "" : uri.getScheme().toLowerCase(Locale.ROOT);
      Integer own = DEFAULT_PORT.get(scheme);
      if (null == own || null == uri.getHost()) {
        return "";
      }
      int port = uri.getPort();
      return scheme + "://" + uri.getHost().toLowerCase(Locale.ROOT)
          + (port < 0 || port == own ? "" : ":" + port);
    }
    catch (URISyntaxException e) {
      return "";
    }
  }

  // The origins a link declares for itself; the model's bn.link.origins.
  public static List<Object> linkOrigins(Object link) {
    Object origins = Struct.getprop(link, "origins", null);
    return origins instanceof List ? (List<Object>) origins : List.of();
  }

  public static boolean apiOrigin(Context ctx, Object url) {
    return apiOrigin(ctx, url, null);
  }

  // The API's origins: the client's base, a server the context's point
  // declares, and an origin the link declares, compared by exact origin. A URL
  // that does not parse, and a server still naming a variable, name none.
  public static boolean apiOrigin(Context ctx, Object url, Object link) {
    String origin = url instanceof String ? originOf((String) url) : "";
    if ("".equals(origin)) {
      return false;
    }
    List<Object> declared = new ArrayList<>();
    declared.add(null == ctx ? null : Option.option(ctx, Option.OPTION.get("base")));
    Object servers = null == ctx ? null : Struct.getprop(ctx.point, "servers", null);
    if (servers instanceof List) {
      for (Object server : (List<Object>) servers) {
        declared.add(Struct.getprop(server, "url", null));
      }
    }
    declared.addAll(linkOrigins(link));
    for (Object one : declared) {
      if (one instanceof String && ((String) one).indexOf('{') < 0
          && ((String) one).indexOf('}') < 0 && origin.equals(originOf((String) one))) {
        return true;
      }
    }
    return false;
  }

  // A bare request is a fetch definition whose "bare" key holds its headers as
  // the transport reads them. No wrapper adds to it, signs it or answers its
  // refusal with a credential; the base transport refuses it unless its
  // headers still read the same, and sends that record.
  public static Map<String, Object> markBare(Map<String, Object> fetchdef) {
    Map<String, Object> record = headerRecord(fetchdef.get("headers"));
    fetchdef.put("bare", Collections.unmodifiableMap(
        null == record ? new LinkedHashMap<String, Object>() : record));
    return fetchdef;
  }

  public static boolean isBare(Object fetchdef) {
    return fetchdef instanceof Map && ((Map<String, Object>) fetchdef).get("bare") instanceof Map;
  }

  // As the transport reads headers: a map, each name in lower case and the
  // last of its spellings winning, a null value left unsent. A value that is
  // not text, or a container that is not a map, cannot be read.
  static Map<String, Object> headerRecord(Object headers) {
    Map<String, Object> out = new LinkedHashMap<>();
    if (null == headers) {
      return out;
    }
    if (!(headers instanceof Map)) {
      return null;
    }
    for (Map.Entry<?, ?> h : ((Map<?, ?>) headers).entrySet()) {
      Object value = h.getValue();
      if (null != value && !(value instanceof String)) {
        return null;
      }
      if (null != value) {
        out.put(String.valueOf(h.getKey()).toLowerCase(Locale.ROOT), value);
      }
    }
    return out;
  }

  public static SdkError bareRefusal(Context ctx, Map<String, Object> fetchdef) {
    Map<String, Object> built = (Map<String, Object>) fetchdef.get("bare");
    Map<String, Object> now = headerRecord(fetchdef.get("headers"));
    if (null == now) {
      return ctx.makeError("binary_link_refused",
          "a request to another origin carries headers that cannot be read");
    }
    TreeSet<String> names = new TreeSet<>();
    for (String name : built.keySet()) {
      if (!Objects.equals(built.get(name), now.get(name))) {
        names.add(name);
      }
    }
    for (String name : now.keySet()) {
      if (!Objects.equals(built.get(name), now.get(name))) {
        names.add(name);
      }
    }
    return names.isEmpty() ? null : ctx.makeError("binary_link_refused",
        "a request to another origin had its headers changed after it was built: "
            + String.join(", ", names));
  }
}
