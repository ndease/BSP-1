import Testing
import Foundation
@testable import BSPCore

private func room(_ m: inout MapData, _ x: Double, _ y: Double, _ w: Double, _ h: Double) {
    m.draw(path: [Vec2(x, y), Vec2(x, y + h), Vec2(x + w, y + h), Vec2(x + w, y)], closed: true)
}

@Suite struct FragmentTests {
    @Test func copyPasteRoomIntoVoidMakesIndependentRoom() {
        var m = MapData(name: "MAP01")
        room(&m, 0, 0, 256, 256)
        m.sectors[0].light = 200
        m.things.append(Thing(x: 128, y: 128, type: 1))
        let f = m.fragment(sectors: [0])
        #expect(f.sectors.count == 1 && f.linedefs.count == 4 && f.things.count == 1)
        m.paste(f, offset: Vec2(1024, 0))
        #expect(m.sectors.count == 2)
        #expect(m.sector(at: Vec2(1152, 128)) == 1)
        #expect(m.sectors[1].light == 200)
        #expect(m.things.count == 2 && m.things[1].x == 1152)
        #expect(m.linedefs.allSatisfy { $0.front != nil })
    }

    @Test func innerPlatformJoinsNewRoomAndKeepsRelativeHeight() {
        var m = MapData(name: "MAP01")
        room(&m, 0, 0, 512, 512)
        room(&m, 192, 192, 128, 128)          // inner sector
        let inner = m.sector(at: Vec2(256, 256))!
        m.sectors[inner].floorHeight = 24
        let f = m.fragment(sectors: [inner])
        #expect(f.referenceFloor == 0)
        #expect(f.sidedefs.contains { $0.sector == MapFragment.openSector })

        // A second, higher room far away.
        room(&m, 2048, 0, 512, 512)
        let far = m.sector(at: Vec2(2100, 100))!
        m.sectors[far].floorHeight = 64
        m.sectors[far].ceilingHeight = 256
        let r = m.paste(f, offset: Vec2(2048, 0), defaults: EditDefaults())
        #expect(r.sectors.count == 1)
        let pasted = r.sectors[0]
        #expect(m.sector(at: Vec2(2304, 256)) == pasted)
        #expect(m.sectors[pasted].floorHeight == 64 + 24)
        // Its edges are two-sided with the new room on the outside.
        for l in r.linedefs {
            #expect(m.linedefs[l].isTwoSided)
            let sides = Set([m.frontSector(of: l), m.backSector(of: l)].compactMap { $0 })
            #expect(sides == [pasted, far])
        }
    }

    @Test func pillarPrefabBecomesWallsOfSurroundingRoom() {
        var m = MapData(name: "MAP01")
        room(&m, 0, 0, 512, 512)
        let pillar = Prefabs.builtIn.first { $0.name.hasPrefix("Pillar") }!
        let r = m.paste(pillar, offset: Vec2(256, 256))
        #expect(r.linedefs.count == 4)
        for l in r.linedefs {
            #expect(!m.linedefs[l].isTwoSided)
            #expect(m.frontSector(of: l) == 0)
            #expect(m.sidedefs[m.linedefs[l].front!].middle != "-")
        }
        // Pillar interior is void.
        #expect(m.sector(at: Vec2(256, 256)) == nil)
        #expect(m.sector(at: Vec2(100, 100)) == 0)
    }

    @Test func prefabOverVoidDropsOpenSides() {
        var m = MapData(name: "MAP01")
        let pillar = Prefabs.builtIn.first { $0.name.hasPrefix("Pillar") }!
        let r = m.paste(pillar, offset: .zero)
        #expect(r.linedefs.isEmpty && m.linedefs.isEmpty)
    }

    @Test func stairsStepUpAndShareRisers() {
        var m = MapData(name: "MAP01")
        room(&m, -256, -256, 768, 768)
        let stairs = Prefabs.builtIn.first { $0.name.hasPrefix("Stairs") }!
        let r = m.paste(stairs, offset: Vec2(0, 0))
        #expect(r.sectors.count == 8)
        let floors = (0..<8).map { m.sectors[m.sector(at: Vec2(Double($0) * 24 + 12, 64))!].floorHeight }
        #expect(floors == [8, 16, 24, 32, 40, 48, 56, 64])
        #expect(m.linedefs.indices.filter { m.linedefs[$0].isTwoSided }.count == 7 + 8 * 2 + 2)
    }

    @Test func allBuiltInsArePasteableAndRoundTripThroughJSON() throws {
        for p in Prefabs.builtIn {
            var m = MapData(name: "MAP01")
            room(&m, -512, -512, 1024, 1024)
            m.paste(p, offset: .zero)
            #expect(m.linedefs.allSatisfy { $0.front != nil }, "\(p.name)")
            let data = try JSONEncoder().encode(p)
            #expect(try JSONDecoder().decode(MapFragment.self, from: data) == p)
        }
    }

    @Test func linedefCopyOfPillarLeavesItVoid() {
        var m = MapData(name: "MAP01")
        room(&m, 0, 0, 512, 512)
        m.paste(Prefabs.builtIn[0], offset: Vec2(128, 128))
        let pillarLines = Set(m.linedefs.indices.filter { m.vertices[m.linedefs[$0].v1].x < 200 && m.vertices[m.linedefs[$0].v2].x < 200 && m.vertices[m.linedefs[$0].v1].x > 50 })
        #expect(pillarLines.count >= 2)
        let f = m.fragment(linedefs: Set(m.linedefs.indices.filter { l in
            let a = m.start(of: l), b = m.end(of: l)
            return a.x > 50 && a.x < 200 && b.x > 50 && b.x < 200 && a.y > 50 && b.y > 50 && a.y < 200 && b.y < 200
        }))
        #expect(f.sectors.isEmpty && f.linedefs.count == 4)
        var copy = f; copy.rotate90(); copy.mirror()
        let r = m.paste(copy, offset: Vec2(256, 256))
        #expect(r.linedefs.count == 4)
        #expect(m.sector(at: Vec2(128 + 256, 128 + 256)) == nil)
        for l in r.linedefs { #expect(m.frontSector(of: l) == 0) }
    }
}

@Suite struct AutoAlignTests {
    @Test func alignsAroundRoomFromAnchor() {
        var m = MapData(name: "MAP01")
        var d = EditDefaults(); d.wall = "STARTAN3"
        m.draw(path: [Vec2(0, 0), Vec2(0, 200), Vec2(300, 200), Vec2(300, 0)], closed: true, defaults: d)
        // Anchor: the wall from (0,0) to (0,200).
        let l = m.linedefs.indices.first { m.start(of: $0) == Vec2(0, 0) && m.end(of: $0) == Vec2(0, 200) }!
        let anchor = SurfaceRef.wall(line: l, front: true, part: .middle)
        m.sidedefs[m.linedefs[l].front!].xOffset = 10
        m.sidedefs[m.linedefs[l].front!].yOffset = 4
        let chain = m.autoAlign(from: anchor) { _ in 128 }
        #expect(chain.count == 4)
        #expect(chain.first == anchor)
        // Next wall (0,200)→(300,200) starts at 10 + 200.
        let top = m.linedefs.indices.first { m.start(of: $0) == Vec2(0, 200) }!
        #expect(m.sidedefs[m.linedefs[top].front!].xOffset == (10 + 200) % 128)
        let right = m.linedefs.indices.first { m.start(of: $0) == Vec2(300, 200) }!
        #expect(m.sidedefs[m.linedefs[right].front!].xOffset == (10 + 200 + 300) % 128)
        #expect(m.sidedefs[m.linedefs[right].front!].yOffset == 4)
    }

    @Test func chainStopsAtDifferentTexture() {
        var m = MapData(name: "MAP01")
        m.draw(path: [Vec2(0, 0), Vec2(0, 200), Vec2(300, 200), Vec2(300, 0)], closed: true)
        let top = m.linedefs.indices.first { m.start(of: $0) == Vec2(0, 200) }!
        m.sidedefs[m.linedefs[top].front!].middle = "BROWN1"
        let l = m.linedefs.indices.first { m.start(of: $0) == Vec2(300, 200) }!
        let chain = m.wallChain(from: .wall(line: l, front: true, part: .middle))
        #expect(chain.count == 3)   // right, bottom, left — the top wall breaks it
    }
}

@Test func pasteRealMapSectorsAndBuildNodes() throws {
    guard let (_, map) = Fixtures.load(Fixtures.doom2, "MAP01") else { return }
    var m = map
    let p1 = m.things.first { $0.type == 1 }!
    let start = m.sector(at: p1.point)!
    // Copy the start room plus its neighbours, paste it into the void east of the map.
    var set: Set<Int> = [start]
    for l in m.linedefs(ofSector: start) { if let s = m.backSector(of: l) { set.insert(s) } }
    let f = m.fragment(sectors: set)
    #expect(f.sectors.count == set.count)
    let before = m.sectors.count
    let r = m.paste(f, offset: Vec2(m.bounds.maxX + 1024, 0))
    #expect(m.sectors.count == before + set.count)
    #expect(!r.linedefs.isEmpty)
    #expect(m.linedefs.allSatisfy { $0.front != nil })
    #expect(m.linedefs.allSatisfy { $0.v1 < m.vertices.count && $0.v2 < m.vertices.count })
    #expect(m.sidedefs.allSatisfy { $0.sector >= 0 && $0.sector < m.sectors.count })
    let nodes = NodeBuilder.build(m, reject: false)
    #expect(!nodes.nodes.isEmpty)
}

@Suite struct VerticalAlignTests {
    /// Row of texture visible at world height z on a surface.
    func row(_ m: MapData, _ s: SurfaceRef, z: Int, h: Int) -> Int {
        let ref = m.textureReference(of: s, textureHeight: h)!
        let y = m.sidedefs[m.sidedefIndex(s)!].yOffset
        return (((ref - z + y) % h) + h) % h
    }

    @Test func uppersOverDifferentCeilingsLineUp() {
        // Room with two inner sectors of different ceilings along one wall; their uppers face the room.
        var m = MapData(name: "MAP01")
        m.draw(path: [Vec2(0, 0), Vec2(0, 512), Vec2(512, 512), Vec2(512, 0)], closed: true)
        m.sectors[0].ceilingHeight = 256
        m.draw(path: [Vec2(64, 64), Vec2(64, 128), Vec2(192, 128), Vec2(192, 64)], closed: true)
        m.draw(path: [Vec2(192, 64), Vec2(192, 128), Vec2(320, 128), Vec2(320, 64)], closed: true)
        let s1 = m.sector(at: Vec2(100, 100))!, s2 = m.sector(at: Vec2(250, 100))!
        m.sectors[s1].ceilingHeight = 100
        m.sectors[s2].ceilingHeight = 140
        // The south-facing walls at y=64, seen from the room (outside).
        func wallAt(_ x: Double) -> SurfaceRef {
            let l = m.linedefs.indices.first { i in
                let a = m.start(of: i), b = m.end(of: i)
                return a.y == 64 && b.y == 64 && min(a.x, b.x) < x && max(a.x, b.x) > x
            }!
            let front = m.frontSector(of: l) == 0
            return .wall(line: l, front: front, part: .upper)
        }
        let a = wallAt(100), b = wallAt(250)
        for s in [a, b] { m.setTexture("STARTAN3", on: s) }
        m.sidedefs[m.sidedefIndex(a)!].yOffset = 5
        let h = 128
        let chain = m.autoAlign(from: a, textureWidth: { _ in 128 }, textureHeight: { _ in h })
        #expect(chain.count >= 2)
        // At any shared height the same texture row shows on both walls.
        for z in [150, 200, 250] { #expect(row(m, a, z: z, h: h) == row(m, b, z: z, h: h)) }
    }

    @Test func peggedAndUnpeggedOneSidedWallsLineUp() {
        var m = MapData(name: "MAP01")
        m.draw(path: [Vec2(0, 0), Vec2(0, 256), Vec2(256, 256), Vec2(256, 0)], closed: true)
        let l0 = m.linedefs.indices.first { m.start(of: $0) == Vec2(0, 0) }!
        let l1 = m.linedefs.indices.first { m.start(of: $0) == Vec2(0, 256) }!
        m.linedefs[l1].flags.insert(.lowerUnpegged)
        m.sectors[0].ceilingHeight = 200
        let a = SurfaceRef.wall(line: l0, front: true, part: .middle), b = SurfaceRef.wall(line: l1, front: true, part: .middle)
        m.autoAlign(from: a, textureWidth: { _ in 64 }, textureHeight: { _ in 72 })
        for z in [10, 99, 180] { #expect(row(m, a, z: z, h: 72) == row(m, b, z: z, h: 72)) }
    }
}

@Suite struct PasteMergeTests {
    private func room(_ m: inout MapData, _ x: Double, _ y: Double, _ w: Double, _ h: Double) {
        m.draw(path: [Vec2(x, y), Vec2(x, y + h), Vec2(x + w, y + h), Vec2(x + w, y)], closed: true)
    }

    @Test func roomPastedAgainstRoomSharesTheWall() {
        var m = MapData(name: "MAP01")
        room(&m, 0, 0, 256, 256)
        let f = m.fragment(sectors: [0])
        let linesBefore = m.linedefs.count
        let r = m.paste(f, offset: Vec2(256, 0))       // east neighbour, sharing x = 256
        #expect(r.merged == 1)
        #expect(m.linedefs.count == linesBefore + 3)
        let shared = m.linedefs.indices.filter { m.linedefs[$0].isTwoSided }
        #expect(shared.count == 1)
        let l = shared[0]
        #expect(Set([m.frontSector(of: l)!, m.backSector(of: l)!]) == [0, 1])
        #expect(m.sidedefs[m.linedefs[l].front!].middle == "-" && m.sidedefs[m.linedefs[l].back!].middle == "-")
        #expect(m.vertices.count == 6)
        #expect(MapChecker.check(m, resources: nil).filter { $0.severity == .error && !$0.message.contains("Player") }.isEmpty)
    }

    @Test func roomOverlappingHalfAWallSplitsIt() {
        var m = MapData(name: "MAP01")
        room(&m, 0, 0, 512, 512)
        var small = MapData(name: "X")
        room(&small, 0, 0, 128, 128)
        let f = small.fragment(sectors: [0])
        // Small room outside the big one, touching the middle of its east wall.
        m.paste(f, offset: Vec2(512, 192))
        let twoSided = m.linedefs.indices.filter { m.linedefs[$0].isTwoSided }
        #expect(twoSided.count == 1)
        #expect(m.length(of: twoSided[0]) == 128)
        #expect(m.sector(at: Vec2(570, 250)) == 1)
        #expect(MapChecker.check(m, resources: nil).filter { $0.message.contains("unclosed") }.isEmpty)
    }

    @Test func pillarStraddlingAWallIsSplitAtTheCrossings() {
        var m = MapData(name: "MAP01")
        room(&m, 0, 0, 512, 512)
        let pillar = Prefabs.builtIn[0]                    // 64×64 centred on origin
        m.paste(pillar, offset: Vec2(512, 256))           // half in, half out of the east wall
        // Crossing points on the wall exist as vertices.
        #expect(m.vertices.contains { $0.x == 512 && $0.y == 224 })
        #expect(m.vertices.contains { $0.x == 512 && $0.y == 288 })
        // Pillar lines outside the room got dropped; inside ones face the room.
        for l in m.linedefs.indices { #expect(m.linedefs[l].front != nil) }
        #expect(!m.linedefs.indices.contains { min(m.start(of: $0).x, m.end(of: $0).x) > 512.5 })
        // The stretch of old wall now inside the pillar is gone.
        #expect(!m.linedefs.indices.contains { l in
            let a = m.start(of: l), b = m.end(of: l)
            return a.x == 512 && b.x == 512 && min(a.y, b.y) >= 224 && max(a.y, b.y) <= 288
        })
        #expect(MapChecker.check(m, resources: nil).filter { $0.message.contains("unclosed") }.isEmpty)
    }
}

@Suite struct PasteResectorTests {
    private func room(_ m: inout MapData, _ x: Double, _ y: Double, _ w: Double, _ h: Double) {
        m.draw(path: [Vec2(x, y), Vec2(x, y + h), Vec2(x + w, y + h), Vec2(x + w, y)], closed: true)
    }

    /// Solid block (counter-clockwise), open on the outside, like the pillar prefab.
    private func block(_ pts: [Vec2]) -> MapFragment {
        var f = MapFragment(name: "Wall")
        f.vertices = pts.map { Vertex(x: $0.x, y: $0.y) }
        for i in pts.indices {
            f.sidedefs.append(Sidedef(middle: "-", sector: MapFragment.openSector))
            f.linedefs.append(Linedef(v1: i, v2: (i + 1) % pts.count, front: f.sidedefs.count - 1))
        }
        return f
    }

    private func closedErrors(_ m: MapData) -> [MapIssue] {
        MapChecker.check(m, resources: nil).filter { $0.message.contains("unclosed") }
    }

    @Test func wallBlockAcrossARoomMakesTwoRooms() {
        var m = MapData(name: "MAP01")
        room(&m, 0, 0, 512, 512)
        m.sectors[0].light = 200
        m.sectors[0].tag = 7
        let wall = block([Vec2(224, -64), Vec2(288, -64), Vec2(288, 576), Vec2(224, 576)])
        let r = m.paste(wall, offset: .zero)
        #expect(r.splitSectors.count == 1)
        #expect(m.sectors.count == 2)
        let west = m.sector(at: Vec2(100, 256)), east = m.sector(at: Vec2(400, 256))
        #expect(west != nil && east != nil && west != east)
        #expect(m.sector(at: Vec2(256, 256)) == nil)
        // The new room is a copy of the old one.
        #expect(m.sectors[1].light == 200 && m.sectors[1].tag == 7)
        #expect(closedErrors(m).isEmpty)
        // Each room's walls all face it.
        for l in m.linedefs.indices {
            let s = m.frontSector(of: l)!
            let mid = (m.start(of: l) + m.end(of: l)) * 0.5
            #expect(s == (mid.x < 256 ? west : east))
        }
    }

    @Test func twoSidedLinePastedAcrossARoomSplitsItLikeDrawing() {
        var m = MapData(name: "MAP01")
        room(&m, 0, 0, 512, 512)
        var f = MapFragment(name: "Line")
        f.vertices = [Vertex(x: 256, y: -64), Vertex(x: 256, y: 576)]
        f.sidedefs = [Sidedef(sector: MapFragment.openSector), Sidedef(sector: MapFragment.openSector)]
        f.linedefs = [Linedef(v1: 0, v2: 1, flags: .twoSided, front: 0, back: 1)]
        let r = m.paste(f, offset: .zero)
        #expect(r.splitSectors.count == 1)
        let west = m.sector(at: Vec2(100, 256)), east = m.sector(at: Vec2(400, 256))
        #expect(west != nil && east != nil && west != east)
        let cut = m.linedefs.indices.filter { m.linedefs[$0].isTwoSided }
        #expect(cut.count == 1)
        #expect(Set([m.frontSector(of: cut[0]), m.backSector(of: cut[0])]) == Set([west, east]))
        #expect(closedErrors(m).isEmpty)
    }

    @Test func pillarInsideARoomDoesNotSplitIt() {
        var m = MapData(name: "MAP01")
        room(&m, 0, 0, 512, 512)
        let r = m.paste(Prefabs.builtIn[0], offset: Vec2(256, 256))
        #expect(r.splitSectors.isEmpty)
        #expect(m.sectors.count == 1)
    }

    @Test func roomCutIntoThreeKeepsTheLargestPiece() {
        var m = MapData(name: "MAP01")
        room(&m, 0, 0, 768, 256)
        let wall = block([Vec2(100, -32), Vec2(132, -32), Vec2(132, 288), Vec2(100, 288)])
        m.paste(wall, offset: .zero)
        let r = m.paste(wall, offset: Vec2(500, 0))
        #expect(r.splitSectors.count == 1)
        #expect(m.sectors.count == 3)
        #expect(m.sector(at: Vec2(300, 100)) == 0)            // the middle (largest) keeps sector 0
        #expect(Set([m.sector(at: Vec2(50, 100)), m.sector(at: Vec2(300, 100)), m.sector(at: Vec2(700, 100))]).count == 3)
        #expect(closedErrors(m).isEmpty)
    }

    @Test func existingSelfReferencingLinesKeepARoomWhole() {
        var m = MapData(name: "MAP01")
        room(&m, 0, 0, 512, 512)
        // A two-sided line with the room on both sides (an old trick), then a pillar elsewhere.
        m.draw(path: [Vec2(256, 0), Vec2(256, 512)], closed: false)
        for i in m.sidedefs.indices { m.sidedefs[i].sector = 0 }
        m.removeUnusedSectors()
        #expect(m.sectors.count == 1 && m.linedefs.contains { $0.isTwoSided })
        let r = m.paste(Prefabs.builtIn[0], offset: Vec2(128, 256))
        #expect(r.splitSectors.isEmpty)
        #expect(m.sectors.count == 1)
    }
}
