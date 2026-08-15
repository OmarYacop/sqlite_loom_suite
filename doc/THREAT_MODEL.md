# Threat Model

## Overview

`sqlite_loom_suite` is a Flutter library/native plugin for same-publisher applications coordinating durable local state on one device. Runtime code comprises the Dart public API and SQLite Loom-backed services, Apple shared-container adapter, Android method-channel/client and host `ContentProvider`, Windows packaged-folder adapter, and explicit desktop path policy. Tests, examples, documentation, and CI are developer surfaces but can affect supply-chain integrity.

Assets include shared value/event contents, database integrity and availability, publisher/signer isolation, suite/app identity claims, event cursor/ack state, lease ownership, schema/protocol compatibility, and redacted diagnostics. The package is not a network service and provides no encryption or OS credential storage.

## Threat Model, Trust Boundaries, and Assumptions

- **Publisher/signing boundary:** Apple App Group entitlements and Android signing identity decide which apps are intended members. A malicious binary legitimately signed with the publisher key is trusted by these OS controls; key protection is an operator responsibility.
- **Android IPC boundary:** all client inputs are attacker-controlled until manifest permission enforcement and the provider's same-signer UID check pass. App ID/capability metadata remain claims even after authorization. The provider must not expose arbitrary SQL or paths.
- **Filesystem boundary:** Apple and packaged Windows native APIs return OS-controlled containers. Linux and unpackaged Windows paths/ACLs are operator-controlled. Other local users/processes are adversarial unless ACLs exclude them.
- **Dart API boundary:** namespaces, keys, JSON payloads, TTLs, deduplication keys, cursors, metadata, sizes, and timing are consumer-controlled. Developer-authored internal SQL is trusted; consumer data is not.
- **SQLite boundary:** direct participants are assumed to use the same local file and compatible WAL/foreign-key/busy settings. Network/cloud-synchronized filesystems violate the model.
- **Clock boundary:** expiration and leases use local wall clock. Small skew between local processes is assumed; hostile clock changes can affect availability and expiry and are not prevented.
- **Lifecycle boundary:** native wake notifications are lossy and untrusted hints. The database journal is authoritative. OS background/suspension policy is outside the package.
- **Supply-chain boundary:** pub.dev dependencies, GitHub Actions, native toolchains, and maintainer credentials are privileged developer-controlled inputs. A compromised release pipeline can affect every consumer.

Security invariants: authorize before Android storage access; resolve paths through platform APIs or validated explicit paths; canonicalize containment for broker paths; bind consumer data; enforce limits before durable writes; redact stored contents from observations; reject unsupported/newer protocols before schema-dependent operations; serialize migrations; keep database/WAL/SHM local and together; never downgrade permissions automatically.

## Attack Surface, Mitigations, and Attacker Stories

### Unauthorized applications and spoofed IDs

An unrelated Android app may discover the authority and invoke it with a claimed suite app ID. The host manifest must require a signature permission, and `SqliteLoomSuiteProvider` independently compares calling and host UID signatures before opening the database. The app ID is then useful for routing/audit, not authentication. On Apple, entitlement/signing controls shared-container membership. Desktop explicit paths rely on caller-provisioned ACLs.

### IPC parsing, SQL injection, and path manipulation

Broker methods accept fixed operation names and typed bundles; they never accept SQL, table names, selection strings, or file paths. Suite IDs use a restricted grammar, and the provider canonicalizes the resolved file under the host's private database root. Dart SQL binds all consumer values. Relevant failures include accidentally concatenating a key/namespace into SQL, adding a generic query operation, or accepting a path from IPC.

### Flooding and denial of service

Attackers inside the publisher boundary or buggy clients may flood values/events, hold write locks, generate registrations, or create many leases. Per-value, per-event, and per-namespace limits reduce individual growth; bounded query limits, busy timeout, TTL, acknowledgements, cleanup, and leases support operations. The package does not yet impose a suite-wide event-count quota, so host/operator retention policy is a compensating control and resource exhaustion remains a reportable class.

### Stale leases and clock changes

Opaque tokens prevent another caller from renewing/releasing a lease by name alone. Expiration recovers after process death. A backwards clock jump may extend availability impact; a forwards jump may expire work early. Consumers must make maintenance idempotent and must not treat leases as fencing tokens.

### Data disclosure and logs

SQLite is plaintext at rest. OS container/ACL controls are the confidentiality boundary, and secrets are explicitly excluded. Loom observations omit bound values, and the package does not log payloads. New diagnostics, exceptions, native logging, crash reports, and example code must be reviewed for payload leakage.

### Migration and downgrade behavior

A newer schema can confuse an older binary. Preflight metadata and broker handshake fail closed before unknown schema access. Released migrations are immutable/additive and SQLite transactions serialize contenders. Destructive migrations, edited checksums, or automatic deletion on incompatibility would violate integrity.

### Uninstall and ownership

Android data belongs to the host and disappears when the host is uninstalled. Apple/Windows shared containers follow OS publisher-group lifecycle and may be user-cleared. Linux/unpackaged Windows cleanup follows operator policy. Stale app registrations are expected and never prove installation.

### Less relevant or out-of-scope attacker stories

Remote web attacks such as CSRF/SSRF are not runtime surfaces because the package has no server or HTTP client. Cross-device adversaries and network synchronization conflicts are out of scope. Physical-device compromise, root/jailbreak, publisher-key compromise, or a malicious same-signer app defeats assumed OS boundaries, though unsafe logging or unnecessary privilege can still worsen impact.

## Severity Calibration

### Critical

- A release/supply-chain compromise that ships arbitrary native code broadly to consumers.
- A broadly reachable authorization bypass allowing unrelated apps to read/write suite databases across publishers with high-impact data exposure or code-execution consequences in consumers.

### High

- Android signature-validation bypass or exported-provider misconfiguration in package-owned defaults enabling unauthorized durable reads/writes.
- Path traversal/canonicalization failure opening an attacker-chosen database outside the private host root.
- SQL injection reachable through ordinary untrusted client values with cross-suite integrity/confidentiality impact.
- Migration logic that reliably corrupts or irreversibly deletes existing suite state during a supported upgrade.

### Medium

- Payload/retention limit bypass enabling realistic persistent local denial of service.
- Stored value/event disclosure through default diagnostics or exception logs.
- Protocol downgrade/confusion that lets an unsupported client mutate state incorrectly but requires same-publisher access.
- Lease token validation flaw allowing same-suite callers to disrupt protected maintenance.

### Low

- Excessive non-sensitive diagnostic metadata, stale registration mishandling, or a wake-hint issue where polling preserves correctness.
- Configuration footguns documented as unsupported and requiring an operator to weaken filesystem ACLs explicitly.
- Availability bugs requiring a malicious same-signer app or administrator-controlled local path without broader confidentiality/integrity impact.

Repository: OmarYacop/sqlite_loom_suite
Version: pre-release snapshot 2026-08-14
