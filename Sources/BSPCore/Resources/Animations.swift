import Foundation

/// Vanilla texture and flat animations (the hard-coded table from p_spec.c). As in the game, a
/// sequence is every texture/flat between its first and last name in resource order, so PWADs
/// can add frames by placing them in between. Each frame shows for 8 tics (35 tics a second).
public struct TextureAnimations: Sendable {
    public static let ticsPerFrame = 8

    static let flatRanges: [(String, String)] = [
        ("NUKAGE1", "NUKAGE3"), ("FWATER1", "FWATER4"), ("SWATER1", "SWATER4"), ("LAVA1", "LAVA4"),
        ("BLOOD1", "BLOOD3"), ("RROCK05", "RROCK08"), ("SLIME01", "SLIME04"), ("SLIME05", "SLIME08"),
        ("SLIME09", "SLIME12"),
    ]
    static let textureRanges: [(String, String)] = [
        ("BLODGR1", "BLODGR4"), ("SLADRIP1", "SLADRIP3"), ("BLODRIP1", "BLODRIP4"), ("FIREWALA", "FIREWALL"),
        ("GSTFONT1", "GSTFONT3"), ("FIRELAV3", "FIRELAVA"), ("FIREMAG1", "FIREMAG3"), ("FIREBLU1", "FIREBLU2"),
        ("ROCKRED1", "ROCKRED3"), ("BFALL1", "BFALL4"), ("SFALL1", "SFALL4"), ("WFALL1", "WFALL4"),
        ("DBRAIN1", "DBRAIN4"),
    ]

    struct Member: Sendable { var frames: [String]; var index: Int }
    var flats: [String: Member] = [:]
    var walls: [String: Member] = [:]

    public init(resources: ResourceManager) {
        flats = Self.resolve(Self.flatRanges, order: resources.flatNames)
        walls = Self.resolve(Self.textureRanges, order: resources.textureNames)
    }

    static func resolve(_ ranges: [(String, String)], order: [String]) -> [String: Member] {
        var out: [String: Member] = [:]
        let pos = Dictionary(order.enumerated().map { ($1.uppercased(), $0) }, uniquingKeysWith: { a, _ in a })
        for (first, last) in ranges {
            guard let a = pos[first], let b = pos[last], b > a else { continue }
            let frames = Array(order[a...b]).map { $0.uppercased() }
            for (i, f) in frames.enumerated() { out[f] = Member(frames: frames, index: i) }
        }
        return out
    }

    public var isEmpty: Bool { flats.isEmpty && walls.isEmpty }

    public func isAnimated(_ name: String, flat: Bool) -> Bool { (flat ? flats : walls)[name.uppercased()] != nil }

    /// The picture shown in place of `name` at game tic `tic`.
    public func frame(of name: String, flat: Bool, tic: Int) -> String {
        guard let m = (flat ? flats : walls)[name.uppercased()] else { return name }
        return m.frames[(m.index + tic / Self.ticsPerFrame) % m.frames.count]
    }
}
