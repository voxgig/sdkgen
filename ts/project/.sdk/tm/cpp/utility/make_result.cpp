#include "make_result.hpp"

#include "../core/sdk.hpp"

namespace sdk {
namespace util {

ResultPtr makeResult(CtxPtr ctx) {
  if (ctx->out.result) {
    return ctx->out.result;
  }

  UtilityPtr utility = ctx->utility;
  OperationPtr op = ctx->op;
  Entity* entity = ctx->entity;
  SpecPtr spec = ctx->spec;
  ResultPtr result = ctx->result;

  if (!spec) throw ctx->makeError("result_no_spec", "Expected context spec property to be defined.");
  if (!result) throw ctx->makeError("result_no_result", "Expected context result property to be defined.");

  spec->step = "result";

  utility->transformResponse(ctx);

  if (op->name == "list") {
    Value resdata = result->resdata;
    result->resdata = vlist();

    if (resdata.is_list() && !resdata.as_list()->empty() && entity != nullptr) {
      // The java donor wraps each item into an Entity object; C++ Value
      // cannot hold entity instances, so the list result carries the item
      // data maps (entityListToData treats a map item as its own data).
      // Entities are still constructed + data()-loaded so hooks fire and
      // per-item side effects match the donor.
      Value entities = vlist();
      for (const auto& entry : *resdata.as_list()) {
        EntityPtr ent = entity->make();
        ent->data(entry);
        entities.as_list()->push_back(entry);
        (void)ent;
      }
      result->resdata = entities;
    }
  }

  if (ctx->ctrl->explain.is_map()) {
    map_put(ctx->ctrl->explain, "result", result->toValue());
  }

  return result;
}

}  // namespace util
}  // namespace sdk
