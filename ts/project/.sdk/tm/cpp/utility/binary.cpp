#include "binary.hpp"

#include <algorithm>
#include <cmath>

#include "media.hpp"
#include "option.hpp"
#include "param.hpp"
#include "../core/schema.hpp"
#include "../core/sdk.hpp"

namespace sdk {
namespace util {

namespace {

// The data keys whose values are file content: a multipart or form body's
// binary fields, and the whole of a raw body.
std::vector<std::string> binaryNames(const Value& point) {
  Value body = getp(point, "body");
  std::string kind = as_str(getp(body, "kind"));
  std::vector<std::string> names;
  if ("raw" == kind) {
    names.push_back(RAW_BODY);
  } else if ("multipart" == kind || "form" == kind) {
    Value fields = getp(body, "fields");
    if (fields.is_list()) {
      for (const auto& f : *fields.as_list()) {
        Value n = getp(f, "name");
        if (n.is_string() && is_true(getp(f, "binary"))) names.push_back(n.as_string());
      }
    }
  }
  return names;
}

}  // namespace

// Closed union: a source cannot hide inside the data, so instead of walking
// it for strays the lift refuses a given source under a name the point does
// not declare binary. A data value under a binary name is content.
void liftSources(CtxPtr ctx) {
  if (ctx->sourcesLifted) return;
  std::vector<std::string> names = binaryNames(ctx->point);
  auto binaryName = [&](const std::string& n) {
    return std::find(names.begin(), names.end(), n) != names.end();
  };

  if (ctx->given) {
    for (const auto& kv : *ctx->given) {
      if (!binaryName(kv.first)) {
        throw ctx->makeError("binary_source_refused", "A binary source was passed in \"" +
          kv.first + "\", which is not a field the operation declares binary.");
      }
    }
  }

  if (ctx->reqdata.is_map()) {
    bool any = false;
    for (const auto& kv : *ctx->reqdata.as_map()) any = any || binaryName(kv.first);
    if (any) {
      Value copy = vmap();
      for (const auto& kv : *ctx->reqdata.as_map()) {
        map_put(binaryName(kv.first) ? ctx->lifted : copy, kv.first, kv.second);
      }
      ctx->reqdata = copy;
    }
  }

  ctx->sourcesLifted = true;
}

// A response the model declares to be bytes is read only through the
// entity's binary handle, never into its data.
void bytesRefused(CtxPtr ctx) {
  Value response = getp(ctx->point, "response");
  if (!isRawResponse(ctx->point) || !is_true(getp(response, "binary")) ||
      throughHandle(ctx)) {
    return;
  }
  Value action = getp(getp(ctx->point, "select"), "$action");
  std::string call = action.is_string() ? "binary(\"" + action.as_string() + "\")" : "binary()";
  throw ctx->makeError("binary_sink_required", "Operation \"" + ctx->op->name +
    "\" on entity \"" + ctx->op->entity + "\" answers bytes, which never enter the entity's "
    "data: read them with entity->" + call + ".bytes().");
}

// The given source under a name, or null.
const BinarySource* liftedSource(CtxPtr ctx, const std::string& name) {
  if (!ctx->given) return nullptr;
  for (const auto& kv : *ctx->given) {
    if (kv.first == name) return &kv.second;
  }
  return nullptr;
}

// A numeric option: a whole number within a safe integer, at least min;
// anything else, a string included, takes the fallback, never "no limit".
int64_t numericOption(const Value& v, int64_t fallback, int64_t min) {
  if (!v.is_number()) return fallback;
  double n = v.as_double();
  if (!std::isfinite(n) || n != std::floor(n) || n < 0 || static_cast<double>(SAFE_MAX) < n) {
    return fallback;
  }
  return min <= static_cast<int64_t>(n) ? static_cast<int64_t>(n) : fallback;
}

std::size_t maxBuffer(CtxPtr ctx) {
  int64_t fallback = numericOption(optionWalk(sharedOptspec(), optionPath("limit.buffer")),
                                   16777216);
  return static_cast<std::size_t>(numericOption(option(ctx, OPTION("limit.buffer")), fallback));
}

// A plain value as the text of a form pair or a multipart part.
std::string itemText(const Value& v) {
  if (v.is_string()) return v.as_string();
  if (v.is_bool()) return v.as_bool() ? "true" : "false";
  if (v.is_int()) return std::to_string(v.as_int());
  if (v.is_double()) return Struct::stringify(v);
  return Struct::jsonify(v);
}

bool isFlat(const Value& val) {
  return val.is_list() && std::none_of(val.as_list()->begin(), val.as_list()->end(), Struct::isnode);
}

// A map's under each name, a list's under [] where every item is plain, else
// under its position. A null sends nothing, nor does a function.
std::vector<std::pair<std::string, Value>> deepPairs(const std::string& name, const Value& val) {
  if (is_nullish(val) || val.is_func()) return {};
  if (!val.is_node()) return {{name, val}};
  std::vector<std::pair<std::string, Value>> pairs;
  auto add = [&](const std::string& at, const Value& item) {
    for (auto& pair : deepPairs(name + "[" + at + "]", item)) pairs.push_back(std::move(pair));
  };
  if (val.is_map()) {
    for (const auto& kv : *val.as_map()) add(kv.first, kv.second);
    return pairs;
  }
  const bool flat = isFlat(val);
  size_t at = 0;
  for (const auto& item : *val.as_list()) add(flat ? "" : std::to_string(at++), item);
  return pairs;
}

// Wire order: the fields the model declares, in its order, then every other
// key of the data in code point order.
std::vector<BodyItem> bodyItems(CtxPtr ctx, const Value& data) {
  Value fields = getp(getp(ctx->point, "body"), "fields");
  Value plain = data.is_map() ? data : vmap();
  std::vector<Value> declared;
  if (fields.is_list()) {
    for (const auto& f : *fields.as_list()) {
      if (getp(f, "name").is_string()) declared.push_back(f);
    }
  }
  auto fieldOf = [&](const std::string& name) -> Value {
    for (const auto& f : declared) {
      if (as_str(getp(f, "name")) == name) return f;
    }
    return Value::undef();
  };

  std::vector<BodyItem> items;
  auto add = [&](const std::string& name, const Value& field) {
    bool binary = is_true(getp(field, "binary"));
    Value media = getp(field, "media");
    Value join = getp(field, "join");
    const bool deep = "deepObject" == as_str(getp(field, "style"));

    std::vector<const BinarySource*> sources;
    if (ctx->given) {
      for (const auto& kv : *ctx->given) {
        if (kv.first == name) sources.push_back(&kv.second);
      }
    }
    const bool many = is_true(getp(field, "list")) || 1 < sources.size();
    for (const BinarySource* source : sources) {
      items.push_back({ deep && many ? name + "[]" : name, binary, media, source, source->data });
    }
    if (!sources.empty()) return;

    const Value* found = ctx->lifted.is_map() ? ctx->lifted.as_map()->find(name) : nullptr;
    if (nullptr == found) found = plain.as_map()->find(name);
    if (nullptr == found || is_nullish(*found)) return;
    const Value& val = *found;

    if (deep) {
      for (const auto& pair : deepPairs(name, val)) {
        items.push_back({ pair.first, binary, media, nullptr, itemText(pair.second) });
      }
      return;
    }
    if (!val.is_list()) {
      items.push_back({ name, binary, media, nullptr, itemText(val) });
      return;
    }
    if (!binary && join.is_string()) {
      std::string text;
      bool first = true;
      for (const auto& el : *val.as_list()) {
        if (is_nullish(el)) continue;
        if (!first) text += join.as_string();
        text += itemText(el);
        first = false;
      }
      items.push_back({ name, binary, media, nullptr, text });
      return;
    }
    for (const auto& el : *val.as_list()) {
      if (!is_nullish(el)) items.push_back({ name, binary, media, nullptr, itemText(el) });
    }
  };

  for (const auto& f : declared) {
    std::string name = as_str(getp(f, "name"));
    if (map_contains(plain, name) || map_contains(ctx->lifted, name) ||
        nullptr != liftedSource(ctx, name)) {
      add(name, f);
    }
  }

  std::vector<std::string> rest;
  for (const auto& kv : *plain.as_map()) {
    if (fieldOf(kv.first).is_undef()) rest.push_back(kv.first);
  }
  std::sort(rest.begin(), rest.end());
  for (const auto& name : rest) add(name, Value::undef());

  return items;
}

}  // namespace util
}  // namespace sdk
