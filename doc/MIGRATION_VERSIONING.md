# Migration and Versioning

## Version axes

Package version, suite schema version, and broker protocol version are independent:

- Package versions follow semantic versioning for Dart/native API compatibility.
- Schema versions are positive SQLite Loom migration numbers.
- Protocol versions describe behavior shared across processes and Android IPC.

Each app declares an inclusive `SuiteProtocolRange`. The host stores the active schema and protocol in `suite_metadata`. A direct client reads this metadata before applying its known migrations; a broker client handshakes before using services. An incompatible app receives `SuiteFailureCode.incompatible` instead of continuing into unknown tables/columns.

## Migration rules

1. Never edit, renumber, or reuse a published migration. SQLite Loom checks released migration identity.
2. Prefer additive tables, nullable columns, indexes, or new normalized relations.
3. Separate a destructive cleanup into a later major protocol/schema epoch after every supported app understands the replacement.
4. Keep defaults meaningful to older readers and avoid changing existing column semantics in place.
5. Add deterministic migration tests from every historical schema version.
6. Verify multi-connection startup; only the Apple/desktop direct processes or Android host migrate, while SQLite transactions and the bounded busy timeout serialize contenders.
7. Declare one stable schema owner in `SuiteDeploymentManifest`. The first
   declared owner is persisted and conflicting declarations fail closed.
8. Do not point the suite at an existing application database. Adoption
   requires the explicit `allowExistingDatabase: true` acknowledgement and a
   product-level migration plan.

## Upgrade sequence

For a backward-compatible feature, ship code that can read the old representation, add the new schema, then begin writing the new representation. A later release may stop writing the old representation only after the declared compatibility window closes.

When a host protocol must change, add a new broker operation/version, keep the old operation during the support window, and negotiate the highest mutually supported protocol. Do not let a new host return a new-shaped bundle under an old operation without negotiation.

## Downgrades

An older app that sees a newer schema/protocol fails closed with an incompatibility result. It must not attempt rollback, delete the database, or guess at new SQL. Rollback migrations are not a recovery mechanism for mixed installed app versions.

## Backup and ownership

The package does not provide cross-device backup. Publisher-shared containers may be user-clearable or removed when the owning app/publisher group is fully uninstalled. If consumers add backup, snapshot SQLite consistently and never copy only the main file while WAL transactions may be pending.
