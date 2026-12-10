import Foundation

/// Find & Replace over a map: textures, flats, thing types, specials and tags.
public enum MapSearch {

    public enum Kind: String, CaseIterable, Sendable, Identifiable {
        case wallTexture = "Wall Texture"
        case flat = "Flat"
        case thingType = "Thing Type"
        case lineSpecial = "Line Special"
        case lineTag = "Line Tag"
        case sectorType = "Sector Type"
        case sectorTag = "Sector Tag"
        public var id: String { rawValue }

        public var target: Target {
            switch self {
            case .wallTexture, .lineSpecial, .lineTag: return .linedefs
            case .flat, .sectorType, .sectorTag: return .sectors
            case .thingType: return .things
            }
        }
        /// Texture and flat names are matched as text (with * and ? wildcards); the rest are numbers.
        public var isName: Bool { self == .wallTexture || self == .flat }
    }

    /// What a search returns: indices of linedefs, sectors or things.
    public enum Target: Sendable { case linedefs, sectors, things }

    public enum WallPart: String, CaseIterable, Sendable { case upper, middle, lower }

    public struct Query: Sendable {
        public var kind: Kind
        public var value: String
        /// Which wall parts a wall-texture search looks at.
        public var wallParts: Set<WallPart> = Set(WallPart.allCases)
        /// Which surfaces a flat search looks at.
        public var floors = true
        public var ceilings = true
        /// Limit the search to these objects (of the query's target), or nil for the whole map.
        public var within: Set<Int>?

        public init(kind: Kind, value: String) { self.kind = kind; self.value = value }

        /// The value as a number, for numeric kinds (nil if it isn't one).
        public var number: Int? { Int(value.trimmingCharacters(in: .whitespaces)) }
        public var isValid: Bool {
            let v = value.trimmingCharacters(in: .whitespaces)
            return kind.isName ? !v.isEmpty : number != nil
        }
    }

    // MARK: Matching

    /// Case-insensitive name match; `*` matches any run of characters, `?` any one.
    public static func nameMatches(_ name: String, pattern: String) -> Bool {
        let n = Array(name.uppercased()), p = Array(pattern.trimmingCharacters(in: .whitespaces).uppercased())
        if !p.contains("*") && !p.contains("?") { return n == p }
        // Iterative glob with backtracking on the last '*'.
        var i = 0, j = 0, star = -1, mark = 0
        while i < n.count {
            if j < p.count, p[j] == "?" || p[j] == n[i] { i += 1; j += 1 }
            else if j < p.count, p[j] == "*" { star = j; mark = i; j += 1 }
            else if star >= 0 { j = star + 1; mark += 1; i = mark }
            else { return false }
        }
        while j < p.count, p[j] == "*" { j += 1 }
        return j == p.count
    }

    private static func parts(of s: Sidedef, _ wanted: Set<WallPart>) -> [(WallPart, String)] {
        [(.upper, s.upper), (.middle, s.middle), (.lower, s.lower)].filter { wanted.contains($0.0) }
    }

    /// Indices of the objects (of `query.kind.target`) that match.
    public static func find(_ query: Query, in map: MapData) -> [Int] {
        guard query.isValid else { return [] }
        let pattern = query.value
        let num = query.number
        func allowed(_ i: Int) -> Bool { query.within?.contains(i) ?? true }

        switch query.kind {
        case .wallTexture:
            return map.linedefs.indices.filter { l in
                guard allowed(l) else { return false }
                return [map.linedefs[l].front, map.linedefs[l].back].compactMap { $0 }.contains { s in
                    parts(of: map.sidedefs[s], query.wallParts).contains { nameMatches($0.1, pattern: pattern) }
                }
            }
        case .flat:
            return map.sectors.indices.filter { i in
                guard allowed(i) else { return false }
                let s = map.sectors[i]
                return (query.floors && nameMatches(s.floorTexture, pattern: pattern))
                    || (query.ceilings && nameMatches(s.ceilingTexture, pattern: pattern))
            }
        case .thingType:
            return map.things.indices.filter { allowed($0) && map.things[$0].type == num }
        case .lineSpecial:
            return map.linedefs.indices.filter { allowed($0) && map.linedefs[$0].special == num }
        case .lineTag:
            return map.linedefs.indices.filter { allowed($0) && map.linedefs[$0].tag == num }
        case .sectorType:
            return map.sectors.indices.filter { allowed($0) && map.sectors[$0].special == num }
        case .sectorTag:
            return map.sectors.indices.filter { allowed($0) && map.sectors[$0].tag == num }
        }
    }

    // MARK: Replacing

    /// Replaces every match with `replacement` and returns how many values changed (each wall
    /// part, floor or ceiling counts once). Names are upper-cased and cut to 8 characters.
    /// Returns 0 and changes nothing if the query or replacement isn't valid.
    @discardableResult
    public static func replace(_ query: Query, with replacement: String, in map: inout MapData) -> Int {
        guard query.isValid else { return 0 }
        let hits = find(query, in: map)
        guard !hits.isEmpty else { return 0 }
        var changed = 0

        if query.kind.isName {
            let name = String(replacement.trimmingCharacters(in: .whitespaces).uppercased().prefix(8))
            guard !name.isEmpty else { return 0 }
            func swap(_ s: inout String) {
                if nameMatches(s, pattern: query.value), s != name { s = name; changed += 1 }
            }
            if query.kind == .wallTexture {
                var sides = Set<Int>()
                for l in hits { for s in [map.linedefs[l].front, map.linedefs[l].back].compactMap({ $0 }) { sides.insert(s) } }
                for s in sides {
                    if query.wallParts.contains(.upper) { swap(&map.sidedefs[s].upper) }
                    if query.wallParts.contains(.middle) { swap(&map.sidedefs[s].middle) }
                    if query.wallParts.contains(.lower) { swap(&map.sidedefs[s].lower) }
                }
            } else {
                for i in hits {
                    if query.floors { swap(&map.sectors[i].floorTexture) }
                    if query.ceilings { swap(&map.sectors[i].ceilingTexture) }
                }
            }
            return changed
        }

        guard let n = Int(replacement.trimmingCharacters(in: .whitespaces)), n != query.number else { return 0 }
        for i in hits {
            switch query.kind {
            case .thingType: map.things[i].type = n
            case .lineSpecial: map.linedefs[i].special = n
            case .lineTag: map.linedefs[i].tag = n
            case .sectorType: map.sectors[i].special = n
            case .sectorTag: map.sectors[i].tag = n
            case .wallTexture, .flat: break
            }
            changed += 1
        }
        return changed
    }
}
