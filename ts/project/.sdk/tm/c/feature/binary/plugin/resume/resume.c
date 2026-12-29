// The binary feature's resume plugin (mirrors ResumePlugin.ts): a save()
// that survives a broken body, asked again from the verified offset with
// If-Range, and the token of a partial it keeps. It reaches the feature only
// through the values the feature hands it (BinaryResumeEnv).

#include "scope.h"
#include "../../BinaryFeature.h"
#include "ascii.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define ATTEMPTS 5
#define CHUNK 65536

// Failures another attempt cannot mend.
static const char* const FINAL[] = {
  "binary_truncated", "binary_too_large", "binary_digest_mismatch", "binary_type_unexpected",
  "binary_changed", "binary_range_ignored", "binary_resume_invalid", "binary_path_refused",
  "binary_exists", "request_aborted", NULL,
};

static PNError* invalid(Context* ctx, const char* why) {
  char msg[256];
  snprintf(msg, sizeof(msg), "The resume token does not fit this download: %s.", why);
  return context_make_error(ctx, "binary_resume_invalid", msg);
}

static PNError* not_base64(Context* ctx, const char* algorithm) {
  char msg[96];
  snprintf(msg, sizeof(msg), "The server's %s digest is not a base64 value.", algorithm);
  return context_make_error(ctx, "binary_digest_mismatch", msg);
}

// The header trimmed, into out.
static void trimmed(const char* raw, char* out, size_t cap) {
  while (ascii_space((unsigned char)*raw)) raw++;
  snprintf(out, cap, "%s", raw);
  size_t n = strlen(out);
  while (0 < n && ascii_space((unsigned char)out[n - 1])) out[--n] = '\0';
}

// Only a strong validator names one version of a file.
static bool strong(const char* etag) {
  if (NULL == etag) return false;
  char t[256];
  trimmed(etag, t, sizeof(t));
  size_t n = strlen(t);
  return 2 <= n && '"' == t[0] && '"' == t[n - 1] && NULL == memchr(t + 1, '"', n - 2);
}

// A partial answer that continues a partial file: the same strong
// validator, from the offset, to the end of the file. The file's length, or
// -1 where it does not continue; one not yet known (-1) is the answer's.
// The token's first answer and a resume inside one save() are held to it.
static int64_t continues(Response* res, int64_t offset, int64_t total, const char* etag) {
  if (206 != res->status || !strong(etag)) return -1;
  char tag[256];
  trimmed(response_header(res->headers, "etag"), tag, sizeof(tag));
  if (0 != strcmp(tag, etag)) return -1;
  char cr[128];
  trimmed(response_header(res->headers, "content-range"), cr, sizeof(cr));
  TransferRange range;
  if (!transfer_content_range(cr, &range) || range.first != offset) return -1;
  int64_t end = 0 <= total ? total : 0 <= range.total ? range.total : range.last + 1;
  return (total < 0 || range.total == total) && range.last == end - 1 ? end : -1;
}

static bool sha256_form(const char* text) {
  if (NULL == text || 44 != strlen(text) || '=' != text[43]) return false;
  for (int i = 0; i < 43; i++) {
    char c = text[i];
    if (!ascii_alnum((unsigned char)c) && '+' != c && '/' != c) return false;
  }
  return true;
}

// A token the caller kept, checked against the call that would use it.
static PNError* check(Context* ctx, const BinaryResumeToken* token, const char* entity,
                      const char* match, const char* slot) {
  if (NULL == token) return invalid(ctx, "it is not a resume token");
  if (NULL == token->entity || NULL == token->slot || 0 != strcmp(token->entity, entity) ||
      0 != strcmp(token->slot, slot)) {
    return invalid(ctx, "it is for another entity or slot");
  }
  // The token an error carries is a cleaned copy, its match too.
  const char* theirs = NULL == token->match ? "{}" : token->match;
  char* cleaned = clean_str(ctx, match);
  bool same = 0 == strcmp(theirs, match) || 0 == strcmp(theirs, cleaned);
  free(cleaned);
  if (!same) return invalid(ctx, "it is for another record");
  if (!strong(token->etag)) return invalid(ctx, "it holds no strong validator");
  if (token->offset < 1 || token->size <= token->offset) {
    return invalid(ctx, "its offset is not within its size");
  }
  if (!sha256_form(token->sha256)) {
    return invalid(ctx, "it does not bind its partial file's content");
  }
  return NULL;
}

// One save()'s loop: the answer being read, what is verified so far, and
// the digests carried across attempts.
typedef struct {
  const BinaryResumeEnv* env;
  Context* ctx;
  BinaryTransfer* t;
  BinarySink* out;
  Response* res;
  uint8_t* buf;
  char etag[256];
  int64_t total; // -1: unknown
  int64_t offset;
  int64_t cap;   // -1: none
  const char* cap_name;
  // The whole file's digest ("" for none) and its running hash.
  char algorithm[16];
  char* value;
  BinaryHasher hash;
  bool hashing;
  // A continuation's own digest: of its part, never of the file.
  char part_algorithm[16];
  char* part_value;
  BinaryHasher part_hash;
  bool part_hashing;
} Run;

static void drop_hash(BinaryHasher* h, bool* on) {
  if (*on) free(h->finish(h->state));
  *on = false;
}

static void drop_part(Run* r) {
  drop_hash(&r->part_hash, &r->part_hashing);
  free(r->part_value);
  r->part_value = NULL;
  r->part_algorithm[0] = '\0';
}

static void run_free(Run* r) {
  drop_hash(&r->hash, &r->hashing);
  drop_part(r);
  free(r->value);
  free(r->buf);
}

static void set_digest(Run* r, const char* algorithm, char* value) {
  free(r->value);
  r->value = value;
  snprintf(r->algorithm, sizeof(r->algorithm), "%.15s", NULL == value ? "" : algorithm);
}

static void start_hash(Run* r) {
  drop_hash(&r->hash, &r->hashing);
  if ('\0' != r->algorithm[0]) {
    r->hashing = r->env->hasher(r->env->call, r->algorithm, &r->hash);
  }
}

static void etag_of(Run* r, Response* res) {
  trimmed(response_header(res->headers, "etag"), r->etag, sizeof(r->etag));
}

// A final failure: the partial kept with its token where the call asked and
// a resume could mend it, else removed. The sink is released either way.
static PNError* fail(Run* r, PNError* failure) {
  PNError* err = transfer_body_failure(r->ctx, failure, r->offset, r->total);
  response_body_cancel(r->res);
  BinarySink* out = r->out;
  char* part = strdup(out->part(out->state));
  // A partial is kept only while it holds exactly the bytes its token binds.
  bool keep = r->t->keep_partial && 0 < r->offset && r->offset == out->size(out->state) &&
    strong(r->etag) && 0 <= r->total && r->offset < r->total &&
    0 != strcmp(err->code, "binary_digest_mismatch");
  if (keep) {
    BinaryResumeToken* token = (BinaryResumeToken*)calloc(1, sizeof(BinaryResumeToken));
    token->entity = strdup(r->env->entity);
    token->match = strdup(r->env->match);
    token->slot = strdup(r->t->slot);
    token->part = strdup(part);
    token->offset = r->offset;
    token->size = r->total;
    token->etag = strdup(r->etag);
    token->sha256 = out->sha256(out->state);
    out->keep(out->state);
    r->env->keep_token(r->env->call, binary_resume_token_copy(token));
    binary_resume_token_free(err->resume);
    err->resume = token;
  } else {
    out->abort(out->state);
    r->env->drop_token(r->env->call, part);
  }
  free(part);
  run_free(r);
  return err;
}

// The answer is let go and the partial left exactly as it was.
static PNError* leave(Run* r, PNError* err) {
  response_body_cancel(r->res);
  r->out->keep(r->out->state);
  run_free(r);
  return err;
}

// The Content-Digest a continuation offers, checked over its own bytes.
static PNError* part_of(Run* r, Response* answer) {
  drop_part(r);
  char coding[128];
  transfer_content_coding(answer->headers, coding, sizeof(coding));
  if ('\0' != coding[0] || !r->env->digest) return NULL;
  char algorithm[16] = "";
  char* value = NULL;
  bool bad = false;
  if (!r->env->offered_digest(response_header(answer->headers, "content-digest"), algorithm,
      &value, &bad)) {
    return NULL;
  }
  if (bad) return fail(r, not_base64(r->ctx, algorithm));
  snprintf(r->part_algorithm, sizeof(r->part_algorithm), "%.15s", algorithm);
  r->part_value = value;
  r->part_hashing = r->env->hasher(r->env->call, algorithm, &r->part_hash);
  return NULL;
}

// A whole answer (a 200) replaces whatever the partial held.
static PNError* whole(Run* r, Response* answer, BinaryExpect* ex) {
  PNError* err = r->out->truncate(r->out->state);
  if (NULL != err) return err;
  r->offset = 0;
  r->total = ex->length;
  r->cap = ex->cap;
  r->cap_name = ex->cap_name;
  etag_of(r, answer);
  set_digest(r, ex->algorithm, NULL == ex->value ? NULL : strdup(ex->value));
  return NULL;
}

static bool resumable(Run* r, const char* code) {
  for (const char* const* f = FINAL; *f; f++) {
    if (0 == strcmp(*f, code)) return false;
  }
  return !binary_aborted(r->ctx);
}

static void hash_each(void* user, const uint8_t* chunk, size_t len) {
  BinaryHasher* h = (BinaryHasher*)user;
  h->update(h->state, chunk, len);
}

static PNError* append(Run* r, bool* mendable) {
  *mendable = false;
  char msg[160];
  for (;;) {
    if (binary_aborted(r->ctx)) return context_make_error(r->ctx, "request_aborted", "request aborted");
    PNError* err = NULL;
    size_t got = response_body_read(r->res, r->buf, CHUNK, &err);
    if (NULL != err) {
      *mendable = resumable(r, err->code);
      return err;
    }
    if (0 == got) break;
    int64_t next = r->offset + (int64_t)got;
    if (0 <= r->total && r->total < next) {
      snprintf(msg, sizeof(msg), "The server sent more than the %lld bytes it declared.",
        (long long)r->total);
      return context_make_error(r->ctx, "binary_truncated", msg);
    }
    if (0 <= r->cap && r->cap < next) {
      snprintf(msg, sizeof(msg), "response: body is longer than %s (%lld bytes)", r->cap_name,
        (long long)r->cap);
      return context_make_error(r->ctx, "binary_too_large", msg);
    }
    if (r->hashing) r->hash.update(r->hash.state, r->buf, got);
    if (r->part_hashing) r->part_hash.update(r->part_hash.state, r->buf, got);
    err = r->out->write(r->out->state, r->buf, got);
    if (NULL != err) return err;
    r->offset = next;
    r->t->count = next;
    r->t->tick(r->t, false);
  }
  if (0 <= r->total && r->offset != r->total) {
    snprintf(msg, sizeof(msg), "The server sent %lld of the %lld bytes it declared.",
      (long long)r->offset, (long long)r->total);
    *mendable = !binary_aborted(r->ctx);
    return context_make_error(r->ctx, "binary_truncated", msg);
  }
  return NULL;
}

// One answer's body appended to the partial: NULL when it is whole, else
// the failure as it was raised, and whether another attempt can mend it.
// The answer is let go however its body ends, before the rest is asked for.
static PNError* drain(Run* r, bool* mendable) {
  PNError* failure = append(r, mendable);
  response_body_cancel(r->res);
  return failure;
}

// The rest of the file asked again, from what is verified so far, through
// the transport seam: retry, timeout, netsim and the mock all apply to it.
static Response* again(Run* r, PNError** err) {
  *err = NULL;
  Context* ctx = r->ctx;
  voxgig_value* def = make_fetch_def_util(ctx, err);
  if (NULL != *err) return NULL;
  voxgig_value* headers = voxgig_new_map();
  voxgig_value* given = getp(def, "headers");
  if (voxgig_is_map(given)) {
    voxgig_map* m = voxgig_as_map(given);
    for (size_t i = 0; i < m->len; i++) {
      const char* key = m->entries[i].key;
      if (0 != ascii_casecmp(key, "range") && 0 != ascii_casecmp(key, "if-range")) {
        setp(headers, key, m->entries[i].value);
      }
    }
  }
  char range[64];
  if (0 <= r->total) {
    snprintf(range, sizeof(range), "bytes=%lld-%lld", (long long)r->offset,
      (long long)(r->total - 1));
  } else {
    snprintf(range, sizeof(range), "bytes=%lld-", (long long)r->offset);
  }
  setp(headers, "range", v_str(range));
  setp(headers, "if-range", v_str(r->etag));
  setp(def, "headers", headers);
  if (binary_aborted(ctx)) {
    *err = context_make_error(ctx, "request_aborted", "request aborted");
    return NULL;
  }
  const char* url = get_str(def, "url");
  voxgig_value* got = utility_fetch(ctx->utility, ctx, NULL == url ? "" : url, def, err);
  if (NULL != *err) return NULL;
  if (!voxgig_is_map(got)) {
    *err = context_make_error(ctx, "request_no_response", "response: undefined");
    return NULL;
  }
  return response_new(got);
}

// Takes the answer in place of the one being read, which is let go.
static void answered(Run* r, Response* next) {
  response_body_cancel(r->res);
  r->res = next;
}

// The asked-again loop's inner step: a request until one is answered, or
// the attempts are spent. NULL once the next body is ready to drain.
static PNError* resume_from_here(Run* r, int* attempt, int64_t attempts, bool restart,
                                 bool identity) {
  for (;;) {
    (*attempt)++;
    r->t->attempt = *attempt;
    PNError* err = NULL;
    Response* next = again(r, &err);
    if (NULL != err) {
      if (attempts <= *attempt || !resumable(r, err->code)) return fail(r, err);
      continue;
    }

    if (206 == next->status) {
      answered(r, next);
      int64_t end = continues(next, r->offset, r->total, r->etag);
      if (end < 0) {
        return fail(r, context_make_error(r->ctx, "binary_truncated", "The server answered a "
          "resume with a range other than the rest of the file."));
      }
      r->total = end;
      r->t->total = end;
      char type[128];
      err = transfer_answered_file(r->ctx, next->headers, identity, type, sizeof(type));
      if (NULL != err) return fail(r, err);
      err = part_of(r, next);
      if (NULL != err) return err;
      r->t->restarted = 0;
      return NULL;
    }

    if (200 == next->status) {
      char tag[256];
      trimmed(response_header(next->headers, "etag"), tag, sizeof(tag));
      answered(r, next);
      if (!restart && 0 != strcmp(tag, r->etag)) {
        return fail(r, context_make_error(r->ctx, "binary_changed", "The file changed during the "
          "download, and this SDK does not restart one (option restart: false)."));
      }
      BinaryExpect ex;
      bool ranged = r->t->ranged;
      r->t->ranged = false;
      err = r->env->expect(r->env->call, r->ctx, next, &ex);
      r->t->ranged = ranged;
      if (NULL != err) return fail(r, err);
      drop_part(r);
      err = whole(r, next, &ex);
      free(ex.value);
      if (NULL != err) {
        // Raised as it is, past fail(): the answer in hand and the partial
        // are still let go.
        response_body_cancel(r->res);
        char* part = strdup(r->out->part(r->out->state));
        r->out->abort(r->out->state);
        r->env->drop_token(r->env->call, part);
        free(part);
        run_free(r);
        return err;
      }
      start_hash(r);
      r->t->total = r->total;
      r->t->count = 0;
      r->t->restarted = 1;
      return NULL;
    }

    answered(r, next);
    char msg[192];
    char of[40] = "";
    if (0 <= r->total) snprintf(of, sizeof(of), " of %lld", (long long)r->total);
    snprintf(msg, sizeof(msg), "The download broke at %lld%s bytes, and a resume was answered "
      "with status %lld.", (long long)r->offset, of, (long long)next->status);
    return fail(r, context_make_error(r->ctx, "binary_truncated", msg));
  }
}

// A download into a file that survives a broken body: appended where the
// answer is the same version, restarted from zero where it is not, and
// never a file that joins one version to another. It runs in the receive
// step, so the operation is still one. The sink is released on every path.
static PNError* receive(const BinaryResumeEnv* env, Context* ctx, Response* response,
                        BinaryTransfer* t, BinaryExpect* expect, BinarySink* out) {
  voxgig_value* opts = env->options;
  const BinaryResumeToken* from = t->resume_from;
  // A range the caller asked for is one answer, never resumed.
  int64_t attempts = t->ranged && NULL == from ? 1
    : transfer_numeric_option(getp(opts, "attempts"), ATTEMPTS, 1);
  bool restart = fopt_bool(opts, "restart", true);
  bool identity = fopt_bool(opts, "identity", true);
  bool require = fopt_bool(opts, "requireDigest", false);

  Run run;
  memset(&run, 0, sizeof(run));
  Run* r = &run;
  r->env = env;
  r->ctx = ctx;
  r->t = t;
  r->out = out;
  r->res = response;
  r->buf = (uint8_t*)malloc(CHUNK);
  r->total = expect->length;
  r->cap = expect->cap;
  r->cap_name = expect->cap_name;
  etag_of(r, response);
  set_digest(r, expect->algorithm, NULL == expect->value ? NULL : strdup(expect->value));
  PNError* err = NULL;

  // A token's partial takes only its continuation, or a whole file where a
  // restart is allowed; anything else leaves it as it was.
  if (NULL != from) {
    if (0 <= continues(response, from->offset, from->size, from->etag)) {
      r->offset = from->offset;
      r->total = from->size;
      set_digest(r, "", NULL);
      char algorithm[16] = "";
      char* value = NULL;
      bool bad = false;
      if (!expect->coded && env->offered_digest(response_header(response->headers, "repr-digest"),
          algorithm, &value, &bad)) {
        if (bad) return fail(r, not_base64(ctx, algorithm));
        if (env->digest) set_digest(r, algorithm, value);
        else free(value);
      }
      // Only a digest of the whole file can stand for it.
      if ('\0' == r->algorithm[0] && require) {
        char* option = feature_path("binary", "requireDigest");
        char msg[320];
        snprintf(msg, sizeof(msg), "The server offered no digest of the whole file with the rest "
          "of it, and this SDK requires one (option %s).", option);
        free(option);
        return leave(r, context_make_error(ctx, "binary_digest_required", msg));
      }
      err = part_of(r, response);
      if (NULL != err) return err;
      t->restarted = 0;
    } else if (206 == response->status || !restart) {
      return leave(r, 206 == response->status
        ? invalid(ctx, "the server answered a range other than the rest of the file")
        : 0 != strcmp(r->etag, from->etag)
        ? context_make_error(ctx, "binary_changed", "The file changed since the partial was kept.")
        : invalid(ctx, "the server answered the whole file where the rest was asked for"));
    } else {
      err = whole(r, response, expect);
      if (NULL != err) return fail(r, err);
      t->restarted = 1;
    }
  }

  start_hash(r);
  if (r->hashing && 0 < r->offset) {
    err = out->read(out->state, hash_each, &r->hash);
    if (NULL != err) return fail(r, err);
  }
  t->total = r->total;
  t->count = r->offset;

  int attempt = 1;
  t->attempt = attempt;
  for (;;) {
    bool mendable = false;
    PNError* failure = drain(r, &mendable);
    if (NULL == failure) break;
    if (!mendable || 0 == r->offset || !strong(r->etag) || attempts <= attempt) {
      return fail(r, failure);
    }
    err = resume_from_here(r, &attempt, attempts, restart, identity);
    if (NULL != err) return err;
  }

  char msg[160];
  if (r->part_hashing) {
    char* sum = r->part_hash.finish(r->part_hash.state);
    r->part_hashing = false;
    bool same = 0 == strcmp(sum, r->part_value);
    free(sum);
    if (!same) {
      snprintf(msg, sizeof(msg), "The rest of the file does not match its %.15s digest.",
        r->part_algorithm);
      return fail(r, context_make_error(ctx, "binary_digest_mismatch", msg));
    }
  }

  if (r->hashing) {
    char* sum = r->hash.finish(r->hash.state);
    r->hashing = false;
    bool same = 0 == strcmp(sum, r->value);
    free(sum);
    if (!same) {
      snprintf(msg, sizeof(msg), "The file does not match its %.15s digest.", r->algorithm);
      return fail(r, context_make_error(ctx, "binary_digest_mismatch", msg));
    }
    snprintf(t->info.digest, sizeof(t->info.digest), "%.15s", r->algorithm);
    t->info.verified = true;
  } else if ('\0' != r->algorithm[0]) {
    snprintf(t->info.digest, sizeof(t->info.digest), "%.15s", r->algorithm);
    t->info.verified = false;
  }

  char* part = strdup(out->part(out->state));
  err = out->commit(out->state);
  if (NULL == err) env->drop_token(env->call, part);
  free(part);
  run_free(r);
  return err;
}

static const BinaryPlugin RESUME_PLUGIN = {
  .name = "resume",
  .check = check,
  .receive = receive,
};

void* binary_resume_plugin(void) {
  return (void*)&RESUME_PLUGIN;
}
