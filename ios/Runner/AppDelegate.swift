import Flutter
import UIKit
import UniformTypeIdentifiers

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let exportPicker = ExportFolderPicker()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let exportChannel = FlutterMethodChannel(
      name: "omnipass/saf", binaryMessenger: engineBridge.applicationRegistrar.messenger())
    exportChannel.setMethodCallHandler(exportPicker.handle)
  }
}

/// Selecting a folder gives Dart a chance to check the session before writing.
private final class ExportFolderPicker: NSObject, UIDocumentPickerDelegate {
  private var pending: (name: String, reply: FlutterResult)?
  private var selected: (folder: URL, destination: URL)?
  private var selectedSource: String?
  private var committing = false

  func handle(_ call: FlutterMethodCall, reply: @escaping FlutterResult) {
    let args = call.arguments as? [String: String]
    switch call.method {
    case "chooseDestination":
      guard pending == nil, selected == nil, !committing, let name = args?["name"],
        !name.isEmpty, name != ".", name != "..", !name.contains("/"),
        let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
          .first(where: { $0.activationState == .foregroundActive }),
        var presenter = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController
      else {
        reply(FlutterError(code: "saf_unavailable", message: "无法选择保存位置", details: nil))
        return
      }
      while let next = presenter.presentedViewController { presenter = next }
      pending = (name, reply)
      let picker: UIDocumentPickerViewController
      if #available(iOS 14.0, *) {
        picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
      } else {
        picker = UIDocumentPickerViewController(documentTypes: ["public.folder"], in: .open)
      }
      picker.delegate = self
      presenter.present(picker, animated: true)
    case "writeFile":
      guard let target = selected, target.destination.absoluteString == args?["destination"],
        selectedSource == nil, let source = args?["source"]
      else {
        reply(FlutterError(code: "saf_write", message: "保存位置已失效", details: nil))
        return
      }
      selectedSource = source
      reply(nil)
    case "finishDestination":
      guard let target = selected, target.destination.absoluteString == args?["destination"],
        let source = selectedSource
      else {
        reply(FlutterError(code: "saf_write", message: "文件尚未完成交付", details: nil))
        return
      }
      selected = nil
      selectedSource = nil
      committing = true
      DispatchQueue.global(qos: .userInitiated).async {
        let error = Self.copy(source: source, folder: target.folder, destination: target.destination)
        DispatchQueue.main.async {
          self.committing = false
          reply(error)
        }
      }
    case "discardDestination":
      if selected?.destination.absoluteString == args?["destination"] {
        selected = nil
        selectedSource = nil
      }
      reply(nil)
    default:
      reply(FlutterMethodNotImplemented)
    }
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let request = pending else { return }
    pending = nil
    guard let folder = urls.first else {
      request.reply(nil)
      return
    }
    let destination = folder.appendingPathComponent(request.name)
    selected = (folder, destination)
    request.reply(destination.absoluteString)
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    let reply = pending?.reply
    pending = nil
    reply?(nil)
  }

  private static func copy(source: String, folder: URL, destination: URL) -> FlutterError? {
    guard folder.startAccessingSecurityScopedResource() else {
      return FlutterError(code: "saf_write", message: "无法访问所选目录", details: nil)
    }
    defer { folder.stopAccessingSecurityScopedResource() }
    var coordinationError: NSError?
    var writeError: Error?
    NSFileCoordinator().coordinate(
      writingItemAt: destination, options: [], error: &coordinationError
    ) { target in
      let part = target.deletingLastPathComponent()
        .appendingPathComponent(".omnipass-export-" + UUID().uuidString)
      do {
        try FileManager.default.copyItem(at: URL(fileURLWithPath: source), to: part)
        try FileManager.default.moveItem(at: part, to: target)
      } catch {
        try? FileManager.default.removeItem(at: part)
        writeError = error
      }
    }
    if let error = coordinationError ?? writeError as NSError? {
      return FlutterError(code: "saf_write", message: error.localizedDescription, details: nil)
    }
    return nil
  }
}
