import 'dart:convert';

import 'failures.dart';

String _validatedId(String value, String label) {
  final normalized = value.trim();
  if (normalized.isEmpty ||
      normalized.length > 200 ||
      !RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]*$').hasMatch(normalized)) {
    throw SuiteException(
      SuiteFailureCode.invalidConfiguration,
      '$label must be 1-200 letters, digits, dots, underscores, or hyphens',
    );
  }
  return normalized;
}

/// Stable identity shared by every application in a suite.
final class SuiteId {
  SuiteId(String value) : value = _validatedId(value, 'SuiteId');
  final String value;
  @override
  bool operator ==(Object other) => other is SuiteId && value == other.value;
  @override
  int get hashCode => value.hashCode;
  @override
  String toString() => value;
}

/// Stable identity of one application within a suite.
final class SuiteAppId {
  SuiteAppId(String value) : value = _validatedId(value, 'SuiteAppId');
  final String value;
  @override
  bool operator ==(Object other) => other is SuiteAppId && value == other.value;
  @override
  int get hashCode => value.hashCode;
  @override
  String toString() => value;
}

/// Inclusive protocol range understood by an application.
final class SuiteProtocolRange {
  const SuiteProtocolRange({required this.minimum, required this.maximum})
    : assert(minimum > 0),
      assert(maximum >= minimum);
  final int minimum;
  final int maximum;
  bool supports(int version) => version >= minimum && version <= maximum;
  Map<String, Object?> toJson() => {'minimum': minimum, 'maximum': maximum};
}

/// Voluntarily advertised, non-authoritative application capabilities.
final class SuiteCapabilities {
  SuiteCapabilities(Iterable<String> values)
    : values = Set.unmodifiable(
        values.map((value) => _validatedId(value, 'Capability')),
      );
  final Set<String> values;
  bool contains(String capability) => values.contains(capability);
  Map<String, Object?> toJson() => {'values': values.toList()..sort()};
}

enum SuiteCompatibilityStatus { compatible, clientTooOld, clientTooNew }

/// Explicit protocol/schema negotiation result.
final class SuiteCompatibility {
  const SuiteCompatibility({
    required this.status,
    required this.hostProtocol,
    required this.schemaVersion,
    required this.supported,
  });
  final SuiteCompatibilityStatus status;
  final int hostProtocol;
  final int schemaVersion;
  final SuiteProtocolRange supported;
  bool get isCompatible => status == SuiteCompatibilityStatus.compatible;
}

/// Direct shared-file or brokered host/client topology.
enum SuiteTransportKind { direct, androidBroker }

enum SuiteRole { host, client }

/// One application expected to participate in a deployed suite.
final class SuiteExpectedApp {
  const SuiteExpectedApp({required this.appId, required this.protocol});

  final SuiteAppId appId;
  final SuiteProtocolRange protocol;
}

/// Optional deployment contract shared by every application in a suite.
///
/// Supplying this catches accidental app IDs and conflicting schema ownership
/// before an application can access shared state. Keep released protocol ranges
/// overlapping while older application versions may still be installed.
final class SuiteDeploymentManifest {
  SuiteDeploymentManifest({
    required this.schemaOwnerAppId,
    required Iterable<SuiteExpectedApp> expectedApps,
  }) : expectedApps = _expectedAppMap(expectedApps) {
    if (this.expectedApps.isEmpty ||
        !this.expectedApps.containsKey(schemaOwnerAppId)) {
      throw const SuiteException(
        SuiteFailureCode.invalidConfiguration,
        'The deployment manifest must include its schema owner',
      );
    }
    final highestMinimum = this.expectedApps.values
        .map((app) => app.protocol.minimum)
        .reduce((left, right) => left > right ? left : right);
    final lowestMaximum = this.expectedApps.values
        .map((app) => app.protocol.maximum)
        .reduce((left, right) => left < right ? left : right);
    if (highestMinimum > lowestMaximum) {
      throw const SuiteException(
        SuiteFailureCode.invalidConfiguration,
        'Expected application protocol ranges do not overlap',
      );
    }
  }

  final SuiteAppId schemaOwnerAppId;
  final Map<SuiteAppId, SuiteExpectedApp> expectedApps;
}

/// Explicit, immutable runtime configuration.
final class SuiteConfiguration {
  SuiteConfiguration({
    required this.suiteId,
    required this.appId,
    required this.appName,
    required this.appVersion,
    this.protocol = const SuiteProtocolRange(minimum: 1, maximum: 1),
    SuiteCapabilities? capabilities,
    this.role = SuiteRole.client,
    this.transport = SuiteTransportKind.direct,
    this.databasePath,
    this.appleAppGroup,
    this.androidAuthority,
    this.windowsPublisherCacheFolder,
    this.deployment,
    this.allowExistingDatabase = false,
    this.allowUnsafeSharedPath = false,
    this.maxValueBytes = 256 * 1024,
    this.maxNamespaceBytes = 4 * 1024 * 1024,
    this.maxEventBytes = 256 * 1024,
    this.busyTimeout = const Duration(seconds: 5),
    this.pollInterval = const Duration(seconds: 1),
    Map<String, Object?> metadata = const {},
  }) : capabilities = capabilities ?? SuiteCapabilities(const []),
       metadata = Map.unmodifiable(metadata) {
    if (appName.trim().isEmpty || appVersion.trim().isEmpty) {
      throw const SuiteException(
        SuiteFailureCode.invalidConfiguration,
        'Application name and version cannot be empty',
      );
    }
    if (maxValueBytes <= 0 ||
        maxNamespaceBytes < maxValueBytes ||
        maxEventBytes <= 0) {
      throw const SuiteException(
        SuiteFailureCode.invalidConfiguration,
        'Payload limits must be positive and namespace limit must cover one value',
      );
    }
    _assertJson(metadata, 'metadata');
    final expected = deployment?.expectedApps[appId];
    if (deployment != null && expected == null) {
      throw const SuiteException(
        SuiteFailureCode.invalidConfiguration,
        'The current appId is not declared in the deployment manifest',
      );
    }
    if (expected != null &&
        (protocol.maximum < expected.protocol.minimum ||
            protocol.minimum > expected.protocol.maximum)) {
      throw const SuiteException(
        SuiteFailureCode.invalidConfiguration,
        'The application protocol does not overlap its deployment manifest',
      );
    }
  }

  /// Creates a direct Apple configuration using an App Group container.
  factory SuiteConfiguration.appleAppGroup({
    required SuiteId suiteId,
    required SuiteAppId appId,
    required String appName,
    required String appVersion,
    required String appGroup,
    SuiteProtocolRange protocol = const SuiteProtocolRange(
      minimum: 1,
      maximum: 1,
    ),
    SuiteCapabilities? capabilities,
    SuiteDeploymentManifest? deployment,
    Map<String, Object?> metadata = const {},
  }) => SuiteConfiguration(
    suiteId: suiteId,
    appId: appId,
    appName: appName,
    appVersion: appVersion,
    appleAppGroup: appGroup,
    role: SuiteRole.host,
    protocol: protocol,
    capabilities: capabilities,
    deployment: deployment,
    metadata: metadata,
  );

  /// Creates an Android host configuration for its private broker database.
  factory SuiteConfiguration.androidHost({
    required SuiteId suiteId,
    required SuiteAppId appId,
    required String appName,
    required String appVersion,
    required String authority,
    SuiteProtocolRange protocol = const SuiteProtocolRange(
      minimum: 1,
      maximum: 1,
    ),
    SuiteDeploymentManifest? deployment,
  }) => SuiteConfiguration(
    suiteId: suiteId,
    appId: appId,
    appName: appName,
    appVersion: appVersion,
    androidAuthority: authority,
    role: SuiteRole.host,
    protocol: protocol,
    deployment: deployment,
  );

  /// Creates an Android client configuration for the signature broker.
  factory SuiteConfiguration.androidClient({
    required SuiteId suiteId,
    required SuiteAppId appId,
    required String appName,
    required String appVersion,
    required String authority,
    SuiteProtocolRange protocol = const SuiteProtocolRange(
      minimum: 1,
      maximum: 1,
    ),
    SuiteDeploymentManifest? deployment,
  }) => SuiteConfiguration(
    suiteId: suiteId,
    appId: appId,
    appName: appName,
    appVersion: appVersion,
    androidAuthority: authority,
    role: SuiteRole.client,
    transport: SuiteTransportKind.androidBroker,
    protocol: protocol,
    deployment: deployment,
  );

  /// Creates a desktop direct configuration with an explicit shared file.
  factory SuiteConfiguration.desktop({
    required SuiteId suiteId,
    required SuiteAppId appId,
    required String appName,
    required String appVersion,
    required String databasePath,
    SuiteProtocolRange protocol = const SuiteProtocolRange(
      minimum: 1,
      maximum: 1,
    ),
    SuiteDeploymentManifest? deployment,
    bool allowUnsafeSharedPath = false,
  }) => SuiteConfiguration(
    suiteId: suiteId,
    appId: appId,
    appName: appName,
    appVersion: appVersion,
    databasePath: databasePath,
    role: SuiteRole.host,
    protocol: protocol,
    deployment: deployment,
    allowUnsafeSharedPath: allowUnsafeSharedPath,
  );

  /// Creates a packaged Windows configuration using publisher-owned storage.
  factory SuiteConfiguration.windowsPublisherCache({
    required SuiteId suiteId,
    required SuiteAppId appId,
    required String appName,
    required String appVersion,
    required String folderName,
    SuiteProtocolRange protocol = const SuiteProtocolRange(
      minimum: 1,
      maximum: 1,
    ),
    SuiteDeploymentManifest? deployment,
  }) => SuiteConfiguration(
    suiteId: suiteId,
    appId: appId,
    appName: appName,
    appVersion: appVersion,
    windowsPublisherCacheFolder: folderName,
    role: SuiteRole.host,
    protocol: protocol,
    deployment: deployment,
  );

  final SuiteId suiteId;
  final SuiteAppId appId;
  final String appName;
  final String appVersion;
  final SuiteProtocolRange protocol;
  final SuiteCapabilities capabilities;
  final SuiteRole role;
  final SuiteTransportKind transport;
  final String? databasePath;
  final String? appleAppGroup;
  final String? androidAuthority;

  /// Manifest-declared PublisherCacheFolder subfolder for packaged Windows apps.
  final String? windowsPublisherCacheFolder;
  final SuiteDeploymentManifest? deployment;

  /// Allows adopting a file containing non-suite tables. Keep false normally.
  final bool allowExistingDatabase;

  /// Allows a path identified as synchronized/network storage. Discouraged.
  final bool allowUnsafeSharedPath;
  final int maxValueBytes;
  final int maxNamespaceBytes;
  final int maxEventBytes;
  final Duration busyTimeout;
  final Duration pollInterval;
  final Map<String, Object?> metadata;
}

Map<SuiteAppId, SuiteExpectedApp> _expectedAppMap(
  Iterable<SuiteExpectedApp> apps,
) {
  final result = <SuiteAppId, SuiteExpectedApp>{};
  for (final app in apps) {
    if (result.containsKey(app.appId)) {
      throw const SuiteException(
        SuiteFailureCode.invalidConfiguration,
        'Deployment manifest contains a duplicate appId',
      );
    }
    result[app.appId] = app;
  }
  return Map.unmodifiable(result);
}

/// A JSON-compatible shared value and its monotonic revision.
final class SuiteValue {
  const SuiteValue({
    required this.namespace,
    required this.key,
    required this.value,
    required this.revision,
    required this.updatedAt,
    this.expiresAt,
  });
  final String namespace;
  final String key;
  final Object? value;
  final int revision;
  final DateTime updatedAt;
  final DateTime? expiresAt;
  bool get isExpired => expiresAt?.isBefore(DateTime.now().toUtc()) ?? false;
}

sealed class SuiteEventTarget {
  const SuiteEventTarget();
  const factory SuiteEventTarget.broadcast() = SuiteBroadcastTarget;
  factory SuiteEventTarget.app(SuiteAppId app) = SuiteAppsTarget;
  factory SuiteEventTarget.apps(Iterable<SuiteAppId> apps) = SuiteAppsTarget;
  Set<SuiteAppId> get apps;
  bool get isBroadcast;
}

final class SuiteBroadcastTarget extends SuiteEventTarget {
  const SuiteBroadcastTarget();
  @override
  Set<SuiteAppId> get apps => const {};
  @override
  bool get isBroadcast => true;
}

final class SuiteAppsTarget extends SuiteEventTarget {
  SuiteAppsTarget(Object value)
    : apps = Set.unmodifiable(
        value is SuiteAppId ? [value] : value as Iterable<SuiteAppId>,
      ) {
    if (apps.isEmpty) throw ArgumentError('Target app set cannot be empty');
  }
  @override
  final Set<SuiteAppId> apps;
  @override
  bool get isBroadcast => false;
}

/// One durable journal record. Delivery is at least once.
final class SuiteEvent {
  const SuiteEvent({
    required this.id,
    required this.sequence,
    required this.type,
    required this.payload,
    required this.target,
    required this.createdAt,
    this.expiresAt,
    this.deduplicationKey,
  });
  final String id;
  final int sequence;
  final String type;
  final Object? payload;
  final SuiteEventTarget target;
  final DateTime createdAt;
  final DateTime? expiresAt;
  final String? deduplicationKey;
}

/// Result of an atomic shared-value write.
final class SuiteValueWriteResult {
  const SuiteValueWriteResult({required this.applied, this.value});
  final bool applied;
  final SuiteValue? value;
}

/// Voluntary application registry record; it is not installed-app discovery.
final class SuiteAppRegistration {
  const SuiteAppRegistration({
    required this.appId,
    required this.name,
    required this.version,
    required this.protocol,
    required this.capabilities,
    required this.lastSeenAt,
    required this.metadata,
  });
  final SuiteAppId appId;
  final String name;
  final String version;
  final SuiteProtocolRange protocol;
  final SuiteCapabilities capabilities;
  final DateTime lastSeenAt;
  final Map<String, Object?> metadata;
}

/// An expiring, database-backed coordination lease (not consensus).
final class SuiteLease {
  const SuiteLease({
    required this.name,
    required this.owner,
    required this.token,
    required this.expiresAt,
  });
  final String name;
  final String owner;
  final String token;
  final DateTime expiresAt;
}

/// Non-sensitive runtime health information.
final class SuiteDiagnostics {
  const SuiteDiagnostics({
    required this.transport,
    required this.role,
    required this.schemaVersion,
    required this.protocolVersion,
    required this.externalChangeMechanism,
    required this.databaseHealthy,
    required this.compatibility,
    this.lastSuccessfulCommunication,
  });
  final SuiteTransportKind transport;
  final SuiteRole role;
  final int schemaVersion;
  final int protocolVersion;
  final String externalChangeMechanism;
  final bool databaseHealthy;
  final SuiteCompatibility compatibility;
  final DateTime? lastSuccessfulCommunication;
}

void _assertJson(Object? value, String label) {
  try {
    jsonEncode(value);
  } on Object catch (error) {
    throw SuiteException(
      SuiteFailureCode.invalidConfiguration,
      '$label must be JSON-compatible',
      cause: error,
    );
  }
}

String encodeSuiteJson(Object? value) {
  _assertJson(value, 'value');
  return jsonEncode(value);
}
