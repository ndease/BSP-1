import Testing
@testable import BSPCore

@Test func corridorBetweenRoomsKeepsRoomSectors() {
    var m = MapData(name: "MAP01")
    m.draw(path: [Vec2(0, 0), Vec2(0, 256), Vec2(256, 256), Vec2(256, 0)], closed: true)
    m.draw(path: [Vec2(448, 0), Vec2(448, 256), Vec2(704, 256), Vec2(704, 0)], closed: true)
    m.sectors[0].tag = 7
    m.draw(path: [Vec2(256, 64), Vec2(256, 192), Vec2(448, 192), Vec2(448, 64)], closed: true)
    #expect(m.sectors.count == 3)
    #expect(m.sector(at: Vec2(128, 128)) == 0)
    #expect(m.sectors[0].tag == 7)
    #expect(m.sector(at: Vec2(600, 128)) == 1)
    #expect(m.sector(at: Vec2(300, 128)) == 2)
    #expect(m.linedefs.filter { $0.back != nil }.count == 2)
    for l in m.linedefs where l.back != nil {
        #expect(m.sidedefs[l.front!].middle == "-" && m.sidedefs[l.back!].middle == "-")
    }
    // Looking from room A into the corridor sees through the opening to room B's far wall.
    let hit = m.pickSurface(origin: (128, 128, 41), direction: (1, 0, 0))
    #expect(abs((hit?.point.x ?? 0) - 704) < 0.01)
}
