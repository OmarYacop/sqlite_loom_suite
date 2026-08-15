import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'sqlite_loom_suite_method_channel.dart';

/// Native path and best-effort invalidation adapter.
abstract class SqliteLoomSuitePlatform extends PlatformInterface {
  SqliteLoomSuitePlatform() : super(token: _token);
  static final Object _token = Object();
  static SqliteLoomSuitePlatform _instance = MethodChannelSqliteLoomSuite();

  static SqliteLoomSuitePlatform get instance => _instance;
  static set instance(SqliteLoomSuitePlatform instance) {
    PlatformInterface.verifyToken(instance, _token);
    _instance = instance;
  }

  Future<String> resolveAppleAppGroup(String identifier) =>
      throw UnimplementedError('Apple App Groups are unavailable');

  Future<String> resolveWindowsPublisherCache(String folderName) =>
      throw UnimplementedError('Publisher cache is unavailable');

  Future<void> postInvalidation(String suiteId) async {}

  /// Returns non-secret Android provider and permission configuration facts.
  Future<Map<String, Object?>> inspectAndroidBroker(String authority) =>
      throw UnimplementedError('Android broker inspection is unavailable');

  Future<Map<String, Object?>> brokerCall(
    String authority,
    String method,
    Map<String, Object?> arguments,
  ) => throw UnimplementedError('Android broker is unavailable');
}
