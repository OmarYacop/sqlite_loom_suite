import 'dart:async';
import 'dart:convert';

import 'package:sqflite_common/sqlite_api.dart';
import 'package:sqlite_loom/sqlite_loom.dart';

import 'database.dart';
import 'failures.dart';
import 'models.dart';

void _validateSegment(String value, String label) {
  if (value.trim().isEmpty || value.length > 200 || value.contains('\u0000')) {
    throw SuiteException(
      SuiteFailureCode.invalidConfiguration,
      '$label must be 1-200 non-NUL characters',
    );
  }
}

int _bytes(String encoded) => utf8.encode(encoded).length;
DateTime _date(Object? value) => DateTime.parse(value! as String).toUtc();
DateTime? _optionalDate(Object? value) => value == null ? null : _date(value);

/// Namespaced JSON shared values with revisions, CAS, expiration, and watches.
abstract interface class SuiteValueStore {
  Future<SuiteValue?> read(String namespace, String key);
  Future<List<SuiteValue>> list(String namespace);
  Future<SuiteValueWriteResult> write(
    String namespace,
    String key,
    Object? value, {
    int? ifRevision,
    DateTime? expiresAt,
  });
  Future<bool> delete(String namespace, String key, {int? ifRevision});
  Stream<SuiteValue?> watch(String namespace, String key);
}

final class DirectSuiteValueStore implements SuiteValueStore {
  DirectSuiteValueStore.attach(this._database);
  final SuiteDatabase _database;

  @override
  Future<SuiteValue?> read(String namespace, String key) async {
    _validateSegment(namespace, 'Namespace');
    _validateSegment(key, 'Key');
    await _database.open();
    final rows = await _database.loom.database.query(
      'suite_values',
      where: 'namespace = ? AND value_key = ? AND (expires_at IS NULL OR expires_at > ?)',
      whereArgs: [namespace, key, DateTime.now().toUtc().toIso8601String()],
      limit: 1,
    );
    return rows.isEmpty ? null : _decodeValue(rows.single);
  }

  @override
  Future<List<SuiteValue>> list(String namespace) async {
    _validateSegment(namespace, 'Namespace');
    await _database.open();
    final rows = await _database.loom.database.query(
      'suite_values',
      where: 'namespace = ? AND (expires_at IS NULL OR expires_at > ?)',
      whereArgs: [namespace, DateTime.now().toUtc().toIso8601String()],
      orderBy: 'value_key ASC',
    );
    return rows.map(_decodeValue).toList(growable: false);
  }

  @override
  Future<SuiteValueWriteResult> write(
    String namespace,
    String key,
    Object? value, {
    int? ifRevision,
    DateTime? expiresAt,
  }) async {
    _validateSegment(namespace, 'Namespace');
    _validateSegment(key, 'Key');
    final encoded = encodeSuiteJson(value);
    final byteSize = _bytes(encoded);
    final config = _database.configuration;
    if (byteSize > config.maxValueBytes) {
      throw SuiteException(
        SuiteFailureCode.payloadTooLarge,
        'Value exceeds the configured per-value limit',
      );
    }
    await _database.open();
    SuiteValueWriteResult result = const SuiteValueWriteResult(applied: false);
    await _database.loom.database.transaction((txn) async {
      final existing = await txn.query(
        'suite_values',
        where: 'namespace = ? AND value_key = ?',
        whereArgs: [namespace, key],
        limit: 1,
      );
      final currentRevision = existing.isEmpty
          ? null
          : existing.single['revision'] as int;
      if (ifRevision != null && currentRevision != ifRevision) return;
      final totals = await txn.rawQuery(
        'SELECT COALESCE(SUM(byte_size), 0) AS total FROM suite_values WHERE namespace = ?',
        [namespace],
      );
      final currentSize = existing.isEmpty
          ? 0
          : existing.single['byte_size'] as int;
      final projected =
          (totals.single['total'] as int) - currentSize + byteSize;
      if (projected > config.maxNamespaceBytes) {
        throw SuiteException(
          SuiteFailureCode.payloadTooLarge,
          'Namespace exceeds its configured size limit',
        );
      }
      final revision = await _database.nextRevision(txn);
      final now = DateTime.now().toUtc();
      final row = {
        'namespace': namespace,
        'value_key': key,
        'value_json': encoded,
        'byte_size': byteSize,
        'revision': revision,
        'updated_at': now.toIso8601String(),
        'expires_at': expiresAt?.toUtc().toIso8601String(),
      };
      await txn.insert(
        'suite_values',
        row,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      result = SuiteValueWriteResult(applied: true, value: _decodeValue(row));
    });
    if (result.applied) _database.loom.invalidate(valuesInvalidation);
    return result;
  }

  @override
  Future<bool> delete(String namespace, String key, {int? ifRevision}) async {
    _validateSegment(namespace, 'Namespace');
    _validateSegment(key, 'Key');
    await _database.open();
    var deleted = 0;
    await _database.loom.database.transaction((txn) async {
      final where = StringBuffer('namespace = ? AND value_key = ?');
      final arguments = <Object?>[namespace, key];
      if (ifRevision != null) {
        where.write(' AND revision = ?');
        arguments.add(ifRevision);
      }
      deleted = await txn.delete(
        'suite_values',
        where: where.toString(),
        whereArgs: arguments,
      );
      if (deleted > 0) await _database.nextRevision(txn);
    });
    if (deleted > 0) _database.loom.invalidate(valuesInvalidation);
    return deleted > 0;
  }

  @override
  Stream<SuiteValue?> watch(String namespace, String key) async* {
    await _database.open();
    await for (final rows in _database.loom.watchRaw(
      'SELECT * FROM suite_values WHERE namespace = ? AND value_key = ? '
      'AND (expires_at IS NULL OR expires_at > ?)',
      arguments: [namespace, key, DateTime.now().toUtc().toIso8601String()],
      dependsOn: {const DbTableId('suite_values')},
    )) {
      yield rows.isEmpty ? null : _decodeValue(rows.single);
    }
  }

  SuiteValue _decodeValue(Map<String, Object?> row) => SuiteValue(
    namespace: row['namespace']! as String,
    key: row['value_key']! as String,
    value: jsonDecode(row['value_json']! as String),
    revision: row['revision']! as int,
    updatedAt: _date(row['updated_at']),
    expiresAt: _optionalDate(row['expires_at']),
  );
}

/// Durable at-least-once event journal.
abstract interface class SuiteEventJournal {
  Future<SuiteEvent> publish({
    required String type,
    required Object? payload,
    SuiteEventTarget target = const SuiteEventTarget.broadcast(),
    String? deduplicationKey,
    Duration? timeToLive,
  });
  Future<List<SuiteEvent>> read({
    required SuiteAppId appId,
    int after = 0,
    int limit = 100,
    bool includeAcknowledged = false,
  });
  Future<void> acknowledge(SuiteAppId appId, int sequence);
  SuiteSubscription subscribe({
    required SuiteAppId appId,
    int after = 0,
    Duration? pollingInterval,
  });
  Future<int> cleanup({
    Duration retainAcknowledgedFor = const Duration(days: 7),
  });
}

final class DirectSuiteEventJournal implements SuiteEventJournal {
  DirectSuiteEventJournal.attach(this._database);
  final SuiteDatabase _database;

  @override
  Future<SuiteEvent> publish({
    required String type,
    required Object? payload,
    SuiteEventTarget target = const SuiteEventTarget.broadcast(),
    String? deduplicationKey,
    Duration? timeToLive,
  }) async {
    _validateSegment(type, 'Event type');
    if (deduplicationKey != null) {
      _validateSegment(deduplicationKey, 'Deduplication key');
    }
    final encoded = encodeSuiteJson(payload);
    if (_bytes(encoded) > _database.configuration.maxEventBytes) {
      throw const SuiteException(
        SuiteFailureCode.payloadTooLarge,
        'Event exceeds the configured payload limit',
      );
    }
    if (timeToLive != null && timeToLive <= Duration.zero) {
      throw const SuiteException(
        SuiteFailureCode.invalidConfiguration,
        'Event TTL must be positive',
      );
    }
    await _database.open();
    late SuiteEvent event;
    await _database.loom.database.transaction((txn) async {
      if (deduplicationKey != null) {
        final prior = await txn.query(
          'suite_events',
          where: 'deduplication_key = ?',
          whereArgs: [deduplicationKey],
          limit: 1,
        );
        if (prior.isNotEmpty) {
          event = await _decodeEvent(txn, prior.single);
          return;
        }
      }
      final now = DateTime.now().toUtc();
      final id = newSuiteToken();
      final sequence = await txn.insert('suite_events', {
        'event_id': id,
        'event_type': type,
        'payload_json': encoded,
        'byte_size': _bytes(encoded),
        'broadcast': target.isBroadcast ? 1 : 0,
        'created_at': now.toIso8601String(),
        'expires_at': timeToLive == null
            ? null
            : now.add(timeToLive).toIso8601String(),
        'deduplication_key': deduplicationKey,
      });
      for (final app in target.apps) {
        await txn.insert('suite_event_targets', {
          'event_sequence': sequence,
          'app_id': app.value,
        });
      }
      event = SuiteEvent(
        id: id,
        sequence: sequence,
        type: type,
        payload: payload,
        target: target,
        createdAt: now,
        expiresAt: timeToLive == null ? null : now.add(timeToLive),
        deduplicationKey: deduplicationKey,
      );
    });
    _database.loom.invalidate(eventsInvalidation);
    return event;
  }

  @override
  Future<List<SuiteEvent>> read({
    required SuiteAppId appId,
    int after = 0,
    int limit = 100,
    bool includeAcknowledged = false,
  }) async {
    if (after < 0 || limit <= 0 || limit > 1000) {
      throw const SuiteException(
        SuiteFailureCode.invalidConfiguration,
        'Cursor must be non-negative and limit must be 1-1000',
      );
    }
    await _database.open();
    final db = _database.loom.database;
    final rows = await db.rawQuery(
      '''
SELECT DISTINCT e.* FROM suite_events e
LEFT JOIN suite_event_targets t ON t.event_sequence = e.sequence
LEFT JOIN suite_event_acks a ON a.event_sequence = e.sequence AND a.app_id = ?
WHERE e.sequence > ?
  AND (e.expires_at IS NULL OR e.expires_at > ?)
  AND (e.broadcast = 1 OR t.app_id = ?)
  AND (? = 1 OR a.event_sequence IS NULL)
ORDER BY e.sequence ASC LIMIT ?
''',
      [
        appId.value,
        after,
        DateTime.now().toUtc().toIso8601String(),
        appId.value,
        includeAcknowledged ? 1 : 0,
        limit,
      ],
    );
    final result = <SuiteEvent>[];
    for (final row in rows) {
      result.add(await _decodeEvent(db, row));
    }
    return result;
  }

  @override
  Future<void> acknowledge(SuiteAppId appId, int sequence) async {
    await _database.open();
    await _database.loom.database.insert('suite_event_acks', {
      'event_sequence': sequence,
      'app_id': appId.value,
      'acknowledged_at': DateTime.now().toUtc().toIso8601String(),
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
    _database.loom.invalidate(eventsInvalidation);
  }

  @override
  SuiteSubscription subscribe({
    required SuiteAppId appId,
    int after = 0,
    Duration? pollingInterval,
  }) => SuiteSubscription.polling(
    this,
    appId,
    after,
    pollingInterval ?? _database.configuration.pollInterval,
  );

  @override
  Future<int> cleanup({
    Duration retainAcknowledgedFor = const Duration(days: 7),
  }) async {
    await _database.open();
    final now = DateTime.now().toUtc();
    final acknowledgedBefore = now
        .subtract(retainAcknowledgedFor)
        .toIso8601String();
    final count = await _database.loom.database.rawDelete(
      '''
DELETE FROM suite_events
WHERE (expires_at IS NOT NULL AND expires_at <= ?)
   OR (created_at <= ? AND EXISTS (
     SELECT 1 FROM suite_event_acks a WHERE a.event_sequence = suite_events.sequence
   ))
''',
      [now.toIso8601String(), acknowledgedBefore],
    );
    if (count > 0) _database.loom.invalidate(eventsInvalidation);
    return count;
  }

  Future<SuiteEvent> _decodeEvent(
    DatabaseExecutor db,
    Map<String, Object?> row,
  ) async {
    final sequence = row['sequence']! as int;
    final targetRows = await db.query(
      'suite_event_targets',
      columns: ['app_id'],
      where: 'event_sequence = ?',
      whereArgs: [sequence],
      orderBy: 'app_id ASC',
    );
    final target = (row['broadcast'] as int) == 1
        ? const SuiteEventTarget.broadcast()
        : SuiteEventTarget.apps(
            targetRows.map((target) => SuiteAppId(target['app_id']! as String)),
          );
    return SuiteEvent(
      id: row['event_id']! as String,
      sequence: sequence,
      type: row['event_type']! as String,
      payload: jsonDecode(row['payload_json']! as String),
      target: target,
      createdAt: _date(row['created_at']),
      expiresAt: _optionalDate(row['expires_at']),
      deduplicationKey: row['deduplication_key'] as String?,
    );
  }
}

/// Polling-backed durable event stream. Native signals are only wake hints.
class SuiteSubscription {
  SuiteSubscription.polling(
    this._journal,
    this._appId,
    this._cursor,
    this._interval,
  ) {
    _controller = StreamController<SuiteEvent>(
      onListen: _start,
      onCancel: close,
    );
  }
  final SuiteEventJournal _journal;
  final SuiteAppId _appId;
  final Duration _interval;
  int _cursor;
  late final StreamController<SuiteEvent> _controller;
  Timer? _timer;
  bool _reading = false;
  bool _closed = false;
  Stream<SuiteEvent> get events => _controller.stream;
  int get cursor => _cursor;

  void _start() {
    unawaited(_poll());
    _timer = Timer.periodic(_interval, (_) => unawaited(_poll()));
  }

  Future<void> _poll() async {
    if (_reading || _closed) return;
    _reading = true;
    try {
      final events = await _journal.read(appId: _appId, after: _cursor);
      for (final event in events) {
        if (_closed) break;
        _cursor = event.sequence;
        _controller.add(event);
      }
    } on Object catch (error, stack) {
      if (!_closed) _controller.addError(error, stack);
    } finally {
      _reading = false;
    }
  }

  Future<void> acknowledge(SuiteEvent event) =>
      _journal.acknowledge(_appId, event.sequence);

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _timer?.cancel();
    await _controller.close();
  }
}

/// Voluntary registry of applications that have actually run.
abstract interface class SuiteAppRegistry {
  Future<SuiteAppRegistration> register();
  Future<List<SuiteAppRegistration>> list({Duration? seenWithin});
  Future<int> removeStale(Duration age);
}

final class DirectSuiteAppRegistry implements SuiteAppRegistry {
  DirectSuiteAppRegistry.attach(this._database);
  final SuiteDatabase _database;

  @override
  Future<SuiteAppRegistration> register() async {
    await _database.open();
    final config = _database.configuration;
    final now = DateTime.now().toUtc();
    final row = {
      'app_id': config.appId.value,
      'name': config.appName,
      'version': config.appVersion,
      'protocol_min': config.protocol.minimum,
      'protocol_max': config.protocol.maximum,
      'capabilities_json': jsonEncode(
        config.capabilities.values.toList()..sort(),
      ),
      'metadata_json': encodeSuiteJson(config.metadata),
      'last_seen_at': now.toIso8601String(),
    };
    await _database.loom.database.insert(
      'suite_apps',
      row,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    _database.loom.invalidate(appsInvalidation);
    return _decodeRegistration(row);
  }

  @override
  Future<List<SuiteAppRegistration>> list({Duration? seenWithin}) async {
    await _database.open();
    final where = seenWithin == null ? null : 'last_seen_at > ?';
    final args = seenWithin == null
        ? null
        : [DateTime.now().toUtc().subtract(seenWithin).toIso8601String()];
    final rows = await _database.loom.database.query(
      'suite_apps',
      where: where,
      whereArgs: args,
      orderBy: 'app_id ASC',
    );
    return rows.map(_decodeRegistration).toList(growable: false);
  }

  @override
  Future<int> removeStale(Duration age) async {
    if (age <= Duration.zero) {
      throw ArgumentError.value(age, 'age', 'Must be positive');
    }
    await _database.open();
    final count = await _database.loom.database.delete(
      'suite_apps',
      where: 'last_seen_at <= ?',
      whereArgs: [DateTime.now().toUtc().subtract(age).toIso8601String()],
    );
    if (count > 0) _database.loom.invalidate(appsInvalidation);
    return count;
  }

  SuiteAppRegistration _decodeRegistration(Map<String, Object?> row) =>
      SuiteAppRegistration(
        appId: SuiteAppId(row['app_id']! as String),
        name: row['name']! as String,
        version: row['version']! as String,
        protocol: SuiteProtocolRange(
          minimum: row['protocol_min']! as int,
          maximum: row['protocol_max']! as int,
        ),
        capabilities: SuiteCapabilities(
          (jsonDecode(row['capabilities_json']! as String) as List)
              .cast<String>(),
        ),
        lastSeenAt: _date(row['last_seen_at']),
        metadata: (jsonDecode(row['metadata_json']! as String) as Map)
            .cast<String, Object?>(),
      );
}

/// Atomic expiring leases for best-effort local coordination.
abstract interface class SuiteLeaseManager {
  Future<SuiteLease?> acquire(String name, String owner, Duration duration);
  Future<SuiteLease> renew(SuiteLease lease, Duration duration);
  Future<bool> release(SuiteLease lease);
}

final class DirectSuiteLeaseManager implements SuiteLeaseManager {
  DirectSuiteLeaseManager.attach(this._database);
  final SuiteDatabase _database;

  @override
  Future<SuiteLease?> acquire(
    String name,
    String owner,
    Duration duration,
  ) async {
    _validateSegment(name, 'Lease name');
    _validateSegment(owner, 'Lease owner');
    if (duration <= Duration.zero) {
      throw ArgumentError.value(duration, 'duration', 'Must be positive');
    }
    await _database.open();
    SuiteLease? lease;
    await _database.loom.database.transaction((txn) async {
      final now = DateTime.now().toUtc();
      await txn.delete(
        'suite_leases',
        where: 'lease_name = ? AND expires_at <= ?',
        whereArgs: [name, now.toIso8601String()],
      );
      final token = newSuiteToken();
      final expires = now.add(duration);
      final inserted = await txn.insert('suite_leases', {
        'lease_name': name,
        'owner': owner,
        'token': token,
        'expires_at': expires.toIso8601String(),
        'updated_at': now.toIso8601String(),
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
      if (inserted != 0) {
        lease = SuiteLease(
          name: name,
          owner: owner,
          token: token,
          expiresAt: expires,
        );
      }
    });
    if (lease != null) _database.loom.invalidate(leasesInvalidation);
    return lease;
  }

  @override
  Future<SuiteLease> renew(SuiteLease lease, Duration duration) async {
    if (duration <= Duration.zero) {
      throw ArgumentError.value(duration, 'duration', 'Must be positive');
    }
    await _database.open();
    final now = DateTime.now().toUtc();
    final expires = now.add(duration);
    final count = await _database.loom.database.update(
      'suite_leases',
      {
        'expires_at': expires.toIso8601String(),
        'updated_at': now.toIso8601String(),
      },
      where: 'lease_name = ? AND token = ? AND expires_at > ?',
      whereArgs: [lease.name, lease.token, now.toIso8601String()],
    );
    if (count == 0) {
      throw const SuiteException(
        SuiteFailureCode.leaseConflict,
        'Lease is missing or expired',
      );
    }
    _database.loom.invalidate(leasesInvalidation);
    return SuiteLease(
      name: lease.name,
      owner: lease.owner,
      token: lease.token,
      expiresAt: expires,
    );
  }

  @override
  Future<bool> release(SuiteLease lease) async {
    await _database.open();
    final count = await _database.loom.database.delete(
      'suite_leases',
      where: 'lease_name = ? AND token = ?',
      whereArgs: [lease.name, lease.token],
    );
    if (count > 0) _database.loom.invalidate(leasesInvalidation);
    return count > 0;
  }
}
