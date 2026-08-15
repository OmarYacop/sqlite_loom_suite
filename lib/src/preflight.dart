import 'dart:io';

import 'package:path/path.dart' as p;

import 'failures.dart';
import 'models.dart';

/// Severity assigned to a deployment preflight finding.
enum SuitePreflightSeverity { warning, unsafe }

/// Stable categories reported by [SuitePreflight].
enum SuitePreflightIssueCode {
  transportMismatch,
  missingPlatformIdentifier,
  synchronizedOrNetworkPath,
  worldWritableDirectory,
  desktopAclUnverified,
  deploymentManifestMissing,
}

/// One actionable configuration or deployment finding.
final class SuitePreflightIssue {
  const SuitePreflightIssue({
    required this.code,
    required this.severity,
    required this.message,
    required this.remediation,
  });

  final SuitePreflightIssueCode code;
  final SuitePreflightSeverity severity;
  final String message;
  final String remediation;
}

/// Non-mutating result of checking a suite deployment configuration.
final class SuitePreflightReport {
  SuitePreflightReport(Iterable<SuitePreflightIssue> issues)
    : issues = List.unmodifiable(issues);

  final List<SuitePreflightIssue> issues;
  bool get isSafe =>
      issues.every((issue) => issue.severity != SuitePreflightSeverity.unsafe);

  /// Rejects the first unsafe finding with an actionable typed failure.
  void throwIfUnsafe() {
    final unsafe = issues.where(
      (issue) => issue.severity == SuitePreflightSeverity.unsafe,
    );
    if (unsafe.isEmpty) return;
    final issue = unsafe.first;
    throw SuiteException(
      SuiteFailureCode.invalidConfiguration,
      '${issue.message} ${issue.remediation}',
    );
  }
}

/// Checks topology, deployment-contract, and shared-path safety before open.
abstract final class SuitePreflight {
  static Future<SuitePreflightReport> check(
    SuiteConfiguration configuration, {
    String? resolvedDatabasePath,
  }) async {
    final issues = <SuitePreflightIssue>[];
    if (configuration.transport == SuiteTransportKind.androidBroker &&
        configuration.role != SuiteRole.client) {
      issues.add(
        const SuitePreflightIssue(
          code: SuitePreflightIssueCode.transportMismatch,
          severity: SuitePreflightSeverity.unsafe,
          message: 'Android broker transport is only valid for clients.',
          remediation: 'Use SuiteConfiguration.androidClient().',
        ),
      );
    }
    if (configuration.transport == SuiteTransportKind.androidBroker &&
        (configuration.androidAuthority?.trim().isEmpty ?? true)) {
      issues.add(
        const SuitePreflightIssue(
          code: SuitePreflightIssueCode.missingPlatformIdentifier,
          severity: SuitePreflightSeverity.unsafe,
          message: 'The Android broker authority is missing.',
          remediation: 'Pass the host provider authority.',
        ),
      );
    }
    if ((Platform.isIOS || Platform.isMacOS) &&
        resolvedDatabasePath == null &&
        configuration.databasePath == null &&
        (configuration.appleAppGroup?.trim().isEmpty ?? true)) {
      issues.add(
        const SuitePreflightIssue(
          code: SuitePreflightIssueCode.missingPlatformIdentifier,
          severity: SuitePreflightSeverity.unsafe,
          message: 'The Apple App Group identifier is missing.',
          remediation: 'Use SuiteConfiguration.appleAppGroup().',
        ),
      );
    }
    if (configuration.deployment == null) {
      issues.add(
        const SuitePreflightIssue(
          code: SuitePreflightIssueCode.deploymentManifestMissing,
          severity: SuitePreflightSeverity.warning,
          message: 'No deployment manifest was supplied.',
          remediation:
              'Declare expected apps and one schema owner for release builds.',
        ),
      );
    }
    final path = resolvedDatabasePath;
    if (path != null) await _checkPath(path, configuration, issues);
    return SuitePreflightReport(issues);
  }

  static Future<void> _checkPath(
    String path,
    SuiteConfiguration configuration,
    List<SuitePreflightIssue> issues,
  ) async {
    final normalized = path.toLowerCase().replaceAll('\\', '/');
    const unsafeFragments = <String>[
      '/dropbox/',
      '/onedrive/',
      '/google drive/',
      '/icloud drive/',
      '/mobile documents/',
    ];
    final looksRemote =
        normalized.startsWith('//') || unsafeFragments.any(normalized.contains);
    if (looksRemote && !configuration.allowUnsafeSharedPath) {
      issues.add(
        const SuitePreflightIssue(
          code: SuitePreflightIssueCode.synchronizedOrNetworkPath,
          severity: SuitePreflightSeverity.unsafe,
          message: 'The database path appears to use synchronized storage.',
          remediation: 'Choose a local device directory; SQLite WAL is not network-safe.',
        ),
      );
    }

    final parent = Directory(p.dirname(path));
    if (await parent.exists() && !Platform.isWindows) {
      final mode = (await parent.stat()).mode;
      if (mode & 0x2 != 0 && !configuration.allowUnsafeSharedPath) {
        issues.add(
          const SuitePreflightIssue(
            code: SuitePreflightIssueCode.worldWritableDirectory,
            severity: SuitePreflightSeverity.unsafe,
            message: 'The shared database directory is world-writable.',
            remediation:
                'Restrict it to the publisher account/group before opening.',
          ),
        );
      }
    }
    if (Platform.isWindows && configuration.databasePath != null) {
      issues.add(
        const SuitePreflightIssue(
          code: SuitePreflightIssueCode.desktopAclUnverified,
          severity: SuitePreflightSeverity.warning,
          message: 'Windows ACL ownership cannot be proven from Dart alone.',
          remediation: 'Run sqlite_loom_suite_doctor in the installed application context.',
        ),
      );
    }
  }
}
