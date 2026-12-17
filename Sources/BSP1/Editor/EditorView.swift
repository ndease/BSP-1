import SwiftUI
import BSPCore

struct EditorView: View {
    @ObservedObject var doc: EditorDocument
    @State private var showInspector = true
    @State private var showSidebar = true
    @State private var newMapPrompt = false

    var body: some View {
        VStack(spacing: 0) {
            TopBar(doc: doc, showSidebar: $showSidebar, showInspector: $showInspector)
            Rectangle().fill(Theme.hairline).frame(height: 0.5)
            HStack(spacing: 0) {
                if showSidebar && !doc.show3D {
                    SidebarView(doc: doc, newMapPrompt: $newMapPrompt)
                        .frame(width: 208)
                        .transition(.move(edge: .leading))
                    Rectangle().fill(Theme.hairline).frame(width: 0.5)
                }
                ZStack(alignment: .topLeading) {
                    MapCanvas(doc: doc)
                    if doc.show3D {
                        Viewport3DView(map: doc.map, resources: doc.resources,
                                       startPosition: doc.cameraMark.position, startAngle: doc.cameraMark.yaw,
                                       onExit: { doc.show3D = false }, doc: doc)
                            .transition(.opacity)
                        VStack { Spacer(); Paint3DBar(doc: doc, paint: doc.paint) }
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    CanvasOverlay(doc: doc)
                }
                .clipped()
                if showInspector && !doc.show3D {
                    Rectangle().fill(Theme.hairline).frame(width: 0.5)
                    InspectorView(doc: doc)
                        .frame(width: 292)
                        .transition(.move(edge: .trailing))
                }
            }
            Rectangle().fill(Theme.hairline).frame(height: 0.5)
            StatusBar(doc: doc, canvas: doc.canvas)
        }
        .background(Theme.base)
        .animation(.easeOut(duration: 0.18), value: showInspector)
        .animation(.easeOut(duration: 0.18), value: showSidebar)
        .animation(.easeOut(duration: 0.18), value: doc.show3D)
        .onChange(of: doc.showPrefabs) { _, show in if show && !showSidebar { showSidebar = true } }
        .sheet(isPresented: $newMapPrompt) { NewMapSheet(doc: doc) }
        .sheet(isPresented: $doc.showDoorSheet) { DoorBuilderSheet(doc: doc) }
        .sheet(isPresented: $doc.showFind) { FindReplaceSheet(doc: doc) }
        .sheet(item: $doc.importRequest) { ImportTextureSheet(doc: doc, request: $0) }
        .focusedSceneObject(doc)
        .navigationTitle(doc.displayName)
    }

}

// MARK: - Top bar

struct TopBar: View {
    @ObservedObject var doc: EditorDocument
    @Binding var showSidebar: Bool
    @Binding var showInspector: Bool
    @ObservedObject private var setup = SetupModel.shared

    var body: some View {
        HStack(spacing: 10) {
            // Room for traffic lights
            Color.clear.frame(width: 64, height: 1)
            Wordmark()
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(doc.displayName).font(Theme.mono(11, .semibold)).foregroundStyle(Theme.text)
                    if doc.isDirty { Circle().fill(Theme.accent).frame(width: 5, height: 5) }
                }
                MicroLabel("\(doc.map.name) · \(doc.wad.kind.rawValue)", color: Theme.textFaint, size: 8)
            }
            .frame(minWidth: 120, alignment: .leading)

            Spacer(minLength: 12)

            HStack(spacing: 4) {
                ForEach(EditMode.allCases) { m in
                    HardwareKey(title: m.short, glyph: m.key, led: m.color, active: doc.mode == m && !doc.show3D) {
                        doc.show3D = false
                        doc.setMode(m)
                    }
                }
                Rectangle().fill(Theme.hairline).frame(width: 0.5, height: 22).padding(.horizontal, 6)
                HardwareKey(title: "DRAW", glyph: "D", led: Theme.accent, active: doc.drawTool) {
                    doc.show3D = false
                    doc.drawTool.toggle()
                }
                HardwareKey(title: "3D", glyph: "`", led: Theme.text, active: doc.show3D) { doc.show3D.toggle() }
                    .help("Switch between the 2D map and the 3D view (` key)")
            }

            Spacer(minLength: 12)

            HStack(spacing: 4) {
                GridKnob(doc: doc)
                IconKey(systemName: "square.grid.3x3.square", active: doc.snap, help: "Snap to grid (G)") { doc.snap.toggle() }
                IconKey(systemName: "photo", active: doc.showTextures, help: "Texture preview (P)") { doc.showTextures.toggle() }
                Rectangle().fill(Theme.hairline).frame(width: 0.5, height: 22).padding(.horizontal, 4)
                Group {
                    IconKey(systemName: "sidebar.left", active: showSidebar && !doc.show3D, help: doc.show3D ? "Side panels are hidden in the 3D view" : "Toggle map list") { showSidebar.toggle() }
                    IconKey(systemName: "sidebar.right", active: showInspector && !doc.show3D, help: doc.show3D ? "Side panels are hidden in the 3D view" : "Toggle inspector") { showInspector.toggle() }
                }
                .disabled(doc.show3D)
                .opacity(doc.show3D ? 0.4 : 1)
                Rectangle().fill(Theme.hairline).frame(width: 0.5, height: 22).padding(.horizontal, 4)
                SetupChips()
                PlayButton(map: doc.map.name) { fromCamera in doc.testPlay(fromCamera: fromCamera) }
            }
            .padding(.trailing, 12)
        }
        .frame(height: 48)
        .background(Theme.base)
        .onChange(of: setup.iwadPath) { _, _ in
            // A PWAD borrows textures, flats and sprites from the IWAD, so swap them live.
            if doc.wad.kind != .iwad { doc.reloadResources(); doc.flash("Resources reloaded from \(setup.iwadPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "no IWAD")") }
        }
    }
}

struct Wordmark: View {
    var body: some View {
        HStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 3).fill(Theme.text).frame(width: 18, height: 18)
                RoundedRectangle(cornerRadius: 1).fill(Theme.base).frame(width: 8, height: 2).offset(x: -2, y: -3)
                Circle().fill(Theme.accent).frame(width: 5, height: 5).offset(x: 3, y: 3)
            }
            Text("BSP-1").font(.system(size: 13, weight: .heavy, design: .default)).tracking(-0.2).foregroundStyle(Theme.text)
        }
    }
}

struct GridKnob: View {
    @ObservedObject var doc: EditorDocument
    var body: some View {
        HStack(spacing: 0) {
            GridStep(systemName: "minus", help: "Smaller grid ([)") { doc.cycleGrid(-1) }
            VStack(spacing: 0) {
                MicroLabel("Grid", color: Theme.textFaint, size: 7)
                Text("\(doc.gridSize)").font(Theme.mono(11, .bold)).foregroundStyle(Theme.text)
            }
            .frame(width: 38)
            .help("Grid size ([ / ])")
            GridStep(systemName: "plus", help: "Larger grid (])") { doc.cycleGrid(1) }
        }
        .frame(height: 28)
        .foregroundStyle(Theme.textDim)
        .background(Theme.key)
        .clipShape(RoundedRectangle(cornerRadius: 5))
    }
}

/// One end of the grid pill: the whole end (full height, edge to label) is clickable.
private struct GridStep: View {
    var systemName: String
    var help: String
    var action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            Image(systemName: systemName).font(.system(size: 9, weight: .bold))
                .foregroundStyle(hovering ? Theme.text : Theme.textDim)
                .frame(width: 28, height: 28)
                .background(hovering ? Theme.raised : .clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .help(help)
    }
}

struct PlayButton: View {
    /// The map open in the editor (highlighted in the sidebar), which PLAY starts on.
    var map: String
    /// Called with true to start from the 3D camera (⌥-click or the right-click menu).
    var action: (_ fromCamera: Bool) -> Void
    @State private var hovering = false
    var body: some View {
        Button { action(NSEvent.modifierFlags.contains(.option)) } label: {
            HStack(spacing: 6) {
                Image(systemName: "play.fill").font(.system(size: 9, weight: .bold))
                Text("PLAY").font(Theme.label(10)).tracking(0.8)
                Text(map).font(Theme.mono(10, .bold)).opacity(0.7)
            }
            .foregroundStyle(Theme.base)
            .padding(.horizontal, 12).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 5).fill(hovering ? Theme.accent.opacity(0.85) : Theme.accent))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Build nodes and test \(map) in your source port (⌘R) · ⌥-click to start from the 3D camera (⌥⌘R)")
        .contextMenu {
            Button("Play from Player 1 Start") { action(false) }
            Button("Play from 3D Camera") { action(true) }
        }
    }
}

// MARK: - Sidebar

struct SidebarView: View {
    @ObservedObject var doc: EditorDocument
    @Binding var newMapPrompt: Bool

    @State private var tab: Tab = .maps
    enum Tab { case maps, prefabs }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                tabKey("MAPS", .maps)
                tabKey("PREFABS", .prefabs)
                Spacer()
                if tab == .maps {
                    Button { newMapPrompt = true } label: {
                        Image(systemName: "plus").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.textDim)
                            .frame(width: 18, height: 18).background(RoundedRectangle(cornerRadius: 3).fill(Theme.key))
                    }
                    .buttonStyle(.plain).help("New map")
                }
            }
            .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 6)

            if tab == .maps {
                ScrollView {
                    VStack(spacing: 1) {
                        ForEach(mapNames, id: \.self) { name in
                            MapRow(name: name, current: name == doc.map.name, supported: isSupported(name)) {
                                doc.switchToMap(name)
                            }
                            .contextMenu {
                                Button("Rename…") { doc.promptRenameMap(name) }
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                }
                .frame(maxHeight: .infinity)

                Rectangle().fill(Theme.hairline).frame(height: 0.5)
                ChecksPanel(doc: doc)
                    .frame(height: 230)
            } else {
                PrefabBrowser(doc: doc)
                    .frame(maxHeight: .infinity)
            }
        }
        .background(Theme.base)
        .onChange(of: doc.showPrefabs) { _, show in if show { tab = .prefabs; doc.showPrefabs = false } }
        .onAppear { if doc.showPrefabs { tab = .prefabs; doc.showPrefabs = false } }
    }

    private func tabKey(_ title: String, _ t: Tab) -> some View {
        Button { tab = t } label: {
            Text(title).font(Theme.mono(9, .bold)).tracking(0.6)
                .foregroundStyle(tab == t ? Theme.base : Theme.textDim)
                .padding(.horizontal, 8).frame(height: 20)
                .background(RoundedRectangle(cornerRadius: 3).fill(tab == t ? Theme.text : Theme.key))
        }
        .buttonStyle(.plain).focusEffectDisabled()
    }

    private var mapNames: [String] {
        var names = doc.maps.map(\.name)
        if !names.contains(doc.map.name) { names.append(doc.map.name) }
        return names
    }

    private func isSupported(_ n: String) -> Bool {
        doc.maps.first { $0.name == n }.map { $0.format == .doom } ?? true
    }
}

private struct MapRow: View {
    var name: String
    var current: Bool
    var supported: Bool
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 1).fill(current ? Theme.accent : Theme.hairlineStrong).frame(width: 3, height: 12)
                Text(name).font(Theme.mono(11, current ? .bold : .regular))
                    .foregroundStyle(current ? Theme.text : (supported ? Theme.textDim : Theme.textFaint))
                Spacer()
                if !supported { MicroLabel("N/A", color: Theme.textFaint, size: 8) }
            }
            .padding(.horizontal, 8).frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 4).fill(current ? Theme.raised : (hovering ? Theme.panel : .clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!supported)
        .onHover { hovering = $0 }
    }
}

struct ChecksPanel: View {
    @ObservedObject var doc: EditorDocument
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                MicroLabel("Checks", color: Theme.text)
                Spacer()
                let errors = doc.issues.filter { $0.severity == .error }.count
                let warns = doc.issues.filter { $0.severity == .warning }.count
                if doc.issues.isEmpty {
                    MicroLabel("All Clear", color: Theme.sectorGreen)
                } else {
                    HStack(spacing: 6) {
                        if errors > 0 { badge("\(errors)", Theme.danger) }
                        if warns > 0 { badge("\(warns)", Theme.thingAmber) }
                    }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(doc.issues) { issue in
                        Button { doc.select(issue: issue) } label: {
                            HStack(alignment: .top, spacing: 8) {
                                Circle().fill(color(issue.severity)).frame(width: 5, height: 5).padding(.top, 5)
                                Text(issue.message).font(Theme.mono(10)).foregroundStyle(Theme.textDim)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 6).padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if doc.issues.isEmpty {
                        Text("No problems found.").font(Theme.mono(10)).foregroundStyle(Theme.textFaint).padding(6)
                    }
                }
                .padding(.horizontal, 8)
            }
        }
    }

    private func badge(_ s: String, _ c: Color) -> some View {
        Text(s).font(Theme.mono(9, .bold)).foregroundStyle(Theme.base)
            .padding(.horizontal, 5).frame(height: 14)
            .background(Capsule().fill(c))
    }

    private func color(_ s: MapIssue.Severity) -> Color {
        switch s { case .error: Theme.danger; case .warning: Theme.thingAmber; case .info: Theme.textFaint }
    }
}

// MARK: - Overlay on canvas

struct CanvasOverlay: View {
    @ObservedObject var doc: EditorDocument
    var body: some View {
        VStack(alignment: .leading) {
            if doc.drawTool && !doc.show3D {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Circle().fill(Theme.accent).frame(width: 6, height: 6)
                        MicroLabel("Draw", color: Theme.text).padding(.trailing, 4)
                        ForEach(DrawShape.allCases) { shape in
                            chip(shape.rawValue.uppercased(), on: doc.drawShape == shape) { doc.drawShape = shape }
                        }
                        switch doc.drawShape {
                        case .ellipse:
                            stepper("SIDES", value: $doc.ellipseSides, range: 3...64)
                        case .grid:
                            stepper("COLS", value: $doc.gridCols, range: 1...32)
                            stepper("ROWS", value: $doc.gridRows, range: 1...32)
                        default: EmptyView()
                        }
                    }
                    Text(hint).font(Theme.mono(9)).foregroundStyle(Theme.textDim)
                        .allowsHitTesting(false)
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 5).fill(Theme.base.opacity(0.92)))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.hairline, lineWidth: 0.5))
                .padding(12)
            }
            Spacer().allowsHitTesting(false)
        }
    }

    private var hint: String {
        switch doc.drawShape {
        case .lines: return "CLICK TO PLACE · CLICK START TO CLOSE · ⏎ FINISH · ⌫ UNDO POINT · TAB SHAPE · ESC EXIT"
        case .ellipse: return "DRAG CORNER TO CORNER (OR CLICK TWICE) · ⇧ CIRCLE · ⌥ NO SNAP · TAB SHAPE · ESC EXIT"
        case .rectangle, .grid: return "DRAG CORNER TO CORNER (OR CLICK TWICE) · ⇧ SQUARE · ⌥ NO SNAP · TAB SHAPE · ESC EXIT"
        }
    }

    private func chip(_ title: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(Theme.mono(9, .semibold))
                .foregroundStyle(on ? Theme.base : Theme.textDim)
                .padding(.horizontal, 8).frame(height: 20)
                .background(RoundedRectangle(cornerRadius: 4).fill(on ? Theme.text : Theme.raised))
        }
        .buttonStyle(.plain).focusEffectDisabled()
    }

    private func stepper(_ label: String, value: Binding<Int>, range: ClosedRange<Int>) -> some View {
        HStack(spacing: 4) {
            MicroLabel(label, color: Theme.textFaint, size: 8).padding(.leading, 6)
            stepButton("minus") { value.wrappedValue = max(range.lowerBound, value.wrappedValue - 1) }
            Text("\(value.wrappedValue)").font(Theme.mono(10, .bold)).foregroundStyle(Theme.text).frame(minWidth: 18)
            stepButton("plus") { value.wrappedValue = min(range.upperBound, value.wrappedValue + 1) }
        }
    }

    private func stepButton(_ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.textDim)
                .frame(width: 20, height: 20)
                .background(RoundedRectangle(cornerRadius: 4).fill(Theme.raised))
        }
        .buttonStyle(.plain).focusEffectDisabled()
    }
}

// MARK: - Status bar (LCD strip)

struct StatusBar: View {
    @ObservedObject var doc: EditorDocument
    @ObservedObject var canvas: CanvasState

    var body: some View {
        HStack(spacing: 18) {
            cell("X", String(format: "%6.0f", canvas.cursor.x))
            cell("Y", String(format: "%6.0f", canvas.cursor.y))
            cell("Sector", canvas.hoverSector.map { "\($0)" } ?? "—")
            if let s = canvas.hoverSector, s < doc.map.sectors.count {
                let sec = doc.map.sectors[s]
                cell("F/C", "\(sec.floorHeight)/\(sec.ceilingHeight)")
                cell("Lt", "\(sec.light)")
            }
            cell("Zoom", String(format: "%.0f%%", canvas.zoom * 100))
            Spacer()
            Text(doc.status.uppercased())
                .font(Theme.mono(9.5, .medium)).foregroundStyle(Theme.textDim).lineLimit(1)
            Rectangle().fill(Theme.hairline).frame(width: 0.5, height: 12)
            cell(doc.mode.short, "\(doc.selection.count)/\(doc.count(for: doc.mode))", color: doc.mode.color)
        }
        .padding(.horizontal, 14)
        .frame(height: 26)
        .background(Theme.base)
    }

    private func cell(_ k: String, _ v: String, color: Color = Theme.text) -> some View {
        HStack(spacing: 5) {
            MicroLabel(k, color: Theme.textFaint, size: 8)
            Text(v).font(Theme.mono(10.5, .medium)).foregroundStyle(color)
        }
    }
}

// MARK: - New map sheet

struct NewMapSheet: View {
    @ObservedObject var doc: EditorDocument
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        let choices = doc.freeMapNames
        VStack(alignment: .leading, spacing: 14) {
            MicroLabel("New Map", color: Theme.text, size: 10)
            if choices.isEmpty {
                Text("Every map name this game plays is already used in this WAD.")
                    .font(Theme.mono(11)).foregroundStyle(Theme.text)
            } else {
                Picker("Map", selection: $name) {
                    ForEach(choices, id: \.self) { Text($0).font(Theme.mono(13, .semibold)).tag($0) }
                }
                .labelsHidden().pickerStyle(.menu).frame(width: 140)
            }
            Text(rule + " A 512×512 starter room with a player start is created for you.")
                .font(Theme.mono(10)).foregroundStyle(Theme.textDim)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                HardwareKey(title: "CANCEL", width: 70, height: 28) { dismiss() }
                HardwareKey(title: "CREATE", led: Theme.accent, active: true, width: 70, height: 28) { create() }
                    .disabled(choices.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
        .background(Theme.panel)
        .onAppear { name = choices.first ?? "" }
    }

    private var rule: String {
        guard let game = doc.gameNaming else { return "Doom 1 games play E1M1–E4M9; Doom 2 games play MAP01–MAP32." }
        return "\(game.gameName) games play maps named \(game.range)."
    }

    private func create() {
        guard doc.freeMapNames.contains(name) else { return }
        doc.addMap(named: name)
        dismiss()
    }
}
