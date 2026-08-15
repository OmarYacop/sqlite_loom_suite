import Cocoa
import FlutterMacOS

public class SqliteLoomSuitePlugin: NSObject, FlutterPlugin {
  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "dev.omaryacop/sqlite_loom_suite", binaryMessenger: registrar.messenger)
    let instance = SqliteLoomSuitePlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "resolveAppleAppGroup":
      guard
        let arguments = call.arguments as? [String: Any],
        let identifier = arguments["identifier"] as? String,
        !identifier.isEmpty,
        let container = FileManager.default.containerURL(
          forSecurityApplicationGroupIdentifier: identifier
        )
      else {
        result(FlutterError(
          code: "storage_unavailable",
          message: "App Group container unavailable; verify the identifier and entitlement",
          details: nil
        ))
        return
      }
      do {
        let support = container
          .appendingPathComponent("Library", isDirectory: true)
          .appendingPathComponent("Application Support", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        guard FileManager.default.isWritableFile(atPath: support.path) else {
          throw CocoaError(.fileWriteNoPermission)
        }
        result(container.path)
      } catch {
        result(FlutterError(
          code: "storage_unavailable",
          message: "App Group container is not writable",
          details: nil
        ))
      }
    case "postInvalidation":
      guard
        let arguments = call.arguments as? [String: Any],
        let suiteId = arguments["suiteId"] as? String
      else {
        result(FlutterError(code: "invalid_configuration", message: "Missing suiteId", details: nil))
        return
      }
      let name = CFNotificationName("dev.omaryacop.sqlite_loom_suite.\(suiteId)" as CFString)
      CFNotificationCenterPostNotification(
        CFNotificationCenterGetDarwinNotifyCenter(), name, nil, nil, true
      )
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
