#include "make_point.hpp"

#include <algorithm>

#include "binary.hpp"
#include "op_key.hpp"
#include "param.hpp"
#include "option.hpp"
#include "../core/sdk.hpp"

namespace sdk {
namespace util {

namespace {

size_t partsLen(const Value& point) {
  Value parts = getp(point, "parts");
  return parts.is_list() ? parts.as_list()->size() : 0;
}

bool terminalParam(const Value& point) {
  Value parts = getp(point, "parts");
  if (!parts.is_list() || parts.as_list()->empty()) return false;
  const Value& last = parts.as_list()->back();
  return last.is_string() && 0 == last.as_string().rfind("{", 0);
}

// A terminal parameter marks a record route (/boards/{id}); a
// cross-reference ends in the relationship's name (/posts/{id}/author).
// Failing that, the shallower path wins. The same rule runs at
// generation time, in helpers/opShape.ts — both sides must move
// together.
Value ownPoint(const std::vector<Value>& points) {
  Value best = points[0];
  for (const auto& cand : points) {
    bool candTerm = terminalParam(cand);
    bool bestTerm = terminalParam(best);
    if (candTerm != bestTerm) {
      if (candTerm) best = cand;
    }
    else if (partsLen(cand) < partsLen(best)) {
      best = cand;
    }
  }
  return best;
}

bool sameAction(const Value& called, const Value& declared) {
  return is_nullish(called) ? is_nullish(declared) : called == declared;
}

// The path parameters of a point that neither the call nor the entity gives a
// value for, looked up as param looks them up.
std::vector<std::string> unfilled(CtxPtr ctx, const Value& point) {
  std::vector<std::string> missing;
  Value parts = getp(point, "parts");
  if (!parts.is_list()) return missing;
  for (const auto& part : *parts.as_list()) {
    if (!part.is_string()) continue;
    const std::string& text = part.as_string();
    for (size_t at = text.find('{'); std::string::npos != at; at = text.find('{', at + 1)) {
      size_t end = text.find_first_of("{}/", at + 1);
      if (std::string::npos == end || '}' != text[end] || at + 1 == end) continue;
      std::string name = text.substr(at + 1, end - at - 1);
      if (is_nullish(paramValue(ctx, point, name))) missing.push_back(name);
    }
  }
  return missing;
}

bool given(const Value& val) {
  return !is_nullish(val);
}

// Whether the call or its entity holds a select.exist key of a point: one of
// the point's path parameters wherever param would find it, any other key in
// the call's argument, the entity's selector or what a handle's call takes.
bool present(CtxPtr ctx, const Value& reqselector, const Value& selector,
             const Value& point, const std::string& key) {
  Value params = getp(getp(point, "args"), "params");
  if (params.is_list()) {
    for (const auto& pd : *params.as_list()) {
      Value name = getp(pd, "name");
      if (name.is_string() && key == name.as_string()) {
        return given(paramValue(ctx, point, key));
      }
    }
  }
  if (!getp(reqselector, key, Value(nullptr)).is_null() ||
      !getp(selector, key, Value(nullptr)).is_null()) return true;
  for (const std::string kind : {"query", "header", "cookie"}) {
    for (const Value& arg : declaredArgs(point, kind)) {
      if (key == as_str(getp(arg, "name")) && given(handleArg(ctx, point, kind, arg))) return true;
    }
  }
  return false;
}

// Whether the call gives what another point asks for beyond all this one does.
bool outdone(CtxPtr ctx, const Value& reqselector, const Value& point) {
  Value others = getp(getp(point, "select"), "unless");
  if (!others.is_list()) return false;
  for (const Value& names : *others.as_list()) {
    bool given = names.is_list();
    if (given) {
      for (const Value& name : *names.as_list()) {
        given = given && present(ctx, reqselector, Value(), point, as_str(name));
      }
    }
    if (given) return true;
  }
  return false;
}

// How many of a point's path parameters the call's own argument names, under
// the parameter's name or the point's alias for it.
size_t named(const Value& reqselector, const Value& point) {
  size_t count = 0;
  Value params = getp(getp(point, "args"), "params");
  if (!params.is_list()) return count;
  for (const auto& pd : *params.as_list()) {
    Value name = getp(pd, "name");
    if (!name.is_string()) continue;
    std::string akey = paramAlias(point, name.as_string());
    if (given(getp(reqselector, name.as_string())) ||
        (!akey.empty() && given(getp(reqselector, akey)))) {
      count++;
    }
  }
  return count;
}

// The fields the points' select.exist lists that neither the call nor the
// entity holds, each named once.
std::vector<std::string> absent(CtxPtr ctx, const Value& reqselector, const Value& selector,
                                const std::vector<Value>& points) {
  std::vector<std::string> missing;
  for (const auto& cand : points) {
    Value exist = getp(Helpers::toMapAny(getp(cand, "select")), "exist");
    if (!exist.is_list()) continue;
    for (const auto& ek : *exist.as_list()) {
      std::string key = ek.is_string() ? ek.as_string() : Struct::stringify(ek);
      if (!present(ctx, reqselector, selector, cand, key) &&
          std::find(missing.begin(), missing.end(), key) == missing.end()) {
        missing.push_back(key);
      }
    }
  }
  return missing;
}

Value selectPoint(CtxPtr ctx) {
  // A PrePoint feature hook (e.g. rbac) may short-circuit by storing an
  // error; surface it before any endpoint resolution or network activity.
  if (ctx->out.pointError) {
    throw ctx->out.pointError;
  }
  if (ctx->out.has_point && ctx->out.point.is_map()) {
    ctx->point = ctx->out.point;
    return ctx->point;
  }

  OperationPtr op = ctx->op;

  Value allowop = option(ctx, DERIVED().allowop);
  std::vector<std::string> keys = opKeys(ctx);
  if (std::none_of(keys.begin(), keys.end(),
        [&](const std::string& key) { return allows(allowop, key); })) {
    std::string action = opAction(ctx);
    throw ctx->makeError("point_op_allow",
        "Operation \"" + op->name + (action.empty() ? "" : ":" + action) +
        "\" not allowed by SDK option " + optionPath("allow.op") + " value: \"" +
        allowText(option(ctx, OPTION("allow.op"))) + "\"");
  }

  if (op->points.empty()) {
    throw ctx->makeError("point_no_points",
        "Operation \"" + op->name + "\" has no endpoint definitions.");
  }

  Value reqselector;
  Value selector;
  if (op->input == "data") {
    reqselector = ctx->reqdata;
    selector = ctx->data;
  } else {
    reqselector = ctx->reqmatch;
    selector = ctx->match;
  }

  // A lone point still needs the call's action to agree with its own; the
  // selection below refuses a mismatch either way.
  if (op->points.size() == 1 &&
      sameAction(getp(reqselector, "$action"),
                 getp(Helpers::toMapAny(getp(op->points[0], "select")), "$action"))) {
    ctx->point = op->points[0];
  } else {
    // Of the points the call satisfies, the one whose path it names most
    // closely; the first of equals.
    Value point;
    long best = -1;
    for (size_t i = 0; i < op->points.size(); i++) {
      Value cand = op->points[i];
      Value selectDef = Helpers::toMapAny(getp(cand, "select"));
      bool found = true;

      if (selector.is_map() && selectDef.is_map()) {
        Value exist = getp(selectDef, "exist");
        if (exist.is_list()) {
          for (const auto& ek : *exist.as_list()) {
            std::string existkey = ek.is_string() ? ek.as_string() : "";
            if (!present(ctx, reqselector, selector, cand, existkey)) {
              found = false;
              break;
            }
          }
        }
      }

      if (found) {
        Value reqAction = getp(reqselector, "$action", Value(nullptr));
        Value selectAction = getp(selectDef, "$action", Value(nullptr));
        if (reqAction != selectAction) found = false;
      }

      if (found && !outdone(ctx, reqselector, cand)) {
        long score = static_cast<long>(named(reqselector, cand));
        if (best < score) {
          point = cand;
          best = score;
        }
      }
    }
    bool matched = -1 < best;

    // select.exist can list more than the params needed to pick a point (for
    // /boards/{id} it is Trello's 17 optional query-includes), so a plain
    // {id} call matches NOTHING. Fall back to the entity's own route rather
    // than whichever point came last.
    if (!matched) {
      // A request naming an action reaches here only because that action's
      // own point failed its exist test, so it is unbuildable whatever we
      // pick. Refuse it BEFORE choosing a fallback: the guard below compares
      // the chosen point's $action and would wave the request through
      // whenever the fallback lands on the action point itself.
      Value unmatchedAction = getp(reqselector, "$action", Value(nullptr));
      if (!unmatchedAction.is_null()) {
        std::vector<Value> acting;
        for (const auto& cand : op->points) {
          Value candSelect = Helpers::toMapAny(getp(cand, "select"));
          if (unmatchedAction == getp(candSelect, "$action", Value(nullptr))) acting.push_back(cand);
        }
        if (acting.empty()) {
          throw ctx->makeError("point_action_invalid",
              "Operation \"" + op->name + "\" action \"" +
              Struct::stringify(unmatchedAction) + "\" is not valid.");
        }
        std::vector<std::string> missing = absent(ctx, reqselector, selector, acting);
        std::string names;
        for (size_t i = 0; i < missing.size(); i++) names += (0 < i ? ", " : "") + missing[i];
        throw ctx->makeError("point_no_match",
            "Operation \"" + op->name + "\" action \"" + Struct::stringify(unmatchedAction) +
            "\" has no endpoint whose required fields are all given (missing: " + names + ").");
      }

      // A call without an action falls back to a point without one, as
      // generation does, and only to a route the call can fill.
      std::vector<Value> plain;
      for (const auto& cand : op->points) {
        if (getp(Helpers::toMapAny(getp(cand, "select")), "$action", Value(nullptr)).is_null()) {
          plain.push_back(cand);
        }
      }
      if (plain.empty()) {
        throw ctx->makeError("point_action_required",
            "Operation \"" + op->name +
            "\" has only action endpoints; pass $action to choose one.");
      }
      std::vector<Value> fillable;
      for (const auto& cand : plain) {
        if (unfilled(ctx, cand).empty()) fillable.push_back(cand);
      }

      if (fillable.empty()) {
        std::string missing;
        for (const auto& name : unfilled(ctx, ownPoint(plain))) {
          missing += (missing.empty() ? "" : ", ") + name;
        }
        throw ctx->makeError("point_no_match",
            "Operation \"" + op->name +
            "\" has no endpoint whose path parameters are all given (missing: " + missing + ").");
      }

      point = ownPoint(fillable);
    }

    if (reqselector.is_map()) {
      Value reqAction = getp(reqselector, "$action", Value(nullptr));
      if (!reqAction.is_null() && point.is_map()) {
        Value pointSelect = Helpers::toMapAny(getp(point, "select"));
        Value pointAction = getp(pointSelect, "$action", Value(nullptr));
        if (reqAction != pointAction) {
          throw ctx->makeError("point_action_invalid",
              "Operation \"" + op->name + "\" action \"" + Struct::stringify(reqAction) + "\" is not valid.");
        }
      }
    }

    ctx->point = point;
  }

  return ctx->point;
}

}  // namespace

// Once the point is known, a body of bytes it answers is refused and the
// binary values of the call are lifted out of the data.
Value makePoint(CtxPtr ctx) {
  Value point = selectPoint(ctx);
  bytesRefused(ctx);
  liftSources(ctx);
  return point;
}

}  // namespace util
}  // namespace sdk
