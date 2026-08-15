# Deployment Checklist

Use this checklist for every application suite and repeat it when certificates,
entitlements, installers, expected apps, or protocol ranges change.

## Automated checks

1. Use a platform-specific `SuiteConfiguration` factory.
2. Supply the same `SuiteDeploymentManifest` in every participating app. It
   must list every app and one stable schema owner.
3. Run `SuitePreflight.check` in a deployment diagnostic screen when you need
   to display warnings. Normal direct initialization already rejects unsafe
   findings.
4. Run the doctor against each application project:

   ```sh
   dart run sqlite_loom_suite:sqlite_loom_suite_doctor \
     --project . \
     --apple-group group.example.publisher.shared \
     --android-authority example.publisher.shared.sqlite_loom_suite \
     --shared-path /absolute/local/path/suite.sqlite3
   ```

5. Treat every doctor error as a release blocker. Review warnings in the
   installed application context because Dart cannot prove Windows ACL
   publisher ownership or production signing identities.

## Apple smoke test

1. Install two production-signed apps with the same App Group entitlement.
2. Write in app A and read in app B, then repeat after terminating both apps.
3. Install an intentionally mis-entitled development build and confirm opening
   fails rather than falling back to private storage.
4. Upgrade one app while leaving the other on the oldest supported version.

## Android smoke test

1. Confirm the host provider is exported, bound to one signature-level
   permission, and has URI grants disabled.
2. Install same-certificate host/client builds and exercise values, events,
   acknowledgements, restart persistence, and concurrent calls.
3. Install a differently signed client and confirm access is rejected.
4. Remove the host and confirm clients receive `hostUnavailable` without
   attempting any database fallback.

## Desktop smoke test

1. Install every participating app under the real user/publisher identities.
2. Confirm each app can create, read, lock, and update the same local file.
3. Confirm an unrelated local account/process cannot modify the directory.
4. Confirm the path is not cloud-synchronized, remote, roaming, NFS, or SMB.

## Existing database migration

Keep the suite database separate unless sharing the full domain schema is an
explicit product decision. If migration is intentional, stop every process,
move the database together with any WAL/SHM files using a SQLite-consistent
procedure, assign one schema owner, test every supported old app, and only then
set `allowExistingDatabase: true`.
