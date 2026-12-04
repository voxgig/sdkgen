#pragma once

#include <string>

#include "../core/types.hpp"

namespace sdk {
namespace util {

// Content type every GraphQL-over-HTTP request uses.
constexpr const char* GRAPHQL_CONTENT_TYPE = "application/json";

Value graphqlBody(CtxPtr ctx);
bool graphqlErrors(CtxPtr ctx);
std::string graphqlErrorCode(const Value& gqlerr);

}  // namespace util
}  // namespace sdk
