# Security Policy

## Supported Versions

Security fixes are provided for the latest published minor release. Pre-release source may change without compatibility guarantees.

## Reporting a Vulnerability

Report vulnerabilities privately through GitHub Security Advisories for `OmarYacop/sqlite_loom_suite`. Include affected versions, platform, configuration, realistic impact, and a minimal reproduction. Do not include production data or credentials. Please allow a reasonable remediation window before public disclosure.

## System and Scope

This repository is a local-device Flutter library and native plugin. Security-sensitive surfaces are the public Dart API, database-path resolution, SQLite schema and migrations, Apple App Group adapter, Android broker provider/channel, Windows publisher-cache adapter, and build/release configuration. The package does not operate a network service.

## Trust Boundaries and Invariants

- Apple direct access relies on OS App Group entitlements and publisher signing. Paths must come from `containerURL(forSecurityApplicationGroupIdentifier:)`.
- Android broker access must be protected by a host-declared signature permission and the provider must independently compare caller and host signatures before opening storage.
- Android clients never receive a database path or arbitrary SQL facility.
- Linux and unpackaged Windows paths are operator-controlled; callers must establish suitable ownership and ACLs. The library must not weaken permissions.
- All consumer values are parameter-bound and size-limited. Logs and Loom observations must not contain stored values or event payloads.
- Schema/protocol compatibility is checked before migration-dependent reads. Released migrations remain immutable and additive.
- Database files, WAL, and SHM must remain together on a local filesystem. Network or cloud-synchronized filesystems are unsupported.

## Reportable Findings and Severity Context

Report unauthorized cross-publisher access, signature-check bypasses, path traversal or symlink escapes into attacker-controlled storage, SQL injection, payload-limit bypasses with realistic denial-of-service impact, downgrade/version checks that corrupt data, payload disclosure through logs, unsafe permission defaults, and release-pipeline compromise. Severity depends on reachability, signing assumptions, data exposure, and integrity impact; see `doc/THREAT_MODEL.md`.

## Out of Scope and Known Limitations

- A malicious app signed with the same publisher key is inside the Android signature trust boundary.
- A local user or administrator who controls an explicitly configured desktop directory and its ACLs is outside the library's filesystem trust boundary.
- Stale voluntary app registrations are expected and are not installed-app discovery.
- Leases assume a sufficiently consistent local wall clock and are not distributed consensus.
- Native wake hints may be missed; polling and the durable journal are authoritative.
- SQLite Loom does not encrypt databases. Credentials, refresh tokens, private keys, and other secrets require an OS credential store or a separate encrypted design.
- OS suspension and background-execution rules may delay delivery. The package does not promise to launch terminated applications.
