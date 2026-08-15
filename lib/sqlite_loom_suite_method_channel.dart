import 'package:flutter/services.dart';

import 'sqlite_loom_suite_platform_interface.dart';

class MethodChannelSqliteLoomSuite extends SqliteLoomSuitePlatform {
  final methodChannel = const MethodChannel('dev.omaryacop/sqlite_loom_suite');

  @override
  Future<String> resolveAppleAppGroup(String identifier) async {
    final path = await methodChannel.invokeMethod<String>(
      'resolveAppleAppGroup',
      {'identifier': identifier},
    );
    if (path == null || path.isEmpty) {
      throw PlatformException(
        code: 'storage_unavailable',
        message: 'The App Group container is unavailable; check entitlements',
      );
    }
    return path;
  }

  @override
  Future<String> resolveWindowsPublisherCache(String folderName) async {
    final path = await methodChannel.invokeMethod<String>(
      'resolveWindowsPublisherCache',
      {'folderName': folderName},
    );
    if (path == null || path.isEmpty) {
      throw PlatformException(
        code: 'storage_unavailable',
        message: 'The declared PublisherCacheFolder is unavailable',
      );
    }
    return path;
  }

  @override
  Future<void> postInvalidation(String suiteId) => methodChannel
      .invokeMethod<void>('postInvalidation', {'suiteId': suiteId});

  @override
  Future<Map<String, Object?>> inspectAndroidBroker(String authority) async {
    final result = await methodChannel.invokeMapMethod<String, Object?>(
      'inspectAndroidBroker',
      {'authority': authority},
    );
    return result ?? const {};
  }

  @override
  Future<Map<String, Object?>> brokerCall(
    String authority,
    String method,
    Map<String, Object?> arguments,
  ) async {
    final result = await methodChannel.invokeMapMethod<String, Object?>(
      'brokerCall',
      {'authority': authority, 'method': method, 'arguments': arguments},
    );
    return result ?? const {};
  }
}
