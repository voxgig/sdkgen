// ProjectName SDK: the shared config after test-mode operations.
//
// Every client reads one config, so an operation that writes into it changes
// what each client after it reads. This file calls each operation at each
// endpoint, with every path and query parameter given, then compares.

#include "ctest.h"

static voxgig_value* endpoint_args(voxgig_value* point) {
  voxgig_value* args = v_map();
  const char* kinds[2] = {"params", "query"};
  for (int k = 0; k < 2; k++) {
    voxgig_value* list = getpath2(point, "args", kinds[k]);
    voxgig_list* l = voxgig_is_list(list) ? voxgig_as_list(list) : NULL;
    for (size_t i = 0; NULL != l && i < l->len; i++) {
      const char* name = get_str(l->items[i], "name");
      if (NULL != name) setp(args, name, v_str("p1"));
    }
  }
  return args;
}

static bool call(Entity* e, const char* op, voxgig_value* args) {
  PNError* err = NULL;
  const EntityVT* vt = e->vt;
  if (0 == strcmp(op, "load") && NULL != vt->load) vt->load(e, args, NULL, &err);
  else if (0 == strcmp(op, "list") && NULL != vt->list) vt->list(e, args, NULL, &err);
  else if (0 == strcmp(op, "create") && NULL != vt->create) vt->create(e, args, NULL, &err);
  else if (0 == strcmp(op, "update") && NULL != vt->update) vt->update(e, args, NULL, &err);
  else if (0 == strcmp(op, "patch") && NULL != vt->patch) vt->patch(e, args, NULL, &err);
  else if (0 == strcmp(op, "remove") && NULL != vt->remove) vt->remove(e, args, NULL, &err);
  else return false;
  return true;
}

int main(void) {
  ProjectNameSDK* client = test_sdk(NULL, NULL);
  voxgig_value* built = make_config();
  voxgig_value* entities = getp(built, "entity");
  voxgig_map* em = voxgig_is_map(entities) ? voxgig_as_map(entities) : NULL;
  if (NULL == em || 0 == em->len) {
    printf("shared config: skipped, this SDK has no entity\n");
    return 0;
  }

  int calls = 0;
  for (size_t i = 0; i < em->len; i++) {
    const char* entname = em->entries[i].key;
    voxgig_value* ops = getp(em->entries[i].value, "op");
    voxgig_map* om = voxgig_is_map(ops) ? voxgig_as_map(ops) : NULL;
    for (size_t j = 0; NULL != om && j < om->len; j++) {
      voxgig_value* points = getp(om->entries[j].value, "points");
      voxgig_list* pl = voxgig_is_list(points) ? voxgig_as_list(points) : NULL;
      for (size_t k = 0; NULL != pl && k < pl->len; k++) {
        Entity* e = sdk_entity(client, entname, NULL);
        if (NULL != e && call(e, om->entries[j].key, endpoint_args(pl->items[k]))) calls++;
      }
    }
  }

  CHECK(0 < calls, "no operation was called");
  CHECK(voxgig_equals(shared_config(), make_config()),
        "a test-mode operation changed the config every client shares");
  TEST_SUMMARY("shared config");
}
