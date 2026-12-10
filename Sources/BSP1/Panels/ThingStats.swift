import SwiftUI
import BSPCore

/// Single-player totals per skill level, to check a map's balance at a glance.
struct SkillBalanceSection: View {
    @ObservedObject var doc: EditorDocument
    @AppStorage("fold.skillBalance") private var open = true

    private static let rows: [ThingCategory] = [.monsters, .health, .ammo, .weapons, .powerups]
    private static let skills: [(ThingFlags, String, String)] = [
        (.easy, "EASY", "Skills 1–2 (I'm Too Young to Die, Hey, Not Too Rough)"),
        (.medium, "MED", "Skill 3 (Hurt Me Plenty)"),
        (.hard, "HARD", "Skills 4–5 (Ultra-Violence, Nightmare!)"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FoldHeader(title: "Skill Balance", open: $open)
                .help("Single-player totals for each skill level")
            if open { table }
        }
    }

    private var table: some View {
        let things = doc.map.things
        let single = things.filter { !$0.flags.contains(.multiplayer) }
        // counts[category][skill]
        var counts: [ThingCategory: [Int]] = [:]
        for t in single {
            let cat = GameConfig.thing(t.type).category
            guard Self.rows.contains(cat) else { continue }
            var row = counts[cat] ?? [0, 0, 0]
            for (i, s) in Self.skills.enumerated() where t.flags.contains(s.0) { row[i] += 1 }
            counts[cat] = row
        }
        let mpOnly = things.count - single.count
        let ambush = single.filter { $0.flags.contains(.ambush) && GameConfig.thing($0.type).category == .monsters }.count

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Spacer()
                ForEach(Self.skills, id: \.1) { s in
                    MicroLabel(s.1, color: Theme.textFaint, size: 8).frame(width: 50, alignment: .trailing).help(s.2)
                }
            }
            .frame(height: 16)
            ForEach(Self.rows, id: \.self) { cat in
                let row = counts[cat] ?? [0, 0, 0]
                HStack(spacing: 0) {
                    Circle().fill(Color(nsColor: cat.color)).frame(width: 5, height: 5).padding(.trailing, 6)
                    MicroLabel(cat.rawValue, color: Theme.textFaint).lineLimit(1)
                    Spacer(minLength: 4)
                    ForEach(0..<3, id: \.self) { i in
                        Text("\(row[i])").font(Theme.mono(11))
                            .foregroundStyle(row[i] == 0 ? Theme.textFaint : Theme.text)
                            .frame(width: 50, alignment: .trailing)
                    }
                }
                .frame(height: 18)
            }
            if mpOnly > 0 || ambush > 0 {
                Text([mpOnly > 0 ? "\(mpOnly) multiplayer-only thing\(mpOnly == 1 ? "" : "s") not counted" : nil,
                      ambush > 0 ? "\(ambush) monster\(ambush == 1 ? "" : "s") set to Ambush" : nil]
                        .compactMap { $0 }.joined(separator: " · "))
                    .font(Theme.mono(8)).foregroundStyle(Theme.textFaint)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }
        }
    }
}

/// Every thing type used in the map with its count; click a row to select them all.
struct ThingTypesSection: View {
    @ObservedObject var doc: EditorDocument
    @AppStorage("fold.thingTypes") private var open = true

    private struct Entry: Identifiable {
        var def: ThingDef
        var indices: [Int]
        var id: Int { def.type }
    }

    private var entries: [Entry] {
        var byType: [Int: [Int]] = [:]
        for (i, t) in doc.map.things.enumerated() { byType[t.type, default: []].append(i) }
        let order = Dictionary(uniqueKeysWithValues: ThingCategory.allCases.enumerated().map { ($1, $0) })
        return byType.map { Entry(def: GameConfig.thing($0.key), indices: $0.value) }
            .sorted {
                let a = order[$0.def.category] ?? 99, b = order[$1.def.category] ?? 99
                if a != b { return a < b }
                if $0.indices.count != $1.indices.count { return $0.indices.count > $1.indices.count }
                return $0.def.name < $1.def.name
            }
    }

    var body: some View {
        let list = entries
        VStack(alignment: .leading, spacing: 0) {
            FoldHeader(title: "On This Map", trailing: "\(list.count) type\(list.count == 1 ? "" : "s")", open: $open)
            if open {
                if list.isEmpty {
                    Text("No things yet.").font(Theme.mono(9)).foregroundStyle(Theme.textFaint)
                } else {
                    VStack(spacing: 1) {
                        ForEach(list) { e in row(e) }
                    }
                    Text("Click to select all of a type · ⇧-click to add to the selection")
                        .font(Theme.mono(8)).foregroundStyle(Theme.textFaint)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 6)
                }
            }
        }
    }

    private func row(_ e: Entry) -> some View {
        let all = Set(e.indices)
        let selected = doc.mode == .things && !all.isEmpty && all.isSubset(of: doc.selection)
        return TypeRow(def: e.def, count: e.indices.count, resources: doc.resources, selected: selected) { additive in
            select(all, additive: additive)
        }
        .contextMenu {
            Button("Select All \(e.def.name)") { select(all, additive: false) }
            Button("Select and Zoom To") { select(all, additive: false); doc.focusOnSelection() }
            Button("Use for New Things") { doc.noteThingType(e.def.type) }
        }
    }

    private func select(_ set: Set<Int>, additive: Bool) {
        if doc.mode != .things { doc.setMode(.things) }
        doc.selection = additive ? doc.selection.union(set) : set
    }
}

private struct TypeRow: View {
    var def: ThingDef
    var count: Int
    var resources: ResourceManager
    var selected: Bool
    var action: (_ additive: Bool) -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                Theme.canvas
                if let s = def.sprite, let img = ImageCache.shared.sprite(s, resources) {
                    Image(decorative: img, scale: 1).interpolation(.none).resizable()
                        .aspectRatio(contentMode: .fit).padding(2)
                } else {
                    Circle().stroke(Color(nsColor: def.category.color), lineWidth: 1).frame(width: 10, height: 10)
                }
            }
            .frame(width: 24, height: 24)
            .clipShape(RoundedRectangle(cornerRadius: 3))
            Text(def.name).font(Theme.mono(10, selected ? .semibold : .regular))
                .foregroundStyle(selected ? Theme.accent : Theme.text).lineLimit(1)
            Spacer(minLength: 4)
            Text("×\(count)").font(Theme.mono(10)).foregroundStyle(Theme.textDim)
        }
        .padding(.horizontal, 4).padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 4).fill(selected ? Theme.accent.opacity(0.12) : (hovering ? Theme.raised : .clear)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { action(NSEvent.modifierFlags.contains(.shift)) }
        .help("\(def.name) · #\(def.type)")
    }
}
