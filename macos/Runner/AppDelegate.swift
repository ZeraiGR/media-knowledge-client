import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  private var links: FlutterMethodChannel?
  private var pendingLink: String?

  override func applicationDidFinishLaunching(_ notification: Notification) {
    super.applicationDidFinishLaunching(notification)
    guard let view = mainFlutterWindow?.contentViewController as? FlutterViewController else { return }
    links = FlutterMethodChannel(name: "media_knowledge/links", binaryMessenger: view.engine.binaryMessenger)
    links?.setMethodCallHandler { [weak self, weak view] call, result in
      switch call.method {
      case "take":
        result(self?.pendingLink)
        self?.pendingLink = nil
      case "share":
        guard let text = call.arguments as? String, let anchor = view?.view else {
          return result(FlutterError(code: "unavailable", message: nil, details: nil))
        }
        let picker = NSSharingServicePicker(items: [text])
        let rect = NSRect(x: anchor.bounds.midX, y: anchor.bounds.midY, width: 1, height: 1)
        picker.show(relativeTo: rect, of: anchor, preferredEdge: .minY)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    if pendingLink != nil { links?.invokeMethod("incoming", arguments: nil) }
  }

  override func application(_ application: NSApplication, open urls: [URL]) {
    guard let url = urls.first, url.scheme == "mediaknowledge" else { return }
    pendingLink = url.absoluteString
    links?.invokeMethod("incoming", arguments: nil)
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
