import Foundation

/// An 8-bit RGBA image decoded from WAD graphics.
public struct Picture: Sendable {
    public var width: Int
    public var height: Int
    public var leftOffset: Int
    public var topOffset: Int
    /// RGBA8, premultiplied is not needed since alpha is 0 or 255.
    public var rgba: [UInt8]
    /// Palette indices (-1 = transparent), handy for software lighting.
    public var indices: [Int16]

    public init(width: Int, height: Int, leftOffset: Int = 0, topOffset: Int = 0) {
        self.width = width; self.height = height
        self.leftOffset = leftOffset; self.topOffset = topOffset
        rgba = [UInt8](repeating: 0, count: width * height * 4)
        indices = [Int16](repeating: -1, count: width * height)
    }
}

public struct TextureDef: Sendable, Hashable {
    public struct PatchRef: Sendable, Hashable { public var x: Int; public var y: Int; public var patch: String }
    public var name: String
    public var width: Int
    public var height: Int
    public var patches: [PatchRef]
}

/// Merged view of graphics resources across a stack of WADs (IWAD first, PWADs after).
public final class ResourceManager: @unchecked Sendable {
    public private(set) var wads: [WadFile]
    public private(set) var palette: [(UInt8, UInt8, UInt8)] = []
    public private(set) var colormap: Data = Data()
    public private(set) var textureDefs: [String: TextureDef] = [:]
    public private(set) var textureNames: [String] = []
    public private(set) var flatNames: [String] = []
    private var flatLumps: [String: Data] = [:]
    private var spriteLumps: [String: Data] = [:]
    private var patchLumps: [String: Data] = [:]
    private var cache: [String: Picture] = [:]
    private let lock = NSLock()

    public static let empty = ResourceManager(wads: [])

    public init(wads: [WadFile]) {
        self.wads = wads
        rebuild()
    }

    public var isEmpty: Bool { textureNames.isEmpty && flatNames.isEmpty }

    private func rebuild() {
        palette = []
        if let pal = wads.reversed().lazy.compactMap({ $0.lump(named: "PLAYPAL") }).first, pal.data.count >= 768 {
            let b = [UInt8](pal.data.prefix(768))
            palette = (0..<256).map { (b[$0 * 3], b[$0 * 3 + 1], b[$0 * 3 + 2]) }
        } else {
            palette = (0..<256).map { (UInt8($0), UInt8($0), UInt8($0)) }
        }
        colormap = wads.reversed().lazy.compactMap({ $0.lump(named: "COLORMAP") }).first?.data ?? Data()

        // Patches: everything is fair game by name (P_START optional in PWADs).
        for wad in wads {
            for l in wad.lumps where !l.data.isEmpty { patchLumps[l.name] = l.data }
        }
        // Flats & sprites by marker ranges.
        var flatOrder: [String] = []
        for wad in wads {
            for l in wad.lumps(between: ["F_START", "FF_START", "F1_START", "F2_START", "F3_START"], and: ["F_END", "FF_END", "F1_END", "F2_END", "F3_END"]) {
                if flatLumps[l.name] == nil { flatOrder.append(l.name) }
                flatLumps[l.name] = l.data
            }
            for l in wad.lumps(between: ["S_START", "SS_START"], and: ["S_END", "SS_END"]) {
                spriteLumps[l.name] = l.data
            }
        }
        flatNames = flatOrder.filter { flatLumps[$0]?.count ?? 0 >= 4096 }

        // Textures: later WADs' TEXTURE lumps replace earlier ones by name.
        var order: [String] = []
        for wad in wads {
            guard let pnames = wad.lump(named: "PNAMES") ?? wads.lazy.compactMap({ $0.lump(named: "PNAMES") }).last else { continue }
            let names = Self.parsePNames(pnames.data)
            for tl in ["TEXTURE1", "TEXTURE2"] {
                guard let lump = wad.lump(named: tl) else { continue }
                for def in Self.parseTextures(lump.data, pnames: names) {
                    if textureDefs[def.name] == nil { order.append(def.name) }
                    textureDefs[def.name] = def
                }
            }
        }
        textureNames = order
    }

    static func parsePNames(_ d: Data) -> [String] {
        guard d.count >= 4 else { return [] }
        let r = ByteReader(d)
        let n = Int(r.i32(at: 0))
        return (0..<max(0, min(n, (d.count - 4) / 8))).map { r.string(at: 4 + $0 * 8, length: 8) }
    }

    static func parseTextures(_ d: Data, pnames: [String]) -> [TextureDef] {
        guard d.count >= 4 else { return [] }
        let r = ByteReader(d)
        let n = Int(r.i32(at: 0))
        var out: [TextureDef] = []
        for i in 0..<max(0, n) {
            guard 4 + i * 4 + 4 <= d.count else { break }
            let o = Int(r.i32(at: 4 + i * 4))
            guard o + 22 <= d.count else { continue }
            let name = r.string(at: o, length: 8)
            let w = Int(r.i16(at: o + 12)), h = Int(r.i16(at: o + 14))
            let pc = Int(r.i16(at: o + 20))
            var patches: [TextureDef.PatchRef] = []
            for p in 0..<max(0, pc) {
                let po = o + 22 + p * 10
                guard po + 10 <= d.count else { break }
                let idx = Int(r.i16(at: po + 4))
                guard idx >= 0, idx < pnames.count else { continue }
                patches.append(.init(x: Int(r.i16(at: po)), y: Int(r.i16(at: po + 2)), patch: pnames[idx]))
            }
            out.append(TextureDef(name: name, width: w, height: h, patches: patches))
        }
        return out
    }

    // MARK: Decoding

    @inline(__always) private func put(_ pic: inout Picture, _ x: Int, _ y: Int, _ idx: UInt8) {
        guard x >= 0, y >= 0, x < pic.width, y < pic.height else { return }
        let o = y * pic.width + x
        let c = palette[Int(idx)]
        pic.rgba[o * 4] = c.0; pic.rgba[o * 4 + 1] = c.1; pic.rgba[o * 4 + 2] = c.2; pic.rgba[o * 4 + 3] = 255
        pic.indices[o] = Int16(idx)
    }

    /// Decodes a Doom-format column picture (patch or sprite).
    public func decodePatch(_ d: Data) -> Picture? {
        guard d.count >= 8 else { return nil }
        let r = ByteReader(d)
        let w = Int(r.i16(at: 0)), h = Int(r.i16(at: 2))
        guard w > 0, h > 0, w <= 4096, h <= 4096, d.count >= 8 + w * 4 else { return nil }
        var pic = Picture(width: w, height: h, leftOffset: Int(r.i16(at: 4)), topOffset: Int(r.i16(at: 6)))
        blitPatch(d, into: &pic, x0: 0, y0: 0)
        return pic
    }

    private func blitPatch(_ d: Data, into pic: inout Picture, x0: Int, y0: Int) {
        let r = ByteReader(d)
        let w = Int(r.i16(at: 0))
        guard w > 0, d.count >= 8 + w * 4 else { return }
        for col in 0..<w {
            var o = Int(r.i32(at: 8 + col * 4))
            var top = -1
            while o >= 0 && o < d.count {
                let delta = Int(r.u8(at: o))
                if delta == 0xFF { break }
                top = delta <= top ? top + delta : delta // tall-patch support
                guard o + 2 < d.count else { break }
                let len = Int(r.u8(at: o + 1))
                guard o + 3 + len <= d.count else { break }
                for k in 0..<len { put(&pic, x0 + col, y0 + top + k, r.u8(at: o + 3 + k)) }
                o += len + 4
            }
        }
    }

    public func texture(_ name: String) -> Picture? {
        let key = "T:" + name.uppercased()
        lock.lock(); defer { lock.unlock() }
        if let c = cache[key] { return c }
        guard let def = textureDefs[name.uppercased()], def.width > 0, def.height > 0 else { return nil }
        var pic = Picture(width: def.width, height: def.height)
        for p in def.patches {
            guard let d = patchLumps[p.patch] else { continue }
            blitPatch(d, into: &pic, x0: p.x, y0: p.y)
        }
        cache[key] = pic
        return pic
    }

    public func flat(_ name: String) -> Picture? {
        let key = "F:" + name.uppercased()
        lock.lock(); defer { lock.unlock() }
        if let c = cache[key] { return c }
        guard let d = flatLumps[name.uppercased()], d.count >= 4096 else { return nil }
        var pic = Picture(width: 64, height: 64)
        let bytes = [UInt8](d.prefix(4096))
        for i in 0..<4096 { put(&pic, i % 64, i / 64, bytes[i]) }
        cache[key] = pic
        return pic
    }

    /// Finds a sprite for "PREFIX+FRAME" (e.g. "POSSA"), preferring the front-facing rotation.
    public func sprite(_ frame: String) -> Picture? {
        let key = "S:" + frame
        lock.lock(); defer { lock.unlock() }
        if let c = cache[key] { return c }
        let candidates = [frame + "1", frame + "0"]
        var data: Data? = candidates.lazy.compactMap { self.spriteLumps[$0] }.first
        if data == nil {
            // Mirrored pairs such as POSSA2A8 or frame-combined names.
            data = spriteLumps.first(where: { $0.key.hasPrefix(frame) && $0.key.count >= 6 })?.value
        }
        guard let d = data else { return nil }
        lock.unlock()
        let pic = decodePatch(d)
        lock.lock()
        cache[key] = pic
        return pic
    }

    public func hasTexture(_ name: String) -> Bool { textureDefs[name.uppercased()] != nil }
    public func hasFlat(_ name: String) -> Bool { flatLumps[name.uppercased()] != nil }

    /// Average color of a flat, for quick sector shading in 2D.
    public func averageColor(ofFlat name: String) -> (Double, Double, Double)? {
        guard let p = flat(name) else { return nil }
        var r = 0.0, g = 0.0, b = 0.0
        let n = Double(p.width * p.height)
        for i in 0..<(p.width * p.height) {
            r += Double(p.rgba[i * 4]); g += Double(p.rgba[i * 4 + 1]); b += Double(p.rgba[i * 4 + 2])
        }
        return (r / n / 255, g / n / 255, b / n / 255)
    }
}
