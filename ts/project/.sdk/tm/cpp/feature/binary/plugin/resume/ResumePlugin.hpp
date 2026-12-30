// The binary feature's resume plugin (mirrors ResumePlugin.ts): a save()
// that survives a broken body, asked again from the verified offset with
// If-Range, and the token of a partial it keeps. It reaches the feature only
// through the values the feature hands it (BinaryResumeEnv). This SDK ships
// no transport: a request again goes through ctx->utility->fetcher, so the
// supplied system.fetch and every feature that wraps it answer it.

#ifndef SDK_FEATURE_BINARY_RESUME_PLUGIN_HPP
#define SDK_FEATURE_BINARY_RESUME_PLUGIN_HPP

#include <algorithm>
#include <map>
#include <memory>
#include <optional>
#include <string>

#include "../../../../utility/clean.hpp"
#include "../../BinaryFeature.hpp"

namespace sdk {

namespace binaryresume {

constexpr int64_t ATTEMPTS = 5;

// Failures another attempt cannot mend.
inline bool final(const std::string& code) {
  static const char* const FINAL[] = { "binary_truncated", "binary_too_large", "binary_digest_mismatch",
    "binary_type_unexpected", "binary_changed", "binary_range_ignored", "binary_resume_invalid",
    "binary_path_refused", "binary_exists", "request_aborted" };
  return std::find(std::begin(FINAL), std::end(FINAL), code) != std::end(FINAL);
}

inline SdkErrorPtr invalid(const CtxPtr& ctx, const std::string& why) {
  return ctx->makeError("binary_resume_invalid", "The resume token does not fit this download: " +
    why + ".");
}

inline SdkErrorPtr notBase64(const CtxPtr& ctx, const std::string& algorithm) {
  return ctx->makeError("binary_digest_mismatch", "The server's " + algorithm +
    " digest is not a base64 value.");
}

inline std::string header(const Value& headers, const std::string& name) {
  return util::trimmed(util::headerValue(headers, name));
}

// Only a strong validator names one version of a file.
inline bool strong(const std::string& etag) {
  std::string t = util::trimmed(etag);
  return 2 <= t.size() && '"' == t.front() && t.size() - 1 == t.find('"', 1);
}

// A partial answer that continues a partial file: the same strong
// validator, from the offset, to the end of the file. The file's length, or
// -1 where it does not continue; one not yet known (-1) is the answer's.
// The token's first answer and a resume inside one save() are held to it.
inline int64_t continues(const ResponsePtr& res, int64_t offset, int64_t total, const std::string& etag) {
  if (206 != res->status || !strong(etag) || header(res->headers, "etag") != etag) return -1;
  std::optional<util::ContentRange> range = util::contentRange(header(res->headers, "content-range"));
  if (!range || range->first != offset) return -1;
  int64_t end = 0 <= total ? total : 0 <= range->total ? range->total : range->last + 1;
  return (total < 0 || range->total == total) && range->last == end - 1 ? end : -1;
}

inline bool sha256Form(const std::string& text) {
  if (44 != text.size() || '=' != text[43]) return false;
  for (std::size_t i = 0; i < 43; i++) {
    char c = text[i];
    if (!ascii::alnum(c) && '+' != c && '/' != c) return false;
  }
  return true;
}

// A token the caller kept, checked against the call that would use it.
inline void check(const CtxPtr& ctx, const BinaryResumeToken& token, const std::string& entity,
                  const std::map<std::string, std::string>& match, const std::string& slot) {
  if (token.entity != entity || token.slot != slot) throw invalid(ctx, "it is for another entity or slot");
  // The token an error carries is a cleaned copy, its match too.
  std::map<std::string, std::string> cleaned = match;
  for (auto& kv : cleaned) kv.second = util::cleanString(util::cleanConfig(ctx), kv.second);
  if (token.match != match && token.match != cleaned) throw invalid(ctx, "it is for another record");
  if (!strong(token.etag)) throw invalid(ctx, "it holds no strong validator");
  if (token.offset < 1 || token.size <= token.offset) throw invalid(ctx, "its offset is not within its size");
  if (!sha256Form(token.sha256)) throw invalid(ctx, "it does not bind its partial file's content");
}

// One save()'s loop: the answer being read, what is verified so far, and
// the digests carried across attempts.
struct Run {
  const BinaryResumeEnv& env;
  CtxPtr ctx;
  BinaryTransfer& t;
  BinarySink& out;
  ResponsePtr res;
  BinaryExpect expect;
  std::string etag;
  int64_t total = -1;
  int64_t offset = 0;
  std::optional<BinaryOffered> digest;
  std::optional<BinaryHasher> hash;
  // A continuation's own digest: of its part, never of the file.
  std::optional<BinaryOffered> partDigest;
  std::optional<BinaryHasher> partHash;

  Run(const BinaryResumeEnv& e, const CtxPtr& c, BinaryTransfer& tr, BinarySink& o)
      : env(e), ctx(c), t(tr), out(o) {}

  bool aborted() const { return ctx->ctrl && ctx->ctrl->cancelled(); }

  std::optional<BinaryHasher> hasher(const std::optional<BinaryOffered>& d) const {
    return d ? env.hasher(d->algorithm) : std::nullopt;
  }

  // A final failure: the partial kept with its token where the call asked
  // and a resume could mend it, else removed.
  [[noreturn]] void fail(const SdkErrorPtr& failure) {
    SdkErrorPtr err = util::bodyFailure(ctx, failure, offset, total);
    res->cancelBody();
    // A partial is kept only while it holds exactly the bytes its token binds.
    bool keep = t.keepPartial && 0 < offset && offset == out.size() && strong(etag) && 0 <= total &&
      offset < total && "binary_digest_mismatch" != err->code;
    if (keep) {
      out.keep();
      BinaryResumeToken token;
      token.entity = env.entity;
      token.match = env.match;
      token.slot = t.slot;
      token.part = out.part();
      token.offset = offset;
      token.size = total;
      token.etag = etag;
      token.sha256 = out.sha256();
      env.keepToken(token);
      err->resume = std::make_shared<BinaryResumeToken>(token);
    } else {
      std::string part = out.part();
      out.abort();
      env.dropToken(part);
    }
    throw err;
  }

  // Throws what fn throws through fail().
  template <typename F>
  void guarded(F fn) {
    try {
      fn();
    } catch (const SdkErrorPtr& err) {
      fail(err);
    }
  }

  // The answer is let go and the partial left exactly as it was.
  [[noreturn]] void leave(const SdkErrorPtr& err) {
    res->cancelBody();
    out.keep();
    throw err;
  }

  // The Content-Digest a continuation offers, checked over its own bytes.
  void partOf(const ResponsePtr& answer) {
    partDigest.reset();
    partHash.reset();
    if (!util::contentCoding(answer->headers).empty() || !env.digest) return;
    std::optional<BinaryOffered> offered = env.offeredDigest(util::headerValue(answer->headers, "content-digest"));
    if (offered && offered->invalid) fail(notBase64(ctx, offered->algorithm));
    partDigest = offered;
    partHash = hasher(offered);
  }

  // A whole answer (a 200) replaces whatever the partial held.
  void whole(const ResponsePtr& answer, const BinaryExpect& ex) {
    out.truncate();
    offset = 0;
    total = ex.length;
    digest = ex.digest;
    expect = ex;
    etag = header(answer->headers, "etag");
  }

  bool resumable(const SdkErrorPtr& err) const { return !final(err->code) && !aborted(); }

  // One answer's body appended to the partial: null when it is whole, else
  // the failure, and whether another attempt can mend it. The answer is let
  // go however its body ends, before the rest is asked for.
  SdkErrorPtr drain(bool& mendable) {
    SdkErrorPtr failure = append(mendable);
    res->cancelBody();
    return failure;
  }

  SdkErrorPtr append(bool& mendable) {
    mendable = false;
    for (;;) {
      if (aborted()) return ctx->makeError("request_aborted", "request aborted");
      std::string chunk;
      try {
        chunk = res->readChunk(ctx);
      } catch (const SdkErrorPtr& err) {
        if (aborted()) return ctx->makeError("request_aborted", "request aborted");
        mendable = resumable(err);
        return err;
      }
      if (chunk.empty()) break;
      int64_t next = offset + static_cast<int64_t>(chunk.size());
      if (0 <= total && total < next) {
        return ctx->makeError("binary_truncated", "The server sent more than the " +
          std::to_string(total) + " bytes it declared.");
      }
      if (0 <= expect.cap && expect.cap < next) {
        return ctx->makeError("binary_too_large", "response: body is longer than " + expect.capName +
          " (" + std::to_string(expect.cap) + " bytes)");
      }
      if (hash) hash->update(chunk);
      if (partHash) partHash->update(chunk);
      try {
        out.write(chunk);
      } catch (const SdkErrorPtr& err) {
        return err;
      }
      offset = next;
      t.count = next;
      if (t.tick) t.tick(false);
    }
    if (0 <= total && offset != total) {
      mendable = !aborted();
      return ctx->makeError("binary_truncated", "The server sent " + std::to_string(offset) +
        " of the " + std::to_string(total) + " bytes it declared.");
    }
    return nullptr;
  }

  // The rest of the file asked again, from what is verified so far, through
  // the transport seam: retry, timeout, netsim and the mock all apply to it.
  ResponsePtr again(SdkErrorPtr& err) {
    try {
      Value def = ctx->utility->makeFetchDef(ctx);
      Value headers = vmap();
      Value given = getp(def, "headers");
      if (given.is_map()) {
        for (const auto& kv : *given.as_map()) {
          std::string name = lowerOf(kv.first);
          if ("range" != name && "if-range" != name) map_put(headers, kv.first, kv.second);
        }
      }
      map_put(headers, "range", Value("bytes=" + std::to_string(offset) + "-" +
        (0 <= total ? std::to_string(total - 1) : std::string())));
      map_put(headers, "if-range", Value(etag));
      map_put(def, "headers", headers);
      if (aborted()) throw ctx->makeError("request_aborted", "request aborted");
      Value got = ctx->utility->fetcher(ctx, as_str(getp(def, "url")), def);
      if (!got.is_map()) throw ctx->makeError("request_no_response", "response: undefined");
      return std::make_shared<Response>(got);
    } catch (const SdkErrorPtr& e) {
      err = aborted() ? ctx->makeError("request_aborted", "request aborted") : e;
      return nullptr;
    }
  }

  // Takes the answer in place of the one being read, which is let go.
  void answered(const ResponsePtr& next) {
    res->cancelBody();
    res = next;
  }

  // A request until one is answered, or the attempts are spent; returns once
  // the next body is ready to drain.
  void resumeFromHere(int& attempt, int64_t attempts, bool restart, bool identity,
                      const SdkErrorPtr& failure) {
    for (;;) {
      attempt++;
      t.attempt = attempt;
      SdkErrorPtr err;
      ResponsePtr next = again(err);
      if (!next) {
        if (attempts <= attempt || !resumable(err)) fail(err ? err : failure);
        continue;
      }

      if (206 == next->status) {
        answered(next);
        int64_t end = continues(next, offset, total, etag);
        if (end < 0) {
          fail(ctx->makeError("binary_truncated", "The server answered a resume with a range other "
            "than the rest of the file."));
        }
        total = end;
        t.total = total;
        guarded([&]() { util::answeredFile(ctx, next->headers, identity); });
        partOf(next);
        t.restarted = false;
        return;
      }

      if (200 == next->status) {
        std::string tag = header(next->headers, "etag");
        answered(next);
        if (!restart && tag != etag) {
          fail(ctx->makeError("binary_changed", "The file changed during the download, and this "
            "SDK does not restart one (option restart: false)."));
        }
        BinaryExpect ex;
        guarded([&]() { ex = env.expect(ctx, next); });
        partDigest.reset();
        partHash.reset();
        try {
          whole(next, ex);
        } catch (const SdkErrorPtr&) {
          // Raised as it is, past fail(): the answer in hand and the partial
          // are still let go.
          res->cancelBody();
          std::string part = out.part();
          out.abort();
          env.dropToken(part);
          throw;
        }
        hash = hasher(digest);
        t.total = total;
        t.count = 0;
        t.restarted = true;
        return;
      }

      answered(next);
      fail(ctx->makeError("binary_truncated", "The download broke at " + std::to_string(offset) +
        (0 <= total ? " of " + std::to_string(total) : std::string()) +
        " bytes, and a resume was answered with status " + std::to_string(next->status) + "."));
    }
  }
};

// A download into a file that survives a broken body: appended where the
// answer is the same version, restarted from zero where it is not, and
// never a file that joins one version to another. It runs in the receive
// step, so the operation is still one.
inline void receive(const BinaryResumeEnv& env, const CtxPtr& ctx, const ResponsePtr& response,
                    BinaryTransfer& t, const BinaryExpect& expect, BinarySink& out) {
  const Value& opts = env.options;
  const std::optional<BinaryResumeToken>& from = t.resumeFrom;
  // A range the caller asked for is one answer, never resumed.
  int64_t attempts = t.ranged && !from ? 1 : util::numericOption(getp(opts, "attempts"), ATTEMPTS, 1);
  bool restart = !is_false(getp(opts, "restart"));
  bool identity = !is_false(getp(opts, "identity"));
  bool require = is_true(getp(opts, "requireDigest"));

  Run r(env, ctx, t, out);
  r.res = response;
  r.expect = expect;
  r.etag = header(response->headers, "etag");
  r.total = expect.length;
  r.digest = expect.digest;

  // A token's partial takes only its continuation, or a whole file where a
  // restart is allowed; anything else leaves it as it was.
  if (from) {
    if (0 <= continues(response, from->offset, from->size, from->etag)) {
      r.offset = from->offset;
      r.total = from->size;
      r.digest = expect.coded ? std::nullopt : env.offeredDigest(util::headerValue(response->headers, "repr-digest"));
      if (r.digest && r.digest->invalid) r.fail(notBase64(ctx, r.digest->algorithm));
      if (!env.digest) r.digest.reset();
      // Only a digest of the whole file can stand for it.
      if (!r.digest && require) {
        r.leave(ctx->makeError("binary_digest_required", "The server offered no digest of the whole "
          "file with the rest of it, and this SDK requires one (option " +
          util::featurePath("binary", "requireDigest") + ")."));
      }
      r.partOf(response);
      t.restarted = false;
    } else if (206 == response->status || !restart) {
      r.leave(206 == response->status
        ? invalid(ctx, "the server answered a range other than the rest of the file")
        : r.etag != from->etag
        ? ctx->makeError("binary_changed", "The file changed since the partial was kept.")
        : invalid(ctx, "the server answered the whole file where the rest was asked for"));
    } else {
      r.guarded([&]() { r.whole(response, expect); });
      t.restarted = true;
    }
  }

  r.hash = r.hasher(r.digest);
  if (r.hash && 0 < r.offset) {
    r.guarded([&]() { out.read([&r](const std::string& chunk) { r.hash->update(chunk); }); });
  }
  t.total = r.total;
  t.count = r.offset;

  int attempt = 1;
  t.attempt = attempt;
  for (;;) {
    bool mendable = false;
    SdkErrorPtr failure = r.drain(mendable);
    if (!failure) break;
    if (!mendable || 0 == r.offset || !strong(r.etag) || attempts <= attempt) r.fail(failure);
    r.resumeFromHere(attempt, attempts, restart, identity, failure);
  }

  if (r.partHash && r.partHash->finish() != r.partDigest->value) {
    r.partHash.reset();
    r.fail(ctx->makeError("binary_digest_mismatch", "The rest of the file does not match its " +
      r.partDigest->algorithm + " digest."));
  }

  if (r.hash) {
    std::string got = r.hash->finish();
    r.hash.reset();
    if (got != r.digest->value) {
      r.fail(ctx->makeError("binary_digest_mismatch", "The file does not match its " +
        r.digest->algorithm + " digest."));
    }
    if (t.info) {
      t.info->digest = r.digest->algorithm;
      t.info->verified = true;
    }
  } else if (r.digest && t.info) {
    t.info->digest = r.digest->algorithm;
    t.info->verified = false;
  }

  std::string part = out.part();
  try {
    out.commit();
  } catch (...) {
    out.abort();
    throw;
  }
  env.dropToken(part);
}

} // namespace binaryresume

inline std::shared_ptr<BinaryPlugin> binaryResumePlugin() {
  auto p = std::make_shared<BinaryPlugin>();
  p->name = "resume";
  p->check = binaryresume::check;
  p->receive = binaryresume::receive;
  return p;
}

} // namespace sdk

#endif // SDK_FEATURE_BINARY_RESUME_PLUGIN_HPP
