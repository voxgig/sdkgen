// The binary feature's stream plugin (mirrors StreamPlugin.ts): a source
// read once from the caller's callback, never buffered to be sent again.
// stream() and pipe() are the feature's, refused without this plugin.

#include "scope.h"
#include "../../BinaryFeature.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

typedef struct {
  BinaryReader base;
  BinaryReadFn read;
  void* user;
  int64_t count;
  bool ended;
} StreamReader;

static PNError* stream_open(BinaryReader* r, Context* ctx) {
  if (r->spent) {
    return context_make_error(ctx, "binary_source_spent", "A stream source is read once, and "
      "this one has been: build a new one to send it again.");
  }
  r->spent = true;
  ((StreamReader*)r)->count = 0;
  ((StreamReader*)r)->ended = false;
  return NULL;
}

static size_t stream_ask(StreamReader* s, uint8_t* buf, size_t n) {
  v_window* w = window_open();
  size_t got = s->read(s->user, buf, n);
  window_close(w);
  return got;
}

static size_t stream_read(BinaryReader* r, Context* ctx, uint8_t* buf, size_t n, PNError** err) {
  StreamReader* s = (StreamReader*)r;
  *err = NULL;
  size_t got = s->ended ? 0 : stream_ask(s, buf, n);
  // A request is whole with the bytes declared, so the last go once the source has ended.
  size_t more = 0;
  if (SIZE_MAX != got && 0 < got && s->count + (int64_t)got == r->size) {
    uint8_t one;
    more = stream_ask(s, &one, 1);
    s->ended = 0 == more;
  }
  char msg[160];
  if (SIZE_MAX == got || SIZE_MAX == more) {
    *err = context_make_error(ctx, "binary_source_refused", "The stream source failed while it "
      "was sent (Error).");
    return 0;
  }
  s->count += (int64_t)(got + more);
  if (0 <= r->size && r->size < s->count) {
    snprintf(msg, sizeof(msg), "A stream source gave more than the %lld bytes it declared.",
      (long long)r->size);
    *err = context_make_error(ctx, "binary_source_refused", msg);
    return 0;
  }
  if (0 == got && 0 <= r->size && s->count != r->size) {
    snprintf(msg, sizeof(msg), "A stream source gave %lld of the %lld bytes it declared.",
      (long long)s->count, (long long)r->size);
    *err = context_make_error(ctx, "binary_source_refused", msg);
  }
  return got;
}

static void stream_close(BinaryReader* r) {
  (void)r;
}

static void stream_destroy(BinaryReader* r) {
  free(r);
}

static BinarySource stream_source(Context* ctx, BinaryReadFn read, void* user, int64_t size,
                                  const char* name, const char* type, PNError** err) {
  *err = NULL;
  BinarySource src = binary_bytes(NULL, 0, name, type);
  if (NULL == read) {
    *err = context_make_error(ctx, "binary_source_refused", "binary_stream() takes a read "
      "function.");
    return src;
  }
  StreamReader* s = (StreamReader*)calloc(1, sizeof(StreamReader));
  s->base.kind = "stream";
  s->base.size = size < 0 ? -1 : size;
  s->base.replayable = false;
  s->base.start = stream_open;
  s->base.read = stream_read;
  s->base.close = stream_close;
  s->base.destroy = stream_destroy;
  s->read = read;
  s->user = user;
  src.reader = &s->base;
  return src;
}

static const BinaryPlugin STREAM_PLUGIN = {
  .name = "stream",
  .stream_source = stream_source,
};

void* binary_stream_plugin(void) {
  return (void*)&STREAM_PLUGIN;
}
