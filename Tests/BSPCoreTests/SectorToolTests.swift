import Testing
import Foundation
@testable import BSPCore

@Suite struct SectorToolTests {
    /// Two 256-square rooms side by side sharing the wall at x = 256.
    static func twoRooms() -> MapData {
        var m = MapData(name: "MAP01")
        m.draw(path: [Vec2(0, 0), Vec2(0, 256), Vec2(256, 256), Vec2(256, 0)], closed: true)
        m.draw(path: [Vec2(256, 0), Vec2(256, 256), Vec2(512, 256), Vec2(512, 0)], closed: true)
        m.sectors[1].floorTexture = "NUKAGE1"
        m.sectors[1].light = 96
        return m
    }

    static func closed(_ m: MapData) -> Bool {
        MapChecker.check(m, resources: nil).allSatisfy { !$0.message.lowercased().contains("unclosed") }
    }

    @Test func joinKeepsFirstSectorsSettingsAndTheWall() throws {
        var m = Self.twoRooms()
        let lines = m.linedefs.count
        let k = m.joinSectors([1, 0], merge: false)
        let keeper = try #require(k)
        #expect(m.sectors.count == 1 && keeper == 0)
        #expect(m.sectors[0].floorTexture == "NUKAGE1" && m.sectors[0].light == 96)
        #expect(m.linedefs.count == lines)
        #expect(m.sector(at: Vec2(128, 128)) == 0 && m.sector(at: Vec2(384, 128)) == 0)
    }

    @Test func mergeRemovesTheLineBetween() {
        var m = Self.twoRooms()
        let lines = m.linedefs.count
        m.joinSectors([0, 1], merge: true)
        #expect(m.sectors.count == 1)
        #expect(m.linedefs.count == lines - 1)
        #expect(m.linedefs.allSatisfy { $0.back == nil })
        #expect(m.sector(at: Vec2(256, 128)) == 0)
        #expect(Self.closed(m))
        #expect(m.sectors[0].floorTexture != "NUKAGE1")
    }

    @Test func joinNeedsTwoSectors() {
        var m = Self.twoRooms()
        #expect(m.joinSectors([0], merge: true) == nil)
        #expect(m.joinSectors([0, 0], merge: true) == nil)
        #expect(m.sectors.count == 2)
    }

    @Test func gradientAndStepFollowSelectionOrder() {
        var m = MapData(name: "MAP01")
        m.drawGrid(Vec2(0, 0), Vec2(512, 128), cols: 4, rows: 1)
        #expect(m.sectors.count == 4)
        // Order the sectors left to right.
        let order = m.sectors.indices.sorted { m.sectorCenterX($0) < m.sectorCenterX($1) }
        m.sectors[order[0]].light = 200
        m.sectors[order[3]].light = 80
        m.gradient(order, .light)
        #expect(order.map { m.sectors[$0].light } == [200, 160, 120, 80])
        m.step(order, .floor, by: 8)
        #expect(order.map { m.sectors[$0].floorHeight } == [0, 8, 16, 24])
        m.step(Array(order.reversed()), .light, by: -100)
        #expect(m.sectors[order[0]].light == 0)   // clamped
    }

    @Test func arcBulgesLeftForPositiveAngles() {
        let pts = MapData.arcPoints(from: Vec2(0, 0), to: Vec2(128, 0), degrees: 180, segments: 4)
        #expect(pts.count == 3)
        // A half circle on a 128 chord has radius 64 around the midpoint.
        for p in pts { #expect(abs(p.distance(to: Vec2(64, 0)) - 64) < 0.001) }
        #expect(pts.allSatisfy { $0.y > 0 })
        #expect(abs(pts[1].y - 64) < 0.001)
        let right = MapData.arcPoints(from: Vec2(0, 0), to: Vec2(128, 0), degrees: -90, segments: 2)
        #expect(right.count == 1 && right[0].y < 0)
    }

    @Test func curvingAWallKeepsTheRoomClosed() throws {
        var m = MapData(name: "MAP01")
        m.draw(path: [Vec2(0, 0), Vec2(0, 256), Vec2(256, 256), Vec2(256, 0)], closed: true)
        let bottom = try #require(m.linedefs.indices.first { m.start(of: $0).y == 0 && m.end(of: $0).y == 0 })
        let lines = m.linedefs.count
        let pieces = m.curve(linedef: bottom, degrees: 90, segments: 8)
        #expect(pieces.count == 8)
        #expect(m.linedefs.count == lines + 7)
        #expect(Self.closed(m))
        // Pieces run end to end, and front offsets grow along the curve.
        for (p, q) in zip(pieces, pieces.dropFirst()) { #expect(m.linedefs[p].v2 == m.linedefs[q].v1) }
        let offsets = pieces.compactMap { m.linedefs[$0].front.map { m.sidedefs[$0].xOffset } }
        #expect(offsets == offsets.sorted() && offsets.first == 0 && offsets.last! > 0)
    }

    @Test func shapes() {
        #expect(MapData.ellipsePath(Vec2(0, 0), Vec2(256, 256), sides: 16).count == 16)
        #expect(MapData.rectanglePath(Vec2(0, 0), Vec2(64, 32)).count == 4)
        var m = MapData(name: "MAP01")
        m.drawGrid(Vec2(0, 0), Vec2(256, 256), cols: 2, rows: 2)
        #expect(m.sectors.count == 4)
        #expect(Self.closed(m))
        var e = MapData(name: "MAP01")
        e.draw(path: MapData.ellipsePath(Vec2(0, 0), Vec2(512, 256), sides: 24), closed: true)
        #expect(e.sectors.count == 1 && e.sector(at: Vec2(256, 128)) == 0)
    }
}

extension MapData {
    /// Average x of a sector's vertices (test helper).
    func sectorCenterX(_ s: Int) -> Double {
        let vs = vertices(ofSectors: [s]).map { vertices[$0].x }
        return vs.reduce(0, +) / Double(max(vs.count, 1))
    }
}
