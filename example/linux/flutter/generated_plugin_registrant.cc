//
//  Generated file. Do not edit.
//

// clang-format off

#include "generated_plugin_registrant.h"

#include <sqlite_loom_suite/sqlite_loom_suite_plugin.h>

void fl_register_plugins(FlPluginRegistry* registry) {
  g_autoptr(FlPluginRegistrar) sqlite_loom_suite_registrar =
      fl_plugin_registry_get_registrar_for_plugin(registry, "SqliteLoomSuitePlugin");
  sqlite_loom_suite_plugin_register_with_registrar(sqlite_loom_suite_registrar);
}
