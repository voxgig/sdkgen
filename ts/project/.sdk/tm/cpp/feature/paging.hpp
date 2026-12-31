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

#include <algorithm>
#include <mutex>
#include <optional>
#include <regex>
#include <string>
#include <utility>
#include <vector>

#include "../core/types.hpp"
#include "../utility/origin.hpp"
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

    // A per-call cursor/page from ctrl takes priority (auto-iteration).
    Value paging = ctx->ctrl ? ctx->ctrl->paging : Value::undef();
    if (!paging.is_map()) paging = vmap();

    // GraphQL paginates through operation VARIABLES, not the query string.
    // This hook runs after makeSpec, so spec->body already holds the
    // { query, variables } envelope, and before makeFetchDef serialises it.
    if (graphql(ctx->point)) {
      graphqlPreRequest(ctx, paging);
      return;
    }

    Value next = getp(paging, "next");
    const bool linked = next.is_string() && !foreign(ctx, next.as_string());
    std::string part;
    for (const auto& one : order(ctx->point)) {
      if (part.empty() && ("next" == one ? linked : !is_nullish(getp(paging, one)))) part = one;
    }

    if ("cursor" == part) {
      const std::string name = param(ctx->point, part);
      map_put(place(ctx, name), name, getp(paging, "cursor"));
    } else if ("next" == part) {
      ctx->out.extra["paging"] = vmap({ { "origin", Value(util::originOf(spec->base)) } });
      follow(spec, next.as_string());
    } else {
      // A record written back by preResult holds the page just fetched as
      // "page" and the one to fetch as "nextPage", so nextPage wins.
      const std::string pageParam = param(ctx->point, "nextPage");
      Value page = getp(paging, "nextPage");
      if (is_nullish(page)) page = getp(paging, "page");
      if (is_nullish(page)) page = first(ctx->point);
      fill(ctx, pageParam, page);
    }

    if (!is_nullish(getp(options, "limit"))) {
      fill(ctx, param(ctx->point, "limit"), Value(fopt::foptInt(options, "limit", 0)));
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

  void preResult(CtxPtr ctx) override { read(ctx, false); }

  // Only now are the records of a page unwrapped, and one without any ends a
  // scroll.
  void preDone(CtxPtr ctx) override {
    if (!ctx->result || !ctx->result->paging.is_map()) return;
    Value records = ctx->result->resdata;
    if (records.is_list() && records.as_list()->empty()) read(ctx, true);
  }

private:
  std::mutex lock;

  // What the next page can be asked for with, best first.
  static const std::vector<std::string>& partNames() {
    static const std::vector<std::string> names = {"cursor", "next", "nextPage"};
    return names;
  }

  // The places of a next page in a body. A body with one of them, even an empty
  // one, says there whether a page follows, and its counts are not read.
  static const std::vector<std::string>& placeNames() {
    static const std::vector<std::string> names = {
      "next", "cursor", "nextCursor", "next_cursor", "nextPage", "next_page", "hasMore", "has_more"};
    return names;
  }

  static const std::vector<std::string>& pagesNames() {
    static const std::vector<std::string> names = {
      "totalPages", "total_pages", "pageCount", "page_count", "lastPage", "last_page",
      "numPages", "num_pages", "pages"};
    return names;
  }

  static const std::vector<std::string>& sizeNames() {
    static const std::vector<std::string> names = {
      "pageSize", "page_size", "perPage", "per_page", "itemsPerPage", "items_per_page", "limit"};
    return names;
  }

  void read(CtxPtr ctx, bool empty) {
    if (!active || !isList(ctx)) return;
    ResultPtr result = ctx->result;
    if (!result) return;

    Value headers = result->headers;
    Value body = result->body;

    // The parts of a page the model finds in the answer. Each is read at its
    // path alone, and the others under their usual names in the body.
    Value parts = form(ctx->point);
    Value answer = vmap({{"headers", headers}, {"body", body}});
    const bool ownCursor = !is_nullish(getp(parts, "cursor"));
    const bool ownNext = !is_nullish(getp(parts, "next"));
    const bool ownMore = !is_nullish(getp(parts, "more"));

    Value paging = vmap();
    map_put(paging, "hasMore", Value(false));
    headerNum(headers, "x-page", paging, "page");
    num(at(answer, getp(parts, "total")), paging, "totalCount");
    headerNum(headers, "x-total-count", paging, "totalCount");
    headerNum(headers, "x-next-page", paging, "nextPage");
    set(paging, "nextPage", nextMark(getp(paging, "nextPage")));

    // Link: <...>; rel="next"
    Value link = fopt::fheaderGet(headers, "link");
    if (link.is_string()) {
      static const std::regex LINK_NEXT_RE(
          "<([^>]+)>\\s*;\\s*rel=\"?next\"?", std::regex::icase);
      std::smatch mm;
      std::string ls = link.as_string();
      if (std::regex_search(ls, mm, LINK_NEXT_RE)) {
        set(paging, "next", mark(Value(mm[1].str())));
      }
    }

    // Whether another page follows, where the answer states it.
    std::optional<bool> explicitMore;

    // Relay connections carry the cursor in pageInfo, at the path the model
    // recorded for this op.
    Value page = Struct::getpath(ctx->point, {"graphql", "page"});
    if (page.is_map() && body.is_map()) {
      // `connpath` locates the connection object inside the response
      // envelope (data.<field>); the cursor/more paths are relative to it.
      Value conn = at(body, getp(page, "connpath"));
      if (is_nullish(conn)) conn = body;
      set(paging, "cursor", mark(at(conn, getp(page, "cursor"))));
      explicitMore = flag(at(conn, getp(page, "more")), explicitMore);
    }

    // A `next` is a link, the number of a page, a cursor, or whether one follows.
    const std::string mode = fopt::foptStr(options, "next", "auto");
    Value held = ownNext ? at(answer, getp(parts, "next")) : getp(body, "next");
    Value next = cursorOf(ctx->point, held);
    Value href = linkOf(held, mode);
    if (!is_nullish(href)) {
      if (ownNext || is_nullish(getp(paging, "next"))) map_put(paging, "next", href);
    } else if (0 <= whole(next) && byNumber(ctx->point)) {
      if (is_nullish(getp(paging, "nextPage"))) num(next, paging, "nextPage");
    } else if (!is_nullish(next)) {
      map_put(paging, "cursor", next);
    }
    if (ownCursor) {
      set(paging, "cursor", cursorOf(ctx->point, at(answer, getp(parts, "cursor"))));
    }
    explicitMore = flag(ownMore ? at(answer, getp(parts, "more")) : held, explicitMore);

    // Body-level signals; snake_case forms are read first so camelCase wins.
    if (!ownCursor) {
      // Beside a next cursor, even an empty one, `cursor` names the page at hand.
      const bool beside = has(body, "nextCursor") || has(body, "next_cursor");
      const std::vector<std::string> names = beside
        ? std::vector<std::string>{"next_cursor", "nextCursor"} : std::vector<std::string>{"cursor"};
      for (const auto& name : names) {
        Value cursor = cursorOf(ctx->point, getp(body, name));
        if (!is_nullish(cursor)) map_put(paging, "cursor", cursor);
      }
    }
    Value number = nextMark(getp(body, "nextPage"));
    if (is_nullish(number)) number = nextMark(getp(body, "next_page"));
    Value along = whole(number) < 0 ? linkOf(getp(body, "nextPage"), mode) : Value::undef();
    if (is_nullish(along) && whole(number) < 0) along = linkOf(getp(body, "next_page"), mode);
    if (is_nullish(along)) {
      if (is_nullish(getp(paging, "nextPage"))) set(paging, "nextPage", number);
    } else if (!ownNext && is_nullish(getp(paging, "next"))) {
      map_put(paging, "next", along);
    }
    if (!ownMore) {
      explicitMore = flag(getp(body, "hasMore"), flag(getp(body, "has_more"), explicitMore));
    }

    // A link to an origin that is not the API's is recorded, never followed, and
    // ends the walk.
    if (ctx->spec && getp(paging, "next").is_string()) {
      map_put(paging, "next",
        Value(resolve(getp(paging, "next").as_string(), ctx->spec->url, home(ctx))));
    }
    Value nextLink = getp(paging, "next");
    if (nextLink.is_string() && foreign(ctx, nextLink.as_string())) {
      map_put(paging, "foreign", nextLink);
      map_remove(paging, "next");
    }

    // An unchanged cursor is no next one where no record came with it, or where
    // the link that was followed held it.
    if ((empty || (ctx->spec && ctx->spec->followed)) &&
        same(ctx, "cursor", getp(paging, "cursor"))) {
      map_remove(paging, "cursor");
    }

    // What the server states wins over what a cursor implies: a last page
    // normally carries both an end cursor and `hasNextPage: false`.
    bool found = has(paging, "foreign");
    for (const auto& part : partNames()) found = found || !is_nullish(getp(paging, part));
    if (explicitMore.value_or(found || (!empty && counts(ctx, answer, paging)))) {
      if (!found) {
        const long long after = pageAfter(ctx);
        if (0 <= after) map_put(paging, "nextPage", Value(static_cast<int64_t>(after)));
      }
      advance(ctx, paging);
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

  // Where the model says a list on this point puts the parts of a page.
  static Value form(const Value& point) {
    return Struct::getpath(point, {"transform", "page"});
  }

  // What a value holds at a path, which the model writes between backticks. The
  // last name can hold dots, as `@odata.nextLink` does.
  static Value at(const Value& val, const Value& path) {
    Value held = val;
    std::string rest = replace_all(as_str(path), "`", "");
    size_t dot = rest.find('.');
    while (std::string::npos != dot && is_nullish(getp(held, rest))) {
      held = getp(held, rest.substr(0, dot));
      rest = rest.substr(dot + 1);
      dot = rest.find('.');
    }
    return getp(held, rest);
  }

  static bool graphql(const Value& point) { return "graphql" == as_str(getp(point, "kind")); }

  static bool has(const Value& val, const std::string& name) {
    return val.is_map() && val.as_map()->contains(name);
  }

  // A part of the record that is none leaves it.
  static void set(const Value& paging, const std::string& part, const Value& val) {
    if (is_nullish(val)) map_remove(paging, part);
    else map_put(paging, part, val);
  }

  // A link, a page number or a count is text or a number. A last page often
  // holds blank text where the others hold a cursor.
  static Value mark(const Value& val) {
    const std::string text = as_str(val);
    const bool blank = std::all_of(text.begin(), text.end(), [](char c) { return ascii::space(c); });
    return val.is_number() || !blank ? val : Value::undef();
  }

  // What stands for a next page. A scan that is over holds 0 there.
  static Value nextMark(const Value& val) {
    return "0" == Struct::stringify(val) ? Value::undef() : mark(val);
  }

  // A whole number, or text of digits alone, else -1.
  static long long whole(const Value& val) {
    const std::string text = Struct::stringify(mark(val));
    const bool digits = !text.empty() && text.size() <= 18 &&
      std::all_of(text.begin(), text.end(), [](char c) { return '0' <= c && c <= '9'; });
    return digits ? std::stoll(text) : -1;
  }

  static std::optional<bool> flag(const Value& val, std::optional<bool> before) {
    return val.is_bool() ? std::optional<bool>(val.as_bool()) : before;
  }

  // The link a value holds, if any. HAL writes one as an object.
  static Value linkOf(const Value& val, const std::string& mode) {
    if (val.is_map()) {
      Value href = mark(getp(val, "href"));
      if (!href.is_string()) href = mark(getp(val, "url"));
      if (!href.is_string()) href = mark(getp(val, "uri"));
      return href.is_string() ? href : Value::undef();
    }
    Value next = nextMark(val);
    return isLink(next, mode) ? next : Value::undef();
  }

  // Text or a number, and an object or a list too where the body carries it.
  Value cursorOf(const Value& point, const Value& val) const {
    const bool node = Struct::isnode(val) && !Struct::isempty(val);
    return node && inBody(point, param(point, "cursor")) ? val : nextMark(val);
  }

  // Whether a number in `next` is that of a page: the route takes one, and no
  // cursor.
  bool byNumber(const Value& point) const {
    return "cursor" != fopt::foptStr(options, "next", "auto") &&
      declares(point, param(point, "nextPage")) && !declares(point, param(point, "cursor"));
  }

  // What a route calls a part: an option's name for it, else the model's.
  std::string param(const Value& point, const std::string& part) const {
    if ("cursor" == part && graphql(point)) return fopt::foptStr(options, "afterVar", "after");
    const std::string kind = "nextPage" == part ? "page" : part;
    const std::string named = fopt::foptStr(getp(form(point), "param"), kind, kind);
    return fopt::foptStr(options, kind + "Param", named);
  }

  int start(const Value& point) const {
    return fopt::foptInt(options, "startPage", fopt::foptInt(form(point), "start", 1));
  }

  // The number that asks for the first page, where the route declares one or an
  // option does. Else none, as a server may refuse what it does not declare.
  Value first(const Value& point) const {
    const bool cursor =
      !is_nullish(getp(form(point), "cursor")) || declares(point, param(point, "cursor"));
    const bool given =
      !is_nullish(getp(options, "pageParam")) || !is_nullish(getp(options, "startPage"));
    const bool asks = declares(point, param(point, "nextPage")) || (given && !cursor);
    return asks ? Value(start(point)) : Value::undef();
  }

  // The parts a route can be asked with, best first. A link holds its own
  // request, and a server may ignore a name that its route does not declare.
  std::vector<std::string> order(const Value& point) const {
    std::vector<std::string> known, loose;
    for (const auto& part : partNames()) {
      if (graphql(point) && "cursor" != part) continue;
      const bool declared = "next" == part || declares(point, param(point, part));
      (declared ? known : loose).push_back(part);
    }
    if (!graphql(point)) known.insert(known.end(), loose.begin(), loose.end());
    return known;
  }

  Value asked(const CtxPtr& ctx, const std::string& part) const {
    if (!ctx->spec) return Value::undef();
    const std::string name = param(ctx->point, part);
    Value body = ctx->spec->body;
    if (graphql(ctx->point)) return getp(getp(body, "variables"), name);
    return getp(body.is_map() && inBody(ctx->point, name) ? body : ctx->spec->query, name);
  }

  // Whether a part holds what the request just answered was asked for with.
  bool same(const CtxPtr& ctx, const std::string& part, const Value& val) const {
    if ("next" == part && val.is_string()) return repeats(ctx, val.as_string());
    Value was = asked(ctx, part);
    return !is_nullish(was) && !is_nullish(val) && Struct::stringify(was) == Struct::stringify(val);
  }

  // The walk goes on with the first part that asks for something new, else with
  // the cursor of a scroll. A part that comes before it leaves the record.
  void advance(const CtxPtr& ctx, const Value& paging) const {
    std::vector<std::string> given;
    for (const auto& part : order(ctx->point)) {
      if (!is_nullish(getp(paging, part))) given.push_back(part);
    }
    auto go = std::find_if(given.begin(), given.end(),
      [&](const std::string& part) { return !same(ctx, part, getp(paging, part)); });
    if (given.end() == go && declares(ctx->point, param(ctx->point, "cursor"))) {
      go = std::find(given.begin(), given.end(), "cursor");
    }
    map_put(paging, "hasMore", Value(given.end() != go));
    if (given.end() == go) {
      map_put(paging, "unreachable", Value(true));
      return;
    }
    for (auto part = given.begin(); part != go; ++part) map_remove(paging, *part);
  }

  // The page after the one asked for, on a route that takes a page number, else
  // -1.
  long long pageAfter(const CtxPtr& ctx) const {
    if (graphql(ctx->point) || !declares(ctx->point, param(ctx->point, "nextPage"))) return -1;
    const long long page = numOf(asked(ctx, "nextPage"));
    return page < 0 ? -1 : page + 1;
  }

  // Whether the counts in an answer leave a page after this one: the number of
  // pages, else a page's size and the total.
  bool counts(const CtxPtr& ctx, const Value& answer, const Value& paging) const {
    Value parts = form(ctx->point);
    Value headers = getp(answer, "headers");
    Value body = getp(answer, "body");
    const long long after = pageAfter(ctx);
    if (after < 0 || !is_nullish(getp(parts, "cursor")) || !is_nullish(getp(parts, "next")) ||
        !is_nullish(getp(parts, "more")) || fopt::fheaderHas(headers, "link") ||
        fopt::fheaderHas(headers, "x-next-page")) {
      return false;
    }
    for (const auto& name : placeNames()) {
      if (has(body, name)) return false;
    }

    auto count = [&](const std::string& part, const std::vector<std::string>& names) {
      Value path = getp(parts, part);
      if (!is_nullish(path)) return whole(at(answer, path));
      long long found = -1;
      for (const auto& name : names) {
        if (found < 0) found = whole(getp(body, name));
      }
      return found;
    };
    const long long asked = after - start(ctx->point);
    const long long pages = count("pages", pagesNames());
    if (0 <= pages) return asked < pages;
    const long long size = count("size", sizeNames());
    const long long total = std::max(0LL, numOf(getp(paging, "totalCount")));
    return 0 < size && static_cast<double>(asked) * static_cast<double>(size) < static_cast<double>(total);
  }

  // Whether following a link would send the request just answered once more.
  bool repeats(const CtxPtr& ctx, const std::string& link) const {
    if (!ctx->spec || ctx->spec->url.empty()) return false;
    const std::string held = home(ctx);
    const std::string origin = held.empty() ? util::originOf(ctx->spec->url) : held;
    return own(ctx, ctx->spec->url, origin) == own(ctx, link, origin);
  }

  // A URL's path, its query in order, without the credential and with the page
  // size a followed link is given, and its origin.
  std::vector<std::string> own(const CtxPtr& ctx, const std::string& text,
                               const std::string& unnamed) const {
    auto [path, query] = split(text);
    const std::string limitParam = param(ctx->point, "limit");
    const bool sized = std::any_of(query.begin(), query.end(),
      [&](const std::pair<std::string, std::string>& pair) { return limitParam == pair.first; });
    if (!sized && !is_nullish(getp(options, "limit"))) {
      query.emplace_back(limitParam, std::to_string(fopt::foptInt(options, "limit", 0)));
    }
    const auto& auth = ctx->spec->authquery;
    std::vector<std::string> out;
    for (const auto& pair : query) {
      if (std::count(auth.begin(), auth.end(), pair.first)) continue;
      out.push_back(pair.first + "=" + pair.second);
    }
    std::sort(out.begin(), out.end());
    out.push_back(path.substr(std::min(path.size(), path.find_first_not_of('/'))));
    const std::string origin = util::originOf(text);
    out.push_back(origin.empty() ? unnamed : origin);
    return out;
  }

  // Where a name travels: in the body where the route's body declares it, else
  // in the query.
  static Value place(const CtxPtr& ctx, const std::string& name) {
    SpecPtr spec = ctx->spec;
    if (inBody(ctx->point, name)) {
      if (is_nullish(spec->body)) spec->body = vmap();
      if (spec->body.is_map()) return spec->body;
    }
    if (!spec->query.is_map()) spec->query = vmap();
    return spec->query;
  }

  static void fill(const CtxPtr& ctx, const std::string& name, const Value& val) {
    Value to = place(ctx, name);
    if (!is_nullish(val) && is_nullish(getp(to, name))) map_put(to, name, val);
  }

  static bool inBody(const Value& point, const std::string& name) {
    Value fields = getp(point, "fields");
    if (!fields.is_list()) return false;
    for (const auto& field : *fields.as_list()) {
      if (name == as_str(field)) return true;
    }
    return false;
  }

  static bool declares(const Value& point, const std::string& name) {
    if (inBody(point, name)) return true;
    for (const Value& args : {Struct::getpath(point, {"args", "query"}),
                              Struct::getpath(point, {"graphql", "vars"})}) {
      if (!args.is_list()) continue;
      for (const auto& arg : *args.as_list()) {
        if (name == as_str(getp(arg, "name")) || name == as_str(getp(arg, "orig"))) return true;
      }
    }
    return false;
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

  static bool foreign(const CtxPtr& ctx, const std::string& link) {
    return !originOf(link).empty() && !util::apiOrigin(ctx, link);
  }

  // The operation's own origin, on a request that followed a link.
  static std::string home(const CtxPtr& ctx) {
    const auto held = ctx->out.extra.find("paging");
    return ctx->out.extra.end() == held ? std::string() : as_str(getp(held->second, "origin"));
  }

  static std::string unescape(const std::string& text) {
    std::string out;
    for (size_t i = 0; i < text.size(); i++) {
      if (text[i] == '+') {
        out += ' ';
      } else if (text[i] == '%' && i + 2 < text.size() &&
                 ascii::xdigit(text[i + 1]) &&
                 ascii::xdigit(text[i + 2])) {
        out += static_cast<char>(std::stoi(text.substr(i + 1, 2), nullptr, 16));
        i += 2;
      } else {
        out += text[i];
      }
    }
    return out;
  }

  // RFC 3986 reference resolution against the URL of the request that
  // returned the link, by hand: C++ has no resolver. A link on the operation's
  // own origin, which a followed request passes as own, comes back as its path
  // and query, any other whole; an absolute link is left as it is.
  static std::string resolve(const std::string& link0, const std::string& url,
                             const std::string& own) {
    static const std::regex scheme("^[a-zA-Z][a-zA-Z0-9+.-]*:");
    if (url.empty() || std::regex_search(link0, scheme)) return link0;
    std::string link = link0.substr(0, link0.find('#'));
    const std::string origin = originOf(url);
    std::string to = origin;
    if (0 == link.rfind("//", 0)) {
      const size_t end = std::min(link.find_first_of("/?", 2), link.size());
      to = (origin.empty() ? "http:" : origin.substr(0, origin.find(':') + 1)) + link.substr(0, end);
      link = ('/' == link[end] ? "" : "/") + link.substr(end);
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
    const std::string at = origin.empty() || own.empty() ? util::originOf(url) : own;
    if (at == util::originOf(to)) to.clear();
    return to + (hasq ? path + "?" + query : path);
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

  // A URL's path as it is written, and its query decoded.
  static std::pair<std::string, std::vector<std::pair<std::string, std::string>>> split(
      const std::string& text) {
    std::string rest = text.substr(originOf(text).size());
    rest = rest.substr(0, rest.find('#'));
    size_t mark = rest.find('?');
    std::string rawquery = mark == std::string::npos ? "" : rest.substr(mark + 1);

    std::vector<std::pair<std::string, std::string>> query;
    size_t at = 0;
    while (at <= rawquery.size()) {
      size_t amp = rawquery.find('&', at);
      std::string pair = rawquery.substr(at, amp == std::string::npos ? std::string::npos : amp - at);
      if (!pair.empty()) {
        size_t eq = pair.find('=');
        query.emplace_back(unescape(pair.substr(0, eq)),
          eq == std::string::npos ? std::string() : unescape(pair.substr(eq + 1)));
      }
      if (amp == std::string::npos) break;
      at = amp + 1;
    }
    return {rest.substr(0, mark), query};
  }

  // The request goes to the link's path and query, on its base's origin unless
  // the link names another of the API's. A name that the link repeats holds a
  // list.
  static void follow(SpecPtr spec, const std::string& next) {
    const auto [path, pairs] = split(next);
    Value query = vmap();
    for (const auto& pair : pairs) {
      const Value held = getp(query, pair.first);
      const Value text(pair.second);
      if (held.is_list()) held.as_list()->push_back(text);
      else map_put(query, pair.first, is_nullish(held) ? text : vlist({held, text}));
    }
    for (const auto& key : spec->authquery) map_put(query, key, getp(spec->query, key));

    const std::string other = util::originOf(next);
    spec->base = other.empty() || other == util::originOf(spec->base) ? originOf(spec->base) : other;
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
    num(fopt::fheaderGet(headers, name), paging, key);
  }

  static long long numOf(const Value& v) {
    if (v.is_string()) return fopt::fparseInt(v.as_string(), -1);
    return v.is_number() ? static_cast<long long>(v.as_int()) : -1;
  }

  static void num(const Value& v, const Value& paging, const std::string& key) {
    const long long n = numOf(v);
    if (0 <= n || v.is_number()) map_put(paging, key, Value(static_cast<int64_t>(n)));
  }
};

} // namespace sdk

#endif // SDK_FEATURE_PAGING_HPP
