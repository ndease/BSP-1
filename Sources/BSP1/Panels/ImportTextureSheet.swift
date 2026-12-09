import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers
import BSPCore

/// Images waiting to be imported, and what to do with them.
struct ImportRequest: Identifiable {
    let id = UUID()
    var urls: [URL]
    /// Preset use, e.g. Flat when dropped on a floor. Nil lets the user choose.
    var usage: ResourceImport.Usage?
    /// Surface in the 3D view the first image was dropped on; it gets the imported texture.
    var target: SurfaceRef?
    /// Called after each successful import (the texture picker uses it to pick the result).
    var onImported: ((String, ResourceImport.Usage) -> Void)?
}

/// A converted graphic ready to write into the WAD.
struct PreparedImport {
    var name: String
    var usage: ResourceImport.Usage
    var data: Data
    var width: Int
    var height: Int
}

/// Reads image files with ImageIO into straight-alpha RGBA, and back into CGImages for previews.
enum ImageLoader {
    static let extensions: Set<String> = ["png", "tga", "bmp", "gif", "jpg", "jpeg", "tif", "tiff", "psd", "webp"]

    static var contentTypes: [UTType] {
        [.png, .bmp, .gif, .jpeg, .tiff, .webP, UTType(filenameExtension: "tga"), UTType(filenameExtension: "psd")].compactMap { $0 }
    }

    static func isImage(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }

    static func load(_ url: URL) -> ResourceImport.Image? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let w = cg.width, h = cg.height
        guard w > 0, h > 0, w <= 4096, h <= 4096, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let ok = buf.withUnsafeMutableBytes { p -> Bool in
            guard let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .none
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        // Un-premultiply so colours under partial alpha stay true.
        for i in stride(from: 0, to: buf.count, by: 4) {
            let a = Int(buf[i + 3])
            guard a > 0, a < 255 else { continue }
            for c in 0..<3 { buf[i + c] = UInt8(min(255, (Int(buf[i + c]) * 255 + a / 2) / a)) }
        }
        return ResourceImport.Image(width: w, height: h, rgba: buf)
    }

    static func cgImage(_ img: ResourceImport.Image) -> CGImage? {
        guard img.width > 0, img.height > 0, let provider = CGDataProvider(data: Data(img.rgba) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: img.width, height: img.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: img.width * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    @MainActor static func chooseImages() -> [URL]? {
        let p = NSOpenPanel()
        p.title = "Import Textures"
        p.message = "Choose PNG, TGA, BMP or other images to convert to the game palette."
        p.prompt = "Import"
        p.allowsMultipleSelection = true
        p.allowedContentTypes = contentTypes
        guard p.runModal() == .OK, !p.urls.isEmpty else { return nil }
        return p.urls
    }

    /// Image file URLs from a drop.
    static func urls(from providers: [NSItemProvider], completion: @escaping @MainActor ([URL]) -> Void) {
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        for p in providers where p.canLoadObject(ofClass: URL.self) {
            group.enter()
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url, isImage(url) { lock.lock(); urls.append(url); lock.unlock() }
                group.leave()
            }
        }
        group.notify(queue: .main) { MainActor.assumeIsolated { completion(urls.sorted { $0.lastPathComponent < $1.lastPathComponent }) } }
    }
}

/// Converts images to the game palette with a live before/after preview, then writes them into
/// the WAD as a wall texture, flat or sprite.
struct ImportTextureSheet: View {
    @ObservedObject var doc: EditorDocument
    var request: ImportRequest
    @Environment(\.dismiss) private var dismiss

    enum FlatFit: String, CaseIterable { case crop = "CROP", stretch = "STRETCH" }

    @State private var index = 0
    @State private var source: ResourceImport.Image?
    @State private var usage: ResourceImport.Usage = .wall
    @State private var name = ""
    @State private var dither = true
    @State private var flatFit = FlatFit.crop
    @State private var leftOffset = 0
    @State private var topOffset = 0
    @State private var converted: ResourceImport.Indexed?
    @State private var originalPreview: CGImage?
    @State private var convertedPreview: CGImage?
    @State private var error: String?
    @State private var imported = 0

    private var url: URL? { index < request.urls.count ? request.urls[index] : nil }
    private var usageLocked: Bool { request.target != nil && index == 0 }

    private struct ConversionKey: Hashable {
        var index: Int, usage: ResourceImport.Usage, dither: Bool, fit: FlatFit, loaded: Bool
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rectangle().fill(Theme.hairline).frame(height: 0.5)
            HStack(alignment: .top, spacing: 0) {
                previews.frame(width: 430).padding(18)
                Rectangle().fill(Theme.hairline).frame(width: 0.5)
                settings.padding(.horizontal, 18).padding(.bottom, 18)
            }
            Rectangle().fill(Theme.hairline).frame(height: 0.5)
            footer
        }
        .frame(width: 820, height: 560)
        .background(Theme.panel)
        .onAppear { load() }
        .task(id: ConversionKey(index: index, usage: usage, dither: dither, fit: flatFit, loaded: source != nil)) { await convert() }
    }

    // MARK: Layout

    private var header: some View {
        HStack(spacing: 10) {
            Circle().fill(Theme.accent).frame(width: 6, height: 6)
            MicroLabel(request.target != nil && index == 0 ? "Import & Apply" : "Import Texture", color: Theme.text, size: 10)
            MicroLabel(url?.lastPathComponent ?? "", color: Theme.textFaint)
            Spacer()
            if request.urls.count > 1 { MicroLabel("\(index + 1) of \(request.urls.count)", color: Theme.textDim) }
        }
        .padding(16)
    }

    private var previews: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                previewBox("Original", originalPreview, size: source.map { "\($0.width)×\($0.height)" })
                previewBox("Game palette", convertedPreview, size: converted.map { "\($0.width)×\($0.height)" })
            }
            if doc.resources.isEmpty {
                note("No IWAD is loaded, so there's no game palette to convert to. Set one in Settings (⌘,).", Theme.danger)
            }
            Text("Colours are matched to the game's 256-colour palette. Dithering mixes neighbouring colours to keep gradients smooth; turn it off for flat, pixel-art colours.")
                .font(Theme.mono(9)).foregroundStyle(Theme.textFaint).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func previewBox(_ title: String, _ img: CGImage?, size: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack { MicroLabel(title, color: Theme.textDim); Spacer(); if let size { MicroLabel(size, color: Theme.textFaint) } }
            ZStack {
                Checkerboard()
                if let img {
                    Image(decorative: img, scale: 1).interpolation(.none).resizable().aspectRatio(contentMode: .fit).padding(8)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: 206, height: 300)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.hairline, lineWidth: 0.5))
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "Use as", trailing: usageLocked ? "Set by drop target" : nil)
            HStack(spacing: 6) {
                ForEach(ResourceImport.Usage.allCases) { u in
                    HardwareKey(title: u.title.uppercased(), led: Theme.accent, active: usage == u, width: 104, height: 30) {
                        if !usageLocked { usage = u }
                    }
                    .opacity(usageLocked && usage != u ? 0.35 : 1)
                }
            }

            SectionHeader(title: "Name", trailing: "8 characters max")
            TextField("NAME", text: $name)
                .textFieldStyle(.plain).font(Theme.mono(13, .semibold))
                .padding(.horizontal, 8).frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 4).fill(Theme.raised))
                .onChange(of: name) { _, n in
                    let up = String(n.uppercased().prefix(8))
                    if up != n { name = up }
                }
            if let problem = ResourceImport.nameProblem(name, usage: usage) { note(problem, Theme.danger).padding(.top, 6) }
            else if let replaces = replacementNote { note(replaces, Theme.thingAmber).padding(.top, 6) }

            SectionHeader(title: "Conversion")
            HStack(spacing: 6) {
                HardwareKey(title: "DITHER", led: Theme.sectorGreen, active: dither, width: 76, height: 28) { dither.toggle() }
                if usage == .flat, let s = source, s.width != 64 || s.height != 64 {
                    Rectangle().fill(Theme.hairline).frame(width: 0.5, height: 22).padding(.horizontal, 4)
                    ForEach(FlatFit.allCases, id: \.self) { f in
                        HardwareKey(title: f.rawValue, active: flatFit == f, width: 72, height: 28) { flatFit = f }
                    }
                    MicroLabel("to 64×64", color: Theme.textFaint)
                }
            }
            if usage == .sprite {
                SectionHeader(title: "Offsets", trailing: "Where the image hangs from the thing")
                HStack(spacing: 10) {
                    ScrubField(label: "X", value: leftOffset, step: 1) { leftOffset = $0 }.frame(width: 120)
                    ScrubField(label: "Y", value: topOffset, step: 1) { topOffset = $0 }.frame(width: 120)
                }
                Text("X is the centre column; Y is how far the image rises above the floor.")
                    .font(Theme.mono(9)).foregroundStyle(Theme.textFaint).padding(.top, 4)
            }

            let warnings = converted.map { ResourceImport.vanillaWarnings(width: $0.width, height: $0.height, usage: usage, transparent: $0.hasTransparency) } ?? []
            if !warnings.isEmpty {
                SectionHeader(title: "Vanilla compatibility")
                VStack(alignment: .leading, spacing: 5) { ForEach(warnings, id: \.self) { note($0, Theme.thingAmber) } }
            }
            if let error { note(error, Theme.danger).padding(.top, 10) }
            Spacer(minLength: 0)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if imported > 0 { MicroLabel("\(imported) imported", color: Theme.sectorGreen) }
            Spacer()
            HardwareKey(title: request.urls.count > 1 && index < request.urls.count - 1 ? "STOP" : "CANCEL", width: 76, height: 30) { dismiss() }
            if request.urls.count > 1 && index < request.urls.count - 1 {
                HardwareKey(title: "SKIP", width: 64, height: 30) { next() }
            }
            HardwareKey(title: request.target != nil && index == 0 ? "IMPORT & APPLY" : "IMPORT", led: Theme.accent, active: canImport,
                        width: request.target != nil && index == 0 ? 124 : 84, height: 30) { performImport() }
                .keyboardShortcut(.defaultAction)
                .disabled(!canImport)
        }
        .padding(14)
    }

    private func note(_ text: String, _ color: Color) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Circle().fill(color).frame(width: 5, height: 5).padding(.top, 4)
            Text(text).font(Theme.mono(9.5)).foregroundStyle(color == Theme.danger ? color : Theme.textDim)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var replacementNote: String? {
        let n = name.uppercased()
        switch usage {
        case .wall: return doc.resources.hasTexture(n) ? "Replaces the existing texture \(n)" : nil
        case .flat: return doc.resources.hasFlat(n) ? "Replaces the existing flat \(n)" : nil
        case .sprite:
            guard n.count >= 5 else { return nil }
            let prefix = String(n.prefix(4))
            if let user = GameConfig.thingsByType.values.sorted(by: { $0.type < $1.type }).first(where: { $0.sprite?.hasPrefix(prefix) == true }) {
                return "Replaces \(prefix) frames, used by \(user.name)"
            }
            return "No thing uses the \(prefix) sprite, so it won't appear unless a DeHackEd patch uses it"
        }
    }

    private var canImport: Bool {
        converted != nil && ResourceImport.nameProblem(name, usage: usage) == nil && !doc.resources.isEmpty
    }

    // MARK: Actions

    private func load() {
        error = nil
        converted = nil; convertedPreview = nil; originalPreview = nil
        guard let url else { dismiss(); return }
        guard let img = ImageLoader.load(url) else {
            source = nil
            error = "Couldn't read \(url.lastPathComponent) as an image (4096×4096 at most)"
            return
        }
        source = img
        originalPreview = ImageLoader.cgImage(img)
        name = ResourceImport.suggestedName(fromFile: url.lastPathComponent)
        if let u = request.usage {
            usage = u
        } else if index == 0 {
            // First image: 64×64 is almost always meant as a flat. Later images keep the last choice.
            usage = img.width == 64 && img.height == 64 ? .flat : .wall
        }
        leftOffset = img.width / 2
        topOffset = img.height
    }

    private func convert() async {
        guard let src = source else { return }
        let usage = usage, dither = dither, fit = flatFit
        let palette = doc.resources.palette
        let result = await Task.detached(priority: .userInitiated) { () -> (ResourceImport.Indexed, CGImage?) in
            var img = src
            if usage == .flat, img.width != 64 || img.height != 64 {
                img = fit == .crop ? ResourceImport.cropped(img, toFill: 64, 64) : ResourceImport.resampled(img, width: 64, height: 64)
            }
            let ix = ResourceImport.quantize(img, palette: palette, dither: dither)
            return (ix, ImageLoader.cgImage(ResourceImport.preview(ix, palette: palette)))
        }.value
        if Task.isCancelled { return }
        converted = result.0
        convertedPreview = result.1
        if usage != .flat, result.0.width > ResourceImport.maxPatchSize || result.0.height > ResourceImport.maxPatchSize {
            error = "Images must be at most \(ResourceImport.maxPatchSize)×\(ResourceImport.maxPatchSize) for walls and sprites"
            converted = nil
        } else {
            error = nil
        }
    }

    private func performImport() {
        guard canImport, let ix = converted else { return }
        let n = name.uppercased()
        do {
            let data: Data
            switch usage {
            case .flat: data = try ResourceImport.encodeFlat(ix, palette: doc.resources.palette)
            case .wall: data = try ResourceImport.encodePatch(ix)
            case .sprite: data = try ResourceImport.encodePatch(ix, leftOffset: leftOffset, topOffset: topOffset)
            }
            let g = PreparedImport(name: n, usage: usage, data: data, width: ix.width, height: ix.height)
            let target = index == 0 ? request.target : nil
            if let message = doc.importGraphic(g, applyTo: target) { error = message; return }
            imported += 1
            request.onImported?(n, usage)
            next()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func next() {
        if index + 1 < request.urls.count { index += 1; load() } else { dismiss() }
    }
}

/// Grey checkerboard behind previews so transparent pixels read as transparent.
private struct Checkerboard: View {
    var body: some View {
        Canvas { ctx, size in
            let s: CGFloat = 8
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.16)))
            var y: CGFloat = 0, row = 0
            while y < size.height {
                var x: CGFloat = row % 2 == 0 ? 0 : s
                while x < size.width {
                    ctx.fill(Path(CGRect(x: x, y: y, width: s, height: s)), with: .color(Color(white: 0.21)))
                    x += 2 * s
                }
                y += s; row += 1
            }
        }
    }
}
