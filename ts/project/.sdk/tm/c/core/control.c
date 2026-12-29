// Per-call control state (mirrors core/control.rs).

#include "scope.h"

#include <stdlib.h>
#include <string.h>

static void control_free(void* ptr) {
  Control* c = (Control*)ptr;
  free(c->actor);
  free(c->accept);
  free(c);
}

Control* control_new(void) {
  Control* c = (Control*)v_defer(calloc(1, sizeof(Control)), control_free);
  c->has_throw = false;
  c->throw_v = false;
  c->err = NULL;
  c->explain = voxgig_new_undef();
  c->actor = (char*)calloc(1, 1);
  c->paging = voxgig_new_undef();
  c->transfer = voxgig_new_undef();
  c->signal = voxgig_new_undef();
  c->accept = NULL;
  c->headers = voxgig_new_undef();
  return c;
}

bool control_has_explain(Control* c) { return c && voxgig_is_map(c->explain); }

bool control_cancelled(Control* c) { return c && signal_cancelled(c->signal); }

bool signal_cancelled(voxgig_value* signal) {
  if (!signal || !voxgig_is_func(signal)) return false;
  v_scope step;
  scope_step(&step);
  voxgig_value* answer = call_vfn(signal, voxgig_new_undef());
  bool yes = voxgig_is_bool(answer) && voxgig_as_bool(answer);
  scope_close(&step);
  return yes;
}
