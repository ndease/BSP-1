import AppKit
import CoreGraphics
import BSPCore

extension BSPCore.Picture {
    func makeCGImage() -> CGImage? {
        guard width > 0, height > 0 else { return nil }
        let data = Data(rgba) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

/// CGImage cache for textures, flats and sprites shown in the UI.
@MainActor final class ImageCache {
    static let shared = ImageCache()
    private var images: [String: CGImage] = [:]
    private var misses = Set<String>()

    func reset() { images.removeAll(); misses.removeAll() }

    func texture(_ name: String, _ res: ResourceManager) -> CGImage? {
        get("T" + name) { res.texture(name) }
    }

    func flat(_ name: String, _ res: ResourceManager) -> CGImage? {
        get("F" + name) { res.flat(name) }
    }

    func sprite(_ frame: String, _ res: ResourceManager) -> CGImage? {
        get("S" + frame) { res.sprite(frame) }
    }

    /// Texture or flat, whichever exists.
    func any(_ name: String, _ res: ResourceManager) -> CGImage? {
        texture(name, res) ?? flat(name, res)
    }

    private func get(_ key: String, _ make: () -> BSPCore.Picture?) -> CGImage? {
        if let i = images[key] { return i }
        if misses.contains(key) { return nil }
        guard let img = make()?.makeCGImage() else { misses.insert(key); return nil }
        images[key] = img
        return img
    }
}
