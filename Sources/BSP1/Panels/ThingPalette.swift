import SwiftUI
import BSPCore

/// Drag payload for a thing type. Plain text keeps the drag in-process and simple; the
/// prefix stops ordinary text dropped on the map from being read as a thing.
enum ThingDrag {
    static let prefix = "bsp1-thing:"
    static func payload(_ type: Int) -> String { prefix + String(type) }
    static func type(from string: String?) -> Int? {
        guard let s = string, s.hasPrefix(prefix) else { return nil }
        return Int(s.dropFirst(prefix.count))
    }
}

/// Sprite palette in the Things inspector: drag a tile onto the map, or click it to pick the
/// thing up and click it down (⌥-click to place several).
struct ThingPalette: View {
    @ObservedObject var doc: EditorDocument
    @State private var query = ""
    @AppStorage("thingPaletteCategory") private var categoryRaw = ThingCategory.monsters.rawValue
    @AppStorage("fold.thingPalette") private var open = true

    private var category: ThingCategory? { ThingCategory(rawValue: categoryRaw) }

    private var available: [ThingDef] {
        let doom1 = doc.isDoom1
        return GameConfig.things.filter { !(doom1 && $0.doom2Only) }
    }

    private var defs: [ThingDef] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        // A search looks through every category.
        if !q.isEmpty { return available.filter { $0.name.lowercased().contains(q) || String($0.type) == q } }
        return available.filter { category == nil || $0.category == category }
    }

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 3)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            FoldHeader(title: "Place Things", trailing: open ? "Drag onto map" : nil, open: $open)
            if open { content }
        }
    }

    @ViewBuilder private var content: some View {
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 9)).foregroundStyle(Theme.textDim)
                    TextField("SEARCH", text: $query)
                        .textFieldStyle(.plain).font(Theme.mono(10))
                        .onSubmit { if let f = defs.first { doc.pickUpThing(f.type) } }
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 9)) }
                            .buttonStyle(.plain).foregroundStyle(Theme.textDim)
                    }
                }
                .padding(.horizontal, 7).frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 4).fill(Theme.raised))
                categoryMenu
            }

            if !doc.recentThingTypes.isEmpty && query.isEmpty {
                MicroLabel("Recent", color: Theme.textFaint, size: 8)
                HStack(spacing: 4) {
                    ForEach(doc.recentThingTypes.prefix(6), id: \.self) { t in
                        tile(GameConfig.thing(t), compact: true)
                    }
                    Spacer(minLength: 0)
                }
            }

            if defs.isEmpty {
                Text("No things match “\(query)”.").font(Theme.mono(9)).foregroundStyle(Theme.textFaint)
            } else {
                LazyVGrid(columns: columns, spacing: 6) {
                    ForEach(defs) { d in tile(d, compact: false) }
                }
            }
            Text("Click a tile to pick it up, then click in the map. ⌥-click places several. Double-click empty space to insert the highlighted type.")
                .font(Theme.mono(8)).foregroundStyle(Theme.textFaint)
                .fixedSize(horizontal: false, vertical: true)
    }

    private var categoryMenu: some View {
        Menu {
            Button("All") { categoryRaw = "" }
            Divider()
            ForEach(ThingCategory.allCases, id: \.self) { c in
                Button(c.rawValue) { categoryRaw = c.rawValue }
            }
        } label: {
            HStack(spacing: 5) {
                Circle().fill(category.map { Color(nsColor: $0.color) } ?? Theme.text).frame(width: 5, height: 5)
                Text((category?.rawValue ?? "All").uppercased()).font(Theme.mono(9, .semibold)).lineLimit(1)
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()
        .padding(.horizontal, 7).frame(height: 24)
        .background(RoundedRectangle(cornerRadius: 4).fill(Theme.raised))
        .opacity(query.isEmpty ? 1 : 0.4)
        .help("Category")
    }

    private func tile(_ d: ThingDef, compact: Bool) -> some View {
        ThingTile(def: d, resources: doc.resources, active: d.type == doc.lastThingType, compact: compact) {
            doc.pickUpThing(d.type)
        }
        .onDrag { NSItemProvider(object: ThingDrag.payload(d.type) as NSString) }
        .help("\(d.name) · #\(d.type) — drag onto the map, or click to pick up")
    }
}

private struct ThingTile: View {
    var def: ThingDef
    var resources: ResourceManager
    var active: Bool
    var compact: Bool
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                ZStack {
                    Theme.canvas
                    if let s = def.sprite, let img = ImageCache.shared.sprite(s, resources) {
                        Image(decorative: img, scale: 1).interpolation(.none).resizable()
                            .aspectRatio(contentMode: .fit).padding(compact ? 4 : 6)
                    } else {
                        Circle().stroke(Color(nsColor: def.category.color), lineWidth: 1.5).frame(width: 18, height: 18)
                    }
                }
                .frame(width: compact ? 40 : nil, height: compact ? 40 : 58)
                .frame(maxWidth: compact ? nil : .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(active ? Theme.accent : (hovering ? Theme.text.opacity(0.5) : Theme.hairline),
                                  lineWidth: active ? 1.5 : 0.5))
                if !compact {
                    Text(def.name).font(Theme.mono(8, .semibold))
                        .foregroundStyle(active ? Theme.accent : Theme.text).lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
    }
}
