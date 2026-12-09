import Foundation
import BSPCore

/// User preferences persisted in UserDefaults.
enum Preferences {
    private static let d = UserDefaults.standard

    static var iwadPath: String? {
        get { d.string(forKey: "iwadPath") ?? detectIWAD() }
        set { d.set(newValue, forKey: "iwadPath") }
    }

    static var sourcePortPath: String? {
        get { d.string(forKey: "sourcePortPath") ?? detectSourcePort() }
        set { d.set(newValue, forKey: "sourcePortPath") }
    }

    /// Paths the user explicitly chose (nil = auto-detect).
    static var explicitIWADPath: String? { d.string(forKey: "iwadPath") }
    static var explicitSourcePortPath: String? { d.string(forKey: "sourcePortPath") }

    /// Extra command-line arguments passed to the source port by PLAY.
    static var sourcePortArgs: String {
        get { d.string(forKey: "sourcePortArgs") ?? "" }
        set { d.set(newValue, forKey: "sourcePortArgs") }
    }

    /// 3D view: walk mode collides with walls like the player does. Off by default.
    static let collisions3DKey = "collisions3D"
    static var collisions3D: Bool {
        get { d.bool(forKey: collisions3DKey) }
        set { d.set(newValue, forKey: collisions3DKey) }
    }

    static var recentFiles: [String] {
        get { d.stringArray(forKey: "recentFiles") ?? [] }
        set { d.set(Array(newValue.prefix(12)), forKey: "recentFiles") }
    }

    static func noteRecent(_ url: URL) {
        var r = recentFiles.filter { $0 != url.path }
        r.insert(url.path, at: 0)
        recentFiles = r
    }

    static var defaultGrid: Int {
        get { let v = d.integer(forKey: "grid"); return v == 0 ? 32 : v }
        set { d.set(newValue, forKey: "grid") }
    }

    static let iwadSearchDirs: [String] = [
        "~/Documents/DOOM", "~/Documents/Doom", "~/DOOM", "~/Games/DOOM",
        "~/Library/Application Support/crispy-doom/iwads",
        "~/Library/Application Support/gzdoom", "~/Library/Application Support/uzdoom",
        "/Applications/GZDoom.app/Contents/MacOS", "/usr/local/share/games/doom", "/opt/homebrew/share/games/doom",
    ]

    static func detectIWADs() -> [URL] {
        var out: [URL] = []
        let fm = FileManager.default
        for dir in iwadSearchDirs {
            let path = (dir as NSString).expandingTildeInPath
            guard let items = try? fm.contentsOfDirectory(atPath: path) else { continue }
            for f in items where f.lowercased().hasSuffix(".wad") {
                let lower = f.lowercased()
                if ["doom2.wad", "doom.wad", "plutonia.wad", "tnt.wad", "freedoom2.wad", "freedoom1.wad", "doom2bfg.wad", "doom1.wad"].contains(lower) {
                    out.append(URL(fileURLWithPath: path).appendingPathComponent(f))
                }
            }
        }
        // De-duplicate (case-insensitive volumes list the same folder twice) and rank DOOM2 first.
        var seen = Set<String>()
        let order = ["doom2.wad", "doom.wad", "plutonia.wad", "tnt.wad", "freedoom2.wad", "freedoom1.wad", "doom2bfg.wad", "doom1.wad"]
        return out.filter { seen.insert($0.resolvingSymlinksInPath().path.lowercased()).inserted }
            .sorted { (order.firstIndex(of: $0.lastPathComponent.lowercased()) ?? 99) < (order.firstIndex(of: $1.lastPathComponent.lowercased()) ?? 99) }
    }

    static func detectIWAD() -> String? {
        let all = detectIWADs()
        return (all.first { $0.lastPathComponent.lowercased() == "doom2.wad" } ?? all.first)?.path
    }

    static let portCandidates = [
        "/opt/homebrew/bin/dsda-doom", "/opt/homebrew/bin/woof", "/opt/homebrew/bin/crispy-doom",
        "/opt/homebrew/bin/chocolate-doom", "/usr/local/bin/crispy-doom", "/usr/local/bin/dsda-doom",
        "/Applications/UZDoom.app/Contents/MacOS/uzdoom", "/Applications/GZDoom.app/Contents/MacOS/gzdoom",
    ]

    static func detectSourcePort() -> String? {
        portCandidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}
