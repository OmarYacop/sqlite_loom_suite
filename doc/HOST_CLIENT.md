# Android Host and Client Guide

## Choose identifiers

Choose one collision-resistant authority and permission derived from the publisher/suite, for example:

- Authority: `example.publisher.shared.sqlite_loom_suite`
- Permission: `example.publisher.permission.SQLITE_LOOM_SUITE`

Do not reuse another publisher's authority. All apps must be signed with the same production signing identity. Rotating signing certificates requires Android-compatible signing lineage and an integration test on supported OS versions.

## Host manifest

Declare the signature permission and included provider in the host application manifest:

```xml
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
  <permission
    android:name="example.publisher.permission.SQLITE_LOOM_SUITE"
    android:protectionLevel="signature" />

  <application>
    <provider
      android:name="dev.omaryacop.sqlite_loom_suite.SqliteLoomSuiteProvider"
      android:authorities="example.publisher.shared.sqlite_loom_suite"
      android:permission="example.publisher.permission.SQLITE_LOOM_SUITE"
      android:exported="true"
      android:grantUriPermissions="false" />
  </application>
</manifest>
```

Initialize the host before expecting client traffic:

```dart
final host = await SuiteHost.open(
  SuiteConfiguration.androidHost(
    suiteId: SuiteId('example.publisher.shared'),
    appId: SuiteAppId('example.publisher.host'),
    appName: 'Example Host',
    appVersion: '1.0.0',
    authority: 'example.publisher.shared.sqlite_loom_suite',
  ),
);
```

The host creates/migrates `sqlite_loom_suite/<suite id>.sqlite3` in private internal database storage. Only the host migrates.

## Client manifest and initialization

```xml
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
  <uses-permission android:name="example.publisher.permission.SQLITE_LOOM_SUITE" />
  <queries>
    <provider android:authorities="example.publisher.shared.sqlite_loom_suite" />
  </queries>
</manifest>
```

The `queries` entry lets the package manager inspect the provider configuration
on Android versions that filter package visibility. It does not grant access;
the signature permission and runtime same-signer check remain authoritative.

```dart
final client = await SuiteClient.open(
  SuiteConfiguration.androidClient(
    suiteId: SuiteId('example.publisher.shared'),
    appId: SuiteAppId('example.publisher.app_a'),
    appName: 'Example App A',
    appVersion: '1.0.0',
    authority: 'example.publisher.shared.sqlite_loom_suite',
  ),
  transport: AndroidBrokerTransport(),
);
```

Android clients receive the same value/event/registry/lease abstractions. `client.loom` fails explicitly because a broker client has no local typed database.

## Security and failure behavior

Before the handshake, the client inspects the installed provider and rejects a
missing/non-exported provider, mismatched read/write permissions, a permission
that is not signature-level, or enabled URI grants. Manifest permission
enforcement then runs before provider code. The provider compares calling and
host signatures, validates the suite ID, resolves a canonical path inside
private host database storage, and exposes only fixed operations. It never
accepts SQL, table names, selections, or file paths from clients.

Failures map to typed suite codes: missing authority/host/database is `hostUnavailable`; signing/permission rejection is `unauthorized`; range mismatch is `incompatible`; storage contention is `busy`; malformed configuration and oversized payloads are rejected before mutation.

Uninstalling the host removes the authoritative database. Reinstalling starts an empty suite unless the host implements a separate backup/restore policy. Client apps must treat host absence as recoverable and must not cache a physical database path.

## Integration test procedure

The repository's `example` project contains runnable `host` and `client`
Android flavors. Install the host first, then launch each application from a
separate terminal:

```sh
cd example
flutter run --flavor host --target lib/android_host.dart
flutter run --flavor client --target lib/android_client.dart
```

Build two applications signed with the same debug key: a host declaring the provider and a client declaring only `uses-permission`. Verify values, targeted/broadcast events, acknowledgements, restart persistence, and concurrent calls. Then sign a third client with a different key and verify the provider rejects it. Uninstall the host and verify structured unavailability. Public CI can compile and unit-test the contract but cannot reproduce production signing identity; record the manual device/OS matrix before release.
