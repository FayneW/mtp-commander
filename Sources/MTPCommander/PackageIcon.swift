import AppKit
import SwiftUI

/// Keep only the pixels needed by visible rows, never a full multi-resolution icon.
actor PackageIcons {
    static let shared = PackageIcons()
    private let cache = NSCache<NSString, CGImage>()

    init() {
        cache.countLimit = 192
        cache.totalCostLimit = 2 * 1024 * 1024
    }

    func clear() { cache.removeAllObjects() }

    func image(path: String, modified: Date, pixels: Int) -> CGImage? {
        guard !Task.isCancelled, pixels > 0 else { return nil }
        let key = "\(pixels):\(modified.timeIntervalSinceReferenceDate):\(path)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        return autoreleasepool {
            let icon = NSWorkspace.shared.icon(forFile: path)
            var rect = CGRect(x: 0, y: 0, width: pixels, height: pixels)
            guard !Task.isCancelled,
                  let source = icon.cgImage(forProposedRect: &rect, context: nil, hints: nil),
                  let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.interpolationQuality = .high
            context.draw(source, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
            guard let image = context.makeImage() else { return nil }
            cache.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
            return image
        }
    }
}

struct PackageIcon: View {
    let item: LocalEntry
    let size: CGFloat
    @Environment(\.displayScale) private var scale
    @State private var bitmap: CGImage?

    var body: some View {
        let pixels = Int((size * scale).rounded(.up))
        Group {
            if let bitmap {
                Image(decorative: bitmap, scale: scale)
                    .renderingMode(.original).resizable().aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "app.dashed").foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .task(id: "\(pixels):\(item.modificationDate.timeIntervalSinceReferenceDate):\(item.id)") {
            let image = await PackageIcons.shared.image(path: item.id, modified: item.modificationDate, pixels: pixels)
            if !Task.isCancelled { bitmap = image }
        }
        .onDisappear { bitmap = nil }
    }
}
