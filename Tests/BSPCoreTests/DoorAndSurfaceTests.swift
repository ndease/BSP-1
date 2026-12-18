import Testing
import Foundation
@testable import BSPCore

@Suite struct DoorAndSurfaceTests {
    /// Two 256×256 rooms sharing the line x = 256.
    func twoRooms() -> (MapData, Int) {
        var m = MapData(name: "MAP01")
        m.draw(path: [Vec2(0, 0), Vec2(0, 256), Vec2(512, 256), Vec2(512, 0)], closed: true)
        m.draw(path: [Vec2(256, 0), Vec2(256, 256)], closed: false)
        let shared = m.linedefs.indices.first { m.linedefs[$0].back != nil }!
        return (m, shared)
    }

    @Test func insertDoorCarvesWorkingDoor() throws {
        var (m, line) = twoRooms()
        var style = DoorStyle()
        style.depth = 16
        let door = try m.insertDoor(at: line, style: style) { $0 == "BIGDOOR2" ? 128 : nil }
        #expect(m.sectors.count == 3)
        #expect(m.sector(at: Vec2(256, 128)) == door)
        #expect(m.sectors[door].ceilingHeight == m.sectors[door].floorHeight)
        let faces = m.linedefs.indices.filter { m.linedefs[$0].special == 1 }
        #expect(faces.count == 2)
        for f in faces {
            #expect(m.backSector(of: f) == door)
            #expect(m.sidedefs[m.linedefs[f].front!].upper == "BIGDOOR2")
            #expect(!m.linedefs[f].flags.contains(.upperUnpegged))
        }
        let jambs = m.linedefs.indices.filter { m.linedefs[$0].back == nil && m.frontSector(of: $0) == door }
        #expect(jambs.count == 4)
        #expect(jambs.allSatisfy { m.sidedefs[m.linedefs[$0].front!].middle == "DOORTRAK" && m.linedefs[$0].flags.contains(.lowerUnpegged) })
        #expect(MapChecker.check(m, resources: nil).allSatisfy { !$0.message.contains("unclosed") })
        #expect(!NodeBuilder.build(m).segs.isEmpty)
    }

    @Test func keyedDoorUsesKeySpecialAndTracks() throws {
        var (m, line) = twoRooms()
        var style = DoorStyle()
        style.key = .red
        style.track = DoorStyle.keyTrack(.red)!
        let door = try m.insertDoor(at: line, style: style)
        #expect(m.linedefs.filter { $0.special == 28 }.count == 2)
        #expect(m.linedefs.indices.contains { m.frontSector(of: $0) == door && m.sidedefs[m.linedefs[$0].front!].middle == "DOORRED" })
    }

    @Test func remoteLockedDoorIsTaggedAndOpenedByItsSwitch() throws {
        var (m, line) = twoRooms()
        var style = DoorStyle()
        style.key = .blue
        style.track = DoorStyle.keyTrack(.blue)!
        style.remote = true
        style.tag = 7
        let door = try m.insertDoor(at: line, style: style)
        #expect(m.sectors[door].tag == 7)
        // The faces don't open it; only the switch does.
        let faces = m.linedefs.indices.filter { m.backSector(of: $0) == door && m.frontSector(of: $0) != nil }
        #expect(faces.count == 2 && faces.allSatisfy { m.linedefs[$0].special == 0 })
        #expect(m.linedefs.indices.contains { m.frontSector(of: $0) == door && m.sidedefs[m.linedefs[$0].front!].middle == "DOORBLU" })
        let wall = m.linedefs.indices.first { m.linedefs[$0].back == nil && m.frontSector(of: $0) != door }!
        m.makeDoorSwitch(wall, special: style.switchSpecial, tag: style.tag)
        #expect(m.linedefs[wall].special == 133 && m.linedefs[wall].tag == 7)
        #expect(MapChecker.check(m, resources: nil).allSatisfy { !$0.message.lowercased().contains("tag") })
    }

    @Test func switchSpecialsMatchVanilla() {
        var s = DoorStyle()
        s.remote = true
        let keyed: [(DoorKey, Int, Int)] = [(.blue, 133, 99), (.red, 135, 134), (.yellow, 137, 136)]
        for (key, once, repeats) in keyed {
            s.key = key
            s.switchRepeats = false; #expect(s.switchSpecial == once)
            s.switchRepeats = true; #expect(s.switchSpecial == repeats)
            #expect(s.remoteKeyedIsFixed)
        }
        s.key = .none
        let open: [(DoorBehavior, Bool, Int, Int)] = [(.openWaitClose, false, 29, 63), (.openWaitClose, true, 111, 114),
                                                      (.stayOpen, false, 103, 61), (.stayOpen, true, 112, 115)]
        for (b, fast, once, repeats) in open {
            s.behavior = b; s.fast = fast
            s.switchRepeats = false; #expect(s.switchSpecial == once)
            s.switchRepeats = true; #expect(s.switchSpecial == repeats)
        }
        // Every one of them is a switch (S1/SR) door special in the game's list.
        for sp in [29, 63, 111, 114, 103, 61, 112, 115, 133, 99, 135, 134, 137, 136] {
            let def = GameConfig.lineSpecial(sp)
            #expect(def.category == "Door" && (def.trigger == "S1" || def.trigger == "SR"), "#\(sp)")
        }
        #expect(!s.remoteKeyedIsFixed)
        #expect(s.activatingSpecial == s.switchSpecial)
    }

    @Test func insertDoorNeedsWalls() {
        var m = MapData(name: "MAP01")
        m.draw(path: [Vec2(0, 0), Vec2(0, 512), Vec2(512, 512), Vec2(512, 0)], closed: true)
        m.draw(path: [Vec2(128, 128), Vec2(128, 384), Vec2(384, 384), Vec2(384, 128)], closed: true)
        let inner = m.linedefs.indices.first { m.linedefs[$0].back != nil }!
        #expect(throws: DoorError.self) { try m.insertDoor(at: inner, style: DoorStyle()) }
    }

    @Test func makeDoorOnSector() throws {
        var (m, line) = twoRooms()
        // Make the right room a (wide) door.
        let right = m.backSector(of: line)!
        try m.makeDoor(sector: right, style: DoorStyle())
        #expect(m.sectors[right].ceilingHeight == m.sectors[right].floorHeight)
        #expect(m.linedefs[line].special == 1 || m.linedefs.contains { $0.special == 1 })
    }

    @Test func pickingHitsWallsFloorsAndUppers() {
        var (m, line) = twoRooms()
        let right = m.sector(at: Vec2(400, 128))!
        m.sectors[right].ceilingHeight = 64
        // Looking east from the left room at eye height: hits the upper of the shared line.
        let up = m.pickSurface(origin: (128, 128, 100), direction: (1, 0, 0))
        if case let .wall(l, _, part)? = up?.surface { #expect(l == line); #expect(part == .upper) } else { Issue.record("no upper hit: \(String(describing: up?.surface))") }
        // Looking east lower down passes through into the right room's far wall.
        let mid = m.pickSurface(origin: (128, 128, 41), direction: (1, 0, 0))
        if case let .wall(_, front, part)? = mid?.surface { #expect(part == .middle); #expect(front) } else { Issue.record("no wall hit") }
        #expect(abs((mid?.point.x ?? 0) - 512) < 0.01)
        // Looking down hits the floor.
        let fl = m.pickSurface(origin: (128, 128, 41), direction: (0.2, 0, -1))
        #expect(fl?.surface == .floor(sector: m.sector(at: Vec2(128, 128))!))
        // Painting round-trips.
        m.setTexture("COMPBLUE", on: mid!.surface)
        #expect(m.texture(of: mid!.surface) == "COMPBLUE")
        #expect(m.outline(of: mid!.surface).first?.count == 4)
    }

    @Test func alignChainsOffsets() {
        var m = MapData(name: "MAP01")
        m.draw(path: [Vec2(0, 0), Vec2(0, 100), Vec2(100, 100), Vec2(100, 0)], closed: true)
        let walls = m.linedefs.indices.map { SurfaceRef.wall(line: $0, front: true, part: .middle) }
        let changed = m.alignWallsX(walls) { _ in 64 }
        #expect(changed == 3)
        let offsets = Set(m.sidedefs.map(\.xOffset))
        #expect(offsets == [0, 36, 8, 44])
    }
}
