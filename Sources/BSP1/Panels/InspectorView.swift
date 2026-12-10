import SwiftUI
import BSPCore

private func common<T: Equatable>(_ values: [T]) -> T? {
    guard let f = values.first else { return nil }
    return values.allSatisfy { $0 == f } ? f : nil
}

enum SidePart: String { case upper, middle, lower }

enum PickerTarget: Identifiable {
    case sideTexture(front: Bool, part: SidePart)
    case sectorFlat(floor: Bool)
    case defaultTexture(part: SidePart)
    case defaultFlat(floor: Bool)
    case thingType
    case special
    var id: String { "\(self)" }
}

struct InspectorView: View {
    @ObservedObject var doc: EditorDocument
    @State private var picker: PickerTarget?
    @State private var stepSize = 8

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                if doc.mode == .things {
                    if !doc.selection.isEmpty { thingInspector }
                    ThingPalette(doc: doc)
                    SkillBalanceSection(doc: doc)
                    ThingTypesSection(doc: doc)
                    if doc.selection.isEmpty { thingKeys }
                } else if doc.selection.isEmpty {
                    mapOverview
                } else {
                    switch doc.mode {
                    case .vertices: vertexInspector
                    case .linedefs: linedefInspector; curveSection
                    case .sectors: sectorInspector
                    case .things: thingInspector
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.never)
        .background(Theme.panel)
        .sheet(item: $picker) { target in pickerSheet(target) }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Circle().fill(doc.mode.color).frame(width: 6, height: 6)
                MicroLabel(doc.mode.title, color: Theme.text, size: 10)
                Spacer()
                MicroLabel(doc.selection.isEmpty ? "No Selection" : (doc.selection.count == 1 ? "#\(doc.selection.first!)" : "\(doc.selection.count) Selected"),
                           color: doc.selection.isEmpty ? Theme.textFaint : Theme.accent)
            }
            .padding(.top, 16)
        }
    }

    // MARK: Map overview

    private var mapOverview: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "Map", trailing: doc.map.name)
            Readout(key: "Vertices", value: "\(doc.map.vertices.count)")
            Readout(key: "Linedefs", value: "\(doc.map.linedefs.count)")
            Readout(key: "Sidedefs", value: "\(doc.map.sidedefs.count)")
            Readout(key: "Sectors", value: "\(doc.map.sectors.count)")
            Readout(key: "Things", value: "\(doc.map.things.count)")
            Readout(key: "Monsters", value: "\(doc.map.things.filter { GameConfig.thing($0.type).category == .monsters }.count)")
            Readout(key: "Nodes", value: doc.map.compiled == nil ? "Rebuild on save" : "Up to date",
                    valueColor: doc.map.compiled == nil ? Theme.thingAmber : Theme.sectorGreen)

            SectionHeader(title: "New Geometry Defaults")
            HStack(spacing: 8) {
                TextureSwatch(label: "Wall", name: doc.defaults.wall, resources: doc.resources, isFlat: false) { picker = .defaultTexture(part: .middle) }
                TextureSwatch(label: "Floor", name: doc.defaults.floor, resources: doc.resources, isFlat: true) { picker = .defaultFlat(floor: true) }
                TextureSwatch(label: "Ceiling", name: doc.defaults.ceiling, resources: doc.resources, isFlat: true) { picker = .defaultFlat(floor: false) }
            }
            VStack(spacing: 6) {
                ScrubField(label: "Floor", value: doc.defaults.floorHeight) { doc.defaults.floorHeight = $0 }
                ScrubField(label: "Ceil", value: doc.defaults.ceilingHeight) { doc.defaults.ceilingHeight = $0 }
                ScrubField(label: "Light", value: doc.defaults.light, step: 16, range: 0...255) { doc.defaults.light = $0 }
            }
            .padding(.top, 8)
            keys
        }
    }

    /// Keys for geometry editing (vertices, lines, sectors).
    @ViewBuilder private var keys: some View {

            SectionHeader(title: "Keys")
            keyHint("V L S T", "Edit mode")
            keyHint("D", "Draw lines / sectors")
            keyHint("I", "Insert thing / split line")
            keyHint("F", "Flip linedef")
            keyHint("O", "Insert / make door")
            keyHint("[ ]", "Grid size")
            keyHint("PGUP PGDN", "Floor ±8 (⇧ ceiling)")
            keyHint(", .", "Light ±16 / rotate")
            keyHint("`", "3D view & texturing")
            keyHint("SPACE+DRAG", "Pan")
            keyHint("H  Z", "Frame map / selection")
            keyHint("P", "Toggle texture preview")
    }

    /// Keys for working with things.
    @ViewBuilder private var thingKeys: some View {
        SectionHeader(title: "Keys")
        keyHint("V L S T", "Edit mode")
        keyHint("I", "Insert thing at pointer")
        keyHint("DBL-CLICK", "Insert highlighted type")
        keyHint(", .", "Rotate 45°")
        keyHint("ARROWS", "Nudge by grid")
        keyHint("⌘D", "Duplicate")
        keyHint("⌘F", "Find & replace types")
        keyHint("`", "3D view")
        keyHint("SPACE+DRAG", "Pan")
        keyHint("H  Z", "Frame map / selection")
    }

    private func keyHint(_ k: String, _ v: String) -> some View {
        HStack(spacing: 8) {
            Text(k).font(Theme.mono(9, .bold)).foregroundStyle(Theme.text)
                .padding(.horizontal, 5).frame(height: 16)
                .background(RoundedRectangle(cornerRadius: 3).fill(Theme.key))
            Text(v).font(Theme.mono(10)).foregroundStyle(Theme.textDim)
            Spacer()
        }
        .padding(.vertical, 2)
    }

    // MARK: Vertices

    private var vertexInspector: some View {
        let sel = doc.selection.filter { $0 < doc.map.vertices.count }
        let vs = sel.map { doc.map.vertices[$0] }
        return VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: "Position")
            ScrubField(label: "X", value: common(vs.map { Int($0.x) }), step: doc.gridSize) { v in
                doc.edit("Vertex X") { m in for i in sel { m.vertices[i].x = Double(v) }; m.compiled = nil }
            }
            ScrubField(label: "Y", value: common(vs.map { Int($0.y) }), step: doc.gridSize) { v in
                doc.edit("Vertex Y") { m in for i in sel { m.vertices[i].y = Double(v) }; m.compiled = nil }
            }
            let lines = doc.map.linedefs.indices.filter { sel.contains(doc.map.linedefs[$0].v1) || sel.contains(doc.map.linedefs[$0].v2) }
            SectionHeader(title: "Connected")
            Readout(key: "Linedefs", value: "\(lines.count)")
        }
    }

    // MARK: Linedefs

    private var linedefInspector: some View {
        let sel = Array(doc.selection.filter { $0 < doc.map.linedefs.count }).sorted()
        let ls = sel.map { doc.map.linedefs[$0] }
        let special = common(ls.map(\.special))
        let tag = common(ls.map(\.tag))
        return VStack(alignment: .leading, spacing: 0) {
            if sel.count == 1, let l = sel.first {
                SectionHeader(title: "Geometry")
                Readout(key: "Length", value: String(format: "%.1f", doc.map.length(of: l)))
                Readout(key: "Angle", value: String(format: "%.1f°", Geo.angleDegrees(from: doc.map.start(of: l), to: doc.map.end(of: l))))
                Readout(key: "Vertices", value: "\(ls[0].v1) → \(ls[0].v2)")
            }

            if ls.contains(where: { $0.back != nil }) {
                doorAction(title: "Insert Door", detail: "Carve a working door into this doorway")
            }
            SectionHeader(title: "Action")
            Button { picker = .special } label: {
                HStack(spacing: 10) {
                    if let special {
                        let def = GameConfig.lineSpecial(special)
                        Text(def.trigger).font(Theme.mono(9, .bold)).foregroundStyle(Theme.base)
                            .frame(width: 26, height: 16).background(RoundedRectangle(cornerRadius: 3).fill(triggerColor(def.trigger)))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(def.name).font(Theme.mono(11, .medium)).foregroundStyle(Theme.text).lineLimit(2)
                            Text("#\(special) · \(def.category.uppercased())").font(Theme.mono(9)).foregroundStyle(Theme.textFaint)
                        }
                    } else {
                        Text("Mixed").font(Theme.mono(11)).foregroundStyle(Theme.textDim)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.textDim)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 4).fill(Theme.raised))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            HStack(spacing: 6) {
                ScrubField(label: "Tag", value: tag, step: 1, range: 0...32767) { v in
                    doc.edit("Linedef Tag") { m in for i in sel { m.linedefs[i].tag = v } }
                }
                HardwareKey(title: "NEW", width: 44, height: 26) {
                    let t = nextFreeTag()
                    doc.edit("New Tag") { m in for i in sel { m.linedefs[i].tag = t } }
                }
            }
            .padding(.top, 6)

            SectionHeader(title: "Flags")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 3), spacing: 5) {
                ForEach(LinedefFlags.all, id: \.0.rawValue) { (flag, full, short) in
                    let states = ls.map { $0.flags.contains(flag) }
                    FlagChip(short: short, full: full, state: common(states)) {
                        let on = !(common(states) ?? false)
                        doc.edit("\(full) \(on ? "On" : "Off")") { m in
                            for i in sel { if on { m.linedefs[i].flags.insert(flag) } else { m.linedefs[i].flags.remove(flag) } }
                        }
                    }
                }
            }

            sideSection(front: true, lines: sel)
            sideSection(front: false, lines: sel)
        }
    }

    private func doorAction(title: String, detail: String) -> some View {
        Button { doc.requestDoor() } label: {
            HStack(spacing: 10) {
                Image(systemName: "door.left.hand.closed").font(.system(size: 13)).foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title.uppercased()).font(Theme.label(10)).foregroundStyle(Theme.text)
                    Text(detail).font(Theme.mono(9)).foregroundStyle(Theme.textFaint)
                }
                Spacer()
                Text("O").font(Theme.mono(9, .bold)).foregroundStyle(Theme.textDim)
                    .padding(.horizontal, 5).frame(height: 16).background(RoundedRectangle(cornerRadius: 3).fill(Theme.key))
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.accent.opacity(0.35), lineWidth: 0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 14)
    }

    private func nextFreeTag() -> Int {
        let used = Set(doc.map.linedefs.map(\.tag) + doc.map.sectors.map(\.tag))
        var t = 1
        while used.contains(t) { t += 1 }
        return t
    }

    @ViewBuilder
    private func sideSection(front: Bool, lines: [Int]) -> some View {
        let sides: [Int] = lines.compactMap { front ? doc.map.linedefs[$0].front : doc.map.linedefs[$0].back }
        let sds = sides.map { doc.map.sidedefs[$0] }
        SectionHeader(title: front ? "Front Side" : "Back Side",
                      trailing: sides.isEmpty ? "None" : (sides.count == 1 ? "SD \(sides[0])" : "\(sides.count)"))
        if !sds.isEmpty {
            let sector = common(sds.map(\.sector))
            HStack(spacing: 8) {
                swatch(front: front, part: .upper, sds: sds)
                swatch(front: front, part: .middle, sds: sds)
                swatch(front: front, part: .lower, sds: sds)
            }
            VStack(spacing: 6) {
                ScrubField(label: "X Off", value: common(sds.map(\.xOffset)), step: 8) { v in
                    doc.edit("X Offset") { m in for s in sides { m.sidedefs[s].xOffset = v } }
                }
                ScrubField(label: "Y Off", value: common(sds.map(\.yOffset)), step: 8) { v in
                    doc.edit("Y Offset") { m in for s in sides { m.sidedefs[s].yOffset = v } }
                }
                ScrubField(label: "Sector", value: sector, step: 1, range: 0...max(0, doc.map.sectors.count - 1)) { v in
                    doc.edit("Side Sector") { m in for s in sides { m.sidedefs[s].sector = v }; m.compiled = nil }
                }
            }
            .padding(.top, 8)
        }
    }

    private func swatch(front: Bool, part: SidePart, sds: [Sidedef]) -> some View {
        let names: [String] = sds.map {
            switch part { case .upper: $0.upper; case .middle: $0.middle; case .lower: $0.lower }
        }
        let name = common(names)
        let missing = name.map { $0 != "-" && !doc.resources.hasTexture($0) && !doc.resources.isEmpty } ?? false
        return TextureSwatch(label: part.rawValue, name: name, resources: doc.resources, isFlat: false, missing: missing) {
            picker = .sideTexture(front: front, part: part)
        }
    }

    // MARK: Sectors

    private var sectorInspector: some View {
        let sel = Array(doc.selection.filter { $0 < doc.map.sectors.count }).sorted()
        let ss = sel.map { doc.map.sectors[$0] }
        let floor = common(ss.map(\.floorHeight)), ceil = common(ss.map(\.ceilingHeight))
        return VStack(alignment: .leading, spacing: 0) {
            doorAction(title: "Make Door", detail: "Turn this sector into a working door")
            SectionHeader(title: "Heights")
            VStack(spacing: 6) {
                ScrubField(label: "Ceil", value: ceil, step: 8) { v in
                    doc.edit("Ceiling Height") { m in for i in sel { m.sectors[i].ceilingHeight = v } }
                }
                ScrubField(label: "Floor", value: floor, step: 8) { v in
                    doc.edit("Floor Height") { m in for i in sel { m.sectors[i].floorHeight = v } }
                }
                if let floor, let ceil {
                    Readout(key: "Headroom", value: "\(ceil - floor)", valueColor: ceil - floor < 56 ? Theme.danger : Theme.text)
                }
            }

            SectionHeader(title: "Surfaces")
            HStack(spacing: 8) {
                TextureSwatch(label: "Ceiling", name: common(ss.map(\.ceilingTexture)), resources: doc.resources, isFlat: true) { picker = .sectorFlat(floor: false) }
                TextureSwatch(label: "Floor", name: common(ss.map(\.floorTexture)), resources: doc.resources, isFlat: true) { picker = .sectorFlat(floor: true) }
            }

            SectionHeader(title: "Light", trailing: common(ss.map(\.light)).map(String.init) ?? "—")
            LightFader(value: common(ss.map(\.light))) { v in
                doc.edit("Light Level") { m in for i in sel { m.sectors[i].light = v } }
            }

            SectionHeader(title: "Behaviour")
            Menu {
                ForEach(GameConfig.sectorTypes) { t in
                    Button("\(t.id) · \(t.name)") { doc.edit("Sector Special") { m in for i in sel { m.sectors[i].special = t.id } } }
                }
            } label: {
                HStack {
                    Text(common(ss.map(\.special)).map { "\($0) · \(GameConfig.sectorType($0).name)" } ?? "Mixed")
                        .font(Theme.mono(11)).foregroundStyle(Theme.text)
                    Spacer()
                }
            }
            .menuStyle(.borderlessButton)
            .padding(.horizontal, 10).frame(maxWidth: .infinity).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 4).fill(Theme.raised))
            HStack(spacing: 6) {
                ScrubField(label: "Tag", value: common(ss.map(\.tag)), step: 1, range: 0...32767) { v in
                    doc.edit("Sector Tag") { m in for i in sel { m.sectors[i].tag = v } }
                }
                HardwareKey(title: "NEW", width: 44, height: 26) {
                    let t = nextFreeTag()
                    doc.edit("New Tag") { m in for i in sel { m.sectors[i].tag = t } }
                }
            }
            .padding(.top, 6)
            if let tag = common(ss.map(\.tag)), tag != 0 {
                let lines = doc.map.linedefs.filter { $0.tag == tag }.count
                Readout(key: "Tagged lines", value: "\(lines)", valueColor: lines == 0 ? Theme.thingAmber : Theme.sectorGreen)
            }
            if sel.count >= 2 { multiSectorTools }
        }
    }

    /// Bend the selected lines into arcs.
    private var curveSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "Curve")
            VStack(spacing: 6) {
                ScrubField(label: "Angle", value: doc.curve.degrees, step: 15, range: 1...359) { doc.curve.degrees = $0 }
                ScrubField(label: "Pieces", value: doc.curve.segments, step: 1, range: 2...64) { doc.curve.segments = $0 }
            }
            HStack(spacing: 6) {
                curveChip("OUT", on: doc.curve.outward, help: "Bulge away from the front side (a room's wall pushes outward)") { doc.curve.outward = true }
                curveChip("IN", on: !doc.curve.outward, help: "Bulge toward the front side (a room's wall pushes inward)") { doc.curve.outward = false }
                Spacer()
                HardwareKey(title: "CURVE", led: Theme.accent, width: 84, height: 28) { doc.curveSelectedLines() }
                    .onHover { doc.curvePreview = $0 }
                    .help("Bend each selected line into a \(doc.curve.degrees)° arc of \(doc.curve.segments) lines (hover to preview)")
            }
            .padding(.top, 6)
        }
    }

    private func curveChip(_ title: String, on: Bool, help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(Theme.mono(9, .semibold))
                .foregroundStyle(on ? Theme.base : Theme.textDim)
                .padding(.horizontal, 10).frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 4).fill(on ? Theme.text : Theme.raised))
        }
        .buttonStyle(.plain).focusEffectDisabled().help(help)
    }

    /// Join / merge and gradients, for two or more sectors (in the order they were selected).
    @ViewBuilder private var multiSectorTools: some View {
        let order = doc.orderedSectorSelection
        if let first = order.first, let last = order.last {
            SectionHeader(title: "Combine", trailing: "Keeps #\(first)")
            HStack(spacing: 6) {
                HardwareKey(title: "JOIN", glyph: "⌘J", width: 120, height: 30) { doc.joinSelectedSectors(merge: false) }
                    .help("Make them one sector with #\(first)'s settings, keeping the lines between them")
                HardwareKey(title: "MERGE", glyph: "⇧⌘J", width: 120, height: 30) { doc.joinSelectedSectors(merge: true) }
                    .help("Make them one sector with #\(first)'s settings and remove the lines between them")
            }
            Text("Uses the settings of the first sector you selected (#\(first)). ⇧-click sectors in the order you want.")
                .font(Theme.mono(8)).foregroundStyle(Theme.textFaint)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 5)

            SectionHeader(title: "Gradient", trailing: "#\(first) → #\(last)")
            VStack(spacing: 4) {
                ForEach(SectorProperty.allCases, id: \.self) { p in
                    let a = p.value(of: doc.map.sectors[first]), b = p.value(of: doc.map.sectors[last])
                    HStack(spacing: 8) {
                        MicroLabel(p.rawValue, color: Theme.textFaint).frame(width: 52, alignment: .leading)
                        Text("\(a) → \(b)").font(Theme.mono(11)).foregroundStyle(Theme.text)
                        Spacer()
                        HardwareKey(title: "SPREAD", width: 64, height: 24) { doc.sectorGradient(p) }
                            .disabled(order.count < 3)
                            .opacity(order.count < 3 ? 0.4 : 1)
                            .help("Step \(p.rawValue.lowercased()) evenly from \(a) to \(b) across the \(order.count) sectors")
                    }
                }
            }
            VStack(spacing: 6) {
                ScrubField(label: "Step", value: stepSize, step: 8, range: -1024...1024) { stepSize = $0 }
                HStack(spacing: 6) {
                    ForEach(SectorProperty.allCases, id: \.self) { p in
                        HardwareKey(title: "STEP \(p == .ceiling ? "CEIL" : p.rawValue.uppercased())", width: 84, height: 26) { doc.sectorStep(p, by: stepSize) }
                            .help("Set each sector's \(p.rawValue.lowercased()) to #\(first)'s plus \(stepSize) per step")
                    }
                }
            }
            .padding(.top, 6)
            Text("SPREAD runs from the first selected sector to the last. STEP adds the amount per sector, for stairs.")
                .font(Theme.mono(8)).foregroundStyle(Theme.textFaint)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 5)
        }
    }

    // MARK: Things

    private var thingInspector: some View {
        let sel = Array(doc.selection.filter { $0 < doc.map.things.count }).sorted()
        let ts = sel.map { doc.map.things[$0] }
        let type = common(ts.map(\.type))
        return VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "Type")
            Button { picker = .thingType } label: {
                HStack(spacing: 12) {
                    ZStack {
                        Theme.canvas
                        if let type, let s = GameConfig.thing(type).sprite, let img = ImageCache.shared.sprite(s, doc.resources) {
                            Image(decorative: img, scale: 1).interpolation(.none).resizable().aspectRatio(contentMode: .fit).padding(6)
                        }
                    }
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(type.map { GameConfig.thing($0).name } ?? "Mixed").font(Theme.mono(12, .semibold)).foregroundStyle(Theme.text)
                        if let type {
                            HStack(spacing: 5) {
                                Circle().fill(Color(nsColor: GameConfig.thing(type).category.color)).frame(width: 5, height: 5)
                                Text("#\(type) · \(GameConfig.thing(type).category.rawValue.uppercased())").font(Theme.mono(9)).foregroundStyle(Theme.textFaint)
                            }
                        }
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.textDim)
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 4).fill(Theme.raised))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            SectionHeader(title: "Facing")
            HStack {
                Spacer()
                AngleDial(angle: common(ts.map(\.angle))) { a in
                    doc.edit("Thing Angle") { m in for i in sel { m.things[i].angle = a } }
                }
                Spacer()
            }

            SectionHeader(title: "Flags")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 4), spacing: 5) {
                ForEach(ThingFlags.all, id: \.0.rawValue) { (flag, full, short) in
                    let states = ts.map { $0.flags.contains(flag) }
                    FlagChip(short: short, full: full, state: common(states)) {
                        let on = !(common(states) ?? false)
                        doc.edit("\(full) \(on ? "On" : "Off")") { m in
                            for i in sel { if on { m.things[i].flags.insert(flag) } else { m.things[i].flags.remove(flag) } }
                        }
                    }
                }
            }

            SectionHeader(title: "Position")
            VStack(spacing: 6) {
                ScrubField(label: "X", value: common(ts.map { Int($0.x) }), step: doc.gridSize) { v in
                    doc.edit("Thing X") { m in for i in sel { m.things[i].x = Double(v) } }
                }
                ScrubField(label: "Y", value: common(ts.map { Int($0.y) }), step: doc.gridSize) { v in
                    doc.edit("Thing Y") { m in for i in sel { m.things[i].y = Double(v) } }
                }
            }

        }
    }

    // MARK: Picker sheets

    @ViewBuilder
    private func pickerSheet(_ target: PickerTarget) -> some View {
        let sel = doc.selection
        switch target {
        case .sideTexture(let front, let part):
            TexturePicker(kind: .wall, resources: doc.resources, importer: doc, current: currentSideTexture(front: front, part: part)) { name in
                doc.edit("Set \(part.rawValue.capitalized) Texture") { m in
                    for l in sel where l < m.linedefs.count {
                        guard let s = front ? m.linedefs[l].front : m.linedefs[l].back else { continue }
                        switch part {
                        case .upper: m.sidedefs[s].upper = name
                        case .middle: m.sidedefs[s].middle = name
                        case .lower: m.sidedefs[s].lower = name
                        }
                    }
                }
                if name != "-" { doc.defaults.wall = name }
            }
        case .sectorFlat(let floor):
            TexturePicker(kind: .flat, resources: doc.resources, importer: doc, current: nil, allowNone: false) { name in
                doc.edit(floor ? "Floor Flat" : "Ceiling Flat") { m in
                    for s in sel where s < m.sectors.count {
                        if floor { m.sectors[s].floorTexture = name } else { m.sectors[s].ceilingTexture = name }
                    }
                }
            }
        case .defaultTexture:
            TexturePicker(kind: .wall, resources: doc.resources, importer: doc, current: doc.defaults.wall, allowNone: false) { name in
                doc.defaults.wall = name; doc.defaults.upper = name; doc.defaults.lower = name
            }
        case .defaultFlat(let floor):
            TexturePicker(kind: .flat, resources: doc.resources, importer: doc, current: floor ? doc.defaults.floor : doc.defaults.ceiling, allowNone: false) { name in
                if floor { doc.defaults.floor = name } else { doc.defaults.ceiling = name }
            }
        case .thingType:
            ThingPicker(resources: doc.resources, current: common(sel.compactMap { $0 < doc.map.things.count ? doc.map.things[$0].type : nil })) { t in
                doc.noteThingType(t)
                doc.edit("Thing Type") { m in for i in sel where i < m.things.count { m.things[i].type = t } }
            }
        case .special:
            SpecialPicker(current: common(sel.compactMap { $0 < doc.map.linedefs.count ? doc.map.linedefs[$0].special : nil })) { s in
                doc.edit("Line Special") { m in for i in sel where i < m.linedefs.count { m.linedefs[i].special = s } }
            }
        }
    }

    private func currentSideTexture(front: Bool, part: SidePart) -> String? {
        let names: [String] = doc.selection.compactMap { l in
            guard l < doc.map.linedefs.count, let s = front ? doc.map.linedefs[l].front : doc.map.linedefs[l].back else { return nil }
            let sd = doc.map.sidedefs[s]
            switch part { case .upper: return sd.upper; case .middle: return sd.middle; case .lower: return sd.lower }
        }
        return common(names)
    }
}
