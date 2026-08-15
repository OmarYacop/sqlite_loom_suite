import 'package:sqlite_loom_suite/sqlite_loom_suite.dart';

final exampleDeployment = SuiteDeploymentManifest(
  schemaOwnerAppId: SuiteAppId('example.publisher.host'),
  expectedApps: [
    for (final id in [
      'example.publisher.host',
      'example.publisher.app_a',
      'example.publisher.app_b',
    ])
      SuiteExpectedApp(
        appId: SuiteAppId(id),
        protocol: const SuiteProtocolRange(minimum: 1, maximum: 1),
      ),
  ],
);
