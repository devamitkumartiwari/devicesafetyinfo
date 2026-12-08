import Flutter
import UIKit
import device_safety_info

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  // Lets DeviceSafety.keyboard.blockCustomKeyboards(true) refuse third-party keyboards.
  override func application(
    _ application: UIApplication,
    shouldAllowExtensionPointIdentifier id: UIApplication.ExtensionPointIdentifier
  ) -> Bool {
    DeviceSafetyInfoPlugin.shouldAllowExtension(id)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    // Env demo "Native access": reads a secret with DsiEnv (no Dart involved) and returns only
    // a fingerprint, so the demo can compare it with Dart's read.
    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "EnvDemo") else { return }
    FlutterMethodChannel(name: "device_safety_info_example/env", binaryMessenger: registrar.messenger())
      .setMethodCallHandler { call, result in
        guard call.method == "fingerprint",
              let key = (call.arguments as? [String: Any])?["key"] as? String else {
          return result(FlutterMethodNotImplemented)
        }
        do {
          var bytes = try DsiEnv.secret(key)
          defer { bytes.resetBytes(in: 0..<bytes.count) }
          result(Self.fingerprint(bytes))
        } catch {
          result(FlutterError(code: "env", message: "\(error)", details: nil))
        }
      }
  }

  /// FNV-1a, 32 bit, as 8 hex digits (matches the Dart demo).
  static func fingerprint(_ bytes: Data) -> String {
    var h: UInt32 = 0x811c9dc5
    for b in bytes {
      h = (h ^ UInt32(b)) &* 0x01000193
    }
    return String(format: "%08x", h)
  }
}
