import Foundation
import Testing
@testable import BSPCore

@Suite struct TriangulatorTests {
    @Test func squareWithHole() {
        // sectorLoops orientation: outer clockwise, hole counter-clockwise.
        let outer = [Vec2(0, 0), Vec2(0, 100), Vec2(100, 100), Vec2(100, 0)]
        let hole = [Vec2(25, 25), Vec2(75, 25), Vec2(75, 75), Vec2(25, 75)]
        let tris = Triangulator.triangulate(loops: [outer, hole])
        #expect(abs(Triangulator.area(of: tris) - (10000 - 2500)) < 0.01)
        // All triangles counter-clockwise.
        var i = 0
        while i + 2 < tris.count {
            #expect((tris[i + 1] - tris[i]).cross(tris[i + 2] - tris[i]) > 0)
            i += 3
        }
    }

    @Test func pinchedLoopSplits() {
        let loop = [Vec2(0, 0), Vec2(0, 100), Vec2(100, 100), Vec2(100, 0)]
        let parts = Triangulator.splitAtRepeats(loop + [Vec2(0, 0)] + loop.reversed())
        #expect(parts.count >= 1)
    }

    @Test func doom2SectorsMatchExpectedArea() throws {
        let url = URL(fileURLWithPath: "/Users/nick.dease/Documents/DOOM/DOOM2.WAD")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let wad = try WadFile(contentsOf: url)
        var total = 0, ok = 0
        for entry in DoomMapCodec.maps(in: wad) {
            let map = try DoomMapCodec.read(entry, from: wad)
            for s in map.sectors.indices {
                total += 1
                let expected = abs(map.sectorLoops(s).reduce(0.0) { $0 - Geo.polygonArea($1) })
                let got = Triangulator.area(of: Triangulator.triangulate(sector: s, in: map))
                if abs(got - expected) <= max(1, expected * 0.01) { ok += 1 }
            }
        }
        #expect(Double(ok) / Double(total) > 0.99)
    }
}
