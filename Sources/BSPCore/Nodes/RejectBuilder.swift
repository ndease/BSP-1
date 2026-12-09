import Foundation

/// Builds a conservative REJECT table: a pair of sectors is marked "can't see" only when no
/// straight line can pass from one to the other through a chain of two-sided lines.
///
/// Every two-sided line counts as an opening whatever its heights, since doors and lifts move.
/// The sight test checks each step against the first and current openings of a path (a subset
/// of the full constraint set), so it may keep pairs visible that a full solver would reject,
/// but it never rejects a pair that can really see each other. If a source sector's search runs
/// past its work budget, everything connected to it is left visible.
public enum RejectBuilder {

    struct Portal {
        var from: Int, to: Int, line: Int
        var l: Vec2, r: Vec2          // endpoints as seen looking from `from` into `to`
    }

    public struct Stats: Sendable {
        public var sectors = 0
        public var rejectedPairs = 0
        public var fallbackSources = 0
        public var seconds = 0.0
    }

    public static func build(_ map: MapData, budgetPerSource: Int = 60_000) -> Data {
        build(map, budgetPerSource: budgetPerSource, stats: nil)
    }

    public static func build(_ map: MapData, budgetPerSource: Int = 60_000, stats: UnsafeMutablePointer<Stats>?) -> Data {
        let t0 = Date()
        let n = map.sectors.count
        var data = Data(count: (n * n + 7) / 8)
        guard n > 1 else { return data }

        var portals: [Portal] = []
        var outgoing = [[Int]](repeating: [], count: n)
        for i in map.linedefs.indices {
            guard let fs = map.frontSector(of: i), let bs = map.backSector(of: i), fs != bs,
                  fs < n, bs < n else { continue }
            let a = map.start(of: i), b = map.end(of: i)
            // Front is the right of v1→v2; looking from the front across, v1 is on the left.
            portals.append(Portal(from: fs, to: bs, line: i, l: a, r: b)); outgoing[fs].append(portals.count - 1)
            portals.append(Portal(from: bs, to: fs, line: i, l: b, r: a)); outgoing[bs].append(portals.count - 1)
        }

        // Plain connectivity, used for the fallback.
        var component = [Int](repeating: -1, count: n)
        var comps = 0
        for s in 0..<n where component[s] < 0 {
            var stack = [s]; component[s] = comps
            while let c = stack.popLast() {
                for p in outgoing[c] where component[portals[p].to] < 0 { component[portals[p].to] = comps; stack.append(portals[p].to) }
            }
            comps += 1
        }

        var visible = [[Bool]](repeating: [Bool](repeating: false, count: n), count: n)
        var fallback = 0
        var seen = [Int](repeating: -1, count: portals.count)   // stamp per (source, first portal)
        var stamp = 0

        for s in 0..<n {
            visible[s][s] = true
            var work = 0
            var gaveUp = false
            outer: for f in outgoing[s] {
                visible[s][portals[f].to] = true
                stamp += 1
                seen[f] = stamp
                var stack = [f]
                while let cur = stack.popLast() {
                    for nx in outgoing[portals[cur].to] where portals[nx].line != portals[cur].line && seen[nx] != stamp {
                        work += 1
                        if work > budgetPerSource { gaveUp = true; break outer }
                        let ok = cur == f ? stabbable([portals[f], portals[nx]]) : stabbable([portals[f], portals[cur], portals[nx]])
                        guard ok else { continue }
                        seen[nx] = stamp
                        visible[s][portals[nx].to] = true
                        stack.append(nx)
                    }
                }
            }
            if gaveUp {
                fallback += 1
                for t in 0..<n where component[t] == component[s] { visible[s][t] = true }
            }
        }

        var rejected = 0
        data.withUnsafeMutableBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for i in 0..<n {
                for j in 0..<n where !(visible[i][j] || visible[j][i]) {
                    let bit = i * n + j
                    bytes[bit >> 3] |= UInt8(1 << (bit & 7))
                    rejected += 1
                }
            }
        }
        stats?.pointee = Stats(sectors: n, rejectedPairs: rejected, fallbackSources: fallback, seconds: Date().timeIntervalSince(t0))
        return data
    }

    /// True when some oriented line has every portal's left end on its left (or on it) and every
    /// right end on its right — i.e. a sight line can cross all of them in the travel direction.
    static func stabbable(_ ps: [Portal]) -> Bool {
        let eps = 1e-6
        var pts: [Vec2] = []
        for p in ps { pts.append(p.l); pts.append(p.r) }
        func separates(_ o: Vec2, _ d: Vec2) -> Bool {
            let len = d.length
            guard len > 1e-9 else { return false }
            let tol = eps * len + 1e-3 * len    // tiny slack: grazing lines count as visible
            for p in ps {
                if d.cross(p.l - o) < -tol { return false }
                if d.cross(p.r - o) > tol { return false }
            }
            return true
        }
        for i in pts.indices {
            for j in pts.indices where j != i {
                let d = pts[j] - pts[i]
                if separates(pts[i], d) { return true }
            }
        }
        // All endpoints coincide or every candidate failed.
        return pts.allSatisfy { $0 == pts[0] }
    }

    /// Whether sector `a` can (possibly) see sector `b` according to a REJECT lump.
    public static func canSee(_ reject: Data, sectors n: Int, _ a: Int, _ b: Int) -> Bool {
        let bit = a * n + b
        guard bit >> 3 < reject.count else { return true }
        return reject[reject.startIndex + (bit >> 3)] & UInt8(1 << (bit & 7)) == 0
    }
}
