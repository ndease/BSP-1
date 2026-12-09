import SwiftUI
import BSPCore

/// State for texturing in the 3D view: tool, brushes, recent textures, selected and hovered surfaces.
@MainActor final class Paint3DState: ObservableObject {
    enum Tool: String { case select, paint, offset }
    enum PickerKind: String, Identifiable { case wall, flat; var id: String { rawValue } }

    @Published var tool: Tool = .select
    @Published var wallBrush = "STARTAN3"
    @Published var flatBrush = "FLOOR4_8"
    @Published var recentWalls: [String] = []
    @Published var recentFlats: [String] = []
    @Published var selection: Set<SurfaceRef> = []
    @Published var hover: SurfaceRef?
    @Published var pickerRequest: PickerKind?

    func remember(_ name: String, flat: Bool) {
        guard name != "-" else { return }
        if flat {
            flatBrush = name
            recentFlats.removeAll { $0 == name }; recentFlats.insert(name, at: 0)
            if recentFlats.count > 10 { recentFlats.removeLast() }
        } else {
            wallBrush = name
            recentWalls.removeAll { $0 == name }; recentWalls.insert(name, at: 0)
            if recentWalls.count > 10 { recentWalls.removeLast() }
        }
    }

    func brush(for s: SurfaceRef) -> String { s.isFlat ? flatBrush : wallBrush }
}

extension EditorDocument {
    /// Applies a texture to surfaces of the matching kind (walls get wall textures, floors/ceilings get flats).
    func applyTexture(_ name: String, flat: Bool, to surfaces: Set<SurfaceRef>, label: String = "Paint") {
        let targets = surfaces.filter { $0.isFlat == flat }
        guard !targets.isEmpty else { return }
        paint.remember(name, flat: flat)
        edit(targets.count == 1 ? label : "\(label) \(targets.count) Surfaces") { m in
            for s in targets { m.setTexture(name, on: s) }
        }
    }

    func eyedrop(_ s: SurfaceRef) {
        guard let t = map.texture(of: s), t != "-" else { flash("Nothing to sample"); return }
        paint.remember(t, flat: s.isFlat)
        flash("Picked up \(t)")
    }

    /// Surfaces to act on: the selection, or the hovered surface when nothing is selected.
    var paintTargets: Set<SurfaceRef> {
        if !paint.selection.isEmpty { return paint.selection }
        return paint.hover.map { [$0] } ?? []
    }

    func nudgeSurfaces(dx: Int, dy: Int) {
        let targets = paintTargets
        guard !targets.isEmpty else { return }
        edit(dx != 0 ? "X Offset" : (targets.allSatisfy(\.isFlat) ? "Height" : "Y Offset")) { m in
            var doneSides = Set<Int>(), doneFlats = Set<SurfaceRef>()
            for s in targets {
                switch s {
                case .wall:
                    guard let sd = m.sidedefIndex(s), doneSides.insert(sd).inserted else { continue }
                    m.sidedefs[sd].xOffset -= dx   // texture moves the way the arrow points
                    m.sidedefs[sd].yOffset += dy   // larger Y offset raises the texture
                case .floor(let sec):
                    if doneFlats.insert(s).inserted { m.sectors[sec].floorHeight += dy * 8 }
                case .ceiling(let sec):
                    if doneFlats.insert(s).inserted { m.sectors[sec].ceilingHeight += dy * 8 }
                }
            }
        }
    }

    /// X: with several walls selected, aligns them; with one (or none, using the hovered wall),
    /// follows the texture around connected walls and aligns the whole run.
    func alignSelectedWalls() {
        let walls = paint.selection.filter { !$0.isFlat }
        if walls.count <= 1 {
            guard let anchor = walls.first ?? paint.hover, !anchor.isFlat else { flash("Point at a wall to auto-align from it"); return }
            autoAlign(from: anchor)
            return
        }
        var changed = 0
        let widths: (String) -> Int? = { [resources] in resources.textureDefs[$0.uppercased()]?.width }
        let heights: (String) -> Int? = { [resources] in resources.textureDefs[$0.uppercased()]?.height }
        edit("Align Walls") { m in changed = m.alignWallsX(Array(walls), textureWidth: widths, textureHeight: heights) }
        flash(changed == 0 ? "Selected walls aren't connected end-to-end" : "Aligned \(changed + 1) walls")
    }

    func autoAlign(from anchor: SurfaceRef) {
        let widths: (String) -> Int? = { [resources] in resources.textureDefs[$0.uppercased()]?.width }
        var chain: [SurfaceRef] = []
        let heights: (String) -> Int? = { [resources] in resources.textureDefs[$0.uppercased()]?.height }
        edit("Auto-Align") { m in chain = m.autoAlign(from: anchor, textureWidth: widths, textureHeight: heights) }
        if chain.count > 1 {
            paint.selection = Set(chain)
            flash("Auto-aligned \(chain.count) walls from \(map.texture(of: anchor) ?? "anchor")")
        } else {
            flash("No neighbouring walls continue this texture")
        }
    }

    /// Sectors behind the selected 3D surfaces: a floor or ceiling's own sector, a wall's sector on the selected side.
    var selectedSurfaceSectors: [Int] {
        var out = Set<Int>()
        for s in paint.selection {
            switch s {
            case .floor(let sec), .ceiling(let sec): out.insert(sec)
            case .wall:
                if let sd = map.sidedefIndex(s), sd < map.sidedefs.count { out.insert(map.sidedefs[sd].sector) }
            }
        }
        return out.filter { $0 < map.sectors.count }.sorted()
    }

    func resetOffsets() {
        let walls = paintTargets.filter { !$0.isFlat }
        guard !walls.isEmpty else { return }
        edit("Reset Offsets") { m in for s in walls { if let sd = m.sidedefIndex(s) { m.sidedefs[sd].xOffset = 0; m.sidedefs[sd].yOffset = 0 } } }
        flash("Offsets reset")
    }

    func clearSurfaceTextures() {
        let walls = paintTargets.filter { !$0.isFlat }
        guard !walls.isEmpty else { return }
        edit("Clear Texture") { m in for s in walls { m.setTexture("-", on: s) } }
    }
}

/// Bottom bar of the 3D view: tool keys, brushes, recent strip, selection info and actions.
struct Paint3DBar: View {
    @ObservedObject var doc: EditorDocument
    @ObservedObject var paint: Paint3DState

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                HardwareKey(title: "SELECT", glyph: "B", led: Theme.text, active: paint.tool == .select, width: 62, height: 40) { paint.tool = .select }
                HardwareKey(title: "PAINT", glyph: "B", led: Theme.accent, active: paint.tool == .paint, width: 58, height: 40) { paint.tool = .paint }
                HardwareKey(title: "OFFSET", glyph: "O", led: Theme.vertexBlue, active: paint.tool == .offset, width: 62, height: 40) { paint.tool = .offset }
                    .help("Drag walls to slide their texture; drag floors and ceilings to change height (O, or ⌘-drag)")
            }
            divider
            brush("WALL", paint.wallBrush, flat: false)
            brush("FLAT", paint.flatBrush, flat: true)
            divider
            VStack(alignment: .leading, spacing: 3) {
                MicroLabel("Recent", color: Theme.textFaint, size: 8)
                HStack(spacing: 4) {
                    let items = (paint.recentWalls.prefix(4).map { ($0, false) } + paint.recentFlats.prefix(2).map { ($0, true) })
                    if items.isEmpty {
                        Text("⌥-CLICK A SURFACE TO SAMPLE").font(Theme.mono(9)).foregroundStyle(Theme.textFaint).frame(height: 26)
                    }
                    ForEach(items, id: \.0) { item in
                        Button {
                            paint.remember(item.0, flat: item.1)
                            if !paint.selection.isEmpty { doc.applyTexture(item.0, flat: item.1, to: paint.selection) }
                        } label: { thumb(item.0, flat: item.1, size: 26) }
                        .buttonStyle(.plain).focusEffectDisabled().help(item.0)
                    }
                }
            }
            divider
            sectorControls
            Spacer(minLength: 8)
            info
            divider
            HStack(spacing: 4) {
                HardwareKey(title: "APPLY", glyph: "⌘V", led: Theme.accent, width: 58, height: 40) {
                    let t = doc.paintTargets
                    doc.applyTexture(paint.wallBrush, flat: false, to: t)
                    doc.applyTexture(paint.flatBrush, flat: true, to: t)
                }
                HardwareKey(title: "ALIGN", glyph: "X", led: Theme.vertexBlue, width: 54, height: 40) { doc.alignSelectedWalls() }
                    .help("Auto-align: follow the texture around connected walls (or align the selected walls)")
                HardwareKey(title: "RESET", glyph: "0", led: Theme.textDim, width: 54, height: 40) { doc.resetOffsets() }
                    .help("Reset X/Y offsets to 0")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 58)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.base.opacity(0.94)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline, lineWidth: 0.5))
        .padding(12)
        .sheet(item: $paint.pickerRequest) { kind in
            TexturePicker(kind: kind == .wall ? .wall : .flat, resources: doc.resources, importer: doc,
                          current: kind == .wall ? paint.wallBrush : paint.flatBrush, allowNone: kind == .wall) { name in
                let flat = kind == .flat
                let targets = doc.paintTargets.filter { $0.isFlat == flat }
                if targets.isEmpty { paint.remember(name, flat: flat) }
                else if name == "-" { doc.edit("Clear Texture") { m in for s in targets { m.setTexture("-", on: s) } } }
                else { doc.applyTexture(name, flat: flat, to: targets) }
            }
        }
    }

    /// Floor, ceiling and light for the sectors behind the selected surfaces.
    private var sectorControls: some View {
        let sel = doc.selectedSurfaceSectors
        let ss = sel.map { doc.map.sectors[$0] }
        func common(_ v: [Int]) -> Int? { v.first.flatMap { f in v.allSatisfy { $0 == f } ? f : nil } }
        return VStack(alignment: .leading, spacing: 3) {
            MicroLabel(sel.isEmpty ? "Sector · select a surface" : (sel.count == 1 ? "Sector \(sel[0])" : "\(sel.count) sectors"),
                       color: sel.isEmpty ? Theme.textFaint : Theme.textDim, size: 8)
            HStack(spacing: 4) {
                ScrubField(label: "Floor", value: common(ss.map(\.floorHeight)), step: 8, labelWidth: 34) { v in
                    doc.edit("Floor Height") { m in for i in sel { m.sectors[i].floorHeight = v } }
                }
                ScrubField(label: "Ceil", value: common(ss.map(\.ceilingHeight)), step: 8, labelWidth: 30) { v in
                    doc.edit("Ceiling Height") { m in for i in sel { m.sectors[i].ceilingHeight = v } }
                }
                ScrubField(label: "Light", value: common(ss.map(\.light)), step: 16, range: 0...255, labelWidth: 34) { v in
                    doc.edit("Light Level") { m in for i in sel { m.sectors[i].light = v } }
                }
            }
            .disabled(sel.isEmpty)
            .opacity(sel.isEmpty ? 0.45 : 1)
        }
        .fixedSize()
    }

    private var divider: some View { Rectangle().fill(Theme.hairline).frame(width: 0.5, height: 34) }

    private func brush(_ label: String, _ name: String, flat: Bool) -> some View {
        Button { paint.pickerRequest = flat ? .flat : .wall } label: {
            HStack(spacing: 6) {
                thumb(name, flat: flat, size: 38)
                VStack(alignment: .leading, spacing: 2) {
                    MicroLabel(label, color: Theme.textFaint, size: 8)
                    Text(name).font(Theme.mono(10, .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                }
                .frame(width: 66, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .help("Choose \(label.lowercased()) brush (T)")
    }

    private var info: some View {
        VStack(alignment: .trailing, spacing: 3) {
            let sel = paint.selection
            if !sel.isEmpty {
                MicroLabel("\(sel.count) selected", color: Theme.accent, size: 8)
                Text(summary(sel)).font(Theme.mono(10, .semibold)).foregroundStyle(Theme.text).lineLimit(1)
            } else if let h = paint.hover {
                MicroLabel(describe(h), color: Theme.textFaint, size: 8)
                Text(doc.map.texture(of: h) ?? "—").font(Theme.mono(10, .semibold)).foregroundStyle(Theme.text)
            } else {
                MicroLabel("Point at a surface", color: Theme.textFaint, size: 8)
                Text("—").font(Theme.mono(10)).foregroundStyle(Theme.textFaint)
            }
        }
        .frame(minWidth: 110, alignment: .trailing)
    }

    private func summary(_ sel: Set<SurfaceRef>) -> String {
        let names = Set(sel.compactMap { doc.map.texture(of: $0) })
        return names.count == 1 ? names.first! : "\(names.count) textures"
    }

    private func describe(_ s: SurfaceRef) -> String {
        switch s {
        case let .wall(l, front, part): return "Line \(l) · \(front ? "front" : "back") · \(part.rawValue)"
        case .floor(let sec): return "Sector \(sec) · floor"
        case .ceiling(let sec): return "Sector \(sec) · ceiling"
        }
    }

    private func thumb(_ name: String, flat: Bool, size: CGFloat) -> some View {
        ZStack {
            Theme.canvas
            if let img = flat ? ImageCache.shared.flat(name, doc.resources) : ImageCache.shared.texture(name, doc.resources) {
                Image(decorative: img, scale: 1).interpolation(.none).resizable().aspectRatio(contentMode: .fill)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.hairlineStrong, lineWidth: 0.5))
    }
}
