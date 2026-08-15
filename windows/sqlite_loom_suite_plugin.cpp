#include "sqlite_loom_suite_plugin.h"

// This must be included before many other Windows headers.
#include <windows.h>

#include <winrt/Windows.Storage.h>

#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>

#include <memory>
#include <string>

namespace sqlite_loom_suite {

// static
void SqliteLoomSuitePlugin::RegisterWithRegistrar(
    flutter::PluginRegistrarWindows *registrar) {
  auto channel =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          registrar->messenger(), "dev.omaryacop/sqlite_loom_suite",
          &flutter::StandardMethodCodec::GetInstance());

  auto plugin = std::make_unique<SqliteLoomSuitePlugin>();

  channel->SetMethodCallHandler(
      [plugin_pointer = plugin.get()](const auto &call, auto result) {
        plugin_pointer->HandleMethodCall(call, std::move(result));
      });

  registrar->AddPlugin(std::move(plugin));
}

SqliteLoomSuitePlugin::SqliteLoomSuitePlugin() {}

SqliteLoomSuitePlugin::~SqliteLoomSuitePlugin() {}

void SqliteLoomSuitePlugin::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue> &method_call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (method_call.method_name() == "postInvalidation") {
    result->Success();
  } else if (method_call.method_name() == "resolveWindowsPublisherCache") {
    const auto* arguments = std::get_if<flutter::EncodableMap>(method_call.arguments());
    if (arguments == nullptr) {
      result->Error("invalid_configuration", "Missing method arguments");
      return;
    }
    const auto entry = arguments->find(flutter::EncodableValue("folderName"));
    if (entry == arguments->end() || !std::holds_alternative<std::string>(entry->second)) {
      result->Error("invalid_configuration", "Missing PublisherCacheFolder name");
      return;
    }
    try {
      const auto folder_name = std::get<std::string>(entry->second);
      const auto folder = winrt::Windows::Storage::ApplicationData::Current()
                              .GetPublisherCacheFolder(winrt::to_hstring(folder_name));
      result->Success(flutter::EncodableValue(winrt::to_string(folder.Path())));
    } catch (const winrt::hresult_error&) {
      result->Error(
          "storage_unavailable",
          "PublisherCacheFolder is unavailable; verify package manifest registration");
    }
  } else {
    result->NotImplemented();
  }
}

}  // namespace sqlite_loom_suite
