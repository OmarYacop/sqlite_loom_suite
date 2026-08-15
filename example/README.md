# sqlite_loom_suite_example

This runnable neutral example opens two logical applications,
`example.publisher.app_a` and `example.publisher.app_b`, against one local
suite database. App A writes a namespaced value and publishes an event; App B
reads both and displays the result with suite health diagnostics.

The default entry point injects a desktop-friendly FFI database factory and
application-support path so it can demonstrate direct sharing in one process.

Android also includes two independently installable flavors that exercise the
real signature-protected broker. Install and launch the host first, then the
client (both debug builds use the same signing key):

```sh
flutter run --flavor host --target lib/android_host.dart
flutter run --flavor client --target lib/android_client.dart
```

The host owns the private database and provider. The client has no database
path and communicates only through `AndroidBrokerTransport`.
