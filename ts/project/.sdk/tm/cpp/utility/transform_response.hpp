#pragma once

#include "../core/types.hpp"

namespace sdk {
namespace util {

Value formPath(const Value& form);

Value transformResponse(CtxPtr ctx);

}  // namespace util
}  // namespace sdk
