import Testing
import Foundation
@testable import BSPCore

@Suite struct SearchTests {
    /// Two rooms side by side sharing a wall, with a few things.
    static func twoRooms() -> MapData {
        var m = MapData(name: "MAP01")
        m.draw(path: [Vec2(0, 0), Vec2(0, 256), Vec2(256, 256), Vec2(256, 0)], closed: true)
        m.draw(path: [Vec2(256, 0), Vec2(256, 256), Vec2(512, 256), Vec2(512, 0)], closed: true)
        for s in m.sidedefs.indices {
            m.sidedefs[s].middle = m.sidedefs[s].middle == "-" ? "-" : "STARTAN3"
            m.sidedefs[s].upper = "STARTAN2"
        }
        m.sectors[0].floorTexture = "FLOOR4_8"; m.sectors[0].ceilingTexture = "CEIL3_5"
        m.sectors[1].floorTexture = "NUKAGE1"; m.sectors[1].ceilingTexture = "FLOOR4_8"
        m.sectors[1].tag = 7
        m.things = [Thing(x: 64, y: 64, type: 3001), Thing(x: 300, y: 64, type: 3001), Thing(x: 128, y: 128, type: 1)]
        return m
    }

    @Test func globMatching() {
        #expect(MapSearch.nameMatches("STARTAN3", pattern: "startan3"))
        #expect(MapSearch.nameMatches("STARTAN3", pattern: "START*"))
        #expect(MapSearch.nameMatches("STARTAN3", pattern: "*AN?"))
        #expect(!MapSearch.nameMatches("STARTAN3", pattern: "START"))
        #expect(MapSearch.nameMatches("NUKAGE1", pattern: "*"))
        #expect(!MapSearch.nameMatches("NUKAGE1", pattern: "NUK?"))
    }

    @Test func findsFlatsByFloorAndCeiling() {
        let m = Self.twoRooms()
        var q = MapSearch.Query(kind: .flat, value: "FLOOR4_8")
        #expect(MapSearch.find(q, in: m) == [0, 1])
        q.ceilings = false
        #expect(MapSearch.find(q, in: m) == [0])
        q.ceilings = true; q.floors = false
        #expect(MapSearch.find(q, in: m) == [1])
    }

    @Test func replaceWallTextureOnlyInChosenParts() {
        var m = Self.twoRooms()
        var q = MapSearch.Query(kind: .wallTexture, value: "STARTAN*")
        q.wallParts = [.upper]
        let changed = MapSearch.replace(q, with: "brick1", in: &m)
        #expect(changed == m.sidedefs.count)
        #expect(m.sidedefs.allSatisfy { $0.upper == "BRICK1" })
        #expect(m.sidedefs.allSatisfy { $0.middle != "BRICK1" })
    }

    @Test func replaceThingTypeWithinSelection() {
        var m = Self.twoRooms()
        var q = MapSearch.Query(kind: .thingType, value: "3001")
        #expect(MapSearch.find(q, in: m) == [0, 1])
        q.within = [1]
        #expect(MapSearch.replace(q, with: "3002", in: &m) == 1)
        #expect(m.things.map(\.type) == [3001, 3002, 1])
    }

    @Test func numericAndInvalidQueries() {
        var m = Self.twoRooms()
        #expect(MapSearch.find(.init(kind: .sectorTag, value: "7"), in: m) == [1])
        #expect(MapSearch.find(.init(kind: .sectorTag, value: "seven"), in: m).isEmpty)
        #expect(MapSearch.replace(.init(kind: .sectorTag, value: "7"), with: "x", in: &m) == 0)
        #expect(MapSearch.replace(.init(kind: .sectorTag, value: "7"), with: "9", in: &m) == 1)
        #expect(m.sectors[1].tag == 9)
    }

    @Test func movePlayerStartKeepsNodesAndAddsStartWhenMissing() {
        var m = Self.twoRooms()
        m.compiled = NodeBuilder.build(m)
        m.movePlayerStart(to: Vec2(300.4, 100.6), angle: -90)
        let p1 = try! #require(m.things.first { $0.type == 1 })
        #expect(p1.x == 300 && p1.y == 101 && p1.angle == 270)
        #expect(m.compiled != nil)
        #expect(m.things.filter { $0.type == 1 }.count == 1)

        m.things.removeAll { $0.type == 1 }
        m.movePlayerStart(to: Vec2(10, 10), angle: 45)
        #expect(m.things.filter { $0.type == 1 }.count == 1)
    }
}
