import Foundation

/// Default textures used when the editor has to fabricate sidedefs or sectors.
public struct EditDefaults: Hashable, Sendable {
    public var wall = "STARTAN3"
    public var upper = "STARTAN3"
    public var lower = "STARTAN3"
    public var floor = "FLOOR4_8"
    public var ceiling = "CEIL3_5"
    public var floorHeight = 0
    public var ceilingHeight = 128
    public var light = 160
    public init() {}
}

extension MapData {

    // MARK: - Player start

    /// Moves player 1's start to `p`, facing `angle` degrees (adds a start if there is none).
    /// Things don't affect the nodes, so compiled nodes stay valid.
    public mutating func movePlayerStart(to p: Vec2, angle: Double) {
        let a = ((Int(angle.rounded()) % 360) + 360) % 360
        if let i = things.firstIndex(where: { $0.type == 1 }) {
            things[i].x = p.x.rounded(); things[i].y = p.y.rounded(); things[i].angle = a
        } else {
            things.append(Thing(x: p.x.rounded(), y: p.y.rounded(), angle: a, type: 1))
        }
    }

    // MARK: - Basic insertion

    /// Returns an existing vertex at exactly p, or creates one.
    @discardableResult
    public mutating func vertex(at p: Vec2) -> Int {
        if let i = vertices.firstIndex(where: { $0.x == p.x && $0.y == p.y }) { return i }
        vertices.append(Vertex(x: p.x, y: p.y))
        compiled = nil
        return vertices.count - 1
    }

    public func linedef(between a: Int, _ b: Int) -> Int? {
        linedefs.firstIndex { ($0.v1 == a && $0.v2 == b) || ($0.v1 == b && $0.v2 == a) }
    }

    /// Splits linedef l at point p, returning the new vertex. The new line copies the original.
    @discardableResult
    public mutating func splitLinedef(_ l: Int, at p: Vec2) -> Int {
        let nv = vertex(at: p)
        let old = linedefs[l]
        if nv == old.v1 || nv == old.v2 { return nv }
        var second = old
        second.v1 = nv
        // Duplicate sidedefs so offsets/texture edits stay independent.
        if let f = old.front {
            var s = sidedefs[f]
            s.xOffset += Int((p - vertices[old.v1].point).length.rounded())
            sidedefs.append(s); second.front = sidedefs.count - 1
        }
        if let b = old.back {
            sidedefs.append(sidedefs[b]); second.back = sidedefs.count - 1
            // Back side runs v2→v1, so the *first* half gets the shifted offset.
            sidedefs[b].xOffset += Int((vertices[old.v2].point - p).length.rounded())
        }
        linedefs[l].v2 = nv
        linedefs.append(second)
        compiled = nil
        return nv
    }

    // MARK: - Transforms

    public mutating func move(vertices set: Set<Int>, by d: Vec2) {
        for i in set where i < vertices.count {
            vertices[i].x += d.x; vertices[i].y += d.y
        }
        if !set.isEmpty { compiled = nil }
    }

    public mutating func move(things set: Set<Int>, by d: Vec2) {
        for i in set where i < things.count {
            things[i].x += d.x; things[i].y += d.y
        }
    }

    public func vertices(ofLinedefs set: Set<Int>) -> Set<Int> {
        var r = Set<Int>()
        for l in set where l < linedefs.count { r.insert(linedefs[l].v1); r.insert(linedefs[l].v2) }
        return r
    }

    public func vertices(ofSectors set: Set<Int>) -> Set<Int> {
        var r = Set<Int>()
        for (i, l) in linedefs.enumerated() {
            if let f = frontSector(of: i), set.contains(f) { r.insert(l.v1); r.insert(l.v2) }
            if let b = backSector(of: i), set.contains(b) { r.insert(l.v1); r.insert(l.v2) }
        }
        return r
    }

    /// Swaps direction and sides of linedefs.
    public mutating func flip(linedefs set: Set<Int>) {
        for l in set where l < linedefs.count {
            linedefs[l].swapVertices()
            let f = linedefs[l].front
            linedefs[l].front = linedefs[l].back
            linedefs[l].back = f
            normalizeSides(of: l)
        }
        compiled = nil
    }

    /// Ensures a one-sided line has its side on the front, and fixes flags/textures.
    public mutating func normalizeSides(of l: Int, defaults: EditDefaults = EditDefaults()) {
        if linedefs[l].front == nil, linedefs[l].back != nil {
            linedefs[l].swapVertices()
            linedefs[l].front = linedefs[l].back
            linedefs[l].back = nil
        }
        let two = linedefs[l].front != nil && linedefs[l].back != nil
        if two {
            if !linedefs[l].flags.contains(.twoSided) {
                // A wall that just became a passage: its solid middle texture would block the view.
                for s in [linedefs[l].front!, linedefs[l].back!] { sidedefs[s].middle = "-" }
            }
            linedefs[l].flags.insert(.twoSided)
            linedefs[l].flags.remove(.impassable)
            for s in [linedefs[l].front!, linedefs[l].back!] {
                if sidedefs[s].upper == "-" { sidedefs[s].upper = defaults.upper }
                if sidedefs[s].lower == "-" { sidedefs[s].lower = defaults.lower }
            }
        } else if let f = linedefs[l].front {
            linedefs[l].flags.remove(.twoSided)
            linedefs[l].flags.insert(.impassable)
            if sidedefs[f].middle == "-" { sidedefs[f].middle = defaults.wall }
        }
    }

    // MARK: - Deletion

    public mutating func delete(things set: Set<Int>) {
        things = things.enumerated().filter { !set.contains($0.offset) }.map(\.element)
    }

    public mutating func delete(linedefs set: Set<Int>) {
        guard !set.isEmpty else { return }
        linedefs = linedefs.enumerated().filter { !set.contains($0.offset) }.map(\.element)
        compiled = nil
        removeUnusedSidedefs()
        removeUnusedVertices()
    }

    public mutating func delete(vertices set: Set<Int>) {
        guard !set.isEmpty else { return }
        let lines = Set(linedefs.indices.filter { set.contains(linedefs[$0].v1) || set.contains(linedefs[$0].v2) })
        linedefs = linedefs.enumerated().filter { !lines.contains($0.offset) }.map(\.element)
        removeVertices(set)
        removeUnusedSidedefs()
        removeUnusedVertices()
        compiled = nil
    }

    public mutating func delete(sectors set: Set<Int>) {
        guard !set.isEmpty else { return }
        var dead = Set<Int>()
        for i in linedefs.indices {
            let fs = frontSector(of: i), bs = backSector(of: i)
            let fIn = fs.map(set.contains) ?? true
            let bIn = bs.map(set.contains) ?? true
            if fIn && bIn { dead.insert(i); continue }
            if let fs, set.contains(fs) { linedefs[i].front = nil }
            if let bs, set.contains(bs) { linedefs[i].back = nil }
            normalizeSides(of: i)
        }
        linedefs = linedefs.enumerated().filter { !dead.contains($0.offset) }.map(\.element)
        removeUnusedSidedefs()
        removeUnusedVertices()
        removeSectors(set)
        compiled = nil
    }

    /// Removes the given sector indices and remaps sidedef references.
    mutating func removeSectors(_ set: Set<Int>) {
        var remap = [Int](repeating: -1, count: sectors.count)
        var n = 0
        for i in sectors.indices where !set.contains(i) { remap[i] = n; n += 1 }
        sectors = sectors.enumerated().filter { !set.contains($0.offset) }.map(\.element)
        var deadSides = Set<Int>()
        for i in sidedefs.indices {
            let s = sidedefs[i].sector
            if s >= 0 && s < remap.count && remap[s] >= 0 { sidedefs[i].sector = remap[s] } else { deadSides.insert(i) }
        }
        if !deadSides.isEmpty {
            for l in linedefs.indices {
                if let f = linedefs[l].front, deadSides.contains(f) { linedefs[l].front = nil }
                if let b = linedefs[l].back, deadSides.contains(b) { linedefs[l].back = nil }
            }
            removeUnusedSidedefs()
        }
    }

    mutating func removeVertices(_ set: Set<Int>) {
        var remap = [Int](repeating: -1, count: vertices.count)
        var n = 0
        for i in vertices.indices where !set.contains(i) { remap[i] = n; n += 1 }
        vertices = vertices.enumerated().filter { !set.contains($0.offset) }.map(\.element)
        for i in linedefs.indices {
            linedefs[i].v1 = remap[linedefs[i].v1]
            linedefs[i].v2 = remap[linedefs[i].v2]
        }
    }

    public mutating func removeUnusedVertices() {
        var used = Set<Int>()
        for l in linedefs { used.insert(l.v1); used.insert(l.v2) }
        let unused = Set(vertices.indices).subtracting(used)
        if !unused.isEmpty { removeVertices(unused) }
    }

    public mutating func removeUnusedSidedefs() {
        var used = Set<Int>()
        for l in linedefs { if let f = l.front { used.insert(f) }; if let b = l.back { used.insert(b) } }
        if used.count == sidedefs.count { return }
        var remap = [Int](repeating: -1, count: sidedefs.count)
        var kept: [Sidedef] = []
        for i in sidedefs.indices where used.contains(i) { remap[i] = kept.count; kept.append(sidedefs[i]) }
        sidedefs = kept
        for i in linedefs.indices {
            if let f = linedefs[i].front { linedefs[i].front = remap[f] }
            if let b = linedefs[i].back { linedefs[i].back = remap[b] }
        }
    }

    public mutating func removeUnusedSectors() {
        let used = Set(sidedefs.map(\.sector))
        let unused = Set(sectors.indices).subtracting(used)
        if !unused.isEmpty { removeSectors(unused) }
    }

    // MARK: - Merging

    /// Merges vertices sharing identical coordinates (after drags). Returns true if anything merged.
    @discardableResult
    public mutating func mergeCoincidentVertices(involving set: Set<Int>) -> Bool {
        var target: [Int: Int] = [:]
        for i in set where i < vertices.count {
            let p = vertices[i]
            if let j = vertices.indices.first(where: { $0 != i && target[$0] == nil && vertices[$0].x == p.x && vertices[$0].y == p.y }) {
                target[i] = j
            }
        }
        guard !target.isEmpty else { return false }
        for l in linedefs.indices {
            if let t = target[linedefs[l].v1] { linedefs[l].v1 = t }
            if let t = target[linedefs[l].v2] { linedefs[l].v2 = t }
        }
        // Drop zero-length lines and merge overlapping duplicates.
        var dead = Set<Int>()
        var seen: [Set<Int>: Int] = [:]
        for l in linedefs.indices {
            let ld = linedefs[l]
            if ld.v1 == ld.v2 { dead.insert(l); continue }
            let key: Set<Int> = [ld.v1, ld.v2]
            if let other = seen[key] {
                // Combine the two one-sided lines into a single two-sided one.
                dead.insert(l)
                if linedefs[other].back == nil, let f = ld.front {
                    if linedefs[other].v1 == ld.v1 {
                        // Same direction: our front faces the same way; keep theirs.
                    } else {
                        linedefs[other].back = f
                    }
                    normalizeSides(of: other)
                }
            } else {
                seen[key] = l
            }
        }
        linedefs = linedefs.enumerated().filter { !dead.contains($0.offset) }.map(\.element)
        removeUnusedSidedefs()
        removeUnusedVertices()
        compiled = nil
        return true
    }

    // MARK: - Drawing

    /// Inserts a drawn path of points, splitting crossed lines and auto-creating sectors for any closed areas.
    /// Returns the indices of linedefs created by the drawing.
    @discardableResult
    public mutating func draw(path input: [Vec2], closed: Bool, defaults: EditDefaults = EditDefaults()) -> [Int] {
        var pts = input
        if closed, pts.count > 2, pts.first == pts.last { pts.removeLast() }
        guard pts.count >= 2 else { return [] }
        let original = self
        compiled = nil

        // 1. Place vertices, splitting existing linedefs where points fall on them.
        var vids: [Int] = []
        for p in pts {
            if let v = vertices.firstIndex(where: { $0.x == p.x && $0.y == p.y }) { vids.append(v); continue }
            if let l = linedefs.indices.first(where: { Geo.distance(p, segmentFrom: start(of: $0), to: end(of: $0)) < 0.5 }) {
                vids.append(splitLinedef(l, at: p))
            } else {
                vids.append(vertex(at: p))
            }
        }

        // 2. Create segments, splitting at intersections with existing geometry.
        let segCount = closed ? vids.count : vids.count - 1
        var newLines: [Int] = []
        for i in 0..<segCount {
            let a = vids[i], b = vids[(i + 1) % vids.count]
            if a == b { continue }
            var chain = [a]
            let pa = vertices[a].point, pb = vertices[b].point
            var hits: [(Double, Int)] = []
            let existing = linedefs.count
            for l in 0..<existing {
                let ld = linedefs[l]
                if ld.v1 == a || ld.v2 == a || ld.v1 == b || ld.v2 == b { continue }
                // Vertex lying on the new segment.
                for v in [ld.v1, ld.v2] {
                    let p = vertices[v].point
                    if Geo.distance(p, segmentFrom: pa, to: pb) < 0.5 {
                        hits.append((Geo.projection(p, a: pa, b: pb), v))
                    }
                }
                if let (t, u) = Geo.segmentIntersection(pa, pb, start(of: l), end(of: l)), t > 0.001, t < 0.999, u > 0.001, u < 0.999 {
                    let p = pa + (pb - pa) * t
                    let snapped = Vec2(p.x.rounded(), p.y.rounded())
                    hits.append((t, splitLinedef(l, at: snapped)))
                }
            }
            hits.sort { $0.0 < $1.0 }
            for h in hits where h.1 != chain.last && h.1 != b { chain.append(h.1) }
            chain.append(b)
            for j in 0..<(chain.count - 1) {
                let u = chain[j], v = chain[j + 1]
                if u == v { continue }
                if let existingLine = linedef(between: u, v) {
                    newLines.append(existingLine)
                } else {
                    linedefs.append(Linedef(v1: u, v2: v))
                    newLines.append(linedefs.count - 1)
                }
            }
        }

        // 3. Auto-sector: classify faces adjacent to drawn lines.
        let graph = FaceTracer(map: self)
        struct Face { var edges: [(Int, Int)]; var area: Double; var oldSector: Int? }
        var faces: [Face] = []
        var seenEdges = Set<DirectedEdge>()
        for l in newLines {
            let ld = linedefs[l]
            for (u, v) in [(ld.v1, ld.v2), (ld.v2, ld.v1)] {
                let key = DirectedEdge(u, v)
                if seenEdges.contains(key) { continue }
                guard let loop = graph.traceRight(from: u, to: v) else { continue }
                for e in loop { seenEdges.insert(DirectedEdge(e.0, e.1)) }
                let poly = loop.map { vertices[$0.0].point }
                let area = Geo.polygonArea(poly)
                // Sample point just to the right of the edge midpoint.
                let a = vertices[u].point, b = vertices[v].point
                let mid = (a + b) / 2
                let n = Vec2((b - a).y, -(b - a).x).normalized
                let sample = mid + n * 0.75
                faces.append(Face(edges: loop, area: area, oldSector: original.sector(at: sample)))
            }
        }

        // Decide which face keeps the old sector.
        var faceSector: [Int?] = Array(repeating: nil, count: faces.count)
        var byOld: [Int: [Int]] = [:]
        for (i, f) in faces.enumerated() {
            if let s = f.oldSector { byOld[s, default: []].append(i) }
        }
        var keepers = Set<Int>()
        for (_, list) in byOld {
            if let hole = list.first(where: { faces[$0].area > 0 }) {
                keepers.insert(hole)
            } else if let biggest = list.max(by: { abs(faces[$0].area) < abs(faces[$1].area) }) {
                // The largest piece keeps its identity (also when a room is merely touched by new lines).
                keepers.insert(biggest)
            }
        }
        for (i, f) in faces.enumerated() {
            if f.area > 0 {
                faceSector[i] = f.oldSector // unbounded side or hole: keep whatever was there (may be void)
            } else if keepers.contains(i) {
                faceSector[i] = f.oldSector
            } else {
                var sec = f.oldSector.map { original.sectors[$0] } ?? Sector(
                    floorHeight: defaults.floorHeight, ceilingHeight: defaults.ceilingHeight,
                    floorTexture: defaults.floor, ceilingTexture: defaults.ceiling, light: defaults.light)
                sec.tag = 0; sec.special = 0
                sectors.append(sec)
                faceSector[i] = sectors.count - 1
            }
        }

        let newLineSet = Set(newLines)
        var reassigned = Set<Int>()
        for (i, f) in faces.enumerated() {
            let target = faceSector[i]
            for (u, v) in f.edges {
                guard let l = linedef(between: u, v) else { continue }
                let isFront = linedefs[l].v1 == u
                let current = isFront ? frontSector(of: l) : backSector(of: l)
                if current == target { continue }
                // Only touch existing lines when a brand-new sector claims them.
                if !newLineSet.contains(l) && (target == nil || target! < original.sectors.count) { continue }
                assignSide(of: l, front: isFront, to: target, defaults: defaults)
                reassigned.insert(l)
            }
        }
        // Drawn lines, plus existing walls a new sector now backs onto: a room drawn off a wall
        // opens that stretch into a passage (2S, no middle texture, passable).
        for l in newLineSet.union(reassigned) where l < linedefs.count { normalizeSides(of: l, defaults: defaults) }
        // Lines that were split may need their flags refreshed too.
        for l in linedefs.indices where linedefs[l].front == nil && linedefs[l].back != nil { normalizeSides(of: l, defaults: defaults) }
        removeUnusedSidedefs()
        return newLines.filter { $0 < linedefs.count }
    }

    mutating func assignSide(of l: Int, front: Bool, to sector: Int?, defaults: EditDefaults) {
        let existing = front ? linedefs[l].front : linedefs[l].back
        guard let sector else {
            if front { linedefs[l].front = nil } else { linedefs[l].back = nil }
            return
        }
        if let s = existing {
            // Sidedefs may be shared; clone before reassigning.
            var copy = sidedefs[s]
            copy.sector = sector
            sidedefs.append(copy)
        } else {
            sidedefs.append(Sidedef(upper: "-", lower: "-", middle: "-", sector: sector))
        }
        if front { linedefs[l].front = sidedefs.count - 1 } else { linedefs[l].back = sidedefs.count - 1 }
    }
}

extension Linedef {
    mutating func swapVertices() { let t = v1; v1 = v2; v2 = t }
}

struct DirectedEdge: Hashable {
    let a: Int, b: Int
    init(_ a: Int, _ b: Int) { self.a = a; self.b = b }
}

/// Traces planar faces by always taking the rightmost turn.
struct FaceTracer {
    let map: MapData
    var adjacency: [Int: [Int]] = [:]

    init(map: MapData) {
        self.map = map
        for l in map.linedefs {
            if l.v1 == l.v2 { continue }
            adjacency[l.v1, default: []].append(l.v2)
            adjacency[l.v2, default: []].append(l.v1)
        }
    }

    /// Returns the loop of directed edges bounding the face to the right of u→v.
    func traceRight(from u0: Int, to v0: Int) -> [(Int, Int)]? {
        var loop: [(Int, Int)] = []
        var u = u0, v = v0
        let limit = map.linedefs.count * 2 + 4
        repeat {
            loop.append((u, v))
            if loop.count > limit { return nil }
            let pu = map.vertices[u].point, pv = map.vertices[v].point
            let dIn = pv - pu
            guard let nbrs = adjacency[v] else { return nil }
            var best: Int?
            var bestAngle = Double.infinity
            for w in nbrs {
                let dOut = map.vertices[w].point - pv
                var theta = atan2(dIn.cross(dOut), dIn.dot(dOut))
                if w == u { theta = .pi } // U-turn is the last resort
                if theta < bestAngle { bestAngle = theta; best = w }
            }
            guard let next = best else { return nil }
            u = v; v = next
        } while !(u == u0 && v == v0)
        return loop
    }
}
