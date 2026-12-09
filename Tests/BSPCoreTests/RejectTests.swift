import Testing
import Foundation
@testable import BSPCore

@Suite struct RejectTests {
    private func room(_ m: inout MapData, _ pts: [Vec2]) { m.draw(path: pts, closed: true) }

    @Test func cornerHidesRoomsButStraightCorridorDoesNot() {
        var m = MapData(name: "MAP01")
        // A: room at origin. B: straight east through a corridor. C: around a 90° bend.
        room(&m, [Vec2(0, 0), Vec2(0, 256), Vec2(256, 256), Vec2(256, 0)])
        room(&m, [Vec2(256, 96), Vec2(256, 160), Vec2(768, 160), Vec2(768, 96)])      // corridor east
        room(&m, [Vec2(768, 0), Vec2(768, 256), Vec2(1024, 256), Vec2(1024, 0)])         // B
        room(&m, [Vec2(96, 256), Vec2(96, 1024), Vec2(160, 1024), Vec2(160, 256)])      // corridor north
        room(&m, [Vec2(160, 960), Vec2(160, 1024), Vec2(1024, 1024), Vec2(1024, 960)])  // corridor east again
        room(&m, [Vec2(1024, 896), Vec2(1024, 1152), Vec2(1280, 1152), Vec2(1280, 896)]) // C
        let a = m.sector(at: Vec2(128, 128))!, b = m.sector(at: Vec2(900, 128))!, c = m.sector(at: Vec2(1150, 1000))!
        let reject = RejectBuilder.build(m)
        let n = m.sectors.count
        #expect(RejectBuilder.canSee(reject, sectors: n, a, b))
        #expect(RejectBuilder.canSee(reject, sectors: n, b, a))
        #expect(!RejectBuilder.canSee(reject, sectors: n, a, c))
        #expect(!RejectBuilder.canSee(reject, sectors: n, c, a))
        #expect(RejectBuilder.canSee(reject, sectors: n, a, a))
    }

    @Test func singleSectorMapHasNoRejects() {
        var m = MapData(name: "MAP01")
        room(&m, [Vec2(0, 0), Vec2(0, 256), Vec2(256, 256), Vec2(256, 0)])
        #expect(RejectBuilder.build(m) == Data(count: 1))
    }

    /// Random sight lines that only cross two-sided lines must never be rejected.
    @Test(arguments: ["MAP01", "MAP07", "MAP15", "MAP29"])
    func neverRejectsARealSightLine(_ name: String) {
        guard let (_, map) = Fixtures.load(Fixtures.doom2, name) else { return }
        var stats = RejectBuilder.Stats()
        let reject = RejectBuilder.build(map, stats: &stats)
        print("\(name): \(stats.sectors) sectors, \(stats.rejectedPairs) rejected pairs, \(stats.fallbackSources) fallbacks, \(String(format: "%.2f", stats.seconds))s")
        let n = map.sectors.count
        let solid = map.linedefs.indices.filter { map.linedefs[$0].back == nil }.map { (map.start(of: $0), map.end(of: $0)) }
        let b = map.bounds
        var rng = SystemRandomNumberGenerator()
        var points: [(Vec2, Int)] = []
        while points.count < 400 {
            let p = Vec2(Double.random(in: b.minX...b.maxX, using: &rng), Double.random(in: b.minY...b.maxY, using: &rng))
            if let s = map.sector(at: p) { points.append((p, s)) }
        }
        var checked = 0
        for _ in 0..<4000 {
            let (p, sp) = points.randomElement()!, (q, sq) = points.randomElement()!
            guard sp != sq else { continue }
            let blocked = solid.contains { Geo.segmentIntersection(p, q, $0.0, $0.1) != nil }
            if !blocked {
                checked += 1
                #expect(RejectBuilder.canSee(reject, sectors: n, sp, sq), "\(name): sector \(sp) sees \(sq)")
            }
        }
        #expect(checked > 0)
    }
}

@Suite struct VanillaLimitTests {
    @Test func flagsScrollerOverflowAndBoomSpecials() {
        var m = MapData(name: "MAP01")
        m.draw(path: [Vec2(0, 0), Vec2(0, 4096), Vec2(4096, 4096), Vec2(4096, 0)], closed: true)
        for i in 0..<70 { m.draw(path: [Vec2(64 + Double(i) * 32, 64), Vec2(64 + Double(i) * 32, 128)], closed: false) }
        for i in m.linedefs.indices { m.linedefs[i].special = 48 }
        m.linedefs[0].special = 242
        m.sectors[0].special = 65
        let msgs = MapChecker.vanillaLimits(m, resources: nil).map(\.message)
        #expect(msgs.contains { $0.contains("scrolling walls") })
        #expect(msgs.contains { $0.contains("non-vanilla specials") })
        #expect(msgs.contains { $0.contains("non-vanilla types") })
    }

    @Test func stockMapsAreWithinLimits() {
        guard let (_, map) = Fixtures.load(Fixtures.doom2, "MAP29") else { return }
        let issues = MapChecker.vanillaLimits(map, resources: nil)
        #expect(issues.filter { $0.severity >= .warning }.isEmpty, "\(issues.map(\.message))")
    }
}

@Suite struct CollisionTests {
    @Test func slidesAlongWallsAndClimbsSteps() {
        var m = MapData(name: "MAP01")
        m.draw(path: [Vec2(0, 0), Vec2(0, 256), Vec2(256, 256), Vec2(256, 0)], closed: true)
        m.draw(path: [Vec2(128, 0), Vec2(128, 256)], closed: false)      // split into two halves
        let east = m.sector(at: Vec2(200, 128))!
        let c = WalkCollider(map: m)
        // Walking into the west wall stops 16 units short, sliding north.
        let p = c.move(from: Vec2(40, 100), by: Vec2(-60, 30), feet: 0)
        #expect(abs(p.x - 16) < 0.01 && abs(p.y - 130) < 0.01)
        // A 16-unit step is climbable, a 32-unit one isn't.
        m.sectors[east].floorHeight = 16
        #expect(WalkCollider(map: m).move(from: Vec2(100, 128), by: Vec2(60, 0), feet: 0).x > 150)
        m.sectors[east].floorHeight = 32
        let blocked = WalkCollider(map: m).move(from: Vec2(100, 128), by: Vec2(60, 0), feet: 0)
        #expect(abs(blocked.x - 112) < 0.01)
        // Closed door (ceiling == floor) blocks.
        m.sectors[east].floorHeight = 0; m.sectors[east].ceilingHeight = 0
        #expect(WalkCollider(map: m).move(from: Vec2(100, 128), by: Vec2(60, 0), feet: 0).x <= 112.01)
    }

    @Test func solidThingsBlock() {
        var m = MapData(name: "MAP01")
        m.draw(path: [Vec2(0, 0), Vec2(0, 512), Vec2(512, 512), Vec2(512, 0)], closed: true)
        m.things.append(Thing(x: 256, y: 256, type: 2035))   // barrel, radius 10
        let p = WalkCollider(map: m).move(from: Vec2(200, 256), by: Vec2(50, 0), feet: 0)
        #expect(abs(p.x - 230) < 0.01)
    }
}

@Test func vanillaAnimationsResolveAgainstDoom2() throws {
    guard FileManager.default.fileExists(atPath: Fixtures.doom2.path) else { return }
    let res = ResourceManager(wads: [try WadFile(contentsOf: Fixtures.doom2)])
    let a = TextureAnimations(resources: res)
    #expect(a.frame(of: "NUKAGE1", flat: true, tic: 0) == "NUKAGE1")
    #expect(a.frame(of: "NUKAGE1", flat: true, tic: 8) == "NUKAGE2")
    #expect(a.frame(of: "NUKAGE3", flat: true, tic: 8) == "NUKAGE1")
    #expect(a.frame(of: "BFALL2", flat: false, tic: 16) == "BFALL4")
    #expect(a.frame(of: "FIREWALB", flat: false, tic: 8) == "FIREWALL")
    #expect(a.frame(of: "STARTAN3", flat: false, tic: 99) == "STARTAN3")
    #expect(!a.isAnimated("FLOOR4_8", flat: true))
}
