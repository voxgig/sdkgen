// Automatic retry with exponential backoff + jitter (mirrors feature/
// retry.rs). Wraps the active transport in init; a Retry-After header
// overrides the computed backoff. All features inactive by default.

#include "sdk.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
  int64_t attempts;
  voxgig_value* retries; // List of attempt records
} RetryTrack;

typedef struct {
  Feature base;
  char* name;
  bool active;
  voxgig_value* add_opts;
  voxgig_value* options;
  RetryTrack* track;
} RetryFeature;

typedef struct {
  Fetcher* inner;
  voxgig_value* options;
  RetryTrack* track;
} RetryState;

// The SDK's own refusals: another attempt would be refused the same way.
static const char* REFUSED[] = {
  "binary_redirect_refused", "binary_source_refused", "binary_source_spent",
  "fetch_getonly_block", "fetch_invalid", "fetch_mode_block", "fetch_no_client",
  "fetch_no_transport", "fetch_test_block", "fetch_tls", "hmac_body", "hmac_credential",
  "hmac_digest", "hmac_secret", "request_aborted",
};

static bool retryable(voxgig_value* options, voxgig_value* out, PNError* e) {
  if (e) {
    for (size_t i = 0; i < sizeof(REFUSED) / sizeof(REFUSED[0]); i++) {
      if (NULL != e->code && 0 == strcmp(REFUSED[i], e->code)) return false;
    }
    return true;
  }
  if (v_is_noval(out) || v_is_null(out)) return true;
  int64_t status;
  if (!fres_status(out, &status)) return false;

  voxgig_value* sl = fopt_list(options, "statuses");
  if (voxgig_is_list(sl)) {
    voxgig_list* l = voxgig_as_list(sl);
    for (size_t i = 0; i < l->len; i++) {
      if (voxgig_is_number(l->items[i]) && to_int(l->items[i]) == status) return true;
    }
    return false;
  }
  static const int64_t DEF[] = {408, 425, 429, 500, 502, 503, 504};
  for (size_t i = 0; i < sizeof(DEF) / sizeof(DEF[0]); i++) {
    if (DEF[i] == status) return true;
  }
  return false;
}

static int64_t digits(const char* s, size_t from, size_t to) {
  int64_t n = 0;
  for (size_t i = from; i < to; i++) {
    if (s[i] < '0' || s[i] > '9') return -1;
    if (n < 1000000000000LL) n = n * 10 + (s[i] - '0');
  }
  return n;
}

// RFC 9110 Retry-After: delay-seconds or an IMF-fixdate, else false.
static bool retry_after_ms(const char* value, int64_t now, int64_t* out) {
  while (*value == ' ' || *value == '\t') value++;
  size_t len = strlen(value);
  while (len > 0 && (value[len - 1] == ' ' || value[len - 1] == '\t')) len--;
  if (len > 0 && len <= 9 && digits(value, 0, len) >= 0) {
    *out = digits(value, 0, len) * 1000;
    return true;
  }
  if (len > 9 && digits(value, 0, len) >= 0) {
    *out = INT64_MAX / 2;
    return true;
  }
  static const char* MONTHS = "JanFebMarAprMayJunJulAugSepOctNovDec";
  static const char* DAYS = " Mon Tue Wed Thu Fri Sat Sun ";
  char wd[6] = {' ', value[0], len > 1 ? value[1] : 0, len > 2 ? value[2] : 0, ' ', 0};
  if (len != 29 || strncmp(value + 3, ", ", 2) != 0 || value[7] != ' ' || value[11] != ' ' ||
      value[16] != ' ' || value[19] != ':' || value[22] != ':' ||
      strncmp(value + 25, " GMT", 4) != 0 || strstr(DAYS, wd) == NULL) {
    return false;
  }
  char mon[4] = {value[8], value[9], value[10], 0};
  const char* at_mon = strstr(MONTHS, mon);
  int64_t day = digits(value, 5, 7), year = digits(value, 12, 16), hour = digits(value, 17, 19),
          min = digits(value, 20, 22), sec = digits(value, 23, 25);
  if (at_mon == NULL || (at_mon - MONTHS) % 3 != 0 || day < 1 || day > 31 || year < 0 ||
      hour < 0 || hour > 23 || min < 0 || min > 59 || sec < 0 || sec > 60) {
    return false;
  }
  int64_t m = (at_mon - MONTHS) / 3 + 1;
  int64_t y = m <= 2 ? year - 1 : year;
  int64_t era = (y >= 0 ? y : y - 399) / 400;
  int64_t yoe = y - era * 400;
  int64_t doy = (153 * ((m + 9) % 12) + 2) / 5 + day - 1;
  int64_t doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
  int64_t days = era * 146097 + doe - 719468;
  int64_t at = (((days * 24 + hour) * 60 + min) * 60 + sec) * 1000;
  *out = at > now ? at - now : 0;
  return true;
}

static bool retry_after(voxgig_value* res, int64_t* out) {
  const char* v = fres_header(res, "retry-after");
  if (!v) return false;
  return retry_after_ms(v, now_ms(), out);
}

static int64_t backoff(voxgig_value* options, voxgig_value* out, PNError* e, int64_t attempt,
                       int64_t min_delay, int64_t max_delay, double factor) {
  if (!e) {
    int64_t ra;
    if (retry_after(out, &ra)) {
      return ra < max_delay ? ra : max_delay;
    }
  }
  double base = (double)min_delay * pow(factor, (double)attempt);
  int64_t jitter = (fopt_bool(options, "jitter", true) && min_delay > 0) ? rand_int(min_delay) : 0;
  int64_t wait = (int64_t)base + jitter;
  return wait < max_delay ? wait : max_delay;
}

static void track_attempt(Context* ctx, RetryState* st, int64_t attempt, voxgig_value* out,
                          PNError* e, int64_t wait) {
  RetryTrack* track = st->track;
  track->attempts += 1;
  voxgig_value* entry = voxgig_new_map();
  setp(entry, "attempt", v_num((double)attempt));
  setp(entry, "wait", v_num((double)wait));
  if (!e) {
    int64_t status;
    if (fres_status(out, &status)) setp(entry, "status", v_num((double)status));
  } else {
    setp(entry, "error", clean_util(ctx, v_str(e->msg)));
  }
  voxgig_list* retries = voxgig_as_list(track->retries);
  voxgig_list_push(retries, entry);
  int64_t max = fopt_int(st->options, "max", 1000);
  while (0 < retries->len && max < (int64_t)retries->len) voxgig_list_erase(retries, 0);
}

static PNError* spent(Context* ctx, voxgig_value* out, PNError* e) {
  char failed[256];
  int64_t status = -1;
  if (NULL != e) snprintf(failed, sizeof(failed), "%s", e->msg);
  else if (fres_status(out, &status)) snprintf(failed, sizeof(failed), "status %lld", (long long)status);
  else snprintf(failed, sizeof(failed), "no response");
  char msg[400];
  snprintf(msg, sizeof(msg), "The request failed (%s) and is not retried: its body is a stream, "
    "which cannot be sent again.", failed);
  PNError* err = context_make_error(ctx, "binary_source_spent", msg);
  if (NULL != e) {
    err->cause = e;
  } else {
    err->cause = pn_error_new("http_status", failed);
    err->cause->status = (int)status;
  }
  return err;
}

static voxgig_value* retry_fetch(Fetcher* self, Context* ctx, const char* url,
                                 voxgig_value* fetchdef, PNError** err) {
  RetryState* st = (RetryState*)self->state;
  voxgig_value* options = st->options;

  int64_t max = fopt_int(options, "retries", 2);
  int64_t min_delay = fopt_int(options, "minDelay", 50);
  int64_t max_delay = fopt_int(options, "maxDelay", 2000);
  double factor = fopt_num(options, "factor", 2.0);

  // A stream body is sent again only from its reopen, and only where the
  // method may be repeated; nothing buffers it to make it so.
  bool streamed = voxgig_is_func(getp(fetchdef, "body"));
  voxgig_value* reopen = getp(fetchdef, "reopen");

  int64_t attempt = 0;
  voxgig_value* def = fetchdef;
  while (1) {
    PNError* e = NULL;
    voxgig_value* out = st->inner->fn(st->inner, ctx, url, def, &e);

    if (signal_cancelled(getp(fetchdef, "signal")) || !retryable(options, out, e) ||
        attempt >= max || (streamed && !transfer_idempotent(ctx, fetchdef))) {
      *err = e;
      return out;
    }
    if (streamed && !voxgig_is_func(reopen)) {
      *err = spent(ctx, out, e);
      answer_body_cancel(out);
      return NULL;
    }

    int64_t wait = backoff(options, out, e, attempt, min_delay, max_delay, factor);
    track_attempt(ctx, st, attempt + 1, out, e, wait);
    answer_body_cancel(out);
    if (fwait(options, fetchdef, wait)) {
      *err = context_make_error(ctx, "request_aborted", "request aborted");
      return NULL;
    }
    attempt++;

    if (streamed) {
      def = voxgig_new_map();
      voxgig_map* fm = voxgig_as_map(fetchdef);
      for (size_t i = 0; i < fm->len; i++) {
        setp(def, fm->entries[i].key, voxgig_retain(fm->entries[i].value));
      }
      setp(def, "body", call_vfn(reopen, voxgig_new_undef()));
    }
  }
}

static const char* retry_name(Feature* f) { return ((RetryFeature*)f)->name; }
static bool retry_active(Feature* f) { return ((RetryFeature*)f)->active; }
static voxgig_value* retry_add_options(Feature* f) { return ((RetryFeature*)f)->add_opts; }

static void retry_init(Feature* f, Context* ctx, voxgig_value* options) {
  RetryFeature* rf = (RetryFeature*)f;
  rf->options = options;
  rf->active = fopt_bool(options, "active", false);
  if (!rf->active) return;

  Utility* util = context_util(ctx);
  RetryState* st = (RetryState*)calloc(1, sizeof(RetryState));
  st->inner = util->fetcher;
  st->options = options;
  st->track = rf->track;

  Fetcher* wrapped = (Fetcher*)calloc(1, sizeof(Fetcher));
  wrapped->fn = retry_fetch;
  wrapped->state = st;
  util->fetcher = wrapped;
}

static void retry_hook(Feature* f, const char* name, Context* ctx) {
  (void)f; (void)name; (void)ctx;
}

static voxgig_value* retry_track(Feature* f) {
  RetryTrack* t = ((RetryFeature*)f)->track;
  return cmap(3, "attempts", v_num((double)t->attempts),
              "retries", v_num((double)voxgig_list_len(voxgig_as_list(t->retries))),
              "oldest", voxgig_getelem(t->retries, v_int(0), v_undef()));
}

static const FeatureVT RETRY_VT = {
  retry_name, retry_active, retry_add_options, retry_init, retry_hook,
  retry_track,
};

Feature* feature_retry_new(void) {
  RetryFeature* rf = (RetryFeature*)calloc(1, sizeof(RetryFeature));
  rf->base.vt = &RETRY_VT;
  rf->name = strdup("retry");
  rf->active = true; // matches rust default (overridden by init from options)
  rf->add_opts = NULL;
  rf->options = voxgig_new_undef();
  rf->track = (RetryTrack*)calloc(1, sizeof(RetryTrack));
  rf->track->attempts = 0;
  rf->track->retries = voxgig_new_list();
  return (Feature*)rf;
}
