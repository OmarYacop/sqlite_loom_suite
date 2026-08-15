import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite_loom_suite/sqlite_loom_suite.dart';

void main() {
  test('documented public concepts remain exported', () {
    final configuration = SuiteConfiguration(
      suiteId: SuiteId('example.publisher.shared'),
      appId: SuiteAppId('example.publisher.app_a'),
      appName: 'App A',
      appVersion: '1.0.0',
      capabilities: SuiteCapabilities({'values', 'events'}),
    );
    expect(configuration.protocol.supports(suiteProtocolVersion), isTrue);
    expect(const SuiteEventTarget.broadcast().isBroadcast, isTrue);
    expect(SuiteFailureCode.values, contains(SuiteFailureCode.incompatible));
    expect(
      SuiteTransportKind.values,
      contains(SuiteTransportKind.androidBroker),
    );
  });
}
