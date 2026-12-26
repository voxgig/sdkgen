// param utility (mirrors utility/param.rs).

#include "sdk.h"

#include <stdio.h>   // snprintf
#include <stdlib.h>  // qsort
#include <string.h>


voxgig_value* param_util(Context* ctx, const ParamDef* paramdef) {
  const char* key = paramdef->name;

  const char* akey = param_alias(ctx->point, key);
  if (ctx->spec && akey &&
      v_is_noval(getp(ctx->reqmatch, key)) && v_is_noval(getp(ctx->mtch, key))) {
    setp(ctx->spec->alias, akey, v_str(key));
  }

  return param_value(ctx, ctx->point, key);
}

// The name a point gives a parameter in the call, if it renames it.
const char* param_alias(voxgig_value* point, const char* key) {
  if (v_is_noval(point)) return NULL;
  voxgig_value* alias = to_map(getp(point, "alias"));
  if (v_is_noval(alias)) return NULL;
  const char* ak = get_str(alias, key);
  return (ak && ak[0] != '\0') ? ak : NULL;
}

// The value the call or its entity gives a point's parameter, under its name
// or the point's alias for it, else the client's default for a declared one.
voxgig_value* param_value(Context* ctx, voxgig_value* point, const char* key) {
  const char* akey = param_alias(point, key);

  voxgig_value* val = getp(ctx->reqmatch, key);
  if (v_is_noval(val)) val = getp(ctx->mtch, key);
  if (v_is_noval(val) && akey) val = getp(ctx->reqmatch, akey);
  if (v_is_noval(val)) val = getp(ctx->reqdata, key);
  if (v_is_noval(val)) val = getp(ctx->data, key);

  if (v_is_noval(val) && akey) {
    val = getp(ctx->reqdata, akey);
    if (v_is_noval(val)) val = getp(ctx->data, akey);
  }

  if (v_is_noval(val)) {
    voxgig_value* pl = getpath2(point, "args", "params");
    if (voxgig_is_list(pl)) {
      voxgig_list* l = voxgig_as_list(pl);
      for (size_t i = 0; i < l->len; i++) {
        if (v_str_eq(getp(l->items[i], "name"), key)) {
          val = param_default(ctx, key, get_str(l->items[i], "orig"));
          break;
        }
      }
    }
  }

  return val;
}

// The client's params option for a parameter, under the model's name for it,
// else the API's.
voxgig_value* param_default(Context* ctx, const char* name, const char* orig) {
  voxgig_value* params = option_value(ctx, option_entry("params"));

  voxgig_value* val = getp(params, name);

  if (v_is_noval(val) && NULL != orig && '\0' != orig[0]) {
    val = getp(params, orig);
  }

  return val;
}

// A model-names table beside the config it came from, which it holds.
static voxgig_value* model_names_config = NULL;
static voxgig_value* model_names_table = NULL;

static int model_name_cmp(const void* a, const void* b) {
  return strcmp(voxgig_as_string(*(voxgig_value* const*)a), voxgig_as_string(*(voxgig_value* const*)b));
}

// The model's names for each name the API gives a path parameter, sorted,
// from every point the config declares. Derived once per config.
static voxgig_value* model_names(voxgig_value* config) {
  if (NULL != config && config == model_names_config) return model_names_table;

  voxgig_value* table = voxgig_new_map();
  voxgig_value* entities = getp(config, "entity");
  voxgig_map* em = voxgig_is_map(entities) ? voxgig_as_map(entities) : NULL;
  for (size_t e = 0; NULL != em && e < em->len; e++) {
    voxgig_value* ops = getp(em->entries[e].value, "op");
    voxgig_map* om = voxgig_is_map(ops) ? voxgig_as_map(ops) : NULL;
    for (size_t o = 0; NULL != om && o < om->len; o++) {
      voxgig_value* points = getp(om->entries[o].value, "points");
      voxgig_list* pl = voxgig_is_list(points) ? voxgig_as_list(points) : NULL;
      for (size_t p = 0; NULL != pl && p < pl->len; p++) {
        voxgig_value* args = getpath2(pl->items[p], "args", "params");
        voxgig_list* al = voxgig_is_list(args) ? voxgig_as_list(args) : NULL;
        for (size_t a = 0; NULL != al && a < al->len; a++) {
          const char* name = get_str(al->items[a], "name");
          const char* orig = get_str(al->items[a], "orig");
          if (NULL == name || '\0' == name[0] || NULL == orig || '\0' == orig[0]) continue;
          voxgig_value* named = getp(table, orig);
          if (!voxgig_is_list(named)) {
            named = voxgig_new_list();
            setp(table, orig, named);
          }
          voxgig_list* nl = voxgig_as_list(named);
          bool have = false;
          for (size_t i = 0; i < nl->len && !have; i++) have = v_str_eq(nl->items[i], name);
          if (!have) voxgig_list_push(nl, v_str(name));
        }
      }
    }
  }

  voxgig_map* tm = voxgig_as_map(table);
  for (size_t i = 0; i < tm->len; i++) {
    voxgig_list* nl = voxgig_as_list(tm->entries[i].value);
    qsort(nl->items, nl->len, sizeof(voxgig_value*), model_name_cmp);
  }

  if (NULL != model_names_config) voxgig_release(model_names_config);
  if (NULL != model_names_table) voxgig_release(model_names_table);
  model_names_config = NULL == config ? NULL : voxgig_retain(config);
  model_names_table = table;
  return table;
}

// The client's params option for a placeholder of a direct call's path, which
// has no point to name its parameter: under the first model name the API's
// name stands for, in sorted order, that the option holds, else the API's.
static voxgig_value* direct_default(Context* ctx, const char* name) {
  voxgig_value* named = getp(model_names(ctx->config), name);
  voxgig_list* nl = voxgig_is_list(named) ? voxgig_as_list(named) : NULL;
  for (size_t i = 0; NULL != nl && i < nl->len; i++) {
    voxgig_value* val = param_default(ctx, voxgig_as_string(nl->items[i]), NULL);
    if (!v_is_noval(val) && !v_is_null(val)) return val;
  }
  return param_default(ctx, name, NULL);
}

// A direct call's path parameters: the call's own, and the client's params
// option for each other placeholder its path names.
voxgig_value* direct_params(Context* ctx, const char* path, voxgig_value* params) {
  voxgig_value* out = voxgig_new_map();
  if (voxgig_is_map(params)) {
    voxgig_map* pm = voxgig_as_map(params);
    for (size_t i = 0; i < pm->len; i++) {
      setp(out, pm->entries[i].key, pm->entries[i].value);
    }
  }

  const char* at = NULL == path ? "" : path;
  while (*at) {
    size_t n = '{' == *at ? strcspn(at + 1, "{}/") : 0;
    if (0 < n && '}' == at[1 + n]) {
      char name[256];
      snprintf(name, sizeof(name), "%.*s", (int)n, at + 1);
      voxgig_value* have = getp(out, name);
      if (v_is_noval(have) || v_is_null(have)) {
        voxgig_value* val = direct_default(ctx, name);
        if (!v_is_noval(val) && !v_is_null(val)) setp(out, name, val);
      }
      at += n + 2;
    }
    else {
      at++;
    }
  }

  return out;
}

static bool given(voxgig_value* val) {
  return !v_is_noval(val) && !v_is_null(val);
}

bool through_handle(Context* ctx) {
  return NULL != ctx->transfer || (NULL != ctx->ctrl && voxgig_is_map(ctx->ctrl->transfer));
}

static const char* arg_text(voxgig_value* arg, const char* key) {
  const char* text = get_str(arg, key);
  return NULL == text || '\0' == text[0] ? NULL : text;
}

// What the entity's match holds for an argument of a call through a handle, by
// its name or the name it is sent by, unless that is another argument's name.
static voxgig_value* held_arg(Context* ctx, voxgig_value* point, voxgig_value* arg) {
  static const char* const kinds[] = { "params", "query", "header", "cookie" };
  const char* name = arg_text(arg, "name");
  const char* orig = arg_text(arg, "orig");
  if (NULL == name || !through_handle(ctx)) return voxgig_new_undef();

  voxgig_value* val = getp(ctx->mtch, name);
  if (given(val) || NULL == orig) return val;
  for (size_t k = 0; k < 4; k++) {
    voxgig_value* defs = getpath2(point, "args", kinds[k]);
    voxgig_list* dl = voxgig_is_list(defs) ? voxgig_as_list(defs) : NULL;
    for (size_t i = 0; NULL != dl && i < dl->len; i++) {
      if (v_str_eq(getp(dl->items[i], "name"), orig)) return voxgig_new_undef();
    }
  }
  return getp(ctx->mtch, orig);
}

// That or, for a query argument, what the client's params option gives.
voxgig_value* handle_arg(Context* ctx, voxgig_value* point, const char* kind, voxgig_value* arg) {
  voxgig_value* val = held_arg(ctx, point, arg);
  if (!given(val) && 0 == strcmp(kind, "query") && NULL != arg_text(arg, "name") && through_handle(ctx)) {
    return param_default(ctx, arg_text(arg, "name"), arg_text(arg, "orig"));
  }
  return val;
}

// The arguments a point declares in one location, query or header, each as
// [name, wire, val, held]: the name it travels under, the value this call
// passes in its match or else its data, and whether the entity's stored match
// gives it, which it does only for a call through a binary handle, as that
// takes none of its own. No stored data gives one.
voxgig_value* call_args(Context* ctx, const char* kind) {
  voxgig_value* out = voxgig_new_list();
  voxgig_value* defs = getpath2(ctx->point, "args", kind);
  if (!voxgig_is_list(defs)) return out;

  voxgig_list* dl = voxgig_as_list(defs);
  for (size_t i = 0; i < dl->len; i++) {
    voxgig_value* name = getp(dl->items[i], "name");
    if (!voxgig_is_string(name) || voxgig_as_string(name)[0] == '\0') continue;
    voxgig_value* orig = getp(dl->items[i], "orig");
    voxgig_value* wire = voxgig_is_string(orig) && voxgig_as_string(orig)[0] != '\0' ? orig : name;

    voxgig_value* val = getp(ctx->reqmatch, voxgig_as_string(name));
    if (!given(val)) val = getp(ctx->reqdata, voxgig_as_string(name));
    bool own = given(val);
    if (!own) val = held_arg(ctx, ctx->point, dl->items[i]);
    voxgig_list_push(voxgig_as_list(out), clist(4, name, wire, val, v_bool(!own && given(val))));
  }
  return out;
}
