import 'package:flutter/material.dart';
import 'package:sqlite_loom_suite/sqlite_loom_suite.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final client = await SuiteClient.open(
    SuiteConfiguration(
      suiteId: SuiteId('example.publisher.shared'),
      appId: SuiteAppId('example.publisher.app_a'),
      appName: 'Example App A',
      appVersion: '1.0.0',
      role: SuiteRole.client,
      transport: SuiteTransportKind.androidBroker,
      androidAuthority: 'example.publisher.shared.sqlite_loom_suite',
    ),
    transport: AndroidBrokerTransport(),
  );
  final ready = await client.values.read('demo', 'host_ready');
  await client.values.write('demo', 'from_client', 'Hello from App A');
  await client.events.publish(
    type: 'example.client.connected',
    payload: {'ready': ready?.value == true},
    target: SuiteEventTarget.app(SuiteAppId('example.publisher.host')),
  );
  runApp(_ClientApp(client: client, hostWasReady: ready?.value == true));
}

final class _ClientApp extends StatefulWidget {
  const _ClientApp({required this.client, required this.hostWasReady});
  final SuiteClient client;
  final bool hostWasReady;

  @override
  State<_ClientApp> createState() => _ClientAppState();
}

final class _ClientAppState extends State<_ClientApp> {
  @override
  void dispose() {
    widget.client.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    home: Scaffold(
      appBar: AppBar(title: const Text('Suite client')),
      body: Center(
        child: Text(
          widget.hostWasReady
              ? 'Connected through the broker'
              : 'Host database was not ready',
        ),
      ),
    ),
  );
}
