import 'dart:io';

import 'package:path/path.dart' as p;

void main(List<String> arguments) {
  final options = _Options.parse(arguments);
  if (options.help) {
    stdout.writeln(_usage);
    return;
  }
  final findings = <_Finding>[];
  final project = Directory(options.projectPath);
  if (!project.existsSync()) {
    stderr.writeln('[ERROR] Project directory does not exist: ${project.path}');
    exitCode = 2;
    return;
  }
  _checkPubspec(project, findings);
  _checkApple(project, options.appleGroup, findings);
  if (!const {'auto', 'host', 'client', 'both'}.contains(options.androidRole)) {
    findings.add(
      const _Finding(
        true,
        '--android-role must be auto, host, client, or both.',
      ),
    );
  }
  _checkAndroid(
    project,
    options.androidAuthority,
    options.androidRole,
    findings,
  );
  _checkSharedPath(options.sharedPath, findings);

  if (findings.isEmpty) {
    findings.add(const _Finding(false, 'No deployment problems detected.'));
  }
  for (final finding in findings) {
    stdout.writeln('[${finding.error ? 'ERROR' : 'OK'}] ${finding.message}');
  }
  final failed = findings.any((finding) => finding.error);
  if (failed) exitCode = 2;
}

void _checkPubspec(Directory project, List<_Finding> findings) {
  final pubspec = File(p.join(project.path, 'pubspec.yaml'));
  if (!pubspec.existsSync()) {
    findings.add(const _Finding(true, 'pubspec.yaml is missing.'));
    return;
  }
  final text = pubspec.readAsStringSync();
  findings.add(
    _Finding(
      !text.contains(RegExp(r'^\s*sqlite_loom_suite\s*:', multiLine: true)),
      'pubspec.yaml declares sqlite_loom_suite.',
    ),
  );
}

void _checkApple(
  Directory project,
  String? expectedGroup,
  List<_Finding> findings,
) {
  if (expectedGroup == null) return;
  final entitlements = _files(project, '.entitlements');
  final matches = entitlements.any(
    (file) => file.readAsStringSync().contains(expectedGroup),
  );
  findings.add(
    _Finding(
      !matches,
      matches
          ? 'Apple entitlements contain $expectedGroup.'
          : 'No .entitlements file contains $expectedGroup. Add it to every suite app and signing profile.',
    ),
  );
}

void _checkAndroid(
  Directory project,
  String? authority,
  String role,
  List<_Finding> findings,
) {
  if (authority == null) return;
  final manifests = _namedFiles(project, 'AndroidManifest.xml');
  final text = manifests.map((file) => file.readAsStringSync()).join('\n');
  final hasAuthority = text.contains(authority);
  final signature = RegExp(
    r'''<permission\b[^>]*android:protectionLevel\s*=\s*["']signature["']''',
    dotAll: true,
  ).hasMatch(text);
  final providerTags = RegExp(r'<provider\b[^>]*>', dotAll: true)
      .allMatches(text)
      .map((match) => match.group(0)!)
      .where((tag) => tag.contains(authority))
      .toList();
  final provider = providerTags.any(
    (tag) =>
        RegExp(r'''android:exported\s*=\s*["']true["']''').hasMatch(tag) &&
        RegExp(r'''android:permission\s*=\s*["'][^"']+["']''').hasMatch(tag) &&
        !RegExp(r'''android:grantUriPermissions\s*=\s*["']true["']''')
            .hasMatch(tag),
  );
  final detectedHost = providerTags.any(
    (tag) => tag.contains('SqliteLoomSuiteProvider'),
  );
  final checkHost =
      role == 'host' || role == 'both' || (role == 'auto' && detectedHost);
  final checkClient =
      role == 'client' || role == 'both' || (role == 'auto' && !detectedHost);
  findings.add(
    _Finding(
      !hasAuthority,
      hasAuthority
          ? 'Android manifests reference $authority.'
          : 'No AndroidManifest.xml references authority $authority.',
    ),
  );
  if (checkHost) {
    findings.add(
      _Finding(
        !signature,
        signature ? 'Android declares a signature-level permission.' : 'Declare the broker permission with android:protectionLevel="signature".',
      ),
    );
    findings.add(
      _Finding(
        !provider,
        provider
            ? 'Android broker provider is exported, permission-bound, and does not enable URI grants.'
            : 'Provider must be exported, permission-bound, and must not enable URI grants.',
      ),
    );
  }
  if (checkClient) {
    final usesPermission = RegExp(r'<uses-permission\b[^>]*>').hasMatch(text);
    final query = providerTags.any(
      (tag) => !tag.contains('SqliteLoomSuiteProvider'),
    );
    findings.add(
      _Finding(
        !usesPermission,
        usesPermission ? 'Android client declares a broker permission.' : 'Client must declare uses-permission for the signature broker permission.',
      ),
    );
    findings.add(
      _Finding(
        !query,
        query
            ? 'Android package-visibility queries include the broker authority.'
            : 'Add a queries/provider entry for the broker authority.',
      ),
    );
  }
}

void _checkSharedPath(String? path, List<_Finding> findings) {
  if (path == null) return;
  final normalized = path.toLowerCase().replaceAll('\\', '/');
  final unsafe =
      normalized.startsWith('//') ||
      const [
        '/dropbox/',
        '/onedrive/',
        '/google drive/',
        '/icloud drive/',
        '/mobile documents/',
      ].any(normalized.contains);
  findings.add(
    _Finding(
      !p.isAbsolute(path) || unsafe,
      unsafe
          ? 'Shared path appears synchronized or remote; use local device storage.'
          : 'Shared path is absolute and does not match a known synchronized location.',
    ),
  );
}

Iterable<File> _files(Directory root, String suffix) sync* {
  for (final entity in root.listSync(recursive: true, followLinks: false)) {
    if (entity is File && entity.path.endsWith(suffix)) yield entity;
  }
}

Iterable<File> _namedFiles(Directory root, String name) =>
    _files(root, name).where((file) => p.basename(file.path) == name);

final class _Finding {
  const _Finding(this.error, this.message);
  final bool error;
  final String message;
}

final class _Options {
  const _Options({
    required this.projectPath,
    this.appleGroup,
    this.androidAuthority,
    this.androidRole = 'auto',
    this.sharedPath,
    this.help = false,
  });

  factory _Options.parse(List<String> arguments) {
    String? value(String name) {
      final index = arguments.indexOf(name);
      return index >= 0 && index + 1 < arguments.length
          ? arguments[index + 1]
          : null;
    }

    return _Options(
      projectPath: value('--project') ?? Directory.current.path,
      appleGroup: value('--apple-group'),
      androidAuthority: value('--android-authority'),
      androidRole: value('--android-role') ?? 'auto',
      sharedPath: value('--shared-path'),
      help: arguments.contains('--help') || arguments.contains('-h'),
    );
  }

  final String projectPath;
  final String? appleGroup;
  final String? androidAuthority;
  final String androidRole;
  final String? sharedPath;
  final bool help;
}

const _usage = '''
sqlite_loom_suite_doctor [options]

  --project PATH              Flutter application root (default: current)
  --apple-group IDENTIFIER    Required App Group to find in entitlements
  --android-authority VALUE   Broker authority to validate in manifests
  --android-role ROLE         auto, host, client, or both (default: auto)
  --shared-path PATH          Desktop shared database path to inspect
''';
