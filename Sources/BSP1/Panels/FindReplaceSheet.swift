import SwiftUI
import BSPCore

/// Find & Replace (⌘F): textures, flats, thing types, specials and tags.
struct FindReplaceSheet: View {
    @ObservedObject var doc: EditorDocument
    @Environment(\.dismiss) private var dismiss

    @AppStorage("find.kind") private var kindRaw = MapSearch.Kind.wallTexture.rawValue
    @State private var find = ""
    @State private var replace = ""
    @State private var parts: Set<MapSearch.WallPart> = Set(MapSearch.WallPart.allCases)
    @State private var floors = true
    @State private var ceilings = true
    @State private var inSelection = false
    @State private var browse: Field?
    @FocusState private var findFocused: Bool

    private enum Field: String, Identifiable { case find, replace; var id: String { rawValue } }

    private var kind: MapSearch.Kind { MapSearch.Kind(rawValue: kindRaw) ?? .wallTexture }
    private var targetMode: EditMode {
        switch kind.target { case .linedefs: .linedefs; case .sectors: .sectors; case .things: .things }
    }
    private var selectionUsable: Bool { doc.mode == targetMode && !doc.selection.isEmpty }

    private var query: MapSearch.Query {
        var q = MapSearch.Query(kind: kind, value: find)
        q.wallParts = parts
        q.floors = floors
        q.ceilings = ceilings
        if inSelection && selectionUsable { q.within = doc.selection }
        return q
    }

    var body: some View {
        let q = query
        let hits = MapSearch.find(q, in: doc.map)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                MicroLabel("Find & Replace", color: Theme.text, size: 10)
                Spacer()
                MicroLabel(doc.map.name, color: Theme.textFaint)
                HardwareKey(title: "ESC", width: 44, height: 26) { dismiss() }
            }
            .padding(14)
            Rectangle().fill(Theme.hairline).frame(height: 0.5)

            VStack(alignment: .leading, spacing: 10) {
                row("Search") {
                    Picker("", selection: $kindRaw) {
                        ForEach(MapSearch.Kind.allCases) { k in Text(k.rawValue).tag(k.rawValue) }
                    }
                    .labelsHidden().frame(width: 180)
                    Spacer()
                }
                row("Find") {
                    valueField("FIND", text: $find, field: .find).focused($findFocused)
                }
                note(for: find, field: .find)
                options
                row("Replace") {
                    valueField("REPLACE WITH", text: $replace, field: .replace)
                }
                note(for: replace, field: .replace)
            }
            .padding(14)

            Rectangle().fill(Theme.hairline).frame(height: 0.5)
            results(hits)
            Rectangle().fill(Theme.hairline).frame(height: 0.5)

            HStack(spacing: 8) {
                Text(summary(q, hits)).font(Theme.mono(10)).foregroundStyle(Theme.textDim)
                Spacer()
                HardwareKey(title: "SELECT ALL", led: hits.isEmpty ? nil : Theme.text, width: 96, height: 28) { select(hits) }
                    .disabled(hits.isEmpty)
                HardwareKey(title: "REPLACE ALL", led: canReplace(q, hits) ? Theme.accent : nil, width: 104, height: 28) { replaceAll(q) }
                    .disabled(!canReplace(q, hits))
            }
            .padding(14)
        }
        .frame(width: 600, height: 620)
        .background(Theme.panel)
        .onAppear { prefill(); findFocused = true }
        .onChange(of: kindRaw) { _, _ in find = ""; replace = ""; inSelection = false }
        .sheet(item: $browse) { field in browser(field) }
    }

    // MARK: Pieces

    private func row<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 10) {
            MicroLabel(label, color: Theme.textFaint).frame(width: 64, alignment: .leading)
            content()
        }
    }

    private func valueField(_ prompt: String, text: Binding<String>, field: Field) -> some View {
        HStack(spacing: 6) {
            TextField("", text: text, prompt: Text(kind.isName ? "\(prompt) · * AND ? WILDCARDS" : "\(prompt) · NUMBER")
                .foregroundStyle(Theme.textFaint))
                .textFieldStyle(.plain).font(Theme.mono(11))
                .padding(.horizontal, 8).frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 4).fill(Theme.raised))
            if kind == .sectorType {
                Menu {
                    ForEach(GameConfig.sectorTypes, id: \.id) { t in
                        Button("\(t.id) · \(t.name)") { text.wrappedValue = String(t.id) }
                    }
                } label: { Text("LIST").font(Theme.mono(9, .semibold)) }
                .menuStyle(.borderlessButton).fixedSize()
                .padding(.horizontal, 8).frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 4).fill(Theme.raised))
            } else if kind != .lineTag && kind != .sectorTag {
                HardwareKey(title: "BROWSE", width: 64, height: 26) { browse = field }
            }
        }
    }

    /// What a typed value means: the thing or special's name, or a warning.
    @ViewBuilder private func note(for value: String, field: Field) -> some View {
        let v = value.trimmingCharacters(in: .whitespaces)
        let text: (String, Color)? = {
            guard !v.isEmpty else { return nil }
            if !kind.isName {
                guard let n = Int(v) else { return ("Enter a number", Theme.thingAmber) }
                switch kind {
                case .thingType: return (GameConfig.thing(n).name, Theme.textDim)
                case .lineSpecial: let s = GameConfig.lineSpecial(n); return ("\(s.trigger) · \(s.name)", Theme.textDim)
                case .sectorType: return (GameConfig.sectorType(n).name, Theme.textDim)
                default: return nil
                }
            }
            // Names: warn when a replacement doesn't exist in the loaded resources.
            guard field == .replace, !v.contains("*"), !v.contains("?") else { return nil }
            if v.count > 8 { return ("Names are at most 8 characters — it will be cut to \(v.prefix(8).uppercased())", Theme.thingAmber) }
            let known = kind == .flat ? doc.resources.hasFlat(v) : (v == "-" || doc.resources.hasTexture(v))
            return known ? nil : ("\(v.uppercased()) isn't in the loaded WADs", Theme.thingAmber)
        }()
        if let text {
            Text(text.0).font(Theme.mono(9)).foregroundStyle(text.1).padding(.leading, 74)
        }
    }

    @ViewBuilder private var options: some View {
        row("In") {
            if kind == .wallTexture {
                ForEach(MapSearch.WallPart.allCases, id: \.self) { p in
                    chip(p.rawValue.uppercased(), on: parts.contains(p)) {
                        if parts.contains(p) { if parts.count > 1 { parts.remove(p) } } else { parts.insert(p) }
                    }
                }
            } else if kind == .flat {
                chip("FLOOR", on: floors) { if !(floors && !ceilings) { floors.toggle() } }
                chip("CEILING", on: ceilings) { if !(ceilings && !floors) { ceilings.toggle() } }
            }
            chip(selectionUsable ? "SELECTION ONLY (\(doc.selection.count))" : "SELECTION ONLY", on: inSelection && selectionUsable) {
                inSelection.toggle()
            }
            .disabled(!selectionUsable)
            .opacity(selectionUsable ? 1 : 0.4)
            .help(selectionUsable ? "Search only the selected \(targetMode.title.lowercased())"
                                  : "Select \(targetMode.title.lowercased()) first to search only those")
            Spacer()
        }
    }

    private func chip(_ title: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(Theme.mono(9, .semibold))
                .foregroundStyle(on ? Theme.base : Theme.textDim)
                .padding(.horizontal, 8).frame(height: 22)
                .background(RoundedRectangle(cornerRadius: 4).fill(on ? Theme.text : Theme.raised))
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
    }

    private func results(_ hits: [Int]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                if !query.isValid {
                    Text(kind.isName ? "Type a name to search for." : "Type a number to search for.")
                        .font(Theme.mono(10)).foregroundStyle(Theme.textFaint).padding(14)
                } else if hits.isEmpty {
                    Text("Nothing matches.").font(Theme.mono(10)).foregroundStyle(Theme.textFaint).padding(14)
                }
                ForEach(hits.prefix(500), id: \.self) { i in
                    ResultRow(index: i, text: describe(i)) { select([i]) }
                }
                if hits.count > 500 {
                    Text("… and \(hits.count - 500) more").font(Theme.mono(9)).foregroundStyle(Theme.textFaint).padding(8)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
        }
        .frame(maxHeight: .infinity)
        .background(Theme.base)
    }

    // MARK: Text

    private func describe(_ i: Int) -> String {
        let m = doc.map
        switch kind.target {
        case .linedefs:
            let l = m.linedefs[i]
            switch kind {
            case .wallTexture:
                let sides = [("FRONT", l.front), ("BACK", l.back)].compactMap { name, s in s.map { (name, m.sidedefs[$0]) } }
                return sides.map { name, s in "\(name) \(s.upper) / \(s.middle) / \(s.lower)" }.joined(separator: "   ")
            default:
                let s = GameConfig.lineSpecial(l.special)
                return l.special == 0 ? "tag \(l.tag)" : "\(s.trigger) \(s.name) · tag \(l.tag)"
            }
        case .sectors:
            let s = m.sectors[i]
            switch kind {
            case .flat: return "floor \(s.floorTexture) · ceiling \(s.ceilingTexture)"
            default: return "\(GameConfig.sectorType(s.special).name) · tag \(s.tag)"
            }
        case .things:
            let t = m.things[i]
            return "\(GameConfig.thing(t.type).name) at \(Int(t.x)), \(Int(t.y))"
        }
    }

    private func summary(_ q: MapSearch.Query, _ hits: [Int]) -> String {
        guard q.isValid else { return "" }
        let noun = targetMode.title.lowercased()
        return "\(hits.count) \(hits.count == 1 ? String(noun.dropLast()) : noun)\(q.within == nil ? "" : " in the selection")"
    }

    private func canReplace(_ q: MapSearch.Query, _ hits: [Int]) -> Bool {
        let r = replace.trimmingCharacters(in: .whitespaces)
        guard !hits.isEmpty, !r.isEmpty else { return false }
        if kind.isName { return !r.contains("*") && !r.contains("?") }
        guard let n = Int(r) else { return false }
        return n != q.number
    }

    // MARK: Actions

    private func select(_ hits: [Int]) {
        guard !hits.isEmpty else { return }
        doc.show3D = false
        if doc.mode != targetMode { doc.setMode(targetMode) }
        doc.selection = Set(hits)
        doc.focusOnSelection()
        dismiss()
    }

    private func replaceAll(_ q: MapSearch.Query) {
        var changed = 0
        let r = replace
        doc.edit("Replace \(kind.rawValue)") { m in changed = MapSearch.replace(q, with: r, in: &m) }
        let what = kind.isName ? r.uppercased() : r
        doc.flash("Replaced \(changed) \(kind.rawValue.lowercased())\(changed == 1 ? "" : "s") with \(what)")
        find = r
    }

    /// Starts from what's selected: its texture, flat, thing type, special or tag.
    private func prefill() {
        let m = doc.map
        guard let i = doc.selection.min() else { return }
        switch doc.mode {
        case .things where i < m.things.count:
            kindRaw = MapSearch.Kind.thingType.rawValue
            DispatchQueue.main.async { find = String(m.things[i].type) }
        case .sectors where i < m.sectors.count:
            kindRaw = MapSearch.Kind.flat.rawValue
            DispatchQueue.main.async { find = m.sectors[i].floorTexture }
        case .linedefs where i < m.linedefs.count:
            kindRaw = MapSearch.Kind.wallTexture.rawValue
            let l = m.linedefs[i]
            let name = [l.front, l.back].compactMap { $0 }.flatMap { s in [m.sidedefs[s].middle, m.sidedefs[s].upper, m.sidedefs[s].lower] }
                .first { $0 != "-" }
            if let name { DispatchQueue.main.async { find = name } }
        default: break
        }
    }

    @ViewBuilder private func browser(_ field: Field) -> some View {
        let set: (String) -> Void = { v in if field == .find { find = v } else { replace = v } }
        let current = field == .find ? find : replace
        switch kind {
        case .wallTexture:
            TexturePicker(kind: .wall, resources: doc.resources, importer: doc, current: current.uppercased(), allowNone: true, onPick: set)
        case .flat:
            TexturePicker(kind: .flat, resources: doc.resources, importer: doc, current: current.uppercased(), allowNone: false, onPick: set)
        case .thingType:
            ThingPicker(resources: doc.resources, current: Int(current)) { set(String($0)) }
        case .lineSpecial:
            SpecialPicker(current: Int(current)) { set(String($0)) }
        default:
            EmptyView()
        }
    }
}

private struct ResultRow: View {
    var index: Int
    var text: String
    var action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text("#\(index)").font(Theme.mono(10, .semibold)).foregroundStyle(Theme.textDim)
                    .frame(width: 52, alignment: .leading)
                Text(text).font(Theme.mono(10)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if hovering { Text("SELECT").font(Theme.mono(8, .semibold)).foregroundStyle(Theme.accent) }
            }
            .padding(.horizontal, 6).frame(height: 22)
            .background(RoundedRectangle(cornerRadius: 3).fill(hovering ? Theme.raised : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
    }
}
