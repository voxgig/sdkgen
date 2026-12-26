#pragma once

#include "../core/types.hpp"

namespace sdk {
namespace util {

Value makeOptions(CtxPtr ctx);

// The secrets and station features supply the credential at the transport,
// after the construction check and the auth step.
bool secretsActive(const Value& options);

// The first digest a signing scheme needs that this SDK cannot compute, or "".
std::string uncarriedDigest(const Value& scheme);
std::string digestRefusal(const std::string& sdkname, const std::string& scheme,
                          const std::string& digest);

}  // namespace util
}  // namespace sdk
