# Platform Setup

## iOS and macOS

1. In Apple Developer and Xcode, create/select an App Group containing every participating target.
2. Open each target's **Signing & Capabilities**, add **App Groups**, and select the same identifier, for example `group.example.publisher.shared`.
3. Confirm each target's entitlements contains:

```xml
<key>com.apple.security.application-groups</key>
<array>
  <string>group.example.publisher.shared</string>
</array>
```

4. Pass that exact identifier through
   `SuiteConfiguration.appleAppGroup(...)`.

The plugin calls the official container URL API; it never constructs the physical group path. It creates `Library/Application Support/sqlite_loom_suite` inside the returned container and verifies writability. Database, WAL, and SHM remain together. Darwin notifications are best-effort hints; polling is authoritative.

Manual entitlement test: install two separately signed example targets in the same App Group, write a value/event in A, foreground B, verify delivery and persistence across process restart, then remove the entitlement from B and verify initialization fails with storage unavailable. This signing/provisioning scenario is not claimed as automated by public CI.

App Groups can also support Keychain sharing, but credentials belong in a correctly configured Keychain Access Group, not this database.

## Android

Android never uses `sharedUserId`, world-readable files, or external shared storage. Configure one host and one or more clients using [HOST_CLIENT.md](HOST_CLIENT.md). The host owns a private SQLite file. The provider authority must be unique and the permission must be signature-level. Runtime inspection verifies the provider is exported, permission-bound, and does not grant URIs before the first handshake. If the host is missing/uninstalled, clients receive `hostUnavailable`; data is removed with the host's private storage.

## Windows packaged

Declare the shared subfolder in every MSIX/AppX manifest from the same publisher:

```xml
<Extensions>
  <Extension Category="windows.publisherCacheFolders">
    <PublisherCacheFolders>
      <Folder Name="ExamplePublisherSuite" />
    </PublisherCacheFolders>
  </Extension>
</Extensions>
```

Pass `windowsPublisherCacheFolder: 'ExamplePublisherSuite'`. The native adapter calls `ApplicationData.Current.GetPublisherCacheFolder`; it does not synthesize the location. The folder is per-user, same-publisher only, not roamed or backed up, user-clearable, and removed after the publisher's last app is uninstalled.

## Windows unpackaged

Pass an absolute local `databasePath`. The application/installer is responsible for an ACL granting only the intended same-publisher applications/users. Do not choose a globally writable directory. The package verifies the directory exists or can be created and is writable, but cannot establish publisher identity for unpackaged executables.

## Linux

Pass an absolute local `databasePath`. Provision the directory with a dedicated user/group shared by participating apps; a typical policy is owner/group read-write and setgid on the directory. Review the resulting mode/umask for your distribution. The library does not call `chmod` or weaken ownership.

Flatpak and Snap normally isolate applications. A shared host path requires compatible sandbox permissions/interfaces configured by the publisher; otherwise use a publisher-owned broker outside this package. Polling provides invalidation fallback.

## Web

Web is intentionally unsupported. Browser origins are isolation boundaries and unrelated origins cannot safely share one SQLite database. Initialization fails with `SuiteFailureCode.unsupportedPlatform`.

## Filesystem rule

Use only a local filesystem on one device. SQLite documents that WAL requires shared memory and all processes on the same host: [Write-Ahead Logging](https://sqlite.org/wal.html#nfs). Cloud-synchronized folders and NFS/SMB are unsupported even if they appear as local paths.
