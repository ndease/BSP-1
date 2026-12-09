import SwiftUI
import BSPCore

/// Full-bleed texture / flat browser with search, used from inspector swatches.
struct TexturePicker: View {
    enum Kind { case wall, flat }
    var kind: Kind
    var resources: ResourceManager
    /// When set, the picker offers IMPORT and accepts dropped image files.
    var importer: EditorDocument? = nil
    var current: String?
    var allowNone: Bool = true
    var onPick: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @State private var importRequest: ImportRequest?
    @State private var dropping = false

    private var names: [String] {
        let all = kind == .wall ? resources.textureNames : resources.flatNames
        let q = query.uppercased().trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? all : all.filter { $0.contains(q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                MicroLabel(kind == .wall ? "Textures" : "Flats", color: Theme.text, size: 10)
                MicroLabel("\(names.count)", color: Theme.textFaint)
                Spacer()
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 10)).foregroundStyle(Theme.textDim)
                    TextField("SEARCH", text: $query)
                        .textFieldStyle(.plain)
                        .font(Theme.mono(11))
                        .focused($searchFocused)
                        .onSubmit { if let first = names.first { pick(first) } }
                }
                .padding(.horizontal, 8).frame(width: 220, height: 26)
                .background(RoundedRectangle(cornerRadius: 4).fill(Theme.raised))
                if importer != nil {
                    HardwareKey(title: "IMPORT", glyph: "+", led: Theme.accent, width: 64, height: 26) {
                        if let urls = ImageLoader.chooseImages() { startImport(urls) }
                    }
                    .help("Convert PNG, TGA or BMP images to the game palette and add them to this WAD (or drop images here)")
                }
                if allowNone {
                    HardwareKey(title: "NONE", glyph: "−", width: 52, height: 26) { pick("-") }
                }
                HardwareKey(title: "ESC", width: 44, height: 26) { dismiss() }
            }
            .padding(14)
            Rectangle().fill(Theme.hairline).frame(height: 0.5)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 140), spacing: 10)], spacing: 12) {
                    ForEach(names, id: \.self) { n in
                        TextureCell(name: n, kind: kind, resources: resources, selected: n == current?.uppercased())
                            .onTapGesture { pick(n) }
                    }
                }
                .padding(14)
            }
        }
        .frame(width: 760, height: 560)
        .background(Theme.panel)
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .padding(8)
                    .overlay(MicroLabel("Drop images to import as \(kind == .wall ? "textures" : "flats")", color: Theme.accent, size: 11))
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: importer == nil ? nil : $dropping) { providers in
            guard importer != nil else { return false }
            ImageLoader.urls(from: providers) { urls in if !urls.isEmpty { startImport(urls) } }
            return true
        }
        .sheet(item: $importRequest) { r in
            if let importer { ImportTextureSheet(doc: importer, request: r) }
        }
        .onAppear { searchFocused = true }
    }

    private func pick(_ n: String) { onPick(n); dismiss() }

    /// Imports as this picker's kind; a single import is picked straight away.
    private func startImport(_ urls: [URL]) {
        let usage: ResourceImport.Usage = kind == .wall ? .wall : .flat
        let single = urls.count == 1
        importRequest = ImportRequest(urls: urls, usage: usage) { name, _ in
            if single { DispatchQueue.main.async { pick(name) } } else { query = "" }
        }
    }
}

private struct TextureCell: View {
    var name: String
    var kind: TexturePicker.Kind
    var resources: ResourceManager
    var selected: Bool
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 5) {
            ZStack {
                Theme.canvas
                if let img = kind == .wall ? ImageCache.shared.texture(name, resources) : ImageCache.shared.flat(name, resources) {
                    Image(decorative: img, scale: 1)
                        .interpolation(.none)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(4)
                }
            }
            .frame(height: 96)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(selected ? Theme.accent : (hovering ? Theme.text.opacity(0.6) : Theme.hairline), lineWidth: selected ? 2 : 0.5))
            Text(name).font(Theme.mono(10, .semibold)).foregroundStyle(selected ? Theme.accent : Theme.text)
            if kind == .wall, let def = resources.textureDefs[name] {
                Text("\(def.width)×\(def.height)").font(Theme.mono(9)).foregroundStyle(Theme.textFaint)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

/// Thing type browser grouped by category, with sprite previews.
struct ThingPicker: View {
    var resources: ResourceManager
    var current: Int?
    var onPick: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var category: ThingCategory?
    @FocusState private var searchFocused: Bool

    private var defs: [ThingDef] {
        let q = query.lowercased()
        return GameConfig.things.filter {
            (category == nil || $0.category == category) &&
            (q.isEmpty || $0.name.lowercased().contains(q) || String($0.type) == q)
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                MicroLabel("Category", color: Theme.textFaint).padding(.bottom, 8)
                categoryRow(nil, "All")
                ForEach(ThingCategory.allCases, id: \.self) { c in categoryRow(c, c.rawValue) }
                Spacer()
            }
            .padding(14)
            .frame(width: 180)
            .background(Theme.base)
            Rectangle().fill(Theme.hairline).frame(width: 0.5)
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").font(.system(size: 10)).foregroundStyle(Theme.textDim)
                        TextField("SEARCH NAME OR NUMBER", text: $query)
                            .textFieldStyle(.plain).font(Theme.mono(11)).focused($searchFocused)
                            .onSubmit { if let f = defs.first { pick(f.type) } }
                    }
                    .padding(.horizontal, 8).frame(height: 26)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Theme.raised))
                    HardwareKey(title: "ESC", width: 44, height: 26) { dismiss() }
                }
                .padding(14)
                Rectangle().fill(Theme.hairline).frame(height: 0.5)
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 10)], spacing: 10) {
                        ForEach(defs) { d in
                            ThingCell(def: d, resources: resources, selected: d.type == current)
                                .onTapGesture { pick(d.type) }
                        }
                    }
                    .padding(14)
                }
            }
        }
        .frame(width: 820, height: 580)
        .background(Theme.panel)
        .onAppear { searchFocused = true }
    }

    private func categoryRow(_ c: ThingCategory?, _ title: String) -> some View {
        Button { category = c } label: {
            HStack(spacing: 8) {
                Circle().fill(c.map { Color(nsColor: $0.color) } ?? Theme.text).frame(width: 6, height: 6)
                Text(title).font(Theme.mono(11, category == c ? .bold : .regular))
                    .foregroundStyle(category == c ? Theme.text : Theme.textDim)
                Spacer()
            }
            .padding(.vertical, 5).padding(.horizontal, 8)
            .background(RoundedRectangle(cornerRadius: 4).fill(category == c ? Theme.raised : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func pick(_ t: Int) { onPick(t); dismiss() }
}

private struct ThingCell: View {
    var def: ThingDef
    var resources: ResourceManager
    var selected: Bool
    @State private var hovering = false
    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Theme.canvas
                if let s = def.sprite, let img = ImageCache.shared.sprite(s, resources) {
                    Image(decorative: img, scale: 1).interpolation(.none).resizable().aspectRatio(contentMode: .fit).padding(8)
                } else {
                    Circle().stroke(Color(nsColor: def.category.color), lineWidth: 1.5).frame(width: 30, height: 30)
                }
            }
            .frame(height: 90)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(selected ? Theme.accent : (hovering ? Theme.text.opacity(0.6) : Theme.hairline), lineWidth: selected ? 2 : 0.5))
            Text(def.name).font(Theme.mono(10, .semibold)).foregroundStyle(Theme.text).lineLimit(1)
            HStack(spacing: 4) {
                Circle().fill(Color(nsColor: def.category.color)).frame(width: 4, height: 4)
                Text("#\(def.type)").font(Theme.mono(9)).foregroundStyle(Theme.textFaint)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

/// Linedef special browser grouped by category.
struct SpecialPicker: View {
    var current: Int?
    var onPick: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var groups: [(String, [LineSpecialDef])] {
        let q = query.lowercased()
        let filtered = GameConfig.lineSpecials.filter {
            q.isEmpty || $0.name.lowercased().contains(q) || String($0.id) == q || $0.trigger.lowercased() == q
        }
        let order = ["None", "Door", "Floor", "Lift", "Ceiling", "Crusher", "Stairs", "Light", "Teleport", "Exit", "Scroll"]
        return order.compactMap { cat in
            let items = filtered.filter { $0.category == cat }
            return items.isEmpty ? nil : (cat, items)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                MicroLabel("Line Specials", color: Theme.text, size: 10)
                Spacer()
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 10)).foregroundStyle(Theme.textDim)
                    TextField("SEARCH  (TRY “W1” OR “DOOR”)", text: $query)
                        .textFieldStyle(.plain).font(Theme.mono(11)).focused($searchFocused)
                }
                .padding(.horizontal, 8).frame(width: 280, height: 26)
                .background(RoundedRectangle(cornerRadius: 4).fill(Theme.raised))
                HardwareKey(title: "ESC", width: 44, height: 26) { dismiss() }
            }
            .padding(14)
            Rectangle().fill(Theme.hairline).frame(height: 0.5)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    ForEach(groups, id: \.0) { g in
                        Section {
                            ForEach(g.1) { s in row(s) }
                        } header: {
                            SectionHeader(title: g.0, trailing: "\(g.1.count)")
                                .padding(.horizontal, 14)
                                .background(Theme.panel)
                        }
                    }
                }
                .padding(.bottom, 14)
            }
        }
        .frame(width: 620, height: 600)
        .background(Theme.panel)
        .onAppear { searchFocused = true }
    }

    private func row(_ s: LineSpecialDef) -> some View {
        Button { onPick(s.id); dismiss() } label: {
            HStack(spacing: 12) {
                Text(String(format: "%3d", s.id)).font(Theme.mono(11, .bold)).foregroundStyle(Theme.textDim).frame(width: 30, alignment: .trailing)
                Text(s.trigger)
                    .font(Theme.mono(9, .bold))
                    .foregroundStyle(Theme.base)
                    .frame(width: 26, height: 16)
                    .background(RoundedRectangle(cornerRadius: 3).fill(triggerColor(s.trigger)))
                Text(s.name).font(Theme.mono(11)).foregroundStyle(s.id == current ? Theme.accent : Theme.text)
                Spacer()
            }
            .padding(.horizontal, 14).padding(.vertical, 5)
            .background(s.id == current ? Theme.raised : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

func triggerColor(_ t: String) -> Color {
    switch t.prefix(1) {
    case "W": Theme.vertexBlue
    case "S": Theme.sectorGreen
    case "D": Theme.thingAmber
    case "G": Theme.danger
    default: Theme.textDim
    }
}
