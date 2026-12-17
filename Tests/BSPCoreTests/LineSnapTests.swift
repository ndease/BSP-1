import Testing
@testable import BSPCore

@Suite struct LineSnapTests {
    /// A 256×256 room plus one diagonal line, drawn the way the editor draws.
    func room() -> MapData {
        var m = MapData(name: "MAP01")
        m.draw(path: MapData.rectanglePath(Vec2(0, 0), Vec2(256, 256)), closed: true)
        m.draw(path: [Vec2(400, 0), Vec2(437, 101)], closed: false)
        return m
    }

    func line(_ m: MapData, _ a: Vec2, _ b: Vec2) -> Int {
        m.linedefs.indices.first { (m.start(of: $0) == a && m.end(of: $0) == b) || (m.start(of: $0) == b && m.end(of: $0) == a) }!
    }

    @Test func snapsToGridCrossingOnAStraightLine() {
        let m = room()
        let bottom = line(m, Vec2(0, 0), Vec2(256, 0))
        #expect(m.snapPoint(onLinedef: bottom, near: Vec2(70, 5), grid: 32) == Vec2(64, 0))
        #expect(m.snapPoint(onLinedef: bottom, near: Vec2(70, -5), grid: nil) == Vec2(70, 0))
        // Past the end, it stays on the line.
        #expect(m.snapPoint(onLinedef: bottom, near: Vec2(300, 3), grid: nil) == Vec2(256, 0))
    }

    @Test func diagonalSnapsLandOnTheLine() {
        let m = room()
        let diag = line(m, Vec2(400, 0), Vec2(437, 101))
        let a = m.start(of: diag), b = m.end(of: diag)
        for grid in [nil, 8.0, 16, 32, 64] as [Double?] {
            for i in 0...40 {
                let t = Double(i) / 40
                let p = a + (b - a) * t + Vec2(3, -2)
                let s = m.snapPoint(onLinedef: diag, near: p, grid: grid)
                #expect(s.x == s.x.rounded() && s.y == s.y.rounded())
                #expect(Geo.distance(s, segmentFrom: a, to: b) < 0.5, "\(p) → \(s) grid \(String(describing: grid))")
            }
        }
    }

    @Test func drawingOnASnappedPointSplitsTheLine() {
        var m = room()
        let bottom = line(m, Vec2(0, 0), Vec2(256, 0))
        let diag = line(m, Vec2(400, 0), Vec2(437, 101))
        let p = m.snapPoint(onLinedef: bottom, near: Vec2(100, 4), grid: 16)
        let q = m.snapPoint(onLinedef: diag, near: Vec2(420, 50), grid: 16)
        let lines = m.linedefs.count
        m.draw(path: [p, Vec2(100, -64), q], closed: false)
        // Both lines were split at the new vertices: 2 splits + 2 drawn segments.
        #expect(m.linedefs.count == lines + 4)
        for v in [p, q] {
            let vi = m.vertices.firstIndex { $0.point == v }!
            #expect(m.linedefs.filter { $0.v1 == vi || $0.v2 == vi }.count == 3)
        }
    }
}
