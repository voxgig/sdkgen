// The Utility bundle (mirrors core/utility_type.rs) + the SDK client-base
// generic helpers. Go carries utilities as swappable function pointers; C
// keeps the two members that genuinely vary swappable: the transport
// (`fetcher`, wrapped by features) and the `custom` map of caller utilities.

#include "scope.h"

#include <stdlib.h>
#include <string.h>

// What a transport of the SDK's own answers belongs to the scope, and this
// hands its caller, which may be the program's, a reference of its own.
static voxgig_value* scoped_fetch(Fetcher* self, Context* ctx, const char* url,
                                  voxgig_value* fetchdef, PNError** err) {
  Fetcher* own = (Fetcher*)self->state;
  PNError* failed = NULL;
  voxgig_value* out = own->fn(own, ctx, url, fetchdef, &failed);
  if (NULL != err) *err = pn_error_handed(failed);
  return v_handed(out);
}

Fetcher* fetcher_new(FetchFn fn, void* state) {
  Fetcher* f = (Fetcher*)calloc(2, sizeof(Fetcher));
  f[0] = (Fetcher){scoped_fetch, &f[1]};
  f[1] = (Fetcher){fn, state};
  return (Fetcher*)v_defer(f, free);
}

voxgig_value* fetcher_call(Fetcher* f, Context* ctx, const char* url, voxgig_value* fetchdef,
                           PNError** err) {
  v_window w;
  PNError* failed = NULL;
  window_open(&w);
  voxgig_value* out = f->fn(f, ctx, url, fetchdef, &failed);
  out = v_own(window_take(&w, out));
  failed = pn_error_own(window_take_error(&w, failed));
  window_close(&w);
  if (NULL != err) *err = failed;
  return out;
}

Utility* utility_new(void) {
  Utility* u = (Utility*)v_defer(calloc(1, sizeof(Utility)), free);
  u->fetcher = fetcher_new(fetcher_util, NULL);
  u->custom = voxgig_new_map();
  u->multipart_boundary = codec_table.multipart_boundary;
  return u;
}

Utility* utility_copy(Utility* src) {
  Utility* u = (Utility*)v_defer(calloc(1, sizeof(Utility)), free);
  // Share the (possibly feature-wrapped) fetcher.
  u->fetcher = src->fetcher;
  // Shallow copy of the custom map.
  voxgig_value* custom = voxgig_new_map();
  if (voxgig_is_map(src->custom)) {
    voxgig_map* m = voxgig_as_map(src->custom);
    for (size_t i = 0; i < m->len; i++) {
      setp(custom, m->entries[i].key, m->entries[i].value);
    }
  }
  u->custom = custom;
  u->multipart_boundary = src->multipart_boundary;
  return u;
}

voxgig_value* utility_fetch(Utility* u, Context* ctx, const char* url,
                            voxgig_value* fetchdef, PNError** err) {
  return fetcher_call(u->fetcher, ctx, url, fetchdef, err);
}

// ---- SDK client-base generic helpers (Main.fragment ProjectNameSDK) -------

void sdk_features_push(ProjectNameSDK* sdk, Feature* f) {
  if (sdk->features_len + 1 > sdk->features_cap) {
    size_t nc = sdk->features_cap == 0 ? 8 : sdk->features_cap * 2;
    sdk->features = (Feature**)realloc(sdk->features, nc * sizeof(Feature*));
    sdk->features_cap = nc;
  }
  sdk->features[sdk->features_len++] = f;
}

void sdk_features_insert(ProjectNameSDK* sdk, size_t i, Feature* f) {
  if (i >= sdk->features_len) { sdk_features_push(sdk, f); return; }
  if (sdk->features_len + 1 > sdk->features_cap) {
    size_t nc = sdk->features_cap == 0 ? 8 : sdk->features_cap * 2;
    sdk->features = (Feature**)realloc(sdk->features, nc * sizeof(Feature*));
    sdk->features_cap = nc;
  }
  for (size_t j = sdk->features_len; j > i; j--) {
    sdk->features[j] = sdk->features[j - 1];
  }
  sdk->features[i] = f;
  sdk->features_len++;
}

void sdk_features_replace(ProjectNameSDK* sdk, size_t i, Feature* f) {
  if (i < sdk->features_len) sdk->features[i] = f;
}

voxgig_value* sdk_options(ProjectNameSDK* sdk) { return voxgig_clone(sdk->_options); }

// One a program asks for is freed with the client.
Utility* sdk_get_utility(ProjectNameSDK* sdk) {
  if (NULL == sdk->memory) return utility_copy(sdk->utility);
  v_scope scope;
  scope_open(&scope);
  Utility* u = utility_copy(sdk->utility);
  scope_join(&scope, sdk->memory);
  return u;
}

Context* sdk_get_root_ctx(ProjectNameSDK* sdk) { return sdk->rootctx; }
