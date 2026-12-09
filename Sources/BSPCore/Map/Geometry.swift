import Foundation

public struct Vec2: Hashable, Sendable {
    public var x: Double
    public var y: Double
    @inline(__always) public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
    public static let zero = Vec2(0, 0)

    @inline(__always) public static func + (a: Vec2, b: Vec2) -> Vec2 { Vec2(a.x + b.x, a.y + b.y) }
    @inline(__always) public static func - (a: Vec2, b: Vec2) -> Vec2 { Vec2(a.x - b.x, a.y - b.y) }
    @inline(__always) public static func * (a: Vec2, s: Double) -> Vec2 { Vec2(a.x * s, a.y * s) }
    @inline(__always) public static func / (a: Vec2, s: Double) -> Vec2 { Vec2(a.x / s, a.y / s) }
    @inline(__always) public func dot(_ b: Vec2) -> Double { x * b.x + y * b.y }
    @inline(__always) public func cross(_ b: Vec2) -> Double { x * b.y - y * b.x }
    public var length: Double { (x * x + y * y).squareRoot() }
    public var lengthSquared: Double { x * x + y * y }
    public var normalized: Vec2 { let l = length; return l > 0 ? self / l : .zero }
    public var perpendicular: Vec2 { Vec2(-y, x) }
    public func distance(to b: Vec2) -> Double { (self - b).length }
}

public struct Rect: Hashable, Sendable {
    public var minX: Double, minY: Double, maxX: Double, maxY: Double
    public init(minX: Double, minY: Double, maxX: Double, maxY: Double) {
        self.minX = minX; self.minY = minY; self.maxX = maxX; self.maxY = maxY
    }
    public init(_ a: Vec2, _ b: Vec2) {
        minX = min(a.x, b.x); minY = min(a.y, b.y); maxX = max(a.x, b.x); maxY = max(a.y, b.y)
    }
    public static let empty = Rect(minX: .infinity, minY: .infinity, maxX: -.infinity, maxY: -.infinity)
    public var isEmpty: Bool { minX > maxX || minY > maxY }
    public var width: Double { maxX - minX }
    public var height: Double { maxY - minY }
    public var center: Vec2 { Vec2((minX + maxX) / 2, (minY + maxY) / 2) }
    public mutating func include(_ p: Vec2) {
        minX = min(minX, p.x); minY = min(minY, p.y); maxX = max(maxX, p.x); maxY = max(maxY, p.y)
    }
    public func contains(_ p: Vec2) -> Bool { p.x >= minX && p.x <= maxX && p.y >= minY && p.y <= maxY }
    public func intersects(_ o: Rect) -> Bool { !(o.minX > maxX || o.maxX < minX || o.minY > maxY || o.maxY < minY) }
    public func insetBy(_ d: Double) -> Rect { Rect(minX: minX + d, minY: minY + d, maxX: maxX - d, maxY: maxY - d) }
}

public enum Geo {
    /// Distance from p to segment ab.
    public static func distance(_ p: Vec2, segmentFrom a: Vec2, to b: Vec2) -> Double {
        let ab = b - a
        let l2 = ab.lengthSquared
        if l2 == 0 { return p.distance(to: a) }
        let t = max(0, min(1, (p - a).dot(ab) / l2))
        return p.distance(to: a + ab * t)
    }

    /// Projection parameter t of p onto ab (unclamped).
    public static func projection(_ p: Vec2, a: Vec2, b: Vec2) -> Double {
        let ab = b - a
        let l2 = ab.lengthSquared
        return l2 == 0 ? 0 : (p - a).dot(ab) / l2
    }

    /// Positive when p is on the right of a->b (Doom's "front" side).
    @inline(__always) public static func side(_ p: Vec2, a: Vec2, b: Vec2) -> Double {
        (b - a).cross(p - a) * -1
    }

    /// Intersection of segments, returning parameters (t on ab, u on cd) if they cross.
    public static func segmentIntersection(_ a: Vec2, _ b: Vec2, _ c: Vec2, _ d: Vec2) -> (t: Double, u: Double)? {
        let r = b - a, s = d - c
        let denom = r.cross(s)
        if abs(denom) < 1e-12 { return nil }
        let t = (c - a).cross(s) / denom
        let u = (c - a).cross(r) / denom
        guard t >= 0, t <= 1, u >= 0, u <= 1 else { return nil }
        return (t, u)
    }

    public static func polygonArea(_ pts: [Vec2]) -> Double {
        guard pts.count >= 3 else { return 0 }
        var a = 0.0
        for i in 0..<pts.count {
            let p = pts[i], q = pts[(i + 1) % pts.count]
            a += p.x * q.y - q.x * p.y
        }
        return a / 2
    }

    public static func pointInPolygon(_ p: Vec2, _ poly: [Vec2]) -> Bool {
        var inside = false
        var j = poly.count - 1
        for i in 0..<poly.count {
            let a = poly[i], b = poly[j]
            if (a.y > p.y) != (b.y > p.y) {
                let x = a.x + (p.y - a.y) * (b.x - a.x) / (b.y - a.y)
                if p.x < x { inside.toggle() }
            }
            j = i
        }
        return inside
    }

    /// Doom angle in degrees (0 = east, counter-clockwise).
    public static func angleDegrees(from a: Vec2, to b: Vec2) -> Double {
        var d = atan2(b.y - a.y, b.x - a.x) * 180 / .pi
        if d < 0 { d += 360 }
        return d
    }
}

// MARK: - Spatial queries on maps

extension MapData {
    public func nearestVertex(to p: Vec2, within radius: Double) -> Int? {
        var best: Int?
        var bestD = radius
        for (i, v) in vertices.enumerated() {
            let d = v.point.distance(to: p)
            if d <= bestD { bestD = d; best = i }
        }
        return best
    }

    public func nearestLinedef(to p: Vec2, within radius: Double) -> Int? {
        var best: Int?
        var bestD = radius
        for i in linedefs.indices {
            let d = Geo.distance(p, segmentFrom: start(of: i), to: end(of: i))
            if d <= bestD { bestD = d; best = i }
        }
        return best
    }

    public func nearestThing(to p: Vec2, within radius: (Int) -> Double) -> Int? {
        var best: Int?
        var bestD = Double.infinity
        for (i, t) in things.enumerated() {
            let r = radius(t.type)
            let d = max(abs(t.x - p.x), abs(t.y - p.y))
            if d <= r && d < bestD { bestD = d; best = i }
        }
        return best
    }

    /// Sector containing point p, using the closest linedef hit by a horizontal ray (robust to unclosed maps).
    public func sector(at p: Vec2) -> Int? {
        // Find the nearest linedef crossed by a ray going +X; side determines sector.
        var bestX = Double.infinity
        var bestSector: Int?
        for i in linedefs.indices {
            let a = start(of: i), b = end(of: i)
            if (a.y > p.y) == (b.y > p.y) { continue }
            let x = a.x + (p.y - a.y) * (b.x - a.x) / (b.y - a.y)
            if x < p.x || x >= bestX { continue }
            bestX = x
            // Ray going +X: p is on the right of the line when line goes downward (a.y > b.y)... use side test.
            let s = Geo.side(p, a: a, b: b)
            bestSector = s > 0 ? frontSector(of: i) : backSector(of: i)
        }
        return bestSector
    }

    /// Linedefs referencing sector s on either side.
    public func linedefs(ofSector s: Int) -> [Int] {
        linedefs.indices.filter { frontSector(of: $0) == s || backSector(of: $0) == s }
    }

    /// Closed boundary loops of a sector, each as a list of points, oriented by Doom convention.
    public func sectorLoops(_ s: Int) -> [[Vec2]] {
        // Directed edges with the sector on their right.
        var edges: [(Int, Int)] = []
        for i in linedefs.indices {
            let l = linedefs[i]
            if frontSector(of: i) == s { edges.append((l.v1, l.v2)) }
            if backSector(of: i) == s { edges.append((l.v2, l.v1)) }
        }
        var outgoing: [Int: [Int]] = [:]
        for (ei, e) in edges.enumerated() { outgoing[e.0, default: []].append(ei) }
        var used = Set<Int>()
        var loops: [[Vec2]] = []
        for start in edges.indices where !used.contains(start) {
            var loop: [Vec2] = []
            var cur = start
            var guardCount = 0
            while !used.contains(cur) && guardCount < edges.count + 1 {
                used.insert(cur)
                loop.append(vertices[edges[cur].0].point)
                let nextV = edges[cur].1
                guard let cands = outgoing[nextV]?.filter({ !used.contains($0) }), let n = cands.first else { break }
                cur = n
                guardCount += 1
            }
            if loop.count >= 3 { loops.append(loop) }
        }
        return loops
    }

    public func sectorBounds(_ s: Int) -> Rect {
        var r = Rect.empty
        for l in linedefs(ofSector: s) { r.include(start(of: l)); r.include(end(of: l)) }
        return r
    }
}
