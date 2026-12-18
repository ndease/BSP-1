import Foundation

public enum DoorKey: String, CaseIterable, Sendable {
    case none, blue, yellow, red
}

public enum DoorBehavior: String, CaseIterable, Sendable {
    case openWaitClose, stayOpen
}

/// Everything needed to turn a sector into a working vanilla door.
public struct DoorStyle: Hashable, Sendable {
    public var face: String = "BIGDOOR2"
    public var track: String = "DOORTRAK"
    public var key: DoorKey = .none
    public var behavior: DoorBehavior = .openWaitClose
    public var fast: Bool = false
    /// Insert Door: thickness of the carved door sector.
    public var depth: Int = 16
    /// Remote doors open from a switch (or walk-over line) elsewhere instead of by pressing the
    /// door: their faces get no action, and the door sector gets `tag`.
    public var remote: Bool = false
    /// Remote doors: whether the switch works every time (SR) or once (S1).
    public var switchRepeats: Bool = false
    /// Remote doors: the tag shared by the door sector and its switch. Set when building.
    public var tag: Int = 0

    public init() {}

    /// Vanilla has only one kind of keyed remote door: it opens fast and stays open.
    public var remoteKeyedIsFixed: Bool { remote && key != .none }

    /// The switch line's special for a remote door (the door's own faces get none).
    public var switchSpecial: Int {
        let r = switchRepeats
        switch key {
        case .blue: return r ? 99 : 133
        case .red: return r ? 134 : 135
        case .yellow: return r ? 136 : 137
        case .none:
            switch (behavior, fast) {
            case (.openWaitClose, false): return r ? 63 : 29
            case (.openWaitClose, true): return r ? 114 : 111
            case (.stayOpen, false): return r ? 61 : 103
            case (.stayOpen, true): return r ? 115 : 112
            }
        }
    }

    /// The special the editor puts on the line that opens the door: the faces for a door you
    /// press, the switch for a remote one.
    public var activatingSpecial: Int { remote ? switchSpecial : special }

    /// Vanilla linedef special for this combination (fast keyed doors don't exist in vanilla).
    public var special: Int {
        switch (key, behavior) {
        case (.none, .openWaitClose): return fast ? 117 : 1
        case (.none, .stayOpen): return fast ? 118 : 31
        case (.blue, .openWaitClose): return 26
        case (.blue, .stayOpen): return 32
        case (.yellow, .openWaitClose): return 27
        case (.yellow, .stayOpen): return 34
        case (.red, .openWaitClose): return 28
        case (.red, .stayOpen): return 33
        }
    }

    /// Classic jamb textures that signal which key opens the door.
    public static func keyTrack(_ key: DoorKey) -> String? {
        switch key {
        case .none: return nil
        case .blue: return "DOORBLU"
        case .yellow: return "DOORYEL"
        case .red: return "DOORRED"
        }
    }
}

public enum DoorError: Error, LocalizedError, Equatable {
    case notTwoSided
    case noWalls
    case noNeighbours
    case tooThin

    public var errorDescription: String? {
        switch self {
        case .notTwoSided: return "Pick a two-sided line that spans a doorway."
        case .noWalls: return "The line needs a wall at each end for the door jambs."
        case .noNeighbours: return "A door sector must touch at least one other sector."
        case .tooThin: return "The walls beside this line are too short for that door depth."
        }
    }
}

extension MapData {

    /// Converts sector `s` into a door: closes it, puts door faces on the sides that face
    /// neighbouring sectors (with the action special) and tracks on the jambs.
    /// `textureWidth` lets the door face be centred on its line.
    @discardableResult
    public mutating func makeDoor(sector s: Int, style: DoorStyle, textureWidth: (String) -> Int? = { _ in nil }) throws -> Int {
        guard s < sectors.count else { throw DoorError.noNeighbours }
        var faces = 0
        let track = style.track
        for l in linedefs.indices {
            let fs = frontSector(of: l), bs = backSector(of: l)
            guard fs == s || bs == s else { continue }
            if let fs, let bs, fs != bs {
                // The door sector must be on the back so the DR action opens it.
                if fs == s { flip(linedefs: [l]) }
                guard let outside = linedefs[l].front, let inside = linedefs[l].back else { continue }
                linedefs[l].special = style.remote ? 0 : style.special
                linedefs[l].tag = 0
                linedefs[l].flags.remove(.upperUnpegged)   // face travels with the door
                linedefs[l].flags.remove(.impassable)
                linedefs[l].flags.insert(.twoSided)
                let len = length(of: l)
                var x = 0
                if let w = textureWidth(style.face), w > 0 {
                    x = Int(((Double(w) - len) / 2).rounded())
                    x = ((x % w) + w) % w
                }
                sidedefs[outside].upper = style.face
                sidedefs[outside].xOffset = x
                sidedefs[outside].yOffset = 0
                sidedefs[inside].upper = style.face
                sidedefs[inside].xOffset = x
                sidedefs[inside].yOffset = 0
                if sidedefs[outside].lower == "-" { sidedefs[outside].lower = track }
                faces += 1
            } else if (fs == s && bs == nil) || (bs == s && fs == nil) {
                // Jamb
                if fs == nil { flip(linedefs: [l]) }
                guard let side = linedefs[l].front else { continue }
                sidedefs[side].middle = track
                sidedefs[side].xOffset = 0
                sidedefs[side].yOffset = 0
                linedefs[l].flags.insert(.lowerUnpegged)  // tracks stay put while the door moves
            }
        }
        guard faces > 0 else { throw DoorError.noNeighbours }
        sectors[s].ceilingHeight = sectors[s].floorHeight
        sectors[s].special = 0
        sectors[s].tag = style.remote ? style.tag : 0
        return faces
    }

    /// Carves a door of `style.depth` units centred on two-sided linedef `l` (which must span a passage
    /// between two walls), then makes it a door. Returns the new door sector.
    @discardableResult
    public mutating func insertDoor(at l: Int, style: DoorStyle, defaults: EditDefaults = EditDefaults(),
                                    textureWidth: (String) -> Int? = { _ in nil }) throws -> Int {
        guard l < linedefs.count, linedefs[l].front != nil, linedefs[l].back != nil else { throw DoorError.notTwoSided }
        let a = start(of: l), b = end(of: l)
        let dir = (b - a).normalized
        let n = Vec2(dir.y, -dir.x)            // points to the front side
        let d = Double(max(4, style.depth)) / 2
        let original = self

        // Each corner must sit on a wall connected to the line's endpoints.
        func wallPoint(from v: Int, _ p: Vec2) -> (line: Int, point: Vec2)? {
            for w in linedefs.indices where w != l {
                let lw = linedefs[w]
                guard lw.v1 == v || lw.v2 == v else { continue }
                let wa = start(of: w), wb = end(of: w)
                let t = Geo.projection(p, a: wa, b: wb)
                guard t > 0.0001, t < 0.9999 else { continue }
                let onWall = wa + (wb - wa) * t
                if onWall.distance(to: p) < 1.5 {
                    return (w, Vec2(onWall.x.rounded(), onWall.y.rounded()))
                }
            }
            return nil
        }
        let v1 = linedefs[l].v1, v2 = linedefs[l].v2
        guard let w1 = wallPoint(from: v1, a + n * d), let w2 = wallPoint(from: v2, b + n * d),
              let w3 = wallPoint(from: v1, a - n * d), let w4 = wallPoint(from: v2, b - n * d) else {
            // Distinguish "no walls at all" from "walls too short".
            let hasWalls = linedefs.indices.contains { $0 != l && (linedefs[$0].v1 == v1 || linedefs[$0].v2 == v1) && linedefs[$0].back == nil }
            throw hasWalls ? DoorError.tooThin : DoorError.noWalls
        }

        // Split the walls first so the drawn lines meet exact vertices.
        var corners: [Vec2] = []
        for (w, p) in [w1, w2, w3, w4] {
            // Line indices may shift as we split; re-find the wall that contains p.
            if let idx = linedefs.indices.first(where: { Geo.distance(p, segmentFrom: start(of: $0), to: end(of: $0)) < 1.0 && $0 != l }) {
                corners.append(vertices[splitLinedef(idx, at: p)].point)
            } else {
                _ = w
                corners.append(p)
            }
        }
        draw(path: [corners[0], corners[1]], closed: false, defaults: defaults)
        draw(path: [corners[2], corners[3]], closed: false, defaults: defaults)

        // Merge the two strip halves by removing the original line.
        let mid = (a + b) / 2
        guard let s1 = sector(at: mid + n * (d / 2)), let s2 = sector(at: mid - n * (d / 2)),
              let line = linedef(between: v1, v2) else {
            self = original
            throw DoorError.noWalls
        }
        if s1 != s2 {
            for i in sidedefs.indices where sidedefs[i].sector == s2 { sidedefs[i].sector = s1 }
        }
        linedefs.remove(at: line)
        removeUnusedSidedefs()
        removeUnusedSectors()
        compiled = nil
        guard let door = sector(at: mid) else { self = original; throw DoorError.noWalls }
        do {
            try makeDoor(sector: door, style: style, textureWidth: textureWidth)
        } catch {
            self = original
            throw error
        }
        return door
    }
}

extension MapData {
    /// Makes line `l` the switch for remote doors tagged `tag`.
    public mutating func makeDoorSwitch(_ l: Int, special: Int, tag: Int) {
        guard l < linedefs.count else { return }
        linedefs[l].special = special
        linedefs[l].tag = tag
    }
}
