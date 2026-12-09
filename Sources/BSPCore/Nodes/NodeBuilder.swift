import Foundation

/// Vanilla-format BSP node builder: SEGS, SSECTORS, NODES, BLOCKMAP and REJECT.
public enum NodeBuilder {

    /// Builds SEGS, SSECTORS, NODES, REJECT and BLOCKMAP lumps in vanilla binary format.
    /// With `reject: false` the REJECT lump is all zeros (every sector may see every other).
    public static func build(_ map: MapData, reject: Bool = true) -> CompiledNodes {
        var b = BSPBuilder(map: map)
        b.run()
        return CompiledNodes(
            segs: b.segsLump(),
            subsectors: b.subsectorsLump(),
            nodes: b.nodesLump(),
            reject: reject ? RejectBuilder.build(map) : Data(count: (map.sectors.count * map.sectors.count + 7) / 8),
            blockmap: Blockmap.build(map),
            extraVertices: b.extraVerticesLump())
    }
}

// MARK: - Internal builder

struct BuildSeg {
    var v1: Int
    var v2: Int
    var line: Int
    var side: Int       // 0 = front, 1 = back
}

struct BBox {
    var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
    mutating func add(_ p: Vec2) {
        minX = min(minX, p.x); minY = min(minY, p.y); maxX = max(maxX, p.x); maxY = max(maxY, p.y)
    }
    mutating func add(_ o: BBox) {
        minX = min(minX, o.minX); minY = min(minY, o.minY); maxX = max(maxX, o.maxX); maxY = max(maxY, o.maxY)
    }
}

struct BuiltNode {
    var x: Int, y: Int, dx: Int, dy: Int
    var right: BBox, left: BBox
    var rightChild: UInt16, leftChild: UInt16
}

/// A partition line taken from an original linedef (exact integer coordinates).
struct Partition {
    var x: Double, y: Double, dx: Double, dy: Double
    var len: Double
    /// Signed distance; positive = right (front), negative = left (back).
    @inline(__always) func dist(_ p: Vec2) -> Double {
        ((p.x - x) * dy - (p.y - y) * dx) / len
    }
}

struct BSPBuilder {
    let map: MapData
    var verts: [Vec2]
    let baseVertexCount: Int
    var outSegs: [BuildSeg] = []
    var subsectors: [(count: Int, first: Int)] = []
    var nodes: [BuiltNode] = []

    /// Distance within which a point counts as lying on a partition.
    static let onEps = 0.5
    static let maxCandidates = 48

    init(map: MapData) {
        self.map = map
        self.verts = map.vertices.map { Vec2($0.x.rounded(), $0.y.rounded()) }
        self.baseVertexCount = map.vertices.count
    }

    mutating func run() {
        var segs: [BuildSeg] = []
        for (i, l) in map.linedefs.enumerated() {
            guard l.v1 < verts.count, l.v2 < verts.count, verts[l.v1] != verts[l.v2] else { continue }
            if l.front != nil { segs.append(BuildSeg(v1: l.v1, v2: l.v2, line: i, side: 0)) }
            if l.back != nil { segs.append(BuildSeg(v1: l.v2, v2: l.v1, line: i, side: 1)) }
        }
        if segs.isEmpty { return }
        _ = buildNode(segs, depth: 0)
    }

    func partition(for s: BuildSeg) -> Partition {
        let l = map.linedefs[s.line]
        let a = verts[l.v1], b = verts[l.v2]
        var p = s.side == 0
            ? Partition(x: a.x, y: a.y, dx: b.x - a.x, dy: b.y - a.y, len: 0)
            : Partition(x: b.x, y: b.y, dx: a.x - b.x, dy: a.y - b.y, len: 0)
        p.len = (p.dx * p.dx + p.dy * p.dy).squareRoot()
        return p
    }

    enum Class { case right, left, split }

    @inline(__always) func classify(_ s: BuildSeg, _ p: Partition) -> (Class, Double, Double) {
        var a = p.dist(verts[s.v1]), b = p.dist(verts[s.v2])
        if abs(a) < Self.onEps { a = 0 }
        if abs(b) < Self.onEps { b = 0 }
        if a == 0 && b == 0 {
            let d = verts[s.v2] - verts[s.v1]
            return (d.x * p.dx + d.y * p.dy > 0 ? .right : .left, a, b)
        }
        if a >= 0 && b >= 0 { return (.right, a, b) }
        if a <= 0 && b <= 0 { return (.left, a, b) }
        return (.split, a, b)
    }

    /// Returns the index of a seg that has some other seg strictly behind it, or nil if the set is convex.
    func findNonConvex(_ segs: [BuildSeg]) -> Int? {
        for i in segs.indices {
            let p = partition(for: segs[i])
            for j in segs.indices where j != i {
                let s = segs[j]
                if p.dist(verts[s.v1]) < -Self.onEps || p.dist(verts[s.v2]) < -Self.onEps { return i }
            }
        }
        return nil
    }

    func choosePartition(_ segs: [BuildSeg], mustInclude: Int) -> BuildSeg? {
        var candidates: [Int] = [mustInclude]
        if segs.count <= Self.maxCandidates {
            candidates += segs.indices
        } else {
            let stride = Double(segs.count) / Double(Self.maxCandidates)
            for k in 0..<Self.maxCandidates { candidates.append(Int(Double(k) * stride)) }
        }
        var seenLines = Set<Int>()
        var best: BuildSeg?
        var bestCost = Int.max
        for ci in candidates {
            let cand = segs[ci]
            if !seenLines.insert(cand.line).inserted { continue }
            let p = partition(for: cand)
            var right = 0, left = 0, splits = 0
            for s in segs {
                switch classify(s, p).0 {
                case .right: right += 1
                case .left: left += 1
                case .split: splits += 1; right += 1; left += 1
                }
            }
            if left == 0 || right == 0 { continue }
            var cost = splits * 12 + abs(right - left)
            if p.dx != 0 && p.dy != 0 { cost += 4 } // mild preference for axis-aligned partitions
            if cost < bestCost { bestCost = cost; best = cand }
        }
        return best
    }

    /// Builds a subtree; returns the child reference (with 0x8000 for subsectors) and its bounding box.
    mutating func buildNode(_ segs: [BuildSeg], depth: Int) -> (UInt16, BBox) {
        guard depth < 200, let bad = findNonConvex(segs), let ps = choosePartition(segs, mustInclude: bad) else {
            return makeSubsector(segs)
        }
        let p = partition(for: ps)
        var rightSet: [BuildSeg] = [], leftSet: [BuildSeg] = []
        for s in segs {
            let (c, a, b) = classify(s, p)
            switch c {
            case .right: rightSet.append(s)
            case .left: leftSet.append(s)
            case .split:
                let t = a / (a - b)
                let pa = verts[s.v1], pb = verts[s.v2]
                let ip = Vec2((pa.x + (pb.x - pa.x) * t).rounded(), (pa.y + (pb.y - pa.y) * t).rounded())
                if ip == pa || ip == pb {
                    // Degenerate split: keep the seg whole on the dominant side.
                    if abs(a) > abs(b) { (a > 0 ? { rightSet.append(s) } : { leftSet.append(s) })() }
                    else { (b > 0 ? { rightSet.append(s) } : { leftSet.append(s) })() }
                    continue
                }
                verts.append(ip)
                let nv = verts.count - 1
                var first = s, second = s
                first.v2 = nv
                second.v1 = nv
                if a > 0 { rightSet.append(first); leftSet.append(second) }
                else { leftSet.append(first); rightSet.append(second) }
            }
        }
        if rightSet.isEmpty || leftSet.isEmpty { return makeSubsector(segs) }
        let (rc, rb) = buildNode(rightSet, depth: depth + 1)
        let (lc, lb) = buildNode(leftSet, depth: depth + 1)
        nodes.append(BuiltNode(x: Int(p.x), y: Int(p.y), dx: Int(p.dx), dy: Int(p.dy),
                               right: rb, left: lb, rightChild: rc, leftChild: lc))
        var all = rb; all.add(lb)
        return (UInt16(nodes.count - 1), all)
    }

    mutating func makeSubsector(_ segs: [BuildSeg]) -> (UInt16, BBox) {
        var box = BBox()
        for s in segs { box.add(verts[s.v1]); box.add(verts[s.v2]) }
        subsectors.append((segs.count, outSegs.count))
        outSegs.append(contentsOf: segs)
        return (UInt16(0x8000 | (subsectors.count - 1)), box)
    }

    // MARK: Lumps

    func segsLump() -> Data {
        var w = ByteWriter()
        for s in outSegs {
            let l = map.linedefs[s.line]
            let start = s.side == 0 ? verts[l.v1] : verts[l.v2]
            let end = s.side == 0 ? verts[l.v2] : verts[l.v1]
            let ang = atan2(end.y - start.y, end.x - start.x)
            var bam = Int((ang / (2 * .pi) * 65536).rounded()) % 65536
            if bam < 0 { bam += 65536 }
            let offset = (verts[s.v1] - start).length.rounded()
            w.u16(UInt16(truncatingIfNeeded: s.v1)); w.u16(UInt16(truncatingIfNeeded: s.v2))
            w.u16(UInt16(truncatingIfNeeded: bam))
            w.u16(UInt16(truncatingIfNeeded: s.line)); w.i16(Int16(s.side))
            w.i16(Int16(clamping: Int(offset)))
        }
        return w.data
    }

    func subsectorsLump() -> Data {
        var w = ByteWriter()
        for s in subsectors { w.u16(UInt16(truncatingIfNeeded: s.count)); w.u16(UInt16(truncatingIfNeeded: s.first)) }
        return w.data
    }

    func nodesLump() -> Data {
        var w = ByteWriter()
        func box(_ b: BBox) {
            w.i16(Int16(clamping: Int(b.maxY))); w.i16(Int16(clamping: Int(b.minY)))
            w.i16(Int16(clamping: Int(b.minX))); w.i16(Int16(clamping: Int(b.maxX)))
        }
        for n in nodes {
            w.i16(Int16(clamping: n.x)); w.i16(Int16(clamping: n.y))
            w.i16(Int16(truncatingIfNeeded: n.dx)); w.i16(Int16(truncatingIfNeeded: n.dy))
            box(n.right); box(n.left)
            w.u16(n.rightChild); w.u16(n.leftChild)
        }
        return w.data
    }

    func extraVerticesLump() -> Data {
        var w = ByteWriter()
        for v in verts[baseVertexCount...] { w.i16(Int16(clamping: Int(v.x))); w.i16(Int16(clamping: Int(v.y))) }
        return w.data
    }
}

// MARK: - Blockmap

enum Blockmap {
    static func build(_ map: MapData) -> Data {
        guard !map.vertices.isEmpty, !map.linedefs.isEmpty else {
            var w = ByteWriter()
            w.i16(0); w.i16(0); w.i16(1); w.i16(1); w.u16(5); w.u16(0); w.u16(0xFFFF)
            return w.data
        }
        var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
        for v in map.vertices {
            minX = min(minX, v.x); minY = min(minY, v.y); maxX = max(maxX, v.x); maxY = max(maxY, v.y)
        }
        let ox = Int(minX.rounded(.down)) - 8, oy = Int(minY.rounded(.down)) - 8
        let cols = (Int(maxX.rounded(.up)) - ox) / 128 + 1
        let rows = (Int(maxY.rounded(.up)) - oy) / 128 + 1
        var lists = [[Int]](repeating: [], count: cols * rows)

        for (i, l) in map.linedefs.enumerated() {
            guard l.v1 < map.vertices.count, l.v2 < map.vertices.count else { continue }
            let a = Vec2(map.vertices[l.v1].x - Double(ox), map.vertices[l.v1].y - Double(oy))
            let b = Vec2(map.vertices[l.v2].x - Double(ox), map.vertices[l.v2].y - Double(oy))
            let bx0 = max(0, Int(min(a.x, b.x)) / 128), bx1 = min(cols - 1, Int(max(a.x, b.x)) / 128)
            let by0 = max(0, Int(min(a.y, b.y)) / 128), by1 = min(rows - 1, Int(max(a.y, b.y)) / 128)
            for by in by0...by1 {
                for bx in bx0...bx1 {
                    let x0 = Double(bx * 128), y0 = Double(by * 128)
                    if segmentHitsBox(a, b, x0, y0, x0 + 128, y0 + 128) { lists[by * cols + bx].append(i) }
                }
            }
        }

        // Header + offset table, then deduplicated block lists.
        var w = ByteWriter()
        w.i16(Int16(clamping: ox)); w.i16(Int16(clamping: oy))
        w.i16(Int16(clamping: cols)); w.i16(Int16(clamping: rows))
        let tableStart = w.data.count
        for _ in 0..<(cols * rows) { w.u16(0) }
        var shared: [[Int]: Int] = [:]
        var offsets = [Int](repeating: 0, count: cols * rows)
        for (bi, list) in lists.enumerated() {
            if let off = shared[list] { offsets[bi] = off; continue }
            let off = w.data.count / 2
            shared[list] = off
            offsets[bi] = off
            w.u16(0)
            for l in list { w.u16(UInt16(truncatingIfNeeded: l)) }
            w.u16(0xFFFF)
        }
        for (bi, off) in offsets.enumerated() {
            let o = tableStart + bi * 2
            let v = UInt16(truncatingIfNeeded: off) // >65535 words means the map is too large for vanilla
            w.data[o] = UInt8(v & 0xFF); w.data[o + 1] = UInt8(v >> 8)
        }
        return w.data
    }

    /// Liang–Barsky test of segment ab against an axis-aligned box (edges inclusive).
    static func segmentHitsBox(_ a: Vec2, _ b: Vec2, _ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> Bool {
        var t0 = 0.0, t1 = 1.0
        let dx = b.x - a.x, dy = b.y - a.y
        for (p, q) in [(-dx, a.x - x0), (dx, x1 - a.x), (-dy, a.y - y0), (dy, y1 - a.y)] {
            if p == 0 {
                if q < 0 { return false }
            } else {
                let r = q / p
                if p < 0 { if r > t1 { return false }; if r > t0 { t0 = r } }
                else { if r < t0 { return false }; if r < t1 { t1 = r } }
            }
        }
        return true
    }
}
