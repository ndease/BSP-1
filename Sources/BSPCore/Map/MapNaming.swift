import Foundation

/// How a game names its maps: Doom 1 style (E1M1–E4M9) or Doom 2 style (MAP01–MAP32).
///
/// Vanilla-style ports (Chocolate, Crispy, Boom, DSDA, Woof…) only ever reach maps named the
/// game's way, and UMAPINFO doesn't change that. A map called "POOP" in a released WAD is
/// never played, so the editor only creates and renames maps to these names.
public enum MapNaming: Sendable, Equatable {
    case episodes
    case maps

    /// The style a name is written in (E#M# or MAP##), or nil for any other name.
    public init?(mapName n: String) {
        let c = Array(n.uppercased())
        if c.count == 5, n.uppercased().hasPrefix("MAP"), c[3].isNumber, c[4].isNumber { self = .maps; return }
        if c.count == 4, c[0] == "E", c[1].isNumber, c[2] == "M", c[3].isNumber { self = .episodes; return }
        return nil
    }

    /// Every map name this game can play, in order.
    public var names: [String] {
        switch self {
        case .episodes: return (1...4).flatMap { e in (1...9).map { "E\(e)M\($0)" } }
        case .maps: return (1...32).map { String(format: "MAP%02d", $0) }
        }
    }

    public var example: String { self == .episodes ? "E1M1" : "MAP01" }
    public var range: String { self == .episodes ? "E1M1–E4M9" : "MAP01–MAP32" }
    public var gameName: String { self == .episodes ? "Doom 1" : "Doom 2" }

    /// Names allowed for a game; when the game isn't known, either style.
    public static func allowedNames(game: MapNaming?) -> [String] {
        game.map(\.names) ?? MapNaming.maps.names + MapNaming.episodes.names
    }

    /// Whether `name` is one this game can play.
    public static func isPlayable(_ name: String, game: MapNaming?) -> Bool {
        allowedNames(game: game).contains(name.uppercased())
    }

    /// The first allowed name not in `used`, or nil if every one is taken.
    public static func firstFree(game: MapNaming?, used: Set<String>) -> String? {
        allowedNames(game: game).first { !used.contains($0) }
    }
}

extension WadFile {
    /// The naming style of this WAD's maps (MAPxx wins if it somehow has both), or nil if it has
    /// no maps. For an IWAD this tells Doom 1 games (DOOM.WAD, freedoom1.wad) from Doom 2 ones.
    public var mapNaming: MapNaming? {
        let styles = DoomMapCodec.maps(in: self).compactMap { MapNaming(mapName: $0.name) }
        if styles.contains(.maps) { return .maps }
        return styles.contains(.episodes) ? .episodes : nil
    }
}

extension MapChecker {
    /// A warning when the game can't play a map's name: MAP01 in a Doom 1 game, E1M1 in a
    /// Doom 2 game, MAP45, or a custom name like POOP.
    public static func namingIssue(mapName: String, game: MapNaming?) -> MapIssue? {
        guard let game, !MapNaming.isPlayable(mapName, game: game) else { return nil }
        let why: String
        if let style = MapNaming(mapName: mapName), style != game {
            why = "\(mapName) is a \(style.gameName) map name"
        } else {
            why = "\(mapName) isn't a map the game can reach"
        }
        return MapIssue(severity: .warning,
                        message: "\(why): \(game.gameName) games only play \(game.range). Rename it (Map ▸ Rename Map…)",
                        targets: [.map])
    }
}
