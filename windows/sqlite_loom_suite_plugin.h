#ifndef FLUTTER_PLUGIN_SQLITE_LOOM_SUITE_PLUGIN_H_
#define FLUTTER_PLUGIN_SQLITE_LOOM_SUITE_PLUGIN_H_

#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>

#include <memory>

namespace sqlite_loom_suite {

class SqliteLoomSuitePlugin : public flutter::Plugin {
 public:
  static void RegisterWithRegistrar(flutter::PluginRegistrarWindows *registrar);

  SqliteLoomSuitePlugin();

  virtual ~SqliteLoomSuitePlugin();

  // Disallow copy and assign.
  SqliteLoomSuitePlugin(const SqliteLoomSuitePlugin&) = delete;
  SqliteLoomSuitePlugin& operator=(const SqliteLoomSuitePlugin&) = delete;

  // Called when a method is called on this plugin's channel from Dart.
  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue> &method_call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
};

}  // namespace sqlite_loom_suite

#endif  // FLUTTER_PLUGIN_SQLITE_LOOM_SUITE_PLUGIN_H_
