import Foundation

public struct MapIssue: Hashable, Sendable, Identifiable {
    public enum Severity: Int, Sendable, Comparable {
        case info, warning, error
        public static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }
    }
    public enum Target: Hashable, Sendable {
        case vertex(Int), linedef(Int), sector(Int), thing(Int), map
    }
    public var severity: Severity
    public var message: String
    public var targets: [Target]
    public var id: String { message + targets.map { "\($0)" }.joined() }
}

/// Fast static checks run continuously in the editor.
public enum MapChecker {
    public static func check(_ map: MapData, resources: ResourceManager?) -> [MapIssue] {
        var issues: [MapIssue] = []
        let res = (resources?.isEmpty ?? true) ? nil : resources

        // Player start
        if !map.things.contains(where: { $0.type == 1 }) {
            issues.append(MapIssue(severity: .error, message: "No Player 1 start", targets: [.map]))
        }

        // Linedefs
        var missingFront: [MapIssue.Target] = []
        var zeroLength: [MapIssue.Target] = []
        var missingTex: [MapIssue.Target] = []
        var unknownTex: [MapIssue.Target] = []
        var badTwoSided: [MapIssue.Target] = []
        func known(_ t: String) -> Bool { t == "-" || res == nil || res!.hasTexture(t) }

        for i in map.linedefs.indices {
            let l = map.linedefs[i]
            if l.v1 == l.v2 || map.length(of: i) < 0.01 { zeroLength.append(.linedef(i)); continue }
            guard let f = l.front else { missingFront.append(.linedef(i)); continue }
            let fs = map.sidedefs[f]
            if let b = l.back {
                let bs = map.sidedefs[b]
                if !l.flags.contains(.twoSided) { badTwoSided.append(.linedef(i)) }
                let fsec = map.sectors.indices.contains(fs.sector) ? map.sectors[fs.sector] : nil
                let bsec = map.sectors.indices.contains(bs.sector) ? map.sectors[bs.sector] : nil
                if let fsec, let bsec {
                    let sky = fsec.ceilingTexture == "F_SKY1" && bsec.ceilingTexture == "F_SKY1"
                    if fsec.floorHeight < bsec.floorHeight && fs.lower == "-" { missingTex.append(.linedef(i)) }
                    if bsec.floorHeight < fsec.floorHeight && bs.lower == "-" { missingTex.append(.linedef(i)) }
                    if !sky && fsec.ceilingHeight > bsec.ceilingHeight && fs.upper == "-" { missingTex.append(.linedef(i)) }
                    if !sky && bsec.ceilingHeight > fsec.ceilingHeight && bs.upper == "-" { missingTex.append(.linedef(i)) }
                }
                for t in [fs.upper, fs.lower, fs.middle, bs.upper, bs.lower, bs.middle] where !known(t) {
                    unknownTex.append(.linedef(i)); break
                }
            } else {
                if fs.middle == "-" { missingTex.append(.linedef(i)) }
                if !known(fs.middle) || !known(fs.upper) || !known(fs.lower) { unknownTex.append(.linedef(i)) }
            }
        }
        if !zeroLength.isEmpty { issues.append(MapIssue(severity: .error, message: "\(zeroLength.count) zero-length linedef(s)", targets: zeroLength)) }
        if !missingFront.isEmpty { issues.append(MapIssue(severity: .error, message: "\(missingFront.count) linedef(s) without a front side", targets: missingFront)) }
        if !missingTex.isEmpty { issues.append(MapIssue(severity: .warning, message: "\(Set(missingTex).count) linedef(s) missing textures", targets: Array(Set(missingTex)))) }
        if !unknownTex.isEmpty { issues.append(MapIssue(severity: .warning, message: "\(unknownTex.count) linedef(s) use unknown textures", targets: unknownTex)) }
        if !badTwoSided.isEmpty { issues.append(MapIssue(severity: .warning, message: "\(badTwoSided.count) two-sided line(s) missing the 2S flag", targets: badTwoSided)) }

        // Sectors
        var inverted: [MapIssue.Target] = []
        var unknownFlat: [MapIssue.Target] = []
        for (i, s) in map.sectors.enumerated() {
            if s.ceilingHeight < s.floorHeight { inverted.append(.sector(i)) }
            if let res, (!res.hasFlat(s.floorTexture) || (!res.hasFlat(s.ceilingTexture) && s.ceilingTexture != "F_SKY1")) {
                unknownFlat.append(.sector(i))
            }
        }
        if !inverted.isEmpty { issues.append(MapIssue(severity: .error, message: "\(inverted.count) sector(s) with ceiling below floor", targets: inverted)) }
        if !unknownFlat.isEmpty { issues.append(MapIssue(severity: .warning, message: "\(unknownFlat.count) sector(s) use unknown flats", targets: unknownFlat)) }

        let used = Set(map.sidedefs.map(\.sector))
        let unused = map.sectors.indices.filter { !used.contains($0) }.map { MapIssue.Target.sector($0) }
        if !unused.isEmpty { issues.append(MapIssue(severity: .info, message: "\(unused.count) unused sector(s)", targets: unused)) }

        // Unclosed sectors: every vertex of a sector's boundary must have balanced in/out edges.
        var unclosed: [MapIssue.Target] = []
        var balance: [Int: [Int: Int]] = [:]
        for i in map.linedefs.indices {
            let l = map.linedefs[i]
            if let s = map.frontSector(of: i) { balance[s, default: [:]][l.v1, default: 0] += 1; balance[s, default: [:]][l.v2, default: 0] -= 1 }
            if let s = map.backSector(of: i) { balance[s, default: [:]][l.v2, default: 0] += 1; balance[s, default: [:]][l.v1, default: 0] -= 1 }
        }
        for (s, verts) in balance where verts.values.contains(where: { $0 != 0 }) { unclosed.append(.sector(s)) }
        if !unclosed.isEmpty { issues.append(MapIssue(severity: .error, message: "\(unclosed.count) unclosed sector(s)", targets: unclosed.sorted { "\($0)" < "\($1)" })) }

        // Things in the void
        var voidThings: [MapIssue.Target] = []
        if !map.linedefs.isEmpty {
            for (i, t) in map.things.enumerated() where map.sector(at: t.point) == nil { voidThings.append(.thing(i)) }
        }
        if !voidThings.isEmpty { issues.append(MapIssue(severity: .warning, message: "\(voidThings.count) thing(s) outside the map", targets: voidThings)) }

        // Unknown thing types
        let unknownThings = map.things.indices.filter { GameConfig.thingsByType[map.things[$0].type] == nil }.map { MapIssue.Target.thing($0) }
        if !unknownThings.isEmpty { issues.append(MapIssue(severity: .info, message: "\(unknownThings.count) thing(s) of unknown type", targets: unknownThings)) }

        issues += vanillaLimits(map, resources: res)
        return issues.sorted { $0.severity > $1.severity }
    }

    // MARK: - Vanilla limits

    /// Static limits of the original Doom executable. Limit-removing ports (Crispy, DSDA, Woof,
    /// GZDoom…) lift most of these, so they are warnings rather than errors unless vanilla crashes
    /// and nothing else would.
    public static func vanillaLimits(_ map: MapData, resources res: ResourceManager?) -> [MapIssue] {
        var issues: [MapIssue] = []
        func limit(_ what: String, _ count: Int, _ max: Int, _ why: String) {
            if count > max {
                issues.append(MapIssue(severity: .warning, message: "Vanilla limit: \(count) \(what) (max \(max)) — \(why)", targets: [.map]))
            }
        }
        // Map lumps store indices as signed 16-bit numbers.
        limit("vertices", map.vertices.count + (map.compiled.map { $0.extraVertices.count / 4 } ?? 0), 32767, "indices overflow")
        limit("linedefs", map.linedefs.count, 32767, "indices overflow")
        limit("sidedefs", map.sidedefs.count, 32767, "indices overflow")
        limit("sectors", map.sectors.count, 32767, "indices overflow")
        if let c = map.compiled {
            limit("segs", c.segs.count / 12, 32767, "subsector seg index overflows")
            limit("nodes", c.nodes.count / 28, 32767, "child index clashes with the subsector flag")
            limit("subsectors", c.subsectors.count / 4, 32767, "child index overflows")
            if c.blockmap.count / 2 > 32767 {
                issues.append(MapIssue(severity: .warning,
                    message: "Vanilla limit: BLOCKMAP is \(c.blockmap.count / 1024) KB — offsets past 64 KB wrap and crash vanilla; shrink or split the map",
                    targets: [.map]))
            }
        }

        // MAXLINEANIMS: more than 64 scrolling walls overflows a fixed array at level start.
        let scrollers = map.linedefs.indices.filter { map.linedefs[$0].special == 48 }
        if scrollers.count > 64 {
            issues.append(MapIssue(severity: .error, message: "Vanilla limit: \(scrollers.count) scrolling walls (max 64) — crashes on level start",
                                   targets: scrollers.map { .linedef($0) }))
        }

        // MAXPLATS / MAXCEILINGS: one trigger moving more than 30 sectors overflows the active list.
        let platSpecials: Set<Int> = [10, 14, 15, 20, 21, 22, 47, 53, 62, 66, 67, 68, 87, 88, 95, 120, 121, 122, 123]
        var sectorsByTag: [Int: Int] = [:]
        for s in map.sectors where s.tag != 0 { sectorsByTag[s.tag, default: 0] += 1 }
        var overPlats: [MapIssue.Target] = [], overCeilings: [MapIssue.Target] = []
        for i in map.linedefs.indices {
            let l = map.linedefs[i]
            guard l.special != 0, l.tag != 0, let n = sectorsByTag[l.tag], n > 30 else { continue }
            let cat = GameConfig.lineSpecial(l.special).category
            if platSpecials.contains(l.special) { overPlats.append(.linedef(i)) }
            else if cat == "Ceiling" || cat == "Crusher" { overCeilings.append(.linedef(i)) }
        }
        if !overPlats.isEmpty { issues.append(MapIssue(severity: .error, message: "Vanilla limit: \(overPlats.count) lift trigger(s) move more than 30 sectors — \"P_AddActivePlat: no more plats!\"", targets: overPlats)) }
        if !overCeilings.isEmpty { issues.append(MapIssue(severity: .warning, message: "Vanilla limit: \(overCeilings.count) ceiling trigger(s) move more than 30 sectors — extra sectors won't move", targets: overCeilings)) }

        // Features vanilla doesn't have.
        let boomLines = map.linedefs.indices.filter { GameConfig.lineSpecialsByID[map.linedefs[$0].special] == nil }
        if !boomLines.isEmpty { issues.append(MapIssue(severity: .info, message: "\(boomLines.count) line(s) use non-vanilla specials (Boom/MBF)", targets: boomLines.map { .linedef($0) })) }
        let boomSectors = map.sectors.indices.filter { map.sectors[$0].special > 17 }
        if !boomSectors.isEmpty { issues.append(MapIssue(severity: .info, message: "\(boomSectors.count) sector(s) use non-vanilla types (Boom/MBF)", targets: boomSectors.map { .sector($0) })) }
        let boomThings = map.things.indices.filter { map.things[$0].flags.rawValue & 0xE0 != 0 }
        if !boomThings.isEmpty { issues.append(MapIssue(severity: .info, message: "\(boomThings.count) thing(s) use Boom/MBF flags", targets: boomThings.map { .thing($0) })) }

        // Medusa effect: a multi-patch texture on a two-sided middle renders as garbage in vanilla.
        if let res {
            var medusa: [MapIssue.Target] = []
            for i in map.linedefs.indices where map.linedefs[i].isTwoSided {
                let l = map.linedefs[i]
                for sd in [l.front, l.back].compactMap({ $0 }) where sd < map.sidedefs.count {
                    let t = map.sidedefs[sd].middle
                    if t != "-", let def = res.textureDefs[t.uppercased()], def.patches.count > 1 { medusa.append(.linedef(i)); break }
                }
            }
            if !medusa.isEmpty { issues.append(MapIssue(severity: .warning, message: "\(medusa.count) two-sided line(s) with multi-patch middle textures (Medusa effect in vanilla)", targets: medusa)) }
        }
        return issues
    }
}

// MARK: - Render limits

extension MapChecker {
    /// Issues for a render-limit estimate: an error when a view would crash vanilla, a warning
    /// when it gets within 10% of a limit.
    public static func renderLimitIssues(_ r: RenderLimits.Report) -> [MapIssue] {
        var issues: [MapIssue] = []
        func at(_ s: RenderLimits.Sample) -> String {
            String(format: "at (%d, %d) facing %d°", Int(s.point.x), Int(s.point.y), Int(s.angle))
        }
        func check(_ s: RenderLimits.Sample?, _ value: (RenderLimits.Sample) -> Int, _ limit: Int, _ what: String, crash: String, near: String) {
            guard let s else { return }
            let v = value(s)
            let hot = r.samples.filter { value($0) > limit }
            if v > limit {
                let sectors = Array(Set(hot.map(\.sector))).sorted().map { MapIssue.Target.sector($0) }
                issues.append(MapIssue(severity: .error,
                    message: "Vanilla limit: ~\(v) \(what) \(at(s)) (max \(limit)) — \(crash). \(hot.count) spot(s) over",
                    targets: sectors.isEmpty ? [.sector(s.sector)] : sectors))
            } else if v * 10 > limit * 9 {
                issues.append(MapIssue(severity: .warning,
                    message: "Vanilla limit: ~\(v) \(what) \(at(s)) (max \(limit)) — \(near)",
                    targets: [.sector(s.sector)]))
            }
        }
        check(r.worstVisplanes, \.visplanes, RenderLimits.maxVisplanes, "visplanes",
              crash: "\"R_FindPlane: no more visplanes\" crash", near: "close to the visplane overflow crash")
        check(r.worstDrawsegs, \.drawsegs, RenderLimits.maxDrawsegs, "drawsegs",
              crash: "walls past the limit aren't drawn (HOM)", near: "close to the drawseg limit")
        check(r.worstOpenings, \.openings, RenderLimits.maxOpenings, "openings",
              crash: "\"R_DrawPlanes: opening overflow\" crash", near: "close to the opening limit")
        return issues
    }
}
