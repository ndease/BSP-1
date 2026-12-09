import Testing
import Foundation
@testable import BSPCore

@Suite struct ResourceImportTests {
    /// A tiny fake IWAD: a 256-colour palette, one patch, PNAMES and TEXTURE1 with one texture.
    static func baseWad() -> WadFile {
        var pal = Data()
        for i in 0..<256 { pal.append(contentsOf: [UInt8(i), UInt8(255 - i), UInt8((i * 7) & 255)]) }
        let ix = ResourceImport.Indexed(width: 8, height: 8, indices: [Int16](repeating: 5, count: 64))
        let patch = try! ResourceImport.encodePatch(ix)
        var wad = WadFile(kind: .iwad)
        wad.lumps.append(Lump(name: "PLAYPAL", data: pal))
        var pn = ByteWriter(); pn.i32(1); pn.string("WALL1", length: 8)
        wad.lumps.append(Lump(name: "PNAMES", data: pn.data))
        var e = ByteWriter()
        e.string("STONE", length: 8); e.i32(0); e.i16(8); e.i16(8); e.i32(0); e.i16(1)
        e.i16(0); e.i16(0); e.i16(0); e.i16(1); e.i16(0)
        wad.lumps.append(Lump(name: "TEXTURE1", data: WadFile.textureLump([e.data])))
        wad.lumps.append(contentsOf: [Lump(name: "P_START"), Lump(name: "WALL1", data: patch), Lump(name: "P_END")])
        wad.lumps.append(contentsOf: [Lump(name: "F_START"), Lump(name: "FLOOR1", data: Data(repeating: 3, count: 4096)), Lump(name: "F_END")])
        return wad
    }

    static var palette: [(UInt8, UInt8, UInt8)] { ResourceManager(wads: [baseWad()]).palette }

    @Test(arguments: [(16, 16), (37, 128), (3, 300), (64, 700)])
    func patchesRoundTrip(_ size: (Int, Int)) throws {
        let (w, h) = size
        var idx = [Int16](repeating: -1, count: w * h)
        for i in idx.indices { idx[i] = (i * 31 + i / 7) % 9 == 0 ? -1 : Int16((i * 13) % 256) }
        let ix = ResourceImport.Indexed(width: w, height: h, indices: idx)
        let data = try ResourceImport.encodePatch(ix, leftOffset: 4, topOffset: -3)
        let pic = try #require(ResourceManager(wads: [Self.baseWad()]).decodePatch(data))
        #expect(pic.width == w && pic.height == h && pic.leftOffset == 4 && pic.topOffset == -3)
        #expect(pic.indices == idx)
    }

    @Test func exactPaletteColoursMapToTheirIndex() {
        let pal = Self.palette
        let ids = [0, 7, 100, 255]
        var rgba: [UInt8] = []
        for i in ids { rgba += [pal[i].0, pal[i].1, pal[i].2, 255] }
        rgba += [9, 9, 9, 0]                                   // transparent
        let q = ResourceImport.quantize(.init(width: 5, height: 1, rgba: rgba), palette: pal, dither: false)
        #expect(q.indices == ids.map(Int16.init) + [-1])
        #expect(q.hasTransparency)
    }

    @Test func ditheringMixesColoursToMatchTheAverage() {
        // Black/white palette: flat 50% grey is all one colour without dithering, ~half and half with.
        let pal: [(UInt8, UInt8, UInt8)] = [(0, 0, 0)] + Array(repeating: (255, 255, 255), count: 255)
        let img = ResourceImport.Image(width: 32, height: 32, rgba: Array([UInt8]([128, 128, 128, 255]).repeated(1024)))
        let flat = ResourceImport.quantize(img, palette: pal, dither: false)
        #expect(Set(flat.indices).count == 1)
        let d = ResourceImport.quantize(img, palette: pal, dither: true)
        let black = d.indices.filter { $0 == 0 }.count
        #expect(black > 400 && black < 620)
    }

    @Test func wallTextureImportKeepsIWADTexturesAndAddsTheNewOne() throws {
        let base = Self.baseWad()
        var pwad = WadFile(kind: .pwad)
        let ix = ResourceImport.Indexed(width: 64, height: 32, indices: (0..<(64 * 32)).map { Int16($0 % 200) })
        let patch = try ResourceImport.encodePatch(ix)
        let touched = pwad.importWallTexture(name: "mytex", patch: patch, width: 64, height: 32, base: [base])
        #expect(touched == ["PNAMES", "TEXTURE1"])
        let res = ResourceManager(wads: [base, pwad])
        #expect(Set(res.textureNames) == ["STONE", "MYTEX"])
        #expect(res.texture("MYTEX")?.indices == ix.indices)
        #expect(res.texture("STONE")?.indices.allSatisfy { $0 == 5 } == true)
        // The PWAD carries complete lists, as vanilla needs.
        #expect(ResourceManager.parsePNames(pwad.lump(named: "PNAMES")!.data) == ["WALL1", "MYTEX"])
        #expect(pwad.index(of: "PP_START") != nil && pwad.index(of: "PP_END") != nil)

        // Importing again under the same name replaces it rather than duplicating.
        let ix2 = ResourceImport.Indexed(width: 32, height: 32, indices: [Int16](repeating: 9, count: 1024))
        pwad.importWallTexture(name: "MYTEX", patch: try ResourceImport.encodePatch(ix2), width: 32, height: 32, base: [base])
        let res2 = ResourceManager(wads: [base, pwad])
        #expect(res2.textureNames.count == 2)
        #expect(res2.texture("MYTEX")?.width == 32)
        #expect(pwad.lumps.filter { $0.name == "MYTEX" }.count == 1)

        // Replacing an IWAD texture by name.
        pwad.importWallTexture(name: "STONE", patch: try ResourceImport.encodePatch(ix2), width: 32, height: 32, base: [base])
        let res3 = ResourceManager(wads: [base, pwad])
        #expect(res3.textureNames.count == 2)
        #expect(res3.texture("STONE")?.indices.allSatisfy { $0 == 9 } == true)
    }

    @Test func flatsAndSpritesGoInTheirSections() throws {
        let base = Self.baseWad()
        var pwad = WadFile(kind: .pwad)
        let flat = ResourceImport.Indexed(width: 64, height: 64, indices: (0..<4096).map { $0 == 0 ? -1 : Int16($0 % 256) })
        pwad.importFlat(name: "MYFLAT", data: try ResourceImport.encodeFlat(flat, palette: Self.palette))
        let spr = ResourceImport.Indexed(width: 20, height: 40, indices: [Int16](repeating: 4, count: 800))
        pwad.importSprite(name: "BAR1A0", patch: try ResourceImport.encodePatch(spr, leftOffset: 10, topOffset: 36))
        pwad.importFlat(name: "MYFLAT2", data: try ResourceImport.encodeFlat(flat, palette: Self.palette))
        #expect(pwad.lumps.map(\.name) == ["FF_START", "MYFLAT", "MYFLAT2", "FF_END", "SS_START", "BAR1A0", "SS_END"])
        let res = ResourceManager(wads: [base, pwad])
        #expect(res.flatNames.contains("MYFLAT") && res.flatNames.contains("FLOOR1"))
        #expect(res.flat("MYFLAT")?.indices[5] == 5)
        #expect(res.sprite("BAR1A")?.topOffset == 36)
        #expect(throws: ResourceImport.ImportError.self) {
            try ResourceImport.encodeFlat(ResourceImport.Indexed(width: 32, height: 32, indices: []), palette: Self.palette)
        }
    }

    @Test func importsIntoAnIWADExportAsAPWAD() throws {
        var iwad = Self.baseWad()
        let ix = ResourceImport.Indexed(width: 16, height: 16, indices: [Int16](repeating: 1, count: 256))
        let touched = iwad.importWallTexture(name: "NEWWALL", patch: try ResourceImport.encodePatch(ix), width: 16, height: 16, base: [])
        iwad.importFlat(name: "NEWFLAT", data: Data(repeating: 2, count: 4096))
        let out = iwad.importedResourceLumps(lists: touched)
        #expect(out.map(\.name) == ["PNAMES", "TEXTURE1", "PP_START", "NEWWALL", "PP_END", "FF_START", "NEWFLAT", "FF_END"])
        var pwad = WadFile(kind: .pwad, lumps: out)
        pwad.kind = .pwad
        let res = ResourceManager(wads: [Self.baseWad(), pwad])
        #expect(res.hasTexture("NEWWALL") && res.hasTexture("STONE") && res.hasFlat("NEWFLAT"))
    }

    @Test func names() {
        #expect(ResourceImport.suggestedName(fromFile: "my brick wall.png") == "MY_BRICK")
        #expect(ResourceImport.nameProblem("BRICK1", usage: .wall) == nil)
        #expect(ResourceImport.nameProblem("TOOLONGNAME", usage: .wall) != nil)
        #expect(ResourceImport.nameProblem("PNAMES", usage: .wall) != nil)
        #expect(ResourceImport.nameProblem("BAR1A0", usage: .sprite) == nil)
        #expect(ResourceImport.nameProblem("TROOA2A8", usage: .sprite) == nil)
        #expect(ResourceImport.nameProblem("BARREL", usage: .sprite) != nil)
        #expect(ResourceImport.vanillaWarnings(width: 64, height: 128, usage: .wall, transparent: false).isEmpty)
        #expect(ResourceImport.vanillaWarnings(width: 100, height: 96, usage: .wall, transparent: false).count == 2)
    }

    @Test func realIWADKeepsEveryTexture() throws {
        guard let (wad, _) = Fixtures.load(Fixtures.doom2, "MAP01") else { return }
        let before = ResourceManager(wads: [wad])
        var pwad = WadFile(kind: .pwad)
        var rgba: [UInt8] = []
        for i in 0..<(64 * 128) { rgba += [UInt8(i % 256), UInt8((i / 64) * 2), 90, 255] }
        let img = ResourceImport.Image(width: 64, height: 128, rgba: rgba)
        let ix = ResourceImport.quantize(img, palette: before.palette, dither: true)
        pwad.importWallTexture(name: "IMPORTED", patch: try ResourceImport.encodePatch(ix), width: 64, height: 128, base: [wad])
        let after = ResourceManager(wads: [wad, pwad])
        #expect(after.textureNames.count == before.textureNames.count + 1)
        for n in ["STARTAN3", "BIGDOOR1", "SKY1", "SW1BRCOM"] { #expect(after.texture(n)?.indices == before.texture(n)?.indices) }
        #expect(after.texture("IMPORTED")?.indices == ix.indices)
        // Saved and re-read, it's the same.
        let reread = try WadFile(data: pwad.serialized())
        #expect(ResourceManager(wads: [wad, reread]).texture("IMPORTED")?.indices == ix.indices)
    }
}

private extension Array {
    func repeated(_ n: Int) -> [Element] { Array((0..<n).map { _ in self }.joined()) }
}
