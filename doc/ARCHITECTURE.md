# Architecture

## Design goals

`sqlite_loom_suite` gives same-publisher applications one domain-neutral API while respecting each operating system's storage and IPC boundaries. The design is local-only, durable-first, dependency-injectable, and additive across versions.

## Components

- `SuiteConfiguration` binds suite/app identity, role, protocol range, size limits, and platform configuration.
- `SuiteTransport` initializes a direct or brokered session. Concurrent database initialization shares one future, and shutdown is idempotent.
- `SuiteClient` owns values, events, app registry, leases, diagnostics, and lifecycle.
- `SuiteDatabase` opens the file, configures WAL/foreign keys/busy timeout, performs compatibility preflight, applies ordinary SQLite Loom migrations, and monitors `PRAGMA data_version` through Loom's external-change facility.
- `SuiteValueStore` provides parameter-bound namespaced JSON operations, suite-global revisions, compare-and-set, expiration, limits, and watches.
- `SuiteEventJournal` is the authoritative durable event log. Targets and acknowledgements are normalized tables. Native notifications never carry payloads.
- `SuiteAppRegistry` records voluntary presence. It does not enumerate installed apps.
- `SuiteLeaseManager` performs atomic insert/renew/release against expiring rows. It is local coordination, not consensus.

## Storage model

The suite database is a separate coordination boundary by default; it does not
replace or relocate participating applications' private databases. Applications
project only the values and events that are intentionally shared. A product may
choose to migrate an existing domain database into a direct shared container,
but then every participating app can access the entire schema and must adopt a
single compatible migration policy. That product-level migration is outside
this package and must move the database, WAL, and SHM only while all connections
are closed.

Schema version 1 creates:

- `suite_metadata`: identity, schema/protocol versions, global value revision.
- `suite_apps`: voluntary registrations, protocol ranges, capabilities, last seen.
- `suite_values`: namespace/key JSON, byte size, revision, update/expiry times.
- `suite_events`: ordered journal, payload, target mode, TTL, deduplication key.
- `suite_event_targets`: many-to-many targeted recipients.
- `suite_event_acks`: recipient acknowledgements.
- `suite_leases`: owner, opaque token, expiry, update time.

Schema version 2 adds query indexes without changing row meaning. Schema
version 3 adds a permanent random installation identity and optional schema
owner to `suite_metadata`. A conflicting suite ID or schema owner fails before
shared access. Foreign keys cascade event target/ack cleanup. All
consumer-controlled values are bound parameters; raw SQL remains internal
developer-authored code.

## Direct transport

Apple, supported Windows configurations, and explicitly secured Linux paths open the exact same local file in every participating process. WAL, SHM, and database files remain together. Writes invalidate local Loom watches immediately; native best-effort hints reduce latency and `PRAGMA data_version` polling recovers missed hints.

Apple paths come only from `FileManager.containerURL(forSecurityApplicationGroupIdentifier:)`. Windows packaged paths come from `ApplicationData.Current.GetPublisherCacheFolder`. Linux and unpackaged Windows paths are supplied by the application and validated as absolute, local, and writable without changing permissions.

## Android broker transport

One host app opens and migrates its private database through the direct host transport. Client apps call `SqliteLoomSuiteProvider` through `ContentResolver.call`. The host manifest applies a signature-level permission; the provider also checks that the calling UID and host UID signatures match. Each broker operation is typed and bounded—there is no arbitrary query, selection, SQL, or database-path operation.

The provider opens only `<host private databases>/sqlite_loom_suite/<validated suite id>.sqlite3`, checks canonical containment, and requires the host-created file. Uninstalling the host removes its private database and makes client calls fail as host unavailable.

## Compatibility and migration serialization

Before Loom migrations run, `suite_metadata` is read when present. A schema newer than the client or a protocol outside the supported range produces `SuiteFailureCode.incompatible`, avoiding obscure SQL failures. A database with unrelated tables and no suite identity is rejected unless the caller explicitly opts into adopting an existing domain database. SQLite Loom serializes migrations with a transaction and busy retry. Android clients never migrate; only the host does. Released migrations are immutable and future changes must be additive when practical.

## Delivery and lifecycle semantics

Events are at least once. Sequence is a SQLite `INTEGER PRIMARY KEY AUTOINCREMENT`; cursors are caller-owned, and acknowledgements are durable. A deduplication key is unique across retained events. TTL filters delivery and cleanup removes expired or sufficiently old acknowledged rows.

OS wake mechanisms can be delayed or dropped and cannot generally launch a suspended/terminated app. A subscription polls the journal, so a missed hint changes latency, not correctness.

## Observability

Diagnostics expose topology, role, schema/protocol versions, compatibility, health, change mechanism, and last communication. Loom observer records are rebuilt without payload-bound values. The library never logs stored JSON or event payloads by default.
