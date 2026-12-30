import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    NSLog("MainFlutterWindow awakeFromNib called")
    let flutterViewController = FlutterViewController()
    NSLog("FlutterViewController created")
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    // NSWindow.SharingType.none cannot prevent capture on current macOS.
    let secureChannel = FlutterMethodChannel(
      name: "omnipass/secure_screen",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    secureChannel.setMethodCallHandler { call, result in
      if call.method == "supportsCaptureGuard" {
        result(false)
        return
      }
      guard call.method == "setSecure" else {
        result(FlutterMethodNotImplemented)
        return
      }
      let args = call.arguments as? [String: Any]
      let enabled = (args?["enabled"] as? Bool) ?? false
      if enabled {
        result(FlutterError(code: "capture_unsupported",
                            message: "macOS 不支持此截屏保护", details: nil))
      } else {
        result(nil)
      }
    }

    super.awakeFromNib()
    NSLog("MainFlutterWindow awakeFromNib completed")
  }
}
