import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart' as sqflite;
import 'package:sqflite_common/sqlite_api.dart';
import 'package:sqlite_loom/sqlite_loom.dart';

import '../sqlite_loom_suite_platform_interface.dart';
import 'database.dart';
import 'failures.dart';
import 'models.dart';
import 'preflight.dart';
import 'services.dart';

/// Dependency-injectable storage/IPC boundary.
abstract interface class SuiteTransport {
  /// Topology used by this transport.
  SuiteTransportKind get kind;

  /// Role this transport performs for the current process.
  SuiteRole get role;

  /// Opens and validates a transport session for [configuration].
  Future<SuiteTransportSession> open(
    SuiteConfiguration configuration, {
    DbObserver? observer,
  });

  /// Emits a best-effort wake hint after durable state changes.
  Future<void> notifyChange(SuiteId suiteId);
}

/// Services owned by one initialized transport connection.
abstract interface class SuiteTransportSession {
  /// Namespaced shared values available through this session.
  SuiteValueStore get values;

  /// Durable event journal available through this session.
  SuiteEventJournal get events;

  /// Voluntary suite application registry.
  SuiteAppRegistry get apps;

  /// Database-backed local lease manager.
  SuiteLeaseManager get leases;

  /// Direct Loom handle, or `null` for brokered sessions.
  SqliteLoom? get directLoom;

  /// Runs a non-destructive health check against authoritative storage.
  Future<bool> databaseHealthy();

  /// Releases session resources; implementations must be idempotent.
  Future<void> close();
}

final class _DirectSuiteSession implements SuiteTransportSession {
  _DirectSuiteSession(this._database)
    : values = DirectSuiteValueStore.attach(_database),
      events = DirectSuiteEventJournal.attach(_database),
      apps = DirectSuiteAppRegistry.attach(_database),
      leases = DirectSuiteLeaseManager.attach(_database);

  final SuiteDatabase _database;
  @override
  final SuiteValueStore values;
  @override
  final SuiteEventJournal events;
  @override
  final SuiteAppRegistry apps;
  @override
  final SuiteLeaseManager leases;
  @override
  SqliteLoom get directLoom => _database.loom;
  @override
  Future<bool> databaseHealthy() async {
    final health = await _database.loom.integrityCheck(quick: true);
    return health.length == 1 && health.single == 'ok';
  }

  @override
  Future<void> close() => _database.close();
}

/// Direct shared-file transport for platforms where one SQLite file is safe.
final class DirectSuiteTransport implements SuiteTransport {
  /// Creates a direct transport with injectable storage and path policies.
  DirectSuiteTransport({
    DatabaseFactory? databaseFactory,
    this.pathResolver,
    SqliteLoomSuitePlatform? platform,
  }) : _factory = databaseFactory,
       _platform = platform ?? SqliteLoomSuitePlatform.instance;

  final DatabaseFactory? _factory;

  /// Optional application-owned path policy, useful for desktop and tests.
  final FutureOr<String> Function(SuiteConfiguration configuration)?
  pathResolver;
  final SqliteLoomSuitePlatform _platform;

  @override
  /// Identifies this as direct shared-file access.
  SuiteTransportKind get kind => SuiteTransportKind.direct;

  @override
  /// Direct sessions participate as storage hosts.
  SuiteRole get role => SuiteRole.host;

  @override
  /// Resolves, validates, opens, and migrates the shared SQLite file.
  Future<SuiteTransportSession> open(
    SuiteConfiguration configuration, {
    DbObserver? observer,
  }) async {
    if (kIsWeb) {
      throw const SuiteException(
        SuiteFailureCode.unsupportedPlatform,
        'Unrelated web origins cannot share local SQLite storage',
      );
    }
    final path =
        await (pathResolver?.call(configuration) ??
            _resolvePath(configuration));
    await _validateLocalPath(path);
    final preflight = await SuitePreflight.check(
      configuration,
      resolvedDatabasePath: path,
    );
    preflight.throwIfUnsafe();
    final database = SuiteDatabase(
      configuration,
      _factory ?? sqflite.databaseFactory,
      () => path,
      observer,
    );
    await database.open();
    return _DirectSuiteSession(database);
  }

  Future<String> _resolvePath(SuiteConfiguration configuration) async {
    final explicit = configuration.databasePath;
    if (explicit != null) return explicit;
    if (Platform.isIOS || Platform.isMacOS) {
      final group = configuration.appleAppGroup;
      if (group == null || group.trim().isEmpty) {
        throw const SuiteException(
          SuiteFailureCode.invalidConfiguration,
          'An Apple App Group identifier is required',
        );
      }
      final directory = await _platform.resolveAppleAppGroup(group);
      return p.join(
        directory,
        'Library',
        'Application Support',
        'sqlite_loom_suite',
        '${configuration.suiteId.value}.sqlite3',
      );
    }
    if (Platform.isAndroid) {
      if (configuration.role != SuiteRole.host) {
        throw const SuiteException(
          SuiteFailureCode.hostUnavailable,
          'Android clients must use the broker transport',
        );
      }
      final root = await sqflite.getDatabasesPath();
      return p.join(
        root,
        'sqlite_loom_suite',
        '${configuration.suiteId.value}.sqlite3',
      );
    }
    if (Platform.isWindows) {
      final folder = configuration.windowsPublisherCacheFolder;
      if (folder != null && folder.trim().isNotEmpty) {
        final directory = await _platform.resolveWindowsPublisherCache(folder);
        return p.join(directory, '${configuration.suiteId.value}.sqlite3');
      }
    }
    throw const SuiteException(
      SuiteFailureCode.invalidConfiguration,
      'This platform requires an explicit databasePath',
    );
  }

  Future<void> _validateLocalPath(String path) async {
    if (!p.isAbsolute(path) || p.extension(path).isEmpty) {
      throw const SuiteException(
        SuiteFailureCode.invalidConfiguration,
        'Database path must be an absolute file path',
      );
    }
    final parent = Directory(p.dirname(path));
    try {
      await parent.create(recursive: true);
      final resolvedParent = await parent.resolveSymbolicLinks();
      final stat = await FileStat.stat(resolvedParent);
      if (stat.type != FileSystemEntityType.directory) {
        throw const SuiteException(
          SuiteFailureCode.invalidConfiguration,
          'Database parent is not a directory',
        );
      }
      final probe = File(
        p.join(
          resolvedParent,
          '.sqlite_loom_suite_probe_${pid}_${newSuiteToken()}',
        ),
      );
      await probe.writeAsBytes(const [1], flush: true);
      await probe.delete();
    } on SuiteException {
      rethrow;
    } on FileSystemException catch (error) {
      throw SuiteException(
        SuiteFailureCode.storageUnavailable,
        'Shared directory is unavailable or not writable',
        cause: error,
      );
    }
  }

  @override
  /// Posts a native wake hint when supported, with polling as fallback.
  Future<void> notifyChange(SuiteId suiteId) async {
    try {
      await _platform.postInvalidation(suiteId.value);
    } on Object {
      // Durable state plus SQLite data_version polling remains authoritative.
    }
  }
}

/// Explicitly initialized facade for one application in a suite.
final class SuiteClient {
  SuiteClient._(this.configuration, this.transport, this._session)
    : values = _session.values,
      events = _session.events,
      apps = _session.apps,
      leases = _session.leases;

  /// Immutable identity, role, limits, and platform configuration.
  final SuiteConfiguration configuration;

  /// Transport selected for this client.
  final SuiteTransport transport;
  final SuiteTransportSession _session;

  /// Namespaced value store scoped to the suite.
  final SuiteValueStore values;

  /// Durable event journal scoped to the suite.
  final SuiteEventJournal events;

  /// Voluntary application registry scoped to the suite.
  final SuiteAppRegistry apps;

  /// Local coordination leases scoped to the suite.
  final SuiteLeaseManager leases;
  bool _closed = false;
  DateTime? _lastCommunication;

  /// Explicitly opens and registers a client using [transport].
  static Future<SuiteClient> open(
    SuiteConfiguration configuration, {
    SuiteTransport? transport,
    DbObserver? observer,
  }) async {
    final selected = transport ?? DirectSuiteTransport();
    if (selected.kind != configuration.transport ||
        selected.role != configuration.role) {
      throw const SuiteException(
        SuiteFailureCode.invalidConfiguration,
        'Configuration role/transport does not match the selected transport; use a platform-specific SuiteConfiguration factory',
      );
    }
    final session = await selected.open(configuration, observer: observer);
    final client = SuiteClient._(configuration, selected, session);
    await client.apps.register();
    client._lastCommunication = DateTime.now().toUtc();
    return client;
  }

  /// Advanced direct access. Broker transports fail instead of faking a local DB.
  SqliteLoom get loom {
    _ensureOpen();
    if (transport.kind != SuiteTransportKind.direct) {
      throw const SuiteException(
        SuiteFailureCode.unsupportedPlatform,
        'Typed local database access is unavailable through a broker',
      );
    }
    return _session.directLoom!;
  }

  /// Current local protocol compatibility assessment.
  SuiteCompatibility get compatibility {
    final range = configuration.protocol;
    final status = range.supports(suiteProtocolVersion)
        ? SuiteCompatibilityStatus.compatible
        : suiteProtocolVersion < range.minimum
        ? SuiteCompatibilityStatus.clientTooNew
        : SuiteCompatibilityStatus.clientTooOld;
    return SuiteCompatibility(
      status: status,
      hostProtocol: suiteProtocolVersion,
      schemaVersion: suiteSchemaVersion,
      supported: range,
    );
  }

  /// Collects non-sensitive transport, compatibility, and health diagnostics.
  Future<SuiteDiagnostics> diagnostics() async {
    _ensureOpen();
    final healthy = await _session.databaseHealthy();
    return SuiteDiagnostics(
      transport: transport.kind,
      role: configuration.role,
      schemaVersion: suiteSchemaVersion,
      protocolVersion: suiteProtocolVersion,
      externalChangeMechanism: 'native wake hint + SQLite data_version polling',
      databaseHealthy: healthy,
      compatibility: compatibility,
      lastSuccessfulCommunication: _lastCommunication,
    );
  }

  void _ensureOpen() {
    if (_closed) {
      throw const SuiteException(
        SuiteFailureCode.closed,
        'Suite client is closed',
      );
    }
  }

  /// Releases resources; repeated calls are safe.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _session.close();
  }
}

/// Host role convenience wrapper; the host performs migration and maintenance.
final class SuiteHost {
  SuiteHost._(this.client);

  /// Underlying host-role client and its suite services.
  final SuiteClient client;

  /// Opens a host and rejects configurations with a client role.
  static Future<SuiteHost> open(
    SuiteConfiguration configuration, {
    SuiteTransport? transport,
    DbObserver? observer,
  }) async {
    if (configuration.role != SuiteRole.host) {
      throw const SuiteException(
        SuiteFailureCode.invalidConfiguration,
        'SuiteHost requires SuiteRole.host',
      );
    }
    return SuiteHost._(
      await SuiteClient.open(
        configuration,
        transport: transport,
        observer: observer,
      ),
    );
  }

  /// Releases host resources; repeated calls are safe.
  Future<void> close() => client.close();
}
