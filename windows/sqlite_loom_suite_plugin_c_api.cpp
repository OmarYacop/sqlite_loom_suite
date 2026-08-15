#include "include/sqlite_loom_suite/sqlite_loom_suite_plugin_c_api.h"

#include <flutter/plugin_registrar_windows.h>

#include "sqlite_loom_suite_plugin.h"

void SqliteLoomSuitePluginCApiRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar) {
  sqlite_loom_suite::SqliteLoomSuitePlugin::RegisterWithRegistrar(
      flutter::PluginRegistrarManager::GetInstance()
          ->GetRegistrar<flutter::PluginRegistrarWindows>(registrar));
}
