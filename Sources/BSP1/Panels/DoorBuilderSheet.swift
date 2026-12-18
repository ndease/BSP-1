import SwiftUI
import BSPCore

/// Door builder: pick a face, key, behaviour and depth; everything else (specials, pegging,
/// tracks, closed ceiling, centred texture) is handled for you.
struct DoorBuilderSheet: View {
    @ObservedObject var doc: EditorDocument
    @Environment(\.dismiss) private var dismiss
    @State private var style = DoorStyle()
    @State private var trackAuto = true
    @State private var showAllTextures = false

    private var inserting: Bool { doc.mode == .linedefs }

    private static let trackNames: Set<String> = ["DOORTRAK", "DOORSTOP", "DOORBLU", "DOORRED", "DOORYEL", "DOORBLU2", "DOORRED2", "DOORYEL2"]

    /// Stock door textures present in the loaded resources, in a sensible order.
    private var faces: [String] {
        let preferred = ["BIGDOOR1", "BIGDOOR2", "BIGDOOR3", "BIGDOOR4", "BIGDOOR5", "BIGDOOR6", "BIGDOOR7",
                         "DOOR1", "DOOR3", "SPCDOOR1", "SPCDOOR2", "SPCDOOR3", "SPCDOOR4", "WOODGARG", "BRNBIGC"]
        let available = preferred.filter { doc.resources.hasTexture($0) }
        let extra = doc.resources.textureNames.filter { $0.contains("DOOR") && !Self.trackNames.contains($0) && !available.contains($0) }
        let list = available + extra
        return list.isEmpty ? [style.face] : list
    }

    private var tracks: [String] {
        ["DOORTRAK", "DOORSTOP", "DOORBLU", "DOORYEL", "DOORRED", "METAL", "SUPPORT2"].filter { doc.resources.hasTexture($0) || doc.resources.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rectangle().fill(Theme.hairline).frame(height: 0.5)
            HStack(alignment: .top, spacing: 0) {
                preview
                    .frame(width: 230)
                    .padding(18)
                Rectangle().fill(Theme.hairline).frame(width: 0.5)
                VStack(alignment: .leading, spacing: 0) {
                    SectionHeader(title: "Door Face", trailing: style.face)
                    ScrollView {
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(64), spacing: 8), count: 6), spacing: 8) {
                            ForEach(faces, id: \.self) { n in faceCell(n) }
                        }
                    }
                    .frame(height: 150)
                    Button("Browse all textures…") { showAllTextures = true }
                        .buttonStyle(.plain).font(Theme.mono(10)).foregroundStyle(Theme.textDim).padding(.top, 4)

                    SectionHeader(title: "Lock")
                    HStack(spacing: 6) {
                        keyButton(.none, "OPEN", Theme.text)
                        keyButton(.blue, "BLUE", Theme.vertexBlue)
                        keyButton(.yellow, "YELLOW", Color(hex: 0xF2C94C))
                        keyButton(.red, "RED", Theme.danger)
                    }

                    SectionHeader(title: "Opened By")
                    HStack(spacing: 6) {
                        HardwareKey(title: "THE DOOR", led: Theme.sectorGreen, active: !style.remote, width: 92, height: 30) { style.remote = false }
                        HardwareKey(title: "A SWITCH", led: Theme.sectorGreen, active: style.remote, width: 92, height: 30) { style.remote = true }
                        if style.remote {
                            Rectangle().fill(Theme.hairline).frame(width: 0.5, height: 22).padding(.horizontal, 4)
                            HardwareKey(title: "ONCE", active: !style.switchRepeats, width: 56, height: 30) { style.switchRepeats = false }
                            HardwareKey(title: "REPEAT", active: style.switchRepeats, width: 68, height: 30) { style.switchRepeats = true }
                        }
                    }
                    if style.remote {
                        Text("After building, click the line that opens it: a switch, or a line to walk over. The door and that line share a new tag.")
                            .font(Theme.mono(9)).foregroundStyle(Theme.textFaint).fixedSize(horizontal: false, vertical: true).padding(.top, 5)
                    }

                    SectionHeader(title: "Behaviour")
                    if style.remoteKeyedIsFixed {
                        Text("Locked switch doors open fast and stay open: it's the only kind vanilla Doom has.")
                            .font(Theme.mono(10)).foregroundStyle(Theme.textDim).fixedSize(horizontal: false, vertical: true)
                            .frame(height: 30, alignment: .leading)
                    } else {
                        HStack(spacing: 6) {
                            HardwareKey(title: "AUTO-CLOSE", led: Theme.sectorGreen, active: style.behavior == .openWaitClose, width: 104, height: 30) { style.behavior = .openWaitClose }
                            HardwareKey(title: "STAY OPEN", led: Theme.sectorGreen, active: style.behavior == .stayOpen, width: 96, height: 30) { style.behavior = .stayOpen }
                            Rectangle().fill(Theme.hairline).frame(width: 0.5, height: 22).padding(.horizontal, 4)
                            HardwareKey(title: "FAST", led: Theme.accent, active: style.fast && (style.key == .none || style.remote), width: 60, height: 30) {
                                if style.key == .none { style.fast.toggle() } else { doc.flash("Vanilla keyed doors can't be fast") }
                            }
                        }
                    }

                    if inserting {
                        SectionHeader(title: "Depth", trailing: "\(style.depth) units")
                        HStack(spacing: 6) {
                            ForEach([8, 16, 24, 32, 64], id: \.self) { d in
                                HardwareKey(title: "\(d)", active: style.depth == d, width: 48, height: 28) { style.depth = d }
                            }
                        }
                    }

                    SectionHeader(title: "Tracks", trailing: trackAuto ? "Auto" : style.track)
                    HStack(spacing: 6) {
                        HardwareKey(title: "AUTO", active: trackAuto, width: 52, height: 28) { trackAuto = true; syncTrack() }
                        ForEach(tracks, id: \.self) { t in
                            Button { trackAuto = false; style.track = t } label: {
                                swatch(t, size: 28).overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(!trackAuto && style.track == t ? Theme.accent : Theme.hairline, lineWidth: !trackAuto && style.track == t ? 2 : 0.5))
                            }
                            .buttonStyle(.plain).focusEffectDisabled().help(t)
                        }
                    }
                    Spacer(minLength: 16)
                }
                .padding(.horizontal, 18).padding(.bottom, 18)
            }
            Rectangle().fill(Theme.hairline).frame(height: 0.5)
            footer
        }
        .frame(width: 760, height: 680)
        .background(Theme.panel)
        .onAppear {
            style = doc.doorStyle
            if !doc.resources.hasTexture(style.face), let f = faces.first { style.face = f }
            syncTrack()
        }
        .onChange(of: style.key) { _, _ in syncTrack(); if style.key != .none && !style.remote { style.fast = false } }
        .sheet(isPresented: $showAllTextures) {
            TexturePicker(kind: .wall, resources: doc.resources, importer: doc, current: style.face, allowNone: false) { style.face = $0 }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Circle().fill(Theme.accent).frame(width: 6, height: 6)
            MicroLabel(inserting ? "Insert Door" : "Make Door", color: Theme.text, size: 10)
            MicroLabel(inserting ? "Carves a door into each selected doorway line" : "Converts each selected sector into a door",
                       color: Theme.textFaint)
            Spacer()
        }
        .padding(16)
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 12) {
            ZStack {
                Theme.canvas
                if let img = ImageCache.shared.texture(style.face, doc.resources) {
                    Image(decorative: img, scale: 1).interpolation(.none).resizable().aspectRatio(contentMode: .fit).padding(12)
                }
                HStack {
                    swatchColumn
                    Spacer()
                    swatchColumn
                }
                .padding(.horizontal, 2)
            }
            .frame(height: 190)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.hairline, lineWidth: 0.5))

            let sp = style.activatingSpecial
            Readout(key: style.remote ? "Switch special" : "Special", value: "#\(sp)")
            Text(GameConfig.lineSpecial(sp).name)
                .font(Theme.mono(10)).foregroundStyle(Theme.textDim).fixedSize(horizontal: false, vertical: true)
            Readout(key: "Trigger", value: GameConfig.lineSpecial(sp).trigger, valueColor: triggerColor(GameConfig.lineSpecial(sp).trigger))
            if let w = doc.textureWidth(style.face), let h = doc.resources.textureDefs[style.face]?.height {
                Readout(key: "Face size", value: "\(w)×\(h)")
                Text("Faces are centred on the line, unpegged so they travel with the door; tracks are lower-unpegged so they stay put.")
                    .font(Theme.mono(9)).foregroundStyle(Theme.textFaint).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var swatchColumn: some View {
        swatch(style.track, size: 14, tall: true)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            let n = doc.mode == .linedefs ? doc.selection.filter { $0 < doc.map.linedefs.count && doc.map.linedefs[$0].back != nil }.count : doc.selection.count
            MicroLabel("\(n) target\(n == 1 ? "" : "s")", color: Theme.textFaint)
            Spacer()
            HardwareKey(title: "CANCEL", width: 76, height: 30) { dismiss() }
            HardwareKey(title: inserting ? "INSERT" : "MAKE DOOR", led: Theme.accent, active: true, width: 96, height: 30) {
                doc.buildDoors(style: style)
                dismiss()
            }
        }
        .padding(14)
    }

    private func faceCell(_ n: String) -> some View {
        Button { style.face = n } label: {
            VStack(spacing: 3) {
                swatch(n, size: 64)
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(style.face == n ? Theme.accent : Theme.hairline, lineWidth: style.face == n ? 2 : 0.5))
                Text(n).font(Theme.mono(8, .semibold)).foregroundStyle(style.face == n ? Theme.accent : Theme.textDim).lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
    }

    private func swatch(_ n: String, size: CGFloat, tall: Bool = false) -> some View {
        ZStack {
            Theme.canvas
            if let img = ImageCache.shared.texture(n, doc.resources) {
                Image(decorative: img, scale: 1).interpolation(.none).resizable()
                    .aspectRatio(contentMode: tall ? .fill : .fit)
            }
        }
        .frame(width: size, height: tall ? nil : size)
        .clipShape(RoundedRectangle(cornerRadius: 3))
    }

    private func keyButton(_ k: DoorKey, _ title: String, _ color: Color) -> some View {
        HardwareKey(title: title, led: color, active: style.key == k, width: 76, height: 30) { style.key = k }
    }

    private func syncTrack() {
        guard trackAuto else { return }
        if let keyed = DoorStyle.keyTrack(style.key), doc.resources.hasTexture(keyed) || doc.resources.isEmpty {
            style.track = keyed
        } else {
            style.track = "DOORTRAK"
        }
    }
}
