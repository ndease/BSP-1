import Foundation

/// Turns ordinary images into Doom graphics and writes them into a WAD.
///
/// Images are matched to the game palette (optionally with Floyd–Steinberg dithering), then
/// encoded as a column-based patch (walls, sprites) or a raw 64×64 flat. Wall textures get a
/// PNAMES entry and a single-patch TEXTURE1 entry; patches, flats and sprites go between
/// PP_START/PP_END, FF_START/FF_END and SS_START/SS_END.
public enum ResourceImport {

    public enum Usage: String, CaseIterable, Sendable, Identifiable {
        case wall, flat, sprite
        public var id: String { rawValue }
        public var title: String {
            switch self { case .wall: "Wall Texture"; case .flat: "Flat"; case .sprite: "Sprite" }
        }
    }

    /// Straight-alpha RGBA8 image.
    public struct Image: Sendable, Hashable {
        public var width: Int
        public var height: Int
        public var rgba: [UInt8]
        public init(width: Int, height: Int, rgba: [UInt8]) {
            self.width = width; self.height = height; self.rgba = rgba
        }
    }

    /// Palette-indexed image; -1 is transparent.
    public struct Indexed: Sendable, Hashable {
        public var width: Int
        public var height: Int
        public var indices: [Int16]
        public var hasTransparency: Bool { indices.contains(-1) }
    }

    public enum ImportError: Error, LocalizedError, Equatable {
        case badName(String)
        case badSize(String)
        public var errorDescription: String? {
            switch self { case .badName(let s), .badSize(let s): return s }
        }
    }

    public static let maxPatchSize = 1024

    // MARK: Names

    /// Characters Doom lump names may use.
    static let nameCharacters = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-[]\\")

    /// A lump name suggested from a file name: upper-case, valid characters, at most 8.
    public static func suggestedName(fromFile file: String) -> String {
        let base = (file as NSString).deletingPathExtension.uppercased()
        let cleaned = base.map { nameCharacters.contains($0) ? $0 : "_" }
        let s = String(cleaned.prefix(8))
        return s.isEmpty ? "NEWTEX" : s
    }

    /// Nil when the name is usable for `usage`, else why not.
    public static func nameProblem(_ name: String, usage: Usage) -> String? {
        let n = name.uppercased()
        if n.isEmpty { return "Enter a name" }
        if n.count > 8 { return "Names are at most 8 characters" }
        if n.contains(where: { !nameCharacters.contains($0) }) { return "Use letters, digits, _ - [ ] \\" }
        if n == "-" { return "\"-\" means no texture" }
        if usage == .sprite {
            // XXXXFR or XXXXFRFR: 4-character prefix, frame letter, rotation 0–8 (optionally a mirrored pair).
            let c = Array(n)
            func frame(_ ch: Character) -> Bool { ("A"..."Z").contains(ch) || "[\\]".contains(ch) }
            func rot(_ ch: Character) -> Bool { ("0"..."8").contains(ch) }
            let ok = (c.count == 6 && frame(c[4]) && rot(c[5])) ||
                     (c.count == 8 && frame(c[4]) && rot(c[5]) && frame(c[6]) && rot(c[7]) && c[5] != "0" && c[7] != "0")
            if !ok { return "Sprite names are a 4-character prefix, a frame letter and a rotation, e.g. BAR1A0" }
        }
        if [ "PLAYPAL", "COLORMAP", "PNAMES", "TEXTURE1", "TEXTURE2", "ENDOOM", "DEMO1" ].contains(n) || n.hasSuffix("_START") || n.hasSuffix("_END") {
            return "\(n) is a reserved lump name"
        }
        return nil
    }

    // MARK: Resampling

    /// Bilinear resample (alpha-aware), for fitting flats to 64×64.
    public static func resampled(_ img: Image, width w: Int, height h: Int) -> Image {
        guard img.width > 0, img.height > 0, w > 0, h > 0 else { return Image(width: w, height: h, rgba: [UInt8](repeating: 0, count: max(0, w * h * 4))) }
        if img.width == w && img.height == h { return img }
        var out = [UInt8](repeating: 0, count: w * h * 4)
        let sx = Double(img.width) / Double(w), sy = Double(img.height) / Double(h)
        for y in 0..<h {
            let fy = max(0, (Double(y) + 0.5) * sy - 0.5)
            let y0 = min(img.height - 1, Int(fy)), y1 = min(img.height - 1, y0 + 1)
            let ty = fy - Double(y0)
            for x in 0..<w {
                let fx = max(0, (Double(x) + 0.5) * sx - 0.5)
                let x0 = min(img.width - 1, Int(fx)), x1 = min(img.width - 1, x0 + 1)
                let tx = fx - Double(x0)
                var acc = [0.0, 0.0, 0.0, 0.0]
                for (px, py, wt) in [(x0, y0, (1 - tx) * (1 - ty)), (x1, y0, tx * (1 - ty)), (x0, y1, (1 - tx) * ty), (x1, y1, tx * ty)] {
                    let o = (py * img.width + px) * 4
                    let a = Double(img.rgba[o + 3]) / 255 * wt
                    acc[0] += Double(img.rgba[o]) * a; acc[1] += Double(img.rgba[o + 1]) * a; acc[2] += Double(img.rgba[o + 2]) * a
                    acc[3] += a
                }
                let o = (y * w + x) * 4
                if acc[3] > 0 {
                    for c in 0..<3 { out[o + c] = UInt8(max(0, min(255, (acc[c] / acc[3]).rounded()))) }
                }
                out[o + 3] = UInt8(max(0, min(255, (acc[3] * 255).rounded())))
            }
        }
        return Image(width: w, height: h, rgba: out)
    }

    /// Centre crop to a w×h aspect, then resample to w×h.
    public static func cropped(_ img: Image, toFill w: Int, _ h: Int) -> Image {
        let target = Double(w) / Double(h), aspect = Double(img.width) / Double(img.height)
        var cw = img.width, ch = img.height
        if aspect > target { cw = max(1, Int((Double(img.height) * target).rounded())) } else { ch = max(1, Int((Double(img.width) / target).rounded())) }
        let ox = (img.width - cw) / 2, oy = (img.height - ch) / 2
        var rgba = [UInt8](repeating: 0, count: cw * ch * 4)
        for y in 0..<ch {
            let src = ((oy + y) * img.width + ox) * 4
            rgba.replaceSubrange((y * cw * 4)..<((y + 1) * cw * 4), with: img.rgba[src..<(src + cw * 4)])
        }
        return resampled(Image(width: cw, height: ch, rgba: rgba), width: w, height: h)
    }

    // MARK: Palette matching

    /// Nearest-colour lookup with a perceptual ("redmean") distance and a 15-bit cache.
    public final class PaletteMatcher: @unchecked Sendable {
        let palette: [(Double, Double, Double)]
        private var cache = [Int16](repeating: -1, count: 32768)
        private var exactColors: [Int: Int] = [:]

        public init(_ palette: [(UInt8, UInt8, UInt8)]) {
            self.palette = palette.map { (Double($0.0), Double($0.1), Double($0.2)) }
            for (i, c) in palette.enumerated() {
                let k = Int(c.0) << 16 | Int(c.1) << 8 | Int(c.2)
                if exactColors[k] == nil { exactColors[k] = i }
            }
        }

        public func nearest(_ r: Double, _ g: Double, _ b: Double) -> Int {
            let ri = Int(max(0, min(255, r))), gi = Int(max(0, min(255, g))), bi = Int(max(0, min(255, b)))
            let key = (ri >> 3) << 10 | (gi >> 3) << 5 | (bi >> 3)
            // Exact colours (common in Doom-palette art) skip the cache so they always round-trip.
            if let i = exact(ri, gi, bi) { return i }
            if cache[key] >= 0 { return Int(cache[key]) }
            let i = search(Double(ri & ~7) + 4, Double(gi & ~7) + 4, Double(bi & ~7) + 4)
            cache[key] = Int16(i)
            return i
        }

        private func exact(_ r: Int, _ g: Int, _ b: Int) -> Int? { exactColors[r << 16 | g << 8 | b] }

        private func search(_ r: Double, _ g: Double, _ b: Double) -> Int {
            var best = 0, bestD = Double.infinity
            for (i, c) in palette.enumerated() {
                let rm = (r + c.0) / 2
                let dr = r - c.0, dg = g - c.1, db = b - c.2
                let d = (2 + rm / 256) * dr * dr + 4 * dg * dg + (2 + (255 - rm) / 256) * db * db
                if d < bestD { bestD = d; best = i }
            }
            return best
        }

        public func color(_ i: Int) -> (Double, Double, Double) { palette[i] }
    }

    /// Maps an image to palette indices. Pixels with alpha below `alphaThreshold` become transparent.
    public static func quantize(_ img: Image, palette: [(UInt8, UInt8, UInt8)], dither: Bool, alphaThreshold: UInt8 = 128) -> Indexed {
        let matcher = PaletteMatcher(palette.count == 256 ? palette : (0..<256).map { (UInt8($0), UInt8($0), UInt8($0)) })
        let w = img.width, h = img.height
        var out = [Int16](repeating: -1, count: w * h)
        // Error buffers for the current and next row (r, g, b per pixel).
        var cur = [Double](repeating: 0, count: (w + 2) * 3), next = cur
        for y in 0..<h {
            for x in 0..<w {
                let o = (y * w + x) * 4
                guard img.rgba[o + 3] >= alphaThreshold else { continue }
                let e = (x + 1) * 3
                let r = Double(img.rgba[o]) + cur[e], g = Double(img.rgba[o + 1]) + cur[e + 1], b = Double(img.rgba[o + 2]) + cur[e + 2]
                let i = matcher.nearest(r, g, b)
                out[y * w + x] = Int16(i)
                guard dither else { continue }
                let c = matcher.color(i)
                let er = r - c.0, eg = g - c.1, eb = b - c.2
                for (dx, wt, row) in [(1, 7.0 / 16, 0), (-1, 3.0 / 16, 1), (0, 5.0 / 16, 1), (1, 1.0 / 16, 1)] {
                    let k = (x + 1 + dx) * 3
                    if row == 0 { cur[k] += er * wt; cur[k + 1] += eg * wt; cur[k + 2] += eb * wt }
                    else { next[k] += er * wt; next[k + 1] += eg * wt; next[k + 2] += eb * wt }
                }
            }
            cur = next
            next = [Double](repeating: 0, count: (w + 2) * 3)
        }
        return Indexed(width: w, height: h, indices: out)
    }

    /// RGBA preview of an indexed image (transparent pixels have alpha 0).
    public static func preview(_ ix: Indexed, palette: [(UInt8, UInt8, UInt8)]) -> Image {
        var rgba = [UInt8](repeating: 0, count: ix.width * ix.height * 4)
        for p in ix.indices.indices where ix.indices[p] >= 0 && Int(ix.indices[p]) < palette.count {
            let c = palette[Int(ix.indices[p])]
            rgba[p * 4] = c.0; rgba[p * 4 + 1] = c.1; rgba[p * 4 + 2] = c.2; rgba[p * 4 + 3] = 255
        }
        return Image(width: ix.width, height: ix.height, rgba: rgba)
    }

    // MARK: Encoding

    /// Doom column-format picture. Runs longer than 128 are split, and posts past row 254 use
    /// the relative ("tall patch") offsets that Boom-era ports and this editor read.
    public static func encodePatch(_ ix: Indexed, leftOffset: Int = 0, topOffset: Int = 0) throws -> Data {
        guard ix.width > 0, ix.height > 0, ix.width <= maxPatchSize, ix.height <= maxPatchSize else {
            throw ImportError.badSize("Images must be 1–\(maxPatchSize) pixels on each side")
        }
        var w = ByteWriter()
        w.i16(Int16(ix.width)); w.i16(Int16(ix.height))
        w.i16(Int16(clamping: leftOffset)); w.i16(Int16(clamping: topOffset))
        let table = w.data.count
        for _ in 0..<ix.width { w.i32(0) }
        for x in 0..<ix.width {
            w.patchI32(at: table + x * 4, Int32(w.data.count))
            var top = -1
            func post(_ delta: Int, _ px: ArraySlice<UInt8>) {
                w.u8(UInt8(delta)); w.u8(UInt8(px.count))
                w.u8(px.first ?? 0)
                for p in px { w.u8(p) }
                w.u8(px.last ?? 0)
            }
            /// Moves `top` to row y with empty posts where a direct offset can't reach it.
            func delta(to y: Int) -> Int {
                while true {
                    if y <= 254 && y > top { top = y; return y }
                    let d = y - top
                    if d >= 0 && d <= 254 && d <= top { top = y; return d }
                    if top < 254 { post(254, []); top = 254 } else { post(254, []); top += 254 }
                }
            }
            var y = 0
            while y < ix.height {
                guard ix.indices[y * ix.width + x] >= 0 else { y += 1; continue }
                var run: [UInt8] = []
                let start = y
                while y < ix.height, ix.indices[y * ix.width + x] >= 0, run.count < 128 {
                    run.append(UInt8(ix.indices[y * ix.width + x])); y += 1
                }
                post(delta(to: start), run[...])
            }
            w.u8(0xFF)
        }
        return w.data
    }

    /// Raw 64×64 flat. Transparent pixels take `fill` (default: the darkest palette colour).
    public static func encodeFlat(_ ix: Indexed, palette: [(UInt8, UInt8, UInt8)]) throws -> Data {
        guard ix.width == 64, ix.height == 64 else { throw ImportError.badSize("Flats must be exactly 64×64") }
        let fill = palette.indices.min { Int(palette[$0].0) + Int(palette[$0].1) + Int(palette[$0].2) < Int(palette[$1].0) + Int(palette[$1].1) + Int(palette[$1].2) } ?? 0
        return Data(ix.indices.map { $0 >= 0 ? UInt8($0) : UInt8(fill) })
    }

    // MARK: Advice

    /// Things that work in modern ports but not in the original executable.
    public static func vanillaWarnings(width: Int, height: Int, usage: Usage, transparent: Bool) -> [String] {
        var out: [String] = []
        func pow2(_ n: Int) -> Bool { n > 0 && n & (n - 1) == 0 }
        switch usage {
        case .wall:
            if !pow2(width) { out.append("Width \(width) isn't a power of two, so it won't tile across long walls in vanilla") }
            if height > 128 { out.append("Vanilla repeats wall textures every 128 rows; taller ones need a limit-removing port") }
            else if !pow2(height) { out.append("Height \(height) isn't a power of two: vanilla shows garbage (\"tutti-frutti\") where it tiles vertically") }
            if transparent { out.append("Has transparent pixels: fine on two-sided middles; on one-sided walls the gaps show garbage") }
        case .flat:
            out.append("Vanilla only loads PWAD flats with -merge or DeuTex; Boom, DSDA-Doom, Woof and Crispy load them directly")
        case .sprite:
            out.append("Vanilla only loads PWAD sprites with -merge or DeuTex; Boom, DSDA-Doom, Woof and Crispy load them directly")
            out.append("Sprites replace an existing thing's frames by name; new thing types need DeHackEd")
        }
        return out
    }
}

// MARK: - Writing into a WAD

extension WadFile {

    /// Adds (or replaces) a single-patch wall texture. PNAMES and TEXTURE1 are copied from
    /// `base` (the IWAD) first when this WAD has none, because a PWAD's lists replace the
    /// IWAD's instead of adding to them.
    /// Returns the list lumps (PNAMES, TEXTURE1, TEXTURE2) it changed.
    @discardableResult
    public mutating func importWallTexture(name: String, patch: Data, width: Int, height: Int, base: [WadFile]) -> Set<String> {
        let tex = Lump.normalize(name)
        upsert(Lump(name: tex, data: patch), section: "PP_START", "PP_END")

        func baseLump(_ n: String) -> Lump? { base.reversed().lazy.compactMap { $0.lump(named: n) }.first }
        var pnames = lump(named: "PNAMES")?.data ?? baseLump("PNAMES")?.data ?? Data([0, 0, 0, 0])
        var names = ResourceManager.parsePNames(pnames)
        let patchIndex: Int
        if let i = names.firstIndex(of: tex) { patchIndex = i } else {
            names.append(tex); patchIndex = names.count - 1
            var w = ByteWriter()
            w.i32(Int32(names.count))
            for n in names { w.string(n, length: 8) }
            pnames = w.data
        }
        setLump(Lump(name: "PNAMES", data: pnames), before: "PP_START")

        var entry = ByteWriter()
        entry.string(tex, length: 8)
        entry.i32(0)                                  // masked (unused by the engine)
        entry.i16(Int16(width)); entry.i16(Int16(height))
        entry.i32(0)                                  // column directory (obsolete)
        entry.i16(1)
        entry.i16(0); entry.i16(0); entry.i16(Int16(patchIndex)); entry.i16(1); entry.i16(0)

        // Replace an existing definition where it lives (TEXTURE2 in Doom 1), else add to TEXTURE1.
        for list in ["TEXTURE1", "TEXTURE2"] {
            let have = lump(named: list) ?? baseLump(list)
            guard let have else { continue }
            var entries = Self.textureEntries(have.data)
            if let i = entries.firstIndex(where: { ByteReader($0).string(at: 0, length: 8) == tex }) {
                entries[i] = entry.data
                setLump(Lump(name: list, data: Self.textureLump(entries)), before: "PP_START")
                return ["PNAMES", list]
            }
        }
        var entries = Self.textureEntries(lump(named: "TEXTURE1")?.data ?? baseLump("TEXTURE1")?.data ?? Data())
        entries.append(entry.data)
        setLump(Lump(name: "TEXTURE1", data: Self.textureLump(entries)), before: "PP_START")
        return ["PNAMES", "TEXTURE1"]
    }

    public mutating func importFlat(name: String, data: Data) {
        upsert(Lump(name: name, data: data), section: "FF_START", "FF_END")
    }

    public mutating func importSprite(name: String, patch: Data) {
        upsert(Lump(name: name, data: patch), section: "SS_START", "SS_END")
    }

    /// The lumps imports created, for exporting edits made to an IWAD as a PWAD.
    public func importedResourceLumps(lists: Set<String>) -> [Lump] {
        var out: [Lump] = []
        for n in ["PNAMES", "TEXTURE1", "TEXTURE2"] where lists.contains(n) {
            if let l = lump(named: n) { out.append(l) }
        }
        for (s, e) in [("PP_START", "PP_END"), ("FF_START", "FF_END"), ("SS_START", "SS_END")] {
            guard let a = index(of: s), let b = index(of: e, from: a) else { continue }
            out.append(contentsOf: lumps[a...b])
        }
        return out
    }

    // MARK: Helpers

    /// Replaces a lump inside a marker section, or adds it (creating the section at the end).
    mutating func upsert(_ l: Lump, section start: String, _ end: String) {
        if let a = index(of: start), let b = index(of: end, from: a) {
            if let i = lumps[(a + 1)..<b].firstIndex(where: { $0.name == l.name }) { lumps[i] = l } else { lumps.insert(l, at: b) }
        } else {
            lumps.append(contentsOf: [Lump(name: start), l, Lump(name: end)])
        }
    }

    /// Replaces the last lump with this name, or inserts it before `marker` (or at the end).
    mutating func setLump(_ l: Lump, before marker: String) {
        if let i = lumps.lastIndex(where: { $0.name == l.name }) { lumps[i] = l; return }
        if let m = index(of: marker) { lumps.insert(l, at: m) } else { lumps.append(l) }
    }

    static func textureEntries(_ d: Data) -> [Data] {
        guard d.count >= 4 else { return [] }
        let r = ByteReader(d)
        let n = Int(r.i32(at: 0))
        var out: [Data] = []
        for i in 0..<max(0, n) {
            guard 4 + i * 4 + 4 <= d.count else { break }
            let o = Int(r.i32(at: 4 + i * 4))
            guard o >= 0, o + 22 <= d.count else { continue }
            let size = 22 + max(0, Int(r.i16(at: o + 20))) * 10
            guard o + size <= d.count else { continue }
            out.append(d.subdata(in: (d.startIndex + o)..<(d.startIndex + o + size)))
        }
        return out
    }

    static func textureLump(_ entries: [Data]) -> Data {
        var w = ByteWriter()
        w.i32(Int32(entries.count))
        var offset = 4 + entries.count * 4
        for e in entries { w.i32(Int32(offset)); offset += e.count }
        for e in entries { w.data.append(e) }
        return w.data
    }
}
