// ProjectName SDK - what a file transfer is, wherever the fetcher sees one
// (mirrors utility/TransferUtility.ts): the transfer a request carries, the
// checks every file answer passes (the binary feature and the core read call
// the same functions), the connect and idle limits around a supplied fetch,
// the hop rule a governed request is held to, and the bytes a record of it
// counts.

#pragma once

#include <cmath>
#include <cstdint>
#include <functional>
#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "../core/types.hpp"
#include "../feature/options.hpp"
#include "binary.hpp"
#include "clean.hpp"

namespace sdk {
namespace util {

// The transfer a request carries: the fetch definition's, else the call's
// (ctx->transfer, else ctrl.transfer).
struct TransferView {
  bool present = false;
  std::string direction;
  std::string slot;
  BinaryTransferPtr record;
  Value map = Value::undef();
};

TransferView transferView(const CtxPtr& ctx, const Value& fetchdef);
int64_t digitsOf(const std::string& s);
std::string trimmed(const std::string& s);
// A numeric header, digits only: absent when missing or not all digits,
// unfit when it does not fit a safe integer.
enum class HeaderInt { Absent, Stated, Unfit };

HeaderInt headerInteger(const Value& headers, const std::string& name, int64_t& out);
// `bytes <first>-<last>/<total or *>`, digits only within a safe integer,
// first <= last < total (total -1 when `*`).
struct ContentRange {
  int64_t first = 0;
  int64_t last = 0;
  int64_t total = -1;
};

std::optional<ContentRange> contentRange(const std::string& header);
bool rangeAnswered(const BinaryTransfer& t, const ContentRange& answered);
SdkErrorPtr bodyFailure(const CtxPtr& ctx, const SdkErrorPtr& err, int64_t count,
                        int64_t total);
std::string essence(const std::string& type);
std::string contentCoding(const Value& headers);
std::string answeredFile(const CtxPtr& ctx, const Value& headers, bool identity);
SdkErrorPtr lengthFailure(const CtxPtr& ctx, int64_t count, int64_t length, bool ended);
std::string cutUtf8(const std::string& text, std::size_t max);
bool transferIdempotent(const CtxPtr& ctx, const Value& fetchdef);
// The error of a request that failed and cannot go again, with its failure,
// an error or else the answer, as the cause.
SdkErrorPtr bodySpent(const CtxPtr& ctx, const Value& res, const SdkErrorPtr& err,
                      const std::string& again);
// The definition for another attempt: a body that streams is a fresh copy,
// none where its sources can be read only once.
std::optional<Value> resend(const Value& fetchdef);
bool transferMoved(const CtxPtr& ctx, std::string& slot, std::string& direction,
                   int64_t& bytes);
Value callValue(const Value& fn, const Value& arg);
// Lets go of the stream of a transport's answer that is not handed on.
void cancelBody(const Value& answer);
Value transferTimedFetch(const CtxPtr& ctx, const Value& fetchdef,
                         const std::function<Value(const Value&)>& send);
// ---- the hop rule, around whatever fetch is supplied -------------------------

constexpr int REDIRECT_MAX = 5;

// The scheme, the host as a URL writes it (its port only when not the
// scheme's own), and the host's name alone.
struct Origin {
  std::string scheme;
  std::string hostname;
  std::string host;
};

std::optional<Origin> originParts(const std::string& url);
bool sameOrigin(const std::string& a, const std::string& b);
std::vector<std::string> transferHosts(const CtxPtr& ctx);
SdkErrorPtr redirectRefused(const CtxPtr& ctx, int status, const std::string& why);
std::string joinUrl(const std::string& base, const std::string& location);
std::vector<std::string> capabilityForms(const CtxPtr& ctx, const std::string& url);
void registerLocation(const CtxPtr& ctx, const std::string& requested, const Value& res);
bool governed(const CtxPtr& ctx, const Value& fetchdef);
bool isCredential(const CtxPtr& ctx, const std::string& name, const Value& value);
struct Hop {
  enum Kind { Answer, Refuse, Follow } kind = Answer;
  std::string why;
  std::string next;
  bool toget = false;
  bool cross = false;
};

Hop nextHop(const CtxPtr& ctx, const std::string& url, const Value& def, const Value& res,
            int hops);
// ---- faults inside a body (netsim's and the test feature's `body`) -------------

// `body: { cut: { after, times }, stall: { after, ms, times }, corrupt: { at,
// times } }`, each kind counted down per answer it applied to. The stall
// waits through the options' `sleep`.
class BodyFaults {
public:
  BodyFaults(const Value& spec, const Value& options) : spec_(spec.is_map() ? spec : Value::undef()),
      options_(options) {
    for (int i = 0; i < 3; i++) {
      Value fault = getp(spec_, KINDS[i]);
      left_[i] = fault.is_map() ? numericOption(getp(fault, "times"), 1) : 0;
    }
  }

  // A transfer's 2xx answer with a body of bytes or a stream, its body
  // faulted by each kind with times left; any other answer passes untouched
  // and spends nothing.
  Value apply(const CtxPtr& ctx, const Value& res, const Value& fetchdef) {
    if (!spec_.is_map() || !res.is_map()) return res;
    TransferView view = transferView(ctx, fetchdef);
    Value s = getp(res, "status");
    int status = s.is_number() ? static_cast<int>(s.as_double()) : 0;
    if (!view.present || status < 200 || 300 <= status) return res;
    Value stream = mapget(res, "stream");
    Value body = getp(res, "body");
    // A JSON answer carries text too: a whole body is the file's only on a read.
    bool bytes = body.is_string() && "read" == view.direction;
    if (!stream.is_injector() && !bytes) return res;
    auto b = std::make_shared<Faulty>();
    bool any = false;
    {
      std::lock_guard<std::mutex> hold(lock_);
      int64_t* marks[3] = { &b->cut, &b->stall, &b->corrupt };
      for (int i = 0; i < 3; i++) {
        if (0 < left_[i]) {
          left_[i]--;
          *marks[i] = numericOption(getp(getp(spec_, KINDS[i]), 2 == i ? "at" : "after"), 0);
          any = true;
        }
      }
    }
    if (!any) return res;
    if (0 <= b->stall) b->stallMs = numericOption(getp(getp(spec_, "stall"), "ms"), 0);
    b->inner = stream.is_injector() ? stream : Value::undef();
    if (!stream.is_injector()) b->whole = body;
    b->sleep = fopt::foptSleep(options_);
    Value out = vmap();
    for (const auto& kv : *res.as_map()) map_put(out, kv.first, kv.second);
    map_put(out, "stream", Value(vs::Injector([b](vs::Injection&, const Value& arg, const std::string&,
                                                   const Value&) -> Value { return b->next(arg); })));
    return out;
  }

private:
  static constexpr const char* KINDS[3] = { "cut", "stall", "corrupt" };

  struct Faulty {
    Value inner = Value::undef();
    Value whole = Value::undef();
    int64_t cut = -1;
    int64_t stall = -1;
    int64_t corrupt = -1;
    int64_t stallMs = 0;
    int64_t at = 0;
    bool stalled = false;
    std::string chunk;
    std::size_t chunkAt = 0;
    fopt::SleepFn sleep;

    Value cutError() const {
      return vmap({ { "error", Value("Simulated connection cut after " + std::to_string(cut) + " bytes") },
        { "code", Value("netsim_cut") } });
    }

    // The next piece: each chunk split at the marks, so a cut or a stall
    // falls on its byte whatever the chunking.
    Value next(const Value& arg) {
      if (arg.is_string() && "cancel" == arg.as_string()) {
        if (inner.is_injector()) callValue(inner, Value("cancel"));
        inner = Value::undef();
        whole = Value::undef();
        chunk.clear();
        chunkAt = 0;
        return Value::undef();
      }
      while (chunk.size() <= chunkAt) {
        Value got = Value::undef();
        if (inner.is_injector()) {
          got = callValue(inner, Value::undef());
          if (got.is_map()) return got;
        } else if (whole.is_string()) {
          got = whole;
          whole = Value::undef();
        }
        if (!got.is_string() || got.as_string().empty()) {
          chunk.clear();
          chunkAt = 0;
          if (0 <= cut && cut <= at) return cutError();
          return Value::undef();
        }
        chunk = got.as_string();
        chunkAt = 0;
      }
      if (0 <= cut && cut <= at) return cutError();
      if (0 <= stall && !stalled && stall <= at) {
        stalled = true;
        if (sleep) sleep(static_cast<int>(stallMs));
      }
      int64_t len = static_cast<int64_t>(chunk.size() - chunkAt);
      int64_t mark = -1;
      for (int64_t m : { cut, stall }) {
        if (at < m && m < at + len && (mark < 0 || m < mark)) mark = m;
      }
      int64_t take = mark < 0 ? len : mark - at;
      std::string piece = chunk.substr(chunkAt, static_cast<std::size_t>(take));
      if (0 <= corrupt && at <= corrupt && corrupt < at + take) {
        piece[static_cast<std::size_t>(corrupt - at)] =
          static_cast<char>(piece[static_cast<std::size_t>(corrupt - at)] ^ 0xff);
      }
      chunkAt += static_cast<std::size_t>(take);
      at += take;
      return Value(piece);
    }
  };

  Value spec_;
  Value options_;
  int64_t left_[3] = { 0, 0, 0 };
  std::mutex lock_;
};

using BodyFaultsPtr = std::shared_ptr<BodyFaults>;

}  // namespace util
}  // namespace sdk
