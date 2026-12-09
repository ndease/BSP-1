import Foundation

extension MapData {

    /// Gives each disconnected piece of a sector its own sector.
    ///
    /// A sector's area is split into faces by tracing its boundary. Faces join into one piece
    /// when a line has the sector on both sides (unless that line is in `cuts`, which acts as a
    /// new wall, like a line drawn across a room), and holes join the face that surrounds them.
    /// The largest piece keeps the sector; every other piece gets a copy of it (heights, flats,
    /// light, special and tag), so a room cut in two by a pasted wall becomes two rooms.
    ///
    /// Returns the indices of the new sectors.
    @discardableResult
    public mutating func splitDisconnectedSectors(_ candidates: Set<Int>, cuts: Set<Int> = [], defaults: EditDefaults = EditDefaults()) -> [Int] {
        let candidates = candidates.filter { $0 >= 0 && $0 < sectors.count }
        guard !candidates.isEmpty else { return [] }
        let tracer = FaceTracer(map: self)

        struct SideRef: Hashable { var line: Int; var front: Bool }
        var created: [Int] = []

        for s in candidates.sorted() {
            // Directed edges with s on their right, and the line side each stands for.
            var sideOf: [DirectedEdge: SideRef] = [:]
            for l in linedefs.indices {
                let ld = linedefs[l]
                guard ld.v1 != ld.v2 else { continue }
                if frontSector(of: l) == s { sideOf[DirectedEdge(ld.v1, ld.v2)] = SideRef(line: l, front: true) }
                if backSector(of: l) == s { sideOf[DirectedEdge(ld.v2, ld.v1)] = SideRef(line: l, front: false) }
            }
            guard sideOf.count > 2 else { continue }

            // Trace the faces those edges bound.
            struct Face { var poly: [Vec2]; var area: Double; var sides: [SideRef] }
            var faces: [Face] = []
            var faceOf: [DirectedEdge: Int] = [:]
            for e in sideOf.keys.sorted(by: { ($0.a, $0.b) < ($1.a, $1.b) }) where faceOf[e] == nil {
                guard let loop = tracer.traceRight(from: e.a, to: e.b) else { continue }
                let id = faces.count
                var sides: [SideRef] = []
                for (u, v) in loop {
                    let d = DirectedEdge(u, v)
                    if let side = sideOf[d], faceOf[d] == nil { faceOf[d] = id; sides.append(side) }
                }
                let poly = loop.map { vertices[$0.0].point }
                faces.append(Face(poly: poly, area: Geo.polygonArea(poly), sides: sides))
            }
            guard faces.count > 1 else { continue }

            var parent = Array(faces.indices)
            func find(_ i: Int) -> Int { var i = i; while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }; return i }
            func union(_ a: Int, _ b: Int) { let ra = find(a), rb = find(b); if ra != rb { parent[ra] = rb } }

            // Lines with s on both sides keep the faces together, unless they are new cuts.
            for l in linedefs.indices where !cuts.contains(l) && frontSector(of: l) == s && backSector(of: l) == s {
                let ld = linedefs[l]
                if let a = faceOf[DirectedEdge(ld.v1, ld.v2)], let b = faceOf[DirectedEdge(ld.v2, ld.v1)] { union(a, b) }
            }
            // Holes (positive area: the loop runs around an island) join the smallest face around them.
            let interiors = faces.indices.filter { faces[$0].area < 0 }
            for h in faces.indices where faces[h].area > 0 {
                let probe = faces[h].poly.reduce(Vec2.zero, +) / Double(faces[h].poly.count)
                let pts = [faces[h].poly[0], probe]
                let around = interiors.filter { i in pts.contains { Geo.pointInPolygon($0, faces[i].poly) } }
                if let outer = around.min(by: { abs(faces[$0].area) < abs(faces[$1].area) }) { union(h, outer) }
            }

            var pieces: [Int: [Int]] = [:]
            for i in faces.indices { pieces[find(i), default: []].append(i) }
            // A piece is a real region only if it has an interior face; strays (open sectors) are left alone.
            let regions = pieces.values.filter { $0.contains { faces[$0].area < 0 } }
            guard regions.count > 1 else { continue }
            func size(_ r: [Int]) -> Double { r.reduce(0) { $0 - faces[$1].area } }
            let keeper = regions.max { size($0) < size($1) }!
            for region in regions where region != keeper {
                sectors.append(sectors[s])
                let n = sectors.count - 1
                created.append(n)
                for f in region { for side in faces[f].sides { assignSide(of: side.line, front: side.front, to: n, defaults: defaults) } }
            }
        }
        if !created.isEmpty { removeUnusedSidedefs(); compiled = nil }
        return created
    }
}
