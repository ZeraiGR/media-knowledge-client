import AVFoundation
import ImageIO

enum VideoPreviews {
  static func jpeg(path: String, strip: Bool) -> Data? {
    let url: URL
    if path.hasPrefix("/") {
      url = URL(fileURLWithPath: path)
    } else {
      guard let remote = URL(string: path), remote.scheme == "https",
            remote.host == "storage.yandexcloud.net", (remote.port ?? 443) == 443,
            remote.user == nil, remote.password == nil else { return nil }
      url = remote
    }
    let asset = AVURLAsset(url: url)
    let duration = asset.duration.seconds
    guard duration.isFinite, duration > 0 else { return nil }

    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    let size = strip ? 240 : 720
    generator.maximumSize = CGSize(width: size, height: size)
    let tolerance = CMTime(seconds: min(0.5, duration / 16), preferredTimescale: 600)
    generator.requestedTimeToleranceBefore = tolerance
    generator.requestedTimeToleranceAfter = tolerance
    func frame(_ seconds: Double) -> CGImage? {
      try? generator.copyCGImage(at: CMTime(seconds: seconds, preferredTimescale: 600), actualTime: nil)
    }

    let image: CGImage?
    if strip {
      guard let canvas = CGContext(data: nil, width: 800, height: 100, bitsPerComponent: 8,
                                   bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
      for index in 0..<8 {
        guard let sample = frame(duration * (Double(index) + 0.5) / 8) else { return nil }
        let side = min(sample.width, sample.height)
        let crop = CGRect(x: (sample.width - side) / 2, y: (sample.height - side) / 2,
                          width: side, height: side)
        guard let tile = sample.cropping(to: crop) else { return nil }
        canvas.draw(tile, in: CGRect(x: index * 100, y: 0, width: 100, height: 100))
      }
      image = canvas.makeImage()
    } else {
      image = frame(min(1, duration / 2)) ?? frame(0)
    }
    let data = NSMutableData()
    guard let image = image,
          let output = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(output, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
    return CGImageDestinationFinalize(output) ? data as Data : nil
  }
}
