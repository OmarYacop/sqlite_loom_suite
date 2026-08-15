# Contributing

Thank you for improving `sqlite_loom_suite`.

1. Discuss substantial API, schema, protocol, or native-contract changes in a GitHub issue first.
2. Fork the repository and create a focused branch.
3. Run `dart format --output=none --set-exit-if-changed .`, `flutter analyze`, and `flutter test`.
4. Run applicable native tests. Android changes require `example/android/gradlew testDebugUnitTest`; Apple changes require the documented manual App Group procedure when signing is involved.
5. Add deterministic tests and update the relevant guide and changelog.

Released migrations and Android broker operations are compatibility boundaries. Never edit an applied migration or silently change existing wire semantics; add a migration or a negotiated protocol version.

Do not include credentials, signing material, real application identifiers, payload contents, generated build artifacts, or local path overrides. Contributions are accepted under the repository's MIT license.
