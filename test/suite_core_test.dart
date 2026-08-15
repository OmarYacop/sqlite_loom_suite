import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite_loom/sqlite_loom.dart';
import 'package:sqlite_loom_suite/sqlite_loom_suite.dart';
import 'package:sqlite_loom_suite/src/database.dart'
    show SuiteDatabase, suiteProject;

void main() {
  sqfliteFfiInit();
  late Directory temporary;
  late String databasePath;

  setUp(() async {
    temporary = await Directory.systemTemp.createTemp(
      'sqlite_loom_suite_test_',
    );
    databasePath = p.join(temporary.path, 'suite.sqlite3');
  });

  tearDown(() async {
    if (temporary.existsSync()) await temporary.delete(recursive: true);
  });

  SuiteConfiguration configuration(
    String appId, {
    int maxValueBytes = 256 * 1024,
    int maxNamespaceBytes = 4 * 1024 * 1024,
    SuiteProtocolRange protocol = const SuiteProtocolRange(
      minimum: 1,
      maximum: 1,
    ),
  }) => SuiteConfiguration(
    suiteId: SuiteId('example.publisher.shared'),
    appId: SuiteAppId(appId),
    appName: appId,
    appVersion: '1.2.3',
    role: SuiteRole.host,
    protocol: protocol,
    maxValueBytes: maxValueBytes,
    maxNamespaceBytes: maxNamespaceBytes,
  );

  DirectSuiteTransport transport([String? path]) => DirectSuiteTransport(
    databaseFactory: databaseFactoryFfi,
    pathResolver: (_) => path ?? databasePath,
  );

  Future<SuiteClient> open(String appId, {SuiteConfiguration? config}) =>
      SuiteClient.open(config ?? configuration(appId), transport: transport());

  group('identity and configuration', () {
    test('validates stable identifiers and JSON metadata', () {
      expect(SuiteId('publisher.suite').value, 'publisher.suite');
      expect(() => SuiteAppId('../escape'), throwsA(isA<SuiteException>()));
      expect(
        () => SuiteConfiguration(
          suiteId: SuiteId('publisher.suite'),
          appId: SuiteAppId('publisher.app'),
          appName: 'App',
          appVersion: '1',
          metadata: {'invalid': Object()},
        ),
        throwsA(isA<SuiteException>()),
      );
    });

    test('safe factories and deployment manifests reject accidental apps', () {
      final owner = SuiteAppId('example.publisher.owner');
      final manifest = SuiteDeploymentManifest(
        schemaOwnerAppId: owner,
        expectedApps: [
          SuiteExpectedApp(
            appId: owner,
            protocol: const SuiteProtocolRange(minimum: 1, maximum: 1),
          ),
        ],
      );
      final apple = SuiteConfiguration.appleAppGroup(
        suiteId: SuiteId('example.publisher.shared'),
        appId: owner,
        appName: 'Owner',
        appVersion: '1',
        appGroup: 'group.example.publisher.shared',
        deployment: manifest,
      );
      expect(apple.appleAppGroup, 'group.example.publisher.shared');
      expect(apple.deployment!.schemaOwnerAppId, owner);
      final android = SuiteConfiguration.androidClient(
        suiteId: SuiteId('example.publisher.shared'),
        appId: owner,
        appName: 'Owner',
        appVersion: '1',
        authority: 'example.publisher.shared.sqlite_loom_suite',
        deployment: manifest,
      );
      expect(android.role, SuiteRole.client);
      expect(android.transport, SuiteTransportKind.androidBroker);
      expect(
        () => SuiteDeploymentManifest(
          schemaOwnerAppId: owner,
          expectedApps: [
            SuiteExpectedApp(
              appId: owner,
              protocol: const SuiteProtocolRange(minimum: 1, maximum: 1),
            ),
            SuiteExpectedApp(
              appId: owner,
              protocol: const SuiteProtocolRange(minimum: 1, maximum: 1),
            ),
          ],
        ),
        throwsA(isA<SuiteException>()),
      );
      expect(
        () => SuiteConfiguration.desktop(
          suiteId: SuiteId('example.publisher.shared'),
          appId: SuiteAppId('example.publisher.unexpected'),
          appName: 'Unexpected',
          appVersion: '1',
          databasePath: databasePath,
          deployment: manifest,
        ),
        throwsA(isA<SuiteException>()),
      );
      expect(
        () => SuiteClient.open(
          SuiteConfiguration(
            suiteId: SuiteId('example.publisher.shared'),
            appId: SuiteAppId('example.publisher.client'),
            appName: 'Client',
            appVersion: '1',
          ),
          transport: transport(),
        ),
        throwsA(isA<SuiteException>()),
      );
    });

    test('preflight rejects synchronized database paths', () async {
      final report = await SuitePreflight.check(
        configuration('example.publisher.app_a'),
        resolvedDatabasePath: p.join(
          temporary.path,
          'Dropbox',
          'suite.sqlite3',
        ),
      );
      expect(report.isSafe, isFalse);
      expect(report.throwIfUnsafe, throwsA(isA<SuiteException>()));
    });

    test('returns explicit compatibility outcomes', () async {
      final client = await open('example.publisher.app_a');
      addTearDown(client.close);
      expect(client.compatibility.isCompatible, isTrue);

      final tooOld = await SuiteClient.open(
        configuration(
          'example.publisher.old',
          protocol: const SuiteProtocolRange(minimum: 2, maximum: 3),
        ),
        transport: transport(p.join(temporary.path, 'newer.sqlite3')),
      );
      addTearDown(tooOld.close);
      expect(
        tooOld.compatibility.status,
        SuiteCompatibilityStatus.clientTooNew,
      );
    });
  });

  group('shared values', () {
    test('reads, lists, updates, deletes, and expires JSON values', () async {
      final client = await open('example.publisher.app_a');
      addTearDown(client.close);
      final first = await client.values.write('settings', 'theme', {
        'name': 'dark',
      });
      expect(first.applied, isTrue);
      expect(first.value!.revision, greaterThan(0));
      expect((await client.values.read('settings', 'theme'))!.value, {
        'name': 'dark',
      });
      expect(await client.values.list('settings'), hasLength(1));
      expect(
        await client.values.delete(
          'settings',
          'theme',
          ifRevision: first.value!.revision + 1,
        ),
        isFalse,
      );
      expect(
        await client.values.delete(
          'settings',
          'theme',
          ifRevision: first.value!.revision,
        ),
        isTrue,
      );
      await client.values.write(
        'settings',
        'expired',
        true,
        expiresAt: DateTime.now().toUtc().subtract(const Duration(seconds: 1)),
      );
      expect(await client.values.read('settings', 'expired'), isNull);
    });

    test('compare-and-set has exactly one winner under contention', () async {
      final client = await open('example.publisher.app_a');
      addTearDown(client.close);
      final initial = await client.values.write('counter', 'value', 0);
      final attempts = await Future.wait(
        List.generate(
          24,
          (index) => client.values.write(
            'counter',
            'value',
            index + 1,
            ifRevision: initial.value!.revision,
          ),
        ),
      );
      expect(attempts.where((result) => result.applied), hasLength(1));
    });

    test('enforces per-value and namespace byte limits', () async {
      final client = await open(
        'example.publisher.app_a',
        config: configuration(
          'example.publisher.app_a',
          maxValueBytes: 16,
          maxNamespaceBytes: 24,
        ),
      );
      addTearDown(client.close);
      await client.values.write('limited', 'one', '1234567890');
      expect(
        () => client.values.write('limited', 'two', 'abcdefghijk'),
        throwsA(
          isA<SuiteException>().having(
            (error) => error.code,
            'code',
            SuiteFailureCode.payloadTooLarge,
          ),
        ),
      );
      expect(
        () =>
            client.values.write('limited', 'huge', List.filled(32, 'x').join()),
        throwsA(isA<SuiteException>()),
      );
    });

    test('watches changes committed through the suite', () async {
      final client = await open('example.publisher.app_a');
      addTearDown(client.close);
      final values = client.values.watch('watch', 'key').take(2).toList();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await client.values.write('watch', 'key', 1);
      final emitted = await values.timeout(const Duration(seconds: 2));
      expect(emitted.first, isNull);
      expect(emitted.last!.value, 1);
    });
  });

  group('durable events', () {
    test(
      'orders, targets, deduplicates, acknowledges, and cleans up',
      () async {
        final client = await open('example.publisher.app_a');
        addTearDown(client.close);
        final appA = SuiteAppId('example.publisher.app_a');
        final appB = SuiteAppId('example.publisher.app_b');
        final first = await client.events.publish(
          type: 'document.changed',
          payload: {'id': 1},
          deduplicationKey: 'document-1-v1',
        );
        final duplicate = await client.events.publish(
          type: 'document.changed',
          payload: {'id': 999},
          deduplicationKey: 'document-1-v1',
        );
        final targeted = await client.events.publish(
          type: 'app.only',
          payload: null,
          target: SuiteEventTarget.app(appB),
        );
        expect(duplicate.id, first.id);
        expect(targeted.sequence, greaterThan(first.sequence));
        expect(await client.events.read(appId: appA), hasLength(1));
        expect(await client.events.read(appId: appB), hasLength(2));
        await client.events.acknowledge(appA, first.sequence);
        expect(await client.events.read(appId: appA), isEmpty);
        expect(
          await client.events.read(appId: appA, includeAcknowledged: true),
          hasLength(1),
        );
        await client.events.publish(
          type: 'expired',
          payload: null,
          timeToLive: const Duration(milliseconds: 1),
        );
        await Future<void>.delayed(const Duration(milliseconds: 5));
        expect(
          await client.events.cleanup(retainAcknowledgedFor: Duration.zero),
          greaterThan(0),
        );
      },
    );

    test('publishes concurrently with a unique monotonic sequence', () async {
      final client = await open('example.publisher.app_a');
      addTearDown(client.close);
      final events = await Future.wait(
        List.generate(
          40,
          (index) => client.events.publish(type: 'batch', payload: index),
        ),
      );
      final sequences = events.map((event) => event.sequence).toSet();
      expect(sequences, hasLength(40));
      final ordered = await client.events.read(
        appId: SuiteAppId('example.publisher.app_a'),
      );
      expect(
        ordered.map((event) => event.sequence),
        orderedEquals(sequences.toList()..sort()),
      );
    });

    test(
      'subscription resumes from a cursor with at-least-once semantics',
      () async {
        final client = await open('example.publisher.app_a');
        addTearDown(client.close);
        final first = await client.events.publish(type: 'one', payload: 1);
        final subscription = client.events.subscribe(
          appId: SuiteAppId('example.publisher.app_a'),
          after: first.sequence,
          pollingInterval: const Duration(milliseconds: 10),
        );
        addTearDown(subscription.close);
        final next = subscription.events.first;
        final published = await client.events.publish(type: 'two', payload: 2);
        expect(
          (await next.timeout(const Duration(seconds: 2))).id,
          published.id,
        );
      },
    );
  });

  group('registry and leases', () {
    test(
      'registry records voluntary presence and removes stale rows',
      () async {
        final client = await open('example.publisher.app_a');
        addTearDown(client.close);
        final registrations = await client.apps.list();
        expect(registrations.single.appId.value, 'example.publisher.app_a');
        expect(
          await client.apps.list(seenWithin: const Duration(minutes: 1)),
          hasLength(1),
        );
        expect(await client.apps.removeStale(const Duration(days: 1)), 0);
      },
    );

    test(
      'lease acquisition, contention, renewal, release, and expiry',
      () async {
        final client = await open('example.publisher.app_a');
        addTearDown(client.close);
        final first = await client.leases.acquire(
          'maintenance',
          'worker-a',
          const Duration(milliseconds: 50),
        );
        expect(first, isNotNull);
        expect(
          await client.leases.acquire(
            'maintenance',
            'worker-b',
            const Duration(seconds: 1),
          ),
          isNull,
        );
        final renewed = await client.leases.renew(
          first!,
          const Duration(seconds: 1),
        );
        expect(renewed.expiresAt.isAfter(first.expiresAt), isTrue);
        expect(await client.leases.release(renewed), isTrue);
        final expiring = await client.leases.acquire(
          'cleanup',
          'worker-a',
          const Duration(milliseconds: 1),
        );
        expect(expiring, isNotNull);
        await Future<void>.delayed(const Duration(milliseconds: 5));
        expect(
          await client.leases.acquire(
            'cleanup',
            'worker-b',
            const Duration(seconds: 1),
          ),
          isNotNull,
        );
      },
    );
  });

  group('lifecycle, migration, and multi-connection behavior', () {
    test('one lifecycle shares concurrent initialization work', () async {
      final database = SuiteDatabase(
        configuration('example.publisher.app_a'),
        databaseFactoryFfi,
        () => databasePath,
      );
      addTearDown(database.close);
      final opened = await Future.wait(
        List.generate(12, (_) => database.open()),
      );
      expect(opened.every((loom) => identical(loom, opened.first)), isTrue);
    });

    test(
      'concurrent opens share initialization and close is idempotent',
      () async {
        final config = configuration('example.publisher.app_a');
        final direct = transport();
        final clients = await Future.wait(
          List.generate(4, (_) => SuiteClient.open(config, transport: direct)),
        );
        await Future.wait(clients.map((client) => client.close()));
        await Future.wait(clients.map((client) => client.close()));
        expect(() => clients.first.loom, throwsA(isA<SuiteException>()));
      },
    );

    test('migrates a historical schema version 1 database', () async {
      final raw = await databaseFactoryFfi.openDatabase(databasePath);
      await suiteProject.migrate(raw, through: 1);
      await raw.close();
      final client = await open('example.publisher.app_a');
      addTearDown(client.close);
      final indexes = await client.loom.rawRead(
        "SELECT name FROM sqlite_master WHERE type = 'index' AND name = 'suite_apps_last_seen'",
      );
      expect(indexes, hasLength(1));
    });

    test(
      'refuses to adopt an application database without explicit opt-in',
      () async {
        final raw = await databaseFactoryFfi.openDatabase(databasePath);
        await raw.execute(
          'CREATE TABLE private_records (id INTEGER PRIMARY KEY)',
        );
        await raw.close();
        expect(
          () => open('example.publisher.app_a'),
          throwsA(
            isA<SuiteException>().having(
              (error) => error.code,
              'code',
              SuiteFailureCode.invalidConfiguration,
            ),
          ),
        );
        final adoptedPath = p.join(temporary.path, 'adopted.sqlite3');
        final adoptedRaw = await databaseFactoryFfi.openDatabase(adoptedPath);
        await adoptedRaw.execute(
          'CREATE TABLE private_records (id INTEGER PRIMARY KEY)',
        );
        await adoptedRaw.close();
        final optedIn = SuiteConfiguration(
          suiteId: SuiteId('example.publisher.shared'),
          appId: SuiteAppId('example.publisher.app_a'),
          appName: 'App A',
          appVersion: '1',
          role: SuiteRole.host,
          allowExistingDatabase: true,
        );
        final client = await SuiteClient.open(
          optedIn,
          transport: transport(adoptedPath),
        );
        addTearDown(client.close);
        expect(
          await client.loom.rawRead(
            "SELECT name FROM sqlite_master WHERE name = 'private_records'",
          ),
          hasLength(1),
        );
      },
    );

    test(
      'persists schema ownership and rejects conflicting manifests',
      () async {
        final appA = SuiteAppId('example.publisher.app_a');
        final appB = SuiteAppId('example.publisher.app_b');
        SuiteDeploymentManifest manifest(SuiteAppId owner) =>
            SuiteDeploymentManifest(
              schemaOwnerAppId: owner,
              expectedApps: [
                SuiteExpectedApp(
                  appId: appA,
                  protocol: const SuiteProtocolRange(minimum: 1, maximum: 1),
                ),
                SuiteExpectedApp(
                  appId: appB,
                  protocol: const SuiteProtocolRange(minimum: 1, maximum: 1),
                ),
              ],
            );
        SuiteConfiguration configured(SuiteAppId app, SuiteAppId owner) =>
            SuiteConfiguration(
              suiteId: SuiteId('example.publisher.shared'),
              appId: app,
              appName: app.value,
              appVersion: '1',
              role: SuiteRole.host,
              deployment: manifest(owner),
            );

        final first = await SuiteClient.open(
          configured(appA, appA),
          transport: transport(),
        );
        final metadata = await first.loom.rawRead(
          'SELECT installation_id, schema_owner_app_id FROM suite_metadata',
        );
        expect(metadata.single['installation_id'], isNotEmpty);
        expect(metadata.single['schema_owner_app_id'], appA.value);
        await first.close();
        expect(
          () =>
              SuiteClient.open(configured(appB, appB), transport: transport()),
          throwsA(isA<SuiteException>()),
        );
      },
    );

    test('rejects a newer schema before migration-dependent access', () async {
      final client = await open('example.publisher.app_a');
      await client.close();
      final raw = await databaseFactoryFfi.openDatabase(databasePath);
      await raw.update('suite_metadata', {'schema_version': 999});
      await raw.close();
      expect(
        () => open('example.publisher.app_a'),
        throwsA(
          isA<SuiteException>().having(
            (error) => error.code,
            'code',
            SuiteFailureCode.incompatible,
          ),
        ),
      );
    });

    test('durable state recovers after every process closes', () async {
      final first = await open('example.publisher.app_a');
      final event = await first.events.publish(
        type: 'before.restart',
        payload: 7,
      );
      await first.values.write('restart', 'value', 7);
      await first.close();

      final restarted = await open('example.publisher.app_a');
      addTearDown(restarted.close);
      expect((await restarted.values.read('restart', 'value'))!.value, 7);
      expect(
        (await restarted.events.read(
          appId: SuiteAppId('example.publisher.app_a'),
        )).single.id,
        event.id,
      );
    });

    test('two SQLite connections observe durable changes', () async {
      final first = await open('example.publisher.app_a');
      final second = await open('example.publisher.app_b');
      addTearDown(first.close);
      addTearDown(second.close);
      await first.values.write('shared', 'answer', 42);
      expect((await second.values.read('shared', 'answer'))!.value, 42);
      final event = await second.events.publish(type: 'reply', payload: true);
      expect(
        (await first.events.read(appId: SuiteAppId('example.publisher.app_a')))
            .single
            .id,
        event.id,
      );
    });

    test(
      'diagnostics are healthy and observers redact bound payloads',
      () async {
        final observations = <DbObservation>[];
        final client = await SuiteClient.open(
          configuration('example.publisher.app_a'),
          transport: transport(),
          observer: observations.add,
        );
        addTearDown(client.close);
        await client.values.write('private', 'key', 'DO_NOT_LOG_THIS_VALUE');
        final diagnostics = await client.diagnostics();
        expect(diagnostics.databaseHealthy, isTrue);
        expect(
          observations.map((item) => item.sql).join(),
          isNot(contains('DO_NOT_LOG_THIS_VALUE')),
        );
      },
    );

    test('rejects unsafe or unavailable paths with typed failures', () async {
      expect(
        () => SuiteClient.open(
          configuration('example.publisher.app_a'),
          transport: transport('relative.sqlite3'),
        ),
        throwsA(
          isA<SuiteException>().having(
            (error) => error.code,
            'code',
            SuiteFailureCode.invalidConfiguration,
          ),
        ),
      );
    });
  });
}
