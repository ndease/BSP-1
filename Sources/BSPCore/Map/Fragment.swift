import Foundation

/// A self-contained piece of map geometry: the unit of copy/paste and of prefabs.
///
/// Indices are local to the fragment. A sidedef whose `sector` is `MapFragment.openSector`
/// is an *open* side: it faced a sector that wasn't part of the copy, and on paste it is
/// attached to whatever sector surrounds it at the paste location. A missing side is void.
public struct MapFragment: Codable, Hashable, Sendable {
    public static let openSector = -1

    public var name: String
    public var vertices: [Vertex] = []
    public var linedefs: [Linedef] = []
    public var sidedefs: [Sidedef] = []
    public var sectors: [Sector] = []
    public var things: [Thing] = []
    /// Floor/ceiling of the sector the open sides faced when copied. On paste, sector heights
    /// shift by the difference to the new surroundings so a platform stays a platform.
    public var referenceFloor: Int?
    public var referenceCeiling: Int?

    public init(name: String) { self.name = name }

    public var isEmpty: Bool { linedefs.isEmpty && things.isEmpty }

    public var bounds: Rect {
        var r = Rect.empty
        for v in vertices { r.include(v.point) }
        for t in things { r.include(t.point) }
        return r
    }

    public var summary: String {
        var parts: [String] = []
        if !sectors.isEmpty { parts.append("\(sectors.count) sector\(sectors.count == 1 ? "" : "s")") }
        if !linedefs.isEmpty { parts.append("\(linedefs.count) line\(linedefs.count == 1 ? "" : "s")") }
        if !things.isEmpty { parts.append("\(things.count) thing\(things.count == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }

    // MARK: Transform

    /// Rotates 90° counter-clockwise around the bounds centre (snapped to whole units).
    public mutating func rotate90() {
        let c = bounds.center
        let cx = c.x.rounded(), cy = c.y.rounded()
        for i in vertices.indices {
            let dx = vertices[i].x - cx, dy = vertices[i].y - cy
            vertices[i].x = cx - dy; vertices[i].y = cy + dx
        }
        for i in things.indices {
            let dx = things[i].x - cx, dy = things[i].y - cy
            things[i].x = cx - dy; things[i].y = cy + dx
            things[i].angle = (things[i].angle + 90) % 360
        }
    }

    /// Mirrors left-to-right. Line directions are reversed so fronts keep facing the same space.
    public mutating func mirror() {
        let cx = bounds.center.x.rounded()
        for i in vertices.indices { vertices[i].x = 2 * cx - vertices[i].x }
        for i in things.indices {
            things[i].x = 2 * cx - things[i].x
            things[i].angle = ((180 - things[i].angle) % 360 + 360) % 360
        }
        for i in linedefs.indices { linedefs[i].swapVertices() }
    }
}

extension MapData {

    // MARK: - Copy

    /// Copies sectors (with every line touching them and the things inside them).
    public func fragment(sectors set: Set<Int>) -> MapFragment {
        let lines = Set(linedefs.indices.filter { l in
            [frontSector(of: l), backSector(of: l)].contains { $0.map(set.contains) ?? false }
        })
        let things = Set(self.things.indices.filter { sector(at: self.things[$0].point).map(set.contains) ?? false })
        return fragment(lines: lines, keepSectors: set, things: things)
    }

    /// Copies linedefs. Sectors fully enclosed by the copied lines come along; sides facing
    /// any other sector become open and re-attach to their surroundings on paste.
    public func fragment(linedefs set: Set<Int>) -> MapFragment {
        var referenced = Set<Int>()
        for l in set { for s in [frontSector(of: l), backSector(of: l)] { if let s { referenced.insert(s) } } }
        let enclosed = referenced.filter { Set(linedefs(ofSector: $0)).isSubset(of: set) }
        let things = Set(self.things.indices.filter { sector(at: self.things[$0].point).map(enclosed.contains) ?? false })
        return fragment(lines: set, keepSectors: enclosed, things: things)
    }

    /// Copies the lines whose both ends are selected.
    public func fragment(vertices set: Set<Int>) -> MapFragment {
        fragment(linedefs: Set(linedefs.indices.filter { set.contains(linedefs[$0].v1) && set.contains(linedefs[$0].v2) }))
    }

    public func fragment(things set: Set<Int>) -> MapFragment {
        var f = MapFragment(name: "Things")
        f.things = set.sorted().map { things[$0] }
        return f
    }

    func fragment(lines: Set<Int>, keepSectors: Set<Int>, things thingSet: Set<Int>) -> MapFragment {
        var f = MapFragment(name: "Selection")
        var vmap: [Int: Int] = [:], smap: [Int: Int] = [:]
        var openFaced: [Int: Int] = [:]   // outside sector → count, for reference heights

        func v(_ i: Int) -> Int {
            if let n = vmap[i] { return n }
            f.vertices.append(vertices[i]); vmap[i] = f.vertices.count - 1
            return f.vertices.count - 1
        }
        func sec(_ i: Int) -> Int {
            if let n = smap[i] { return n }
            f.sectors.append(sectors[i]); smap[i] = f.sectors.count - 1
            return f.sectors.count - 1
        }
        func side(_ sd: Int?) -> Int? {
            guard let sd, sd < sidedefs.count else { return nil }
            var copy = sidedefs[sd]
            if keepSectors.contains(copy.sector) {
                copy.sector = sec(copy.sector)
            } else {
                openFaced[copy.sector, default: 0] += 1
                copy.sector = MapFragment.openSector
            }
            f.sidedefs.append(copy)
            return f.sidedefs.count - 1
        }

        for l in lines.sorted() {
            var line = linedefs[l]
            line.v1 = v(line.v1); line.v2 = v(line.v2)
            line.front = side(line.front)
            line.back = side(line.back)
            f.linedefs.append(line)
        }
        // Sectors with no copied lines (rare) are skipped; things only come from kept sectors.
        f.things = thingSet.sorted().map { things[$0] }
        if let outside = openFaced.max(by: { $0.value < $1.value })?.key, outside < sectors.count {
            f.referenceFloor = sectors[outside].floorHeight
            f.referenceCeiling = sectors[outside].ceilingHeight
        }
        return f
    }

    // MARK: - Paste

    public struct PasteResult: Sendable {
        public var linedefs: [Int] = []
        public var sectors: [Int] = []
        public var things: [Int] = []
        /// Existing lines the paste merged into (shared walls).
        public var merged: Int = 0
        /// New sectors made for pieces of existing rooms that pasted walls cut off.
        public var splitSectors: [Int] = []
        public init() {}
    }

    /// Inserts a fragment moved by `offset`.
    ///
    /// With `merge` (the default) pasted lines are welded into the existing map: shared vertices
    /// merge, lines are split where they touch or cross existing walls, and a pasted wall lying
    /// on an existing wall becomes one line with the pasted room on one side and the existing
    /// room on the other. Open sides then join whatever sector surrounds them; open sides over
    /// empty space are removed, and lines left with no sides are dropped.
    @discardableResult
    public mutating func paste(_ f: MapFragment, offset: Vec2, defaults: EditDefaults = EditDefaults(), merge: Bool = true) -> PasteResult {
        let before = self
        compiled = nil
        var result = PasteResult()
        let v0 = vertices.count, sec0 = sectors.count, l0 = linedefs.count

        // Heights follow the room the fragment lands in.
        func probe(_ a: Vec2, _ b: Vec2, front: Bool) -> Int? {
            let d = b - a, len = max(d.length, 0.001)
            let n = Vec2(d.y / len, -d.x / len)          // points to the right (front) of a→b
            let step = min(2.0, len / 4)
            return before.sector(at: (a + b) * 0.5 + n * (front ? step : -step))
        }
        var surroundCount: [Int: Int] = [:]
        for line in f.linedefs {
            let a = f.vertices[line.v1].point + offset, b = f.vertices[line.v2].point + offset
            for (sd, front) in [(line.front, true), (line.back, false)] {
                guard let sd, f.sidedefs[sd].sector == MapFragment.openSector, let s = probe(a, b, front: front) else { continue }
                surroundCount[s, default: 0] += 1
            }
        }
        var floorShift = 0, ceilShift = 0
        if let surround = surroundCount.max(by: { $0.value < $1.value })?.key {
            if let rf = f.referenceFloor { floorShift = before.sectors[surround].floorHeight - rf }
            if let rc = f.referenceCeiling { ceilShift = before.sectors[surround].ceilingHeight - rc }
        }

        for v in f.vertices { vertices.append(Vertex(x: v.x + offset.x, y: v.y + offset.y)) }
        for s in f.sectors {
            var s = s
            s.floorHeight += floorShift; s.ceilingHeight += ceilShift
            sectors.append(s)
        }
        result.sectors = Array(sec0..<sectors.count)
        let sd0 = sidedefs.count
        for sd in f.sidedefs {
            var s = sd
            if s.sector != MapFragment.openSector { s.sector += sec0 }   // open sides stay -1 for now
            sidedefs.append(s)
        }
        for line in f.linedefs {
            var l = line
            l.v1 += v0; l.v2 += v0
            l.front = line.front.map { $0 + sd0 }
            l.back = line.back.map { $0 + sd0 }
            linedefs.append(l)
        }
        var pasted = Set(l0..<linedefs.count)
        var mergedInto = Set<Int>()
        let own = sec0..<sectors.count

        if merge { weld(&pasted, mergedInto: &mergedInto, ownSectors: own) }

        // Existing walls now covered by the paste: a side facing into the pasted footprint either
        // faces solid space (remove it) or one of the pasted rooms (re-point it there).
        if merge {
            let fb = f.bounds
            func inFootprint(_ p: Vec2) -> Bool { p.x > fb.minX + offset.x && p.x < fb.maxX + offset.x && p.y > fb.minY + offset.y && p.y < fb.maxY + offset.y }
            func fragmentSide(at p: Vec2) -> (hit: Bool, sector: Int?) {
                let q = p - offset
                var bestX = Double.infinity, best: (Bool, Int?) = (false, nil)
                for line in f.linedefs {
                    let a = f.vertices[line.v1].point, b = f.vertices[line.v2].point
                    if (a.y > q.y) == (b.y > q.y) { continue }
                    let x = a.x + (q.y - a.y) * (b.x - a.x) / (b.y - a.y)
                    if x < q.x || x >= bestX { continue }
                    bestX = x
                    let sd = Geo.side(q, a: a, b: b) > 0 ? line.front : line.back
                    best = (true, sd.map { f.sidedefs[$0].sector })
                }
                return best
            }
            for l in linedefs.indices where !pasted.contains(l) && !mergedInto.contains(l) {
                let a = start(of: l), b = end(of: l)
                let mid = (a + b) * 0.5
                guard inFootprint(mid) else { continue }
                let d = b - a, len = max(d.length, 0.001)
                let n = Vec2(d.y / len, -d.x / len)
                let step = min(2.0, len / 4)
                for front in [true, false] {
                    guard let sd = front ? linedefs[l].front : linedefs[l].back else { continue }
                    let (hit, sec) = fragmentSide(at: mid + n * (front ? step : -step))
                    guard hit else { continue }
                    if let sec, sec != MapFragment.openSector {
                        sidedefs.append(sidedefs[sd]); sidedefs[sidedefs.count - 1].sector = sec + sec0
                        if front { linedefs[l].front = sidedefs.count - 1 } else { linedefs[l].back = sidedefs.count - 1 }
                        mergedInto.insert(l)
                    } else if sec == nil {
                        if front { linedefs[l].front = nil } else { linedefs[l].back = nil }
                        mergedInto.insert(l)
                    }
                }
            }
        }

        // Resolve open sides line by line, now that lines are split where they cross walls.
        var dead = Set((l0..<linedefs.count).filter { linedefs[$0].front == nil && linedefs[$0].back == nil })
        for l in pasted.union(mergedInto) where !dead.contains(l) {
            for front in [true, false] {
                guard let sd = front ? linedefs[l].front : linedefs[l].back, sidedefs[sd].sector == MapFragment.openSector else { continue }
                if let s = probe(start(of: l), end(of: l), front: front) {
                    sidedefs[sd].sector = s
                } else if front { linedefs[l].front = nil } else { linedefs[l].back = nil }
            }
            if linedefs[l].front == nil && linedefs[l].back == nil { dead.insert(l) }
        }
        for l in pasted.union(mergedInto) where !dead.contains(l) { normalizeSides(of: l, defaults: defaults) }

        // Drop dead lines, keeping track of where pasted ones end up.
        var keep: [Linedef] = [], newPasted: [Int] = []
        for (i, l) in linedefs.enumerated() where !dead.contains(i) {
            if pasted.contains(i) || mergedInto.contains(i) { newPasted.append(keep.count) }
            keep.append(l)
        }
        linedefs = keep
        result.linedefs = newPasted
        result.merged = mergedInto.count
        removeUnusedSidedefs()
        removeUnusedVertices()

        // Existing rooms the pasted walls cut in two become separate rooms, as when drawing.
        if merge {
            var touched = Set<Int>()
            for l in result.linedefs {
                for s in [frontSector(of: l), backSector(of: l)] { if let s, s < sec0 { touched.insert(s) } }
            }
            result.splitSectors = splitDisconnectedSectors(touched, cuts: Set(result.linedefs), defaults: defaults)
        }

        let t0 = things.count
        for t in f.things { var t = t; t.x += offset.x; t.y += offset.y; things.append(t) }
        result.things = Array(t0..<things.count)
        return result
    }

    /// Splits pasted and existing lines where they touch or cross, then merges pasted lines that
    /// now coincide with existing ones. Removes merged pasted lines from `pasted`.
    mutating func weld(_ pasted: inout Set<Int>, mergedInto: inout Set<Int>, ownSectors own: Range<Int>) {
        let eps = 0.5
        func interior(_ p: Vec2, _ l: Int) -> Bool {
            let a = start(of: l), b = end(of: l)
            guard p.distance(to: a) > eps, p.distance(to: b) > eps else { return false }
            return Geo.distance(p, segmentFrom: a, to: b) < eps
        }
        func boxesMeet(_ p: Int, _ e: Int) -> Bool {
            let a = start(of: p), b = end(of: p), c = start(of: e), d = end(of: e)
            return !(max(a.x, b.x) < min(c.x, d.x) - eps || min(a.x, b.x) > max(c.x, d.x) + eps ||
                     max(a.y, b.y) < min(c.y, d.y) - eps || min(a.y, b.y) > max(c.y, d.y) + eps)
        }
        func split(_ l: Int, at p: Vec2) {
            let before = linedefs.count
            splitLinedef(l, at: p)
            if linedefs.count > before, pasted.contains(l) { pasted.insert(linedefs.count - 1) }
        }

        // 1. Split wherever an end of one line touches the middle of another, or two lines cross.
        var guardCount = 0
        scan: while guardCount < 20_000 {
            guardCount += 1
            for p in pasted.sorted() {
                for e in linedefs.indices where !pasted.contains(e) && boxesMeet(p, e) {
                    let a = start(of: p), b = end(of: p), c = start(of: e), d = end(of: e)
                    for q in [a, b] where interior(q, e) { split(e, at: q); continue scan }
                    for q in [c, d] where interior(q, p) { split(p, at: q); continue scan }
                    if let (t, u) = Geo.segmentIntersection(a, b, c, d), t > 1e-6, t < 1 - 1e-6, u > 1e-6, u < 1 - 1e-6 {
                        let x = a + (b - a) * t
                        let q = Vec2(x.x.rounded(), x.y.rounded())
                        if interior(q, e) || interior(q, p) {
                            if interior(q, e) { split(e, at: q) }
                            if interior(q, p) { split(p, at: q) }
                            continue scan
                        }
                    }
                }
            }
            break
        }

        // 2. One vertex per position.
        var canon: [Vertex: Int] = [:]
        for i in vertices.indices where canon[vertices[i]] == nil { canon[vertices[i]] = i }
        for l in linedefs.indices {
            linedefs[l].v1 = canon[vertices[linedefs[l].v1]]!
            linedefs[l].v2 = canon[vertices[linedefs[l].v2]]!
        }

        // 3. Merge pasted lines lying exactly on existing ones.
        struct Key: Hashable { var a: Int, b: Int; init(_ x: Int, _ y: Int) { a = min(x, y); b = max(x, y) } }
        var existing: [Key: Int] = [:]
        for e in linedefs.indices where !pasted.contains(e) { existing[Key(linedefs[e].v1, linedefs[e].v2)] = e }
        var gone = Set<Int>()
        for p in pasted.sorted() {
            let pl = linedefs[p]
            if pl.v1 == pl.v2 { gone.insert(p); continue }
            guard let e = existing[Key(pl.v1, pl.v2)] else { continue }
            let same = linedefs[e].v1 == pl.v1
            // Sides on e's right (front) and left (back).
            let pRight = same ? pl.front : pl.back, pLeft = same ? pl.back : pl.front
            func isOwn(_ sd: Int?) -> Bool { sd.map { own.contains(sidedefs[$0].sector) } ?? false }
            let newFront = isOwn(pRight) ? pRight : (linedefs[e].front ?? pRight)
            let newBack = isOwn(pLeft) ? pLeft : (linedefs[e].back ?? pLeft)
            if newFront != linedefs[e].front || newBack != linedefs[e].back {
                linedefs[e].front = newFront
                linedefs[e].back = newBack
                if newFront == nil, newBack != nil { linedefs[e].swapVertices(); linedefs[e].front = newBack; linedefs[e].back = nil }
            }
            mergedInto.insert(e)
            gone.insert(p)
        }
        // Make dead pasted lines side-less; the caller drops them.
        for p in gone { linedefs[p].front = nil; linedefs[p].back = nil }
        pasted.subtract(gone)
        compiled = nil
    }
}

// MARK: - Built-in prefabs

public enum Prefabs {
    /// Small library of generic, texture-neutral pieces. Walls use the editor's current
    /// default textures when pasted; floors/ceilings shift to match the surrounding room.
    public static let builtIn: [MapFragment] = [
        pillar(), column(), platform(), stairs(), lightPanel(), nukagePool(),
    ]

    private struct Builder {
        var f: MapFragment
        init(_ name: String) { f = MapFragment(name: name); f.referenceFloor = 0; f.referenceCeiling = 128 }

        mutating func vertex(_ p: Vec2) -> Int {
            if let i = f.vertices.firstIndex(where: { $0.x == p.x && $0.y == p.y }) { return i }
            f.vertices.append(Vertex(x: p.x, y: p.y)); return f.vertices.count - 1
        }
        /// right/left: sector index, `MapFragment.openSector`, or nil for void.
        mutating func edge(_ a: Vec2, _ b: Vec2, right: Int?, left: Int?, middle: String = "-") {
            let va = vertex(a), vb = vertex(b)
            if let i = f.linedefs.firstIndex(where: { $0.v1 == vb && $0.v2 == va }) {
                // Shared edge already added from the other side: fill in its back.
                if f.linedefs[i].back == nil, let r = right { f.linedefs[i].back = side(r, middle); f.linedefs[i].flags.insert(.twoSided) }
                return
            }
            var l = Linedef(v1: va, v2: vb)
            if let r = right { l.front = side(r, middle) }
            if let lt = left { l.back = side(lt, middle) }
            if l.front != nil && l.back != nil { l.flags.insert(.twoSided) }
            f.linedefs.append(l)
        }
        mutating func side(_ sector: Int, _ middle: String) -> Int {
            f.sidedefs.append(Sidedef(middle: middle, sector: sector)); return f.sidedefs.count - 1
        }
        mutating func sector(_ s: Sector) -> Int { f.sectors.append(s); return f.sectors.count - 1 }
        /// Clockwise polygon → sector on the inside, open outside.
        mutating func room(_ pts: [Vec2], sector s: Int) {
            for i in pts.indices { edge(pts[i], pts[(i + 1) % pts.count], right: s, left: MapFragment.openSector) }
        }
        /// Counter-clockwise polygon → solid block, open outside.
        mutating func block(_ pts: [Vec2]) {
            for i in pts.indices { edge(pts[i], pts[(i + 1) % pts.count], right: MapFragment.openSector, left: nil) }
        }
    }

    static func poly(_ n: Int, r: Double, clockwise: Bool) -> [Vec2] {
        let pts = (0..<n).map { i -> Vec2 in
            let a = Double(i) / Double(n) * 2 * .pi + .pi / Double(n)
            return Vec2((cos(a) * r).rounded(), (sin(a) * r).rounded())
        }
        return clockwise ? pts.reversed() : pts
    }

    static func pillar() -> MapFragment {
        var b = Builder("Pillar 64")
        b.block([Vec2(-32, -32), Vec2(32, -32), Vec2(32, 32), Vec2(-32, 32)])
        return b.f
    }

    static func column() -> MapFragment {
        var b = Builder("Round Column")
        b.block(poly(16, r: 40, clockwise: false))
        return b.f
    }

    static func platform() -> MapFragment {
        var b = Builder("Raised Platform")
        let s = b.sector(Sector(floorHeight: 32, ceilingHeight: 128, floorTexture: "FLAT5_4", light: 176))
        b.room(poly(8, r: 96, clockwise: true), sector: s)
        return b.f
    }

    static func stairs() -> MapFragment {
        var b = Builder("Stairs ×8")
        let w = 128.0, d = 24.0, n = 8
        var secs: [Int] = []
        for i in 0..<n { secs.append(b.sector(Sector(floorHeight: 8 * (i + 1), ceilingHeight: 128, floorTexture: "STEP1"))) }
        for i in 0..<n {
            let x0 = Double(i) * d, x1 = x0 + d
            // Clockwise: up the left edge, across the top, down the right, back along the bottom.
            b.edge(Vec2(x0, 0), Vec2(x0, w), right: secs[i], left: i == 0 ? MapFragment.openSector : secs[i - 1])
            b.edge(Vec2(x0, w), Vec2(x1, w), right: secs[i], left: MapFragment.openSector)
            b.edge(Vec2(x1, w), Vec2(x1, 0), right: secs[i], left: i == n - 1 ? MapFragment.openSector : nil)
            b.edge(Vec2(x1, 0), Vec2(x0, 0), right: secs[i], left: MapFragment.openSector)
        }
        // Fix up shared risers: edge() already merged them; give risers STEP textures via lower.
        for i in b.f.sidedefs.indices { b.f.sidedefs[i].lower = "STEP6" }
        return b.f
    }

    static func lightPanel() -> MapFragment {
        var b = Builder("Ceiling Light")
        let s = b.sector(Sector(floorHeight: 0, ceilingHeight: 120, floorTexture: "FLOOR4_8", ceilingTexture: "TLITE6_4", light: 224))
        b.room([Vec2(-32, -32), Vec2(-32, 32), Vec2(32, 32), Vec2(32, -32)], sector: s)
        return b.f
    }

    static func nukagePool() -> MapFragment {
        var b = Builder("Nukage Pool")
        let s = b.sector(Sector(floorHeight: -16, ceilingHeight: 128, floorTexture: "NUKAGE1", light: 192, special: 7))
        b.room([Vec2(-96, -64), Vec2(-96, 64), Vec2(-64, 96), Vec2(64, 96), Vec2(96, 64), Vec2(96, -64), Vec2(64, -96), Vec2(-64, -96)], sector: s)
        return b.f
    }
}
