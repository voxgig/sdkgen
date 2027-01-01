// An upload session's driver (mirrors BinarySession.ts): send() is a loop
// over the entity's own operations, reading the offset and appending from it
// in chunks, each one run of the pipeline; the dialect's plugin says what
// goes on the wire. What is kept of a session lives on its entity instance
// (SdkEntity::binarySession), so nothing is kept on the feature.

#ifndef SDK_FEATURE_BINARY_SESSION_HPP
#define SDK_FEATURE_BINARY_SESSION_HPP

#include <algorithm>
#include <chrono>
#include <functional>
#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "../../core/types.hpp"
#include "../../utility/origin.hpp"
#include "../../utility/sha2.hpp"
#include "BinaryFeature.hpp"

namespace sdk {

namespace binarysession {

constexpr int64_t CHUNK = 8388608;
constexpr int64_t ATTEMPTS = 5;
constexpr long long PROGRESS_INTERVAL = 100;
// The least a server may hold an append to while more than that is left.
constexpr int64_t APPEND_FLOOR = 1024;
constexpr int64_t READ_MAX = 65536;

// What the driver needs of the feature, as plain values.
struct Env {
  Value options = Value::undef();
  BinaryPluginPtr tus;
  BinaryPluginPtr rufh;
  const void* owner = nullptr;
  bool write = true;
  std::function<SdkErrorPtr(const CtxPtr&)> denied;
};

inline SdkErrorPtr coded(const CtxPtr& ctx, const std::string& code, const std::string& msg,
                         int status = -1) {
  SdkErrorPtr err = ctx->makeError(code, msg);
  if (0 <= status) err->status = status;
  return err;
}

inline SdkErrorPtr gone(const CtxPtr& ctx, int status) {
  return coded(ctx, "binary_session_expired", "The upload session is gone (HTTP " +
    std::to_string(status) + "): it expired or was abandoned; open a new one.", status);
}

inline SdkErrorPtr conflict(const CtxPtr& ctx, const std::string& why) {
  return coded(ctx, "binary_session_conflict", "The session " + why + ".", 409);
}

// A length or offset beyond the integer the transfer record counts in.
inline SdkErrorPtr unfit(const CtxPtr& ctx) {
  return conflict(ctx, "answered an offset or a length that does not fit a safe integer");
}

inline SdkErrorPtr spent(const CtxPtr& ctx) {
  return coded(ctx, "binary_source_spent", "A stream source is read once: an append that failed "
    "after its bytes left cannot be sent again. Send a source that can be read again (bytes or "
    "a file) to resume.");
}

inline SdkErrorPtr invalid(const CtxPtr& ctx, const std::string& why) {
  return coded(ctx, "binary_resume_invalid", "The resume token " + why + ".");
}

inline std::string pluginName(const std::string& dialect) {
  return "tus" == dialect ? "session-tus" : "ietf" == dialect ? "session-rufh" : "";
}

// The URL is on an origin the entity's operations go to: the client's base, or
// a server that one of them declares.
inline bool ownOrigin(const CtxPtr& ctx, const std::string& entity, const std::string& url) {
  Value origins = vlist();
  Value ops = Struct::getpath(ctx->config, {"entity", entity, "op"});
  for (const auto& op : Struct::items(ops)) {
    Value points = getp(pair_val(op), "points");
    if (!points.is_list()) continue;
    for (const auto& point : *points.as_list()) {
      Value servers = getp(point, "servers");
      if (!servers.is_list()) continue;
      for (const auto& server : *servers.as_list()) {
        origins.as_list()->push_back(Value(util::serverUrl(ctx, server).url));
      }
    }
  }
  return util::apiOrigin(ctx, url, vmap({ { "origins", origins } }));
}

// The API's own origin, or a host the hosts option names.
inline bool reachable(const CtxPtr& ctx, bool own, const std::string& url) {
  if (own) return true;
  std::optional<util::Origin> o = util::originParts(url);
  if (!o) return false;
  for (const auto& name : util::transferHosts(ctx)) {
    if (name == o->hostname || name == o->host) return true;
  }
  return false;
}

// A running SHA-256 of a source's bytes from its start: `base` holds the
// bytes the server has acknowledged, `run` those read in order beyond them.
struct Prefix {
  sha2::Sha base = *sha2::sha_new("sha-256");
  sha2::Sha run = *sha2::sha_new("sha-256");
  int64_t at = 0;
  int64_t runAt = 0;

  void feed(int64_t from, const std::string& chunk) {
    int64_t end = from + static_cast<int64_t>(chunk.size());
    if (from <= runAt && runAt < end) {
      std::size_t skip = static_cast<std::size_t>(runAt - from);
      sha2::sha_update(&run, reinterpret_cast<const uint8_t*>(chunk.data()) + skip, chunk.size() - skip);
      runAt = end;
    }
  }

  std::string digest() const {
    sha2::Sha copy = base;
    return sha2::sha_finish(&copy);
  }
};

// The bytes of a source from an offset, one attempt each. A source that can
// be read again opens there afresh; a stream is read once, by every slice in
// turn, and is spent the moment a slice it fed fails.
class Cursor {
public:
  BinarySource source;
  bool failed = false;
  std::optional<Prefix> prefix;

  explicit Cursor(BinarySource src) : source(std::move(src)) {}

  bool replayable() const { return !source.reader || source.reader->replayable; }

  void open(const CtxPtr& ctx, int64_t start) {
    if (replayable()) {
      at_ = start;
      pending_.clear();
      if (source.reader) source.reader->startAt(ctx, start);
      return;
    }
    if (!opened_ && !failed) {
      opened_ = true;
      source.reader->startAt(ctx, start);
      at_ = start;
    }
    if (failed || start != at_) throw spent(ctx);
  }

  // At most `max` bytes from where the source stands; empty at its end. A
  // read of nothing answers nothing.
  std::string next(const CtxPtr& ctx, int64_t max) {
    if (max <= 0) return std::string();
    std::string chunk;
    if (!source.reader) {
      int64_t size = static_cast<int64_t>(source.data.size());
      if (at_ < size) {
        chunk = source.data.substr(static_cast<std::size_t>(at_),
          static_cast<std::size_t>(std::min(max, size - at_)));
      }
    } else {
      chunk = pending_.empty() ? source.reader->read(ctx) : std::move(pending_);
      pending_.clear();
      if (max < static_cast<int64_t>(chunk.size())) {
        pending_ = chunk.substr(static_cast<std::size_t>(max));
        chunk.resize(static_cast<std::size_t>(max));
      }
    }
    if (prefix) prefix->feed(at_, chunk);
    at_ += static_cast<int64_t>(chunk.size());
    return chunk;
  }

  // A source read again is closed between its attempts; a stream is not.
  void closeAttempt() {
    if (replayable() && source.reader) source.reader->close();
  }

  // The digest moves to a stated offset; false when the bytes up to it
  // cannot be read again.
  bool settle(const CtxPtr& ctx, int64_t offset) {
    if (!prefix) return false;
    if (offset != prefix->runAt) {
      if (!replayable()) return false;
      Prefix p = *prefix;
      int64_t from = offset < p.at ? 0 : p.at;
      p.run = 0 == from ? *sha2::sha_new("sha-256") : p.base;
      p.runAt = from;
      prefix.reset();
      try {
        open(ctx, from);
        while (p.runAt < offset) {
          std::string chunk = next(ctx, std::min(READ_MAX, offset - p.runAt));
          if (chunk.empty()) break;
          sha2::sha_update(&p.run, reinterpret_cast<const uint8_t*>(chunk.data()), chunk.size());
          p.runAt += static_cast<int64_t>(chunk.size());
        }
      } catch (...) {
        closeAttempt();
        throw;
      }
      closeAttempt();
      prefix = p;
      if (offset != prefix->runAt) return false;
    }
    prefix->base = prefix->run;
    prefix->at = offset;
    return true;
  }

  // No append reads a source that declares no bytes: what it gives is seen here.
  void checkEmpty(const CtxPtr& ctx) {
    if (!source.reader || 0 != source.reader->size) return;
    open(ctx, 0);
    next(ctx, 1);
    closeAttempt();
  }

  // The caller's source is let go: its reader closed, and a stream, which
  // has nothing to cancel, marked spent.
  void release() {
    failed = true;
    pending_.clear();
    if (!source.reader) return;
    source.reader->close();
    if (!source.reader->replayable) source.reader->spent = true;
  }

private:
  bool opened_ = false;
  int64_t at_ = 0;
  std::string pending_;
};
using CursorPtr = std::shared_ptr<Cursor>;

// One append's share of a source. It has no release of its own: the request
// that sends it never lets the caller's stream go between appends.
class SliceReader : public BinaryReader {
public:
  SliceReader(CursorPtr cursor, int64_t start, int64_t length)
      : cursor_(std::move(cursor)), start_(start), length_(length) {
    kind = "bytes";
    size = length;
    replayable = cursor_->replayable();
  }

  void start(const CtxPtr& ctx) override {
    cursor_->open(ctx, start_);
    left_ = length_;
  }

  std::string read(const CtxPtr& ctx) override {
    if (0 == left_) return std::string();
    std::string chunk = cursor_->next(ctx, std::min(left_, READ_MAX));
    if (chunk.empty()) {
      throw ctx->makeError("binary_source_refused", "The source ended " + std::to_string(left_) +
        " bytes before the size the session was given.");
    }
    left_ -= static_cast<int64_t>(chunk.size());
    return chunk;
  }

  void close() override { cursor_->closeAttempt(); }

private:
  CursorPtr cursor_;
  int64_t start_;
  int64_t length_;
  int64_t left_ = 0;
};

struct Offset {
  int64_t offset = 0;
  int64_t size = -1;
  int64_t limit = -1;
  std::optional<bool> complete;
};

inline CtxPtr ctxOf(const BinarySessionCall& call) {
  return call.entity->sdkClient()->rootctx;
}

inline BinaryPluginPtr dialectOf(const Env& env, const std::string& dialect) {
  return "tus" == dialect ? env.tus : "ietf" == dialect ? env.rufh : nullptr;
}

// A whole number at least zero, else -1.
inline int64_t wholeOf(const Value& v) {
  if (v.is_int()) return 0 <= v.as_int() ? v.as_int() : -1;
  if (v.is_double() && 0 <= v.as_double() && v.as_double() < 9007199254740992.0 &&
      v.as_double() == static_cast<double>(static_cast<int64_t>(v.as_double()))) {
    return static_cast<int64_t>(v.as_double());
  }
  return -1;
}

inline long long nowMs() {
  return std::chrono::duration_cast<std::chrono::milliseconds>(
    std::chrono::steady_clock::now().time_since_epoch()).count();
}

inline bool cancelled(const Value& ctrl) {
  return signalCancelled(getp(ctrl, "signal"));
}

// The caller's ctrl, copied, without its progress and with the transfer.
inline Value runCtrl(const Value& ctrl, const BinaryTransferPtr& t) {
  Value out = vmap();
  if (ctrl.is_map()) {
    for (const auto& kv : *ctrl.as_map()) {
      if ("progress" != kv.first) map_put(out, kv.first, kv.second);
    }
  }
  map_put(out, "transfer", binaryTransferValue(t));
  return out;
}

inline BinaryTransferPtr transfer(const Env& env, const BinaryPluginPtr& dialect, const std::string& phase,
                                  BinaryHeaders headers) {
  auto t = std::make_shared<BinaryTransfer>();
  t->slot = "";
  t->direction = "write";
  t->owner = env.owner;
  t->session = BinaryTransfer::Session{ dialect->dialect, phase, std::move(headers), std::nullopt };
  return t;
}

inline void runOp(const BinarySessionCall& call, const std::string& op, const Value& ctrl,
                  BinarySources body = {}) {
  SdkEntityPtr e = call.entity;
  if ("load" == op) e->load(vmap(), ctrl);
  else if ("update" == op) e->updateWith(vmap(), std::move(body), ctrl);
  else if ("patch" == op) e->patchWith(vmap(), std::move(body), ctrl);
  else if ("create" == op) e->createWith(vmap(), std::move(body), ctrl);
  else throw Helpers::unsupportedOp(op, e->getName());
}

inline BinaryHeaders answered(const BinaryTransferPtr& t) {
  return t->session && t->session->answer ? *t->session->answer : BinaryHeaders();
}

inline Offset offsetRead(const Env& env, const BinarySessionCall& call, const BinaryPluginPtr& dialect,
                         const Value& ctrl) {
  CtxPtr ctx = ctxOf(call);
  auto t = transfer(env, dialect, "offset", dialect->offsetHeaders());
  try {
    runOp(call, call.def.offset, runCtrl(ctrl, t));
  } catch (const SdkErrorPtr& err) {
    if (404 == err->status || 410 == err->status) throw gone(ctx, err->status);
    throw;
  }
  BinaryHeaders answer = answered(t);
  Value record = call.entity->data();
  int64_t told = dialect->offsetOf(answer);
  int64_t stated = dialect->sizeOf(answer);
  if (-2 == told || -2 == stated) throw unfit(ctx);
  Offset out;
  out.offset = 0 <= told ? told : std::max<int64_t>(0, wholeOf(getp(record, "offset")));
  out.size = 0 <= stated ? stated : wholeOf(getp(record, "size"));
  if (dialect->limitOf) out.limit = dialect->limitOf(answer);
  if (dialect->completeOf) out.complete = dialect->completeOf(answer);
  return out;
}

inline void append(const BinarySessionCall& call, const BinaryTransferPtr& t, const CursorPtr& cursor,
                   int64_t offset, int64_t length, const Value& ctrl) {
  BinarySource body = binary::bytes(std::string(), std::nullopt, cursor->source.type);
  body.reader = std::make_shared<SliceReader>(cursor, offset, length);
  t->total = length;
  runOp(call, call.def.append, runCtrl(ctrl, t), BinarySources{ { "$body", std::move(body) } });
}

// Every offset the server states after the first read: within what was sent
// and the size; one behind what it acknowledged is a rewind, which no later
// success forgives.
struct Judge {
  CtxPtr ctx;
  int64_t size;
  int64_t attempts;
  int64_t sent;
  int64_t acked;
  int64_t rewinds = 0;

  int64_t stated(int64_t told) {
    if (-2 == told) throw unfit(ctx);
    if (told < 0 || size < told || std::max(sent, acked) < told) {
      throw conflict(ctx, "answered an offset past the bytes sent or the size of the upload");
    }
    if (told < acked) {
      rewinds++;
      if (attempts <= rewinds) {
        throw conflict(ctx, "moved its offset back behind bytes it had acknowledged, more often than "
          "the attempts option allows");
      }
    }
    acked = std::max(acked, told);
    return told;
  }

  // The server's word completes an upload at its last byte, and refuses one before it.
  bool completes(int64_t at, const std::optional<bool>& said, bool signals) const {
    if (said.value_or(false) && at < size) {
      throw conflict(ctx, "marked the upload complete before its last byte");
    }
    return at == size && (!signals || said.value_or(false));
  }
};

// The last append's answer, at the whole size, completes the upload unless
// the dialect says it does not: an IETF answer without Upload-Complete is
// taken as complete, as the reference takes it (an open point).
inline bool lastConfirms(bool signals, const std::optional<bool>& confirms) {
  return !signals || !(confirms && !*confirms);
}

// A source that can be read from its start must begin with the bytes the
// session already holds, as far as a digest of them was kept.
inline void verify(const CtxPtr& ctx, BinarySessionState& state, const CursorPtr& cursor, int64_t offset) {
  cursor->prefix = Prefix();
  if (!state.sha256.empty() && 0 <= state.offset && cursor->replayable()) {
    if (!cursor->settle(ctx, state.offset) || state.sha256 != cursor->prefix->digest()) {
      throw coded(ctx, "binary_resume_invalid", "The source is not the file the session holds: its "
        "first " + std::to_string(state.offset) + " bytes differ.");
    }
  }
  bool kept = cursor->settle(ctx, offset);
  state.offset = offset;
  state.sha256 = kept ? cursor->prefix->digest() : std::string();
  if (!kept) cursor->prefix.reset();
}

inline void sendLoop(const Env& env, const BinarySessionCall& call, const BinaryPluginPtr& dialect,
                     const CursorPtr& cursor, const Value& opts, const Value& ctrl) {
  CtxPtr ctx = ctxOf(call);
  BinarySessionState& state = call.entity->binarySession;
  if (0 != state.refused) {
    throw conflict(ctx, "ended with HTTP " + std::to_string(state.refused) + " and takes no more "
      "bytes: open a new one");
  }
  Value options = getp(env.options, "session");
  int64_t attempts = util::numericOption(getp(options, "attempts"), ATTEMPTS, 1);
  int64_t chunk = util::numericOption(getp(opts, "chunk"),
    util::numericOption(getp(options, "chunk"), CHUNK, 1), 1);
  bool signals = static_cast<bool>(dialect->completeOf);

  Value progress = getp(ctrl, "progress");
  long long last = -PROGRESS_INTERVAL - 1;
  int attempt = 1;
  // A report never changes the send it reports on.
  auto report = [&](int64_t offset, int64_t size, bool final) {
    if (!progress.is_injector()) return;
    long long now = nowMs();
    if (!final && now - last < PROGRESS_INTERVAL) return;
    last = now;
    Value p = vmap({ { "slot", Value("") }, { "direction", Value("write") },
      { "count", Value(static_cast<long long>(offset)) }, { "total", Value(static_cast<long long>(size)) },
      { "attempt", Value(attempt) }, { "restarted", Value(1 < attempt) } });
    vs::Injection inj(Value::undef(), Value::undef());
    try {
      progress.as_injector()(inj, p, std::string(""), Value::undef());
    } catch (...) {
    }
  };

  Offset first = offsetRead(env, call, dialect, ctrl);
  std::vector<int64_t> known;
  for (int64_t n : { wholeOf(getp(opts, "size")), cursor->source.size(), state.size, first.size }) {
    if (0 <= n) known.push_back(n);
  }
  if (known.empty()) {
    throw coded(ctx, "binary_source_refused", "send() needs the size of what it sends: give a "
      "source that knows it, or the size option.");
  }
  int64_t size = known[0];
  if (std::any_of(known.begin(), known.end(), [size](int64_t n) { return n != size; })) {
    throw state.resumed
      ? coded(ctx, "binary_resume_invalid", "The source is not the file the session holds: their "
          "sizes differ.")
      : coded(ctx, "binary_source_refused", "The source's size, the size option and the session's "
          "size do not agree.");
  }
  if (size < first.offset) throw conflict(ctx, "answered an offset past the size of the upload");
  if (0 < first.limit) {
    if (first.limit < APPEND_FLOOR && first.limit < size - first.offset) {
      throw conflict(ctx, "limits an append to " + std::to_string(first.limit) + " bytes, below the "
        "least this SDK sends (" + std::to_string(APPEND_FLOOR) + ")");
    }
    chunk = std::min(chunk, first.limit);
  }
  state.size = size;

  verify(ctx, state, cursor, first.offset);
  cursor->checkEmpty(ctx);

  int64_t offset = first.offset;
  Judge judge{ ctx, size, attempts, offset, offset };
  int64_t failures = 0;
  bool complete = judge.completes(offset, first.complete, signals);

  auto settle = [&](int64_t at) {
    offset = at;
    bool kept = cursor->settle(ctx, at);
    state.offset = at;
    state.sha256 = kept ? cursor->prefix->digest() : std::string();
    if (!kept) cursor->prefix.reset();
  };
  auto reread = [&]() {
    Offset read = offsetRead(env, call, dialect, ctrl);
    settle(judge.stated(read.offset));
    complete = judge.completes(offset, read.complete, signals);
  };

  while (!complete) {
    int64_t length = std::min(chunk, size - offset);
    int64_t end = offset + length;
    bool finalAppend = end == size;
    judge.sent = std::max(judge.sent, end);
    auto t = transfer(env, dialect, "append", dialect->appendHeaders(offset, length, finalAppend));
    try {
      append(call, t, cursor, offset, length, ctrl);
    } catch (const SdkErrorPtr& err) {
      if ("request_aborted" == err->code || cancelled(ctrl)) throw;
      // The upload is whole, and what it was for refused it: no append changes that.
      if (400 <= err->status && signals && dialect->completeOf(answered(t)).value_or(false)) {
        state.refused = err->status;
        throw;
      }
      if (404 == err->status || 410 == err->status) throw gone(ctx, err->status);
      if (!cursor->replayable()) {
        cursor->failed = true;
        if ("binary_source_spent" == err->code) throw;
        throw spent(ctx);
      }
      failures++;
      attempt++;
      if (attempts <= failures) throw;
      reread();
      continue;
    }

    BinaryHeaders answer = answered(t);
    std::optional<bool> confirms = signals ? dialect->completeOf(answer) : std::nullopt;
    int64_t moved = dialect->offsetOf(answer);
    // An answer that says only whether the upload is complete took the whole append.
    if (-1 == moved && !finalAppend && confirms) moved = end;
    if (-1 == moved) {
      if (!(signals && finalAppend)) throw conflict(ctx, "answered an append without the offset it reached");
      if (!(confirms && *confirms)) {
        reread();
        if (!complete) throw conflict(ctx, "did not confirm the upload complete");
        break;
      }
      moved = size;
    }
    int64_t was = offset;
    settle(judge.stated(moved));
    if (confirms.value_or(false)) complete = judge.completes(offset, confirms, signals);
    if (finalAppend && offset == size) {
      if (lastConfirms(signals, confirms)) {
        complete = true;
      } else {
        reread();
        if (!complete) throw conflict(ctx, "did not confirm the upload complete");
      }
    } else if (offset <= was) {
      failures++;
      attempt++;
      if (attempts <= failures) {
        throw conflict(ctx, "took no bytes of an append, more often than the attempts option allows");
      }
      continue;
    } else {
      failures = 0;
    }
    report(offset, size, false);
  }

  report(offset, size, true);
}

inline SdkEntityPtr send(const Env& env, const BinarySessionCall& call, BinarySource source,
                         const Value& opts, const Value& ctrl) {
  CtxPtr ctx = ctxOf(call);
  std::string name = pluginName(call.def.dialect);
  BinaryPluginPtr dialect = dialectOf(env, call.def.dialect);
  auto cursor = std::make_shared<Cursor>(std::move(source));
  // The caller's source is let go on every exit, a refusal before any
  // request included.
  try {
    if (!dialect) {
      throw coded(ctx, "binary_feature_inactive", "send() needs the binary feature's " +
        (name.empty() ? std::string("session") : name) + " plugin, which this SDK does not have active.");
    }
    if (!env.write) throw env.denied(ctx);
    const BinarySessionState& state = call.entity->binarySession;
    if (!state.location.empty() &&
        !reachable(ctx, util::sameOrigin(state.origin, state.location), state.location)) {
      throw coded(ctx, "binary_redirect_refused", "The upload session is on another origin, which no "
        "append reaches unless the binary feature's hosts option names it.");
    }
    sendLoop(env, call, dialect, cursor, opts, ctrl);
  } catch (...) {
    cursor->release();
    throw;
  }
  cursor->release();
  return call.entity;
}

inline void capability(const CtxPtr& ctx, const BinarySessionToken& token) {
  if (!token.url.empty()) {
    for (const auto& form : util::capabilityForms(ctx, token.url)) util::cleanAdd(ctx, Value(form));
  }
  for (const auto& kv : token.match) util::cleanAdd(ctx, Value(kv.second));
}

inline BinarySessionToken token(const BinarySessionCall& call) {
  const BinarySessionState& state = call.entity->binarySession;
  Value record = call.entity->data();
  BinarySessionToken t;
  t.entity = call.entity->getName();
  t.dialect = call.def.dialect;
  Value id = getp(record, "id");
  if (!is_nullish(id)) t.match["id"] = BinaryResumeToken::matchText(id);
  Value own = call.entity->match();
  if (own.is_map()) for (const auto& kv : *own.as_map()) {
    // A token's value form takes no list and no map in its match.
    if (kv.second.is_undef() || kv.second.is_list() || kv.second.is_map()) continue;
    t.match[kv.first] = BinaryResumeToken::matchText(kv.second);
  }
  t.offset = 0 <= state.offset ? state.offset : 0;
  t.size = 0 <= state.size ? state.size : wholeOf(getp(record, "size"));
  t.url = state.location;
  if (0 <= state.offset) t.sha256 = state.sha256;
  t.refused = state.refused;
  capability(ctxOf(call), t);
  return t;
}

inline bool digestForm(const std::string& text) {
  if (44 != text.size() || '=' != text[43]) return false;
  return std::all_of(text.begin(), text.begin() + 43, [](char c) {
    return ascii::alnum(c) || '+' == c || '/' == c;
  });
}

inline SdkEntityPtr resume(const BinarySessionCall& call, const BinarySessionToken& token) {
  CtxPtr ctx = ctxOf(call);
  if (call.entity->getName() != token.entity || call.def.dialect != token.dialect) {
    throw invalid(ctx, "is for another entity or dialect");
  }
  if (token.offset < 0 || token.size < -1) throw invalid(ctx, "holds no whole offset and size");
  if (0 <= token.size && token.size < token.offset) throw invalid(ctx, "holds an offset past its size");
  if (!token.sha256.empty() && !digestForm(token.sha256)) {
    throw invalid(ctx, "holds a digest that is not a SHA-256 value");
  }
  if (0 != token.refused) throw invalid(ctx, "is of an upload that was refused: open a new one");
  std::string location;
  if (!token.url.empty()) {
    std::optional<util::Origin> o = util::originParts(token.url);
    if (!o || ("http" != o->scheme && "https" != o->scheme)) {
      throw invalid(ctx, "holds a session URL that is not http or https");
    }
    std::string rest = token.url.substr(token.url.find("://") + 3);
    if (std::string::npos != rest.substr(0, std::min(rest.find_first_of("/?#"), rest.size())).find('@')) {
      throw invalid(ctx, "holds a session URL with credentials in it");
    }
    if (!reachable(ctx, ownOrigin(ctx, token.entity, token.url), token.url)) {
      throw invalid(ctx, "holds a session URL on an origin this client does not reach");
    }
    location = token.url;
  }
  capability(ctx, token);

  auto next = std::dynamic_pointer_cast<SdkEntity>(call.entity->make());
  Value match = vmap();
  for (const auto& kv : token.match) map_put(match, kv.first, Value(kv.second));
  next->match(match);
  next->data(Struct::clone(match));
  BinarySessionState& state = next->binarySession;
  state.offset = token.offset;
  state.size = token.size;
  state.sha256 = token.sha256;
  state.location = location;
  state.origin = util::originOf(location);
  state.resumed = true;
  return next;
}

// A create of a session entity says where the session is.
inline void done(const CtxPtr& ctx) {
  if (!ctx->op || "create" != ctx->op->name || !ctx->result || !ctx->result->ok || !ctx->spec) return;
  auto* entity = dynamic_cast<SdkEntity*>(ctx->entity);
  if (nullptr == entity || nullptr == binarySessionOf(entity)) return;
  std::string url = ctx->spec->url;
  BinarySessionState& state = entity->binarySession;
  state.origin = util::originOf(url);
  std::string location = util::headerValue(ctx->result->headers, "location");
  if (location.empty()) return;
  state.location = util::joinUrl(url, location);
  // The session keeps this URL, so its mask outlives the call that met it.
  if (!state.location.empty() && !util::sameOrigin(state.origin, state.location)) {
    BinarySessionToken at;
    at.url = state.location;
    capability(ctx, at);
  }
}

// The record a session run's answer leaves for the driver.
inline void answer(const CtxPtr& ctx, const BinaryTransferPtr& t) {
  if (!t || !t->session || !ctx->result) return;
  BinaryHeaders out;
  Value headers = ctx->result->headers;
  if (headers.is_map()) {
    for (const auto& kv : *headers.as_map()) out[lowerOf(kv.first)] = util::itemText(kv.second);
  }
  t->session->answer = out;
}

} // namespace binarysession

} // namespace sdk

#endif // SDK_FEATURE_BINARY_SESSION_HPP
