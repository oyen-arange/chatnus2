import Flutter
import Photos
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var filesPicker: FilesPicker?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    // The part of Android's channel (MainActivity.kt) that iOS has.
    FlutterMethodChannel(
      name: "motive/media", binaryMessenger: engineBridge.applicationRegistrar.messenger()
    ).setMethodCallHandler { [weak self] call, result in
      let args = call.arguments as? [String: Any]
      let file = (args?["path"] as? String).map { URL(fileURLWithPath: $0) }
      switch call.method {
      case "saveMedia":
        guard let self, let file, let mime = args?["mime"] as? String else { break }
        if mime.hasPrefix("image/") || mime.hasPrefix("video/") {
          self.saveToPhotos(file, video: mime.hasPrefix("video/"), result)
        } else {
          self.saveToFiles(file, result)
        }
        return
      case "share":
        guard let self, let file else { break }
        self.present(UIActivityViewController(activityItems: [file], applicationActivities: nil), result)
        return
      case "openUrl":
        guard let s = call.arguments as? String, let url = URL(string: s), url.scheme == "https" else { break }
        UIApplication.shared.open(url) { opened in
          result(opened ? nil : FlutterError(code: "openUrl", message: "no app opens the link", details: nil))
        }
        return
      case "keepAwake":
        UIApplication.shared.isIdleTimerDisabled = call.arguments as? Bool == true
        result(nil)
        return
      default:
        result(FlutterMethodNotImplemented)
        return
      }
      result(FlutterError(code: call.method, message: "bad arguments", details: nil))
    }
  }

  /// Adds the file to the photo library as it is, and answers "Photos".
  private func saveToPhotos(_ file: URL, video: Bool, _ result: @escaping FlutterResult) {
    PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
      guard status == .authorized || status == .limited else {
        DispatchQueue.main.async {
          result(FlutterError(code: "save", message: "CatsLoveCut may not add to Photos. Allow it in Settings.", details: nil))
        }
        return
      }
      PHPhotoLibrary.shared().performChanges {
        PHAssetCreationRequest.forAsset().addResource(with: video ? .video : .photo, fileURL: file, options: nil)
      } completionHandler: { saved, error in
        DispatchQueue.main.async {
          result(saved ? "Photos" : FlutterError(code: "save", message: error?.localizedDescription ?? "Photos refused the file", details: nil))
        }
      }
    }
  }

  /// Asks where in Files a copy goes, and answers "Files", or nil when cancelled.
  private func saveToFiles(_ file: URL, _ result: @escaping FlutterResult) {
    let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
    // The picker holds its delegate weakly.
    filesPicker = FilesPicker { [weak self] saved in
      self?.filesPicker = nil
      result(saved ? "Files" : nil)
    }
    picker.delegate = filesPicker
    present(picker) { if $0 != nil { result($0) } }
  }

  /// Shows `controller` over the app and answers nil, or an error without a window.
  private func present(_ controller: UIViewController, _ result: @escaping FlutterResult) {
    let scene = UIApplication.shared.connectedScenes.first { $0 is UIWindowScene } as? UIWindowScene
    guard let root = scene?.windows.first(where: \.isKeyWindow)?.rootViewController else {
      result(FlutterError(code: "present", message: "no window to show it in", details: nil))
      return
    }
    // An iPad shows the share sheet as a popover, which needs a place to point at.
    if let popover = controller.popoverPresentationController {
      popover.sourceView = root.view
      popover.sourceRect = CGRect(x: root.view.bounds.midX, y: root.view.bounds.maxY - 1, width: 1, height: 1)
    }
    root.present(controller, animated: true) { result(nil) }
  }
}

/// Tells how the Files picker closed.
private class FilesPicker: NSObject, UIDocumentPickerDelegate {
  private let done: (Bool) -> Void

  init(done: @escaping (Bool) -> Void) { self.done = done }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { done(true) }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { done(false) }
}
