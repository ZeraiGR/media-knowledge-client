import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var videoChannel: FlutterMethodChannel?
  private var playerOwnsFullscreen = false
  private var enteringFullscreen = false

  @objc private func didEnterFullscreen() {
    guard enteringFullscreen else { return }
    enteringFullscreen = false
    if !playerOwnsFullscreen { toggleFullScreen(nil) }
  }

  @objc private func didExitFullscreen() {
    enteringFullscreen = false
    playerOwnsFullscreen = false
    videoChannel?.invokeMethod("exitFullscreen", arguments: nil)
  }

  private func configureVideo(_ messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: "media_knowledge/downloads", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        guard call.method == "free" else { result(FlutterMethodNotImplemented); return }
        let attributes = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory())
        result(attributes?[.systemFreeSize] as? NSNumber)
      }
    let previews = FlutterMethodChannel(name: "media_knowledge/cover", binaryMessenger: messenger)
    let queue = DispatchQueue(label: "media_knowledge.previews", qos: .utility)
    previews.setMethodCallHandler { call, result in
      guard (call.method == "preview" || call.method == "strip"),
            let path = call.arguments as? String else { return result(FlutterMethodNotImplemented) }
      let strip = call.method == "strip"
      queue.async {
        let data = autoreleasepool { VideoPreviews.jpeg(path: path, strip: strip) }
        DispatchQueue.main.async { result(data.map { FlutterStandardTypedData(bytes: $0) }) }
      }
    }

    videoChannel = FlutterMethodChannel(name: "media_knowledge/video", binaryMessenger: messenger)
    videoChannel?.setMethodCallHandler { [weak self] call, result in
      guard let self = self, call.method == "fullscreen", let enter = call.arguments as? Bool
      else { return result(FlutterMethodNotImplemented) }
      if enter && !self.styleMask.contains(.fullScreen) && !self.enteringFullscreen {
        self.playerOwnsFullscreen = true
        self.enteringFullscreen = true
        self.toggleFullScreen(nil)
      } else if !enter && self.playerOwnsFullscreen {
        self.playerOwnsFullscreen = false
        if !self.enteringFullscreen && self.styleMask.contains(.fullScreen) {
          self.toggleFullScreen(nil)
        }
      }
      result(nil)
    }
    NotificationCenter.default.addObserver(self, selector: #selector(didEnterFullscreen),
        name: NSWindow.didEnterFullScreenNotification, object: self)
    NotificationCenter.default.addObserver(self, selector: #selector(didExitFullscreen),
        name: NSWindow.didExitFullScreenNotification, object: self)
  }

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    configureVideo(flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
    title = "Media Knowledge"
    minSize = NSSize(width: 760, height: 560)
    if let area = screen?.visibleFrame {
      setFrame(NSRect(x: area.minX, y: area.minY, width: min(1360, area.width),
                      height: min(860, area.height)), display: true)
      center()
    }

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
