// ProjectName SDK — paging feature (mirrors java feature/PagingFeature.java).
// Pagination for list operations. On the way out (PreRequest) it stamps
// page/limit (or a cursor) into the request query; on the way back
// (PreResult) it reads the server's pagination signals — a `Link` rel="next"
// header, `X-Page`/`X-Next-Page`/`X-Total-Count` headers, or
// `next`/`cursor`/`nextCursor`/`hasMore` body fields (snake_case forms too)
// — onto ctx.result.paging and the caller's ctrl paging.
// A per-call cursor/page from ctrl takes priority (auto-iteration).

#ifndef SDK_FEATURE_PAGING_HPP
#define SDK_FEATURE_PAGING_HPP

#include <mutex>
#include <regex>
#include <string>
#include <vector>

#include "../core/types.hpp"
#include "base.hpp"
#include "options.hpp"

namespace sdk {

class PagingFeature : public BaseFeature {
public:
  SdkClient* client = nullptr;
  Value options = Value::undef();

  // Activity tracking (mirrors the ts client._paging record), changed under
  // the lock.
  Value last = Value::undef();

  PagingFeature() : BaseFeature("paging", "0.0.1", true) {}

  void init(CtxPtr ctx, const Value& options_) override {
    client = ctx->client;
    options = options_;
    active = fopt::foptBool(options, "active", false);
  }

  void preRequest(CtxPtr ctx) override {
    if (!active || !isList(ctx)) return;
    SpecPtr spec = ctx->spec;
    if (!spec) return;
    if (!spec->query.is_map()) spec->query = vmap();

    std::string pageParam = fopt::foptStr(options, "pageParam", "page");
    std::string limitParam = fopt::foptStr(options, "limitParam", "limit");
    std::string cursorParam = fopt::foptStr(options, "cursorParam", "cursor");

    // A per-call cursor/page from ctrl takes priority (auto-iteration).
    Value paging = ctx->ctrl ? ctx->ctrl->paging : Value::undef();
    if (!paging.is_map()) paging = vmap();

    // GraphQL paginates through operation VARIABLES, not the query string.
    // This hook runs after makeSpec, so spec->body already holds the
    // { query, variables } envelope, and before makeFetchDef serialises it.
    if ("graphql" == as_str(getp(ctx->point, "kind"))) {
      graphqlPreRequest(ctx, paging);
      return;
    }

    Value cursor = getp(paging, "cursor");
    Value next = getp(paging, "next");
    if (!is_nullish(cursor)) {
      map_put(spec->query, cursorParam, cursor);
    } else if (next.is_string() && !foreign(next.as_string(), spec->base)) {
      follow(spec, next.as_string());
    } else if (is_nullish(getp(spec->query, pageParam))) {
      // A record written back by preResult holds the page just fetched as
      // "page" and the one to fetch as "nextPage", so nextPage wins.
      Value page = getp(paging, "nextPage");
      if (is_nullish(page)) page = getp(paging, "page");
      if (!is_nullish(page)) {
        map_put(spec->query, pageParam, page);
      } else {
        map_put(spec->query, pageParam, Value(fopt::foptInt(options, "startPage", 1)));
      }
    }

    if (!is_nullish(getp(options, "limit")) && is_nullish(getp(spec->query, limitParam))) {
      map_put(spec->query, limitParam, Value(fopt::foptInt(options, "limit", 0)));
    }
  }

  // Relay pagination: the cursor is the `after` variable (or whatever the
  // model named it), and the page size is `first`.
  void graphqlPreRequest(CtxPtr ctx, const Value& paging) {
    Value body = ctx->spec->body;
    if (!body.is_map()) return;

    Value variables = getp(body, "variables");
    if (!variables.is_map()) {
      variables = vmap();
      map_put(body, "variables", variables);
    }

    std::string afterVar = fopt::foptStr(options, "afterVar", "after");
    std::string firstVar = fopt::foptStr(options, "firstVar", "first");

    // Only bind variables the operation actually declares, or the server
    // rejects the document.
    bool afterDeclared = false, firstDeclared = false;
    Value varlist = Struct::getpath(ctx->point, {"graphql", "vars"});
    if (varlist.is_list()) {
      for (const auto& v : *varlist.as_list()) {
        std::string n = as_str(getp(v, "name"));
        if (n == afterVar) afterDeclared = true;
        if (n == firstVar) firstDeclared = true;
      }
    }

    Value cursor = getp(paging, "cursor");
    if (afterDeclared && !is_nullish(cursor)) {
      map_put(variables, afterVar, cursor);
    }

    if (firstDeclared && !is_nullish(getp(options, "limit")) &&
        is_nullish(getp(variables, firstVar))) {
      map_put(variables, firstVar, Value(fopt::foptInt(options, "limit", 0)));
    }
  }

  void preResult(CtxPtr ctx) override {
    if (!active || !isList(ctx)) return;
    ResultPtr result = ctx->result;
    if (!result) return;

    Value headers = result->headers;
    Value body = result->body;

    Value paging = vmap();
    map_put(paging, "hasMore", Value(false));
    headerNum(headers, "x-page", paging, "page");
    headerNum(headers, "x-total-count", paging, "totalCount");
    headerNum(headers, "x-next-page", paging, "nextPage");

    // Link: <...>; rel="next"
    Value link = fopt::fheaderGet(headers, "link");
    if (link.is_string()) {
      static const std::regex LINK_NEXT_RE(
          "<([^>]+)>\\s*;\\s*rel=\"?next\"?", std::regex::icase);
      std::smatch mm;
      std::string ls = link.as_string();
      if (std::regex_search(ls, mm, LINK_NEXT_RE)) {
        map_put(paging, "next", Value(mm[1].str()));
      }
    }

    // Set when the response states hasMore outright, rather than leaving it
    // to be inferred from the presence of a cursor.
    bool explicitMore = false;

    // Relay connections carry the cursor in pageInfo, at the path the model
    // recorded for this op.
    Value page = Struct::getpath(ctx->point, {"graphql", "page"});
    if (page.is_map() && body.is_map()) {
      // `connpath` locates the connection object inside the response
      // envelope (data.<field>); the cursor/more paths are relative to it.
      Value conn = body;
      std::string connpath = as_str(getp(page, "connpath"));
      if (!connpath.empty()) {
        Value sub = Struct::getpath(body, splitDots(connpath));
        if (!is_nullish(sub)) conn = sub;
      }

      std::string cursorpath = as_str(getp(page, "cursor"));
      if (!cursorpath.empty()) {
        Value c = Struct::getpath(conn, splitDots(cursorpath));
        if (!is_nullish(c)) map_put(paging, "cursor", c);
      }

      std::string morepath = as_str(getp(page, "more"));
      if (!morepath.empty()) {
        Value m = Struct::getpath(conn, splitDots(morepath));
        if (m.is_bool()) {
          map_put(paging, "hasMore", m);
          explicitMore = true;
        }
      }
    }

    // Body-level signals; snake_case forms are read first so camelCase wins.
    if (body.is_map()) {
      Value bnext = getp(body, "next");
      if (!is_nullish(bnext)) {
        if (!isLink(bnext, fopt::foptStr(options, "next", "auto"))) {
          map_put(paging, "cursor", bnext);
        } else if (is_nullish(getp(paging, "next"))) {
          map_put(paging, "next", bnext);
        }
      }
      Value bsnakeCursor = getp(body, "next_cursor");
      if (!is_nullish(bsnakeCursor)) {
        map_put(paging, "cursor", bsnakeCursor);
      }
      Value bcursor = getp(body, "cursor");
      if (!is_nullish(bcursor)) {
        map_put(paging, "cursor", bcursor);
      }
      Value bnextCursor = getp(body, "nextCursor");
      if (!is_nullish(bnextCursor)) {
        map_put(paging, "cursor", bnextCursor);
      }
      if (is_nullish(getp(paging, "nextPage"))) {
        Value np = getp(body, "nextPage");
        if (is_nullish(np)) np = getp(body, "next_page");
        if (np.is_number() || np.is_string()) {
          map_put(paging, "nextPage", np);
        }
      }
      Value bsnakeMore = getp(body, "has_more");
      if (bsnakeMore.is_bool()) {
        map_put(paging, "hasMore", bsnakeMore);
        explicitMore = true;
      }
      Value bhasMore = getp(body, "hasMore");
      if (bhasMore.is_bool()) {
        map_put(paging, "hasMore", bhasMore);
        explicitMore = true;
      }
    }

    // A link to another origin is recorded, never followed, and ends the walk.
    std::string base = ctx->spec ? ctx->spec->base
      : as_str(util::option(ctx, util::OPTION("base")));
    if (ctx->spec && getp(paging, "next").is_string()) {
      map_put(paging, "next", Value(resolve(getp(paging, "next").as_string(), ctx->spec->url)));
    }
    Value nextLink = getp(paging, "next");
    if (nextLink.is_string() && foreign(nextLink.as_string(), base)) {
      map_put(paging, "foreign", nextLink);
      map_put(paging, "next", Value::undef());
    }

    // Cursor presence only INFERS another page. When the server stated the
    // answer outright — relay's `hasNextPage: false`, or a body `hasMore` —
    // that wins: a final page normally carries both an end cursor and
    // hasNextPage false, and inferring from the cursor there would send the
    // caller back for a page that does not exist, forever.
    if (!explicitMore && !is_true(getp(paging, "hasMore")) &&
        (!is_nullish(getp(paging, "next")) || !is_nullish(getp(paging, "cursor")) ||
         !is_nullish(getp(paging, "nextPage")))) {
      map_put(paging, "hasMore", Value(true));
    }

    if (!is_nullish(getp(paging, "foreign")) && is_nullish(getp(paging, "cursor")) &&
        is_nullish(getp(paging, "nextPage"))) {
      map_put(paging, "hasMore", Value(false));
    }

    result->paging = paging;
    {
      std::lock_guard<std::mutex> hold(lock);
      last = paging;
    }

    if (ctx->ctrl) {
      // Value maps are shared_ptr-backed, so the caller's map is refilled in
      // place; a fresh map on ctrl never reaches the caller.
      if (ctx->ctrl->paging.is_map()) {
        ctx->ctrl->paging.as_map()->clear();
        for (const auto& kv : *paging.as_map()) {
          map_put(ctx->ctrl->paging, kv.first, kv.second);
        }
      } else {
        ctx->ctrl->paging = paging;
      }
    }
  }

private:
  std::mutex lock;

  // The model records connection/cursor/more as dot paths; Struct::getpath
  // takes pre-split segments.
  static std::vector<std::string> splitDots(const std::string& path) {
    std::vector<std::string> out;
    size_t start = 0;
    while (true) {
      size_t dot = path.find('.', start);
      if (std::string::npos == dot) {
        out.push_back(path.substr(start));
        break;
      }
      out.push_back(path.substr(start, dot - start));
      start = dot + 1;
    }
    return out;
  }

  static const std::regex& originRe() {
    static const std::regex re("^[a-zA-Z][a-zA-Z0-9+.-]*://[^/?#]*");
    return re;
  }

  static std::string originOf(const std::string& text) {
    std::smatch m;
    return std::regex_search(text, m, originRe()) ? m.str(0) : std::string();
  }

  // Under the `next` option's default, a URL or an absolute path is a link and
  // anything else a cursor; `cursor` and `url` pin the reading.
  static bool isLink(const Value& next, const std::string& mode) {
    if (!next.is_string()) return false;
    if (mode == "url") return true;
    if (mode == "cursor") return false;
    const std::string s = next.as_string();
    return !originOf(s).empty() || (!s.empty() && s[0] == '/');
  }

  static std::string lower(std::string text) {
    for (auto& c : text) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    return text;
  }

  static bool foreign(const std::string& link, const std::string& base) {
    std::string origin = lower(originOf(link));
    return !origin.empty() && origin != lower(originOf(base));
  }

  static std::string unescape(const std::string& text) {
    std::string out;
    for (size_t i = 0; i < text.size(); i++) {
      if (text[i] == '+') {
        out += ' ';
      } else if (text[i] == '%' && i + 2 < text.size() &&
                 std::isxdigit(static_cast<unsigned char>(text[i + 1])) &&
                 std::isxdigit(static_cast<unsigned char>(text[i + 2]))) {
        out += static_cast<char>(std::stoi(text.substr(i + 1, 2), nullptr, 16));
        i += 2;
      } else {
        out += text[i];
      }
    }
    return out;
  }

  // RFC 3986 reference resolution against the URL of the request that
  // returned the link, by hand: C++ has no resolver. A link on that URL's
  // origin comes back as its path and query; an absolute link is left as it is.
  static std::string resolve(const std::string& link0, const std::string& url) {
    static const std::regex scheme("^[a-zA-Z][a-zA-Z0-9+.-]*:");
    if (url.empty() || std::regex_search(link0, scheme)) return link0;
    const std::string link = link0.substr(0, link0.find('#'));
    const std::string origin = originOf(url);
    if (0 == link.rfind("//", 0)) {
      return origin.empty() ? link : origin.substr(0, origin.find(':') + 1) + link;
    }
    const std::string from = url.substr(origin.size(), url.find('#', origin.size()) - origin.size());
    const size_t bq = from.find('?');
    const std::string bpath = from.substr(0, bq);
    const size_t rq = link.find('?');
    const std::string rpath = link.substr(0, rq);
    bool hasq = std::string::npos != rq;
    std::string query = hasq ? link.substr(rq + 1) : "";
    std::string path;
    if (rpath.empty()) {
      path = bpath;
      if (!hasq && std::string::npos != bq) {
        hasq = true;
        query = from.substr(bq + 1);
      }
    } else if ('/' == rpath[0]) {
      path = removeDots(rpath);
    } else {
      const size_t slash = bpath.rfind('/');
      path = removeDots((std::string::npos == slash ? "" : bpath.substr(0, slash + 1)) + rpath);
    }
    if (path.empty() || '/' != path[0]) path = "/" + path;
    return hasq ? path + "?" + query : path;
  }

  // RFC 3986 section 5.2.4.
  static std::string removeDots(const std::string& path) {
    const bool abs = !path.empty() && '/' == path[0];
    std::vector<std::string> out;
    size_t start = abs ? 1 : 0;
    while (true) {
      const size_t slash = path.find('/', start);
      const bool last = std::string::npos == slash;
      const std::string seg = path.substr(start, last ? std::string::npos : slash - start);
      if ("." == seg || ".." == seg) {
        if (".." == seg && !out.empty()) out.pop_back();
        if (last) out.push_back("");
      } else {
        out.push_back(seg);
      }
      if (last) break;
      start = slash + 1;
    }
    std::string joined = abs ? "/" : "";
    for (size_t i = 0; i < out.size(); i++) joined += (0 == i ? "" : "/") + out[i];
    return joined;
  }

  // The request goes to the link's path and query, on the SDK's own origin.
  static void follow(SpecPtr spec, const std::string& next) {
    std::string rest = next.substr(originOf(next).size());
    rest = rest.substr(0, rest.find('#'));
    size_t mark = rest.find('?');
    std::string path = rest.substr(0, mark);
    std::string rawquery = mark == std::string::npos ? "" : rest.substr(mark + 1);

    Value query = vmap();
    size_t at = 0;
    while (at <= rawquery.size()) {
      size_t amp = rawquery.find('&', at);
      std::string pair = rawquery.substr(at, amp == std::string::npos ? std::string::npos : amp - at);
      if (!pair.empty()) {
        size_t eq = pair.find('=');
        map_put(query, unescape(pair.substr(0, eq)),
                Value(eq == std::string::npos ? std::string() : unescape(pair.substr(eq + 1))));
      }
      if (amp == std::string::npos) break;
      at = amp + 1;
    }
    for (const auto& key : spec->authquery) map_put(query, key, getp(spec->query, key));

    spec->base = originOf(spec->base);
    spec->prefix = "";
    spec->path = path;
    spec->suffix = "";
    spec->followed = true;
    spec->query = query;
  }

  bool isList(CtxPtr ctx) {
    std::string opname = "";
    if (ctx->op) opname = ctx->op->name;
    std::vector<std::string> ops = fopt::foptStrList(options, "ops");
    if (!fopt::foptList(options, "ops").is_list()) {
      ops = {"list"};
    }
    for (const auto& o : ops) {
      if (o == opname) return true;
    }
    return false;
  }

  void headerNum(const Value& headers, const std::string& name,
                 const Value& paging, const std::string& key) {
    Value v = fopt::fheaderGet(headers, name);
    if (is_nullish(v)) return;
    if (v.is_string()) {
      int n = fopt::fparseInt(v.as_string(), -1);
      if (n >= 0) map_put(paging, key, Value(n));
      return;
    }
    if (v.is_number()) {
      map_put(paging, key, Value((int) v.as_int()));
    }
  }
};

} // namespace sdk

#endif // SDK_FEATURE_PAGING_HPP
