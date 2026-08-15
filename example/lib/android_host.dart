import 'dart:async';

import 'package:flutter/material.dart';
import 'package:sqlite_loom_suite/sqlite_loom_suite.dart';

import 'deployment.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final host = await SuiteHost.open(
    SuiteConfiguration.androidHost(
      suiteId: SuiteId('example.publisher.shared'),
      appId: SuiteAppId('example.publisher.host'),
      appName: 'Example Suite Host',
      appVersion: '1.0.0',
      authority: 'example.publisher.shared.sqlite_loom_suite',
      deployment: exampleDeployment,
    ),
  );
  await host.client.values.write('demo', 'host_ready', true);
  runApp(_HostApp(host: host));
}

final class _HostApp extends StatefulWidget {
  const _HostApp({required this.host});
  final SuiteHost host;

  @override
  State<_HostApp> createState() => _HostAppState();
}

final class _HostAppState extends State<_HostApp> {
  Timer? _timer;
  String _message = 'Waiting for the client…';

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _refresh());
  }

  Future<void> _refresh() async {
    final value = await widget.host.client.values.read('demo', 'from_client');
    if (mounted && value != null) {
      setState(() => _message = 'Received: ${value.value}');
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    widget.host.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    home: Scaffold(
      appBar: AppBar(title: const Text('Suite host')),
      body: Center(child: Text(_message)),
    ),
  );
}
