import Foundation

/// Converts sector boundaries into triangles for floor/ceiling rendering.
///
/// Uses `MapData.sectorLoops`, classifies loops as outer boundaries (clockwise, sector on the right)
/// or holes (counter-clockwise), bridges holes into their containing outer loop and ear-clips the
/// result. Output triangles are counter-clockwise (standard math orientation, y up).
/// Designed to never crash or hang on broken geometry: degenerate loops are skipped and ear
/// clipping falls back to forced clipping when no valid ear exists.
public enum Triangulator {

    public static func triangulate(sector: Int, in map: MapData) -> [Vec2] {
        let loops = map.sectorLoops(sector).map(cleanLoop).flatMap(splitAtRepeats).filter { $0.count >= 3 }
        return triangulate(loops: loops)
    }

    /// Splits self-touching loops (a vertex visited twice) into simple cycles, so a pinched
    /// outer+hole loop becomes a separate outer and hole.
    static func splitAtRepeats(_ loop: [Vec2]) -> [[Vec2]] {
        var out: [[Vec2]] = []
        var path: [Vec2] = []
        var pos: [Vec2: Int] = [:]
        for p in loop {
            if let i = pos[p] {
                let cycle = Array(path[i...])
                if cycle.count >= 3 { out.append(cycle) }
                for q in path[(i + 1)...] { pos[q] = nil }
                path.removeSubrange((i + 1)...)
            } else {
                pos[p] = path.count
                path.append(p)
            }
        }
        if path.count >= 3 { out.append(path) }
        return out
    }

    /// Triangulates loops given in sectorLoops orientation (outer = CW, holes = CCW).
    public static func triangulate(loops input: [[Vec2]]) -> [Vec2] {
        var outers: [[Vec2]] = []
        var holes: [[Vec2]] = []
        for loop in input {
            let a = Geo.polygonArea(loop)
            if abs(a) < 0.5 { continue }
            if a < 0 { outers.append(Array(loop.reversed())) }   // now CCW
            else { holes.append(Array(loop.reversed())) }         // now CW
        }
        if outers.isEmpty {
            // Mis-oriented sector (e.g. flipped sidedefs): treat every loop as an outer boundary.
            outers = holes.map { Array($0.reversed()) }
            holes = []
        }

        // Assign each hole to the smallest outer that contains most of its vertices.
        var assigned: [[[Vec2]]] = Array(repeating: [], count: outers.count)
        let outerAreas = outers.map { abs(Geo.polygonArea($0)) }
        let outerBounds = outers.map { loop -> Rect in var r = Rect.empty; loop.forEach { r.include($0) }; return r }
        for hole in holes {
            var best: Int?
            var bestVotes = 0
            for (oi, outer) in outers.enumerated() {
                var votes = 0
                for p in hole where outerBounds[oi].contains(p) && Geo.pointInPolygon(p, outer) { votes += 1 }
                if votes > bestVotes || (votes == bestVotes && votes > 0 && best != nil && outerAreas[oi] < outerAreas[best!]) {
                    bestVotes = votes; best = oi
                }
            }
            if let best { assigned[best].append(hole) }
        }

        var tris: [Vec2] = []
        for (oi, outer) in outers.enumerated() {
            let poly = bridgeHoles(outer: outer, holes: assigned[oi])
            tris.append(contentsOf: earClip(poly))
        }
        return tris
    }

    /// Removes consecutive duplicates and closing duplicate.
    static func cleanLoop(_ loop: [Vec2]) -> [Vec2] {
        var out: [Vec2] = []
        for p in loop where out.last != p { out.append(p) }
        while out.count > 1 && out.first == out.last { out.removeLast() }
        return out
    }

    // MARK: - Hole bridging

    static func bridgeHoles(outer: [Vec2], holes: [[Vec2]]) -> [Vec2] {
        var poly = outer
        // Process holes by rightmost vertex, descending, as in classic hole elimination.
        let sorted = holes.sorted { ($0.map(\.x).max() ?? 0) > ($1.map(\.x).max() ?? 0) }
        var remaining = sorted
        while !remaining.isEmpty {
            let hole = remaining.removeFirst()
            guard let mi = hole.indices.max(by: { hole[$0].x < hole[$1].x || (hole[$0].x == hole[$1].x && hole[$0].y > hole[$1].y) }) else { continue }
            let m = hole[mi]
            // Candidate outer vertices by distance.
            let candidates = poly.indices.sorted { poly[$0].distance(to: m) < poly[$1].distance(to: m) }
            var chosen: Int?
            var checks = 0
            for pi in candidates {
                checks += 1
                if checks > 400 { break }
                let p = poly[pi]
                if p == m { chosen = pi; break }
                if !segmentClear(m, p, poly: poly, holes: [hole] + remaining) { continue }
                // Bridge must leave p into the polygon interior.
                if !insideCone(poly: poly, at: pi, toward: m) { continue }
                chosen = pi; break
            }
            let pi = chosen ?? candidates.first ?? 0
            var merged: [Vec2] = []
            merged.reserveCapacity(poly.count + hole.count + 2)
            merged.append(contentsOf: poly[0...pi])
            for k in 0...hole.count { merged.append(hole[(mi + k) % hole.count]) } // ends back at m
            merged.append(poly[pi])
            if pi + 1 < poly.count { merged.append(contentsOf: poly[(pi + 1)...]) }
            poly = merged
        }
        return poly
    }

    /// True when segment a-b doesn't properly cross any edge of the polygon or holes.
    static func segmentClear(_ a: Vec2, _ b: Vec2, poly: [Vec2], holes: [[Vec2]]) -> Bool {
        func check(_ loop: [Vec2]) -> Bool {
            let n = loop.count
            for i in 0..<n {
                let c = loop[i], d = loop[(i + 1) % n]
                if c == a || c == b || d == a || d == b { continue }
                if properIntersect(a, b, c, d) { return false }
            }
            return true
        }
        if !check(poly) { return false }
        for h in holes where !check(h) { return false }
        return true
    }

    static func properIntersect(_ a: Vec2, _ b: Vec2, _ c: Vec2, _ d: Vec2) -> Bool {
        let d1 = (b - a).cross(c - a), d2 = (b - a).cross(d - a)
        let d3 = (d - c).cross(a - c), d4 = (d - c).cross(b - c)
        if ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0)) { return true }
        // Collinear overlap through a vertex counts as blocking.
        if d1 == 0 && onSegment(a, b, c) { return true }
        if d2 == 0 && onSegment(a, b, d) { return true }
        return false
    }

    static func onSegment(_ a: Vec2, _ b: Vec2, _ p: Vec2) -> Bool {
        if p == a || p == b { return false }
        return min(a.x, b.x) <= p.x && p.x <= max(a.x, b.x) && min(a.y, b.y) <= p.y && p.y <= max(a.y, b.y)
    }

    /// Whether direction from poly[i] to target lies within the interior angle at i (CCW polygon).
    static func insideCone(poly: [Vec2], at i: Int, toward t: Vec2) -> Bool {
        let n = poly.count
        let prev = poly[(i - 1 + n) % n], cur = poly[i], next = poly[(i + 1) % n]
        let d = t - cur
        let e1 = next - cur, e0 = prev - cur
        if (cur - prev).cross(next - cur) >= 0 {
            // Convex vertex: target must be left of cur→next and right of cur→prev.
            return e1.cross(d) > 0 && d.cross(e0) > 0
        } else {
            // Reflex: anything not inside the exterior wedge.
            return !(e1.cross(d) <= 0 && d.cross(e0) <= 0)
        }
    }

    // MARK: - Ear clipping

    static func earClip(_ poly: [Vec2]) -> [Vec2] {
        var idx = Array(poly.indices)
        var out: [Vec2] = []
        out.reserveCapacity(max(0, poly.count - 2) * 3)
        var cursor = 0
        var failures = 0
        var iterations = 0
        let maxIterations = poly.count * poly.count + 100
        while idx.count > 3 && iterations < maxIterations {
            iterations += 1
            let n = idx.count
            let i = cursor % n
            let ia = idx[(i - 1 + n) % n], ib = idx[i], ic = idx[(i + 1) % n]
            let a = poly[ia], b = poly[ib], c = poly[ic]
            let cr = (b - a).cross(c - b)
            if a == b || b == c || abs(cr) < 1e-9 && (b - a).dot(c - b) >= 0 {
                // Degenerate/collinear vertex: drop without emitting a triangle.
                idx.remove(at: i); failures = 0
                continue
            }
            if cr > 0 && isEar(poly: poly, idx: idx, a: a, b: b, c: c, skip: (ia, ib, ic)) {
                out.append(a); out.append(b); out.append(c)
                idx.remove(at: i); failures = 0
                cursor = max(0, i - 1)
                continue
            }
            cursor = i + 1
            failures += 1
            if failures > n {
                // No valid ear: force-clip the most convex vertex to guarantee progress.
                var bestI = 0
                var bestCr = -Double.infinity
                for k in 0..<n {
                    let pa = poly[idx[(k - 1 + n) % n]], pb = poly[idx[k]], pc = poly[idx[(k + 1) % n]]
                    let v = (pb - pa).cross(pc - pb)
                    if v > bestCr { bestCr = v; bestI = k }
                }
                if bestCr > 0 {
                    out.append(poly[idx[(bestI - 1 + n) % n]]); out.append(poly[idx[bestI]]); out.append(poly[idx[(bestI + 1) % n]])
                }
                idx.remove(at: bestI)
                failures = 0
            }
        }
        if idx.count == 3 {
            let a = poly[idx[0]], b = poly[idx[1]], c = poly[idx[2]]
            if (b - a).cross(c - b) > 0 { out.append(a); out.append(b); out.append(c) }
        }
        return out
    }

    static func isEar(poly: [Vec2], idx: [Int], a: Vec2, b: Vec2, c: Vec2, skip: (Int, Int, Int)) -> Bool {
        let minX = min(a.x, b.x, c.x), maxX = max(a.x, b.x, c.x)
        let minY = min(a.y, b.y, c.y), maxY = max(a.y, b.y, c.y)
        for j in idx {
            if j == skip.0 || j == skip.1 || j == skip.2 { continue }
            let p = poly[j]
            if p.x < minX || p.x > maxX || p.y < minY || p.y > maxY { continue }
            if p == a || p == b || p == c { continue }
            let d1 = (b - a).cross(p - a), d2 = (c - b).cross(p - b), d3 = (a - c).cross(p - c)
            if d1 >= 0 && d2 >= 0 && d3 >= 0 { return false }
        }
        return true
    }

    /// Sum of triangle areas (for diagnostics).
    public static func area(of tris: [Vec2]) -> Double {
        var s = 0.0
        var i = 0
        while i + 2 < tris.count {
            s += abs((tris[i + 1] - tris[i]).cross(tris[i + 2] - tris[i])) / 2
            i += 3
        }
        return s
    }
}
