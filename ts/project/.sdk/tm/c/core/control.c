// Per-call control state (mirrors core/control.rs).

#include "sdk.h"

#include <stdlib.h>
#include <string.h>

Control* control_new(void) {
  Control* c = (Control*)calloc(1, sizeof(Control));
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
  voxgig_value* answer = call_vfn(signal, voxgig_new_undef());
  bool yes = voxgig_is_bool(answer) && voxgig_as_bool(answer);
  voxgig_release(answer);
  return yes;
}

static voxgig_value* flag_read(void* ud, voxgig_value* arg) {
  (void)arg;
  return voxgig_new_bool(0 != *(volatile int*)ud);
}

voxgig_value* cancel_signal(volatile int* flag) { return vfn(flag_read, (void*)flag); }
