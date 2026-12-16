// ProjectName SDK: the shared config after test-mode operations.
//
// Every client reads one config, so an operation that writes into it changes
// what each client after it reads. This file calls each operation at each
// endpoint, with every path and query parameter given, then compares.

#include "testlib.hpp"

using namespace sdk;

static Value endpointArgs(const Value& point) {
  Value args = vmap();
  for (const char* kind : {"params", "query"}) {
    Value list = getp(getp(point, "args"), kind);
    if (!list.is_list()) continue;
    for (const auto& arg : *list.as_list()) {
      Value name = getp(arg, "name");
      if (name.is_string()) map_put(args, name.as_string(), Value("p1"));
    }
  }
  return args;
}

static bool call(SdkEntityPtr e, const std::string& op, const Value& args) {
  try {
    if ("load" == op) e->load(args, Value::undef());
    else if ("list" == op) e->list(args, Value::undef());
    else if ("create" == op) e->create(args, Value::undef());
    else if ("update" == op) e->update(args, Value::undef());
    else if ("patch" == op) e->patch(args, Value::undef());
    else if ("remove" == op) e->remove(args, Value::undef());
    else return false;
  } catch (...) {
  }
  return true;
}

static void test_mode_operations_leave_the_shared_config_as_built() {
  auto client = ProjectNameSDK::testSDK();
  Value entities = getp(makeConfig(), "entity");
  int calls = 0;
  for (const auto& ent : *entities.as_map()) {
    Value ops = getp(ent.second, "op");
    if (!ops.is_map()) continue;
    for (const auto& op : *ops.as_map()) {
      Value points = getp(op.second, "points");
      if (!points.is_list()) continue;
      for (const auto& point : *points.as_list()) {
        SdkEntityPtr e = client->entityByName(ent.first);
        if (e && call(e, op.first, endpointArgs(point))) calls++;
      }
    }
  }
  ASSERT_TRUE(0 < calls, "no operation was called");
  ASSERT_TRUE(sharedConfig() == makeConfig(),
              "a test-mode operation changed the config every client shares");
}

int main() {
  if (!getp(makeConfig(), "entity").is_map() || getp(makeConfig(), "entity").as_map()->empty()) {
    std::cout << "shared config: skipped, this SDK has no entity\n";
    return 0;
  }
  T_RUN(test_mode_operations_leave_the_shared_config_as_built);
  return sdktest::summary("shared_config_test");
}
