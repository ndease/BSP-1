import Testing
import Foundation
@testable import BSPCore

@Suite struct RenderLimitsTests {
    private func room(_ m: inout MapData, _ x: Double, _ y: Double, _ w: Double, _ h: Double) {
        m.draw(path: [Vec2(x, y), Vec2(x, y + h), Vec2(x + w, y + h), Vec2(x + w, y)], closed: true)
    }

    @Test func emptyRoomHasOneFloorAndOneCeiling() throws {
        var m = MapData(name: "MAP01")
        room(&m, 0, 0, 512, 512)
        // Looking east from the middle, the 90° view spans exactly the east wall.
        let c = try #require(RenderLimits.count(m, x: 256, y: 256, z: 41, angle: 0))
        #expect(c.visplanes == 2)
        #expect(c.drawsegs == 1)
        #expect(c.openings == 0)
        // Facing a corner: two walls.
        let d = try #require(RenderLimits.count(m, x: 256, y: 256, z: 41, angle: 45))
        #expect(d.drawsegs == 2)
    }

    @Test func stripsOfDifferentLightAddPlanes() throws {
        // A corridor running east, cut into 8 strips that alternate light: each visible strip
        // needs its own floor and ceiling plane unless it matches one with no column overlap.
        var m = MapData(name: "MAP01")
        room(&m, 0, 0, 1024, 256)
        for i in 1..<8 { m.draw(path: [Vec2(Double(i) * 128, 0), Vec2(Double(i) * 128, 256)], closed: false) }
        #expect(m.sectors.count == 8)
        for s in m.sectors.indices { m.sectors[s].light = 96 + 16 * s }
        let c = try #require(RenderLimits.count(m, x: 64, y: 128, z: 41, angle: 0))
        #expect(c.visplanes == 16)
        // Same light, stepped floors, ceilings at different heights: 8 floors + 8 ceilings…
        for s in m.sectors.indices { m.sectors[s].light = 160; m.sectors[s].floorHeight = -8 * s; m.sectors[s].ceilingHeight = 128 + 8 * s }
        let stepped = try #require(RenderLimits.count(m, x: 64, y: 128, z: 41, angle: 0))
        #expect(stepped.visplanes == 16)
        // …but sky ceilings merge into one plane whatever their height.
        for s in m.sectors.indices { m.sectors[s].ceilingTexture = "F_SKY1" }
        let sky = try #require(RenderLimits.count(m, x: 64, y: 128, z: 41, angle: 0))
        #expect(sky.visplanes == 9)
    }

    @Test func checkerboardOfHeightsOverflowsVisplanes() {
        // 20×20 floor tiles of varied heights: the classic visplane overflow.
        var m = MapData(name: "MAP01")
        let n = 20, t = 64.0
        room(&m, 0, 0, Double(n) * t, Double(n) * t)
        for i in 1..<n {
            m.draw(path: [Vec2(Double(i) * t, 0), Vec2(Double(i) * t, Double(n) * t)], closed: false)
            m.draw(path: [Vec2(0, Double(i) * t), Vec2(Double(n) * t, Double(i) * t)], closed: false)
        }
        #expect(m.sectors.count == n * n)
        for s in m.sectors.indices { m.sectors[s].floorHeight = (s * 7 % 5) * 8; m.sectors[s].light = 128 + (s % 9) * 8 }
        m.sectors[0].ceilingHeight = 256
        for s in m.sectors.indices { m.sectors[s].ceilingHeight = 256 }
        var o = RenderLimits.Options(); o.spacing = 256; o.angles = 8
        let r = RenderLimits.estimate(m, options: o)
        #expect(r.maxVisplanes > RenderLimits.maxVisplanes)
        let issues = MapChecker.renderLimitIssues(r)
        #expect(issues.contains { $0.message.contains("visplanes") && $0.severity == .error })
    }

    @Test func plainRoomRaisesNoIssues() {
        var m = MapData(name: "MAP01")
        room(&m, 0, 0, 512, 512)
        let r = RenderLimits.estimate(m)
        #expect(r.viewsChecked > 0)
        #expect(r.maxVisplanes == 2)
        #expect(MapChecker.renderLimitIssues(r).isEmpty)
    }

    @Test(arguments: ["MAP01", "MAP15", "MAP29"])
    func realMapsStayUnderVanillaLimits(_ name: String) throws {
        guard let (_, map) = Fixtures.load(Fixtures.doom2, name) else { return }
        var o = RenderLimits.Options(); o.spacing = 128; o.angles = 8
        let started = Date()
        let r = RenderLimits.estimate(map, options: o)
        print("\(name): \(r.viewsChecked) views in \(String(format: "%.2f", Date().timeIntervalSince(started)))s — visplanes \(r.maxVisplanes), drawsegs \(r.maxDrawsegs), openings \(r.maxOpenings)")
        // id's maps run in vanilla, so the original nodes must stay under the crash limits.
        #expect(r.maxVisplanes > 4 && r.maxVisplanes <= RenderLimits.maxVisplanes)
        #expect(r.maxOpenings <= RenderLimits.maxOpenings)
        // Our own nodes should give similar numbers.
        var rebuilt = map
        rebuilt.compiled = nil
        let r2 = RenderLimits.estimate(rebuilt, options: o)
        print("\(name) rebuilt: visplanes \(r2.maxVisplanes), drawsegs \(r2.maxDrawsegs)")
        #expect(r2.maxVisplanes <= RenderLimits.maxVisplanes)
    }
}
