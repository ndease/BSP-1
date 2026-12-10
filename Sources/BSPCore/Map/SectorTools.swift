import Foundation

/// A sector value that gradients can step: floor height, ceiling height or light level.
public enum SectorProperty: String, CaseIterable, Sendable {
    case floor = "Floor", ceiling = "Ceiling", light = "Light"

    public var range: ClosedRange<Int> { self == .light ? 0...255 : -32768...32767 }

    public func value(of s: Sector) -> Int {
        switch self { case .floor: s.floorHeight; case .ceiling: s.ceilingHeight; case .light: s.light }
    }
    public func set(_ v: Int, on s: inout Sector) {
        let v = min(max(v, range.lowerBound), range.upperBound)
        switch self { case .floor: s.floorHeight = v; case .ceiling: s.ceilingHeight = v; case .light: s.light = v }
    }
}

extension MapData {

    // MARK: - Join / merge

    /// Joins sectors into the first one in `order`, which keeps its settings: every side that
    /// faced another of them now faces it. With `merge`, the lines between them are removed too.
    /// Returns the kept sector's index afterwards (indices shift as the others are removed),
    /// or nil if fewer than two valid sectors were given.
    @discardableResult
    public mutating func joinSectors(_ order: [Int], merge: Bool) -> Int? {
        var seen = Set<Int>()
        let ids = order.filter { $0 >= 0 && $0 < sectors.count && seen.insert($0).inserted }
        guard ids.count >= 2, let keeper = ids.first else { return nil }
        let set = Set(ids)

        // Lines that separate two of the joined sectors (decided before sides are reassigned).
        var between = Set<Int>()
        if merge {
            for l in linedefs.indices {
                if let f = frontSector(of: l), let b = backSector(of: l), f != b, set.contains(f), set.contains(b) {
                    between.insert(l)
                }
            }
        }
        for s in sidedefs.indices where set.contains(sidedefs[s].sector) { sidedefs[s].sector = keeper }
        if !between.isEmpty { delete(linedefs: between) }

        let used = Set(sidedefs.map(\.sector))
        let unused = Set(sectors.indices).subtracting(used)
        let newKeeper = keeper - unused.filter { $0 < keeper }.count
        removeUnusedSectors()
        compiled = nil
        return newKeeper
    }

    // MARK: - Gradients

    /// Spreads a value evenly across sectors in `order`, from the first sector's value to the
    /// last's. The ends keep their values; the ones between are rounded to whole units.
    public mutating func gradient(_ order: [Int], _ p: SectorProperty) {
        let ids = order.filter { $0 >= 0 && $0 < sectors.count }
        guard ids.count >= 3, let a = ids.first, let b = ids.last else { return }
        let from = Double(p.value(of: sectors[a])), to = Double(p.value(of: sectors[b]))
        let n = Double(ids.count - 1)
        for (i, s) in ids.enumerated() {
            p.set(Int((from + (to - from) * Double(i) / n).rounded()), on: &sectors[s])
        }
    }

    /// Steps a value across sectors in `order`: each is the first one's value plus `step` times
    /// its position (0, step, 2×step…), e.g. stairs that rise 8 per step.
    public mutating func step(_ order: [Int], _ p: SectorProperty, by step: Int) {
        let ids = order.filter { $0 >= 0 && $0 < sectors.count }
        guard ids.count >= 2, let a = ids.first else { return }
        let base = p.value(of: sectors[a])
        for (i, s) in ids.enumerated() { p.set(base + step * i, on: &sectors[s]) }
    }

    // MARK: - Curves

    /// Points (excluding the ends) of a circular arc from `a` to `b` spanning `degrees`
    /// (1–359) in `segments` pieces. Positive `degrees` bulge to the left of a→b (the back
    /// side), negative to the right (the front side).
    public static func arcPoints(from a: Vec2, to b: Vec2, degrees: Double, segments: Int) -> [Vec2] {
        let theta = min(abs(degrees), 359) * .pi / 180
        let d = b - a, c = d.length
        guard segments >= 2, theta > 0.001, c > 0.001 else { return [] }
        let left = Vec2(-d.y / c, d.x / c)
        let side: Double = degrees >= 0 ? 1 : -1
        let r = c / (2 * sin(theta / 2))
        let mid = (a + b) / 2
        // Centre sits on the far side of the chord from the bulge (or the near side past 180°).
        let center = mid - left * (side * r * cos(theta / 2))
        let start = atan2(a.y - center.y, a.x - center.x)
        // Sweep the way that passes through the bulge's apex.
        let apex = mid + left * (side * r * (1 - cos(theta / 2)))
        let apexAngle = atan2(apex.y - center.y, apex.x - center.x)
        func wrap(_ x: Double) -> Double { atan2(sin(x), cos(x)) }
        let dir: Double = abs(wrap(start + theta / 2 - apexAngle)) < abs(wrap(start - theta / 2 - apexAngle)) ? 1 : -1
        return (1..<segments).map { i in
            let ang = start + dir * theta * Double(i) / Double(segments)
            return Vec2(center.x + r * cos(ang), center.y + r * sin(ang))
        }
    }

    /// Bends linedef `l` into an arc of `segments` lines (see `arcPoints`). New corners are
    /// rounded to whole units and texture offsets follow the arc's length. Returns the
    /// linedefs that make up the curve, in order from v1 to v2.
    @discardableResult
    public mutating func curve(linedef l: Int, degrees: Double, segments: Int) -> [Int] {
        guard l >= 0, l < linedefs.count else { return [] }
        let a = start(of: l), b = end(of: l)
        let arc = Self.arcPoints(from: a, to: b, degrees: degrees, segments: segments)
            .map { Vec2($0.x.rounded(), $0.y.rounded()) }
        guard !arc.isEmpty else { return [l] }
        let frontX = linedefs[l].front.map { sidedefs[$0].xOffset }
        let backX = linedefs[l].back.map { sidedefs[$0].xOffset }

        // Split along the straight line first (so each split lands on the piece it should),
        // then move the new corners out onto the arc.
        var pieces = [l]
        var corners: [Int] = []
        for i in 1..<segments {
            let p = a + (b - a) * (Double(i) / Double(segments))
            vertices.append(Vertex(x: p.x, y: p.y))
            let nv = vertices.count - 1
            let cur = pieces.last!
            var second = linedefs[cur]
            second.v1 = nv
            if let f = linedefs[cur].front { sidedefs.append(sidedefs[f]); second.front = sidedefs.count - 1 }
            if let bk = linedefs[cur].back { sidedefs.append(sidedefs[bk]); second.back = sidedefs.count - 1 }
            linedefs[cur].v2 = nv
            linedefs.append(second)
            pieces.append(linedefs.count - 1)
            corners.append(nv)
        }
        for (v, p) in zip(corners, arc) { vertices[v].x = p.x; vertices[v].y = p.y }

        // Offsets: the front runs v1→v2, the back v2→v1.
        let lengths = pieces.map { (end(of: $0) - start(of: $0)).length }
        let total = lengths.reduce(0, +)
        var run = 0.0
        for (piece, len) in zip(pieces, lengths) {
            if let f = linedefs[piece].front, let x = frontX { sidedefs[f].xOffset = x + Int(run.rounded()) }
            if let bk = linedefs[piece].back, let x = backX { sidedefs[bk].xOffset = x + Int((total - run - len).rounded()) }
            run += len
        }
        compiled = nil
        return pieces
    }

    // MARK: - Shapes

    /// Corners of an axis-aligned rectangle between two opposite corners.
    public static func rectanglePath(_ a: Vec2, _ b: Vec2) -> [Vec2] {
        [Vec2(a.x, a.y), Vec2(a.x, b.y), Vec2(b.x, b.y), Vec2(b.x, a.y)]
    }

    /// A polygon of `sides` points inscribed in the ellipse that fills the box a–b, starting
    /// at the top and rounded to whole units.
    public static func ellipsePath(_ a: Vec2, _ b: Vec2, sides: Int) -> [Vec2] {
        let n = max(3, sides)
        let c = (a + b) / 2
        let rx = abs(b.x - a.x) / 2, ry = abs(b.y - a.y) / 2
        var pts: [Vec2] = []
        for k in 0..<n {
            let ang = .pi / 2 + 2 * .pi * Double(k) / Double(n)
            let p = Vec2((c.x + rx * cos(ang)).rounded(), (c.y + ry * sin(ang)).rounded())
            if pts.last != p { pts.append(p) }
        }
        if pts.count > 1, pts.first == pts.last { pts.removeLast() }
        return pts
    }

    /// Draws a rectangle split into `cols` × `rows` sectors. Returns the lines created.
    @discardableResult
    public mutating func drawGrid(_ a: Vec2, _ b: Vec2, cols: Int, rows: Int, defaults: EditDefaults = EditDefaults()) -> [Int] {
        let x0 = min(a.x, b.x), x1 = max(a.x, b.x), y0 = min(a.y, b.y), y1 = max(a.y, b.y)
        guard x1 > x0, y1 > y0 else { return [] }
        var made = draw(path: Self.rectanglePath(Vec2(x0, y0), Vec2(x1, y1)), closed: true, defaults: defaults)
        let cols = max(1, cols), rows = max(1, rows)
        for i in 1..<cols {
            let x = (x0 + (x1 - x0) * Double(i) / Double(cols)).rounded()
            made += draw(path: [Vec2(x, y0), Vec2(x, y1)], closed: false, defaults: defaults)
        }
        for j in 1..<rows {
            let y = (y0 + (y1 - y0) * Double(j) / Double(rows)).rounded()
            made += draw(path: [Vec2(x0, y), Vec2(x1, y)], closed: false, defaults: defaults)
        }
        return made
    }
}
