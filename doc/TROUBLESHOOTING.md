# Troubleshooting

## Invalid configuration

Check suite/app identifiers, non-empty app name/version, positive payload limits, absolute desktop database paths, and platform-specific fields. Suite IDs may contain letters, digits, dots, underscores, and hyphens and cannot contain separators such as `/`.

## Apple App Group storage unavailable

Confirm the identifier exactly matches `com.apple.security.application-groups` for every target and the provisioning profile includes it. Do not test by manually substituting a physical path. macOS may return an apparent container URL for an invalid group, so the plugin also creates/checks the support directory and fails if it is not writable.

## Android host unavailable

Confirm the host is installed, has initialized the same suite ID, declares `SqliteLoomSuiteProvider`, and uses the exact authority passed by the client. Confirm the client declares the signature permission and both APKs are signed by the same identity. After host uninstall/reinstall, the private suite database is new.

## Android unauthorized

Check `android:protectionLevel="signature"`, `android:permission` on the provider, `uses-permission` in clients, and signing lineage. A debug/release key mismatch is expected to fail. Do not weaken the permission to `normal` or `dangerous`.

## Busy or timeout

Keep transactions short, avoid long work inside a value/event mutation, and use leases for maintenance. Verify every direct process opens the same file with WAL and the configured busy timeout. A cloud/network filesystem is unsupported and can present as persistent locking or corruption risk.

## Events appear delayed or repeated

Repeated delivery is permitted by at-least-once semantics; make handlers idempotent and acknowledge after successful processing. Delay is expected when the OS suspends an app or a native wake hint is missed. The next poll/foreground run reads from the durable cursor. The package does not launch terminated apps.

## App registry contains an uninstalled app

Registrations are voluntary last-seen records, not installed-app enumeration. Use `seenWithin` and `removeStale` according to product policy.

## Lease cannot renew

The lease expired, was released, or its opaque token does not match. Acquire a new lease and restart the protected operation safely. Keep lease durations comfortably above expected scheduling pauses and do not use leases as fencing tokens or consensus.

## Web initialization fails

This is intentional. Different browser origins cannot share one supported local SQLite database.

## Publish dry-run cannot resolve sqlite_loom 0.4.0

The package intentionally declares the hosted dependency `sqlite_loom: ^0.4.0`. Remove any local `pubspec_overrides.yaml` before validation and wait until 0.4.0 resolves from pub.dev. Never publish with a local path dependency.
