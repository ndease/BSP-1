import Foundation

public struct Vertex: Hashable, Sendable, Codable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
    public var point: Vec2 { Vec2(x, y) }
}

public struct LinedefFlags: OptionSet, Hashable, Sendable, Codable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let impassable    = LinedefFlags(rawValue: 0x0001)
    public static let blockMonsters = LinedefFlags(rawValue: 0x0002)
    public static let twoSided      = LinedefFlags(rawValue: 0x0004)
    public static let upperUnpegged = LinedefFlags(rawValue: 0x0008)
    public static let lowerUnpegged = LinedefFlags(rawValue: 0x0010)
    public static let secret        = LinedefFlags(rawValue: 0x0020)
    public static let blockSound    = LinedefFlags(rawValue: 0x0040)
    public static let hidden        = LinedefFlags(rawValue: 0x0080)
    public static let mapped        = LinedefFlags(rawValue: 0x0100)

    public static let all: [(LinedefFlags, String, String)] = [
        (.impassable, "Impassable", "IMP"),
        (.blockMonsters, "Block Monsters", "BLK"),
        (.twoSided, "Two Sided", "2S"),
        (.upperUnpegged, "Upper Unpegged", "UPU"),
        (.lowerUnpegged, "Lower Unpegged", "LOU"),
        (.secret, "Secret (map as 1S)", "SEC"),
        (.blockSound, "Block Sound", "SND"),
        (.hidden, "Not on Automap", "HID"),
        (.mapped, "Already Mapped", "MAP"),
    ]
}

public struct ThingFlags: OptionSet, Hashable, Sendable, Codable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let easy        = ThingFlags(rawValue: 0x0001)
    public static let medium      = ThingFlags(rawValue: 0x0002)
    public static let hard        = ThingFlags(rawValue: 0x0004)
    public static let ambush      = ThingFlags(rawValue: 0x0008)
    public static let multiplayer = ThingFlags(rawValue: 0x0010)
    // Boom
    public static let notDeathmatch = ThingFlags(rawValue: 0x0020)
    public static let notCoop       = ThingFlags(rawValue: 0x0040)
    // MBF
    public static let friendly      = ThingFlags(rawValue: 0x0080)

    public static let all: [(ThingFlags, String, String)] = [
        (.easy, "Skill 1–2", "EZ"),
        (.medium, "Skill 3", "MD"),
        (.hard, "Skill 4–5", "HD"),
        (.ambush, "Ambush", "AMB"),
        (.multiplayer, "Multiplayer Only", "MP"),
        (.notDeathmatch, "Not in DM", "!DM"),
        (.notCoop, "Not in Coop", "!CO"),
        (.friendly, "Friendly", "FRN"),
    ]
}

public struct Linedef: Hashable, Sendable, Codable {
    public var v1: Int
    public var v2: Int
    public var flags: LinedefFlags
    public var special: Int
    public var tag: Int
    public var front: Int?
    public var back: Int?

    public init(v1: Int, v2: Int, flags: LinedefFlags = [], special: Int = 0, tag: Int = 0, front: Int? = nil, back: Int? = nil) {
        self.v1 = v1; self.v2 = v2; self.flags = flags
        self.special = special; self.tag = tag
        self.front = front; self.back = back
    }

    public var isTwoSided: Bool { front != nil && back != nil }
}

public struct Sidedef: Hashable, Sendable, Codable {
    public var xOffset: Int
    public var yOffset: Int
    public var upper: String
    public var lower: String
    public var middle: String
    public var sector: Int

    public init(xOffset: Int = 0, yOffset: Int = 0, upper: String = "-", lower: String = "-", middle: String = "-", sector: Int) {
        self.xOffset = xOffset; self.yOffset = yOffset
        self.upper = upper; self.lower = lower; self.middle = middle
        self.sector = sector
    }
}

public struct Sector: Hashable, Sendable, Codable {
    public var floorHeight: Int
    public var ceilingHeight: Int
    public var floorTexture: String
    public var ceilingTexture: String
    public var light: Int
    public var special: Int
    public var tag: Int

    public init(floorHeight: Int = 0, ceilingHeight: Int = 128, floorTexture: String = "FLOOR4_8", ceilingTexture: String = "CEIL3_5", light: Int = 160, special: Int = 0, tag: Int = 0) {
        self.floorHeight = floorHeight; self.ceilingHeight = ceilingHeight
        self.floorTexture = floorTexture; self.ceilingTexture = ceilingTexture
        self.light = light; self.special = special; self.tag = tag
    }
}

public struct Thing: Hashable, Sendable, Codable {
    public var x: Double
    public var y: Double
    public var angle: Int
    public var type: Int
    public var flags: ThingFlags

    public init(x: Double, y: Double, angle: Int = 0, type: Int, flags: ThingFlags = [.easy, .medium, .hard]) {
        self.x = x; self.y = y; self.angle = angle; self.type = type; self.flags = flags
    }

    public var point: Vec2 { Vec2(x, y) }
}

/// Pre-built BSP data carried through unchanged when geometry has not been edited.
public struct CompiledNodes: Hashable, Sendable {
    public var segs: Data
    public var subsectors: Data
    public var nodes: Data
    public var reject: Data
    public var blockmap: Data
    /// Vertices created by the node builder (seg split points), appended after the map's own
    /// vertices in the VERTEXES lump. Raw vanilla format (x, y as i16 pairs).
    public var extraVertices: Data
    public init(segs: Data = Data(), subsectors: Data = Data(), nodes: Data = Data(), reject: Data = Data(), blockmap: Data = Data(), extraVertices: Data = Data()) {
        self.segs = segs; self.subsectors = subsectors; self.nodes = nodes
        self.reject = reject; self.blockmap = blockmap; self.extraVertices = extraVertices
    }
}

/// A complete Doom-format map.
public struct MapData: Hashable, Sendable {
    public var name: String
    public var vertices: [Vertex] = []
    public var linedefs: [Linedef] = []
    public var sidedefs: [Sidedef] = []
    public var sectors: [Sector] = []
    public var things: [Thing] = []
    /// Original node data from the WAD. Cleared whenever geometry changes.
    public var compiled: CompiledNodes?

    public init(name: String) { self.name = name }

    public var isEmpty: Bool { vertices.isEmpty && things.isEmpty }

    public func start(of l: Int) -> Vec2 { vertices[linedefs[l].v1].point }
    public func end(of l: Int) -> Vec2 { vertices[linedefs[l].v2].point }

    public func frontSector(of l: Int) -> Int? {
        guard let s = linedefs[l].front, s < sidedefs.count else { return nil }
        return sidedefs[s].sector
    }

    public func backSector(of l: Int) -> Int? {
        guard let s = linedefs[l].back, s < sidedefs.count else { return nil }
        return sidedefs[s].sector
    }

    public func length(of l: Int) -> Double { (end(of: l) - start(of: l)).length }

    public var bounds: Rect {
        var r = Rect.empty
        for v in vertices { r.include(v.point) }
        for t in things { r.include(t.point) }
        return r.isEmpty ? Rect(minX: -512, minY: -512, maxX: 512, maxY: 512) : r
    }
}
