import Testing
import Foundation
@testable import BSPCore

@Suite struct EditingTests {
    static let doom2 = URL(fileURLWithPath: "/Users/nick.dease/Documents/DOOM/DOOM2.WAD")

    @Test func wadRoundTrip() throws {
        guard FileManager.default.fileExists(atPath: Self.doom2.path) else { return }
        let wad = try WadFile(contentsOf: Self.doom2)
        let entry = try #require(DoomMapCodec.maps(in: wad).first { $0.name == "MAP01" })
        let map = try DoomMapCodec.read(entry, from: wad)
        var out = WadFile(kind: .pwad)
        DoomMapCodec.store(map, in: &out)
        let reread = try WadFile(data: out.serialized())
        let map2 = try DoomMapCodec.read(DoomMapCodec.maps(in: reread)[0], from: reread)
        #expect(map == map2)
        #expect(DoomMapCodec.maps(in: wad).count == 32)
    }

    @Test func drawClosedSquareCreatesSector() {
        var m = MapData(name: "MAP01")
        m.draw(path: [Vec2(0, 0), Vec2(0, 256), Vec2(256, 256), Vec2(256, 0)], closed: true)
        #expect(m.sectors.count == 1)
        #expect(m.linedefs.count == 4)
        #expect(m.linedefs.allSatisfy { $0.front != nil && $0.back == nil })
        #expect(m.sector(at: Vec2(128, 128)) == 0)
        #expect(m.sector(at: Vec2(400, 128)) == nil)
    }

    @Test func drawCounterClockwiseSquareAlsoWorks() {
        var m = MapData(name: "MAP01")
        m.draw(path: [Vec2(0, 0), Vec2(256, 0), Vec2(256, 256), Vec2(0, 256)], closed: true)
        #expect(m.sectors.count == 1)
        #expect(m.sector(at: Vec2(128, 128)) == 0)
        #expect(MapChecker.check(m, resources: nil).allSatisfy { !$0.message.contains("unclosed") })
    }

    @Test func nestedSquareMakesTwoSidedInnerSector() {
        var m = MapData(name: "MAP01")
        m.draw(path: [Vec2(0, 0), Vec2(0, 512), Vec2(512, 512), Vec2(512, 0)], closed: true)
        m.draw(path: [Vec2(128, 128), Vec2(128, 384), Vec2(384, 384), Vec2(384, 128)], closed: true)
        #expect(m.sectors.count == 2)
        #expect(m.sector(at: Vec2(256, 256)) == 1)
        #expect(m.sector(at: Vec2(64, 64)) == 0)
        let inner = m.linedefs.indices.filter { m.linedefs[$0].back != nil }
        #expect(inner.count == 4)
        #expect(inner.allSatisfy { m.frontSector(of: $0) == 1 && m.backSector(of: $0) == 0 })
    }

    /// Drawing a room off an existing wall (start and end on it) should open that stretch of
    /// wall into a passage: two-sided, 2S flag, no middle texture, not impassable.
    @Test(arguments: [false, true])
    func roomDrawnOffAWallJoinsThroughIt(reversed: Bool) {
        var m = MapData(name: "MAP01")
        m.draw(path: [Vec2(0, 0), Vec2(0, 256), Vec2(256, 256), Vec2(256, 0)], closed: true)
        var path = [Vec2(256, 64), Vec2(384, 32), Vec2(448, 128), Vec2(384, 224), Vec2(256, 192)]
        if reversed { path.reverse() }
        m.draw(path: path, closed: false)

        let old = m.sector(at: Vec2(128, 128)), new = m.sector(at: Vec2(360, 128))
        #expect(old == 0)
        #expect(new != nil && new != old)
        let shared = m.linedefs.indices.filter {
            let a = m.start(of: $0), b = m.end(of: $0)
            return a.x == 256 && b.x == 256 && min(a.y, b.y) == 64 && max(a.y, b.y) == 192
        }
        #expect(shared.count == 1)
        for l in shared {
            let ld = m.linedefs[l]
            #expect(ld.front != nil && ld.back != nil)
            #expect(ld.flags.contains(.twoSided))
            #expect(!ld.flags.contains(.impassable))
            for s in [ld.front!, ld.back!] { #expect(m.sidedefs[s].middle == "-") }
            #expect(Set([m.frontSector(of: l), m.backSector(of: l)]) == Set([old, new]))
        }
        // The rest of the old wall stays solid.
        let rest = m.linedefs.indices.filter { m.start(of: $0).x == 256 && m.end(of: $0).x == 256 && !shared.contains($0) }
        #expect(rest.count == 2)
        for l in rest { #expect(m.linedefs[l].back == nil && m.sidedefs[m.linedefs[l].front!].middle != "-") }
        let issues = MapChecker.check(m, resources: nil)
        #expect(!issues.contains { $0.message.contains("2S") || $0.message.contains("unclosed") })
    }

    @Test func lineAcrossRoomSplitsSector() {
        var m = MapData(name: "MAP01")
        m.draw(path: [Vec2(0, 0), Vec2(0, 512), Vec2(512, 512), Vec2(512, 0)], closed: true)
        m.draw(path: [Vec2(256, 0), Vec2(256, 512)], closed: false)
        #expect(m.sectors.count == 2)
        let left = m.sector(at: Vec2(100, 256)), right = m.sector(at: Vec2(400, 256))
        #expect(left != nil && right != nil && left != right)
        #expect(MapChecker.check(m, resources: nil).allSatisfy { !$0.message.contains("unclosed") })
    }

    @Test func deleteSectorLeavesNeighbourClosed() {
        var m = MapData(name: "MAP01")
        m.draw(path: [Vec2(0, 0), Vec2(0, 512), Vec2(512, 512), Vec2(512, 0)], closed: true)
        m.draw(path: [Vec2(128, 128), Vec2(128, 384), Vec2(384, 384), Vec2(384, 128)], closed: true)
        m.delete(sectors: [1])
        #expect(m.sectors.count == 1)
        #expect(m.linedefs.filter { $0.back != nil }.isEmpty)
        // The hole's lines now face into the void-hole, still bounding sector 0.
        #expect(m.sector(at: Vec2(64, 64)) == 0)
    }

    @Test func nodesBuildForDrawnMap() {
        var m = MapData(name: "MAP01")
        m.draw(path: [Vec2(0, 0), Vec2(0, 512), Vec2(512, 512), Vec2(512, 0)], closed: true)
        m.draw(path: [Vec2(128, 128), Vec2(128, 384), Vec2(384, 384), Vec2(384, 128)], closed: true)
        let nodes = NodeBuilder.build(m)
        #expect(!nodes.segs.isEmpty)
        #expect(!nodes.subsectors.isEmpty)
        #expect(!nodes.blockmap.isEmpty)
    }
}
