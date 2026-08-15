import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:sqlite_loom/sqlite_loom.dart';

import '../sqlite_loom_suite_platform_interface.dart';
import 'client.dart';
import 'failures.dart';
import 'models.dart';
import 'services.dart';

/// Android client transport backed by a signature-protected ContentProvider.
final class AndroidBrokerTransport implements SuiteTransport {
  /// Creates a broker transport using an injectable platform channel adapter.
  AndroidBrokerTransport({SqliteLoomSuitePlatform? platform})
    : _platform = platform ?? SqliteLoomSuitePlatform.instance;
  final SqliteLoomSuitePlatform _platform;

  @override
  /// Identifies this transport as Android broker IPC.
  SuiteTransportKind get kind => SuiteTransportKind.androidBroker;
  @override
  /// Broker callers always act as clients of the host application.
  SuiteRole get role => SuiteRole.client;

  @override
  /// Opens a signature-protected provider session and negotiates compatibility.
  Future<SuiteTransportSession> open(
    SuiteConfiguration configuration, {
    DbObserver? observer,
  }) async {
    if (!Platform.isAndroid) {
      throw const SuiteException(
        SuiteFailureCode.unsupportedPlatform,
        'Android broker transport is only available on Android',
      );
    }
    if (configuration.role != SuiteRole.client) {
      throw const SuiteException(
        SuiteFailureCode.invalidConfiguration,
        'Android broker transport requires SuiteRole.client',
      );
    }
    final authority = configuration.androidAuthority;
    if (authority == null || authority.trim().isEmpty) {
      throw const SuiteException(
        SuiteFailureCode.invalidConfiguration,
        'Android provider authority is required',
      );
    }
    final inspection = await _inspectBroker(authority);
    if (inspection['found'] != true) {
      throw const SuiteException(
        SuiteFailureCode.hostUnavailable,
        'No ContentProvider is registered for the configured authority',
      );
    }
    if (inspection['exported'] != true ||
        inspection['signatureProtected'] != true ||
        inspection['grantUriPermissions'] == true ||
        inspection['readPermission'] != inspection['writePermission']) {
      throw const SuiteException(
        SuiteFailureCode.unauthorized,
        'The suite provider must be exported, use one signature permission for reads and writes, and disable URI grants',
      );
    }
    final bridge = _AndroidBridge(_platform, authority, configuration.suiteId);
    final handshake = await bridge.call('handshake', {
      'protocolMin': configuration.protocol.minimum,
      'protocolMax': configuration.protocol.maximum,
      'appId': configuration.appId.value,
    });
    if (handshake['compatible'] != true) {
      throw const SuiteException(
        SuiteFailureCode.incompatible,
        'Host protocol is outside the client supported range',
      );
    }
    return _AndroidBrokerSession(configuration, bridge);
  }

  Future<Map<String, Object?>> _inspectBroker(String authority) async {
    try {
      return await _platform.inspectAndroidBroker(authority);
    } on PlatformException catch (error) {
      throw SuiteException(
        SuiteFailureCode.hostUnavailable,
        error.message ?? 'Unable to inspect the Android suite provider',
      );
    }
  }

  @override
  /// Provider notifications are emitted by the host after broker mutations.
  Future<void> notifyChange(SuiteId suiteId) async {}
}

final class _AndroidBridge {
  const _AndroidBridge(this.platform, this.authority, this.suiteId);
  final SqliteLoomSuitePlatform platform;
  final String authority;
  final SuiteId suiteId;

  Future<Map<String, Object?>> call(
    String method,
    Map<String, Object?> arguments,
  ) async {
    try {
      return await platform.brokerCall(authority, method, {
        'suiteId': suiteId.value,
        ...arguments,
      });
    } on PlatformException catch (error) {
      final code = switch (error.code) {
        'unauthorized' => SuiteFailureCode.unauthorized,
        'incompatible' => SuiteFailureCode.incompatible,
        'busy' => SuiteFailureCode.busy,
        'payload_too_large' => SuiteFailureCode.payloadTooLarge,
        'invalid_configuration' => SuiteFailureCode.invalidConfiguration,
        _ => SuiteFailureCode.hostUnavailable,
      };
      throw SuiteException(
        code,
        error.message ?? 'Android suite host unavailable',
      );
    }
  }
}

final class _AndroidBrokerSession implements SuiteTransportSession {
  _AndroidBrokerSession(SuiteConfiguration configuration, this._bridge)
    : values = _BrokerValues(_bridge, configuration),
      events = _BrokerEvents(_bridge, configuration),
      apps = _BrokerApps(_bridge, configuration),
      leases = _BrokerLeases(_bridge);
  final _AndroidBridge _bridge;
  @override
  final SuiteValueStore values;
  @override
  final SuiteEventJournal events;
  @override
  final SuiteAppRegistry apps;
  @override
  final SuiteLeaseManager leases;
  @override
  SqliteLoom? get directLoom => null;
  @override
  Future<bool> databaseHealthy() async =>
      (await _bridge.call('health', const {}))['healthy'] == true;
  @override
  Future<void> close() async {}
}

SuiteValue _valueFromMap(Map<Object?, Object?> row) => SuiteValue(
  namespace: row['namespace']! as String,
  key: row['key']! as String,
  value: jsonDecode(row['valueJson']! as String),
  revision: row['revision']! as int,
  updatedAt: DateTime.parse(row['updatedAt']! as String).toUtc(),
  expiresAt: row['expiresAt'] == null
      ? null
      : DateTime.parse(row['expiresAt']! as String).toUtc(),
);

final class _BrokerValues implements SuiteValueStore {
  const _BrokerValues(this._bridge, this._configuration);
  final _AndroidBridge _bridge;
  final SuiteConfiguration _configuration;
  @override
  Future<SuiteValue?> read(String namespace, String key) async {
    final result = await _bridge.call('valueRead', {
      'namespace': namespace,
      'key': key,
    });
    final value = result['value'];
    return value == null ? null : _valueFromMap(value as Map<Object?, Object?>);
  }

  @override
  Future<List<SuiteValue>> list(String namespace) async {
    final result = await _bridge.call('valueList', {'namespace': namespace});
    return (result['values']! as List)
        .cast<Map<Object?, Object?>>()
        .map(_valueFromMap)
        .toList(growable: false);
  }

  @override
  Future<SuiteValueWriteResult> write(
    String namespace,
    String key,
    Object? value, {
    int? ifRevision,
    DateTime? expiresAt,
  }) async {
    final encoded = encodeSuiteJson(value);
    if (utf8.encode(encoded).length > _configuration.maxValueBytes) {
      throw const SuiteException(
        SuiteFailureCode.payloadTooLarge,
        'Value exceeds the configured per-value limit',
      );
    }
    final result = await _bridge.call('valueWrite', {
      'namespace': namespace,
      'key': key,
      'valueJson': encoded,
      'ifRevision': ifRevision,
      'expiresAt': expiresAt?.toUtc().toIso8601String(),
    });
    final row = result['value'];
    return SuiteValueWriteResult(
      applied: result['applied'] == true,
      value: row == null ? null : _valueFromMap(row as Map<Object?, Object?>),
    );
  }

  @override
  Future<bool> delete(String namespace, String key, {int? ifRevision}) async =>
      (await _bridge.call('valueDelete', {
        'namespace': namespace,
        'key': key,
        'ifRevision': ifRevision,
      }))['deleted'] ==
      true;
  @override
  Stream<SuiteValue?> watch(String namespace, String key) async* {
    int? revision;
    while (true) {
      final value = await read(namespace, key);
      if (value?.revision != revision) {
        revision = value?.revision;
        yield value;
      }
      await Future<void>.delayed(_configuration.pollInterval);
    }
  }
}

SuiteEvent _eventFromMap(Map<Object?, Object?> row) {
  final apps = (row['targetApps'] as List? ?? const [])
      .cast<String>()
      .map<SuiteAppId>((value) => SuiteAppId(value))
      .toList(growable: false);
  return SuiteEvent(
    id: row['id']! as String,
    sequence: row['sequence']! as int,
    type: row['type']! as String,
    payload: jsonDecode(row['payloadJson']! as String),
    target: row['broadcast'] == true
        ? const SuiteEventTarget.broadcast()
        : SuiteEventTarget.apps(apps),
    createdAt: DateTime.parse(row['createdAt']! as String).toUtc(),
    expiresAt: row['expiresAt'] == null
        ? null
        : DateTime.parse(row['expiresAt']! as String).toUtc(),
    deduplicationKey: row['deduplicationKey'] as String?,
  );
}

final class _BrokerEvents implements SuiteEventJournal {
  const _BrokerEvents(this._bridge, this._configuration);
  final _AndroidBridge _bridge;
  final SuiteConfiguration _configuration;
  @override
  Future<SuiteEvent> publish({
    required String type,
    required Object? payload,
    SuiteEventTarget target = const SuiteEventTarget.broadcast(),
    String? deduplicationKey,
    Duration? timeToLive,
  }) async {
    final encoded = encodeSuiteJson(payload);
    if (utf8.encode(encoded).length > _configuration.maxEventBytes) {
      throw const SuiteException(
        SuiteFailureCode.payloadTooLarge,
        'Event exceeds the configured payload limit',
      );
    }
    return _eventFromMap(
      (await _bridge.call('eventPublish', {
            'type': type,
            'payloadJson': encoded,
            'broadcast': target.isBroadcast,
            'targetApps': target.apps.map((app) => app.value).toList(),
            'deduplicationKey': deduplicationKey,
            'ttlMilliseconds': timeToLive?.inMilliseconds,
          }))['event']!
          as Map<Object?, Object?>,
    );
  }

  @override
  Future<List<SuiteEvent>> read({
    required SuiteAppId appId,
    int after = 0,
    int limit = 100,
    bool includeAcknowledged = false,
  }) async =>
      ((await _bridge.call('eventRead', {
                'appId': appId.value,
                'after': after,
                'limit': limit,
                'includeAcknowledged': includeAcknowledged,
              }))['events']!
              as List)
          .cast<Map<Object?, Object?>>()
          .map(_eventFromMap)
          .toList(growable: false);
  @override
  Future<void> acknowledge(SuiteAppId appId, int sequence) => _bridge.call(
    'eventAcknowledge',
    {'appId': appId.value, 'sequence': sequence},
  );
  @override
  SuiteSubscription subscribe({
    required SuiteAppId appId,
    int after = 0,
    Duration? pollingInterval,
  }) => SuiteSubscription.polling(
    this,
    appId,
    after,
    pollingInterval ?? _configuration.pollInterval,
  );
  @override
  Future<int> cleanup({
    Duration retainAcknowledgedFor = const Duration(days: 7),
  }) async =>
      (await _bridge.call('eventCleanup', {
            'retainMilliseconds': retainAcknowledgedFor.inMilliseconds,
          }))['count']!
          as int;
}

final class _BrokerApps implements SuiteAppRegistry {
  const _BrokerApps(this._bridge, this._configuration);
  final _AndroidBridge _bridge;
  final SuiteConfiguration _configuration;
  @override
  Future<SuiteAppRegistration> register() async {
    final result = await _bridge.call('appRegister', {
      'appId': _configuration.appId.value,
      'name': _configuration.appName,
      'version': _configuration.appVersion,
      'protocolMin': _configuration.protocol.minimum,
      'protocolMax': _configuration.protocol.maximum,
      'capabilitiesJson': jsonEncode(
        _configuration.capabilities.values.toList(),
      ),
      'metadataJson': jsonEncode(_configuration.metadata),
    });
    return _registrationFromMap(result['app']! as Map<Object?, Object?>);
  }

  @override
  Future<List<SuiteAppRegistration>> list({Duration? seenWithin}) async =>
      ((await _bridge.call('appList', {
                'seenWithinMilliseconds': seenWithin?.inMilliseconds,
              }))['apps']!
              as List)
          .cast<Map<Object?, Object?>>()
          .map(_registrationFromMap)
          .toList(growable: false);
  @override
  Future<int> removeStale(Duration age) async =>
      (await _bridge.call('appRemoveStale', {
            'ageMilliseconds': age.inMilliseconds,
          }))['count']!
          as int;
}

SuiteAppRegistration _registrationFromMap(Map<Object?, Object?> row) =>
    SuiteAppRegistration(
      appId: SuiteAppId(row['appId']! as String),
      name: row['name']! as String,
      version: row['version']! as String,
      protocol: SuiteProtocolRange(
        minimum: row['protocolMin']! as int,
        maximum: row['protocolMax']! as int,
      ),
      capabilities: SuiteCapabilities(
        (jsonDecode(row['capabilitiesJson']! as String) as List).cast<String>(),
      ),
      lastSeenAt: DateTime.parse(row['lastSeenAt']! as String).toUtc(),
      metadata: (jsonDecode(row['metadataJson']! as String) as Map)
          .cast<String, Object?>(),
    );

final class _BrokerLeases implements SuiteLeaseManager {
  const _BrokerLeases(this._bridge);
  final _AndroidBridge _bridge;
  @override
  Future<SuiteLease?> acquire(
    String name,
    String owner,
    Duration duration,
  ) async {
    final row = (await _bridge.call('leaseAcquire', {
      'name': name,
      'owner': owner,
      'durationMilliseconds': duration.inMilliseconds,
    }))['lease'];
    return row == null ? null : _leaseFromMap(row as Map<Object?, Object?>);
  }

  @override
  Future<SuiteLease> renew(SuiteLease lease, Duration duration) async =>
      _leaseFromMap(
        (await _bridge.call('leaseRenew', {
              'name': lease.name,
              'owner': lease.owner,
              'token': lease.token,
              'durationMilliseconds': duration.inMilliseconds,
            }))['lease']!
            as Map<Object?, Object?>,
      );
  @override
  Future<bool> release(SuiteLease lease) async =>
      (await _bridge.call('leaseRelease', {
        'name': lease.name,
        'token': lease.token,
      }))['released'] ==
      true;
}

SuiteLease _leaseFromMap(Map<Object?, Object?> row) => SuiteLease(
  name: row['name']! as String,
  owner: row['owner']! as String,
  token: row['token']! as String,
  expiresAt: DateTime.parse(row['expiresAt']! as String).toUtc(),
);
