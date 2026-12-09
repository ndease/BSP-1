import SwiftUI
import AppKit
import BSPCore

// MARK: - Copy / paste

extension NSPasteboard.PasteboardType {
    static let bsp1Fragment = NSPasteboard.PasteboardType("dev.bsp1.map-fragment")
}

extension EditorDocument {
    /// The current selection as a fragment, or nil when nothing copyable is selected.
    func selectionFragment() -> MapFragment? {
        let sel = selection
        guard !sel.isEmpty else { return nil }
        var f: MapFragment
        switch mode {
        case .sectors: f = map.fragment(sectors: sel)
        case .linedefs: f = map.fragment(linedefs: sel)
        case .vertices: f = map.fragment(vertices: sel)
        case .things: f = map.fragment(things: sel)
        }
        return f.isEmpty ? nil : f
    }

    func copySelection() {
        guard let f = selectionFragment() else { flash("Nothing to copy"); return }
        Self.writeClipboard(f)
        flash("Copied \(f.summary)")
    }

    func cutSelection() {
        guard let f = selectionFragment() else { flash("Nothing to cut"); return }
        Self.writeClipboard(f)
        deleteSelection()
        flash("Cut \(f.summary)")
    }

    /// ⌘V: picks up the clipboard as a ghost that follows the pointer; click to drop.
    func pasteFromClipboard() {
        guard let f = Self.readClipboard() else { flash("Clipboard has no map geometry"); return }
        show3D = false
        drawTool = false
        beginPlacement(f)
    }

    /// ⇧⌘V: drops the clipboard at the exact coordinates it was copied from.
    func pasteInPlace() {
        guard let f = Self.readClipboard() else { flash("Clipboard has no map geometry"); return }
        place(f, offset: .zero)
    }

    static func writeClipboard(_ f: MapFragment) {
        guard let data = try? JSONEncoder().encode(f) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(data, forType: .bsp1Fragment)
    }

    static func readClipboard() -> MapFragment? {
        guard let data = NSPasteboard.general.data(forType: .bsp1Fragment) else { return nil }
        return try? JSONDecoder().decode(MapFragment.self, from: data)
    }

    // MARK: Placement

    func beginPlacement(_ f: MapFragment) {
        placement = f
        flash("Click to place \(f.name == "Selection" ? f.summary : f.name) · R rotate · M mirror · Esc cancel")
    }

    func cancelPlacement() { placement = nil; flash("") }

    func rotatePlacement() { placement?.rotate90() }
    func mirrorPlacement() { placement?.mirror() }

    /// Offset that puts the fragment's centre under the pointer while keeping it on the grid.
    func placementOffset(for f: MapFragment, at cursor: Vec2) -> Vec2 {
        let c = f.bounds.center
        let g = Double(snap ? gridSize : 1)
        let anchor = Vec2((c.x / g).rounded() * g, (c.y / g).rounded() * g)
        let target = snap ? snapped(cursor) : Vec2(cursor.x.rounded(), cursor.y.rounded())
        return target - anchor
    }

    func commitPlacement(at cursor: Vec2, keepGoing: Bool) {
        guard let f = placement else { return }
        place(f, offset: placementOffset(for: f, at: cursor))
        if !keepGoing { placement = nil }
    }

    func place(_ f: MapFragment, offset: Vec2) {
        var result = MapData.PasteResult()
        let defaults = self.defaults
        edit(f.name == "Selection" || f.name == "Things" ? "Paste" : "Insert \(f.name)") { m in
            result = m.paste(f, offset: offset, defaults: defaults)
        }
        if !result.sectors.isEmpty { mode = .sectors; selection = Set(result.sectors) }
        else if !result.linedefs.isEmpty { mode = .linedefs; selection = Set(result.linedefs) }
        else if !result.things.isEmpty { mode = .things; selection = Set(result.things) }
        else { flash("Nothing landed — open sides need a room to attach to"); return }
        let dropped = f.linedefs.count - result.linedefs.count
        var note = dropped > 0 ? "Placed · \(dropped) open line\(dropped == 1 ? "" : "s") over empty space dropped" : "Placed \(f.name == "Selection" ? f.summary : f.name)"
        let split = result.splitSectors.count
        if split > 0 { note += " · split \(split == 1 ? "a room" : "\(split) rooms") it cut in two" }
        flash(note)
    }

    // MARK: Prefabs

    func saveSelectionAsPrefab() {
        guard var f = selectionFragment() else { flash("Select something to save as a prefab"); return }
        let alert = NSAlert()
        alert.messageText = "Save as Prefab"
        alert.informativeText = "\(f.summary). Open edges will join whatever room you drop it into."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = "Prefab name"
        field.stringValue = mode == .sectors && selection.count == 1 ? "Room" : ""
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        f.name = name.isEmpty ? "Prefab" : name
        // Store centred on the origin, on a 64 grid so it re-snaps cleanly.
        let c = f.bounds.center
        let shift = Vec2(-(c.x / 64).rounded() * 64, -(c.y / 64).rounded() * 64)
        for i in f.vertices.indices { f.vertices[i].x += shift.x; f.vertices[i].y += shift.y }
        for i in f.things.indices { f.things[i].x += shift.x; f.things[i].y += shift.y }
        PrefabLibrary.shared.save(f)
        flash("Saved prefab \(f.name)")
    }
}

/// Built-in prefabs plus the user's own, stored as JSON in Application Support.
@MainActor final class PrefabLibrary: ObservableObject {
    static let shared = PrefabLibrary()

    struct Item: Identifiable, Hashable {
        var fragment: MapFragment
        var url: URL?
        var id: String { url?.path ?? "builtin:" + fragment.name }
        var isBuiltIn: Bool { url == nil }
    }

    @Published private(set) var builtIn: [Item] = Prefabs.builtIn.map { Item(fragment: $0, url: nil) }
    @Published private(set) var mine: [Item] = []

    var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("BSP-1/Prefabs", isDirectory: true)
    }

    private init() { reload() }

    func reload() {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        mine = files.filter { $0.pathExtension == "json" }
            .compactMap { url in
                guard let d = try? Data(contentsOf: url), let f = try? JSONDecoder().decode(MapFragment.self, from: d) else { return nil }
                return Item(fragment: f, url: url)
            }
            .sorted { $0.fragment.name.localizedStandardCompare($1.fragment.name) == .orderedAscending }
    }

    func save(_ f: MapFragment) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let safe = f.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        var url = folder.appendingPathComponent(safe).appendingPathExtension("json")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(safe) \(n)").appendingPathExtension("json"); n += 1
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? enc.encode(f) { try? d.write(to: url) }
        reload()
    }

    func delete(_ item: Item) {
        guard let url = item.url else { return }
        try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
        reload()
    }

    func revealFolder() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }
}

// MARK: - Views

/// Line-art thumbnail of a fragment: sectors filled, solid walls bright, open edges dashed.
struct FragmentPreview: View {
    var fragment: MapFragment
    var accent: Color = Theme.text

    var body: some View {
        Canvas { ctx, size in
            let b = fragment.bounds
            guard !b.isEmpty else { return }
            let w = max(b.maxX - b.minX, 1), h = max(b.maxY - b.minY, 1)
            let s = min((size.width - 12) / w, (size.height - 12) / h, 1.2)
            let ox = size.width / 2 - (b.minX + w / 2) * s, oy = size.height / 2 + (b.minY + h / 2) * s
            func pt(_ v: Vertex) -> CGPoint { CGPoint(x: v.x * s + ox, y: -v.y * s + oy) }
            for l in fragment.linedefs {
                let a = pt(fragment.vertices[l.v1]), c = pt(fragment.vertices[l.v2])
                var path = Path(); path.move(to: a); path.addLine(to: c)
                let open = [l.front, l.back].compactMap { $0 }.contains { fragment.sidedefs[$0].sector == MapFragment.openSector }
                let solid = l.front == nil || l.back == nil
                if open && !solid {
                    ctx.stroke(path, with: .color(accent.opacity(0.45)), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                } else {
                    ctx.stroke(path, with: .color(solid ? accent : accent.opacity(0.6)), lineWidth: solid ? 1.4 : 1)
                }
            }
            for t in fragment.things {
                let p = CGPoint(x: t.x * s + ox, y: -t.y * s + oy)
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - 2.5, y: p.y - 2.5, width: 5, height: 5)), with: .color(Theme.thingAmber))
            }
        }
    }
}

/// Sidebar library: tap a card to pick it up, then click in the map to drop it.
struct PrefabBrowser: View {
    @ObservedObject var doc: EditorDocument
    @ObservedObject var library = PrefabLibrary.shared

    private let columns = [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HardwareKey(title: "SAVE SELECTION", glyph: "+", led: Theme.accent, width: 184, height: 32) { doc.saveSelectionAsPrefab() }
                    .help("Save the selected sectors, lines or things as a reusable prefab")
                group("Mine", library.mine, empty: "Select sectors and press SAVE SELECTION to build your own kit.")
                group("Built-in", library.builtIn, empty: nil)
                Button("Show prefab folder") { library.revealFolder() }
                    .buttonStyle(.plain).font(Theme.mono(9)).foregroundStyle(Theme.textFaint)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
        }
        .onAppear { library.reload() }
    }

    @ViewBuilder private func group(_ title: String, _ items: [PrefabLibrary.Item], empty: String?) -> some View {
        HStack { MicroLabel(title, color: Theme.textDim, size: 8); Spacer(); MicroLabel("\(items.count)", color: Theme.textFaint, size: 8) }
        if items.isEmpty, let empty {
            Text(empty).font(Theme.mono(9)).foregroundStyle(Theme.textFaint).fixedSize(horizontal: false, vertical: true)
        } else {
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(items) { item in card(item) }
            }
        }
    }

    private func card(_ item: PrefabLibrary.Item) -> some View {
        let armed = doc.placement?.name == item.fragment.name
        return Button { doc.show3D = false; doc.drawTool = false; doc.beginPlacement(item.fragment) } label: {
            VStack(alignment: .leading, spacing: 3) {
                FragmentPreview(fragment: item.fragment, accent: armed ? Theme.accent : Theme.text)
                    .frame(height: 62)
                    .frame(maxWidth: .infinity)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Theme.canvas))
                Text(item.fragment.name).font(Theme.mono(9, .semibold)).foregroundStyle(armed ? Theme.accent : Theme.text).lineLimit(1)
                Text(item.fragment.summary).font(Theme.mono(7.5)).foregroundStyle(Theme.textFaint).lineLimit(1)
            }
            .padding(5)
            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.panel))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(armed ? Theme.accent : Theme.hairline, lineWidth: armed ? 1.5 : 0.5))
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .help("Pick up \(item.fragment.name) — click in the map to place it")
        .contextMenu {
            Button("Place") { doc.beginPlacement(item.fragment) }
            Button("Copy") { EditorDocument.writeClipboard(item.fragment) }
            if !item.isBuiltIn {
                Divider()
                Button("Move to Trash") { library.delete(item) }
            }
        }
    }
}
