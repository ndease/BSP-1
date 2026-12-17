import Foundation

public enum MapFormat: String, Sendable {
    case doom = "Doom"
    case hexen = "Hexen"
    case udmf = "UDMF"
}

public struct MapEntry: Hashable, Sendable, Identifiable {
    public var name: String
    public var markerIndex: Int
    public var format: MapFormat
    public var id: String { name }
}

public enum DoomMapCodec {
    public static let mapLumpOrder = ["THINGS", "LINEDEFS", "SIDEDEFS", "VERTEXES", "SEGS",
                                      "SSECTORS", "NODES", "SECTORS", "REJECT", "BLOCKMAP"]
    static let hexenExtra = ["BEHAVIOR", "SCRIPTS"]

    /// Finds map markers: any lump followed by THINGS or TEXTMAP.
    public static func maps(in wad: WadFile) -> [MapEntry] {
        var result: [MapEntry] = []
        var i = 0
        while i < wad.lumps.count - 1 {
            let next = wad.lumps[i + 1].name
            if next == "THINGS" {
                var format = MapFormat.doom
                let end = min(wad.lumps.count, i + 13)
                if wad.lumps[(i + 1)..<end].contains(where: { $0.name == "BEHAVIOR" }) { format = .hexen }
                result.append(MapEntry(name: wad.lumps[i].name, markerIndex: i, format: format))
                i += 1
            } else if next == "TEXTMAP" {
                result.append(MapEntry(name: wad.lumps[i].name, markerIndex: i, format: .udmf))
                i += 1
            } else {
                i += 1
            }
        }
        return result
    }

    /// Range of lumps belonging to a map (marker included).
    public static func lumpRange(of entry: MapEntry, in wad: WadFile) -> Range<Int> {
        var end = entry.markerIndex + 1
        if entry.format == .udmf {
            while end < wad.lumps.count {
                let n = wad.lumps[end].name
                end += 1
                if n == "ENDMAP" { break }
            }
        } else {
            let known = Set(mapLumpOrder + hexenExtra)
            while end < wad.lumps.count, known.contains(wad.lumps[end].name) { end += 1 }
        }
        return entry.markerIndex..<end
    }

    // MARK: Read

    public static func read(_ entry: MapEntry, from wad: WadFile) throws -> MapData {
        guard entry.format == .doom else { throw WadError.unsupportedMapFormat(entry.format.rawValue) }
        let range = lumpRange(of: entry, in: wad)
        var byName: [String: Data] = [:]
        for i in range.dropFirst() { byName[wad.lumps[i].name] = wad.lumps[i].data }

        var map = MapData(name: entry.name)

        if let d = byName["VERTEXES"] {
            let r = ByteReader(d)
            for i in 0..<(d.count / 4) {
                map.vertices.append(Vertex(x: Double(r.i16(at: i * 4)), y: Double(r.i16(at: i * 4 + 2))))
            }
        }
        if let d = byName["SECTORS"] {
            let r = ByteReader(d)
            for i in 0..<(d.count / 26) {
                let o = i * 26
                map.sectors.append(Sector(
                    floorHeight: Int(r.i16(at: o)), ceilingHeight: Int(r.i16(at: o + 2)),
                    floorTexture: r.string(at: o + 4, length: 8), ceilingTexture: r.string(at: o + 12, length: 8),
                    light: Int(r.i16(at: o + 20)), special: Int(r.i16(at: o + 22)), tag: Int(r.i16(at: o + 24))))
            }
        }
        if let d = byName["SIDEDEFS"] {
            let r = ByteReader(d)
            for i in 0..<(d.count / 30) {
                let o = i * 30
                map.sidedefs.append(Sidedef(
                    xOffset: Int(r.i16(at: o)), yOffset: Int(r.i16(at: o + 2)),
                    upper: r.string(at: o + 4, length: 8), lower: r.string(at: o + 12, length: 8),
                    middle: r.string(at: o + 20, length: 8),
                    sector: Int(r.u16(at: o + 28))))
            }
        }
        if let d = byName["LINEDEFS"] {
            let r = ByteReader(d)
            for i in 0..<(d.count / 14) {
                let o = i * 14
                let f = r.u16(at: o + 10), b = r.u16(at: o + 12)
                map.linedefs.append(Linedef(
                    v1: Int(r.u16(at: o)), v2: Int(r.u16(at: o + 2)),
                    flags: LinedefFlags(rawValue: Int(r.u16(at: o + 4))),
                    special: Int(r.u16(at: o + 6)), tag: Int(r.i16(at: o + 8)),
                    front: f == 0xFFFF ? nil : Int(f), back: b == 0xFFFF ? nil : Int(b)))
            }
        }
        if let d = byName["THINGS"] {
            let r = ByteReader(d)
            for i in 0..<(d.count / 10) {
                let o = i * 10
                map.things.append(Thing(
                    x: Double(r.i16(at: o)), y: Double(r.i16(at: o + 2)),
                    angle: Int(r.i16(at: o + 4)), type: Int(r.u16(at: o + 6)),
                    flags: ThingFlags(rawValue: Int(r.u16(at: o + 8)))))
            }
        }
        // Sanitize dangling references so the editor never indexes out of range.
        map.linedefs.removeAll { $0.v1 >= map.vertices.count || $0.v2 >= map.vertices.count }
        for i in map.linedefs.indices {
            if let f = map.linedefs[i].front, f >= map.sidedefs.count { map.linedefs[i].front = nil }
            if let b = map.linedefs[i].back, b >= map.sidedefs.count { map.linedefs[i].back = nil }
        }
        // Trailing vertices not used by any linedef are node-builder split points; keep them with the nodes.
        let maxUsed = map.linedefs.reduce(-1) { max($0, $1.v1, $1.v2) }
        var extra = Data()
        if maxUsed + 1 < map.vertices.count {
            var w = ByteWriter()
            for v in map.vertices[(maxUsed + 1)...] { w.i16(clamp16(v.x)); w.i16(clamp16(v.y)) }
            extra = w.data
            map.vertices.removeSubrange((maxUsed + 1)...)
        }
        if let segs = byName["SEGS"], let ss = byName["SSECTORS"], let nodes = byName["NODES"], !segs.isEmpty, !ss.isEmpty {
            map.compiled = CompiledNodes(segs: segs, subsectors: ss, nodes: nodes,
                                         reject: byName["REJECT"] ?? Data(), blockmap: byName["BLOCKMAP"] ?? Data(),
                                         extraVertices: extra)
        }
        return map
    }

    // MARK: Write

    public static func lumps(for map: MapData) -> [Lump] {
        var things = ByteWriter()
        for t in map.things {
            things.i16(clamp16(t.x)); things.i16(clamp16(t.y))
            things.i16(Int16(truncatingIfNeeded: t.angle)); things.u16(UInt16(truncatingIfNeeded: t.type))
            things.u16(UInt16(truncatingIfNeeded: t.flags.rawValue))
        }
        var lines = ByteWriter()
        for l in map.linedefs {
            lines.u16(UInt16(truncatingIfNeeded: l.v1)); lines.u16(UInt16(truncatingIfNeeded: l.v2))
            lines.u16(UInt16(truncatingIfNeeded: l.flags.rawValue))
            lines.u16(UInt16(truncatingIfNeeded: l.special)); lines.i16(Int16(truncatingIfNeeded: l.tag))
            lines.u16(l.front.map { UInt16(truncatingIfNeeded: $0) } ?? 0xFFFF)
            lines.u16(l.back.map { UInt16(truncatingIfNeeded: $0) } ?? 0xFFFF)
        }
        var sides = ByteWriter()
        for s in map.sidedefs {
            sides.i16(Int16(truncatingIfNeeded: s.xOffset)); sides.i16(Int16(truncatingIfNeeded: s.yOffset))
            sides.string(s.upper, length: 8); sides.string(s.lower, length: 8); sides.string(s.middle, length: 8)
            sides.u16(UInt16(truncatingIfNeeded: s.sector))
        }
        var verts = ByteWriter()
        for v in map.vertices { verts.i16(clamp16(v.x)); verts.i16(clamp16(v.y)) }
        if let extra = map.compiled?.extraVertices { verts.data.append(extra) }
        var secs = ByteWriter()
        for s in map.sectors {
            secs.i16(Int16(truncatingIfNeeded: s.floorHeight)); secs.i16(Int16(truncatingIfNeeded: s.ceilingHeight))
            secs.string(s.floorTexture, length: 8); secs.string(s.ceilingTexture, length: 8)
            secs.i16(Int16(truncatingIfNeeded: s.light)); secs.i16(Int16(truncatingIfNeeded: s.special))
            secs.i16(Int16(truncatingIfNeeded: s.tag))
        }
        let c = map.compiled ?? CompiledNodes()
        return [
            Lump(name: map.name),
            Lump(name: "THINGS", data: things.data),
            Lump(name: "LINEDEFS", data: lines.data),
            Lump(name: "SIDEDEFS", data: sides.data),
            Lump(name: "VERTEXES", data: verts.data),
            Lump(name: "SEGS", data: c.segs),
            Lump(name: "SSECTORS", data: c.subsectors),
            Lump(name: "NODES", data: c.nodes),
            Lump(name: "SECTORS", data: secs.data),
            Lump(name: "REJECT", data: c.reject),
            Lump(name: "BLOCKMAP", data: c.blockmap),
        ]
    }

    /// Replaces (or appends) a map inside a WAD.
    public static func store(_ map: MapData, in wad: inout WadFile) {
        let newLumps = lumps(for: map)
        if let entry = maps(in: wad).first(where: { $0.name == map.name }) {
            let range = lumpRange(of: entry, in: wad)
            wad.lumps.replaceSubrange(range, with: newLumps)
        } else {
            wad.lumps.append(contentsOf: newLumps)
        }
    }

    /// Renames a map by renaming its marker lump. Returns false if there is no such map.
    @discardableResult
    public static func rename(mapNamed name: String, to newName: String, in wad: inout WadFile) -> Bool {
        guard let entry = maps(in: wad).first(where: { $0.name == name }) else { return false }
        wad.lumps[entry.markerIndex].name = Lump.normalize(newName)
        return true
    }

    public static func remove(mapNamed name: String, from wad: inout WadFile) {
        if let entry = maps(in: wad).first(where: { $0.name == name }) {
            wad.lumps.removeSubrange(lumpRange(of: entry, in: wad))
        }
    }

    @inline(__always) static func clamp16(_ v: Double) -> Int16 {
        Int16(max(-32768, min(32767, v.rounded())))
    }
}
