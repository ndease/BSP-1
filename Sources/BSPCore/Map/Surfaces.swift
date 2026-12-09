import Foundation

public enum WallPart: String, Hashable, Sendable, CaseIterable {
    case upper, middle, lower
}

/// A paintable surface: one part of a sidedef, or a sector's floor/ceiling.
public enum SurfaceRef: Hashable, Sendable {
    case wall(line: Int, front: Bool, part: WallPart)
    case floor(sector: Int)
    case ceiling(sector: Int)

    public var isFlat: Bool {
        switch self { case .wall: return false; default: return true }
    }
}

public struct SurfaceHit: Sendable {
    public var surface: SurfaceRef
    public var point: (x: Double, y: Double, z: Double)
    public var distance: Double
}

extension MapData {

    public func sidedefIndex(_ s: SurfaceRef) -> Int? {
        guard case let .wall(l, front, _) = s, l < linedefs.count else { return nil }
        return front ? linedefs[l].front : linedefs[l].back
    }

    /// Current texture or flat name of a surface.
    public func texture(of s: SurfaceRef) -> String? {
        switch s {
        case .wall(_, _, let part):
            guard let sd = sidedefIndex(s), sd < sidedefs.count else { return nil }
            switch part {
            case .upper: return sidedefs[sd].upper
            case .middle: return sidedefs[sd].middle
            case .lower: return sidedefs[sd].lower
            }
        case .floor(let sec): return sec < sectors.count ? sectors[sec].floorTexture : nil
        case .ceiling(let sec): return sec < sectors.count ? sectors[sec].ceilingTexture : nil
        }
    }

    public mutating func setTexture(_ name: String, on s: SurfaceRef) {
        switch s {
        case .wall(_, _, let part):
            guard let sd = sidedefIndex(s), sd < sidedefs.count else { return }
            switch part {
            case .upper: sidedefs[sd].upper = name
            case .middle: sidedefs[sd].middle = name
            case .lower: sidedefs[sd].lower = name
            }
        case .floor(let sec): if sec < sectors.count { sectors[sec].floorTexture = name }
        case .ceiling(let sec): if sec < sectors.count { sectors[sec].ceilingTexture = name }
        }
    }

    /// World-space outline(s) of a surface, for highlighting. Walls give one quad; flats give their loops.
    public func outline(of s: SurfaceRef) -> [[(Double, Double, Double)]] {
        switch s {
        case let .wall(l, front, part):
            guard l < linedefs.count, let fs = front ? frontSector(of: l) : backSector(of: l), fs < sectors.count else { return [] }
            var a = start(of: l), b = end(of: l)
            if !front { swap(&a, &b) }
            let F = sectors[fs]
            var bottom = Double(F.floorHeight), top = Double(F.ceilingHeight)
            if let os = front ? backSector(of: l) : frontSector(of: l), os < sectors.count {
                let O = sectors[os]
                switch part {
                case .lower: top = Double(O.floorHeight)
                case .upper: bottom = Double(O.ceilingHeight)
                case .middle:
                    bottom = Double(max(F.floorHeight, O.floorHeight))
                    top = Double(min(F.ceilingHeight, O.ceilingHeight))
                }
            }
            if top <= bottom { top = bottom + 1 }
            return [[(a.x, a.y, bottom), (b.x, b.y, bottom), (b.x, b.y, top), (a.x, a.y, top)]]
        case .floor(let sec), .ceiling(let sec):
            guard sec < sectors.count else { return [] }
            let z: Double
            if case .floor = s { z = Double(sectors[sec].floorHeight) } else { z = Double(sectors[sec].ceilingHeight) }
            return sectorLoops(sec).map { $0.map { ($0.x, $0.y, z) } }
        }
    }

    /// Casts a ray through the map and returns the first visible surface it hits.
    public func pickSurface(origin o: (x: Double, y: Double, z: Double), direction d: (x: Double, y: Double, z: Double)) -> SurfaceHit? {
        let origin2 = Vec2(o.x, o.y)
        let dir2 = Vec2(d.x, d.y)
        struct Crossing { var t: Double; var line: Int }
        var crossings: [Crossing] = []
        if dir2.lengthSquared > 1e-12 {
            for l in linedefs.indices {
                let a = start(of: l), b = end(of: l)
                let s = b - a
                let denom = dir2.cross(s)
                if abs(denom) < 1e-12 { continue }
                let t = (a - origin2).cross(s) / denom
                let u = (a - origin2).cross(dir2) / denom
                if t > 1e-6 && u >= 0 && u <= 1 { crossings.append(Crossing(t: t, line: l)) }
            }
            crossings.sort { $0.t < $1.t }
        }
        var current = sector(at: origin2)
        var prevT = 0.0

        func planeHit(_ sec: Int?, from t0: Double, to t1: Double) -> SurfaceHit? {
            guard let sec, sec < sectors.count else { return nil }
            let S = sectors[sec]
            var t = -1.0
            var surface = SurfaceRef.floor(sector: sec)
            if d.z < -1e-9 { t = (Double(S.floorHeight) - o.z) / d.z }
            else if d.z > 1e-9 { t = (Double(S.ceilingHeight) - o.z) / d.z; surface = .ceiling(sector: sec) }
            guard t >= t0 && t <= t1 else { return nil }
            return SurfaceHit(surface: surface, point: (o.x + d.x * t, o.y + d.y * t, o.z + d.z * t), distance: t)
        }

        for c in crossings {
            if let h = planeHit(current, from: prevT, to: c.t) { return h }
            let a = start(of: c.line), b = end(of: c.line)
            let z = o.z + d.z * c.t
            let onFront = Geo.side(origin2, a: a, b: b) > 0
            let facingSide = onFront ? linedefs[c.line].front : linedefs[c.line].back
            let otherSector = onFront ? backSector(of: c.line) : frontSector(of: c.line)
            let facingSector = onFront ? frontSector(of: c.line) : backSector(of: c.line)
            let hitPoint = (o.x + d.x * c.t, o.y + d.y * c.t, z)
            func wall(_ part: WallPart) -> SurfaceHit {
                SurfaceHit(surface: .wall(line: c.line, front: onFront, part: part), point: hitPoint, distance: c.t)
            }
            guard facingSide != nil, let fsec = facingSector, fsec < sectors.count else {
                // Back of a one-sided line seen from the void: step through.
                current = otherSector
                prevT = c.t
                continue
            }
            guard let osec = otherSector, osec < sectors.count else { return wall(.middle) }
            let F = sectors[fsec], O = sectors[osec]
            if z < Double(O.floorHeight) && O.floorHeight > F.floorHeight { return wall(.lower) }
            if z > Double(O.ceilingHeight) && O.ceilingHeight < F.ceilingHeight { return wall(.upper) }
            if let sd = facingSide, sidedefs[sd].middle != "-", z >= Double(max(F.floorHeight, O.floorHeight)), z <= Double(min(F.ceilingHeight, O.ceilingHeight)) {
                return wall(.middle)
            }
            current = osec
            prevT = c.t
        }
        return planeHit(current, from: prevT, to: 1e9)
    }

    /// Aligns X offsets along a chain of walls so the texture flows continuously from one to the next.
    /// Returns how many sidedefs changed.
    @discardableResult
    public mutating func alignWallsX(_ surfaces: [SurfaceRef], textureWidth: (String) -> Int?, textureHeight: ((String) -> Int?)? = nil) -> Int {
        struct W { var line: Int; var front: Bool; var sd: Int }
        var walls: [W] = []
        for s in surfaces {
            if case let .wall(l, f, _) = s, let sd = sidedefIndex(s), !walls.contains(where: { $0.sd == sd }) { walls.append(W(line: l, front: f, sd: sd)) }
        }
        guard walls.count > 1 else { return 0 }
        func startV(_ w: W) -> Int { w.front ? linedefs[w.line].v1 : linedefs[w.line].v2 }
        func endV(_ w: W) -> Int { w.front ? linedefs[w.line].v2 : linedefs[w.line].v1 }
        var remaining = walls
        var changed = 0
        while !remaining.isEmpty {
            // Begin at a wall that nothing else in the selection flows into.
            let head = remaining.firstIndex { w in !remaining.contains { endV($0) == startV(w) && $0.sd != w.sd } } ?? 0
            var cur = remaining.remove(at: head)
            while let ni = remaining.firstIndex(where: { startV($0) == endV(cur) }) {
                let next = remaining.remove(at: ni)
                let sd = sidedefs[cur.sd]
                let tex = sd.middle != "-" ? sd.middle : (sd.upper != "-" ? sd.upper : sd.lower)
                var x = sd.xOffset + Int(length(of: cur.line).rounded())
                if let w = textureWidth(tex), w > 0 { x = ((x % w) + w) % w }
                sidedefs[next.sd].xOffset = x
                let curRef = surfaces.first { sidedefIndex($0) == cur.sd } ?? .wall(line: cur.line, front: cur.front, part: .middle)
                let nextRef = surfaces.first { sidedefIndex($0) == next.sd } ?? .wall(line: next.line, front: next.front, part: .middle)
                sidedefs[next.sd].yOffset = alignedY(from: curRef, to: nextRef, textureHeight: textureHeight) ?? sd.yOffset
                changed += 1
                cur = next
            }
        }
        return changed
    }

    // MARK: - Auto-align

    /// Walls joined end-to-end with `start` that show the same texture, in texture-flow order
    /// (the direction U increases along each side). Follows a room's walls around corners and
    /// stops at the first wall that doesn't continue the texture, or when it loops back.
    public func wallChain(from start: SurfaceRef, limit: Int = 256) -> [SurfaceRef] {
        guard case let .wall(l0, f0, p0) = start, let sd0 = sidedefIndex(start), let tex = texture(of: start), tex != "-" else { return [] }
        struct W { var line: Int; var front: Bool; var part: WallPart; var sd: Int }
        func sv(_ w: W) -> Int { w.front ? linedefs[w.line].v1 : linedefs[w.line].v2 }
        func ev(_ w: W) -> Int { w.front ? linedefs[w.line].v2 : linedefs[w.line].v1 }
        var visited: Set<Int> = [sd0]
        let first = W(line: l0, front: f0, part: p0, sd: sd0)

        func next(_ cur: W, forward: Bool) -> W? {
            let joint = forward ? ev(cur) : sv(cur)
            let facing = sidedefs[cur.sd].sector
            var best: (W, Int)?
            for l in linedefs.indices where l != cur.line && (linedefs[l].v1 == joint || linedefs[l].v2 == joint) {
                for front in [true, false] {
                    guard let sd = front ? linedefs[l].front : linedefs[l].back, sd < sidedefs.count, !visited.contains(sd) else { continue }
                    var w = W(line: l, front: front, part: cur.part, sd: sd)
                    guard (forward ? sv(w) : ev(w)) == joint else { continue }
                    // Pick a part that shows the texture, preferring the one we're following.
                    let parts = [cur.part] + WallPart.allCases.filter { $0 != cur.part }
                    guard let part = parts.first(where: { texture(of: .wall(line: l, front: front, part: $0)) == tex }) else { continue }
                    w.part = part
                    let score = (sidedefs[sd].sector == facing ? 2 : 0) + (part == cur.part ? 1 : 0)
                    if best == nil || score > best!.1 { best = (w, score) }
                }
            }
            return best?.0
        }

        var after: [W] = [], before: [W] = []
        var cur = first
        while after.count < limit, let n = next(cur, forward: true) { visited.insert(n.sd); after.append(n); cur = n }
        cur = first
        while before.count < limit, let n = next(cur, forward: false) { visited.insert(n.sd); before.append(n); cur = n }
        return (before.reversed() + [first] + after).map { .wall(line: $0.line, front: $0.front, part: $0.part) }
    }

    /// Aligns the chain of walls through `anchor` so the texture runs continuously across them.
    /// The anchor keeps its offsets; neighbours get X from the running length and the anchor's Y.
    /// Returns the walls that make up the chain (including the anchor).
    @discardableResult
    public mutating func autoAlign(from anchor: SurfaceRef, alignY: Bool = true, textureWidth: (String) -> Int?,
                                   textureHeight: ((String) -> Int?)? = nil) -> [SurfaceRef] {
        let chain = wallChain(from: anchor)
        guard chain.count > 1, let ai = chain.firstIndex(of: anchor), let tex = texture(of: anchor), let asd = sidedefIndex(anchor) else { return chain }
        let w = textureWidth(tex) ?? 0
        func wrap(_ x: Int) -> Int { w > 0 ? ((x % w) + w) % w : x }
        func line(_ s: SurfaceRef) -> Int { if case let .wall(l, _, _) = s { return l }; return 0 }
        let y = sidedefs[asd].yOffset
        // Compute every Y against the untouched anchor (references don't depend on offsets).
        func setY(_ s: SurfaceRef, _ sd: Int) {
            guard alignY else { return }
            sidedefs[sd].yOffset = alignedY(from: anchor, to: s, textureHeight: textureHeight) ?? y
        }
        var x = sidedefs[asd].xOffset
        for s in chain[(ai + 1)...] {
            x = wrap(x + Int(length(of: line(chainPrev(chain, s))).rounded()))
            if let sd = sidedefIndex(s) { sidedefs[sd].xOffset = x; setY(s, sd) }
        }
        x = sidedefs[asd].xOffset
        for s in chain[..<ai].reversed() {
            x = wrap(x - Int(length(of: line(s)).rounded()))
            if let sd = sidedefIndex(s) { sidedefs[sd].xOffset = x; setY(s, sd) }
        }
        return chain
    }

    private func chainPrev(_ chain: [SurfaceRef], _ s: SurfaceRef) -> SurfaceRef {
        let i = chain.firstIndex(of: s)!
        return chain[i - 1]
    }

    // MARK: - Vertical reference

    /// The world height of a wall part's texture top before its Y offset, following vanilla
    /// pegging rules: a texel at height z shows row `reference - z + yOffset`.
    public func textureReference(of s: SurfaceRef, textureHeight th: Int) -> Int? {
        guard case let .wall(l, front, part) = s, l < linedefs.count,
              let sd = front ? linedefs[l].front : linedefs[l].back, sd < sidedefs.count,
              sidedefs[sd].sector < sectors.count else { return nil }
        let line = linedefs[l]
        let sec = sectors[sidedefs[sd].sector]
        let otherSide = front ? line.back : line.front
        let other = otherSide.flatMap { $0 < sidedefs.count ? sidedefs[$0].sector : nil }.flatMap { $0 < sectors.count ? sectors[$0] : nil }
        guard let back = other else {
            // One-sided wall (only the middle is drawn).
            return line.flags.contains(.lowerUnpegged) ? sec.floorHeight + th : sec.ceilingHeight
        }
        switch part {
        case .upper:
            return line.flags.contains(.upperUnpegged) ? sec.ceilingHeight : back.ceilingHeight + th
        case .lower:
            return line.flags.contains(.lowerUnpegged) ? sec.ceilingHeight : back.floorHeight
        case .middle:
            let openBottom = max(sec.floorHeight, back.floorHeight), openTop = min(sec.ceilingHeight, back.ceilingHeight)
            return line.flags.contains(.lowerUnpegged) ? openBottom + th : openTop
        }
    }

    /// Y offset for `target` so its texture continues vertically from `source` (same texture).
    /// Tiled parts are wrapped into 0..<height; a two-sided middle doesn't tile, so it isn't.
    public func alignedY(from source: SurfaceRef, to target: SurfaceRef, textureHeight: ((String) -> Int?)?) -> Int? {
        guard let textureHeight, let tex = texture(of: source), let h = textureHeight(tex), h > 0,
              let ss = sidedefIndex(source), let rs = textureReference(of: source, textureHeight: h),
              let tt = texture(of: target), let th = textureHeight(tt), th > 0,
              let rt = textureReference(of: target, textureHeight: th) else { return nil }
        let y = sidedefs[ss].yOffset + rs - rt
        if case let .wall(l, _, .middle) = target, linedefs[l].isTwoSided { return y }
        return ((y % h) + h) % h
    }
}
