import Foundation
import Testing
@testable import BSPCore

/// Parsed view of vanilla node lumps, used to verify builder output.
struct ParsedNodes {
    struct Seg { var v1, v2, line, side: Int }
    struct Node { var x, y, dx, dy: Int32; var right, left: Int }
    var segs: [Seg] = []
    var subsectors: [(count: Int, first: Int)] = []
    var nodes: [Node] = []
    var vertexCount: Int

    init(_ c: CompiledNodes, baseVertices: Int) {
        vertexCount = baseVertices + c.extraVertices.count / 4
        let s = ByteReader(c.segs)
        for i in 0..<(c.segs.count / 12) {
            let o = i * 12
            segs.append(Seg(v1: Int(s.u16(at: o)), v2: Int(s.u16(at: o + 2)), line: Int(s.u16(at: o + 6)), side: Int(s.i16(at: o + 8))))
        }
        let ss = ByteReader(c.subsectors)
        for i in 0..<(c.subsectors.count / 4) {
            subsectors.append((Int(ss.u16(at: i * 4)), Int(ss.u16(at: i * 4 + 2))))
        }
        let n = ByteReader(c.nodes)
        for i in 0..<(c.nodes.count / 28) {
            let o = i * 28
            nodes.append(Node(x: Int32(n.i16(at: o)), y: Int32(n.i16(at: o + 2)), dx: Int32(n.i16(at: o + 4)), dy: Int32(n.i16(at: o + 6)),
                              right: Int(n.u16(at: o + 24)), left: Int(n.u16(at: o + 26))))
        }
    }

    /// Vanilla R_PointOnSide using 16.16 fixed point, including its sign shortcut.
    static func pointOnSide(_ x: Int32, _ y: Int32, _ node: Node) -> Int {
        let fx = x << 16, fy = y << 16
        let nx = node.x << 16, ny = node.y << 16, ndx = node.dx << 16, ndy = node.dy << 16
        if ndx == 0 { return fx <= nx ? (ndy > 0 ? 1 : 0) : (ndy < 0 ? 1 : 0) }
        if ndy == 0 { return fy <= ny ? (ndx < 0 ? 1 : 0) : (ndx > 0 ? 1 : 0) }
        let dx = fx &- nx, dy = fy &- ny
        if (ndy ^ ndx ^ dx ^ dy) & Int32(bitPattern: 0x80000000) != 0 {
            return (ndy ^ dx) & Int32(bitPattern: 0x80000000) != 0 ? 1 : 0
        }
        func fixedMul(_ a: Int32, _ b: Int32) -> Int64 { (Int64(a) * Int64(b)) >> 16 }
        let left = fixedMul(ndy >> 16, dx)
        let right = fixedMul(dy, ndx >> 16)
        return right < left ? 0 : 1
    }

    func subsector(at x: Int32, _ y: Int32) -> Int {
        if nodes.isEmpty { return 0 }
        var n = nodes.count - 1
        while true {
            let node = nodes[n]
            let child = Self.pointOnSide(x, y, node) == 0 ? node.right : node.left
            if child & 0x8000 != 0 { return child & 0x7FFF }
            n = child
        }
    }
}

enum Fixtures {
    static let doom2 = URL(fileURLWithPath: "/Users/nick.dease/Documents/DOOM/DOOM2.WAD")
    static let doom1 = URL(fileURLWithPath: "/Users/nick.dease/Documents/DOOM/doom.wad")

    static func load(_ url: URL, _ name: String) -> (WadFile, MapData)? {
        guard FileManager.default.fileExists(atPath: url.path),
              let wad = try? WadFile(contentsOf: url),
              let entry = DoomMapCodec.maps(in: wad).first(where: { $0.name == name }),
              let map = try? DoomMapCodec.read(entry, from: wad) else { return nil }
        return (wad, map)
    }
}

struct NodeBuilderTests {

    static let cases: [(URL, String)] = [
        (Fixtures.doom2, "MAP01"), (Fixtures.doom2, "MAP29"), (Fixtures.doom1, "E1M1"),
    ]

    @Test(arguments: [0, 1, 2])
    func buildsValidNodes(_ index: Int) throws {
        let (url, name) = Self.cases[index]
        guard let (_, map) = Fixtures.load(url, name) else {
            print("SKIP \(name): WAD not available")
            return
        }
        let t0 = Date()
        let built = NodeBuilder.build(map, reject: false)
        let elapsed = Date().timeIntervalSince(t0)
        let p = ParsedNodes(built, baseVertices: map.vertices.count)

        // Structural invariants.
        #expect(!p.segs.isEmpty)
        for s in p.segs {
            #expect(s.v1 < p.vertexCount && s.v2 < p.vertexCount)
            #expect(s.line < map.linedefs.count)
            #expect(s.side == 0 || s.side == 1)
        }
        for ss in p.subsectors {
            #expect(ss.count > 0)
            #expect(ss.first + ss.count <= p.segs.count)
        }
        var reached = [Int](repeating: 0, count: p.subsectors.count)
        var nodeVisits = [Int](repeating: 0, count: p.nodes.count)
        func walk(_ child: Int) {
            if child & 0x8000 != 0 {
                let i = child & 0x7FFF
                #expect(i < p.subsectors.count)
                if i < reached.count { reached[i] += 1 }
            } else {
                #expect(child < p.nodes.count)
                guard child < p.nodes.count else { return }
                nodeVisits[child] += 1
                walk(p.nodes[child].right); walk(p.nodes[child].left)
            }
        }
        if p.nodes.isEmpty { reached[0] += 1 } else { walk(p.nodes.count - 1) }
        #expect(reached.allSatisfy { $0 == 1 }, "every subsector reached exactly once")
        #expect(nodeVisits.allSatisfy { $0 == 1 }, "every node reached exactly once")
        let usedSegs = p.subsectors.reduce(0) { $0 + $1.count }
        #expect(usedSegs == p.segs.count)

        // Point location vs. ray-cast sector lookup.
        var verts = map.vertices.map(\.point)
        let ev = ByteReader(built.extraVertices)
        for i in 0..<(built.extraVertices.count / 4) { verts.append(Vec2(Double(ev.i16(at: i * 4)), Double(ev.i16(at: i * 4 + 2)))) }
        func sectorOfSubsector(_ i: Int) -> Int? {
            let seg = p.segs[p.subsectors[i].first]
            let l = map.linedefs[seg.line]
            guard let sd = seg.side == 0 ? l.front : l.back else { return nil }
            return map.sidedefs[sd].sector
        }
        let bounds = map.bounds
        let origParsed = map.compiled.map { ParsedNodes($0, baseVertices: map.vertices.count) }
        var origVerts = map.vertices.map(\.point)
        if let ex = map.compiled?.extraVertices {
            let er = ByteReader(ex)
            for i in 0..<(ex.count / 4) { origVerts.append(Vec2(Double(er.i16(at: i * 4)), Double(er.i16(at: i * 4 + 2)))) }
        }
        var origMatch = 0
        var total = 0, match = 0
        let step = 48.0
        var y = bounds.minY + step / 2
        while y < bounds.maxY {
            var x = bounds.minX + step / 2
            while x < bounds.maxX {
                let pt = Vec2(x.rounded(), y.rounded())
                defer { x += step }
                if map.nearestLinedef(to: pt, within: 4) != nil { continue }
                guard let expected = map.sector(at: pt) else { continue }
                total += 1
                if sectorOfSubsector(p.subsector(at: Int32(pt.x), Int32(pt.y))) == expected { match += 1 }
                if let op = origParsed {
                    let seg = op.segs[op.subsectors[op.subsector(at: Int32(pt.x), Int32(pt.y))].first]
                    let l = map.linedefs[seg.line]
                    if let sd = seg.side == 0 ? l.front : l.back, map.sidedefs[sd].sector == expected { origMatch += 1 }
                }
            }
            y += step
        }
        let rate = total == 0 ? 1 : Double(match) / Double(total)

        let orig = map.compiled.map { ParsedNodes($0, baseVertices: map.vertices.count) }
        print(String(format: "NODES \(name): built in %.3fs — segs %d (orig %d), subsectors %d (orig %d), nodes %d (orig %d), extra verts %d, blockmap %d bytes; point match %d/%d = %.2f%% (original nodes: %d/%d)",
                     elapsed, p.segs.count, orig?.segs.count ?? -1, p.subsectors.count, orig?.subsectors.count ?? -1,
                     p.nodes.count, orig?.nodes.count ?? -1, built.extraVertices.count / 4, built.blockmap.count,
                     match, total, rate * 100, origMatch, total))
        #expect(rate > 0.99)
        #expect(built.reject.count == (map.sectors.count * map.sectors.count + 7) / 8)
    }

    /// Rebuilds every map in both IWADs. Set NODEBUILDER_PWAD_OUT to a directory to also write
    /// PWADs with the rebuilt maps (for smoke-testing in a source port).
    @Test func rebuildsEveryIWADMap() throws {
        for url in [Fixtures.doom2, Fixtures.doom1] {
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let wad = try WadFile(contentsOf: url)
            var out = WadFile(kind: .pwad)
            let t0 = Date()
            var count = 0
            for entry in DoomMapCodec.maps(in: wad) {
                var map = try DoomMapCodec.read(entry, from: wad)
                let built = NodeBuilder.build(map, reject: false)
                let p = ParsedNodes(built, baseVertices: map.vertices.count)
                #expect(!p.subsectors.isEmpty && p.subsectors.allSatisfy { $0.count > 0 }, "\(entry.name)")
                #expect(p.segs.count < 32768 && p.subsectors.count < 32768)
                map.compiled = built
                DoomMapCodec.store(map, in: &out)
                count += 1
            }
            print(String(format: "NODES sweep \(url.lastPathComponent): %d maps in %.2fs", count, Date().timeIntervalSince(t0)))
            if let dir = ProcessInfo.processInfo.environment["NODEBUILDER_PWAD_OUT"] {
                try out.write(to: URL(fileURLWithPath: dir).appendingPathComponent("rebuilt-" + url.lastPathComponent.lowercased()))
            }
        }
    }

    @Test func singleSquareRoomIsOneSubsector() {
        var map = MapData(name: "MAP01")
        map.sectors = [Sector()]
        map.draw(path: [Vec2(0, 0), Vec2(0, 256), Vec2(256, 256), Vec2(256, 0)], closed: true)
        let built = NodeBuilder.build(map, reject: false)
        let p = ParsedNodes(built, baseVertices: map.vertices.count)
        #expect(p.nodes.isEmpty)
        #expect(p.subsectors.count == 1)
        #expect(p.segs.count == 4)
    }

    @Test func roundTripsThroughWad() throws {
        guard let (_, map0) = Fixtures.load(Fixtures.doom2, "MAP01") else { return }
        var map = map0
        map.compiled = NodeBuilder.build(map, reject: false)
        var wad = WadFile(kind: .pwad)
        DoomMapCodec.store(map, in: &wad)
        let reread = try WadFile(data: wad.serialized())
        let entry = try #require(DoomMapCodec.maps(in: reread).first)
        let back = try DoomMapCodec.read(entry, from: reread)
        #expect(back.vertices.count == map0.vertices.count)
        #expect(back.compiled?.extraVertices == map.compiled?.extraVertices)
        #expect(back.compiled?.segs == map.compiled?.segs)
    }

    @Test func blockmapCoversEveryLine() {
        guard let (_, map) = Fixtures.load(Fixtures.doom2, "MAP01") else { return }
        let bm = Blockmap.build(map)
        let r = ByteReader(bm)
        let cols = Int(r.i16(at: 4)), rows = Int(r.i16(at: 6))
        var seen = Set<Int>()
        for b in 0..<(cols * rows) {
            var o = Int(r.u16(at: 8 + b * 2)) * 2
            #expect(r.u16(at: o) == 0)
            o += 2
            while r.u16(at: o) != 0xFFFF { seen.insert(Int(r.u16(at: o))); o += 2 }
        }
        #expect(seen.count == map.linedefs.count)
    }
}
