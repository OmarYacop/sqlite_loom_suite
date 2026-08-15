import 'dart:io';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite_loom_suite/src/database.dart';
import 'package:sqlite_loom_suite/src/models.dart';
import 'package:sqlite_loom_suite/src/services.dart';

Future<void> main(List<String> arguments) async {
  if (arguments.length != 2 || !{'write', 'verify'}.contains(arguments.first)) {
    stderr.writeln('Usage: process_writer.dart <write|verify> <database path>');
    exitCode = 64;
    return;
  }
  sqfliteFfiInit();
  final database = SuiteDatabase(
    SuiteConfiguration(
      suiteId: SuiteId('example.publisher.shared'),
      appId: SuiteAppId('example.publisher.subprocess'),
      appName: 'Subprocess fixture',
      appVersion: '1.0.0',
      role: SuiteRole.host,
    ),
    databaseFactoryFfi,
    () => arguments[1],
  );
  await database.open();
  final values = DirectSuiteValueStore.attach(database);
  final events = DirectSuiteEventJournal.attach(database);
  try {
    if (arguments.first == 'write') {
      await values.write('process', 'writer', ProcessInfo.currentRss);
      await events.publish(type: 'process.wrote', payload: {'pid': pid});
    } else {
      final value = await values.read('process', 'writer');
      final rows = await events.read(
        appId: SuiteAppId('example.publisher.verifier'),
      );
      if (value == null ||
          !rows.any((event) => event.type == 'process.wrote')) {
        stderr.writeln('Shared value or durable event was not visible');
        exitCode = 1;
      }
    }
  } finally {
    await database.close();
  }
}
