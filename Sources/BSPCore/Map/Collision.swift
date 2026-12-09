import Foundation

/// Doom-style player movement for the 3D preview: a 16-unit circle that slides along walls,
/// climbs steps up to 24 units, needs 56 units of headroom and bumps into solid things.
public struct WalkCollider: Sendable {
    public static let radius = 16.0
    public static let height = 56.0
    public static let maxStep = 24.0

    struct Wall { var a: Vec2, b: Vec2, front: Int?, back: Int?, impassable: Bool }
    let map: MapData
    let walls: [Wall]
    let solids: [(Vec2, Double)]
    /// Uniform grid over the walls so each move only tests nearby lines.
    let cell = 128.0
    let grid: [Int64: [Int]]

    public init(map: MapData) {
        self.map = map
        var walls: [Wall] = []
        var grid: [Int64: [Int]] = [:]
        for l in map.linedefs.indices {
            let a = map.start(of: l), b = map.end(of: l)
            walls.append(Wall(a: a, b: b, front: map.frontSector(of: l), back: map.backSector(of: l),
                              impassable: map.linedefs[l].flags.contains(.impassable)))
            let pad = WalkCollider.radius + 1
            let x0 = Int(floor((min(a.x, b.x) - pad) / 128)), x1 = Int(floor((max(a.x, b.x) + pad) / 128))
            let y0 = Int(floor((min(a.y, b.y) - pad) / 128)), y1 = Int(floor((max(a.y, b.y) + pad) / 128))
            if (x1 - x0 + 1) * (y1 - y0 + 1) > 4096 { continue }   // absurdly long line; skip grid
            for x in x0...x1 { for y in y0...y1 { grid[Self.key(x, y), default: []].append(l) } }
        }
        self.walls = walls
        self.grid = grid
        self.solids = map.things.compactMap { t in
            let def = GameConfig.thing(t.type)
            let solid = def.category == .monsters || def.category == .obstacles || (def.category == .lights && t.type != 34)
            return solid ? (t.point, Double(def.radius)) : nil
        }
    }

    static func key(_ x: Int, _ y: Int) -> Int64 { Int64(x) << 32 ^ Int64(UInt32(bitPattern: Int32(truncatingIfNeeded: y))) }

    func nearby(_ p: Vec2) -> [Int] {
        let cx = Int(floor(p.x / cell)), cy = Int(floor(p.y / cell))
        return grid[Self.key(cx, cy)] ?? []
    }

    /// Floor height under a point (sector at the centre).
    public func floorHeight(at p: Vec2) -> Double? {
        map.sector(at: p).flatMap { $0 < map.sectors.count ? Double(map.sectors[$0].floorHeight) : nil }
    }

    func blocks(_ w: Wall, feet: Double, from p: Vec2) -> Bool {
        guard let f = w.front, let b = w.back, f < map.sectors.count, b < map.sectors.count, !w.impassable else { return true }
        let fs = map.sectors[f], bs = map.sectors[b]
        let openTop = Double(min(fs.ceilingHeight, bs.ceilingHeight))
        let openBottom = Double(max(fs.floorHeight, bs.floorHeight))
        if openTop - openBottom < WalkCollider.height { return true }       // closed door, low gap
        if openBottom - feet > WalkCollider.maxStep { return true }         // too high to step up
        if openTop - feet < WalkCollider.height { return true }             // would bump head
        return false
    }

    /// Moves from `p` toward `p + delta`, sliding along anything solid. `feet` is the current floor.
    public func move(from p: Vec2, by delta: Vec2, feet: Double) -> Vec2 {
        let r = WalkCollider.radius
        let steps = max(1, Int((delta.length / 8).rounded(.up)))
        var pos = p
        for _ in 0..<steps {
            pos = pos + delta / Double(steps)
            for _ in 0..<4 {
                var pushed = false
                for i in nearby(pos) {
                    let w = walls[i]
                    let d = w.b - w.a
                    let len2 = d.dot(d)
                    guard len2 > 0 else { continue }
                    let t = max(0, min(1, (pos - w.a).dot(d) / len2))
                    let closest = w.a + d * t
                    let off = pos - closest
                    let dist = off.length
                    guard dist < r, blocks(w, feet: feet, from: pos) else { continue }
                    // Push out on the side we came from (the side `p` started on).
                    var n: Vec2
                    if dist > 1e-6 { n = off / dist } else { n = Vec2(-d.y, d.x) / sqrt(len2) }
                    let startSide = d.cross(p - w.a), nowSide = d.cross(pos - w.a)
                    if startSide * nowSide < 0 && t > 0 && t < 1 { n = n * -1 }  // crossed it: push back
                    pos = closest + n * r
                    pushed = true
                }
                for (c, tr) in solids {
                    let off = pos - c
                    let dist = off.length, minD = tr + r
                    guard dist < minD, dist > 1e-6, (p - c).length >= minD - 0.5 else { continue }
                    pos = c + off / dist * minD
                    pushed = true
                }
                if !pushed { break }
            }
        }
        return pos
    }
}
