// make_point utility (mirrors utility/make_point.rs). Honours a PrePoint
// short-circuit (rbac stores an error in ctx.out point).

#include "scope.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static voxgig_value* get_elem_i(voxgig_value* list, int64_t i) {
  voxgig_value* r = voxgig_getelem(list, v_int(i), NULL);
  return r ? r : voxgig_new_undef();
}

// How many path segments a point has.
static size_t parts_len(voxgig_value* point) {
  voxgig_value* parts = getp(point, "parts");
  return voxgig_is_list(parts) ? voxgig_as_list(parts)->len : 0;
}

// Does this point's path end in a parameter? A record route ends in the
// record's identifier (/boards/{id}); a cross-reference that also returns
// the entity ends in the relationship's name (/posts/{id}/author). That,
// then fewest segments, is what tells the entity's own route from a
// cross-reference. The same rule runs at generation time, in
// helpers/opShape.ts — both sides must move together.
static bool terminal_param(voxgig_value* point) {
  voxgig_value* parts = getp(point, "parts");
  if (!voxgig_is_list(parts)) return false;
  voxgig_list* pl = voxgig_as_list(parts);
  if (0 == pl->len) return false;
  voxgig_value* last = pl->items[pl->len - 1];
  if (!voxgig_is_string(last)) return false;
  const char* s = voxgig_as_string(last);
  return NULL != s && '{' == s[0];
}

static voxgig_value* own_point(voxgig_value* points) {
  voxgig_list* pl = voxgig_as_list(points);
  voxgig_value* best = pl->items[0];
  for (size_t i = 0; i < pl->len; i++) {
    voxgig_value* cand = pl->items[i];
    bool cand_term = terminal_param(cand);
    bool best_term = terminal_param(best);
    if (cand_term != best_term) {
      if (cand_term) best = cand;
    }
    else if (parts_len(cand) < parts_len(best)) {
      best = cand;
    }
  }
  return best;
}

// The path parameters of a point that neither the call nor the entity gives a
// value for, looked up as prepare_params_util looks them up: a list of names.
static voxgig_value* unfilled(Context* ctx, voxgig_value* point) {
  voxgig_value* missing = voxgig_new_list();
  voxgig_value* parts = getp(point, "parts");
  if (!voxgig_is_list(parts)) return missing;

  voxgig_list* pl = voxgig_as_list(parts);
  for (size_t i = 0; i < pl->len; i++) {
    if (!voxgig_is_string(pl->items[i])) continue;
    const char* at = strchr(voxgig_as_string(pl->items[i]), '{');
    for (; NULL != at; at = strchr(at + 1, '{')) {
      size_t n = strcspn(at + 1, "{}/");
      if (0 == n || '}' != at[1 + n]) continue;

      char* name = (char*)malloc(n + 1);
      memcpy(name, at + 1, n);
      name[n] = '\0';
      voxgig_value* val = param_value(ctx, point, name);
      if (v_is_noval(val) || v_is_null(val)) {
        voxgig_list_push(voxgig_as_list(missing), voxgig_new_string(name));
      }
      free(name);
    }
  }
  return missing;
}

// The names in a list, joined with a comma, malloc'd.
static char* join_names(voxgig_value* names) {
  voxgig_list* nl = voxgig_as_list(names);
  size_t len = 1;
  for (size_t i = 0; i < nl->len; i++) len += strlen(voxgig_as_string(nl->items[i])) + 2;
  char* out = (char*)malloc(len);
  out[0] = '\0';
  for (size_t i = 0; i < nl->len; i++) {
    if (0 < i) strcat(out, ", ");
    strcat(out, voxgig_as_string(nl->items[i]));
  }
  return out;
}

static bool given(voxgig_value* val) {
  return !v_is_noval(val) && !v_is_null(val);
}

// Whether the call or its entity holds a select.exist key of a point: one of
// the point's path parameters wherever param_util would find it, any other key
// in the call's argument, the entity's selector or what a handle's call takes.
static bool point_has(Context* ctx, voxgig_value* reqselector, voxgig_value* selector,
                      voxgig_value* point, const char* key) {
  voxgig_value* pl = getpath2(point, "args", "params");
  if (voxgig_is_list(pl)) {
    voxgig_list* l = voxgig_as_list(pl);
    for (size_t i = 0; i < l->len; i++) {
      if (v_str_eq(getp(l->items[i], "name"), key)) return given(param_value(ctx, point, key));
    }
  }
  if (!v_is_noval(getp(reqselector, key)) || !v_is_noval(getp(selector, key))) return true;
  static const char* const kinds[] = { "query", "header", "cookie" };
  for (size_t k = 0; k < 3; k++) {
    voxgig_value* al = getpath2(point, "args", kinds[k]);
    voxgig_list* l = voxgig_is_list(al) ? voxgig_as_list(al) : NULL;
    for (size_t i = 0; NULL != l && i < l->len; i++) {
      if (v_str_eq(getp(l->items[i], "name"), key) &&
          given(handle_arg(ctx, point, kinds[k], l->items[i]))) {
        return true;
      }
    }
  }
  return false;
}

// Whether the call gives what another point asks for beyond all this one does.
static bool point_outdone(Context* ctx, voxgig_value* reqselector, voxgig_value* point) {
  voxgig_value* others = getpath2(point, "select", "unless");
  if (!voxgig_is_list(others)) return false;
  voxgig_list* ol = voxgig_as_list(others);
  for (size_t i = 0; i < ol->len; i++) {
    voxgig_list* names = voxgig_as_list(ol->items[i]);
    size_t held = 0;
    while (held < names->len && point_has(ctx, reqselector, voxgig_new_undef(), point,
                                          voxgig_as_string(names->items[held]))) {
      held++;
    }
    if (held == names->len) return true;
  }
  return false;
}

// How many of a point's path parameters the call's own argument names, under
// the parameter's name or the point's alias for it.
static int64_t point_named(voxgig_value* reqselector, voxgig_value* point) {
  int64_t count = 0;
  voxgig_value* pl = getpath2(point, "args", "params");
  if (!voxgig_is_list(pl)) return 0;
  voxgig_list* l = voxgig_as_list(pl);
  for (size_t i = 0; i < l->len; i++) {
    voxgig_value* name = getp(l->items[i], "name");
    if (!voxgig_is_string(name)) continue;
    const char* akey = param_alias(point, voxgig_as_string(name));
    if (given(getp(reqselector, voxgig_as_string(name))) ||
        (NULL != akey && given(getp(reqselector, akey)))) {
      count++;
    }
  }
  return count;
}

// The fields the action's points' select.exist lists that neither the call
// nor the entity holds, each named once; NULL when no point declares the action.
static voxgig_value* absent_fields(Context* ctx, voxgig_value* points, voxgig_value* action,
                                   voxgig_value* reqselector, voxgig_value* selector) {
  voxgig_value* missing = NULL;
  voxgig_list* pl = voxgig_as_list(points);
  for (size_t i = 0; i < pl->len; i++) {
    voxgig_value* select = to_map(getp(pl->items[i], "select"));
    if (!v_eq(action, getp(select, "$action"))) continue;
    if (NULL == missing) missing = voxgig_new_list();
    voxgig_value* exist = getp(select, "exist");
    if (!voxgig_is_list(exist)) continue;
    voxgig_list* el = voxgig_as_list(exist);
    for (size_t j = 0; j < el->len; j++) {
      if (!voxgig_is_string(el->items[j])) continue;
      const char* key = voxgig_as_string(el->items[j]);
      if (point_has(ctx, reqselector, selector, pl->items[i], key)) continue;
      bool seen = false;
      voxgig_list* ml = voxgig_as_list(missing);
      for (size_t k = 0; k < ml->len && !seen; k++) {
        seen = 0 == strcmp(key, voxgig_as_string(ml->items[k]));
      }
      if (!seen) voxgig_list_push(ml, voxgig_new_string(key));
    }
  }
  return missing;
}

static voxgig_value* select_point(Context* ctx, PNError** err) {
  *err = NULL;

  // PrePoint short-circuit.
  if (ctx->out_point_kind == OUT_ERR) {
    *err = ctx->out_point_err;
    return NULL;
  }
  if (ctx->out_point_kind == OUT_VAL && voxgig_is_map(ctx->out_point_val)) {
    ctx->point = ctx->out_point_val;
    return ctx->out_point_val;
  }

  Operation* op = ctx->op;

  voxgig_value* allowop = option_value(ctx, DERIVED.allowop);
  OpKeys keys = op_keys(ctx);
  bool admitted = false;
  for (size_t i = 0; i < keys.len && !admitted; i++) {
    admitted = allows(allowop, keys.items[i]);
  }
  op_keys_free(&keys);
  if (!admitted) {
    char* allow_op = allow_text(option_value(ctx, option_entry("allow.op")));
    const char* action = op_action(ctx);
    char buf[512];
    snprintf(buf, sizeof(buf),
             "Operation \"%s%s%s\" not allowed by SDK option %s value: \"%s\"",
             op->name, action ? ":" : "", action ? action : "", option_path("allow.op"), allow_op);
    free(allow_op);
    *err = context_make_error(ctx, "point_op_allow", buf);
    return NULL;
  }

  voxgig_value* points = op->points;
  int64_t plen = voxgig_size(points);

  if (plen == 0) {
    char buf[256];
    snprintf(buf, sizeof(buf), "Operation \"%s\" has no endpoint definitions.", op->name);
    *err = context_make_error(ctx, "point_no_points", buf);
    return NULL;
  }

  bool is_data = strcmp(op->input, "data") == 0;
  voxgig_value* reqselector = is_data ? ctx->reqdata : ctx->reqmatch;
  voxgig_value* selector = is_data ? ctx->data : ctx->mtch;

  // A lone point still needs the call's action to agree with its own; the
  // selection below refuses a mismatch either way.
  if (plen == 1 &&
      v_eq(getp(reqselector, "$action"),
           getp(to_map(getp(get_elem_i(points, 0), "select")), "$action"))) {
    ctx->point = get_elem_i(points, 0);
  } else {
    // Of the points the call satisfies, the one whose path it names most
    // closely; the first of equals.
    voxgig_value* point = voxgig_new_undef();
    int64_t best = -1;
    for (int64_t i = 0; i < plen; i++) {
      voxgig_value* cand = get_elem_i(points, i);
      voxgig_value* select_def = to_map(getp(cand, "select"));
      bool found = true;

      if (!v_is_noval(selector) && !v_is_noval(select_def)) {
        voxgig_value* exist = getp(select_def, "exist");
        if (voxgig_is_list(exist)) {
          voxgig_list* el = voxgig_as_list(exist);
          for (size_t j = 0; j < el->len; j++) {
            voxgig_value* ek = el->items[j];
            if (voxgig_is_string(ek)) {
              if (!point_has(ctx, reqselector, selector, cand, voxgig_as_string(ek))) {
                found = false;
                break;
              }
            }
          }
        }
      }

      if (found) {
        voxgig_value* req_action = getp(reqselector, "$action");
        voxgig_value* select_action = getp(select_def, "$action");
        if (!v_eq(req_action, select_action)) found = false;
      }

      if (found && !point_outdone(ctx, reqselector, cand)) {
        int64_t score = point_named(reqselector, cand);
        if (best < score) {
          point = cand;
          best = score;
        }
      }
    }
    bool matched = -1 < best;

    // select.exist can list more than the params needed to pick a point, so
    // nothing matches — fall back to the entity's own route rather than
    // whichever point came last.
    if (!matched) {
      // A request naming an action reaches here only because that action's
      // own point failed its exist test, so it is unbuildable whatever we
      // pick. Refuse it BEFORE choosing a fallback: the guard below compares
      // the chosen point's $action and would wave the request through
      // whenever the fallback lands on the action point itself.
      voxgig_value* unmatched_action = getp(reqselector, "$action");
      voxgig_value* absent = v_is_noval(unmatched_action) ? NULL :
        absent_fields(ctx, points, unmatched_action, reqselector, selector);
      if (NULL != absent) {
        char* actstr = voxgig_stringify(unmatched_action, -1);
        char* names = join_names(absent);
        char buf[768];
        snprintf(buf, sizeof(buf),
                 "Operation \"%s\" action \"%s\" has no endpoint whose required fields are all "
                 "given (missing: %s).", op->name, actstr ? actstr : "", names);
        free(names);
        free(actstr);
        *err = context_make_error(ctx, "point_no_match", buf);
        return NULL;
      }
      if (!v_is_noval(unmatched_action)) {
        char* actstr = voxgig_stringify(unmatched_action, -1);
        char buf[512];
        snprintf(buf, sizeof(buf), "Operation \"%s\" action \"%s\" is not valid.",
                 op->name, actstr ? actstr : "");
        free(actstr);
        *err = context_make_error(ctx, "point_action_invalid", buf);
        return NULL;
      }

      // A call without an action falls back to a point without one, as
      // generation does, and only to a route the call can fill.
      voxgig_value* plain = voxgig_new_list();
      for (int64_t i = 0; i < plen; i++) {
        voxgig_value* cand = get_elem_i(points, i);
        if (v_is_noval(getp(to_map(getp(cand, "select")), "$action"))) {
          voxgig_list_push(voxgig_as_list(plain), v_share(cand));
        }
      }
      if (0 == voxgig_as_list(plain)->len) {
        char buf[512];
        snprintf(buf, sizeof(buf),
                 "Operation \"%s\" has only action endpoints; pass $action to choose one.",
                 op->name);
        *err = context_make_error(ctx, "point_action_required", buf);
        return NULL;
      }
      voxgig_value* fillable = voxgig_new_list();
      voxgig_list* plain_l = voxgig_as_list(plain);
      for (size_t i = 0; i < plain_l->len; i++) {
        voxgig_value* missing = unfilled(ctx, plain_l->items[i]);
        if (0 == voxgig_as_list(missing)->len) {
          voxgig_list_push(voxgig_as_list(fillable), v_share(plain_l->items[i]));
        }
      }

      if (0 == voxgig_as_list(fillable)->len) {
        voxgig_value* missing = unfilled(ctx, own_point(plain));
        char* names = join_names(missing);
        char buf[512];
        snprintf(buf, sizeof(buf),
                 "Operation \"%s\" has no endpoint whose path parameters are all given (missing: %s).",
                 op->name, names);
        free(names);
        *err = context_make_error(ctx, "point_no_match", buf);
        return NULL;
      }

      point = own_point(fillable);
    }

    voxgig_value* req_action = getp(reqselector, "$action");
    if (!v_is_noval(req_action) && !v_is_noval(point)) {
      voxgig_value* point_select = to_map(getp(point, "select"));
      voxgig_value* point_action = getp(point_select, "$action");
      if (!v_eq(req_action, point_action)) {
        char* actstr = voxgig_stringify(req_action, -1);
        char buf[512];
        snprintf(buf, sizeof(buf), "Operation \"%s\" action \"%s\" is not valid.",
                 op->name, actstr ? actstr : "");
        free(actstr);
        *err = context_make_error(ctx, "point_action_invalid", buf);
        return NULL;
      }
    }

    ctx->point = point;
  }

  return ctx->point;
}

// Once the point is known, a body of bytes it answers is refused and the
// binary values of the call are lifted out of the data.
voxgig_value* make_point_util(Context* ctx, PNError** err) {
  voxgig_value* point = select_point(ctx, err);
  if (NULL != *err) return NULL;
  *err = binary_bytes_refused(ctx);
  if (NULL == *err) *err = binary_lift_sources(ctx);
  return NULL == *err ? point : NULL;
}
