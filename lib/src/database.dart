import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:sqflite_common/sqlite_api.dart';
import 'package:sqlite_loom/sqlite_loom.dart';

import 'failures.dart';
import 'models.dart';

const int suiteSchemaVersion = 3;
const int suiteProtocolVersion = 1;

const _metadataTable = DbTableId('suite_metadata');
const _appsTable = DbTableId('suite_apps');
const _valuesTable = DbTableId('suite_values');
const _eventsTable = DbTableId('suite_events');
const _targetsTable = DbTableId('suite_event_targets');
const _acksTable = DbTableId('suite_event_acks');
const _leasesTable = DbTableId('suite_leases');
final _allTables = {
  _metadataTable,
  _appsTable,
  _valuesTable,
  _eventsTable,
  _targetsTable,
  _acksTable,
  _leasesTable,
};

Future<void> _migration1(DbMigrationContext db) async {
  await db.execute('''
CREATE TABLE suite_metadata (
  suite_id TEXT PRIMARY KEY NOT NULL,
  schema_version INTEGER NOT NULL,
  protocol_version INTEGER NOT NULL,
  revision INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL
)''');
  await db.execute('''
CREATE TABLE suite_apps (
  app_id TEXT PRIMARY KEY NOT NULL,
  name TEXT NOT NULL,
  version TEXT NOT NULL,
  protocol_min INTEGER NOT NULL,
  protocol_max INTEGER NOT NULL,
  capabilities_json TEXT NOT NULL,
  metadata_json TEXT NOT NULL,
  last_seen_at TEXT NOT NULL
)''');
  await db.execute('''
CREATE TABLE suite_values (
  namespace TEXT NOT NULL,
  value_key TEXT NOT NULL,
  value_json TEXT NOT NULL,
  byte_size INTEGER NOT NULL,
  revision INTEGER NOT NULL,
  updated_at TEXT NOT NULL,
  expires_at TEXT,
  PRIMARY KEY(namespace, value_key)
)''');
  await db.execute('''
CREATE TABLE suite_events (
  sequence INTEGER PRIMARY KEY AUTOINCREMENT,
  event_id TEXT UNIQUE NOT NULL,
  event_type TEXT NOT NULL,
  payload_json TEXT NOT NULL,
  byte_size INTEGER NOT NULL,
  broadcast INTEGER NOT NULL,
  created_at TEXT NOT NULL,
  expires_at TEXT,
  deduplication_key TEXT UNIQUE
)''');
  await db.execute('''
CREATE TABLE suite_event_targets (
  event_sequence INTEGER NOT NULL REFERENCES suite_events(sequence) ON DELETE CASCADE,
  app_id TEXT NOT NULL,
  PRIMARY KEY(event_sequence, app_id)
)''');
  await db.execute('''
CREATE TABLE suite_event_acks (
  event_sequence INTEGER NOT NULL REFERENCES suite_events(sequence) ON DELETE CASCADE,
  app_id TEXT NOT NULL,
  acknowledged_at TEXT NOT NULL,
  PRIMARY KEY(event_sequence, app_id)
)''');
  await db.execute('''
CREATE TABLE suite_leases (
  lease_name TEXT PRIMARY KEY NOT NULL,
  owner TEXT NOT NULL,
  token TEXT UNIQUE NOT NULL,
  expires_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
)''');
  await db.execute(
    'CREATE INDEX suite_values_expiry ON suite_values(expires_at)',
  );
  await db.execute(
    'CREATE INDEX suite_events_expiry ON suite_events(expires_at)',
  );
}

Future<void> _migration2(DbMigrationContext db) async {
  await db.execute(
    'CREATE INDEX suite_events_created_sequence ON suite_events(created_at, sequence)',
  );
  await db.execute(
    'CREATE INDEX suite_apps_last_seen ON suite_apps(last_seen_at)',
  );
}

Future<void> _migration3(DbMigrationContext db) async {
  await db.execute(
    'ALTER TABLE suite_metadata ADD COLUMN installation_id TEXT',
  );
  await db.execute(
    'ALTER TABLE suite_metadata ADD COLUMN schema_owner_app_id TEXT',
  );
}

final suiteProject = SqliteLoomProject([
  const CallbackDbMigration(
    version: 1,
    name: 'initial_suite_schema',
    checksum: 'sqlite-loom-suite-v1',
    up: _migration1,
  ),
  const CallbackDbMigration(
    version: 2,
    name: 'event_and_registry_indexes',
    checksum: 'sqlite-loom-suite-v2',
    up: _migration2,
  ),
  const CallbackDbMigration(
    version: 3,
    name: 'persistent_suite_identity',
    checksum: 'sqlite-loom-suite-v3',
    up: _migration3,
  ),
]);

/// Lifecycle owner for the package's SQLite Loom state.
final class SuiteDatabase {
  SuiteDatabase(
    this.configuration,
    this._factory,
    this._pathResolver, [
    this._observer,
  ]);

  final SuiteConfiguration configuration;
  final DatabaseFactory _factory;
  final FutureOr<String> Function() _pathResolver;
  final DbObserver? _observer;
  SqliteLoom? _loom;
  Future<SqliteLoom>? _opening;
  Future<void>? _closing;
  DbExternalChangeMonitor? _monitor;
  bool _closed = false;

  SqliteLoom get loom =>
      _loom ??
      (throw const SuiteException(
        SuiteFailureCode.closed,
        'Suite database is not open',
      ));

  Future<SqliteLoom> open() {
    if (_closed) {
      throw const SuiteException(
        SuiteFailureCode.closed,
        'Suite database has been closed',
      );
    }
    return _loom == null ? (_opening ??= _open()) : Future.value(_loom);
  }

  Future<SqliteLoom> _open() async {
    Database? raw;
    try {
      final path = await _pathResolver();
      if (path.trim().isEmpty) {
        throw const SuiteException(
          SuiteFailureCode.invalidConfiguration,
          'Database path resolver returned an empty path',
        );
      }
      raw = await _factory.openDatabase(path);
      await configureSqliteLoomConnection(
        raw,
        foreignKeys: true,
        writeAheadLogging: true,
        busyTimeout: configuration.busyTimeout,
      );
      await _preflight(raw);
      final initialized = await suiteProject.initialize(
        raw,
        foreignKeys: true,
        writeAheadLogging: true,
        busyTimeout: configuration.busyTimeout,
        observer: _redactingObserver,
        observerContext: {
          'suite': configuration.suiteId.value,
          'role': configuration.role.name,
        },
      );
      _loom = initialized;
      await _ensureMetadata();
      _monitor = await initialized.monitorExternalChanges(
        tables: _allTables,
        interval: configuration.pollInterval,
      );
      return initialized;
    } on SuiteException {
      if (raw?.isOpen ?? false) await raw!.close();
      rethrow;
    } on DatabaseException catch (error) {
      if (raw?.isOpen ?? false) await raw!.close();
      throw SuiteException(
        SuiteFailureCode.storageUnavailable,
        'Unable to initialize suite storage',
        cause: error,
      );
    } finally {
      _opening = null;
    }
  }

  void _redactingObserver(DbObservation observation) {
    _observer?.call(
      DbObservation(
        operation: observation.operation,
        duration: observation.duration,
        table: observation.table,
        resultCount: observation.resultCount,
        error: observation.error,
        sequence: observation.sequence,
        startedAt: observation.startedAt,
        isSlow: observation.isSlow,
        context: observation.context,
      ),
    );
  }

  Future<void> _preflight(Database db) async {
    final tables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'suite_metadata'",
    );
    if (tables.isEmpty) {
      final existing = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' "
        "AND name NOT LIKE 'sqlite_%' AND name != 'android_metadata'",
      );
      if (existing.isNotEmpty && !configuration.allowExistingDatabase) {
        throw const SuiteException(
          SuiteFailureCode.invalidConfiguration,
          'Refusing to adopt a database containing non-suite tables; use a dedicated suite database or explicitly set allowExistingDatabase',
        );
      }
      return;
    }
    final rows = await db.query('suite_metadata', limit: 1);
    if (rows.isEmpty) return;
    if (rows.first['suite_id'] != configuration.suiteId.value) {
      throw const SuiteException(
        SuiteFailureCode.invalidConfiguration,
        'Database belongs to a different suite',
      );
    }
    final schema = rows.first['schema_version'] as int;
    final protocol = rows.first['protocol_version'] as int;
    if (schema > suiteSchemaVersion ||
        !configuration.protocol.supports(protocol)) {
      throw SuiteException(
        SuiteFailureCode.incompatible,
        'Suite schema/protocol is newer than this application supports',
      );
    }
  }

  Future<void> _ensureMetadata() async {
    final db = loom.database;
    await db.transaction((txn) async {
      final rows = await txn.query('suite_metadata', limit: 1);
      final now = DateTime.now().toUtc().toIso8601String();
      if (rows.isEmpty) {
        await txn.insert('suite_metadata', {
          'suite_id': configuration.suiteId.value,
          'schema_version': suiteSchemaVersion,
          'protocol_version': suiteProtocolVersion,
          'revision': 0,
          'created_at': now,
          'installation_id': newSuiteToken(),
          'schema_owner_app_id':
              configuration.deployment?.schemaOwnerAppId.value,
        });
      } else if (rows.first['suite_id'] != configuration.suiteId.value) {
        throw const SuiteException(
          SuiteFailureCode.invalidConfiguration,
          'Database belongs to a different suite',
        );
      } else {
        final configuredOwner =
            configuration.deployment?.schemaOwnerAppId.value;
        final storedOwner = rows.first['schema_owner_app_id'] as String?;
        if (configuredOwner != null &&
            storedOwner != null &&
            configuredOwner != storedOwner) {
          throw const SuiteException(
            SuiteFailureCode.invalidConfiguration,
            'Deployment manifest conflicts with the stored schema owner',
          );
        }
        await txn.update('suite_metadata', {
          'schema_version': suiteSchemaVersion,
          'protocol_version': suiteProtocolVersion,
          if (rows.first['installation_id'] == null)
            'installation_id': newSuiteToken(),
          if (storedOwner == null && configuredOwner != null)
            'schema_owner_app_id': configuredOwner,
        });
      }
    });
    loom.invalidate({_metadataTable});
  }

  Future<int> nextRevision(Transaction txn) async {
    await txn.rawUpdate(
      'UPDATE suite_metadata SET revision = revision + 1 WHERE suite_id = ?',
      [configuration.suiteId.value],
    );
    final rows = await txn.query(
      'suite_metadata',
      columns: ['revision'],
      where: 'suite_id = ?',
      whereArgs: [configuration.suiteId.value],
    );
    return rows.single['revision'] as int;
  }

  Future<void> close() => _closing ??= _close();
  Future<void> _close() async {
    if (_closed) return;
    _closed = true;
    await _monitor?.close();
    _monitor = null;
    final opening = _opening;
    if (opening != null) {
      try {
        await opening;
      } on Object {
        return;
      }
    }
    final current = _loom;
    _loom = null;
    await current?.close();
  }
}

String newSuiteToken() {
  final random = Random.secure();
  final bytes = List<int>.generate(24, (_) => random.nextInt(256));
  return base64Url.encode(bytes).replaceAll('=', '');
}

Set<DbTableId> get valuesInvalidation => {_valuesTable, _metadataTable};
Set<DbTableId> get eventsInvalidation => {
  _eventsTable,
  _targetsTable,
  _acksTable,
};
Set<DbTableId> get appsInvalidation => {_appsTable};
Set<DbTableId> get leasesInvalidation => {_leasesTable};
