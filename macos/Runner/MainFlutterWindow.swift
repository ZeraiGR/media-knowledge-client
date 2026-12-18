import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()

    // The S3 helper starts the executable directly to pipe the signed URL.
    if ProcessInfo.processInfo.environment["MK_S3_PROBE"] == "1" {
      collectionBehavior.formUnion([.moveToActiveSpace, .fullScreenAuxiliary])
      DispatchQueue.main.async {
        self.makeKeyAndOrderFront(nil)
        NSRunningApplication.current.activate(options: [.activateIgnoringOtherApps])
      }
    }
  }
}
